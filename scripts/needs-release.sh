#!/usr/bin/env bash
# Usage: needs-release.sh <owner> [--bootstrap]
# Prints "<major> <missing|incomplete|fingerprint|unknown>" per major that needs
# publishing. Exit 2 means the registry was unreadable.
# See docs/development.md#what-counts-as-needs-publishing.
set -euo pipefail

root=$(git rev-parse --show-toplevel)
cd "${root}"

owner=${1:?usage: needs-release.sh <owner> [--bootstrap]}
bootstrap=${2:-}
image=golang-cross

# Registry unreadable is a broken check, not drift: refuse to decide.
tags=$(bash scripts/registry-tags.sh "${owner}" "${image}") || {
  echo "cannot list tags for ${owner}/${image}" >&2
  exit 2
}

while read -r major; do
  version=$(jq -r --arg m "${major}" '.releases[$m].version // empty' versions.json)
  [ -n "${version}" ] || continue
  bare=${version#go}

  # Any release tag whose expected image set is incomplete: resume it rather
  # than reading the fingerprint off an older, complete revision.
  for n in $(git tag -l "v${bare}-*" |
    sed -nE "s/^v${bare}-([0-9]+)$/\1/p" | sort -rn || true); do
    missing=$(bash scripts/missing-images.sh "${owner}" "${major}" "${n}") || {
      echo "cannot list images for ${owner}/${major} revision ${n}" >&2
      exit 2
    }
    if [ -n "${missing}" ]; then
      echo "${major} incomplete"
      continue 2
    fi
  done

  # Newest published revision of this Go patch, from the zig tag that carries
  # the fingerprint: every major builds zig, so it always exists.
  # grep -F on the prefix keeps the dots literal; no escaping to get wrong.
  prefix="v${bare}-"
  newest=$(printf '%s\n' "${tags}" |
    grep -F -- "${prefix}" | grep -E -- '-zig$' |
    sed -E "s/^$(printf '%s' "${prefix}" | sed 's/\./\\./g')([0-9]+)-.*/\1/" |
    sort -n | tail -1 || true)

  if [ -z "${newest}" ]; then
    echo "${major} missing"
    continue
  fi

  # A half-filled revision: some image exists but the expected set does not.
  missing=$(bash scripts/missing-images.sh "${owner}" "${major}" "${newest}") || {
    echo "cannot list images for ${owner}/${image}:${newest}" >&2
    exit 2
  }
  if [ -n "${missing}" ]; then
    echo "${major} incomplete"
    continue
  fi

  if ! published=$(bash scripts/published-fingerprint.sh "${owner}" "${image}" \
    "v${bare}-${newest}-trixie-zig"); then
    echo "cannot read the fingerprint of ${image}:v${bare}-${newest}-trixie-zig" >&2
    exit 2
  fi
  if [ -z "${published}" ]; then
    if [ "${bootstrap}" = "--bootstrap" ]; then
      echo "${major} unknown"
    fi
    continue
  fi

  local_fp=$(bash scripts/build-fingerprint.sh "${major}" zig)
  [ "${published}" = "${local_fp}" ] || echo "${major} fingerprint"
done < <(jq -r '.supported[]' versions.json)
