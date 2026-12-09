#!/usr/bin/env bash
# Prune Actions caches: a closed PR's, dead PR refs, then LRU down to QUOTA_GB
# (never refs/heads/*). Env: GH_TOKEN, PR_BRANCH, QUOTA_GB (8), DRY_RUN.

set -euo pipefail

REPO="${GITHUB_REPOSITORY:?}"
QUOTA_GB="${QUOTA_GB:-8}"
DRY_RUN="${DRY_RUN:-}"
PR_BRANCH="${PR_BRANCH:-}"

CACHES_FILE="$(mktemp)"
trap 'rm -f "$CACHES_FILE" "${CACHES_FILE}.new"' EXIT

# An empty list makes add return null, which aborts the arithmetic under set -u.
total_bytes() { jq -s 'map(.size_in_bytes) | add // 0' "$CACHES_FILE"; }
cache_count() { jq -s 'length // 0' "$CACHES_FILE"; }

# --paginate + --jq emits one JSON object per line.
gh api "/repos/${REPO}/actions/caches?per_page=100" --paginate \
  --jq '.actions_caches[]' > "$CACHES_FILE"

total=$(total_bytes)
echo "listed $(cache_count) caches, $((total / 1048576)) MB total (quota ${QUOTA_GB} GB)"

failed=0
delete_cache() {
  local id="$1" out
  if [ -n "$DRY_RUN" ]; then
    echo "  (dry-run) would delete ${id}"
    return 0
  fi
  if out=$(gh api -X DELETE "/repos/${REPO}/actions/caches/${id}" 2>&1); then
    return 0
  fi
  # 404 = already gone (idempotent); anything else is a real error -- a silent
  # failure lets the quota creep back until GitHub evicts refs/heads/*.
  echo "$out" | grep -qiE '404|not found' && return 0
  echo "!! delete ${id} failed: ${out}" >&2
  failed=$((failed + 1))
  return 0
}

# Process substitution, not a pipe: a subshell would lose the failed counter.
if [ -n "$PR_BRANCH" ]; then
  n=$(jq -s --arg ref "$PR_BRANCH" '[.[] | select(.ref == $ref)] | length' "$CACHES_FILE")
  echo "PR closed: deleting ${n} caches on ${PR_BRANCH}"
  while read -r id; do
    delete_cache "$id"
  done < <(jq -r --arg ref "$PR_BRANCH" 'select(.ref == $ref) | .id' "$CACHES_FILE")
  # Drop the rows so the quota figure means "still live"; a dry run must not,
  # or it reports freed space.
  if [ -z "$DRY_RUN" ]; then
    jq --arg ref "$PR_BRANCH" 'select(.ref != $ref)' "$CACHES_FILE" > "${CACHES_FILE}.new"
    mv "${CACHES_FILE}.new" "$CACHES_FILE"
  fi
fi

while read -r ref; do
  [ -z "$ref" ] && continue
  pr_num="${ref#refs/pull/}"; pr_num="${pr_num%%/*}"
  # A failed lookup must not read as closed -- that deletes a live PR's cache.
  state=$(gh pr view "$pr_num" --json state --jq '.state' 2>/dev/null) || state=UNKNOWN
  if [ "$state" = "CLOSED" ] || [ "$state" = "MERGED" ]; then
    n=$(jq -s --arg ref "$ref" '[.[] | select(.ref == $ref)] | length' "$CACHES_FILE")
    echo "dead PR #${pr_num}: deleting ${n} caches"
    while read -r id; do
      delete_cache "$id"
    done < <(jq -r --arg ref "$ref" 'select(.ref == $ref) | .id' "$CACHES_FILE")
    if [ -z "$DRY_RUN" ]; then
      jq --arg ref "$ref" 'select(.ref != $ref)' "$CACHES_FILE" > "${CACHES_FILE}.new"
      mv "${CACHES_FILE}.new" "$CACHES_FILE"
    fi
  elif [ "$state" = "UNKNOWN" ]; then
    echo "PR #${pr_num}: state unknown (lookup failed), keeping its caches"
  fi
done < <(jq -r 'select(.ref | startswith("refs/pull/")) | .ref' "$CACHES_FILE" | sort -u)

total=$(total_bytes)
quota_bytes=$((QUOTA_GB * 1024 * 1024 * 1024))
if [ "$total" -gt "$quota_bytes" ]; then
  echo "over quota ($((total / 1048576)) MB > ${QUOTA_GB} GB): evicting LRU (non-main)"
  while read -r id size key; do
    [ "$total" -le "$quota_bytes" ] && break
    echo "  evict $((size / 1048576)) MB ${key:0:48}"
    delete_cache "$id"
    # Only a real deletion frees quota.
    [ -n "$DRY_RUN" ] || total=$((total - size))
  done < <(jq -s -r 'sort_by(.last_accessed_at // "1970-01-01T00:00:00Z")
                     | map(select(.ref | startswith("refs/heads/") | not))
                     | .[] | "\(.id) \(.size_in_bytes) \(.key)"' "$CACHES_FILE")
fi

echo "done: $((total / 1048576)) MB remaining"

if [ "${failed}" -gt 0 ]; then
  echo "ERROR: ${failed} cache deletion(s) failed" >&2
  exit 1
fi
