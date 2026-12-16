---
description: Audit a Roblox UI script or GUI tree for responsive scaling, safe areas, touch targets, gamepad navigation, and accessibility problems
argument-hint: <path to UI script or description of the GUI>
---

# Roblox UI Review

Audit the Roblox UI in $ARGUMENTS. If a file path is given, read it (and any
modules it requires for theming/components). If a GUI description is given,
review the described structure. Apply the `roblox-ui` skill.

## Audit checklist

### Scaling and layout
- Offset-only sizes/positions that break at other resolutions
- Missing or wrong `AnchorPoint` (centered popups, corner buttons)
- No `UIScale` strategy, or UIScale applied per-element instead of per-root
- `TextScaled` without `UITextSizeConstraint` (unreadable phone text)
- Lists hand-placed instead of `UIListLayout`/`UIGridLayout`
- Fixed-size panels with no `UISizeConstraint` min/max

### Safe areas and devices
- Interactive elements under the topbar/notch or at screen edges
- Touch targets under ~44px at final on-screen size
- Portrait-phone behavior (columns, scrolling, thumb reach)
- `ResetOnSpawn` and `IgnoreGuiInset` set deliberately, `DisplayOrder` sane

### Gamepad and accessibility
- Every button selectable; focus set on open, restored on close
- Visible selection/focus state; back button closes topmost menu
- Color contrast of text on surfaces; meaning not carried by color alone
- Text floors respected; long localized strings wrap/grow instead of clipping

### Code quality
- Hardcoded colors/fonts instead of theme tokens
- Invisible frames that may eat clicks; connections not cleaned up
- RichText built from unescaped player input

## Output format

Report findings grouped by severity (**Blocker** = broken on a device class,
**Major** = usability problem, **Minor** = polish). For each finding: where
(file/element), what breaks and on which device, and the concrete fix with a
short Luau/property snippet. End with the top 3 fixes to do first. If the UI
is fundamentally sound, say so and list only real issues — do not invent
problems to fill the report.
