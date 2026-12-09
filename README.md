# golang-cross [![Actions Status](https://github.com/gythialy/golang-cross/workflows/Docker%20Image%20CI/badge.svg)](https://github.com/gythialy/golang-cross/actions)

Docker container to do cross compilation (Linux, windows, macOS, ARM, ARM64) of go packages including support for cgo.

The supported toolchain is **zig**: one self-contained image per Go major that
cross-compiles cgo for linux/darwin/windows and ships the release tools
(goreleaser, cosign, syft, gcloud, …). Go 1.24 additionally still carries the
older **osxcross** toolchain — it is frozen at that major and being retired, so
its images and migration guide live in
**[docs/osxcross.md](docs/osxcross.md)**.

> [!WARNING]
> **⛔ EOL notice — Go 1.17 – 1.23 are end-of-life and no longer maintained.**
> Their branches are archived under `archive/go-1.x` tags and remain available
> for reference but receive no updates. Supported versions: **Go 1.24+** (see
> `versions.json`).

## Quick start

```sh
docker pull ghcr.io/gythialy/golang-cross:latest

cd your-project
docker run --rm --privileged \
  -v "$(pwd)":/golang-cross-example \
  -v /var/run/docker.sock:/var/run/docker.sock \
  -w /golang-cross-example \
  ghcr.io/gythialy/golang-cross:v1.27.2-0-trixie-zig \
  release --snapshot --clean --config .goreleaser.zig.yml
```

The entrypoint imports `PRIVATE_KEY` (a base64-encoded GPG key) when it is set,
then runs `goreleaser` with whatever arguments you pass. `--privileged` and the
docker socket are only needed when your config builds through docker; drop them
otherwise. Pin a tag rather than `latest` when you care about reproducibility; the
`example/sqlite-example` Makefile wraps the same command (`make snapshot
IMAGE=… CONFIG=.goreleaser.zig.yml`).

## Supported versions

`versions.json` is the source of truth: it lists the supported Go majors, the Go
patch (and tarball `sha256`) each one builds from, the Debian codenames to build
for, and which builders to publish. No list is duplicated here — a new major
lands in that file first, which is why this section never needs an edit.

The supported floor is **Go 1.24**; older majors are EOL (see the notice above).

## Image tags

`latest` follows the newest Go major's `-trixie-zig` image. Patch-level tags
below are examples, not a fixed list — `versions.json` holds the currently
supported majors, and the [package
tags](https://github.com/gythialy/golang-cross/pkgs/container/golang-cross) are
the source of truth for what exists.

```
docker pull ghcr.io/gythialy/golang-cross:latest            # = newest -trixie-zig
docker pull ghcr.io/gythialy/golang-cross:1.27-zig
docker pull ghcr.io/gythialy/golang-cross:1.26-zig
docker pull ghcr.io/gythialy/golang-cross:1.25-zig
docker pull ghcr.io/gythialy/golang-cross:1.24-zig
docker pull ghcr.io/gythialy/golang-cross:v1.27.2-0-trixie-zig
docker pull ghcr.io/gythialy/golang-cross:v1.27.2-0         # = the git release tag
```

| tag | meaning |
| --- | --- |
| `vX.Y.Z-N-trixie-zig`, `vX.Y.Z-N-bookworm-zig` | one release revision of one codename |
| `vX.Y.Z-N` | alias of the **trixie** zig build — the same string as the git tag and the GitHub release |
| `{major}-zig` | newest published trixie build of that major |
| `{major}-trixie-zig`, `{major}-bookworm-zig` | per-codename float |
| `latest` | newest published trixie build overall |

`N` is the **build revision**: the same Go version rebuilt, for instance after a
tool bump. A fresh Go bump publishes `-0`; a later `vX.Y.Z-1` publishes its own
`-1` tags alongside the `-0` ones, which stay pullable. Floating tags follow the
most recently **published** revision, not the numerically highest.

1.24 is the only major that also ships osxcross, and its codename-less names are
split between the two toolchains: `1.24` is the osxcross image while
`v1.24.13-1` is the zig one. If you are on 1.24 and need osxcross, read
[docs/osxcross.md](docs/osxcross.md) first.

## Verifying images

Every published image is keylessly signed; the identity is the publishing
workflow at the release tag.

```sh
cosign verify ghcr.io/gythialy/golang-cross:v1.27.2-0 \
  --certificate-oidc-issuer https://token.actions.githubusercontent.com \
  --certificate-identity "https://github.com/gythialy/golang-cross/.github/workflows/builder.yml@refs/tags/v1.27.2-0"
```

Pinning a digest has two traps worth knowing before you do it:
[docs/verifying-images.md](docs/verifying-images.md).

## GoReleaser configuration

The zig image ships `goreleaser` and the tooling, so the only thing your config
must get right is the C cross-compiler. Start from a working example:

- [`example/sqlite-example/.goreleaser.zig.yml`](example/sqlite-example/.goreleaser.zig.yml)
  — `go-sqlite3` on linux/darwin/windows; per-target `CC`/`CXX`
  (`zig cc -target …`), darwin SDK flags and `-ldflags "-s -w"`.
- [`example/openssl-example/.goreleaser.zig-openssl.yml`](example/openssl-example/.goreleaser.zig-openssl.yml)
  — OpenSSL EVP through cgo.

Coming from an osxcross config? The `CC`/`CXX` mapping, the darwin SDK flags and
the three-step procedure are in
[docs/migrating-to-zig.md](docs/migrating-to-zig.md).

Set up GPG signing (optional) if you enable goreleaser's
[signing](https://goreleaser.com/customization/sign/) feature:

```bash
export PRIVATE_KEY=$(cat ~/private_key.gpg | base64)
```

## Build your own

Both stages come from the same manifests CI uses:

```sh
# 1. shared tools base (golang + cosign/syft/goreleaser/…/gcloud)
docker build --platform linux/amd64 -f Dockerfile.tools \
  --build-arg GO_VERSION=1.27.2 --build-arg OS_CODENAME=trixie \
  -t ghcr.io/gythialy/golang-cross-tools:v1.27.2-0-trixie .

# 2. zig image, FROM that base
docker build --platform linux/amd64 -f Dockerfile.zig \
  --build-arg GO_VERSION=1.27.2 --build-arg OS_CODENAME=trixie \
  -t ghcr.io/gythialy/golang-cross:v1.27.2-0-trixie-zig .
```

Override any default with `--build-arg`; `bookworm` works as a codename too.
The osxcross images are built differently:
[docs/osxcross.md#build-your-own](docs/osxcross.md#build-your-own).

## Examples

- [sqlite-example](example/sqlite-example) — `go-sqlite3` cgo
  ([zig config](example/sqlite-example/.goreleaser.zig.yml); the osxcross
  [`config`](example/sqlite-example/.goreleaser.yml) is kept for the legacy
  image)
- [openssl-example](example/openssl-example) — OpenSSL EVP cgo via zig
  ([config](example/openssl-example/.goreleaser.zig-openssl.yml))
- [Makefile targets](example/sqlite-example/Makefile#L40-L51) — `snapshot`, `smoke-test`

## Development

Working on the images themselves — repo layout, local builds, smoke tests,
bumping Go and publishing — is covered in
[docs/development.md](docs/development.md).

## Alternative projects

- [goreleaser/goreleaser-cross](https://github.com/goreleaser/goreleaser-cross)
