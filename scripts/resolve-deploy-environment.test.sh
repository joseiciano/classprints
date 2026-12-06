#!/usr/bin/env bash
# Table test for resolve-deploy-environment.sh.
set -uo pipefail
script="$(cd "$(dirname "$0")" && pwd)/resolve-deploy-environment.sh"
fail=0

# event | ref | requested | expected stdout ("" = must fail)
cases=(
  "push|refs/heads/main||staging"
  "push|refs/tags/v1.2.3||production"
  "push|refs/heads/staging||"
  "push|refs/heads/feature/x||"
  "push|refs/tags/foo||"
  "push|refs/heads/v1.2.3||"
  "push|refs/tags/v1.2||"
  "push|refs/tags/v1.2.3-rc1||"
  "workflow_dispatch|refs/heads/main|staging|staging"
  "workflow_dispatch|refs/tags/v1.2.3|production|production"
  "workflow_dispatch|refs/heads/main|production|"
  "workflow_dispatch|refs/heads/main||"
  "workflow_dispatch|refs/tags/v1.2.3|staging|"
  "workflow_dispatch|refs/heads/feature/x|staging|"
)

for row in "${cases[@]}"; do
  IFS='|' read -r event ref requested expected <<<"$row"
  if out="$("$script" "$event" "$ref" "$requested" 2>/dev/null)"; then status=0; else status=$?; fi
  if [[ -n "$expected" && $status -eq 0 && "$out" == "$expected" ]] || [[ -z "$expected" && $status -ne 0 ]]; then
    echo "ok   $event $ref ${requested:--}"
  else
    echo "FAIL $event $ref ${requested:--} (status=$status out=$out expected=${expected:-reject})"
    fail=1
  fi
done
exit $fail
