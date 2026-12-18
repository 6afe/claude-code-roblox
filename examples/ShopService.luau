--!strict
--[[
	ShopService.luau — server-authoritative shop + Robux purchases.

	Server-only ModuleScript. Place in ServerScriptService/Services/
	(Rojo: src/server/Services/ShopService.luau).

	Setup:
		local ShopService = require(ServerScriptService.Services.ShopService)
		ShopService.Init({
			CurrencyName = "Coins",
			-- Balance lives in DataService profile; ShopService never owns it:
			GetBalance = function(player) return DataService.Get(player).Data.Coins end,
			AddBalance = function(player, delta)
				local profile = DataService.Get(player)
				profile.Data.Coins += delta
				DataService.Save(player) -- persist money moves promptly
			end,
			GrantItem = function(player, itemId, count, grantId)
				-- MUST be idempotent by grantId for Robux grants (see below).
				return InventoryService.AddItem(player, itemId, count)
			end,
			OnAudit = function(event) print("[shop]", event.Kind, event.PlayerName, event.Detail) end,
		})
		ShopService.RegisterCoinItem("Potion", { Price = 50, ItemId = "Potion", Count = 1 })
		ShopService.RegisterDeveloperProduct(123456789, { ItemId = "CoinPackSmall", Coins = 500 })
		ShopService.RegisterGamepass(987654321, { PerkId = "VIP" })

	Trust model:
	- Prices exist ONLY in this server catalog. The client sends an itemId;
	  a client sending price=1 has nowhere to put it. Quantity is bounded.
	- Coin purchases carry a client requestId used as an idempotency key:
	  double-click / retry / remote-spam of the same request charges once.
	- Grant failure after charging refunds automatically. Charge-then-grant
	  with refund beats grant-then-charge (which dupes on crash).

	ProcessReceipt — read this before touching it:
	- MarketplaceService.ProcessReceipt is a SINGLE global callback. This
	  module assigns it in Init. If anything else in your game also assigns
	  it, one of you silently wins and purchases vanish. Search your codebase.
	- Roblox retries receipts until you return PurchaseGranted. Therefore
	  granting MUST be idempotent: the same PurchaseId may arrive twice
	  (retry, server crash after grant, player rejoins another server).
	  Flow here: check processed-set -> grant (idempotent by PurchaseId via
	  your GrantItem/grantId or the built-in coin path) -> persist receipt ->
	  return PurchaseGranted. If persistence fails, return NotProcessedYet
	  and Roblox retries; the idempotent grant makes the retry harmless.
	- Receipt persistence defaults to a dedicated DataStore keyed per player
	  (capped list). In Studio, receipts are simulated in-memory only.
	- Unknown productId: return NotProcessedYet, never PurchaseGranted —
	  granting nothing while telling Roblox "done" eats the player's Robux.
	- Gamepasses are ownership, not receipts: check UserOwnsGamePassAsync
	  server-side (cached), grant the perk idempotently, never trust a
	  client claim of ownership.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local MarketplaceService = game:GetService("MarketplaceService")
local DataStoreService = game:GetService("DataStoreService")
local RunService = game:GetService("RunService")

export type CoinItem = { Price: number, ItemId: string, Count: number }
export type DevProduct = { ItemId: string?, Count: number?, Coins: number? }
export type Gamepass = { PerkId: string }

export type AuditEvent = {
	Kind: string, -- coin_purchase | coin_refund | receipt_granted | receipt_retry | gamepass_granted | rejected
	PlayerName: string,
	UserId: number,
	Detail: string,
	At: number,
}

export type Config = {
	CurrencyName: string?,
	GetBalance: (player: Player) -> number,
	AddBalance: (player: Player, delta: number) -> (), -- delta may be negative (charge)
	GrantItem: (player: Player, itemId: string, count: number, grantId: string) -> (boolean, string),
	GrantPerk: ((player: Player, perkId: string) -> ())?, -- gamepasses; must be idempotent
	OnAudit: ((event: AuditEvent) -> ())?,
	ReceiptStoreName: string?, -- default "ProcessedReceipts_v1"
	CreateRemotes: boolean?, -- default true
}

local ShopService = {}

local coinItems: { [string]: CoinItem } = {}
local devProducts: { [number]: DevProduct } = {}
local gamepasses: { [number]: Gamepass } = {}
local config: Config? = nil

-- Idempotency + abuse state (per server session).
local seenRequests: { [Player]: { [string]: number } } = {} -- requestId -> time
local lastRequestAt: { [Player]: number } = {}
local requestBurst: { [Player]: number } = {}
local processedReceipts: { [number]: { [string]: boolean } } = {} -- userId -> purchaseId set (cache)
local gamepassCache: { [Player]: { [number]: boolean } } = {}

local function cfg(): Config
	assert(config, "ShopService.Init() must be called first")
	return config :: Config
end

local function audit(kind: string, player: Player, detail: string)
	local onAudit = cfg().OnAudit
	if onAudit then
		task.spawn(onAudit, {
			Kind = kind,
			PlayerName = player.Name,
			UserId = player.UserId,
			Detail = detail,
			At = os.time(),
		})
	end
end

function ShopService.RegisterCoinItem(shopId: string, item: CoinItem)
	assert(type(shopId) == "string" and #shopId > 0, "shopId required")
	assert(item.Price >= 0 and item.Count >= 1, "Price >= 0, Count >= 1")
	coinItems[shopId] = item
end

function ShopService.RegisterDeveloperProduct(productId: number, product: DevProduct)
	assert(type(productId) == "number" and productId > 0, "productId must be a real Developer Product id")
	assert(product.ItemId or product.Coins, "product must grant an item and/or coins")
	devProducts[productId] = product
end

function ShopService.RegisterGamepass(gamepassId: number, pass: Gamepass)
	assert(type(gamepassId) == "number" and gamepassId > 0, "gamepassId must be a real Game Pass id")
	gamepasses[gamepassId] = pass
end

-- Rate cap shared by shop remotes: bursts of clicks are human, 20/sec is not.
local function rateOk(player: Player): boolean
	local now = os.clock()
	if now - (lastRequestAt[player] or 0) > 1 then
		requestBurst[player] = 0
		lastRequestAt[player] = now
	end
	requestBurst[player] = (requestBurst[player] or 0) + 1
	return requestBurst[player] <= 20
end

--[[
	Coin purchase. Returns (ok, reason). The order is the security:
	validate -> idempotency -> balance -> charge -> grant -> refund on failure.
]]
function ShopService.BuyWithCurrency(player: Player, shopId: any, quantity: any, requestId: any): (boolean, string)
	if type(shopId) ~= "string" or #shopId > 64 then
		return false, "bad_item"
	end
	local qty = if quantity == nil then 1 else quantity
	if type(qty) ~= "number" or qty ~= math.floor(qty) or qty < 1 or qty > 99 then
		return false, "bad_quantity"
	end
	if type(requestId) ~= "string" or #requestId == 0 or #requestId > 64 then
		return false, "bad_request_id"
	end
	local item = coinItems[shopId]
	if not item then
		return false, "unknown_item"
	end
	if not rateOk(player) then
		return false, "rate_limited"
	end

	-- Idempotency: same requestId = same purchase, charged once. The client
	-- generates a GUID per click-intent and reuses it on retry.
	local seen = seenRequests[player]
	if not seen then
		seen = {}
		seenRequests[player] = seen
	end
	if seen[requestId] then
		return true, "duplicate_request_ignored"
	end

	local totalPrice = item.Price * qty -- server price, always
	local balanceOk, balance = pcall(cfg().GetBalance, player)
	if not balanceOk or type(balance) ~= "number" then
		return false, "balance_unavailable" -- e.g. profile not loaded yet
	end
	if balance < totalPrice then
		return false, "insufficient_funds"
	end

	seen[requestId] = os.clock()
	-- Bound the idempotency cache (entries only need to outlive retries).
	local count = 0
	for id, at in seen do
		count += 1
		if os.clock() - at > 300 then
			seen[id] = nil
			count -= 1
		end
	end
	if count > 256 then
		table.clear(seen)
		seen[requestId] = os.clock()
	end

	cfg().AddBalance(player, -totalPrice)
	local grantOk, granted, reason = pcall(cfg().GrantItem, player, item.ItemId, item.Count * qty, "coin:" .. requestId)
	if not grantOk or granted ~= true then
		cfg().AddBalance(player, totalPrice) -- refund: never keep money for undelivered goods
		audit("coin_refund", player, string.format("%s x%d refunded %d (%s)", shopId, qty, totalPrice, tostring(reason)))
		return false, "grant_failed_refunded"
	end
	audit("coin_purchase", player, string.format("%s x%d for %d %s", shopId, qty, totalPrice, cfg().CurrencyName or "Coins"))
	return true, "ok"
end

-- ---------------------------------------------------------------------------
-- Receipt persistence: per-player capped list in its own DataStore.
-- UpdateAsync append; the cap (200) is far beyond retry horizons — Roblox
-- stops retrying once PurchaseGranted is returned, so old ids can age out.
-- ---------------------------------------------------------------------------
local receiptStore: any = nil
local function receiptKey(userId: number): string
	return "receipts_" .. tostring(userId)
end

local function loadProcessed(userId: number): { [string]: boolean }
	if processedReceipts[userId] then
		return processedReceipts[userId]
	end
	local set: { [string]: boolean } = {}
	if receiptStore then
		local ok, list = pcall(function()
			return receiptStore:GetAsync(receiptKey(userId))
		end)
		if ok and type(list) == "table" then
			for _, purchaseId in list do
				set[tostring(purchaseId)] = true
			end
		elseif not ok then
			warn("[ShopService] receipt load failed for user " .. userId .. ": " .. tostring(list))
		end
	end
	processedReceipts[userId] = set
	return set
end

local function persistReceipt(userId: number, purchaseId: string): boolean
	local set = loadProcessed(userId)
	set[purchaseId] = true
	if not receiptStore then
		return true -- Studio in-memory mode
	end
	local ok, err = pcall(function()
		receiptStore:UpdateAsync(receiptKey(userId), function(old: any)
			local list: { string } = if type(old) == "table" then old else {}
			if not table.find(list, purchaseId) then
				table.insert(list, purchaseId)
			end
			while #list > 200 do
				table.remove(list, 1)
			end
			return list
		end)
	end)
	if not ok then
		warn("[ShopService] receipt persist failed: " .. tostring(err))
	end
	return ok
end

local function processReceipt(receiptInfo: { [string]: any }): Enum.ProductPurchaseDecision
	local player = Players:GetPlayerByUserId(receiptInfo.PlayerId)
	if not player then
		return Enum.ProductPurchaseDecision.NotProcessedYet -- retry when they rejoin
	end
	local product = devProducts[receiptInfo.ProductId]
	if not product then
		warn(string.format("[ShopService] receipt for UNREGISTERED product %s — not granting, check catalog", tostring(receiptInfo.ProductId)))
		return Enum.ProductPurchaseDecision.NotProcessedYet
	end
	local purchaseId = tostring(receiptInfo.PurchaseId)
	if loadProcessed(player.UserId)[purchaseId] then
		return Enum.ProductPurchaseDecision.PurchaseGranted -- already done; stop retries
	end

	-- Grant first (idempotent by purchaseId), persist second, confirm last.
	if product.Coins and product.Coins > 0 then
		-- Coin grants cannot self-dedupe through AddBalance, so the receipt
		-- record IS the dedupe: persist before granting coins. The tiny
		-- crash window (persisted, coins not yet added) is covered by the
		-- audit event + manual grant; double-granting currency is worse.
		if not persistReceipt(player.UserId, purchaseId) then
			return Enum.ProductPurchaseDecision.NotProcessedYet
		end
		cfg().AddBalance(player, product.Coins)
		audit("receipt_granted", player, string.format("product %d: +%d coins (%s)", receiptInfo.ProductId, product.Coins, purchaseId))
		return Enum.ProductPurchaseDecision.PurchaseGranted
	end

	local grantOk, granted, reason = pcall(
		cfg().GrantItem,
		player,
		product.ItemId :: string,
		product.Count or 1,
		"receipt:" .. purchaseId
	)
	if not grantOk or granted ~= true then
		audit("receipt_retry", player, string.format("product %d grant failed (%s), will retry", receiptInfo.ProductId, tostring(reason)))
		return Enum.ProductPurchaseDecision.NotProcessedYet
	end
	if not persistReceipt(player.UserId, purchaseId) then
		-- Granted but unrecorded: retry will re-grant, which is exactly why
		-- GrantItem must dedupe by grantId for Robux products.
		return Enum.ProductPurchaseDecision.NotProcessedYet
	end
	audit("receipt_granted", player, string.format("product %d: %s x%d (%s)", receiptInfo.ProductId, tostring(product.ItemId), product.Count or 1, purchaseId))
	return Enum.ProductPurchaseDecision.PurchaseGranted
end

-- Gamepasses: ownership checked server-side, cached per session, perk
-- granted idempotently (safe to call on every join and after purchase).
function ShopService.CheckGamepasses(player: Player)
	local grantPerk = cfg().GrantPerk
	if not grantPerk then
		return
	end
	gamepassCache[player] = gamepassCache[player] or {}
	for gamepassId, pass in gamepasses do
		if gamepassCache[player][gamepassId] == nil then
			local ok, owns = pcall(function()
				return MarketplaceService:UserOwnsGamePassAsync(player.UserId, gamepassId)
			end)
			gamepassCache[player][gamepassId] = ok and owns == true
		end
		if gamepassCache[player][gamepassId] then
			task.spawn(grantPerk, player, pass.PerkId)
		end
	end
end

function ShopService.OwnsGamepass(player: Player, gamepassId: number): boolean
	local cache = gamepassCache[player]
	return cache ~= nil and cache[gamepassId] == true
end

function ShopService.Init(initConfig: Config)
	assert(not config, "ShopService.Init() called twice — ProcessReceipt must have exactly one owner")
	assert(type(initConfig.GetBalance) == "function" and type(initConfig.AddBalance) == "function", "balance callbacks required")
	assert(type(initConfig.GrantItem) == "function", "GrantItem callback required")
	config = initConfig

	if RunService:IsStudio() then
		warn("[ShopService] Studio: receipt persistence is in-memory; test purchases grant but do not persist.")
	else
		receiptStore = DataStoreService:GetDataStore(initConfig.ReceiptStoreName or "ProcessedReceipts_v1")
	end

	MarketplaceService.ProcessReceipt = processReceipt
	MarketplaceService.PromptGamePassPurchaseFinished:Connect(function(player: Player, gamepassId: number, purchased: boolean)
		if purchased and gamepasses[gamepassId] then
			-- Do not trust the event alone: re-verify ownership server-side.
			if gamepassCache[player] then
				gamepassCache[player][gamepassId] = nil
			end
			ShopService.CheckGamepasses(player)
			audit("gamepass_granted", player, "gamepass " .. tostring(gamepassId))
		end
	end)
	Players.PlayerAdded:Connect(function(player)
		task.spawn(ShopService.CheckGamepasses, player)
	end)

	if initConfig.CreateRemotes ~= false then
		local remotes = ReplicatedStorage:FindFirstChild("Remotes")
		if not remotes then
			remotes = Instance.new("Folder")
			remotes.Name = "Remotes"
			remotes.Parent = ReplicatedStorage
		end
		local buy = Instance.new("RemoteEvent")
		buy.Name = "ShopBuyWithCurrency" -- client: (shopId, quantity, requestId)
		buy.Parent = remotes
		buy.OnServerEvent:Connect(function(player: Player, shopId: any, quantity: any, requestId: any)
			local ok, reason = ShopService.BuyWithCurrency(player, shopId, quantity, requestId)
			-- Result goes only to the buyer; reason codes are safe to show
			-- (insufficient_funds etc. reveal nothing an exploiter can use).
			local result = remotes:FindFirstChild("ShopBuyResult")
			if result and result:IsA("RemoteEvent") then
				result:FireClient(player, ok, reason)
			end
		end)
		local resultRemote = Instance.new("RemoteEvent")
		resultRemote.Name = "ShopBuyResult"
		resultRemote.Parent = remotes
		local prompt = Instance.new("RemoteEvent")
		prompt.Name = "ShopPromptPurchase" -- client: ("product"|"gamepass", id) — catalog-checked
		prompt.Parent = remotes
		prompt.OnServerEvent:Connect(function(player: Player, kind: any, id: any)
			if type(id) ~= "number" or not rateOk(player) then
				return
			end
			-- Only prompt for ids in the server catalog: the client cannot
			-- make your game prompt purchases for arbitrary products.
			if kind == "product" and devProducts[id] then
				MarketplaceService:PromptProductPurchase(player, id)
			elseif kind == "gamepass" and gamepasses[id] then
				MarketplaceService:PromptGamePassPurchase(player, id)
			end
		end)
	end

	Players.PlayerRemoving:Connect(function(player)
		seenRequests[player] = nil
		lastRequestAt[player] = nil
		requestBurst[player] = nil
		gamepassCache[player] = nil
		-- processedReceipts cache is keyed by UserId and intentionally kept
		-- for the server session (receipt retries can arrive after leave).
	end)
end

return ShopService
