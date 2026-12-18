--!strict
--[[
	InventoryService.luau — server-authoritative inventory.

	Server-only ModuleScript. Place in ServerScriptService/Services/
	(Rojo: src/server/Services/InventoryService.luau).

	Setup:
		local InventoryService = require(ServerScriptService.Services.InventoryService)
		InventoryService.Init({
			MaxSlots = 40, MaxWeight = 100,
			OnChanged = function(player) DataService.Save(player) end, -- optional, debounced by you
			OnDrop = function(player, itemId, count, position) spawnWorldItem(...) end, -- optional
		})
		InventoryService.RegisterItem("Potion", { Name = "Health Potion", MaxStack = 20, Weight = 0.5, Usable = true })
		InventoryService.RegisterItem("IronSword", { Name = "Iron Sword", MaxStack = 1, Weight = 4, EquipSlot = "Weapon" })
		-- after DataService loads:
		InventoryService.Load(player, profile.Data.Inventory)
		-- and when saving, store InventoryService.Serialize(player) back.

	Model:
	Trust model: the server registry + per-player state are the only
	ownership truth; client refs are claims to re-check, never proof.

	- Stackables live as counts per itemId. Non-stackables (MaxStack = 1 with
	  Unique = true) live as instances with a uid + free-form Props (enchants,
	  durability) — that distinction is where duping bugs breed, so it is
	  explicit here instead of "everything is a stack of 1".
	- Equip slots hold a reference (itemId for stackables, uid for uniques).
	  Equipping never removes the item from the bag; removing/dropping the
	  last copy auto-unequips. CombatService.IsEquipped plugs straight in.
	- Every mutation is atomic: AddItem checks slots + weight + stack caps
	  BEFORE changing anything and either adds all or nothing. Partial adds
	  are how "I bought 10, got 3, paid for 10" tickets happen.
	- Replication is a full snapshot per change, coalesced to one send per
	  frame per player. Snapshots cannot desync the way deltas can; at
	  inventory sizes (<200 entries) the bandwidth is trivial. The client
	  renders the snapshot; it never predicts ownership.
	- Client requests (equip/unequip/use/drop) arrive by remote and pass the
	  validation ladder: types -> rate -> ownership -> slot/rule checks.
	  The client sends item references only, never counts it "should" have.

	Deserialize validates against the registry: unknown itemIds are dropped
	(logged), counts clamped to MaxStack, equipped refs re-checked. A corrupt
	or hand-edited save degrades to a smaller inventory, not a crash or a dupe.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local HttpService = game:GetService("HttpService")

export type ItemDef = {
	Name: string,
	MaxStack: number, -- 1 + Unique = instance items; >1 = stackable
	Weight: number,
	EquipSlot: string?, -- "Weapon" | "Armor" | "Accessory" | your slots
	Unique: boolean?,
	Usable: boolean?,
	Tradable: boolean?, -- metadata for your trade system; enforced there
}

export type InstanceItem = {
	Uid: string,
	ItemId: string,
	Props: { [string]: any },
}

export type Snapshot = {
	Stacks: { [string]: number },
	Instances: { InstanceItem },
	Equipped: { [string]: string }, -- slot -> itemId or uid
	Weight: number,
	SlotsUsed: number,
}

export type Config = {
	MaxSlots: number?, -- distinct stacks + instances, default 40
	MaxWeight: number?, -- default 100
	OnChanged: ((player: Player) -> ())?,
	OnUse: ((player: Player, itemId: string) -> boolean)?, -- return true = consumed
	OnDrop: ((player: Player, itemId: string, count: number) -> ())?,
	CreateRemotes: boolean?, -- default true
}

type PlayerInventory = {
	stacks: { [string]: number },
	instances: { [string]: InstanceItem }, -- uid -> item
	equipped: { [string]: string },
	syncQueued: boolean,
	lastRequestAt: number,
	requestBurst: number,
}

local InventoryService = {}

local registry: { [string]: ItemDef } = {}
local inventories: { [Player]: PlayerInventory } = {}
local config: Config? = nil
local syncRemote: RemoteEvent? = nil

local function cfg(): Config
	assert(config, "InventoryService.Init() must be called first")
	return config :: Config
end

local function getInventory(player: Player): PlayerInventory
	local inv = inventories[player]
	if not inv then
		inv = { stacks = {}, instances = {}, equipped = {}, syncQueued = false, lastRequestAt = 0, requestBurst = 0 }
		inventories[player] = inv
	end
	return inv
end

local function totalWeight(inv: PlayerInventory): number
	local weight = 0
	for itemId, count in inv.stacks do
		local def = registry[itemId]
		if def then
			weight += def.Weight * count
		end
	end
	for _, instance in inv.instances do
		local def = registry[instance.ItemId]
		if def then
			weight += def.Weight
		end
	end
	return weight
end

local function slotsUsed(inv: PlayerInventory): number
	local slots = 0
	for _ in inv.stacks do
		slots += 1
	end
	for _ in inv.instances do
		slots += 1
	end
	return slots
end

function InventoryService.RegisterItem(itemId: string, def: ItemDef)
	assert(type(itemId) == "string" and #itemId > 0 and #itemId <= 64, "itemId required (<=64 chars)")
	assert(def.MaxStack >= 1, "MaxStack must be >= 1")
	assert(def.Weight >= 0, "Weight must be >= 0")
	assert(not def.Unique or def.MaxStack == 1, "Unique items must have MaxStack = 1")
	registry[itemId] = def
end

function InventoryService.GetSnapshot(player: Player): Snapshot
	local inv = getInventory(player)
	local instances: { InstanceItem } = {}
	for _, instance in inv.instances do
		table.insert(instances, instance)
	end
	return {
		Stacks = table.clone(inv.stacks),
		Instances = instances,
		Equipped = table.clone(inv.equipped),
		Weight = totalWeight(inv),
		SlotsUsed = slotsUsed(inv),
	}
end

-- Coalesced replication: ten mutations in one frame = one snapshot.
local function queueSync(player: Player)
	local inv = getInventory(player)
	if inv.syncQueued then
		return
	end
	inv.syncQueued = true
	task.defer(function()
		inv.syncQueued = false
		if syncRemote and player.Parent == Players then
			syncRemote:FireClient(player, InventoryService.GetSnapshot(player))
		end
		local onChanged = cfg().OnChanged
		if onChanged then
			task.spawn(onChanged, player)
		end
	end)
end

local function autoUnequipIfGone(player: Player, inv: PlayerInventory)
	for slot, ref in inv.equipped do
		local stillOwned = inv.instances[ref] ~= nil or (inv.stacks[ref] or 0) > 0
		if not stillOwned then
			inv.equipped[slot] = nil
		end
	end
end

-- Dry-run capacity check (slots/weight/stack cap) without mutating.
-- TradeService.CanReceive and shop pre-checks use this so a commit
-- never discovers "inventory full" after taking the other side.
function InventoryService.CanAdd(player: Player, itemId: string, count: number): (boolean, string)
	local def = registry[itemId]
	if not def then
		return false, "unknown_item"
	end
	if type(count) ~= "number" or count ~= math.floor(count) or count < 1 or count > 10000 then
		return false, "bad_count"
	end
	local inv = getInventory(player)
	if totalWeight(inv) + def.Weight * count > (cfg().MaxWeight or 100) then
		return false, "too_heavy"
	end
	if def.Unique then
		if slotsUsed(inv) + count > (cfg().MaxSlots or 40) then
			return false, "no_slots"
		end
	else
		local current = inv.stacks[itemId] or 0
		if current + count > def.MaxStack then
			return false, "stack_full"
		end
		if current == 0 and slotsUsed(inv) + 1 > (cfg().MaxSlots or 40) then
			return false, "no_slots"
		end
	end
	return true, "ok"
end

-- Atomic add: all checks first, then mutation. Returns (ok, reason).
function InventoryService.AddItem(player: Player, itemId: string, count: number, props: { [string]: any }?): (boolean, string)
	local def = registry[itemId]
	if not def then
		return false, "unknown_item"
	end
	if type(count) ~= "number" or count ~= math.floor(count) or count < 1 or count > 10000 then
		return false, "bad_count"
	end
	local inv = getInventory(player)

	if def.Unique then
		if slotsUsed(inv) + count > (cfg().MaxSlots or 40) then
			return false, "no_slots"
		end
		if totalWeight(inv) + def.Weight * count > (cfg().MaxWeight or 100) then
			return false, "too_heavy"
		end
		for _ = 1, count do
			local uid = HttpService:GenerateGUID(false)
			-- Copy props per instance: sharing one table would let an
			-- enchant on one sword silently appear on every copy.
			local ownProps: { [string]: any } = {}
			if props then
				for key, value in props do
					ownProps[key] = value
				end
			end
			inv.instances[uid] = { Uid = uid, ItemId = itemId, Props = ownProps }
		end
	else
		local current = inv.stacks[itemId] or 0
		if current + count > def.MaxStack then
			return false, "stack_full"
		end
		if current == 0 and slotsUsed(inv) + 1 > (cfg().MaxSlots or 40) then
			return false, "no_slots"
		end
		if totalWeight(inv) + def.Weight * count > (cfg().MaxWeight or 100) then
			return false, "too_heavy"
		end
		inv.stacks[itemId] = current + count
	end
	queueSync(player)
	return true, "ok"
end

-- Remove by itemId (stackables) — uniques are removed by uid, see below.
function InventoryService.RemoveItem(player: Player, itemId: string, count: number): (boolean, string)
	if type(count) ~= "number" or count ~= math.floor(count) or count < 1 then
		return false, "bad_count"
	end
	local inv = getInventory(player)
	local current = inv.stacks[itemId] or 0
	if current < count then
		return false, "not_enough"
	end
	if current == count then
		inv.stacks[itemId] = nil
	else
		inv.stacks[itemId] = current - count
	end
	autoUnequipIfGone(player, inv)
	queueSync(player)
	return true, "ok"
end

function InventoryService.RemoveInstance(player: Player, uid: string): (boolean, string)
	local inv = getInventory(player)
	if not inv.instances[uid] then
		return false, "not_owned"
	end
	inv.instances[uid] = nil
	autoUnequipIfGone(player, inv)
	queueSync(player)
	return true, "ok"
end

function InventoryService.Count(player: Player, itemId: string): number
	local inv = getInventory(player)
	local total = inv.stacks[itemId] or 0
	for _, instance in inv.instances do
		if instance.ItemId == itemId then
			total += 1
		end
	end
	return total
end

function InventoryService.HasItem(player: Player, itemId: string, count: number?): boolean
	return InventoryService.Count(player, itemId) >= (count or 1)
end

-- ref is an itemId (stackable) or uid (unique). Slot comes from the def,
-- never from the client — a client asking to equip a sword in "Armor"
-- is either a bug or an exploit; both get the same silent no.
function InventoryService.Equip(player: Player, ref: string): (boolean, string)
	local inv = getInventory(player)
	local itemId: string? = nil
	if inv.instances[ref] then
		itemId = inv.instances[ref].ItemId
	elseif (inv.stacks[ref] or 0) > 0 then
		itemId = ref
	end
	if not itemId then
		return false, "not_owned"
	end
	local def = registry[itemId]
	if not def or not def.EquipSlot then
		return false, "not_equippable"
	end
	inv.equipped[def.EquipSlot] = ref
	queueSync(player)
	return true, "ok"
end

function InventoryService.Unequip(player: Player, slot: string): (boolean, string)
	local inv = getInventory(player)
	if not inv.equipped[slot] then
		return false, "slot_empty"
	end
	inv.equipped[slot] = nil
	queueSync(player)
	return true, "ok"
end

-- Shape matches CombatService's IsEquipped(player, weaponId) callback.
function InventoryService.IsEquipped(player: Player, slot: string, itemId: string): boolean
	local inv = getInventory(player)
	local ref = inv.equipped[slot]
	if not ref then
		return false
	end
	if ref == itemId then
		return true
	end
	local instance = inv.instances[ref]
	return instance ~= nil and instance.ItemId == itemId
end

function InventoryService.GetEquipped(player: Player, slot: string): string?
	return getInventory(player).equipped[slot]
end

-- Persistence: plain JSON-shaped table for DataService profile.Data.
function InventoryService.Serialize(player: Player): { [string]: any }
	local inv = getInventory(player)
	local instances = {}
	for _, instance in inv.instances do
		table.insert(instances, { Uid = instance.Uid, ItemId = instance.ItemId, Props = instance.Props })
	end
	return { Stacks = table.clone(inv.stacks), Instances = instances, Equipped = table.clone(inv.equipped) }
end

function InventoryService.Load(player: Player, saved: any)
	local inv = getInventory(player)
	inv.stacks, inv.instances, inv.equipped = {}, {}, {}
	if type(saved) ~= "table" then
		queueSync(player)
		return
	end
	if type(saved.Stacks) == "table" then
		for itemId, count in saved.Stacks do
			local def = registry[itemId]
			if def and not def.Unique and type(count) == "number" and count > 0 then
				inv.stacks[itemId] = math.min(math.floor(count), def.MaxStack)
			else
				warn(string.format("[InventoryService] dropping invalid saved stack %s x%s for %s", tostring(itemId), tostring(count), player.Name))
			end
		end
	end
	if type(saved.Instances) == "table" then
		for _, entry in saved.Instances do
			if type(entry) == "table" and type(entry.Uid) == "string" and registry[entry.ItemId] then
				inv.instances[entry.Uid] = {
					Uid = entry.Uid,
					ItemId = entry.ItemId,
					Props = if type(entry.Props) == "table" then entry.Props else {},
				}
			else
				warn("[InventoryService] dropping invalid saved instance for " .. player.Name)
			end
		end
	end
	if type(saved.Equipped) == "table" then
		for slot, ref in saved.Equipped do
			if type(slot) == "string" and type(ref) == "string" then
				inv.equipped[slot] = ref
			end
		end
		autoUnequipIfGone(player, inv) -- equipped refs must still be owned
	end
	queueSync(player)
end

-- Client request handler: one remote, action string, hard rate cap.
-- 10 requests/second sustained is already generous for inventory clicks.
local function handleRequest(player: Player, action: any, ref: any, count: any)
	if type(action) ~= "string" or type(ref) ~= "string" or #ref > 128 then
		return
	end
	local inv = getInventory(player)
	local now = os.clock()
	if now - inv.lastRequestAt > 1 then
		inv.requestBurst = 0
		inv.lastRequestAt = now
	end
	inv.requestBurst += 1
	if inv.requestBurst > 10 then
		return -- remote spam: drop silently
	end

	if action == "Equip" then
		InventoryService.Equip(player, ref)
	elseif action == "Unequip" then
		InventoryService.Unequip(player, ref) -- ref = slot name here
	elseif action == "Use" then
		local def = registry[ref]
		local onUse = cfg().OnUse
		if def and def.Usable and onUse and InventoryService.HasItem(player, ref, 1) then
			local ok, consumed = pcall(onUse, player, ref)
			if ok and consumed == true then
				InventoryService.RemoveItem(player, ref, 1)
			end
		end
	elseif action == "Drop" then
		local dropCount = if type(count) == "number" then math.floor(count) else 1
		if dropCount >= 1 and dropCount <= 100 then
			local ok = InventoryService.RemoveItem(player, ref, dropCount)
			local onDrop = cfg().OnDrop
			if ok and onDrop then
				task.spawn(onDrop, player, ref, dropCount)
			end
		end
	end
	-- Unknown actions: ignore. No error reply = no probing oracle.
end

function InventoryService.Init(initConfig: Config)
	assert(not config, "InventoryService.Init() called twice")
	config = initConfig

	if initConfig.CreateRemotes ~= false then
		local remotes = ReplicatedStorage:FindFirstChild("Remotes")
		if not remotes then
			remotes = Instance.new("Folder")
			remotes.Name = "Remotes"
			remotes.Parent = ReplicatedStorage
		end
		syncRemote = Instance.new("RemoteEvent")
		syncRemote.Name = "InventorySync" -- server -> client: Snapshot
		syncRemote.Parent = remotes
		local request = Instance.new("RemoteEvent")
		request.Name = "InventoryRequest" -- client -> server: (action, ref, count?)
		request.Parent = remotes
		request.OnServerEvent:Connect(handleRequest)
	end

	Players.PlayerRemoving:Connect(function(player)
		inventories[player] = nil
	end)
end

return InventoryService
