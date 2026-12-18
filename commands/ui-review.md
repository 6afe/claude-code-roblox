---
description: Audit a Roblox UI script or GUI tree for responsive scaling, safe areas, touch targets, gamepad navigation, and accessibility problems
argument-hint: <path to UI script or description of the GUI>
---

# Roblox UI Review

## Execution contract (medium-effort proof) — mandatory, read first

This workflow is built to survive **medium effort**: effort changes how
deep each step goes, never which steps exist. A shorter answer that
skips a step is a failed answer, not an efficient one.

### Default parameters (fill before starting; user values override)

| Parameter | Default |
|---|---|
| Devices | phone portrait + phone landscape + desktop + gamepad, all four, every review |
| Touch target floor | 44px at final on-screen size |
| Text floor | readable phone text with UITextSizeConstraint wherever TextScaled is used |
| Severity | Blocker (broken on a device class) / Major / Minor |

### Numbered checklist (execute in order; do not reorder or merge)

1. [ ] Check scaling/layout (AnchorPoint, UIScale per root, constraints, layout objects)
2. [ ] Check safe areas, touch targets, portrait behavior, ResetOnSpawn/IgnoreGuiInset/DisplayOrder
3. [ ] Check gamepad focus lifecycle + accessibility (contrast, non-color meaning, localization growth)
4. [ ] Check game-system screens (intent callbacks not direct remotes, pooled capped elements, shop confirm/idempotency, mobile-control release paths, toast caps)
5. [ ] Check code quality (theme tokens, click-eating frames, connection cleanup, RichText escaping)
6. [ ] Report by severity with device + concrete fix, then top 3 fixes

### Anti-skip rules

1. State the filled defaults and every assumption up front; ask a
   question only when a required input has no safe default and guessing
   could lose data, spend currency, or copy protected design.
2. Check a box only with evidence: `file:line`, a computed number, a
   command/test output, or the produced artifact itself. "Done" with no
   evidence counts as unchecked.
3. `N/A` is allowed only for: Game-system screen rows only for screens provably absent from the audited UI. Every other unchecked box makes
   the result **INCOMPLETE** — say so in the first line.
4. **GATE:** Any Blocker (unreachable/clipped/unclickable on a device class, UI deciding price/damage/cooldown) leads the report; a device class not reviewed = INCOMPLETE, never implied fine
5. End with a checklist status table (`Step | PASS/FAIL/N-A | Evidence`)
   plus an `Unverified:` line naming what never ran. If the gate fails,
   lead with FAIL/INCOMPLETE/BLOCKED and the next concrete fix; never
   call the work done, ready, or proven beyond the evidence.
6. Never substitute a summary for the artifact: code, tables, numbers,
   and file paths the checklist asks for must actually appear.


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

### Game-system screens (HUD/hotbar/inventory/shop/settings/mobile/toasts)
- UI firing remotes directly or deciding price/damage/cooldown/ownership
  instead of intent callbacks + server snapshots
- Cooldown display gating input on a local timer; damage numbers/grid
  slots created+destroyed per update instead of pooled with a cap
- Shop without confirm/balance-after, busy lock, or idempotency key;
  destructive actions (drop/reset) without a two-step confirm
- Mobile controls keyed on TouchEnabled alone, a second joystick, or
  holds that never release on slide-off/menu-open/death
- Toasts uncapped/uncoalesced, or player-caused failures with no feedback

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
