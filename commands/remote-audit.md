---
description: Audit Roblox RemoteEvents/RemoteFunctions for exploit surface — unvalidated arguments, client-trusted values, missing rate limits, and ownership/distance checks
argument-hint: <path to server code or remotes folder>
---

# RemoteEvent Exploit Audit

Audit every RemoteEvent/RemoteFunction handler in $ARGUMENTS as an attacker
would: assume the client is fully controlled by an exploiter who can fire
any remote with any arguments at any rate. Apply the validation ladder from
the `roblox-luau` skill.

## For each remote handler, check

1. **Type validation** — every argument `typeof`-checked before use,
   including nested table fields; strings/tables size-capped.
2. **Client-trusted values** — prices, damage, rewards, amounts, target
   stats, or positions taken from the client instead of server catalogs/state.
3. **Rate limiting** — per-player cooldown/token bucket; what happens at
   1,000 fires/second?
4. **Ownership** — can a player modify another player's plot/pet/vehicle/
   inventory/trade by passing their ids?
5. **Distance & line of sight** — world interactions (pickups, NPCs, doors,
   hits) validated against the character's server-side position.
6. **State checks** — alive, in-zone, has-item, enough currency, not already
   claimed (one-time rewards re-claimable?).
7. **Admin/debug remotes** — gated by server-side UserId allowlist, not by
   hidden UI.
8. **RemoteFunction hazards** — server yielding on `InvokeClient`; client
   invoking expensive server functions without limits.
9. **Information leaks** — remotes that return other players' data, full
   inventories, or server state the client doesn't need.

## Output format

A table first: remote name | risk (Critical/High/Medium/Low) | one-line issue.
Then details per finding: the exploit in plain language ("fire BuyItem with
a negative amount to gain coins"), the vulnerable code location, and the
patched handler following the validation ladder. End with the three fixes
that close the most exploit surface. If a handler is properly validated,
mark it Low/clean in the table — an honest clean bill matters as much as
findings.
