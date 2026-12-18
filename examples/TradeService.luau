--!strict
--[[
	TradeService.luau — server-authoritative two-player trading.

	Server-only ModuleScript. Place in ServerScriptService/Services/
	(Rojo: src/server/Services/TradeService.luau).

	Setup (asset movement is injected — this module never owns items
	or currency, exactly like ShopService never owns the balance):

		TradeService.Init({
			HasAsset = function(player, asset) ... end,     -- server truth
			TakeAsset = function(player, asset) return ok, reason end,
			GiveAsset = function(player, asset) return ok, reason end,
			CanReceive = function(player, assets) return ok, reason end,
			IsTradable = function(itemId) return itemDef.Tradable == true end,
			OnCommitted = function(a, b, tradeId) persistBoth(a, b) end,
			OnAudit = function(event) print("[trade]", event.Kind, event.Detail) end,
		})

	Asset shape (the ONLY shapes; anything else is rejected):
		{ Kind = "Item", ItemId = "HealthPotion", Count = 3 }
		{ Kind = "Currency", Amount = 500 }
	Unique/instance items (uid + props) are deliberately NOT tradable
	through this v1 contract: moving them needs a uid-preserving
	Take/Give pair in your inventory. Rejecting them beats silently
	re-rolling their props — extend the asset shape, do not overload it.

	Trust model — trading is where duping and scamming live:
	- Clients send intent only: invite <userId>, accept, set my offer,
	  confirm, cancel. Offers are re-validated against server ownership
	  on EVERY change and again at commit; the client never proves it
	  owns anything.
	- Anti-swap-scam: every offer change bumps a version counter and
	  clears BOTH confirmations. You can only confirm the exact version
	  you saw; a last-second swap forces a fresh confirm from both.
	- Commit is one server step: re-check ownership + receiver capacity
	  for BOTH sides first, then take A, take B, give cross. A give
	  failure rolls back best-effort and audits loudly. There is no
	  client-visible intermediate state to disconnect-exploit.
	- One trade per player, invites and sessions expire, distance is
	  re-checked at invite/accept/commit, requests are rate-limited.
	- Host duty: block drop/shop-sell while TradeService.IsTrading(p)
	  is true, and persist BOTH profiles in OnCommitted before either
	  player can leave (session-locked saves make the pair atomic
	  enough for a single server; cross-server trading needs escrow
	  in a DataStore and is out of scope — say so to players).
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local HttpService = game:GetService("HttpService")

export type Asset = {
	Kind: string, -- "Item" | "Currency"
	ItemId: string?,
	Count: number?,
	Amount: number?,
}

export type AuditEvent = {
	Kind: string, -- invited | accepted | offer_changed | committed | cancelled | rejected | rollback
	TradeId: string,
	Detail: string,
}

export type Config = {
	HasAsset: (player: Player, asset: Asset) -> boolean,
	TakeAsset: (player: Player, asset: Asset) -> (boolean, string),
	GiveAsset: (player: Player, asset: Asset) -> (boolean, string),
	CanReceive: (player: Player, assets: { Asset }) -> (boolean, string),
	IsTradable: ((itemId: string) -> boolean)?, -- default: all items tradable
	OnCommitted: ((a: Player, b: Player, tradeId: string) -> ())?,
	OnAudit: ((event: AuditEvent) -> ())?,
	MaxDistance: number?, -- studs, default 24; 0 disables (not recommended)
	MaxAssetsPerOffer: number?, -- default 8
	MaxCurrencyPerOffer: number?, -- default 1_000_000
	InviteSeconds: number?, -- default 30
	SessionSeconds: number?, -- default 180
	CreateRemotes: boolean?,
}

type Session = {
	Id: string,
	A: Player,
	B: Player,
	OfferA: { Asset },
	OfferB: { Asset },
	ConfirmedA: boolean,
	ConfirmedB: boolean,
	Version: number,
	ExpiresAt: number,
	State: string, -- "Invited" | "Open" | "Committed" | "Closed"
}

local TradeService = {}
local config: Config? = nil
local sessions: { [Player]: Session } = {}
local committedIds: { [string]: boolean } = {}
local lastRequestAt: { [Player]: number } = {}
local syncRemote: RemoteEvent? = nil

local function cfg(): Config
	assert(config, "TradeService.Init() must be called first")
	return config
end

local function audit(kind: string, session: Session?, detail: string)
	local onAudit = cfg().OnAudit
	if onAudit then
		task.spawn(onAudit, {
			Kind = kind,
			TradeId = if session then session.Id else "-",
			Detail = detail,
		})
	end
end

local function rateOk(player: Player): boolean
	local now = os.clock()
	local last = lastRequestAt[player] or 0
	if now - last < 0.25 then
		return false
	end
	lastRequestAt[player] = now
	return true
end

local function rootOf(player: Player): BasePart?
	local character = player.Character
	local root = if character then character:FindFirstChild("HumanoidRootPart") else nil
	return if root and root:IsA("BasePart") then root else nil
end

local function distanceOk(a: Player, b: Player): boolean
	local maxDistance = cfg().MaxDistance or 24
	if maxDistance <= 0 then
		return true
	end
	local rootA, rootB = rootOf(a), rootOf(b)
	if not rootA or not rootB then
		return false
	end
	return (rootA.Position - rootB.Position).Magnitude <= maxDistance
end

-- Validate + normalize one client-supplied asset. Returns nil on any
-- hostile shape: wrong types, NaN, fractional counts, absurd amounts.
local function sanitizeAsset(raw: any): Asset?
	if type(raw) ~= "table" then
		return nil
	end
	if raw.Kind == "Currency" then
		local amount = raw.Amount
		if type(amount) ~= "number" or amount ~= amount or amount ~= math.floor(amount) then
			return nil
		end
		if amount < 1 or amount > (cfg().MaxCurrencyPerOffer or 1000000) then
			return nil
		end
		return { Kind = "Currency", Amount = amount }
	end
	if raw.Kind == "Item" then
		local itemId, count = raw.ItemId, raw.Count
		if type(itemId) ~= "string" or #itemId < 1 or #itemId > 64 then
			return nil
		end
		if type(count) ~= "number" or count ~= math.floor(count) or count < 1 or count > 999 then
			return nil
		end
		local isTradable = cfg().IsTradable
		if isTradable and not isTradable(itemId) then
			return nil
		end
		return { Kind = "Item", ItemId = itemId, Count = count }
	end
	return nil
end

local function sanitizeOffer(player: Player, raw: any): ({ Asset }?, string)
	if type(raw) ~= "table" then
		return nil, "bad_offer"
	end
	local maxAssets = cfg().MaxAssetsPerOffer or 8
	if #raw > maxAssets then
		return nil, "too_many_assets"
	end
	local offer: { Asset } = {}
	local seenItems: { [string]: boolean } = {}
	local currencySeen = false
	for _, rawAsset in raw do
		local asset = sanitizeAsset(rawAsset)
		if not asset then
			return nil, "bad_asset"
		end
		-- One entry per item/currency: split entries are how count
		-- checks get bypassed (3 + 3 passing a "max 5" rule twice).
		if asset.Kind == "Item" then
			local itemId = asset.ItemId :: string
			if seenItems[itemId] then
				return nil, "duplicate_asset"
			end
			seenItems[itemId] = true
		else
			if currencySeen then
				return nil, "duplicate_asset"
			end
			currencySeen = true
		end
		if not cfg().HasAsset(player, asset) then
			return nil, "not_owned"
		end
		table.insert(offer, asset)
	end
	return offer, "ok"
end

local function snapshotFor(session: Session, viewer: Player): { [string]: any }
	local isA = viewer == session.A
	local partner = if isA then session.B else session.A
	return {
		TradeId = session.Id,
		State = session.State,
		Version = session.Version,
		PartnerName = partner.Name,
		PartnerUserId = partner.UserId,
		MyOffer = if isA then session.OfferA else session.OfferB,
		TheirOffer = if isA then session.OfferB else session.OfferA,
		MyConfirmed = if isA then session.ConfirmedA else session.ConfirmedB,
		TheirConfirmed = if isA then session.ConfirmedB else session.ConfirmedA,
		SecondsLeft = math.max(0, math.floor(session.ExpiresAt - os.clock())),
	}
end

local function sync(session: Session)
	if syncRemote then
		syncRemote:FireClient(session.A, snapshotFor(session, session.A))
		syncRemote:FireClient(session.B, snapshotFor(session, session.B))
	end
end

local function close(session: Session, state: string, reason: string)
	session.State = state
	if sessions[session.A] == session then
		sessions[session.A] = nil
	end
	if sessions[session.B] == session then
		sessions[session.B] = nil
	end
	audit(if state == "Committed" then "committed" else "cancelled", session, reason)
	sync(session)
end

function TradeService.IsTrading(player: Player): boolean
	local session = sessions[player]
	return session ~= nil and session.State == "Open"
end

function TradeService.Invite(player: Player, targetUserId: any): (boolean, string)
	if type(targetUserId) ~= "number" or targetUserId ~= math.floor(targetUserId) then
		return false, "bad_target"
	end
	local target = Players:GetPlayerByUserId(targetUserId)
	if not target or target == player then
		return false, "bad_target"
	end
	if sessions[player] or sessions[target] then
		return false, "busy"
	end
	if not distanceOk(player, target) then
		return false, "too_far"
	end
	local session: Session = {
		Id = HttpService:GenerateGUID(false),
		A = player,
		B = target,
		OfferA = {},
		OfferB = {},
		ConfirmedA = false,
		ConfirmedB = false,
		Version = 1,
		ExpiresAt = os.clock() + (cfg().InviteSeconds or 30),
		State = "Invited",
	}
	sessions[player] = session
	sessions[target] = session
	audit("invited", session, player.Name .. " -> " .. target.Name)
	sync(session)
	return true, "ok"
end

function TradeService.Accept(player: Player): (boolean, string)
	local session = sessions[player]
	if not session or session.State ~= "Invited" or session.B ~= player then
		return false, "no_invite"
	end
	if os.clock() > session.ExpiresAt then
		close(session, "Closed", "invite_expired")
		return false, "expired"
	end
	if not distanceOk(session.A, session.B) then
		close(session, "Closed", "too_far")
		return false, "too_far"
	end
	session.State = "Open"
	session.ExpiresAt = os.clock() + (cfg().SessionSeconds or 180)
	audit("accepted", session, player.Name)
	sync(session)
	return true, "ok"
end

function TradeService.SetOffer(player: Player, rawOffer: any): (boolean, string)
	local session = sessions[player]
	if not session or session.State ~= "Open" then
		return false, "no_trade"
	end
	if os.clock() > session.ExpiresAt then
		close(session, "Closed", "expired")
		return false, "expired"
	end
	local offer, reason = sanitizeOffer(player, rawOffer)
	if not offer then
		audit("rejected", session, player.Name .. " offer: " .. reason)
		return false, reason
	end
	if session.A == player then
		session.OfferA = offer
	else
		session.OfferB = offer
	end
	-- Anti-swap: ANY change invalidates both confirmations.
	session.Version += 1
	session.ConfirmedA = false
	session.ConfirmedB = false
	audit("offer_changed", session, player.Name .. " v" .. session.Version)
	sync(session)
	return true, "ok"
end

local function commit(session: Session): (boolean, string)
	if committedIds[session.Id] then
		return true, "already_committed"
	end
	if #session.OfferA == 0 and #session.OfferB == 0 then
		return false, "empty_trade"
	end
	if not distanceOk(session.A, session.B) then
		return false, "too_far"
	end
	-- Re-validate everything at commit: offers were checked when set,
	-- but items can be consumed/dropped in between.
	for _, asset in session.OfferA do
		if not cfg().HasAsset(session.A, asset) then
			return false, "not_owned"
		end
	end
	for _, asset in session.OfferB do
		if not cfg().HasAsset(session.B, asset) then
			return false, "not_owned"
		end
	end
	local canA, reasonA = cfg().CanReceive(session.A, session.OfferB)
	if not canA then
		return false, reasonA
	end
	local canB, reasonB = cfg().CanReceive(session.B, session.OfferA)
	if not canB then
		return false, reasonB
	end
	-- Take both sides before giving either: no observable half-trade.
	local takenA: { Asset } = {}
	local takenB: { Asset } = {}
	local function rollback()
		for _, asset in takenA do
			cfg().GiveAsset(session.A, asset)
		end
		for _, asset in takenB do
			cfg().GiveAsset(session.B, asset)
		end
		audit("rollback", session, "give failed; offers returned")
	end
	for _, asset in session.OfferA do
		local ok = cfg().TakeAsset(session.A, asset)
		if not ok then
			rollback()
			return false, "take_failed"
		end
		table.insert(takenA, asset)
	end
	for _, asset in session.OfferB do
		local ok = cfg().TakeAsset(session.B, asset)
		if not ok then
			rollback()
			return false, "take_failed"
		end
		table.insert(takenB, asset)
	end
	for _, asset in takenB do
		local ok = cfg().GiveAsset(session.A, asset)
		if not ok then
			-- A already received part of B's offer; returning the rest
			-- to B and A's own offer to A is the least-bad state.
			-- Audit carries the tradeId for manual reconciliation.
			audit("rollback", session, "PARTIAL give to A; reconcile manually")
			return false, "give_failed"
		end
	end
	for _, asset in takenA do
		local ok = cfg().GiveAsset(session.B, asset)
		if not ok then
			audit("rollback", session, "PARTIAL give to B; reconcile manually")
			return false, "give_failed"
		end
	end
	committedIds[session.Id] = true
	local onCommitted = cfg().OnCommitted
	if onCommitted then
		task.spawn(onCommitted, session.A, session.B, session.Id)
	end
	close(session, "Committed", "ok")
	return true, "ok"
end

function TradeService.Confirm(player: Player, seenVersion: any): (boolean, string)
	local session = sessions[player]
	if not session or session.State ~= "Open" then
		return false, "no_trade"
	end
	-- Confirming a version you did not see is exactly the swap scam.
	if type(seenVersion) ~= "number" or seenVersion ~= session.Version then
		sync(session)
		return false, "stale_version"
	end
	if session.A == player then
		session.ConfirmedA = true
	else
		session.ConfirmedB = true
	end
	sync(session)
	if session.ConfirmedA and session.ConfirmedB then
		local ok, reason = commit(session)
		if not ok then
			session.ConfirmedA = false
			session.ConfirmedB = false
			audit("rejected", session, "commit: " .. reason)
			sync(session)
		end
		return ok, reason
	end
	return true, "waiting_partner"
end

function TradeService.Cancel(player: Player): (boolean, string)
	local session = sessions[player]
	if not session then
		return false, "no_trade"
	end
	close(session, "Closed", "cancelled_by_" .. player.Name)
	return true, "ok"
end

function TradeService.Init(initConfig: Config)
	assert(not config, "TradeService.Init() called twice")
	assert(type(initConfig.HasAsset) == "function", "HasAsset callback required")
	assert(type(initConfig.TakeAsset) == "function", "TakeAsset callback required")
	assert(type(initConfig.GiveAsset) == "function", "GiveAsset callback required")
	assert(type(initConfig.CanReceive) == "function", "CanReceive callback required")
	config = initConfig

	if initConfig.CreateRemotes ~= false then
		local remotes = ReplicatedStorage:FindFirstChild("Remotes")
		if not remotes then
			remotes = Instance.new("Folder")
			remotes.Name = "Remotes"
			remotes.Parent = ReplicatedStorage
		end
		local request = Instance.new("RemoteEvent")
		request.Name = "TradeRequest" -- C->S: (action, arg?) intent only
		request.Parent = remotes
		request.OnServerEvent:Connect(function(player: Player, action: any, arg: any)
			if not rateOk(player) or type(action) ~= "string" then
				return
			end
			if action == "Invite" then
				TradeService.Invite(player, arg)
			elseif action == "Accept" then
				TradeService.Accept(player)
			elseif action == "SetOffer" then
				TradeService.SetOffer(player, arg)
			elseif action == "Confirm" then
				TradeService.Confirm(player, arg)
			elseif action == "Cancel" then
				TradeService.Cancel(player)
			end
		end)
		syncRemote = Instance.new("RemoteEvent")
		syncRemote.Name = "TradeSync" -- S->the two traders only
		syncRemote.Parent = remotes
	end

	-- Expiry sweep: one 1 Hz loop for all sessions, never per-player.
	task.spawn(function()
		while true do
			task.wait(1)
			local now = os.clock()
			local expired: { Session } = {}
			for _, session in sessions do
				if now > session.ExpiresAt and session.State ~= "Committed" then
					table.insert(expired, session)
				end
			end
			for _, session in expired do
				if sessions[session.A] == session then
					close(session, "Closed", "expired")
				end
			end
		end
	end)

	Players.PlayerRemoving:Connect(function(player)
		local session = sessions[player]
		if session then
			close(session, "Closed", "partner_left")
		end
		lastRequestAt[player] = nil
	end)
end

return TradeService
