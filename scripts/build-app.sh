#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
FINAL="$PWD/dist/Loopsmith.app"
# The release workflow passes LOOPSMITH_VERSION; local builds use the latest release tag (0.6.0 before the
# first one). The build number is the commit count, so it grows with every commit on main.
VERSION="${LOOPSMITH_VERSION:-$(git describe --tags --abbrev=0 --match 'v[0-9]*' 2>/dev/null | sed 's/^v//' || true)}"
VERSION="${VERSION:-0.6.0}"
if [[ ! "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then printf 'Version %s is not of the form 1.2.3.\n' "$VERSION" >&2; exit 1; fi
BUILD="$(git rev-list --count HEAD 2>/dev/null || echo 1)"
swift build -c release --arch arm64 --scratch-path .build --cache-path .build/cache
# Assemble and sign a fresh bundle in a staging folder of its own beside the previous app, so a failed
# step never leaves a broken or half-built app and concurrent builds do not touch each other's files.
# A fresh bundle also keeps files removed from the build from lingering.
mkdir -p dist
STAGE="$(mktemp -d "$PWD/dist/.building.XXXXXX")"
APP="$STAGE/Loopsmith.app"
LOCK="$PWD/dist/.handoff.lock"
LOCKED=0
cleanup() {
  # A failed or interrupted handoff puts the previous app back before the staging folder is removed.
  if [[ ! -e "$FINAL" && -e "$STAGE/previous.app" ]]; then mv "$STAGE/previous.app" "$FINAL"; fi
  rm -rf "$STAGE"
  if (( LOCKED )); then rmdir "$LOCK"; fi
}
trap cleanup EXIT
trap 'exit 130' INT TERM
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
bash scripts/build-icon.sh
cp .build/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
mkdir -p "$APP/Contents/Resources/libwebp"
cp Vendor/libwebp/COPYING Vendor/libwebp/AUTHORS Vendor/libwebp/PATENTS "$APP/Contents/Resources/libwebp/"
BIN_DIR="$(swift build -c release --arch arm64 --scratch-path .build --cache-path .build/cache --show-bin-path)"
cp "$BIN_DIR/Loopsmith" "$APP/Contents/MacOS/Loopsmith"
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
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>NSHighResolutionCapable</key><true/>
<key>NSPrincipalClass</key><string>NSApplication</string>
</dict></plist>
PLIST
codesign --force --sign - "$APP"
codesign --verify --strict "$APP"
# The handoff runs under a lock (mkdir is atomic), so concurrent builds take turns: otherwise one could
# move its app into the other's freshly installed bundle. Both moves are renames within dist/. The
# previous app waits in the staging folder until the new one is in place, and is deleted with that
# folder only then.
for (( attempt = 0; ; attempt++ )); do
  if mkdir "$LOCK" 2>/dev/null; then LOCKED=1; break; fi
  if (( attempt >= 600 )); then
    printf 'Another build has held %s for a minute; remove it if no build is running.\n' "$LOCK" >&2
    exit 1
  fi
  sleep 0.1
done
if [[ -e "$FINAL" ]]; then mv "$FINAL" "$STAGE/previous.app"; fi
# mv would move the app into an existing directory instead of replacing it.
if [[ -e "$FINAL" ]]; then printf '%s reappeared during the handoff.\n' "$FINAL" >&2; exit 1; fi
mv "$APP" "$FINAL"
printf 'Built %s %s (build %s)\n' "$FINAL" "$VERSION" "$BUILD"
