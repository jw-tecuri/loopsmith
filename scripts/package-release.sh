#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
# Package a snapshot of the installed build, not the current source checkout.
source scripts/build-lock.sh
mkdir -p dist
STAGE="$(mktemp -d "$PWD/dist/.packaging.XXXXXX")"
items=(Loopsmith.zip Loopsmith.dmg release-notes.md)
publishing=0
cleanup() {
  local item previous rollback_failed=0
  if (( publishing )); then
    for item in "${items[@]}"; do
      previous="$STAGE/previous-$item"
      if [[ -f "$previous" ]]; then
        if [[ ! "$previous" -ef "dist/$item" ]]; then mv -f "$previous" "dist/$item" || rollback_failed=1; fi
      else
        rm -f "dist/$item" || rollback_failed=1
      fi
    done
  fi
  if (( rollback_failed )); then
    printf 'Could not restore the previous package; recovery files are in %s.\n' "$STAGE" >&2
  else
    rm -rf "$STAGE"
  fi
}
trap cleanup EXIT
trap 'exit 130' INT TERM
acquire_build_lock
mkdir "$STAGE/image"
APP="$STAGE/image/Loopsmith.app"
ditto --norsrc --noextattr dist/Loopsmith.app "$APP"
codesign --verify --strict "$APP"
plist() { /usr/libexec/PlistBuddy -c "Print :$1" "$APP/Contents/Info.plist"; }
VERSION="$(plist CFBundleShortVersionString)"
BUILD="$(plist CFBundleVersion)"
MINIMUM="$(plist LSMinimumSystemVersion)"
ARCHS="$(lipo -archs "$APP/Contents/MacOS/Loopsmith")"
[[ "$ARCHS" == arm64 ]] && PLATFORM="Apple Silicon (arm64)" || PLATFORM="$ARCHS"
REVISION="$(plist LoopsmithBuildRevision 2>/dev/null || true)"
DIRTY="$(plist LoopsmithBuildDirty 2>/dev/null || true)"
if [[ -n "${RELEASE_EXPECTED_REVISION:-}" && ( "$REVISION" != "$RELEASE_EXPECTED_REVISION" || "$DIRTY" != false ) ]]; then
  printf 'The signed app must be built from clean checkout %s (found %s; dirty: %s).\n' \
    "$RELEASE_EXPECTED_REVISION" "${REVISION:-unknown}" "${DIRTY:-unknown}" >&2
  exit 1
fi
if [[ "$REVISION" =~ ^([0-9a-f]{40}|[0-9a-f]{64})$ ]]; then
  SOURCE="Built from commit \`$REVISION\`"
  if [[ "$DIRTY" == true ]]; then SOURCE+=" with local changes"; fi
else
  SOURCE="Build revision unavailable (not recorded in the signed app)"
fi
if [[ -n "${RELEASE_RUN_URL:-}" ]]; then SOURCE+=" ([workflow run]($RELEASE_RUN_URL))"; fi
# ditto keeps the bundle and its signature intact, which zip can break; local provenance and quarantine
# attributes stay out of the archive.
ditto -c -k --norsrc --noextattr --keepParent "$APP" "$STAGE/Loopsmith.zip"
# Package the same verified bundle in both downloads.
ln -s /Applications "$STAGE/image/Applications"
hdiutil create -quiet -volname Loopsmith -fs HFS+ -format UDZO -srcfolder "$STAGE/image" "$STAGE/Loopsmith.dmg"
hdiutil verify -quiet "$STAGE/Loopsmith.dmg"
DMG_SHA="$(shasum -a 256 "$STAGE/Loopsmith.dmg" | cut -d ' ' -f 1)"
ZIP_SHA="$(shasum -a 256 "$STAGE/Loopsmith.zip" | cut -d ' ' -f 1)"
cat > "$STAGE/release-notes.md" <<NOTES
Loopsmith $VERSION (build $BUILD), $PLATFORM, macOS ${MINIMUM%.0} or newer, ad-hoc signed (not notarized).

**Install**
1. Quit Loopsmith if it is running.
2. Open **Loopsmith.dmg**, drag **Loopsmith.app** to the **Applications** shortcut and eject the disk image. If you prefer **Loopsmith.zip**, unzip it and move the app to **Applications**.
3. Try opening the app. If macOS blocks it, verify the download and checksum first. If you trust this copy, use **System Settings → Privacy & Security → Open Anyway**.

**Why macOS warns**
The app is ad-hoc signed: its code signature keeps the bundle intact, but it carries no Apple Developer ID, so Gatekeeper cannot confirm who built it. $SOURCE.

**SHA-256 checksums**

\`\`\`text
$DMG_SHA  Loopsmith.dmg
$ZIP_SHA  Loopsmith.zip
\`\`\`
NOTES
for item in "${items[@]}"; do
  if [[ -L "dist/$item" || ( -e "dist/$item" && ! -f "dist/$item" ) ]]; then
    printf 'Cannot replace dist/%s: not a regular file.\n' "$item" >&2
    exit 1
  fi
  if [[ -f "dist/$item" ]]; then ln "dist/$item" "$STAGE/previous-$item"; fi
done
publishing=1
for item in "${items[@]}"; do mv -f "$STAGE/$item" "dist/$item"; done
publishing=0
printf 'Packaged dist/Loopsmith.dmg and dist/Loopsmith.zip (Loopsmith %s, build %s)\n' "$VERSION" "$BUILD"
