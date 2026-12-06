# AGENTS.md

pnpm monorepo of Cloudflare Workers. `apps/` holds the deployables (`seating-frontend` = `classprints-web`, `seating-backend` = `classprints-api`, `email-worker`, `seating-worker` = optimizer, `assignment-worker` = transcriber); `packages/` holds shared code. Dev, build, lint, typecheck and test commands are in the root `package.json`.

## Environments

- Two Cloudflare accounts: staging and production. In every `apps/*/wrangler.jsonc`, the top-level config is **staging** and `env.production` is production. A bare `wrangler` command targets staging; production always needs `--env production`.
- Product name is per environment: staging shows "ClassPrints", production shows "Bellvel" on `bellvel.com`. Read it from `APPLICATION_NAME` (frontend `src/lib/constants.ts`) or `APP_DISPLAY_NAME` (API); it falls back to Bellvel when unset. Worker, queue and package names stay `classprints-*` in both environments.
- Email goes through Cloudflare Email Service (`send_email` binding, `EMAIL_FROM_*` vars) in both the API and the email worker.
- Doppler holds the staging and production values (configs `stg` and `prd`) and syncs them into the matching GitHub Environments. Worker secrets are pushed from Doppler with `make secrets-<env>`. Secrets never live in the repo. Local development keeps using `.env` (see `.env.example`). To add a secret: add the key to both Doppler configs, then reference it in `.github/workflows/deploy-applications.yml` if CI needs it.

## Operations commands

Use the `Makefile` for anything that touches an environment's infrastructure, data or secrets. `<env>` is `staging` or `production`; each target runs under `doppler run` with that environment's config (`stg` or `prd`) and is idempotent. Run `doppler setup` once in the repo first.

| Command                   | Does                                                                                                                                                       | Needs first                                                              |
| ------------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------ |
| `make bootstrap-<env>`    | Creates queues, R2 bucket, Email Sending + support forwarding, Hyperdrive; prints IDs                                                                      | `npx wrangler login` into that env's account                             |
| `make migrate-<env>`      | Applies pending `database/migrations/*.sql` to `DATABASE_URL`                                                                                              | `DATABASE_URL` in the Doppler config                                     |
| `make stripe-<env>`       | Creates the Plus product, prices, webhook and customer portal config; writes `STRIPE_WEBHOOK_SECRET` into Doppler; prints price and portal config IDs      | `STRIPE_SECRET_KEY` (`sk_`/`rk_`, live for production, test for staging) |
| `make secrets-<env>`      | Pushes the Doppler values to the Worker secrets                                                                                                            | Filled Doppler config                                                    |
| `make secrets-list-<env>` | Lists the GitHub Environment's secrets                                                                                                                     | `gh` auth                                                                |
| `make setup-<env>`        | bootstrap → migrate → stripe → secrets                                                                                                                     | All of the above                                                         |

Rules for running them:

- Run against **staging** freely. For **production**, hand the exact `make` command to the user to run (as `! make …`); production changes are theirs to execute.
- Pin every ID a target prints (Hyperdrive, Stripe prices, portal config) into the matching `wrangler.jsonc` section by hand, then confirm with `npx wrangler deploy --dry-run [--env production]` in that app's directory.
- Create Hyperdrive configs only through `make bootstrap-<env>`. A bare `wrangler hyperdrive create` inside an app directory rewrites that app's `wrangler.jsonc` and appends the binding to the staging section.
- After adding a binding or var, run `npx wrangler types` in `apps/seating-backend` to refresh `worker-configuration.d.ts`.

Deploys and migrations run in CI (`.github/workflows/deploy.yml`) on pushes to `main` (staging) and `vX.Y.Z` tags (production, cut with `scripts/release.sh`); nothing above is needed for a routine change. Full runbook: `CONTRIBUTING.md` → "One-time setup".
