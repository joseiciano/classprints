#!/bin/sh
# scripts/sync-secrets.sh — push secret values into the matching Cloudflare
# account's Workers via `wrangler secret put` (TASK-016, SEC-002).
# Usage:
#   scripts/sync-secrets.sh staging|production [app ...]
#
# Values come from the environment; `make secrets-<env>` loads them from Doppler.
# Values are piped to wrangler via stdin, never as CLI arguments.
#
# Required env (values only; the script never echoes them):
#   CLOUDFLARE_API_TOKEN   deploy token for the target account
#   CLOUDFLARE_ACCOUNT_ID  target account ID
#   BETTER_AUTH_SECRET     API worker auth secret
#   STRIPE_SECRET_KEY      API worker Stripe key
#   STRIPE_WEBHOOK_SECRET  API worker Stripe webhook secret
#   LLM_API_KEY            optimizer worker key (optional)

set -eu

ENVIRONMENT="${1:-}"
case "$ENVIRONMENT" in
  staging|production) ;;
  *)
    echo "usage: scripts/sync-secrets.sh staging|production [app ...]" >&2
    echo "  apps: seating-backend email-worker seating-worker (default: all)" >&2
    exit 1
    ;;
esac

# Remaining args: [app ...]. Shift so the environment positional is never
# mistaken for an app name.
if [ "$#" -gt 0 ]; then shift; fi

APP_ARGS=""
for arg in "$@"; do
  APP_ARGS="$APP_ARGS $arg"
done

REPO_ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)

put_secret() {
  # put_secret <APP_DIR> <VAR_NAME> — reads the value from the environment.
  app_dir=$1
  var_name=$2
  eval "value=\${$var_name:-}"
  if [ -z "$value" ]; then
    echo "  $var_name: SKIPPED (not set in environment)"
    return 0
  fi
  # wrangler lives in each app's node_modules (pnpm workspace), not on PATH.
  WRANGLER="$REPO_ROOT/$app_dir/node_modules/.bin/wrangler"
  [ -x "$WRANGLER" ] || WRANGLER=wrangler
  # Top-level config = staging; production must target env.production.
  env_flag=""
  [ "$ENVIRONMENT" = "production" ] && env_flag="--env production"
  # shellcheck disable=SC2086
  if out=$(printf '%s' "$value" | (cd "$REPO_ROOT/$app_dir" && "$WRANGLER" secret put "$var_name" $env_flag 2>&1)); then
    echo "  $var_name: set ($app_dir)"
  else
    echo "  $var_name: FAILED ($app_dir)" >&2
    printf '%s\n' "$out" | grep -E "ERROR|code:|\[code|not found|Authentication" | sed 's/^/      /' >&2
    return 1
  fi
}

: "${CLOUDFLARE_API_TOKEN:?CLOUDFLARE_API_TOKEN must be set (run through make secrets-<env>, which loads it from Doppler)}"

APPS="${APP_ARGS:- apps/seating-backend apps/seating-worker apps/assignment-worker}"
for app in $APPS; do
  case "$app" in
    apps/seating-backend|seating-backend)
      put_secret "$app" BETTER_AUTH_SECRET
      put_secret "$app" STRIPE_SECRET_KEY
      put_secret "$app" STRIPE_WEBHOOK_SECRET
      ;;
    apps/seating-worker|seating-worker)
      put_secret "$app" LLM_API_KEY
      ;;
    apps/assignment-worker|assignment-worker)
      put_secret "$app" LLM_API_KEY
      ;;
  esac
done

echo
echo "Verify with: wrangler secret list --config <app>/wrangler.jsonc"
