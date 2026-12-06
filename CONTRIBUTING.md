# Contributing to ClassPrints

## Deployments

The repo runs a **trunk-based pipeline**: `main` deploys to staging, and a
release tag deploys to production.

### Branch model

```
feature/*  ──PR──▶  main  ──tag vX.Y.Z──▶  production
                      │                        │
                 deploy (staging)         deploy (production,
                 CF staging acct           CF production acct,
                 + staging DB              reviewer-gated)
```

- **`main` is the default branch.** Fork feature branches from it; PRs merge
  back into it. Every merge to `main` that touches app code deploys all Workers
  to the staging Cloudflare account and runs DB migrations against the staging
  Neon DB.
- **Production deploys from `vX.Y.Z` tags only.** Run
  `scripts/release.sh <patch|minor|major>` to tag a `main` commit. The script
  refuses a commit that has no successful staging deploy. It pushes only the
  annotated tag. The tag triggers the production deploy, which pauses at the
  `production` GitHub Environment's **required reviewer** before touching prod.
- `scripts/resolve-deploy-environment.sh` maps the git ref to the environment
  (`main` → staging, `vX.Y.Z` → production) and rejects every other ref. A
  manual `workflow_dispatch` must name the environment its ref maps to.
- **No bypass path to prod.** Hotfixes branch off `main`, merge to `main`,
  pass staging, then get tagged.

### Merge rules

- Feature PRs into `main` may use any merge style.

### Rollback policy

1. **Preferred:** `git revert` the offending change on `main` (merge the revert
   PR) → staging redeploys clean → tag a new release.
2. **Emergency escape hatch:** `wrangler rollback` per Worker/account
   (undoes the last Worker version without a git change).

### One-time setup (per environment)

Infrastructure is created once by idempotent scripts and pinned by ID in the
per-app `wrangler.jsonc` files — CI never auto-provisions resources. The
`Makefile` wraps them; `<env>` is `staging` or `production`.

0. **Doppler:** run `doppler setup` in the repo. Fill the `stg` and `prd`
   configs with `CLOUDFLARE_ACCOUNT_ID`, `CLOUDFLARE_API_TOKEN` (the deploy
   token), `DATABASE_URL` (Neon, one database per environment),
   `BETTER_AUTH_SECRET` (`openssl rand -base64 32`), `STRIPE_SECRET_KEY` and
   `LLM_API_KEY`. `STRIPE_WEBHOOK_SECRET` is written by step 3. Configure the
   Doppler GitHub sync so `stg` feeds the `staging` environment and `prd` feeds
   the `production` environment.
1. **Cloudflare resources:** `npx wrangler login` into the account, then
   `make bootstrap-<env>`. Creates queues, the R2 bucket, Email Sending and
   support forwarding, and Hyperdrive (against `DATABASE_URL`'s direct
   endpoint), and prints IDs to pin in the `wrangler.jsonc` files.
2. **Database:** `make migrate-<env>`. Afterwards every deploy applies new
   `database/migrations/*.sql` automatically.
3. **Stripe:** `make stripe-<env>`. Creates the Plus product, its prices and the
   webhook, writes the webhook secret into Doppler, and prints the price
   IDs to pin in `apps/seating-backend/wrangler.jsonc`.
4. **Secrets:** `make secrets-<env>` pushes the Doppler values into the
   account's Worker secrets. Doppler's GitHub sync fills the matching GitHub
   Environment; check it with `make secrets-list-<env>`. Values never live in
   the repo or in shell history.

`make setup-<env>` runs steps 1–4 in order.

5. **GitHub settings:** protect `main` (require PR + status checks, no force
   pushes), protect `v*` tags (only maintainers may create them), enable
   required reviewers on the `production` environment only, and restrict
   environments to their refs (staging ↔ `main`, production ↔ `v*` tags).

### Safe deploy defaults

- Top-level `wrangler.jsonc` config = **staging**. A bare `wrangler deploy`
  always targets staging; production always requires the explicit
  `--env production` flag.
- All resources are pinned by ID in `wrangler.jsonc`; never rely on wrangler
  automatic provisioning in CI.
- Adding a resource: run `scripts/bootstrap.sh` for both accounts, pin the
  returned IDs in both env sections of the app's `wrangler.jsonc`, and extend
  the binding types (`apps/*/src/types*`).

## Development

```sh
pnpm install
pnpm dev        # frontend + local worker tooling
pnpm typecheck  # all workspaces
pnpm test       # vitest
```

Migrations live in `database/migrations/` with `YYYYMMDDHHMMSS_name.sql`
naming. Apply them locally with
`DATABASE_URL=... sh scripts/migrate.sh` (idempotent; tracks applied files
in a `_migrations` table).

## Operations (Assignment Reader)

TASK-027 (REQ-025): what to run when something looks stuck, before
changing the configured transcription model, and how to compute the
baseline metrics without a dashboard.

### Queue/DLQ recovery

`classprints-transcriber` consumes `transcription-jobs` /
`document-cleanup-jobs` and their own `-dlq` queues (`wrangler.jsonc`'s
`queues.consumers`); a message lands on the DLQ only after the primary
consumer's `max_retries` (3) is exhausted. The worker's own DLQ handler
(`handleTranscriptionDlqMessage` / `apps/assignment-worker/src/index.ts`)
already turns a DLQ'd transcription message into the page's `failed` state
with a retry-eligible flag — a teacher's own "Retry" action re-queues it,
so a non-empty DLQ is not by itself an incident.

- **Check depth** (per account; run from the owning app directory, e.g.
  `apps/assignment-worker`, so `wrangler` resolves):
  `wrangler queues info transcription-jobs-dlq` /
  `wrangler queues info document-cleanup-jobs-dlq`. TASK-030's launch
  acceptance requires every DLQ be empty or explained — a persistently
  growing DLQ means the consumer is failing before it can classify the
  message (e.g. `LLM_API_KEY` missing/invalid), not that messages need
  manual replay.
- **Stale consumer after a redeploy** (error 11004, "already has a
  consumer"): `scripts/reconcile-queues.sh <app-dir> <script-name>` removes
  consumers owned by a different script name than the one deploying; the
  deploy workflow already runs this, so this is for a manual
  `wrangler deploy` only.
- **Config-missing retry storm**: `runTranscriptionBatch` retries every
  message (never ack, never DLQ) when `TRANSCRIPTION_MODEL`/
  `TRANSCRIPTION_FALLBACK_MODELS` are unset, logging
  `transcription config missing: ...` — check Worker logs for that string
  before assuming provider failures; the fix is setting the vars, not
  purging the queue.

### Model capability validation

Before changing `TRANSCRIPTION_MODEL` / `TRANSCRIPTION_FALLBACK_MODELS` /
`TRANSCRIPTION_STRUCTURED_OUTPUTS` in `apps/assignment-worker/wrangler.jsonc`
for either account, verify the candidate model against OpenRouter's current
model listing (`https://openrouter.ai/models` or `GET
https://openrouter.ai/api/v1/models`) — ASSUMPTION-003 is that deployment
fails rather than silently falling back when a model can't be verified:

1. The model accepts image input (an `image_url` content part) — not every
   listed model does.
2. If it advertises native structured-output / JSON-schema support, set
   `TRANSCRIPTION_STRUCTURED_OUTPUTS=true`; otherwise `false` so the worker
   uses the validated-JSON fallback path instead (functional spec §6) —
   never assume support `openrouter.repository.ts` can't itself detect.
3. Record the verified model, fallback list, structured-output capability,
   verifier, and source link in
   `docs/plans/assignment-reader/provider-privacy-evidence.md` §3 for that
   environment before deploying it — this is the same evidence TASK-028's
   production launch gate (REQ-026) reads.

### Operational metrics queries

`apps/seating-backend/src/assignment-reader/operational-metrics.repository.ts`
holds the canonical queries for every automatable REQ-025 baseline —
upload-to-draft latency, failure/retry rate, ready/graded conversion,
pages-ever-edited, and materials adoption, by document type and model —
over `transcription_attempts`/`pages`/`submissions`/
`assignment_material_versions`. They are deliberately not exposed over
HTTP (REQ-025's baselines are cross-tenant aggregates, and a
teacher-authenticated endpoint returning them would be a new cross-tenant
exposure); run them directly against the service database, e.g. from a
Node REPL or a throwaway script with `postgres` installed:

```ts
import postgres from 'postgres';
import { getLatencyAndFailureMetrics } from './apps/seating-backend/src/assignment-reader/operational-metrics.repository';

const sql = postgres(process.env.DATABASE_URL!);
console.log(await getLatencyAndFailureMetrics(sql, Date.now() - 7 * 24 * 60 * 60 * 1000));
```

Review duration and materials open rate (REQ-025's remaining two
baselines) are not columns in Postgres — they come from the
`review_session_start`/`review_session_end`/`materials_open` events the
unified workspace emits (TASK-027,
`apps/seating-backend/src/utils/metrics.ts`'s `AssignmentReaderMetrics`)
into the `ANALYTICS` Analytics Engine dataset bound in
`apps/seating-backend/wrangler.jsonc` (`classprints_api_staging` /
`classprints_api_production`). Query them with the [Analytics Engine SQL
API](https://developers.cloudflare.com/analytics/analytics-engine/sql-api/),
e.g.:

```sql
SELECT index1 AS event_type, blob1 AS document_type, avg(double2) AS avg_duration_ms
FROM classprints_api_staging
WHERE index1 = 'review_session_end' AND timestamp > NOW() - INTERVAL '7' DAY
GROUP BY blob1
```
