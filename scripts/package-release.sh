#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
# Zips dist/Loopsmith.app (from build-app.sh) as dist/Loopsmith.zip and writes dist/release-notes.md for a
# GitHub release. RELEASE_SOURCE, if set, says where the build came from (the release workflow passes
# its run and commit).
APP=dist/Loopsmith.app
codesign --verify --strict "$APP"
plist() { /usr/libexec/PlistBuddy -c "Print :$1" "$APP/Contents/Info.plist"; }
VERSION="$(plist CFBundleShortVersionString)"
BUILD="$(plist CFBundleVersion)"
MINIMUM="$(plist LSMinimumSystemVersion)"
ARCHS="$(lipo -archs "$APP/Contents/MacOS/Loopsmith")"
[[ "$ARCHS" == arm64 ]] && PLATFORM="Apple Silicon (arm64)" || PLATFORM="$ARCHS"
rm -f dist/Loopsmith.zip
# ditto keeps the bundle and its signature intact, which zip can break; extended attributes (local
# provenance or quarantine data) stay out of the archive.
ditto -c -k --norsrc --noextattr --keepParent "$APP" dist/Loopsmith.zip
SHA="$(shasum -a 256 dist/Loopsmith.zip | cut -d ' ' -f 1)"
SOURCE="${RELEASE_SOURCE:-commit $(git rev-parse --short HEAD)}"
cat > dist/release-notes.md <<NOTES
Loopsmith $VERSION (build $BUILD), $PLATFORM, macOS ${MINIMUM%.0} or newer, ad-hoc signed (not notarized).

**Install**
1. Quit Loopsmith if it is running.
2. Unzip \`Loopsmith.zip\` and move **Loopsmith.app** to **/Applications**.
3. First launch: macOS blocks it, because the app is not notarized. Go to **System Settings → Privacy & Security** and click **Open Anyway**, or run \`xattr -dr com.apple.quarantine /Applications/Loopsmith.app\`.

**Why macOS warns**
The app is ad-hoc signed: its code signature keeps the bundle intact, but it carries no Apple Developer ID, so Gatekeeper cannot confirm who built it. Built from $SOURCE.

SHA-256 of \`Loopsmith.zip\`: \`$SHA\`
NOTES
printf 'Packaged dist/Loopsmith.zip (Loopsmith %s, build %s)\n' "$VERSION" "$BUILD"
