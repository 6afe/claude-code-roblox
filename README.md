# roblox-dev — Claude Code plugin for Roblox development

Expert Roblox knowledge for [Claude Code](https://code.claude.com): Luau
architecture and RemoteEvent security, responsive UI that survives real
phones and consoles, performance budgets, ethical monetization with correct
`ProcessReceipt` handling, and professional Rojo/Wally workflows.

Built by [Mohammed Alshehri](https://github.com/6afe). MIT licensed.

## Install

In Claude Code:

```
/plugin marketplace add 6afe/claude-code-roblox
/plugin install roblox-dev
```

That's it — the skills activate automatically when you work on Roblox code,
and the commands/agents below become available under the `roblox-dev`
namespace.

## Skills

Skills are expert knowledge Claude loads automatically when relevant.

| Skill | What it covers |
|---|---|
| `roblox-luau` | Strict typing, service/controller architecture, the RemoteEvent validation ladder (never trust the client), DataStore session locking, retries, schema migration |
| `roblox-ui` | ScreenGui layers, UIScale + AnchorPoint + constraints, theming/components, mobile safe areas, gamepad navigation, localization |
| `roblox-performance` | Profiling workflow, instance budgets, pooling, streaming, physics and replication cost, mobile frame budgets |
| `roblox-monetization` | Gamepass vs developer product, idempotent `ProcessReceipt`, receipt persistence, analytics funnels, no-dark-pattern shop design |
| `roblox-rojo-wally` | Rojo project mapping, Wally dependencies, Rokit-pinned toolchain (Selene, StyLua, Lune), Git workflow, CI publishing |

## Commands

| Command | What it does |
|---|---|
| `/roblox-dev:ui-review <path>` | Audit a UI script/GUI for scaling, safe areas, touch targets, gamepad flow, accessibility |
| `/roblox-dev:datastore-audit <path>` | Audit persistence code for data-loss risks: locking, retries, shutdown saves, migration, budget |
| `/roblox-dev:remote-audit <path>` | Audit RemoteEvents as an exploiter: unvalidated args, client-trusted values, rate limits, ownership/distance checks |

## Agents

| Agent | Role |
|---|---|
| `roblox-architect` | Systems design: module maps, remote surfaces with validation, data schemas, risk analysis |
| `roblox-ui-designer` | Interface design that works from portrait phones to TV gamepads, with buildable component structure |

## Example prompts

- "Add a shop where players buy coin packs with developer products — handle
  receipts so nobody can lose a purchase."
- "My HUD breaks on phones. Review `src/client/Controllers/HudController.luau`."
- "/roblox-dev:remote-audit src/server/Services"
- "Design the architecture for a trading system between players."
- "Set this project up with Rojo, Wally, Selene and CI."
- "The game lags on low-end Android when 20 players join. Where do we start?"

## Philosophy

- **The client is hostile.** Every remote validates type, range, ownership,
  distance, rate, and state — every time.
- **Data loss is the worst bug.** Session locking, retries, and
  persist-before-acknowledge are non-negotiable.
- **Design for the weakest device** your players actually use.
- **Monetize ethically.** Clear prices, disclosed odds, no fake scarcity —
  trust retains players longer than pressure does.

## Development

Validate the plugin structure after any change:

```bash
node scripts/validate.mjs
```

## Contributing

Issues and pull requests welcome — see [CONTRIBUTING.md](CONTRIBUTING.md).
Especially valuable: corrections from shipped-game experience, new pitfalls
with repro cases, and skill improvements backed by real profiling or
exploit incidents (sanitized).

## License

[MIT](LICENSE)
