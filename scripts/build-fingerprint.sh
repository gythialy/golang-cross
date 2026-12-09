#!/usr/bin/env bash
# Print the build-input fingerprint of an image: a hash over the files and the
# manifest entry that decide what goes into it, and nothing else.
#
# Not the commit SHA from org.opencontainers.image.revision -- that moves on
# every merge, so a docs-only commit would read as "needs rebuilding". This
# changes only when the image itself would.
#
# Usage: build-fingerprint.sh <tools|major> [builder]
#   build-fingerprint.sh tools            # Dockerfile.tools
#   build-fingerprint.sh 1.27 zig         # Dockerfile.tools + Dockerfile.zig + manifest entry
#   build-fingerprint.sh 1.24 osxcross    # Dockerfile.tools + Dockerfile.builder + manifest entry
set -euo pipefail

root=$(git rev-parse --show-toplevel)
cd "${root}"

scope=${1:?usage: build-fingerprint.sh <tools|major> [builder]}
builder=${2:-zig}

digest() {
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum | awk '{print $1}'
  else
    shasum -a 256 | awk '{print $1}'
  fi
}

if [[ "${scope}" == tools ]]; then
  digest <Dockerfile.tools
  exit 0
fi

case "${builder}" in
zig) dockerfile=Dockerfile.zig ;;
osxcross) dockerfile=Dockerfile.builder ;;
main) dockerfile=Dockerfile ;;
*)
  echo "unknown builder: ${builder}" >&2
  exit 2
  ;;
esac

[[ -f "${dockerfile}" ]] || {
  echo "missing ${dockerfile}" >&2
  exit 2
}

# -S so a key reorder in versions.json cannot change the result.
# `// empty` first: a missing key still renders an object of nulls, which would
# otherwise fingerprint to a stable-looking hash for a major that does not exist.
entry=$(jq -S -c --arg m "${scope}" '.releases[$m] // empty | {version, codenames, builders}' versions.json)
[[ -n "${entry}" ]] || {
  echo "versions.json has no releases.${scope}" >&2
  exit 2
}

{
  cat Dockerfile.tools
  cat "${dockerfile}"
  printf '%s' "${entry}"
} | digest
