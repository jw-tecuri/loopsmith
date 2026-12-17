#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
FINAL="$PWD/dist/Loopsmith.app"
CLEAN=0
case "$#:${1:-}" in
  0:) ;;
  1:--clean) CLEAN=1 ;;
  *) printf 'Usage: bash scripts/build-app.sh [--clean]\n' >&2; exit 2 ;;
esac
source scripts/build-lock.sh
# Assemble and sign a fresh bundle in a staging folder of its own beside the previous app, so a failed
# step never leaves a broken or half-built app.
mkdir -p dist
STAGE="$(mktemp -d "$PWD/dist/.building.XXXXXX")"
APP="$STAGE/Loopsmith.app"
cleanup() {
  # A failed or interrupted handoff puts the previous app back before the staging folder is removed.
  if [[ ! -e "$FINAL" && -e "$STAGE/previous.app" ]]; then mv "$STAGE/previous.app" "$FINAL"; fi
  rm -rf "$STAGE"
  release_build_lock
}
trap cleanup EXIT
trap 'exit 130' INT TERM
# Serialize use of shared build artifacts and the dist app bundle.
acquire_build_lock
REVISION="$(git rev-parse --verify HEAD 2>/dev/null || true)"
BUILD=1
BUILD_DIRTY=unknown
TAG_VERSION=
if [[ -n "$REVISION" ]]; then
  BUILD="$(git rev-list --count "$REVISION")"
  TAG_VERSION="$(git describe --tags --abbrev=0 --match 'v[0-9]*' "$REVISION" 2>/dev/null || true)"
  SOURCE_STATUS="$(git status --porcelain --untracked-files=normal)"
  if [[ -z "$SOURCE_STATUS" ]]; then BUILD_DIRTY=false; else BUILD_DIRTY=true; fi
fi
# The release workflow passes LOOPSMITH_VERSION; local builds use the latest release tag or 0.6.0.
VERSION="${LOOPSMITH_VERSION:-${TAG_VERSION#v}}"
VERSION="${VERSION:-0.6.0}"
if [[ ! "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then printf 'Version %s is not of the form 1.2.3.\n' "$VERSION" >&2; exit 1; fi
if (( CLEAN )); then swift package --scratch-path .build clean; fi
swift build -c release --arch arm64 --scratch-path .build --cache-path .build/cache
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
bash scripts/build-icon.sh
cp .build/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
mkdir -p "$APP/Contents/Resources/libwebp"
cp Vendor/libwebp/COPYING Vendor/libwebp/AUTHORS Vendor/libwebp/PATENTS "$APP/Contents/Resources/libwebp/"
BIN_DIR="$(swift build -c release --arch arm64 --scratch-path .build --cache-path .build/cache --show-bin-path)"
cp "$BIN_DIR/Loopsmith" "$APP/Contents/MacOS/Loopsmith"
if [[ -n "$REVISION" ]]; then
  if [[ "$(git rev-parse --verify HEAD)" != "$REVISION" ]]; then
    printf 'HEAD changed during the build; rebuild from a stable checkout.\n' >&2
    exit 1
  fi
  SOURCE_STATUS="$(git status --porcelain --untracked-files=normal)"
  if [[ -n "$SOURCE_STATUS" ]]; then BUILD_DIRTY=true; fi
fi
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>Loopsmith</string>
<key>CFBundleIdentifier</key><string>local.loopsmith.app</string>
<key>CFBundleName</key><string>Loopsmith</string>
<key>CFBundleDisplayName</key><string>Loopsmith</string>
<key>CFBundleIconFile</key><string>AppIcon.icns</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>$VERSION</string>
<key>CFBundleVersion</key><string>$BUILD</string>
<key>LoopsmithBuildRevision</key><string>${REVISION:-unknown}</string>
<key>LoopsmithBuildDirty</key><string>$BUILD_DIRTY</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>NSHighResolutionCapable</key><true/>
<key>NSPrincipalClass</key><string>NSApplication</string>
</dict></plist>
PLIST
codesign --force --sign - "$APP"
codesign --verify --strict "$APP"
# Both moves are renames within dist. Keep the previous app in staging until the new one is in place.
if [[ -e "$FINAL" ]]; then mv "$FINAL" "$STAGE/previous.app"; fi
# mv would move the app into an existing directory instead of replacing it.
if [[ -e "$FINAL" ]]; then printf '%s reappeared during the handoff.\n' "$FINAL" >&2; exit 1; fi
mv "$APP" "$FINAL"
printf 'Built %s %s (build %s)\n' "$FINAL" "$VERSION" "$BUILD"
