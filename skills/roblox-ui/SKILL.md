---
name: roblox-ui
description: Expert Roblox UI development — ScreenGui architecture, responsive scaling with UIScale/AnchorPoint/constraints, theming and reusable components, mobile safe areas, gamepad navigation, and UI localization, plus a complete anime-game UI system (HUD/damage numbers, ability hotbar/cooldowns, inventory, shop, settings, mobile controls, toasts) as reference modules. Use when building or reviewing Roblox interfaces, HUDs, menus, shops, or fixing UI that breaks on phones, tablets, or consoles.
---

# Roblox UI Development

## Execution contract (medium-effort proof) — mandatory, read first

This workflow is built to survive **medium effort**: effort changes how
deep each step goes, never which steps exist. A shorter answer that
skips a step is a failed answer, not an efficient one.

### Default parameters (fill before starting; user values override)

| Parameter | Default |
|---|---|
| Devices | phone portrait/landscape + desktop + gamepad checked every time |
| Touch floor | 44px final size |
| Scaling | scale-based layout + UIScale per root + constraints, offset-only is a defect |
| Authority | UI sends intent, server snapshot decides price/damage/cooldown/ownership |

### Numbered checklist (execute in order; do not reorder or merge)

1. [ ] Set ScreenGui architecture + DisplayOrder
2. [ ] Apply responsive scaling system
3. [ ] Handle safe areas + device realities
4. [ ] Wire gamepad focus lifecycle
5. [ ] Build from theme tokens/components
6. [ ] Handle localization growth
7. [ ] Verify game-system screens (pooling/caps, confirm/idempotency, toast caps, mobile release paths)

### Anti-skip rules

1. State the filled defaults and every assumption up front; ask a
   question only when a required input has no safe default and guessing
   could lose data, spend currency, or copy protected design.
2. Check a box only with evidence: `file:line`, a computed number, a
   command/test output, or the produced artifact itself. "Done" with no
   evidence counts as unchecked.
3. `N/A` is allowed only for: Gamepad row only for a provably gamepad-excluded experience (state the exclusion). Every other unchecked box makes
   the result **INCOMPLETE** — say so in the first line.
4. **GATE:** Offset-only layout, sub-44px targets, UI deciding economy/combat truth, or unpooled per-update element churn = FAIL; unreviewed device class = INCOMPLETE
5. End with a checklist status table (`Step | PASS/FAIL/N-A | Evidence`)
   plus an `Unverified:` line naming what never ran. If the gate fails,
   lead with FAIL/INCOMPLETE/BLOCKED and the next concrete fix; never
   call the work done, ready, or proven beyond the evidence.
6. Never substitute a summary for the artifact: code, tables, numbers,
   and file paths the checklist asks for must actually appear.


## When to use

Building or reviewing any Roblox interface: HUDs, menus, shops, inventory,
settings, dialogs — and especially when UI "looks fine in Studio" but breaks
on a phone, a tablet, an ultrawide monitor, or a console with a gamepad.

## The mental model

Roblox UI lives on wildly different screens: a 4-inch phone in portrait, a
tablet, a 32:9 monitor, a TV across the room. Design in **relative space**
(scale + constraints) and verify at extremes, not at your Studio window size.

- **Scale** positions/sizes relative to the parent. **Offset** is raw pixels.
  Layout in scale; use offset only for deliberate fixed details (borders,
  padding via `UIPadding`, icon sizes with constraints).
- **AnchorPoint** decides which point of the element sits at its Position.
  Centered popup: `AnchorPoint = (0.5, 0.5)`, `Position = (0.5, 0, 0.5, 0)`.
  Bottom-right button: `AnchorPoint = (1, 1)`, position near `(1, -16, 1, -16)`.
  Forgetting AnchorPoint is the #1 cause of "it drifts on other screens".

## ScreenGui architecture

```
StarterGui/
  HUD/            (ScreenGui, ResetOnSpawn = false, DisplayOrder = 1)
  Menus/          (ScreenGui, ResetOnSpawn = false, DisplayOrder = 2)
  Dialogs/        (ScreenGui, DisplayOrder = 10)
  Toasts/         (ScreenGui, DisplayOrder = 20)
```

- One ScreenGui per layer; control stacking with `DisplayOrder`, never by
  parenting order accidents.
- `ResetOnSpawn = false` for anything persistent (HUD, menus); respawn
  resetting UI state is a classic bug source.
- `IgnoreGuiInset`: decide deliberately. Full-screen backgrounds usually
  `true`; HUD elements that must avoid the topbar usually `false` or manual
  safe-area padding.
- `ZIndexBehavior = Sibling` for predictable layering inside a frame.
- Build UI in code (Rojo + a component library like Fusion/React-Lua) or in
  Studio — but pick one source of truth. Mixed hand-edited + code-generated
  trees rot fast.

## Responsive scaling that actually works

### The UIScale pattern

Design at a reference resolution (e.g. 1280×720), then scale the whole
interface by the smaller axis ratio, clamped so text stays readable on phones
and doesn't balloon on TVs:

```lua
--!strict
local gui = script.Parent :: ScreenGui
local uiScale = gui:WaitForChild("UIScale") :: UIScale
local camera = workspace.CurrentCamera

local DESIGN = Vector2.new(1280, 720)

local function updateScale()
	local viewport = camera.ViewportSize
	if viewport.X == 0 or viewport.Y == 0 then return end
	local scale = math.min(viewport.X / DESIGN.X, viewport.Y / DESIGN.Y)
	uiScale.Scale = math.clamp(scale, 0.55, 1.6)
end

camera:GetPropertyChangedSignal("ViewportSize"):Connect(updateScale)
updateScale()
```

Apply `UIScale` to a root frame per ScreenGui, not to individual elements.

### Constraints toolbox

| Object | Use it for |
|---|---|
| `UIAspectRatioConstraint` | Square item slots, circular buttons, card art |
| `UISizeConstraint` | Min/max size so panels never crush or explode |
| `UITextSizeConstraint` | Floor/ceiling for `TextScaled` labels |
| `UIListLayout` / `UIGridLayout` | Menus, inventories, shop grids — never hand-place list items |
| `UIPadding` | Consistent insets instead of offset-positioned children |
| `UICorner` | Rounded corners (scale-based radius survives resizing) |
| `UIStroke` | Borders/outlines; `ApplyStrokeMode` for text vs border |

### Text rules

- `TextScaled = true` **only** with a `UITextSizeConstraint` (min ≥ 12–14 for
  body text on phones; below that it's unreadable).
- Prefer fixed `TextSize` inside a UIScale-scaled root — predictable across
  devices.
- `TextWrapped = true` + `AutomaticSize = Y` for descriptions and dialogs so
  localized (longer) strings grow the container instead of clipping.
- Rich text (`RichText = true`) for colored numbers/keywords; escape user
  input — never inject raw player text into RichText labels.

## Safe areas and device realities

- **Topbar / notch:** keep interactive elements out of the top ~58px
  (topbar) and away from screen edges on notched phones. Use
  `GuiService:GetGuiInset()` and `ScreenGui.IgnoreGuiInset = false`, or add
  deliberate edge padding (≥ 12–16px at design scale).
- **Touch targets:** minimum ~44×44px at final on-screen size for buttons.
  Tiny close buttons are the most-reported mobile UI complaint.
- **Thumb zones:** primary actions bottom-right/left reachable; destructive
  or rare actions away from the jump-button corner.
- **Portrait phones:** test it. A landscape-designed shop grid needs a
  portrait fallback (fewer columns via UIGridLayout cell constraints, or a
  scrollable single column).
- **Console/TV:** design for 10-foot viewing — larger text, high contrast,
  and full gamepad navigation (below). `GuiService:IsTenFootInterface()`.

## Gamepad navigation

- Every interactive element reachable: set `Selectable = true` on buttons and
  define `NextSelectionUp/Down/Left/Right` when automatic spatial navigation
  guesses wrong (grids, sidebars).
- Manage focus explicitly: when a menu opens, `GuiService.SelectedObject =
  firstButton`; when it closes, restore selection to the HUD element that
  opened it. Losing selection = soft-locked console players.
- Visible focus state: use `SelectionImageObject` or react to
  `SelectionGained/SelectionLost` — default highlight is often invisible on
  custom-styled buttons.
- Support B/back to close the topmost menu; maintain a simple menu stack
  instead of every menu listening for the same key.

## Theming and components

Define design tokens once; components consume tokens, never raw hex values:

```lua
--!strict
-- ReplicatedStorage/Shared/Theme.lua
local Theme = {
	Colors = {
		Background = Color3.fromRGB(24, 26, 34),
		Surface = Color3.fromRGB(34, 37, 48),
		Primary = Color3.fromRGB(88, 101, 242),
		Success = Color3.fromRGB(67, 181, 129),
		Danger = Color3.fromRGB(237, 66, 69),
		TextPrimary = Color3.fromRGB(255, 255, 255),
		TextSecondary = Color3.fromRGB(180, 186, 200),
	},
	CornerRadius = UDim.new(0, 10),
	Font = Font.fromName("BuilderSans", Enum.FontWeight.Bold),
	FontBody = Font.fromName("BuilderSans", Enum.FontWeight.Regular),
}
return table.freeze(Theme)
```

Component rules:

- A component is a function/module that builds a subtree from props and
  returns handles + a `Destroy` cleanup. No component reaches outside its
  own subtree.
- Buttons get four states: normal, hover, pressed, disabled — plus selected
  (gamepad). Animate with `TweenService` (0.12–0.2s, Quad/Back easing);
  scale-pop on press (`UIScale` 1 → 0.94 → 1) reads as responsive.
- Lists are data-driven: render from an array, reuse frames (pool) for long
  inventories instead of destroying/recreating hundreds of instances.
- Icons: use a sprite sheet / image rect offsets for icon sets; dozens of
  unique image ids hurt load time and memory.

## Localization

- Never bake player-facing strings into layout assumptions: German and
  Russian run ~30% longer than English; Arabic/Hebrew need RTL mirroring.
- Use `LocalizationService` + CSV tables, or a string table keyed by locale;
  format numbers/dates per locale.
- Mirror layout for RTL locales: `UIListLayout` direction and padding flip;
  test with a pseudo-locale (long strings + RTL) before shipping.
- Fonts must cover the script — verify Arabic/CJK glyphs render; missing
  glyphs show as boxes only on players' devices, not in your Studio test.

## Workflow

1. Sketch the layer stack (HUD / menus / dialogs / toasts) and menu stack
   behavior before building frames.
2. Build at design resolution with scale + AnchorPoint + constraints from
   the start; retrofitting responsiveness is 3× the work.
3. Test matrix every time: small phone portrait, phone landscape, tablet,
   1080p, ultrawide, console (gamepad only). Studio's device emulator is
   the minimum, a real phone is the truth.
4. Audit: touch targets, text floors, safe areas, selection flow, back
   button, long-string localization.

## Pitfalls

- Offset-only layouts that look perfect at exactly one resolution.
- `TextScaled` without constraints → 6px text on phones, 200px on TVs.
- Invisible full-screen frames eating clicks (`Active = true` /
  `Modal` leftovers) — debug with UI inspection, not guesswork.
- Animating `Position` in scale while a `UIListLayout` also controls it —
  layout objects win; animate a child or the layout padding instead.
- Forgetting `ClipsDescendants` on scrolling frames and rounded panels.
- Hardcoded colors/fonts scattered across scripts — theming becomes
  find-and-replace archaeology.

## Anime game UI system (reference modules in `examples/`)

A complete client UI set ships as drop-in modules; build new screens in
this shape instead of one-off GUIs. All are client-only, `--!strict`,
render server snapshots, and fire **intent callbacks** — UI code never
fires a remote directly and never decides price/damage/ownership/cooldown
truth (the structural checker enforces the no-remote rule).

| Module | Owns | Server contract |
|---|---|---|
| `UiKit.luau` | Theme tokens, responsive UIScale, tween cancel/pop/fade, Button/Bar/Panel primitives, Maid cleanup, number formatting, RichText escape | — |
| `HudUi.luau` | Health/energy/XP bars (ghost damage drain, low-HP pulse), boss bar, pooled damage numbers (cap 40) | Numbers shown are server-confirmed hits only |
| `AbilityHotbarUi.luau` | Slots, keybinds, cooldown overlay+countdown, energy cost dimming, locks, charges | `StartCooldown(id, serverRemaining, total)`; press always sends intent |
| `InventoryUi.luau` | Grid (pooled slots), category tabs, search, detail pane, two-step drop | Renders full `InventoryService` snapshot; actions send uid/itemId only |
| `ShopUi.luau` | Cards, tabs, balance, confirm dialog (balance-after), busy/result states | `OnBuy(id, requestId)`; server catalog owns price, `ProcessReceipt` owns Robux grants |
| `SettingsUi.luau` | Data-driven toggle/slider/segmented rows, drag sliders, two-step reset | Values persist in server profile, server clamps; never gameplay power |
| `MobileControlsUi.luau` | Right-side touch arc (attack/dash/skills/jump), context interact, hold/release phases | Same intent path as keyboard/hotbar |
| `ToastUi.luau` | Queue (4 visible), coalescing `xN`, error preemption, tap-dismiss | Every player-caused failure gets a toast |

Layer map (`DisplayOrder`, all `ResetOnSpawn = false`): HUD 1, mobile
controls 2, hotbar 3, menus (inventory/shop/settings) 10, dialogs 20,
toasts 30. One menu open at a time via a menu stack in the bootstrap;
Esc/gamepad-B closes the topmost; opening a menu disables mobile
controls and releases every held touch button.

### Wiring order (client bootstrap)

1. Create `UiKit` consumers in dependency order: toasts first (so early
   failures can report), then HUD/hotbar/mobile, then menus.
2. Route every `OnAction`/`OnBuy`/`OnChanged` callback to exactly one
   remote call in the bootstrap — screens stay testable and remote-free.
3. Feed state down only: snapshot renders, `SetHealth/SetEnergy`,
   `StartCooldown(remaining)`, `SetBalance`, `ShowResult`. If a screen
   needs a value the server hasn't sent, that's a missing contract, not
   a reason to predict it client-side.
4. On respawn rebind HUD humanoid + re-render snapshots; never recreate
   ScreenGuis (duplicates stack invisibly and eat clicks).

## Responsive scale rules (exact)

Design at 1280×720. Two different mechanisms — mixing them up is the
classic phone breakage:

- **Full-screen roots (HUD, mobile cluster, toast stack): NO UIScale.**
  Elements anchor in scale space with fixed pixel sizes (bars 300×24,
  touch buttons ≥64px). Scaling a full-screen root to a 390px portrait
  phone either overflows (clamp floor too high) or shrinks text to
  illegibility (no floor).
- **Fixed-size clusters (panels, hotbar, confirm dialog): one UIScale**
  via `UiKit.AttachResponsiveScale`, `scale = clamp(axisRatio, Min, Max)
  × userUiScaleSetting`. Panels: Min 0.42–0.5 (a 760px panel fits a
  390px phone), Max 1.25 (no TV ballooning). Hotbar: Width mode, Min
  0.62 so 6×64px slots stay ≥~40px targets on small phones.
- Text inside scaled clusters uses fixed `TextSize` (scales with the
  cluster); `TextScaled` only with `UITextSizeConstraint` floors.
- Breakpoints for layout decisions (`UiKit.DeviceClass`): shortest side
  <500px = phone (portrait vs landscape by aspect), <900 = tablet,
  ten-foot interface = TV. Portrait phones get fewer grid columns via
  scrolling grids, never narrower unreadable cards.
- Touch targets ≥44px at final on-screen size after scaling; slider
  tracks get an invisible 44px hit-area (a 10px track is not a target).
- Safe areas: `IgnoreGuiInset = false` so the topbar inset applies;
  ≥16px edge margins for anchored clusters (notch/curved edges);
  primary touch actions in the bottom-right thumb arc, destructive
  actions away from it.

## Per-screen rules that prevent the usual bugs

- **Cooldowns:** server sends remaining time; client counts down for
  display only and never gates the press on its local timer (drift eats
  real inputs; server rejection re-syncs the display). One throttled
  (~30Hz) update loop, running only while a cooldown is active.
- **Damage numbers:** pooled labels with a hard cap (drop the number,
  never the frame rate); project world→screen once at spawn; skip
  behind-camera hits; crit/heal/player-damage get distinct size/color
  and sign prefixes, meaning never carried by color alone.
- **Inventory/shop grids:** pooled slot/card frames reused across
  renders; full-snapshot re-render, no client ownership prediction;
  selection cleared when the item leaves the snapshot; destructive
  actions two-step (drop, reset) with a 3s disarm.
- **Shop:** confirm shows balance-after (coins) or labels Robux `R$`;
  buy button busy-locks until `ShowResult` (10s safety un-busy so the
  shop can't soft-lock); fresh `requestId` per confirmed purchase.
- **Settings:** sliders fire `OnChanged` on release, not per drag frame;
  unknown/wrong-typed saved values are ignored against defaults;
  settings are comfort (volume, sensitivity, UI size), never power.
- **Mobile controls:** visibility follows last-input type, not
  `TouchEnabled` alone (touch laptops); movement stays on the default
  thumbstick — never a second joystick; hold buttons report
  Began/Ended and release on slide-off, menu open, and disable.
- **Toasts:** cap visible + queue, coalesce repeats into `xN`, errors
  preempt info, overflow drops oldest info first; silent failure is a
  bug — every rejected action explains itself.
- **Cleanup:** every screen owns a Maid; `Destroy` disconnects input,
  cancels tweens/loops, releases holds. Reopening must not double-bind
  keys or stack ScreenGuis.

## UI failure modes (check before calling a screen done)

- **Offset drift:** looks right in Studio, off-screen on phone —
  missing AnchorPoint or UIScale on a full-screen root.
- **Click-eating ghost:** invisible full-screen frame/backdrop left
  `Active` after close; debug by toggling layer visibility, not guessing.
- **Cooldown desync:** client timer gates input or disagrees with server
  rejection — display-only countdown, intent always sent.
- **Instance churn:** grid/damage numbers create+destroy per update —
  pool with a cap; profile instance count during a loot/combo spike.
- **Double-buy / double-fire:** no busy lock or idempotency key;
  double-click and retry must charge once (ShopService contract).
- **Stuck hold:** touch button never gets `Ended` (slide-off, menu
  open, death) — release on all three paths.
- **Lost gamepad focus:** menu opens without `SelectedObject` or closes
  without restoring it — console soft-lock.
- **RichText injection:** player text concatenated into RichText labels
  unescaped — `UiKit.EscapeRichText` everything user-supplied.

## Trade + quest screens (TradeUi / QuestUi)

- `examples/TradeUi.luau` renders TradeService snapshots: two offer
  panes, per-side confirmed state, server expiry countdown, and the
  anti-scam flash — a version change re-labels Confirm, warns
  "offer changed", and never carries a confirmation across versions.
  Confirm sends the version the player saw; the server rejects
  stale versions. Item names resolve through a host display lookup;
  unresolved ids show verbatim, never hidden.
- `examples/QuestUi.luau` is a capped tracker (3 rows, claimable
  first) + claim panel rendering QuestSync snapshots. Daily quests
  label "resets daily (UTC)"; no streak-loss pressure copy.
- Both follow the system rules: UiKit.ScreenGui layer, one
  responsive UIScale on the fixed panel cluster, tracker anchored
  in scale space, intent callbacks only (no remotes in UI modules —
  enforced by `scripts/check-luau.mjs`), Maid Destroy cleanup.

## Dialogue + leaderboard screens (DialogueUi / LeaderboardUi)

- Dialogue: typewriter with tap-to-complete then tap-to-advance;
  choices render only after the line completes and tapping past a
  required choice does nothing. Text-speed 0 / reduced motion
  renders instantly — animation is never forced. Escape RichText
  on the visible slice (slicing escaped text cuts entities), cap
  line length and choice count, cancel stale typewriter loops
  with a generation counter when lines replace mid-type.
- Leaderboard: pin the player's own row below the list when they
  are outside the visible top; highlight in place when inside.
  Loading, empty-season and unavailable are distinct states with
  distinct copy. Label season/reset honestly; refresh cools down
  client-side to match the server rate limit so taps never look
  broken. Cap rows (25) — a 100-row phone list is a scroll trap.
- Both screens: intent callbacks only, server snapshot rendering,
  one responsive UIScale on the cluster, Destroy via Maid.

## Round-5 UI (minimap / daily strip)
- Minimap: pooled blips (cap stated in code), north-up unless
  rotation is a tested feature, rim-clamp only objective kinds,
  caller-throttled Render, no world scans from UI. Never request
  positions the server has not already replicated to this client.
- Daily strip: render server snapshot only, label the UTC reset,
  state a missed day plainly, no countdown/loss-pressure copy,
  claim button disabled state mirrors server `Claimable`.

## Round-6 UI (crafting / buff bar)
- Crafting: render the server snapshot (owned/needed per input,
  named missing items — never a bare greyed button); when
  SuccessChance < 1 state the exact percentage and whether
  materials are lost on failure BEFORE the click. Busy state
  clears on the next sync (the server's answer), not on click;
  rows pooled (MAX_ROWS), intent callback only.
- Buff bar: render StatusSync only, debuffs first then
  soonest-expiring, stacks as xN above 1, last-3-seconds warning
  colour. Countdown between syncs is display interpolation — the
  client hiding a chip never declares the effect over. Pooled
  chips (MAX_CHIPS), caller-throttled Tick (~4 Hz), no owned loop.
