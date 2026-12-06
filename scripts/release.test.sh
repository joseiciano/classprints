#!/usr/bin/env bash
# Tests for scripts/release.sh against a throwaway git repo with a fake origin
# and a gh stub. Never touches the real repo, GitHub, or tags.
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SRC="$SCRIPT_DIR/release.sh"
ROOT="$(mktemp -d)"
trap 'rm -rf "$ROOT"' EXIT

PASS=0
FAIL=0
OUT=""
CODE=0
CUTOVER="2026-01-01T00:00:00Z"

# Copy of the script with the cutover constant set for tests.
sed "s/^CUTOVER_TIME=.*/CUTOVER_TIME=\"$CUTOVER\"/" "$SRC" >"$ROOT/release.sh"
chmod +x "$ROOT/release.sh"

mkdir -p "$ROOT/bin"
cat >"$ROOT/bin/gh" <<'STUB'
#!/usr/bin/env bash
case "$1 $2" in
  "auth status") [[ "${GH_STUB_AUTH:-ok}" == "ok" ]] && exit 0 || { echo "not logged in" >&2; exit 1; } ;;
  "run list")
    shift 2
    # Assert the exact query the script must send.
    args=" $* "
    for want in " --workflow deploy.yml " " --branch main " " --status success " " --event push " " --json headSha,createdAt,conclusion " " --limit 200 "; do
      [[ "$args" == *"$want"* ]] || { echo "gh stub: missing flag:$want got:$*" >&2; exit 1; }
    done
    if [[ -n "${GH_STUB_EXPECT_COMMIT:-}" ]]; then
      [[ "$args" == *" --commit $GH_STUB_EXPECT_COMMIT "* ]] || { echo "gh stub: expected --commit $GH_STUB_EXPECT_COMMIT got:$*" >&2; exit 1; }
    elif [[ "$args" == *" --commit "* ]]; then
      echo "gh stub: unexpected --commit" >&2; exit 1
    fi
    # Simulate another release landing on origin after the script fetched.
    if [[ -n "${GH_STUB_ORIGIN_TAG:-}" ]]; then
      git -C "$GH_STUB_ORIGIN" tag "$GH_STUB_ORIGIN_TAG" "$(git -C "$GH_STUB_ORIGIN" rev-parse main)"
    fi
    # Simulate origin becoming unreachable after the fetch.
    if [[ -n "${GH_STUB_BREAK_ORIGIN:-}" ]]; then
      mv "$GH_STUB_ORIGIN" "$GH_STUB_ORIGIN.gone"
    fi
    cat "$GH_STUB_RUNS"
    ;;
  *) echo "gh stub: unexpected args: $*" >&2; exit 1 ;;
esac
STUB
chmod +x "$ROOT/bin/gh"

# Fresh origin + clone. Commits c1..c4 on main; c3 is docs-only (no run).
new_repo() {
  rm -rf "$ROOT/origin.git" "$ROOT/work"
  git init -q --bare -b main "$ROOT/origin.git"
  git clone -q "$ROOT/origin.git" "$ROOT/work" 2>/dev/null
  (
    cd "$ROOT/work" || exit 1
    git config user.email t@example.com
    git config user.name Test
    git checkout -q -b main
    for n in 1 2 3 4; do
      echo "$n" >"f$n"
      git add .
      git commit -q -m "c$n"
    done
    git push -q origin main
  )
  SHA1="$(git -C "$ROOT/work" rev-parse HEAD~3)"
  SHA2="$(git -C "$ROOT/work" rev-parse HEAD~2)"
  SHA3="$(git -C "$ROOT/work" rev-parse HEAD~1)"
  SHA4="$(git -C "$ROOT/work" rev-parse HEAD)"
  # c2 and c4 deployed after cutover; c3 is docs-only.
  write_runs "$SHA2" "2026-02-01T00:00:00Z" "$SHA4" "2026-03-01T00:00:00Z"
}

write_runs() {
  local out="$ROOT/runs.json" first=1
  printf '[' >"$out"
  while [[ $# -ge 2 ]]; do
    [[ $first -eq 1 ]] || printf ',' >>"$out"
    printf '{"headSha":"%s","createdAt":"%s","conclusion":"success"}' "$1" "$2" >>"$out"
    first=0
    shift 2
  done
  printf ']' >>"$out"
}

tag_at() { git -C "$ROOT/work" tag -a "$1" "$2" -m "$1" && git -C "$ROOT/work" push -q origin "refs/tags/$1"; }

run_release() {
  local a prev="" commit=""
  for a in "$@"; do [[ "$prev" == "--sha" ]] && commit="$a"; prev="$a"; done
  # Expect --commit only for a resolvable explicit sha.
  if [[ -n "$commit" ]] && git -C "$ROOT/work" rev-parse --verify --quiet "${commit}^{commit}" >/dev/null; then
    export GH_STUB_EXPECT_COMMIT
    GH_STUB_EXPECT_COMMIT="$(git -C "$ROOT/work" rev-parse "${commit}^{commit}")"
  else
    unset GH_STUB_EXPECT_COMMIT
  fi
  OUT="$(cd "$ROOT/work" && PATH="$ROOT/bin:$PATH" GH_STUB_ORIGIN="$ROOT/origin.git" GH_STUB_RUNS="$ROOT/runs.json" "$ROOT/release.sh" "$@" 2>&1)"
  CODE=$?
}

check() {
  local name="$1" ok="$2"
  if [[ "$ok" == "1" ]]; then
    PASS=$((PASS + 1))
    echo "ok   $name"
  else
    FAIL=$((FAIL + 1))
    echo "FAIL $name"
    echo "     exit=$CODE out=$OUT"
  fi
}

expect_fail() { # name, message substring
  [[ $CODE -ne 0 && "$OUT" == *"$2"* ]] && check "$1" 1 || check "$1" 0
}

expect_new_tag() { # name, tag
  [[ $CODE -eq 0 && "$OUT" == *"New tag:      $2"* ]] && check "$1" 1 || check "$1" 0
}

# --- Task 1: arguments and version math
new_repo
run_release
[[ $CODE -ne 0 ]] && check "no args fails" 1 || check "no args fails" 0
run_release bogus --dry-run
[[ $CODE -ne 0 ]] && check "bad bump fails" 1 || check "bad bump fails" 0
run_release patch --sha
[[ $CODE -ne 0 ]] && check "--sha without value fails" 1 || check "--sha without value fails" 0
run_release patch --sha '--dry-run; rm -rf x'
expect_fail "malformed sha rejected" "hex characters"
run_release patch --nope
[[ $CODE -ne 0 ]] && check "unknown flag fails" 1 || check "unknown flag fails" 0

run_release patch --dry-run; expect_new_tag "first tag patch" "v0.0.1"
run_release minor --dry-run; expect_new_tag "first tag minor" "v0.1.0"
run_release major --dry-run; expect_new_tag "first tag major" "v1.0.0"

tag_at v1.2.9 "$SHA1"
tag_at v1.10.0 "$SHA1"
git -C "$ROOT/work" tag not-a-version "$SHA1"
run_release patch --dry-run; expect_new_tag "patch from highest tag (v1.10.0)" "v1.10.1"
run_release minor --dry-run; expect_new_tag "minor resets patch" "v1.11.0"
run_release major --dry-run; expect_new_tag "major resets minor and patch" "v2.0.0"

# --- Task 2: ancestry and staging proof
new_repo
git -C "$ROOT/work" checkout -q -b side
echo x >"$ROOT/work/side"
git -C "$ROOT/work" add . && git -C "$ROOT/work" commit -q -m side
SIDE="$(git -C "$ROOT/work" rev-parse HEAD)"
write_runs "$SIDE" "2026-02-01T00:00:00Z"
run_release patch --sha "$SIDE" --dry-run
expect_fail "sha not on origin/main refused" "is not on origin/main"

new_repo
run_release patch --sha "$SHA3" --dry-run
expect_fail "sha without staging run refused" "no successful push deploy.yml run"

write_runs "$SHA3" "2025-06-01T00:00:00Z"
run_release patch --sha "$SHA3" --dry-run
expect_fail "pre-cutover run does not count" "no successful push deploy.yml run"

printf '[{"headSha":"%s","createdAt":"2026-02-01T00:00:00Z","conclusion":"failure"}]' "$SHA3" >"$ROOT/runs.json"
run_release patch --sha "$SHA3" --dry-run
expect_fail "failed run does not count" "no successful push deploy.yml run"

new_repo
run_release patch --sha deadbeef --dry-run
expect_fail "unknown sha refused" "unknown commit"

new_repo
git -C "$ROOT/origin.git" tag v0.0.3 "$SHA1"
run_release patch --sha "$SHA4" --dry-run
expect_new_tag "fetch brings remote tags in" "v0.0.4"

new_repo
OUT="$(cd "$ROOT/work" && PATH="$ROOT/bin:$PATH" GH_STUB_AUTH=bad GH_STUB_ORIGIN="$ROOT/origin.git" GH_STUB_RUNS="$ROOT/runs.json" "$ROOT/release.sh" patch --dry-run 2>&1)"
CODE=$?
expect_fail "unauthenticated gh refused" "not authenticated"

# The computed tag appears on origin after the fetch: the script must refuse.
new_repo
OUT="$(cd "$ROOT/work" && PATH="$ROOT/bin:$PATH" GH_STUB_ORIGIN_TAG=v0.0.1 GH_STUB_EXPECT_COMMIT="$SHA4" GH_STUB_ORIGIN="$ROOT/origin.git" GH_STUB_RUNS="$ROOT/runs.json" "$ROOT/release.sh" patch --sha "$SHA4" 2>&1)"
CODE=$?
expect_fail "existing tag refused" "already exists"
[[ -z "$(git -C "$ROOT/work" tag --list)" ]] && check "refusal creates no local tag" 1 || check "refusal creates no local tag" 0

# --- Task 3: default SHA and dry-run
new_repo
tag_at v0.1.0 "$SHA1"
run_release patch --dry-run
[[ $CODE -eq 0 && "$OUT" == *"SHA:          $SHA4"* ]] && check "default sha is newest proven main commit" 1 || check "default sha is newest proven main commit" 0
[[ "$OUT" == *"Previous tag: v0.1.0"* && "$OUT" == *"c4"* && "$OUT" == *"c3"* && "$OUT" == *"c2"* && "$OUT" != *" c1"* ]] \
  && check "dry-run lists previous tag and included commits" 1 || check "dry-run lists previous tag and included commits" 0

write_runs "$SHA2" "2026-02-01T00:00:00Z"
run_release patch --dry-run
[[ "$OUT" == *"SHA:          $SHA2"* ]] && check "default sha skips newer docs-only commits" 1 || check "default sha skips newer docs-only commits" 0

write_runs "$SHA2" "2026-02-01T00:00:00Z" "$SHA4" "2026-03-01T00:00:00Z"
BEFORE="$(git -C "$ROOT/work" tag --list | sort)"
REMOTE_BEFORE="$(git -C "$ROOT/origin.git" tag --list | sort)"
run_release minor --dry-run
[[ "$(git -C "$ROOT/work" tag --list | sort)" == "$BEFORE" && "$(git -C "$ROOT/origin.git" tag --list | sort)" == "$REMOTE_BEFORE" ]] \
  && check "dry-run creates no tag locally or on origin" 1 || check "dry-run creates no tag locally or on origin" 0

new_repo
write_runs
run_release patch --dry-run
expect_fail "no proven commit at all refused" "no successful push deploy.yml run"

# --- Task 4: tag push
new_repo
tag_at v0.1.0 "$SHA1"
MAIN_BEFORE="$(git -C "$ROOT/origin.git" rev-parse refs/heads/main)"
run_release minor --sha "$SHA2"
TYPE="$(git -C "$ROOT/origin.git" cat-file -t refs/tags/v0.2.0 2>&1)"
[[ $CODE -eq 0 && "$TYPE" == "tag" ]] && check "annotated tag pushed to origin" 1 || check "annotated tag pushed to origin" 0
[[ "$(git -C "$ROOT/origin.git" rev-parse 'v0.2.0^{commit}')" == "$SHA2" ]] && check "tag points at chosen sha" 1 || check "tag points at chosen sha" 0
[[ "$(git -C "$ROOT/origin.git" rev-parse refs/heads/main)" == "$MAIN_BEFORE" ]] && check "origin main unchanged" 1 || check "origin main unchanged" 0

run_release minor --sha "$SHA2" --dry-run
expect_new_tag "next release moves on after a push" "v0.3.0"

# --- Review fixes
new_repo
run_release patch --sha ""
expect_fail "empty --sha refused" "--sha needs a value"

# A rejected push leaves no local tag behind.
new_repo
printf '#!/usr/bin/env bash\necho "rejected by hook" >&2\nexit 1\n' >"$ROOT/origin.git/hooks/pre-receive"
chmod +x "$ROOT/origin.git/hooks/pre-receive"
run_release patch --sha "$SHA2"
expect_fail "rejected push fails" "could not push tag"
[[ -z "$(git -C "$ROOT/work" tag --list)" ]] && check "rejected push leaves no local tag" 1 || check "rejected push leaves no local tag" 0
rm -f "$ROOT/origin.git/hooks/pre-receive"
run_release patch --sha "$SHA2" --dry-run
expect_new_tag "next run reuses the version after a rejected push" "v0.0.1"

# ls-remote failure is reported, not treated as "no tag".
new_repo
OUT="$(cd "$ROOT/work" && PATH="$ROOT/bin:$PATH" GH_STUB_BREAK_ORIGIN=1 GH_STUB_EXPECT_COMMIT="$SHA2" GH_STUB_ORIGIN="$ROOT/origin.git" GH_STUB_RUNS="$ROOT/runs.json" "$ROOT/release.sh" patch --sha "$SHA2" 2>&1)"
CODE=$?
expect_fail "ls-remote failure refused" "could not list tags"

# Cutover boundary: a run at the exact cutover instant is excluded; one second later counts.
new_repo
write_runs "$SHA2" "$CUTOVER"
run_release patch --sha "$SHA2" --dry-run
expect_fail "run at exact cutover instant excluded" "no successful push deploy.yml run"
write_runs "$SHA2" "2026-01-01T00:00:01Z"
run_release patch --sha "$SHA2" --dry-run
[[ $CODE -eq 0 ]] && check "run one second after cutover counts" 1 || check "run one second after cutover counts" 0

# Default path with no qualifying runs dies early.
new_repo
write_runs "$SHA2" "$CUTOVER"
run_release patch --dry-run
expect_fail "empty proven list refused" "no successful push deploy.yml run"

# Exactly 200 rows may be truncated: refuse on the default path.
new_repo
{ printf '['; for i in $(seq 1 200); do [[ $i -gt 1 ]] && printf ','; printf '{"headSha":"%s","createdAt":"2026-02-01T00:00:00Z","conclusion":"success"}' "$SHA2"; done; printf ']'; } >"$ROOT/runs.json"
run_release patch --dry-run
expect_fail "200 rows refused on default path" "older runs may be cut off"

# Default SHA search follows first-parent history of origin/main.
new_repo
write_runs "$SHA2" "2026-02-01T00:00:00Z"
run_release patch --dry-run
[[ "$OUT" == *"SHA:          $SHA2"* ]] && check "default sha on first-parent history" 1 || check "default sha on first-parent history" 0

echo "passed=$PASS failed=$FAIL"
[[ $FAIL -eq 0 ]]
