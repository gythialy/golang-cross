#!/usr/bin/env bash
# Print the majors whose published images no longer match their build inputs,
# one per line as "<major> <reason>".
#
# A major needs publishing when either:
#   version      versions.json pins a different Go patch than the newest image
#   fingerprint  the build inputs changed since that image was built (a tool pin,
#                a Dockerfile edit) with the Go version untouched
#
# `unknown` means the image predates the fingerprint label, so the inputs cannot
# be compared. It is not treated as changed: publishing every major on the first
# merge after this lands would rebuild images that are fine. Pass --bootstrap to
# publish them anyway.
#
# Usage: needs-release.sh <owner> [--bootstrap]
set -euo pipefail

root=$(git rev-parse --show-toplevel)
cd "${root}"

owner=${1:?usage: needs-release.sh <owner> [--bootstrap]}
bootstrap=${2:-}
image=golang-cross

while read -r major; do
  version=$(jq -r --arg m "${major}" '.releases[$m].version // empty' versions.json)
  [ -n "${version}" ] || continue
  bare=${version#go}

  # Newest published revision of this Go patch, from the zig tag that carries
  # the fingerprint: every major builds zig, so it always exists.
  # grep -F on the prefix keeps the dots literal; no escaping to get wrong.
  prefix="v${bare}-"
  newest=$(bash scripts/registry-tags.sh "${owner}" "${image}" |
    grep -F -- "${prefix}" | grep -E -- '-zig$' |
    sed -E "s/^$(printf '%s' "${prefix}" | sed 's/\./\\./g')([0-9]+)-.*/\1/" |
    sort -n | tail -1 || true)

  if [ -z "${newest}" ]; then
    echo "${major} missing"
    continue
  fi

  published=$(bash scripts/published-fingerprint.sh "${owner}" "${image}" \
    "v${bare}-${newest}-trixie-zig" || true)
  if [ -z "${published}" ]; then
    if [ "${bootstrap}" = "--bootstrap" ]; then
      echo "${major} unknown"
    fi
    continue
  fi

  local_fp=$(bash scripts/build-fingerprint.sh "${major}" zig)
  [ "${published}" = "${local_fp}" ] || echo "${major} fingerprint"
done < <(jq -r '.supported[]' versions.json)
