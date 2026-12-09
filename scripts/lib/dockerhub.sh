#!/bin/bash
# Docker Hub probes shared by the update and compatibility checks; the registry
# v2 API is authoritative. Source it, do not execute it.

GOLANG_REGISTRY_TOKEN=""

dockerhub_registry_token() {
  if [[ -z "${GOLANG_REGISTRY_TOKEN}" ]]; then
    GOLANG_REGISTRY_TOKEN=$(curl -fsSL --retry 3 --retry-delay 2 --max-time 30 \
      "https://auth.docker.io/token?service=registry.docker.io&scope=repository:library/golang:pull" \
      | jq -r '.token // empty' 2>/dev/null) || true
  fi
  printf '%s' "${GOLANG_REGISTRY_TOKEN}"
}

# $1 = bare version (1.26.12), $2 = codename. 0 = published, 1 = missing, 2 = unknown.
# Tri-state: "could not ask" is not evidence of absence.
dockerhub_golang_image_published() {
  local version=$1 codename=$2 token code
  token=$(dockerhub_registry_token)
  if [[ -z "${token}" ]]; then
    return 2
  fi
  code=$(curl -s -o /dev/null -w '%{http_code}' \
    --retry 3 --retry-delay 2 --max-time 30 \
    -H "Authorization: Bearer ${token}" \
    -H "Accept: application/vnd.oci.image.index.v1+json, application/vnd.docker.distribution.manifest.list.v2+json, application/vnd.docker.distribution.manifest.v2+json" \
    "https://registry-1.docker.io/v2/library/golang/manifests/${version}-${codename}") || return 2
  case "${code}" in
  200) return 0 ;;
  404) return 1 ;;
  *) return 2 ;;
  esac
}
