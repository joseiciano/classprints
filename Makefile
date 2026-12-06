# Classprints — operations targets. Dev/build/test stay in package.json.
#
# Every target takes the environment in its name (staging|production) and runs
# under `doppler run`, so values come from the Doppler config for that
# environment (stg|prd; override with DOPPLER_STAGING_CONFIG and
# DOPPLER_PRODUCTION_CONFIG). Doppler syncs those configs into the matching
# GitHub Environments. Run `doppler setup` once in the repo to pick the project.
# One-time setup for a fresh account, in order:
#
#   make bootstrap-production   # Cloudflare queues, R2, email, Hyperdrive
#   make migrate-production     # apply database/migrations to DATABASE_URL
#   make stripe-production      # Stripe product, prices, webhook
#   make secrets-production     # push Doppler values to the Workers
#
# `make setup-<env>` runs all four in that order. Each step is idempotent.

ENVS := staging production

DOPPLER_STAGING_CONFIG ?= stg
DOPPLER_PRODUCTION_CONFIG ?= prd
doppler-config = $(if $(filter production,$*),$(DOPPLER_PRODUCTION_CONFIG),$(DOPPLER_STAGING_CONFIG))

# Homebrew's libpq is keg-only, so psql is often not on PATH.
PSQL_PATH := /opt/homebrew/opt/libpq/bin:/usr/local/opt/libpq/bin

check-env = @case '$*' in staging|production) ;; *) echo "unknown environment '$*' (use: $(ENVS))" >&2; exit 1 ;; esac
check-doppler = @command -v doppler >/dev/null 2>&1 || { echo "Doppler CLI is not installed." >&2; exit 1; }
run-doppler = doppler run --config '$(doppler-config)' --

help:
	@echo "make bootstrap-<env>     Cloudflare resources (uses your wrangler login)"
	@echo "make migrate-<env>       apply pending database migrations"
	@echo "make stripe-<env>        Stripe product, prices and webhook"
	@echo "make secrets-<env>       push Doppler values to the Cloudflare Workers"
	@echo "make secrets-list-<env>  list the GitHub Environment's secrets"
	@echo "make setup-<env>         all of the above setup steps, in order"
	@echo "<env> = staging | production; values come from the Doppler config stg | prd"

# Uses the interactive `wrangler login` session rather than the deploy token in
# Doppler: the email steps need permissions the deploy token lacks.
bootstrap-%:
	$(check-env)
	$(check-doppler)
	@$(run-doppler) env -u CLOUDFLARE_API_TOKEN sh scripts/bootstrap.sh $*

migrate-%:
	$(check-env)
	$(check-doppler)
	@$(run-doppler) env PATH="$$PATH:$(PSQL_PATH)" sh scripts/migrate.sh

stripe-%:
	$(check-env)
	$(check-doppler)
	@$(run-doppler) sh scripts/stripe-setup.sh $*

secrets-%:
	$(check-env)
	$(check-doppler)
	@$(run-doppler) sh scripts/sync-secrets.sh $*

secrets-list-%:
	$(check-env)
	@gh secret list --env $*

setup-%:
	@$(MAKE) --no-print-directory bootstrap-$* migrate-$* stripe-$* secrets-$*

.PHONY: help
