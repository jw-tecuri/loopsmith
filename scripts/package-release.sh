#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
# Package a snapshot of the installed build, not the current source checkout.
source scripts/build-lock.sh
mkdir -p dist
STAGE="$(mktemp -d "$PWD/dist/.packaging.XXXXXX")"
items=(Loopsmith.zip release-notes.md)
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
  release_build_lock
}
trap cleanup EXIT
trap 'exit 130' INT TERM
acquire_build_lock
APP="$STAGE/Loopsmith.app"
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
SHA="$(shasum -a 256 "$STAGE/Loopsmith.zip" | cut -d ' ' -f 1)"
cat > "$STAGE/release-notes.md" <<NOTES
Loopsmith $VERSION (build $BUILD), $PLATFORM, macOS ${MINIMUM%.0} or newer, ad-hoc signed (not notarized).

**Install**
1. Quit Loopsmith if it is running.
2. Unzip \`Loopsmith.zip\` and move **Loopsmith.app** to **/Applications**.
3. First launch: macOS blocks it, because the app is not notarized. Go to **System Settings → Privacy & Security** and click **Open Anyway**, or run \`xattr -dr com.apple.quarantine /Applications/Loopsmith.app\`.

**Why macOS warns**
The app is ad-hoc signed: its code signature keeps the bundle intact, but it carries no Apple Developer ID, so Gatekeeper cannot confirm who built it. $SOURCE.

SHA-256 of \`Loopsmith.zip\`: \`$SHA\`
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
printf 'Packaged dist/Loopsmith.zip (Loopsmith %s, build %s)\n' "$VERSION" "$BUILD"
