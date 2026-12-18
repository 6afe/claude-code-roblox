--!strict
--[[
	PerfMonitor.luau — frame-time budget monitor with percentiles.

	Shared ModuleScript (client or server). Place in
	ReplicatedStorage/Shared/ (Rojo: src/shared/PerfMonitor.luau) for
	the client, or ServerScriptService for a server heartbeat monitor.

	Setup:
		local PerfMonitor = require(ReplicatedStorage.Shared.PerfMonitor)
		local monitor = PerfMonitor.new({
			BudgetMs = 33,          -- 30 FPS floor; use 16.6 for 60 FPS
			WindowSeconds = 10,     -- rolling percentile window
			OnBreach = function(report)
				warn(string.format("p95 %.1fms over budget %.1fms (%d hitches)",
					report.P95Ms, report.BudgetMs, report.Hitches))
			end,
		})
		-- later, e.g. from a debug key or before/after a feature test:
		local report = monitor:Report()  -- { Fps, P50Ms, P95Ms, P99Ms, WorstMs, Hitches, Samples }
		monitor:Destroy()

	Why percentiles, not average FPS: a game at "60 FPS average" with a
	200ms hitch every ability cast feels broken, and the average hides
	it. p95/p99 frame time + hitch count (>2x budget) is the number
	players actually feel. Report() sorts a copy of the ring buffer;
	at a 10s window that is ~600 numbers — call it on demand, not per
	frame.

	Cost discipline (this module must obey the budgets it enforces):
	one RenderStepped/Heartbeat connection, one preallocated ring
	buffer, zero allocations per frame, breach callback throttled to
	once per window. On the server it samples Heartbeat delta instead
	(server frame budget is about simulation, not rendering).
]]

local RunService = game:GetService("RunService")

export type Options = {
	BudgetMs: number?, -- default 33 (30 FPS floor)
	WindowSeconds: number?, -- default 10
	OnBreach: ((Report) -> ())?, -- fired at most once per window when p95 > budget
}

export type Report = {
	Fps: number, -- derived from mean frame time in the window
	MeanMs: number,
	P50Ms: number,
	P95Ms: number,
	P99Ms: number,
	WorstMs: number,
	Hitches: number, -- frames over 2x budget in the window
	BudgetMs: number,
	Samples: number,
	OverBudget: boolean, -- p95 > budget
}

local PerfMonitor = {}
PerfMonitor.__index = PerfMonitor

export type Monitor = typeof(setmetatable(
	{} :: {
		_budgetMs: number,
		_capacity: number,
		_samples: { number },
		_head: number, -- next write index (ring buffer)
		_count: number, -- valid samples, capped at capacity
		_connection: RBXScriptConnection?,
		_onBreach: ((Report) -> ())?,
		_lastBreachAt: number,
		_windowSeconds: number,
	},
	PerfMonitor
))

function PerfMonitor.new(options: Options?): Monitor
	local opts: Options = options or {}
	local windowSeconds = math.clamp(opts.WindowSeconds or 10, 1, 120)
	-- 240 samples/sec headroom covers high-refresh clients; the ring
	-- buffer is preallocated so sampling never grows the heap.
	local capacity = math.floor(windowSeconds * 240)
	local self = setmetatable({
		_budgetMs = opts.BudgetMs or 33,
		_capacity = capacity,
		_samples = table.create(capacity, 0),
		_head = 1,
		_count = 0,
		_connection = nil,
		_onBreach = opts.OnBreach,
		_lastBreachAt = 0,
		_windowSeconds = windowSeconds,
	}, PerfMonitor)

	local function sample(deltaSeconds: number)
		-- Clamp absurd deltas (tab-out, debugger pause) so one alt-tab
		-- does not poison the window for its whole lifetime.
		local ms = math.clamp(deltaSeconds * 1000, 0, 1000)
		self._samples[self._head] = ms
		self._head = self._head % self._capacity + 1
		if self._count < self._capacity then
			self._count += 1
		end
		local onBreach = self._onBreach
		if onBreach and ms > self._budgetMs * 2 then
			local now = os.clock()
			if now - self._lastBreachAt >= self._windowSeconds then
				self._lastBreachAt = now
				task.spawn(onBreach, self:Report())
			end
		end
	end

	if RunService:IsClient() then
		self._connection = RunService.RenderStepped:Connect(sample)
	else
		self._connection = RunService.Heartbeat:Connect(sample)
	end
	return self
end

function PerfMonitor.Report(self: Monitor): Report
	local count = self._count
	if count == 0 then
		return {
			Fps = 0,
			MeanMs = 0,
			P50Ms = 0,
			P95Ms = 0,
			P99Ms = 0,
			WorstMs = 0,
			Hitches = 0,
			BudgetMs = self._budgetMs,
			Samples = 0,
			OverBudget = false,
		}
	end
	local sorted = table.create(count, 0)
	local sum = 0
	local hitches = 0
	for i = 1, count do
		local ms = self._samples[i]
		sorted[i] = ms
		sum += ms
		if ms > self._budgetMs * 2 then
			hitches += 1
		end
	end
	table.sort(sorted)
	local function percentile(p: number): number
		local index = math.clamp(math.ceil(p * count), 1, count)
		return sorted[index]
	end
	local mean = sum / count
	local p95 = percentile(0.95)
	return {
		Fps = if mean > 0 then 1000 / mean else 0,
		MeanMs = mean,
		P50Ms = percentile(0.5),
		P95Ms = p95,
		P99Ms = percentile(0.99),
		WorstMs = sorted[count],
		Hitches = hitches,
		BudgetMs = self._budgetMs,
		Samples = count,
		OverBudget = p95 > self._budgetMs,
	}
end

-- One-line verdict for logs / a debug overlay. Keep the format stable:
-- grep-able lines are how regressions get found in playtest reports.
function PerfMonitor.Summary(self: Monitor): string
	local report = self:Report()
	local verdict = if report.OverBudget then "OVER-BUDGET" else "ok"
	return string.format(
		"[perf] fps=%.0f mean=%.1fms p50=%.1f p95=%.1f p99=%.1f worst=%.1f hitches=%d budget=%.1fms %s",
		report.Fps,
		report.MeanMs,
		report.P50Ms,
		report.P95Ms,
		report.P99Ms,
		report.WorstMs,
		report.Hitches,
		report.BudgetMs,
		verdict
	)
end

function PerfMonitor.Reset(self: Monitor)
	self._count = 0
	self._head = 1
	self._lastBreachAt = 0
end

function PerfMonitor.Destroy(self: Monitor)
	if self._connection then
		self._connection:Disconnect()
		self._connection = nil
	end
	table.clear(self._samples)
	self._count = 0
end

return PerfMonitor
