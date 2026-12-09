#!/bin/bash
# Verify the cross-build references used by the Dockerfiles (golang tags, osx-sdk
# tags, osxcross commit, zig archive); drift means a builder build will fail.
# Usage: scripts/check-os-compat.sh [--verbose]

set -euo pipefail

REPO_ROOT=$(git rev-parse --show-toplevel)
cd "${REPO_ROOT}"

# shellcheck source=scripts/lib/dockerhub.sh
. "${REPO_ROOT}/scripts/lib/dockerhub.sh"

VERBOSE=false
[[ "${1:-}" == "--verbose" ]] && VERBOSE=true

VERSIONS_JSON=versions.json
if [[ ! -f "${VERSIONS_JSON}" ]]; then
  echo "versions.json not found"
  exit 1
fi

missing=0
checked=0
skipped=0

check_http() {
  # $1 = label, $2 = URL. 200/302 = OK, 404 = MISS, else SKIP: 403/429/5xx mean
  # the check failed, not that the reference is gone.
  local label="$1" url="$2" code
  code=$(curl -s -o /dev/null -w '%{http_code}' -L \
    --retry 3 --retry-delay 2 --max-time 30 "${url}") || code=000
  case "${code}" in
  200 | 302)
    checked=$((checked + 1))
    ${VERBOSE} && echo "OK   ${label}"
    return 0
    ;;
  404)
    checked=$((checked + 1))
    echo "MISS ${label} (HTTP 404)"
    missing=$((missing + 1))
    return 1
    ;;
  *)
    skipped=$((skipped + 1))
    echo "SKIP ${label} (HTTP ${code}, could not verify)"
    return 0
    ;;
  esac
}

echo "== golang official images =="
TAGS=$(jq -r '
  .releases | to_entries[] | .key as $m | .value as $v |
  ($v.version | ltrimstr("go")) as $bare |
  $v.codenames[] | "\($bare)-\(.)"
' "${VERSIONS_JSON}")

# Same probe check-update.sh gates a bump on, so the two cannot disagree.
for tag in ${TAGS}; do
  rc=0
  dockerhub_golang_image_published "${tag%-*}" "${tag##*-}" || rc=$?
  case "${rc}" in
  0)
    checked=$((checked + 1))
    ${VERBOSE} && echo "OK   golang:${tag}"
    ;;
  1)
    checked=$((checked + 1))
    echo "MISS golang:${tag}"
    missing=$((missing + 1))
    ;;
  *)
    skipped=$((skipped + 1))
    echo "SKIP golang:${tag} (could not query the registry)"
    ;;
  esac
done

# The osx-sdk repo is private, so use docker manifest inspect (it picks up the
# local login); skipped when docker is unavailable.
echo "== osx-sdk images =="
OSK_SDK_TAGS=$(grep -h '^ARG OSK_SDK=' Dockerfile.builder Dockerfile.zig 2>/dev/null \
  | sed 's/ARG OSK_SDK=//' | sed 's/:-.*//' | sort -u)
if ! command -v docker >/dev/null 2>&1; then
  echo "SKIP osx-sdk check (docker not available)"
else
  for tag in ${OSK_SDK_TAGS}; do
    checked=$((checked + 1))
    if docker manifest inspect "ghcr.io/gythialy/osx-sdk:${tag}" >/dev/null 2>&1; then
      ${VERBOSE} && echo "OK   osx-sdk:${tag}"
    else
      echo "MISS osx-sdk:${tag} (docker manifest inspect failed)"
      missing=$((missing + 1))
    fi
  done
fi

echo "== osxcross commit =="
OSX_CROSS_COMMIT=$(grep '^ARG OSX_CROSS_COMMIT=' Dockerfile.builder 2>/dev/null | sed 's/ARG OSX_CROSS_COMMIT=//' || true)

# What builds is builder.yml's build-arg, not this ARG default: compare both
# and fail on disagreement rather than validate a commit nothing uses.
WF_CROSS=$(grep -E '^[[:space:]]+OSX_CROSS_COMMIT=' .github/workflows/builder.yml 2>/dev/null |
  sed 's/.*OSX_CROSS_COMMIT=//' | tr -d ' ' | head -1 || true)
if [[ -n "${OSX_CROSS_COMMIT}" && -n "${WF_CROSS}" && "${OSX_CROSS_COMMIT}" != "${WF_CROSS}" ]]; then
  checked=$((checked + 1))
  echo "MISS osxcross commit pin disagrees: Dockerfile.builder=${OSX_CROSS_COMMIT} builder.yml=${WF_CROSS}"
  missing=$((missing + 1))
fi
if [[ -n "${OSX_CROSS_COMMIT}" ]]; then
  # GITHUB_TOKEN raises the 60/hour limit, or a shared runner 403s into SKIP.
  api_code=$(curl -s -o /dev/null -w '%{http_code}' -L \
    --retry 3 --retry-delay 2 --max-time 30 \
    ${GITHUB_TOKEN:+-H "Authorization: Bearer ${GITHUB_TOKEN}"} \
    "https://api.github.com/repos/tpoechtrager/osxcross/commits/${OSX_CROSS_COMMIT}") || api_code=000
  case "${api_code}" in
  200)
    checked=$((checked + 1))
    ${VERBOSE} && echo "OK   osxcross commit ${OSX_CROSS_COMMIT:0:8}"
    ;;
  404)
    checked=$((checked + 1))
    echo "MISS osxcross commit ${OSX_CROSS_COMMIT:0:8} (HTTP 404)"
    missing=$((missing + 1))
    ;;
  *)
    skipped=$((skipped + 1))
    echo "SKIP osxcross commit ${OSX_CROSS_COMMIT:0:8} (HTTP ${api_code}, could not verify)"
    ;;
  esac
fi

# ziglang.org periodically drops old archives.
echo "== zig releases =="
ZIG_VERSION=$(grep '^ARG ZIG_VERSION=' Dockerfile.zig 2>/dev/null | sed 's/ARG ZIG_VERSION=//' || true)
if [[ -n "${ZIG_VERSION}" ]]; then
  check_http "zig ${ZIG_VERSION}" \
    "https://ziglang.org/download/${ZIG_VERSION}/zig-x86_64-linux-${ZIG_VERSION}.tar.xz" || true
fi

# Dockerfile.zig normalizes whatever the pinned osx-sdk image ships to
# /osxcross/MacOSX.sdk, so only the tarball's presence is asserted.
echo "== OSX SDK path consistency =="
for df in Dockerfile.zig Dockerfile.builder; do
  [[ -f "${df}" ]] || continue
  OSK_TAG=$(grep '^ARG OSK_SDK=' "${df}" | sed 's/ARG OSK_SDK=//' | sed 's/:-\S*//' | head -1 || true)
  if [[ -z "${OSK_TAG}" ]]; then
    echo "SKIP ${df}: no OSK_SDK"
    continue
  fi
  # Read the shipped SDK from the COPY layer in docker history (needs a local pull).
  SHIPPED=$(docker history "ghcr.io/gythialy/osx-sdk:${OSK_TAG}" --no-trunc \
    --format '{{.CreatedBy}}' 2>/dev/null \
    | grep -o 'MacOSX[0-9]*\.sdk\.tar\.xz' | head -1 || true)
  if [[ -z "${SHIPPED}" ]]; then
    skipped=$((skipped + 1))
    echo "SKIP ${df}: cannot inspect osx-sdk:${OSK_TAG} (not pulled locally)"
    continue
  fi
  checked=$((checked + 1))
  ${VERBOSE} && echo "OK   ${df}: osx-sdk:${OSK_TAG} ships ${SHIPPED}"
done

echo
echo "checked ${checked} references, ${missing} missing, ${skipped} unverifiable"

if [[ "${missing}" -gt 0 ]]; then
  echo "ERROR: build compatibility drift detected"
  echo "Fix the affected references in versions.json / Dockerfile.builder / Dockerfile.zig"
  exit 1
fi

echo "all build references are valid"
