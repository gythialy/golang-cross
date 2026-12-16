# Verifying images

Every published image is keylessly signed with cosign. For images published from
September 2026 onward the signing identity is the workflow that pushed them, at
the **release tag** — `builder.yml@refs/tags/vX.Y.Z-N` for zig. Both workflows
that can publish refuse to do so from a branch ref, so a tag identity is the only
one they can produce. (The internal `golang-cross-tools` base image is also
published during pre-merge builds under a run-unique `pr-…` revision and can
legitimately carry a branch identity — it is not meant to be pinned.)

Substitute the version you are actually pinning — the example uses `v1.27.2-0`,
which is only current as of writing:

```sh
cosign verify ghcr.io/gythialy/golang-cross:v1.27.2-0 \
  --certificate-oidc-issuer https://token.actions.githubusercontent.com \
  --certificate-identity "https://github.com/gythialy/golang-cross/.github/workflows/builder.yml@refs/tags/v1.27.2-0"
```

## When pinning a digest

- Use the `-N` build revision in the identity (`v1.27.2-0`), not the bare Go
  version (`v1.27.2`). A bare `vX.Y.Z` release does not publish anything.
- Resolve the digest from the tag at the moment you pin it
  (`crane digest ghcr.io/gythialy/golang-cross:v1.27.2-0-trixie-zig`). Images
  published before September 2026 were built more than once per release, so some
  digests from that era are still pullable and validly signed but are no longer
  what the tag points at — and a few carry an `@refs/heads/main` identity instead
  of a tag.

The osxcross images are signed by a different workflow; their identity is
`release-golang-cross.yml@refs/tags/vX.Y.Z-N`. See [osxcross.md](osxcross.md).
