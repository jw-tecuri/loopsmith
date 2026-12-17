#!/bin/bash
# Optional: regenerate the checked-in ARM64 archives for macOS 14+.
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT="$PWD"
source scripts/build-lock.sh
mkdir -p .build
stage="$(mktemp -d "$ROOT/.build/webp.XXXXXX")"
trap 'rm -rf "$stage"' EXIT
cd "$stage"
curl -fL https://storage.googleapis.com/downloads.webmproject.org/releases/webp/libwebp-1.6.0.tar.gz -o source.tar.gz
printf '%s  %s\n' e4ab7009bf0629fd11982d4c2aa83964cf244cffba7347ecd39019a9e38c4564 source.tar.gz | shasum -a 256 -c -
tar -xzf source.tar.gz
cd libwebp-1.6.0
patch -p1 < "$ROOT/Vendor/libwebp/animation-output-budget.patch"
CFLAGS='-O3 -arch arm64 -mmacosx-version-min=14.0' LDFLAGS='-arch arm64 -mmacosx-version-min=14.0' ./configure --disable-shared --enable-static --disable-gl --disable-sdl --disable-png --disable-jpeg --disable-tiff --disable-gif --disable-wic
make -j4
# Keep the app builder from taking a snapshot halfway through the update.
cd "$ROOT"
acquire_build_lock
cd "$stage/libwebp-1.6.0"
cp src/.libs/libwebp.a src/mux/.libs/libwebpmux.a src/demux/.libs/libwebpdemux.a sharpyuv/.libs/libsharpyuv.a "$ROOT/Vendor/libwebp/lib/"
cp src/webp/*.h "$ROOT/Sources/CWebP/webp/"
cp COPYING AUTHORS PATENTS "$ROOT/Vendor/libwebp/"
