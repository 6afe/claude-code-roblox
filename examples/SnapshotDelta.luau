--!strict
--[[
	SnapshotDelta.luau — delta replication for flat state snapshots.

	Pure module: no game services, no Instances. Safe on server,
	client, or in a Lune/TestEZ test.

	Why: firing a full profile/inventory snapshot on every coin
	change is how mobile network budgets die (PerfBudget caps
	NetworkKbPerSecond; full snapshots blow it at 20 players).
	Send Diff(prev, next) instead: only changed keys travel.

		local coalescer = SnapshotDelta.NewCoalescer(0.25) -- 4 Hz max
		local delta = coalescer:Offer(snapshot, os.clock())
		if delta then SyncRemote:FireClient(player, delta) end
		-- client: state = SnapshotDelta.Apply(state, delta)

	Trust/honesty model:
	- This is a bandwidth tool, not a security boundary. Deltas
	  still carry server truth only; never delta-encode state the
	  client authored and call the result validated.
	- Snapshots are FLAT (string keys, number/string/boolean
	  values). Nested tables are dropped by Sanitize, loudly in
	  tests, silently in prod — flatten at the service boundary
	  (Coins, Level, EquippedWeaponId) instead of syncing trees.
	- EstimateBytes is an estimate for budgeting, not a wire
	  measurement; verify with Developer Console network stats.
	- Coalescer is latest-wins with a minimum interval and an
	  explicit Flush(force) for leave/round-end, so the final
	  state is never stranded in the coalescer.
]]

export type Snapshot = { [string]: number | string | boolean }
export type Delta = {
	Changed: Snapshot,
	Removed: { string },
	IsEmpty: boolean,
}

local SnapshotDelta = {}
local MAX_KEYS = 256
local MAX_KEY_LENGTH = 64
local MAX_STRING_LENGTH = 256

function SnapshotDelta.Sanitize(input: { [string]: any }): Snapshot
	local out: Snapshot = {}
	local count = 0
	for key, value in input do
		if typeof(key) == "string" and #key <= MAX_KEY_LENGTH and count < MAX_KEYS then
			local kind = typeof(value)
			if kind == "number" and value == value and math.abs(value) ~= math.huge then
				out[key] = value
				count += 1
			elseif kind == "string" and #value <= MAX_STRING_LENGTH then
				out[key] = value
				count += 1
			elseif kind == "boolean" then
				out[key] = value
				count += 1
			end
		end
	end
	return out
end

function SnapshotDelta.Diff(previous: Snapshot, nextSnapshot: Snapshot): Delta
	local changed: Snapshot = {}
	local removed: { string } = {}
	for key, value in nextSnapshot do
		if previous[key] ~= value then
			changed[key] = value
		end
	end
	for key in previous do
		if nextSnapshot[key] == nil then
			table.insert(removed, key)
		end
	end
	local isEmpty = next(changed) == nil and #removed == 0
	return { Changed = changed, Removed = removed, IsEmpty = isEmpty }
end

function SnapshotDelta.Apply(base: Snapshot, delta: Delta): Snapshot
	local out: Snapshot = {}
	for key, value in base do
		out[key] = value
	end
	for _, key in delta.Removed do
		out[key] = nil
	end
	for key, value in delta.Changed do
		out[key] = value
	end
	return out
end

function SnapshotDelta.EstimateBytes(delta: Delta): number
	local bytes = 16 -- remote framing overhead, roughly
	for key, value in delta.Changed do
		bytes += #key + 4
		local kind = typeof(value)
		if kind == "string" then
			bytes += #value
		elseif kind == "number" then
			bytes += 8
		else
			bytes += 1
		end
	end
	for _, key in delta.Removed do
		bytes += #key + 4
	end
	return bytes
end

export type Coalescer = typeof(setmetatable(
	{} :: {
		_minInterval: number,
		_lastSentAt: number,
		_lastSent: Snapshot,
		_pending: Snapshot?,
	},
	{ __index = {} }
))

local CoalescerMethods = {}
CoalescerMethods.__index = CoalescerMethods

function SnapshotDelta.NewCoalescer(minIntervalSeconds: number): any
	assert(minIntervalSeconds >= 0, "min interval must be >= 0")
	return setmetatable({
		_minInterval = minIntervalSeconds,
		_lastSentAt = -math.huge,
		_lastSent = {},
		_pending = nil,
	}, CoalescerMethods)
end

function CoalescerMethods.Offer(self: any, snapshot: Snapshot, at: number): Delta?
	self._pending = SnapshotDelta.Sanitize(snapshot)
	if at - self._lastSentAt < self._minInterval then
		return nil
	end
	return self:Flush(at, false)
end

function CoalescerMethods.Flush(self: any, at: number, force: boolean): Delta?
	local pending = self._pending
	if not pending then
		return nil
	end
	if not force and at - self._lastSentAt < self._minInterval then
		return nil
	end
	local delta = SnapshotDelta.Diff(self._lastSent, pending)
	self._lastSent = pending
	self._pending = nil
	self._lastSentAt = at
	if delta.IsEmpty then
		return nil
	end
	return delta
end

function CoalescerMethods.Reset(self: any)
	self._lastSent = {}
	self._pending = nil
	self._lastSentAt = -math.huge
end

return SnapshotDelta
