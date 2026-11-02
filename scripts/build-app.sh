#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
swift build -c release --arch arm64 --scratch-path .build --cache-path .build/cache
FINAL="$PWD/dist/Loopsmith.app"
# Assemble and sign a fresh bundle in a staging folder of its own beside the previous app, so a failed
# step never leaves a broken or half-built app and concurrent builds do not touch each other's files.
# A fresh bundle also keeps files removed from the build from lingering.
mkdir -p dist
STAGE="$(mktemp -d "$PWD/dist/.building.XXXXXX")"
APP="$STAGE/Loopsmith.app"
cleanup() {
  # A failed or interrupted handoff puts the previous app back before the staging folder is removed.
  if [[ ! -e "$FINAL" && -e "$STAGE/previous.app" ]]; then mv "$STAGE/previous.app" "$FINAL"; fi
  rm -rf "$STAGE"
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
cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>Loopsmith</string>
<key>CFBundleIdentifier</key><string>local.loopsmith.app</string>
<key>CFBundleName</key><string>Loopsmith</string>
<key>CFBundleDisplayName</key><string>Loopsmith</string>
<key>CFBundleIconFile</key><string>AppIcon.icns</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>0.6.0</string>
<key>CFBundleVersion</key><string>7</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>NSHighResolutionCapable</key><true/>
<key>NSPrincipalClass</key><string>NSApplication</string>
</dict></plist>
PLIST
codesign --force --sign - "$APP"
codesign --verify --strict "$APP"
# Both moves are renames within dist/. The previous app waits in the staging folder until the new one
# is in place, and is deleted with that folder only then.
if [[ -e "$FINAL" ]]; then mv "$FINAL" "$STAGE/previous.app"; fi
mv "$APP" "$FINAL"
printf 'Built %s\n' "$FINAL"
