# zig-based cross-compilation toolchain — the default builder for every
# supported major (versions.json `builders: ["zig"]`); Dockerfile.builder stays
# for the 1.24 osxcross line.
#
# golang official image + zig (single ~100MB binary) + macOS SDK, replacing
# mingw-w64 (windows), musl-tools (linux static),
# crossbuild-essential-arm64/armhf (arm), and osxcross (darwin).
#
# Notes / known limitations (verified 2026-08-14 with go-sqlite3 cgo):
#   - darwin targets require explicit -isysroot / -L / -F (zig does NOT
#     auto-attach the SDK); paths are exposed as OSX_SDK_PATH
#   - darwin linking requires -ldflags "-s -w" (skips dsymutil which is
#     not shipped here; goreleaser defaults to -s -w)
#   - zig target must be version-less ("x86_64-macos"); "x86_64-macos.13"
#     fails with InvalidOperatingSystemVersion

# NOTE: GO_VERSION is WITHOUT the "go" prefix. Together with REVISION below it
# selects the shared golang-cross-tools base image tag
# (v<GO_VERSION>-<REVISION>-<OS_CODENAME>): GO_VERSION picks the base image,
# REVISION picks which build of it.
ARG GO_VERSION=1.27.5
ARG OS_CODENAME=trixie
ARG OSK_SDK=macos-13
ARG ZIG_VERSION=0.17.1
# Build revision of the tools base to build FROM. Must match the revision this
# image is being published as, or a vX.Y.Z-1 image would be assembled from the
# vX.Y.Z-0 toolchain while its tag claims a rebuild. Defaults to 0 so local
# `docker build` and the README recipes keep working.
ARG REVISION=0

FROM ghcr.io/gythialy/osx-sdk:${OSK_SDK:-macos-13} AS osx-sdk

# zig unpacked in its own stage: the layer is a pure function of ZIG_VERSION +
# TARGETARCH, so a Go patch bump (a new tools base) reuses it instead of
# re-downloading and re-extracting ~300 MB per major x codename. The download
# needs xz, which the slim download base carries; the zig binary itself is
# self-contained, so nothing from this stage's base leaks into the image.
FROM debian:${OS_CODENAME:-trixie}-slim AS zig-dl

ARG ZIG_VERSION
ARG TARGETARCH

RUN apt-get update \
	&& apt-get install -y --no-install-recommends ca-certificates wget xz-utils \
	&& rm -rf /var/lib/apt/lists/*

# zig ships host-arch-specific tarballs: x86_64-linux (amd64) / aarch64-linux (arm64)
RUN \
	case "$TARGETARCH" in arm64) ZIG_ARCH=aarch64 ;; *) ZIG_ARCH=x86_64 ;; esac; \
	ZIG_DOWNLOAD_FILE=zig-${ZIG_ARCH}-linux-${ZIG_VERSION}.tar.xz && \
	wget -q https://ziglang.org/download/${ZIG_VERSION}/${ZIG_DOWNLOAD_FILE} && \
	mkdir -p /opt/zig && \
	tar -xf ${ZIG_DOWNLOAD_FILE} -C /opt/zig --strip-components=1 && \
	rm ${ZIG_DOWNLOAD_FILE} && \
	/opt/zig/zig version

# macOS SDK unpacked in its own stage for the same reason: the tarball is the
# same for every major, only the tools base underneath changes.
FROM debian:${OS_CODENAME:-trixie}-slim AS sdk-unpack

RUN apt-get update \
	&& apt-get install -y --no-install-recommends xz-utils \
	&& rm -rf /var/lib/apt/lists/*

COPY --from=osx-sdk /osxcross/tarballs/ /tmp/sdk-tarballs/
RUN set -eux; \
	mkdir -p /osxcross; \
	tar -xf /tmp/sdk-tarballs/*.sdk.tar.xz -C /osxcross; \
	rm -rf /tmp/sdk-tarballs; \
	mv /osxcross/*.sdk /osxcross/MacOSX.sdk

# The release tools (cosign/syft/goreleaser/.../gcloud) come from the shared
# golang-cross-tools base; this image only adds zig + the macOS SDK.
FROM ghcr.io/gythialy/golang-cross-tools:v${GO_VERSION}-${REVISION:-0}-${OS_CODENAME:-trixie}

# Docker drops ARGs at a stage boundary: without this re-declaration the FROM
# line above cannot be parameterised from the build args.
ARG OS_CODENAME=trixie
ARG ZIG_VERSION=0.17.1
ARG TARGETARCH

LABEL maintainer="Goren G<gythialy.koo+github@gmail.com>"
LABEL org.opencontainers.image.source=https://github.com/gythialy/golang-cross

COPY entrypoint.sh /

# install zig from the download stage (single binary, replaces mingw-w64 +
# musl-tools + arm cross toolchains + osxcross)
COPY --from=zig-dl /opt/zig /opt/zig
RUN ln -s /opt/zig/zig /usr/local/bin/zig && zig version

# install macOS SDK (same SDK tarball used by osxcross; required for darwin cgo targets)
# The SDK name is NOT hardcoded: whatever the pinned osx-sdk:<OSK_SDK> image ships
# (e.g. macos-13 -> MacOSX14.sdk.tar.xz, v13 -> MacOSX13.sdk.tar.xz) was unpacked
# and normalized by the sdk-unpack stage to a fixed path exposed via OSX_SDK_PATH
# (used as -isysroot).
COPY --from=sdk-unpack /osxcross/MacOSX.sdk /osxcross/MacOSX.sdk

ENV OSX_SDK_PATH=/osxcross/MacOSX.sdk

ENTRYPOINT ["bash", "/entrypoint.sh"]
