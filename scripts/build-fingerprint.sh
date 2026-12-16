#!/usr/bin/env bash
# Usage: build-fingerprint.sh <tools|major> [zig|osxcross|main]
#        build-fingerprint.sh tools <go-version> <codename>
# Prints a hash over the inputs that decide an image's contents. See
# docs/development.md#what-counts-as-needs-publishing for why it is not the SHA.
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
  [ $# -ge 3 ] || {
    echo "usage: build-fingerprint.sh tools <go-version> <codename>" >&2
    exit 2
  }
  # The tools image varies by both build args; the Dockerfile alone is not
  # the input set.
  {
    cat Dockerfile.tools
    printf '%s\n%s\n' "$2" "$3"
  } | digest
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
