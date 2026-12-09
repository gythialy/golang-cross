#!/usr/bin/env bash
# Print the images a release of <major> at revision <N> still has to publish,
# one "repo:tag" per line. Empty output means the release is complete.
#
# The expected set is exactly what release-golang-cross.yml's skip guard checks:
# the tools base for every codename, the zig image for every codename plus the
# codename-less vX.Y.Z-N alias (owned by trixie), and for osxcross both the
# builder base and the main image built FROM it.
#
# Exit 2 means the registry could not be read. Callers must treat that as
# "refuse to decide", never as "nothing is published".
#
# Usage: missing-images.sh <owner> <major> <revision>
set -euo pipefail

root=$(git rev-parse --show-toplevel)
cd "${root}"

owner=${1:?usage: missing-images.sh <owner> <major> <revision>}
major=${2:?}
revision=${3:?}

version=$(jq -r --arg m "${major}" '.releases[$m].version // empty' versions.json)
[ -n "${version}" ] || {
  echo "versions.json has no releases.${major}" >&2
  exit 2
}
bare=${version#go}
read -r -a codenames <<<"$(jq -r --arg m "${major}" '.releases[$m].codenames | join(" ")' versions.json)"
read -r -a builders <<<"$(jq -r --arg m "${major}" '.releases[$m].builders | join(" ")' versions.json)"

fetch_tags() {
  local out
  out=$(bash scripts/registry-tags.sh "${owner}" "$1") || exit 2
  printf '%s\n' "${out}" | sort -u
}

tools_tags=$(fetch_tags golang-cross-tools)
main_tags=$(fetch_tags golang-cross)
builder_tags=$(fetch_tags golang-cross-builder)

has() { grep -Fxq -- "$2" <<<"$1"; }

wants() { [[ " ${builders[*]} " == *" $1 "* ]]; }

alias_done=0
for codename in "${codenames[@]}"; do
  want="v${bare}-${revision}-${codename}"
  has "${tools_tags}" "${want}" || echo "golang-cross-tools:${want}"

  if wants zig; then
    has "${main_tags}" "${want}-zig" || echo "golang-cross:${want}-zig"
    # Separate from the codename tag: if only the alias went missing, the check
    # above would pass and the re-run would skip, never restoring it.
    if [ "${codename}" = trixie ] && [ "${alias_done}" = 0 ]; then
      has "${main_tags}" "v${bare}-${revision}" || echo "golang-cross:v${bare}-${revision}"
      alias_done=1
    fi
  fi

  if wants osxcross; then
    # Both: the base builder.yml publishes and the main image this release
    # builds FROM it. Checking only the base would count a failed main image as
    # complete.
    has "${builder_tags}" "${want}" || echo "golang-cross-builder:${want}"
    has "${main_tags}" "${want}" || echo "golang-cross:${want}"
  fi
done
