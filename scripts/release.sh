#!/usr/bin/env bash
# Tag a verified main commit for production release.
#
# Usage: scripts/release.sh <patch|minor|major> [--sha <sha>] [--dry-run]
#
# The commit must be on origin/main and have a successful post-cutover
# deploy.yml run (staging proof). Only the annotated tag is pushed, never a branch.
set -euo pipefail

# Deploy runs created before this time do not count as staging proof.
# Placeholder in the far future: every run is pre-cutover, so the script refuses
# until the cutover merge sets the real time.
CUTOVER_TIME="2099-01-01T00:00:00Z"
REMOTE="origin"
MAIN_REF="${REMOTE}/main"
WORKFLOW="deploy.yml"

die() {
  echo "release: error: $*" >&2
  exit 1
}

usage() {
  echo "Usage: scripts/release.sh <patch|minor|major> [--sha <sha>] [--dry-run]" >&2
  exit 2
}

# Print the next version for a bump. Args: <bump> <latest tag or empty>.
next_version() {
  local bump="$1" latest="$2" major minor patch
  if [[ -z "$latest" ]]; then
    case "$bump" in
      patch) echo "v0.0.1" ;;
      minor) echo "v0.1.0" ;;
      major) echo "v1.0.0" ;;
    esac
    return
  fi
  IFS=. read -r major minor patch <<<"${latest#v}"
  case "$bump" in
    patch) patch=$((patch + 1)) ;;
    minor) minor=$((minor + 1)); patch=0 ;;
    major) major=$((major + 1)); minor=0; patch=0 ;;
  esac
  echo "v${major}.${minor}.${patch}"
}

# Highest existing vX.Y.Z tag, or empty.
latest_tag() {
  local tags
  tags="$(git tag --list 'v*')" || die "could not list tags"
  { grep -E '^v(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$' <<<"$tags" || true; } | sort -V | tail -n 1
}

# SHAs of successful push-triggered deploy runs on main created after the cutover.
# Arg: optional commit SHA to scope the query to. Without it, the newest 200 runs are read.
proven_shas() {
  local limit=200 runs count
  local args=(--workflow "$WORKFLOW" --branch main --status success --event push --json headSha,createdAt,conclusion)
  if [[ -n "${1:-}" ]]; then
    args+=(--commit "$1" --limit "$limit")
  else
    args+=(--limit "$limit")
  fi
  runs="$(gh run list "${args[@]}")" || die "gh run list failed"
  if [[ -z "${1:-}" ]]; then
    count="$(jq 'length' <<<"$runs")" || die "could not parse gh run list output"
    [[ "$count" -lt "$limit" ]] || die "gh returned $limit runs, so older runs may be cut off; pass --sha to check one commit"
  fi
  jq -r --arg cutover "$CUTOVER_TIME" \
    '.[] | select(.conclusion == "success" and ((.createdAt | fromdateiso8601) > ($cutover | fromdateiso8601))) | .headSha' <<<"$runs" \
    || die "could not parse gh run list output"
}

main() {
  local bump="" sha="" dry_run=0 explicit_sha=0
  [[ $# -ge 1 ]] || usage
  bump="$1"
  shift
  case "$bump" in
    patch | minor | major) ;;
    *) usage ;;
  esac
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --dry-run) dry_run=1 ;;
      --sha)
        [[ $# -ge 2 ]] || usage
        [[ -n "$2" ]] || die "--sha needs a value"
        sha="$2"
        explicit_sha=1
        shift
        ;;
      *) usage ;;
    esac
    shift
  done
  if [[ "$explicit_sha" -eq 1 && ! "$sha" =~ ^[0-9a-fA-F]{7,40}$ ]]; then
    die "--sha must be 7 to 40 hex characters"
  fi

  command -v gh >/dev/null || die "gh is not installed"
  command -v jq >/dev/null || die "jq is not installed"
  gh auth status >/dev/null 2>&1 || die "gh is not authenticated; run 'gh auth login'"

  git fetch --quiet "$REMOTE" "+refs/heads/main:refs/remotes/${MAIN_REF}" || die "could not fetch main from $REMOTE"
  git fetch --quiet --tags "$REMOTE" || die "could not fetch tags from $REMOTE"

  local proven
  if [[ "$explicit_sha" -eq 1 ]]; then
    sha="$(git rev-parse --verify --quiet "${sha}^{commit}")" || die "unknown commit: $sha"
    git merge-base --is-ancestor "$sha" "$MAIN_REF" || die "$sha is not on $MAIN_REF"
    proven="$(proven_shas "$sha")"
    grep -qx "$sha" <<<"$proven" \
      || die "$sha has no successful push $WORKFLOW run on main created after the cutover ($CUTOVER_TIME)"
  else
    proven="$(proven_shas)"
    [[ -n "$proven" ]] || die "no successful push $WORKFLOW run on main was created after the cutover ($CUTOVER_TIME)"
    local candidate
    while read -r candidate; do
      if grep -qx "$candidate" <<<"$proven"; then
        sha="$candidate"
        break
      fi
    done < <(git rev-list --first-parent "$MAIN_REF")
    [[ -n "$sha" ]] || die "no main commit has a successful $WORKFLOW run created after the cutover ($CUTOVER_TIME)"
  fi

  local previous new
  previous="$(latest_tag)"
  new="$(next_version "$bump" "$previous")"
  local remote_tag
  remote_tag="$(git ls-remote --tags "$REMOTE" "refs/tags/$new")" || die "could not list tags on $REMOTE"
  if git rev-parse --verify --quiet "refs/tags/$new" >/dev/null || [[ -n "$remote_tag" ]]; then
    die "tag $new already exists"
  fi

  echo "SHA:          $sha"
  echo "Previous tag: ${previous:-none}"
  echo "New tag:      $new"
  echo "Commits:"
  if [[ -n "$previous" ]]; then
    git log --oneline "${previous}..${sha}"
  else
    git log --oneline "$sha"
  fi

  if [[ "$dry_run" -eq 1 ]]; then
    echo "Dry run: no tag created."
    return
  fi

  git tag -a "$new" "$sha" -m "Release $new" || die "could not create tag $new"
  if ! git push "$REMOTE" "refs/tags/$new"; then
    git tag -d "$new" >/dev/null
    die "could not push tag $new; the local tag was removed"
  fi
  echo "Pushed $new"
}

main "$@"
