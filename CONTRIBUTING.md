# Contributing

Thanks for helping make `roblox-dev` better. This plugin's value is
hard-won, correct Roblox knowledge — contributions should raise that bar.

## Ground rules

- **Experience over opinion.** Patterns should come from shipped games,
  official documentation, or reproducible behavior. Link sources in the PR
  when a claim is non-obvious (API behavior, policy, limits).
- **Security and data-loss content is held to the highest standard.** If you
  change RemoteEvent validation, DataStore, or ProcessReceipt guidance,
  explain the failure scenario your change addresses.
- **No dark patterns.** Monetization guidance must stay policy-compliant and
  ethical; PRs adding deceptive mechanics will be declined.
- **Keep skills focused.** Each skill owns its topic; cross-reference other
  skills instead of duplicating their content.

## Making changes

1. Fork and branch from `main`.
2. Edit the skill/command/agent markdown. Keep frontmatter intact:
   skills need `name` + `description`, commands need `description` +
   `argument-hint`, agents need `name` + `description`.
3. Run the validator:

   ```bash
   node scripts/validate.mjs
   ```

4. Update `CHANGELOG.md` under an "Unreleased" heading.
5. Open a PR describing what changed and why, with sources for factual claims.

## Reporting problems

Open an issue with: the skill/command involved, what it told you to do, what
actually happened in your game, and your platform/device if relevant.
Sanitize any exploit details that would harm live games — describe the class
of problem, not a working exploit for a specific experience.
