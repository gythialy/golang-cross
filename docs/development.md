# Development guide

How to work on the images themselves: repository layout, local builds, smoke
tests, bumping Go and publishing a release.

- Using the images → [README](../README.md)
- The legacy osxcross toolchain → [osxcross.md](osxcross.md)

## Repository layout

| path | what it is |
| --- | --- |
| `versions.json` | source of truth: supported majors, Go patch + tarball `sha256`, codenames, builders |
| `Dockerfile.tools` | shared base per codename: Go + release tools (goreleaser, cosign, syft, …) |
| `Dockerfile.zig` | the supported toolchain, FROM the tools image |
| `Dockerfile.builder` | osxcross builder, FROM the tools image (legacy, 1.24 only) |
| `Dockerfile` | osxcross main image, FROM the builder image |
| `entrypoint.sh` | imports `PRIVATE_KEY` when set, then runs `goreleaser "$@"` |
| `scripts/` | `check-update.sh` (bump), `publish` helpers (`build-fingerprint.sh`, `published-fingerprint.sh`, `needs-release.sh`, `missing-images.sh`), `release-drift.sh`, `release.sh` (emergency publish), plus `check-os-compat.sh`, `clean-cache.sh`, `llvm.sh`, `registry-tags.sh` |
| `example/` | `sqlite-example` (cgo + sqlite3) and `openssl-example` (cgo + OpenSSL), each with a smoke test |
| `.github/workflows/` | `publish-on-merge.yml` (merge publishes), `builder.yml` + `release-golang-cross.yml` (the build), the nightly bump PR, the drift check, the SDK build, housekeeping |
| `docs/` | this guide and the legacy osxcross notes |

## Prerequisites

Docker with buildx, `bash`, `jq`, and `gh` for the Actions side. The published
zig images are multi-arch (`linux/amd64` + `linux/arm64`); the osxcross images
are `linux/amd64` only. CI builds each architecture on its own runner (the
arm64 leg on a native arm runner, not QEMU) and assembles the manifest list
afterwards. Building the zig image is minutes with a warm layer cache, the
osxcross builder is ~20–30 minutes per codename because it compiles
clang/cctools against the macOS SDK.

## Build the images locally

```sh
# 1. shared tools base
docker build --platform linux/amd64 -f Dockerfile.tools \
  --build-arg GO_VERSION=1.27.2 --build-arg OS_CODENAME=trixie \
  -t golang-cross-tools:dev .

# 2. zig image, FROM that base
docker build --platform linux/amd64 -f Dockerfile.zig \
  --build-arg GO_VERSION=1.27.2 --build-arg OS_CODENAME=trixie \
  -t golang-cross-zig-test:goreleaser .
```

Both `bookworm` and `trixie` work as `OS_CODENAME`. The osxcross pair
(`Dockerfile.builder` → `Dockerfile`) needs the SDK stage and is documented in
[osxcross.md#build-your-own](osxcross.md#build-your-own).

Two things that surprise people:

- `ARG GO_VERSION` is the **bare** version (`1.27.2`), while `versions.json`
  stores it with the `go` prefix (`go1.27.2`).
- The image tags you build locally are just for testing; CI derives them from
  `versions.json` + the release tag.

## Run an example

`example/sqlite-example` wraps the usual goreleaser invocation:

```sh
cd example/sqlite-example
make snapshot IMAGE=golang-cross-zig-test:goreleaser CONFIG=.goreleaser.zig.yml
```

The target is a `docker run` with the project mounted at
`/golang-cross-example`, the docker socket passed through, and `PRIVATE_KEY`
forwarded when set; the arguments after the image name go straight to
`goreleaser` (see `entrypoint.sh`). The same command without the Makefile:

```sh
docker run --rm --privileged \
  -e PRIVATE_KEY="$(PRIVATE_KEY)" \
  -v "$(pwd)":/golang-cross-example \
  -v /var/run/docker.sock:/var/run/docker.sock \
  -w /golang-cross-example \
  golang-cross-zig-test:goreleaser \
  --snapshot --clean --config .goreleaser.zig.yml
```

`make lint` runs `golangci-lint` on the example code; `make release` is the
non-snapshot variant (it wants `GITHUB_TOKEN` and a `CHANGELOG.md`).

## Smoke tests

A smoke test is not a unit test: it runs `goreleaser` **inside the image** and
then exercises the produced binaries, so it proves the image can really
cross-compile cgo for the targets it advertises.

| example | what it proves | command |
| --- | --- | --- |
| `sqlite-example` | `go-sqlite3` (CGO) builds for linux/darwin/windows through the image's `CC`/`CXX` | `make smoke-test IMAGE=… CONFIG=.goreleaser.zig.yml` |
| `openssl-example` | static libcrypto is compiled with `zig cc`, linked through cgo, and the binary runs (checks the SHA-256 output) | `make smoke-test IMAGE=…` (wraps `smoke-test.sh`) |

Pass any image tag you have — a published one or a locally built
`golang-cross-zig-test:goreleaser`:

```sh
cd example/sqlite-example
make smoke-test IMAGE=ghcr.io/gythialy/golang-cross:v1.27.2-0-trixie-zig CONFIG=.goreleaser.zig.yml

cd example/openssl-example
make smoke-test IMAGE=ghcr.io/gythialy/golang-cross:v1.27.2-0-trixie-zig
```

Where CI runs them:

- `builder.yml`, PR stage (`push_images=false`): builds the zig image with
  `--load` and runs **both** smoke tests against that local image — this is the
  only functional check a PR gets. The tools base is still pushed so the zig and
  osxcross jobs can pull it; it goes out by digest, assembled under the
  run-unique revision `pr-<run id>`, so a pre-merge run never touches a released
  `vX.Y.Z-N` tag.
- `release-golang-cross.yml` (osxcross, trixie leg only): runs the sqlite smoke
  test against the just-published image, after signing.

The osxcross configs are `example/sqlite-example/.goreleaser.yml`; the zig ones
are `.goreleaser.zig.yml` and `.goreleaser.zig-openssl.yml`.

## Bumping Go

The daily `auto-release` workflow does the mechanical part:

1. `scripts/check-update.sh` reads the go.dev release list, appends a **new
   major** to `supported`, refreshes the patch + `sha256` of every supported
   major, and rewrites `Dockerfile.tools`' `ARG GO_VERSION` for the newest one.
   A brand-new major gets `codenames: ["bookworm", "trixie"]` and
   `builders: ["zig"]` by default.
2. The workflow then syncs the defaults that cannot be derived from
   `versions.json` alone: `Dockerfile.zig` follows the newest major, while
   `Dockerfile.builder` and the main image's `ARG BUILDER_TAG` follow the
   **osxcross** baseline (1.24), not the newest.
3. It commits to the auto-release branch and opens/updates one PR carrying the
   `auto-release` label.

Merging that PR **publishes** (§ next): `publish-on-merge` cuts the release and
dispatches the build. Label the PR `skip-release` before merging to publish
nothing. Two manual paths exist: `workflow_dispatch` with `tools_only=true`
bumps only the tool versions, and editing `versions.json` by hand is fine as
long as the shape matches:

```json
{
  "supported": ["1.24", "1.25"],
  "releases": {
    "1.25": {
      "version": "go1.25.14",
      "sha256": "a21ae5633a269bcd7e90cf767e48225633795e99d831742cbf3397064fee7712",
      "codenames": ["bookworm", "trixie"],
      "builders": ["zig"]
    }
  }
}
```

`supported` is also the build order; `codenames` and `builders` drive the matrix
(`builders` may be `["zig"]` or `["osxcross", "zig"]`, the latter only for 1.24).
Do not hand-write `sha256` — take it from the `go.dev/dl/?mode=json` entry for
that version.

## Publishing

**Merging to `main` publishes.** No release to cut, no tag to name by hand.

```
merge to main ──► publish-on-merge.yml
                    ├─ resolve the merged PR by commit
                    ├─ classify it by label
                    ├─ needs-release.sh: which majors drifted from the registry
                    ├─ derive N per major
                    └─ gh release create vX.Y.Z-N  ──►  gh workflow run --ref vX.Y.Z-N
                                                                     │
                                            release-golang-cross.yml ┘
                                              build, sign, verify, smoke-test
```

The tag is created with `GITHUB_TOKEN`, which cannot trigger `release: created`
(`workflow_dispatch` is the documented exception), so the dispatch is explicit.
Publishing stays tag-driven on purpose: the cosign identity is
`<workflow>@refs/tags/vX.Y.Z-N`, which pins a commit and is what downstreams
already verify. Nothing about the signature changed.

### What counts as "needs publishing"

`scripts/needs-release.sh` reports, per supported major:

| reason | meaning |
| --- | --- |
| `missing` | `versions.json` pins a Go patch that has no image yet |
| `incomplete` | a release tag's expected image set is not complete |
| `fingerprint` | the build inputs moved since the image was built |
| `unknown` | the image predates the fingerprint label; skipped unless `--bootstrap` |

An unreadable registry exits 2 instead of reporting a reason, so a merge never
acts on a guess.

The fingerprint is a hash over `Dockerfile.tools`, the builder's Dockerfile and
the major's `versions.json` entry (`scripts/build-fingerprint.sh`), stamped on
the image as `io.gythialy.build-fingerprint` and read back with
`scripts/published-fingerprint.sh`. It exists because a tools-only bump does not
touch `versions.json` — with a manifest-only diff it would publish nothing, and
the images would keep serving the old toolchain silently. For the tools image the
hash also covers its `GO_VERSION` and `OS_CODENAME` build args.

The commit SHA in `org.opencontainers.image.revision` is not the fingerprint: it
moves on every merge, so a docs-only commit would read as a rebuild.

### Classification

| label on the merged PR | publishes |
| --- | --- |
| `skip-release` | nothing |
| anything else, or none | whatever drifted |
| — (`majors` input passed) | exactly those majors |

A direct push to `main` has no PR to classify and never publishes.

### Deriving `N`

`N` is one past the highest existing `vX.Y.Z-N` tag **for that Go patch**. A tag
whose image set is incomplete is a half-finished publish: `publish-on-merge`
resumes that `N` rather than cutting the next one and stranding it; every
revision tag of the patch is checked, so a later complete revision cannot hide
an earlier incomplete one. `N` is the build revision — the same Go version
rebuilt for a tool bump or a signing fix.

`scripts/missing-images.sh` answers "is this release complete?", and is the same
list `release-golang-cross.yml`'s skip guard uses.

### Recovering a failed publish

The tag is the anchor, so recovery is always "re-dispatch against the tag it
already has":

```sh
gh workflow run release-golang-cross.yml --ref vX.Y.Z-N -f versions=1.27
```

The skip guard decides what that does:

| state | result |
| --- | --- |
| every expected image exists | `skip=true`, nothing rebuilt |
| partly published | rebuilds |
| `-f force=true` | rebuilds regardless, orphaning the old digests on purpose |

Resuming from the **tag** is the whole point: re-running `publish-on-merge`
would derive `N+1` and leave the original tag empty.

A dispatch runs the workflow file at the tag, so a tag cut from a commit whose
workflow has a bug keeps failing until the tag is moved to a commit containing
the fix. The tag name — and with it the cosign identity
`@refs/tags/vX.Y.Z-N` — does not change.

### `scripts/release.sh`

Kept as the emergency path — it does the same bookkeeping by hand, and now also
dispatches, because a `GITHUB_TOKEN`-created tag fires no event:

```sh
scripts/release.sh 1.27.2                     # dry run
scripts/release.sh 1.26.9 1.27.2 --execute    # one release per major
scripts/release.sh 1.27 -t origin/main        # a specific commit/ref
```

It resolves the major, checks the manifest at the target commit, picks the first
free `N`, decides `--latest` (only the newest major, or GitHub badges whichever
release was created last), writes notes to `.git/release-notes-<tag>.md`, and
refuses a tag that already exists. Options: `-t/--target REF`,
`-n/--revision N`, `--previous TAG`, `--notes FILE`, `--latest` /
`--no-latest`, `--execute`.

### Aliases and drift

The codename-less aliases (`latest`, `{major}-zig`, `{major}`, `vX.Y.Z-N`) are
owned by exactly one codename (trixie), so the two legs cannot race for them.

`release-drift.yml` re-checks `versions.json` against the registry (weekly,
after every release, and on `workflow_dispatch`) and keeps a single tracking
issue open while any supported major is not properly released. Every revision
tag of the pinned patch is checked; the issue names the highest incomplete one.
The issue body carries copy-pasteable publish commands, pinned to the commit the
check read so a release cut later still tags the manifest that pins the patch.
Run it by hand:

```sh
bash scripts/release-drift.sh --markdown   # 0 ok, 1 drift, 2 registry unreadable
```

## Validating a change

The only PR-stage build is `builder.yml`'s smoke test, so run these locally
before pushing:

```sh
jq empty versions.json
bash -n scripts/*.sh scripts/lib/*.sh
# -x: check-update.sh and check-os-compat.sh source scripts/lib/dockerhub.sh,
# and without it shellcheck cannot see the functions they call.
shellcheck -x scripts/*.sh scripts/lib/*.sh
actionlint                              # also parses every workflow as a side effect
python3 -c 'import yaml,glob;[yaml.safe_load(open(f)) for f in glob.glob(".github/workflows/*.y*ml")]'
bash scripts/needs-release.sh gythialy --bootstrap   # every major reported `unknown` until it is republished
```

`actionlint` is worth running on workflow changes. The current baseline is 13
findings across the workflows and, under `shellcheck -x`, 1 error + 4 warnings +
7 notes in `scripts/` — all pre-existing and all in `scripts/llvm.sh` and
`scripts/release.sh`, so a change that adds one is a regression, not noise.
For a change to an image or a Dockerfile, the real check is a local build plus a
smoke test (§ above).

## Documentation map

| file | audience |
| --- | --- |
| [README](../README.md) | users: what it is, quick start, image tags |
| [verifying-images.md](verifying-images.md) | users: cosign identity, digest-pinning traps |
| [migrating-to-zig.md](migrating-to-zig.md) | users: `CC`/`CXX` mapping away from osxcross |
| [osxcross.md](osxcross.md) | the legacy toolchain's images, signatures and publishing |
| this file | maintainers: building, testing, bumping, publishing |

The README is deliberately version-agnostic — supported versions live in
`versions.json`, so adding a Go version must never require a README edit.
