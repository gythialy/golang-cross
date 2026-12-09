# zig-based cross-compilation toolchain, the default builder for every supported
# major; Dockerfile.builder stays for the 1.24 osxcross line.
#
# darwin: pass -isysroot/-L/-F from OSX_SDK_PATH (zig does not attach the SDK),
# -ldflags "-s -w" (no dsymutil), and a version-less target ("x86_64-macos").

# GO_VERSION is bare and, with REVISION and OS_CODENAME, selects the shared tools
# base tag: GO_VERSION picks the base image, REVISION which build of it.
ARG GO_VERSION=1.27.5
ARG OS_CODENAME=trixie
ARG OSK_SDK=macos-13
ARG ZIG_VERSION=0.17.1
# Revision of the tools base to build FROM; must match the revision being
# published. Defaults to 0 so local docker builds keep working.
ARG REVISION=0

FROM ghcr.io/gythialy/osx-sdk:${OSK_SDK:-macos-13} AS osx-sdk

# zig unpacked in its own stage so a Go patch bump reuses it; the binary is
# self-contained, so nothing from the download base leaks into the image.
FROM debian:${OS_CODENAME:-trixie}-slim AS zig-dl

ARG ZIG_VERSION
ARG TARGETARCH

RUN apt-get update \
	&& apt-get install -y --no-install-recommends ca-certificates wget xz-utils \
	&& rm -rf /var/lib/apt/lists/*

# zig ships host-arch tarballs: x86_64-linux (amd64) / aarch64-linux (arm64)
RUN \
	case "$TARGETARCH" in arm64) ZIG_ARCH=aarch64 ;; *) ZIG_ARCH=x86_64 ;; esac; \
	ZIG_DOWNLOAD_FILE=zig-${ZIG_ARCH}-linux-${ZIG_VERSION}.tar.xz && \
	wget -q https://ziglang.org/download/${ZIG_VERSION}/${ZIG_DOWNLOAD_FILE} && \
	mkdir -p /opt/zig && \
	tar -xf ${ZIG_DOWNLOAD_FILE} -C /opt/zig --strip-components=1 && \
	rm ${ZIG_DOWNLOAD_FILE} && \
	/opt/zig/zig version

# Same for the SDK: the tarball is identical across majors.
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

# Release tools come from the shared tools base; this adds zig + the macOS SDK.
FROM ghcr.io/gythialy/golang-cross-tools:v${GO_VERSION}-${REVISION:-0}-${OS_CODENAME:-trixie}

# ARGs are dropped at a stage boundary: re-declare them to parameterise FROM.
ARG OS_CODENAME=trixie
ARG ZIG_VERSION=0.17.1
ARG TARGETARCH

LABEL maintainer="Goren G<gythialy.koo+github@gmail.com>"
LABEL org.opencontainers.image.source=https://github.com/gythialy/golang-cross

COPY entrypoint.sh /

# zig replaces mingw-w64, musl-tools, the arm cross toolchains and osxcross.
COPY --from=zig-dl /opt/zig /opt/zig
RUN ln -s /opt/zig/zig /usr/local/bin/zig && zig version

# The SDK name is not hardcoded: whatever osx-sdk:<OSK_SDK> ships is normalized
# to /osxcross/MacOSX.sdk (OSX_SDK_PATH, used as -isysroot).
COPY --from=sdk-unpack /osxcross/MacOSX.sdk /osxcross/MacOSX.sdk

ENV OSX_SDK_PATH=/osxcross/MacOSX.sdk

ENTRYPOINT ["bash", "/entrypoint.sh"]
