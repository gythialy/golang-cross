#!/usr/bin/env bash
# Print the build-input fingerprint recorded on a published image, or nothing
# when the image has no such label (published before the label existed).
#
# Usage: published-fingerprint.sh <owner> <image> <tag>
set -euo pipefail

owner=${1:?usage: published-fingerprint.sh <owner> <image> <tag>}
image=${2:?}
tag=${3:?}
# ghcr requires a lowercase namespace; macOS ships bash 3.2, so no ${var,,}.
owner=$(printf '%s' "${owner}" | tr '[:upper:]' '[:lower:]')
image=$(printf '%s' "${image}" | tr '[:upper:]' '[:lower:]')

CURL="curl -fsSL --retry 3 --retry-delay 2 --max-time 30"

token=$($CURL "https://ghcr.io/token?scope=repository:${owner}/${image}:pull" |
  sed -n 's/.*"token":"\([^"]*\)".*/\1/p')
[ -n "${token}" ] || {
  echo "no anonymous token for ${owner}/${image}" >&2
  exit 2
}

manifest=$($CURL -H "Authorization: Bearer ${token}" \
  -H "Accept: application/vnd.oci.image.index.v1+json, application/vnd.docker.distribution.manifest.list.v2+json, application/vnd.oci.image.manifest.v1+json, application/vnd.docker.distribution.manifest.v2+json" \
  "https://ghcr.io/v2/${owner}/${image}/manifests/${tag}") || exit 2

# A multi-arch index carries no config of its own: read one child manifest.
apply_digest=$(printf '%s' "${manifest}" |
  jq -r '.config.digest // empty')
if [ -z "${apply_digest}" ]; then
  apply_digest=$(printf '%s' "${manifest}" |
    jq -r '.manifests[0].digest // empty')
  [ -n "${apply_digest}" ] || exit 2
  child=$($CURL -H "Authorization: Bearer ${token}" \
    -H "Accept: application/vnd.oci.image.manifest.v1+json, application/vnd.docker.distribution.manifest.v2+json" \
    "https://ghcr.io/v2/${owner}/${image}/manifests/${apply_digest}") || exit 2
  apply_digest=$(printf '%s' "${child}" | jq -r '.config.digest // empty')
  [ -n "${apply_digest}" ] || exit 2
fi

$CURL -H "Authorization: Bearer ${token}" \
  "https://ghcr.io/v2/${owner}/${image}/blobs/${apply_digest}" |
  jq -r '.config.Labels["io.gythialy.build-fingerprint"] // empty'
