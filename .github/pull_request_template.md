<!--
Branch model (see CONTRIBUTING → Deployments):
- Feature branches fork from `main` (repo default). PRs merge into `main`
  → auto-deploys to the staging Cloudflare account.
- Production deploys from `vX.Y.Z` tags only. Cut one with
  `scripts/release.sh <patch|minor|major>` after the commit passes staging.
-->

## What does this PR do?

<!-- One or two sentences: user-visible behavior or infra change. -->

## Checklist

- [ ] Typecheck + tests pass locally (`pnpm typecheck && pnpm test`)
- [ ] New/changed resources are pinned by ID in wrangler.jsonc (both env sections)
- [ ] No secrets in code, wrangler.jsonc, or `.env*` files
- [ ] Schema changes ship as a new `database/migrations/YYYYMMDDHHMMSS_*.sql` file
      (backward-compatible with the currently-deployed worker version)
