---
name: roblox-ui
description: Expert Roblox UI development — ScreenGui architecture, responsive scaling with UIScale/AnchorPoint/constraints, theming and reusable components, mobile safe areas, gamepad navigation, and UI localization. Use when building or reviewing Roblox interfaces, HUDs, menus, shops, or fixing UI that breaks on phones, tablets, or consoles.
---

# Roblox UI Development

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
