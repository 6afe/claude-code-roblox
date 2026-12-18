---
name: roblox-monetization
description: Roblox monetization done correctly and ethically — gamepasses vs developer products, ProcessReceipt handling without losing purchases, receipt persistence, analytics funnels, and policy-compliant design with no predatory dark patterns. Use when adding purchases, gamepasses, in-game currency, or reviewing monetization code and shop design.
---

# Roblox Monetization

## Execution contract (medium-effort proof) — mandatory, read first

This workflow is built to survive **medium effort**: effort changes how
deep each step goes, never which steps exist. A shorter answer that
skips a step is a failed answer, not an efficient one.

### Default parameters (fill before starting; user values override)

| Parameter | Default |
|---|---|
| Product rule | cosmetic/convenience/time, never pay-to-win power |
| Odds | disclosed wherever paid randomness exists |
| Receipt rule | idempotent on PurchaseId, persist before PurchaseGranted, NotProcessedYet on any failure |
| Pricing | anchored to session value, regional pricing left automatic |

### Numbered checklist (execute in order; do not reorder or merge)

1. [ ] Choose product type by the fairness test
2. [ ] Implement ProcessReceipt in the only correct shape
3. [ ] Design shop UX without dark patterns (clear price, confirm, balance-after)
4. [ ] Define analytics funnel events
5. [ ] Run pricing sanity numbers
6. [ ] Complete the checklist incl. free-player path stated explicitly

### Anti-skip rules

1. State the filled defaults and every assumption up front; ask a
   question only when a required input has no safe default and guessing
   could lose data, spend currency, or copy protected design.
2. Check a box only with evidence: `file:line`, a computed number, a
   command/test output, or the produced artifact itself. "Done" with no
   evidence counts as unchecked.
3. `N/A` is allowed only for: Analytics rows only for a pre-launch prototype with no live economy (say so). Every other unchecked box makes
   the result **INCOMPLETE** — say so in the first line.
4. **GATE:** Hidden odds, fake scarcity, non-idempotent receipt, or grant-before-persist = FAIL; no stated free-player path = INCOMPLETE
5. End with a checklist status table (`Step | PASS/FAIL/N-A | Evidence`)
   plus an `Unverified:` line naming what never ran. If the gate fails,
   lead with FAIL/INCOMPLETE/BLOCKED and the next concrete fix; never
   call the work done, ready, or proven beyond the evidence.
6. Never substitute a summary for the artifact: code, tables, numbers,
   and file paths the checklist asks for must actually appear.


## When to use

Adding or reviewing anything players pay Robux for: gamepasses, developer
products (consumables, currency packs, revives), subscriptions, shop UI, or
the analytics around them. Also when a purchase "didn't arrive" — that is
almost always a `ProcessReceipt` bug.

## Choosing the product type

| Type | Use for | Ownership check |
|---|---|---|
| **Gamepass** | Permanent unlocks: VIP, 2× coins forever, extra slots | `MarketplaceService:UserOwnsGamePassAsync` + cache; listen to `PromptGamePassPurchaseFinished` |
| **Developer product** | Consumables & repeatable: coin packs, revives, boosts | Receipt flow via `ProcessReceipt` (below) — no ownership to check |
| **Subscription** | Recurring perks with monthly renewal | `MarketplaceService:GetUserSubscriptionDetailsAsync` / status changed events |

Rules of thumb: if it can be bought twice, it's a developer product. If
owning it is a boolean forever, it's a gamepass. Never sell a gamepass and
also grant its perks from a dev product — support tickets multiply.

## ProcessReceipt: the only correct shape

`MarketplaceService.ProcessReceipt` is called by Roblox for every developer
product purchase, possibly multiple times for the same receipt, possibly in
a different server, possibly after the player left. The contract:

1. Grant the item **idempotently** (the same `PurchaseId` must never grant
   twice).
2. Persist the grant (or the processed PurchaseId) to a DataStore.
3. Only then return `Enum.ProductPurchaseDecision.PurchaseGranted`.
4. If anything fails, return `NotProcessedYet` — Roblox will retry the
   receipt on a later join. Returning `PurchaseGranted` before persisting
   is how players pay and receive nothing.

```lua
--!strict
local MarketplaceService = game:GetService("MarketplaceService")
local Players = game:GetService("Players")

-- Catalog is server-side truth. Never trust client-sent amounts.
local PRODUCTS: { [number]: { Coins: number } } = {
	[123456789] = { Coins = 500 },   -- dev product id -> grant
	[123456790] = { Coins = 1200 },
}

local function processReceipt(receiptInfo: { [string]: any }): Enum.ProductPurchaseDecision
	local player = Players:GetPlayerByUserId(receiptInfo.PlayerId)
	if not player then
		-- Player left; Roblox retries next session. Do not grant into the void.
		return Enum.ProductPurchaseDecision.NotProcessedYet
	end

	local product = PRODUCTS[receiptInfo.ProductId]
	if not product then
		warn(`Unknown product {receiptInfo.ProductId} in receipt {receiptInfo.PurchaseId}`)
		return Enum.ProductPurchaseDecision.NotProcessedYet
	end

	-- PlayerDataService:GrantPurchase must be idempotent on PurchaseId and
	-- must persist before returning true. See the roblox-luau skill for
	-- session-locked profile patterns.
	local granted = PlayerDataService:GrantPurchase(player, receiptInfo.PurchaseId, function(profile)
		profile.Data.Coins += product.Coins
	end)

	if granted then
		return Enum.ProductPurchaseDecision.PurchaseGranted
	end
	return Enum.ProductPurchaseDecision.NotProcessedYet
end

MarketplaceService.ProcessReceipt = processReceipt
```

Idempotent grant sketch (inside the profile/session-lock layer):

```lua
-- Returns true only when the grant is durably recorded.
function PlayerDataService:GrantPurchase(player, purchaseId, apply)
	local profile = self:GetProfile(player)
	if not profile then return false end
	if profile.Data.ProcessedPurchases[purchaseId] then
		return true -- already granted and saved; safe to acknowledge again
	end
	apply(profile)
	profile.Data.ProcessedPurchases[purchaseId] = os.time()
	return profile:Save() -- true only on confirmed write
end
```

Operational details that matter:

- **One** `ProcessReceipt` callback per game. Multiple scripts assigning it
  silently overwrite each other — a classic "purchases stopped working".
- Prune `ProcessedPurchases` entries older than ~30 days to bound profile
  size; Roblox does not retry receipts forever.
- Test with real purchases in a private server using small prices, and test
  the failure paths: leave mid-purchase, server shutdown during grant,
  duplicate receipt delivery.
- Log every receipt outcome (PurchaseId, product, result) to your analytics
  or at minimum `warn` — when a player reports a missing purchase, logs are
  the difference between a refund and an argument.
- Gamepass perks: check ownership on join, cache it, and re-check on
  `PromptGamePassPurchaseFinished`. Handle the API failing (retry; default
  to not-owned, never to owned).

## Shop design that converts without dark patterns

Ethical monetization is also good business: Roblox's audience includes many
minors, platform policy prohibits deceptive practices, and trust compounds.

Do:

- Show exact contents and price before purchase; show Robux price from
  `MarketplaceService:GetProductInfo`, never hardcoded (prices change,
  regional pricing exists).
- Make the free path genuinely playable; sell convenience, cosmetics, and
  acceleration — not the ability to play at all.
- Clear value ladder: each tier's per-Robux value visible and honest.
- Confirm dialogs for large purchases; easy to find owned items; restore/
  re-grant flow that just works.
- First-purchase offers that are actually first-purchase-only and labeled
  with real expiry if they expire.

Never:

- Fake countdowns, fake "was 10,000 Robux" strikethroughs, or scarcity that
  resets on rejoin.
- Randomized paid rewards without disclosing odds where required — check
  current Roblox policy on paid random items and regional rules; disclose
  probabilities in UI regardless, it builds trust.
- Obstructed close buttons, accidental-purchase traps, or purchase prompts
  fired from gameplay buttons players spam (jump/attack).
- Selling advantages that break competitive integrity in ranked play without
  disclosure; pay-to-win resentment kills retention faster than it monetizes.
- Targeting spending pressure at kids: no "your friends all bought this"
  guilt mechanics, no loss-framed streaks tied to payment.

## Analytics funnels

Instrument the funnel, then improve the biggest drop-off — in this order:

1. `shop_opened` → 2. `product_viewed` → 3. `purchase_prompted` →
   4. `purchase_finished (success/cancelled)` → 5. `grant_delivered`

Track per product, per placement (which button/menu), new vs returning
player, and platform. Key ratios: prompt→success (price/trust friction),
view→prompt (offer clarity), first-purchase conversion, repeat purchase
rate, and revenue per daily active user — watched alongside retention
(D1/D7) so monetization changes that hurt retention are caught early.

Use `AnalyticsService` custom events / economy events
(`LogEconomyEvent`) so currency sources and sinks are visible: inflation
from an over-generous faucet shows up there before it shows up in reviews.

## Pricing sanity

- Anchor against session value: a consumable must be priced to feel worth it for the
  session it affects; permanent perks can price higher.
- Regional pricing is automatic for Robux — do not try to outsmart it.
- Price changes: existing owners keep what they bought; never nerf a paid
  perk into uselessness without compensation — policy and community both
  punish it.

## Checklist

- [ ] Single ProcessReceipt, idempotent on PurchaseId, persist-before-grant
- [ ] Unknown products and offline players return NotProcessedYet
- [ ] Catalog/prices server-side; UI prices fetched, not hardcoded
- [ ] Gamepass ownership checked + cached + refreshed after purchase
- [ ] Failure paths tested: leave mid-purchase, duplicate receipt, shutdown
- [ ] Odds disclosed for any paid randomness; no fake scarcity/countdowns
- [ ] Funnel events firing; economy sources/sinks logged
- [ ] Shop usable with gamepad and on small phones (see roblox-ui skill)

## Paid randomness (loot boxes / gacha)

- Disclose exact per-item probabilities before purchase (render
  `LootService.GetOdds()` output; never round 0.4% up to 1%) and
  disclose pity thresholds and current pity progress. Hidden pity
  on paid rolls is a dark pattern; disclosed pity is a feature.
- The roll, pity update and grant are one server transaction keyed
  by a server-minted rollId tied to the receipt: a paid roll that
  crashes mid-grant replays the same result, never a free re-roll
  and never a lost purchase. ProcessReceipt idempotency rules
  above apply unchanged.
