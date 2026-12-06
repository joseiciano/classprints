#!/usr/bin/env bash
# Maps a git ref to a deploy environment.
# Usage: resolve-deploy-environment.sh <event-name> <git-ref> [requested-environment]
#   refs/heads/main        -> staging
#   refs/tags/vX.Y.Z       -> production
# For workflow_dispatch, requested-environment must equal the resolved one.
# Prints the environment on stdout; exits non-zero with a message on stderr otherwise.
set -euo pipefail

event_name="${1:?event name required}"
git_ref="${2:?git ref required}"
requested="${3:-}"

case "$git_ref" in
  refs/heads/main) resolved=staging ;;
  refs/tags/v*)
    if [[ ! "$git_ref" =~ ^refs/tags/v[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
      echo "Release tags must match vX.Y.Z; got $git_ref" >&2
      exit 1
    fi
    resolved=production
    ;;
  *)
    echo "Deployments must run from main or a vX.Y.Z tag; got $git_ref" >&2
    exit 1
    ;;
esac

if [[ "$event_name" == "workflow_dispatch" && "$requested" != "$resolved" ]]; then
  echo "Manual deployment mismatch: $git_ref deploys to $resolved, not ${requested:-<none>}" >&2
  exit 1
fi

echo "$resolved"
