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
SOURCE="$PWD/dist/.build-source"
SCRATCH="$PWD/.build/app-release"
SOURCE_PREPARED=0
INSTALLED=0
cleanup() {
  local previous="$STAGE/previous.app"
  if (( ! INSTALLED )) && [[ -e "$previous" ]]; then
    if [[ -e "$FINAL" || -L "$FINAL" ]] || ! mv "$previous" "$FINAL"; then
      printf 'Could not restore the previous app. It is preserved at %s\n' "$previous" >&2
    fi
  fi
  if (( INSTALLED )) || [[ ! -e "$previous" ]]; then rm -rf "$STAGE"; fi
  if (( SOURCE_PREPARED )); then rm -rf "$SOURCE"; fi
}
trap cleanup EXIT
trap 'exit 130' INT TERM
# Serialize use of shared build artifacts and the dist app bundle.
acquire_build_lock
PROJECT_ROOT="$(pwd -P)"
REVISION=""
GIT_TOP="$(git rev-parse --show-toplevel 2>/dev/null || true)"
if [[ -n "$GIT_TOP" && "$(cd "$GIT_TOP" && pwd -P)" == "$PROJECT_ROOT" ]]; then
  REVISION="$(git rev-parse --verify HEAD 2>/dev/null || true)"
fi
BUILD=1
BUILD_DIRTY=unknown
TAG_VERSION=
if [[ -n "$REVISION" ]]; then
  BUILD="$(git rev-list --count "$REVISION")"
  TAG_VERSION="$(git describe --tags --abbrev=0 --match 'v[0-9]*' "$REVISION" 2>/dev/null || true)"
  BUILD_DIRTY=false
fi
# GitHub tag archives have no .git directory. Recognize their extracted
# folder name and leave other unversioned snapshots explicitly at 0.0.0.
if [[ -z "$REVISION" && "${PROJECT_ROOT##*/}" =~ ^loopsmith-v?([0-9]+\.[0-9]+\.[0-9]+)$ ]]; then
  TAG_VERSION="${BASH_REMATCH[1]}"
fi
VERSION="${LOOPSMITH_VERSION:-${TAG_VERSION#v}}"
VERSION="${VERSION:-0.0.0}"
if [[ ! "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then printf 'Version %s is not of the form 1.2.3.\n' "$VERSION" >&2; exit 1; fi
# Keep the package path stable for SwiftPM's incremental cache, under the shared lock.
SOURCE_PREPARED=1
rm -rf "$SOURCE"
mkdir -p "$SOURCE"
inputs=(LICENSE THIRD_PARTY_NOTICES.md Package.swift Package.resolved Sources Tests Vendor Resources scripts/build-icon.sh scripts/build-app.sh scripts/build-lock.sh)
for input in "${inputs[@]}"; do
  if [[ -L "$input" ]]; then printf 'Build input is a symbolic link: %s\n' "$input" >&2; exit 1; fi
  if [[ -e "$input" ]]; then
    mkdir -p "$SOURCE/$(dirname "$input")"
    ditto --norsrc --noextattr "$input" "$SOURCE/$input"
  fi
done
if [[ -n "$(find "$SOURCE" -type l -print)" ]]; then
  printf 'Symbolic links are not supported in the private build inputs.\n' >&2
  exit 1
fi
if [[ -n "$REVISION" ]]; then
  mkdir "$STAGE/committed"
  git archive "$REVISION" | tar -xf - -C "$STAGE/committed"
  for input in "${inputs[@]}"; do
    committed="$STAGE/committed/$input"
    snapshot="$SOURCE/$input"
    if [[ -e "$committed" && -e "$snapshot" ]]; then
      if git diff --no-index --quiet -- "$committed" "$snapshot"; then continue
      elif [[ $? != 1 ]]; then printf 'Could not compare build input: %s\n' "$input" >&2; exit 1; fi
      BUILD_DIRTY=true
    elif [[ -e "$committed" || -e "$snapshot" ]]; then
      BUILD_DIRTY=true
    fi
  done
fi
# SwiftPM can miss edits that preserve size and mtime. Reuse artifacts only for the same
# snapshot contents and paths, and leave the cache unstamped if compilation fails or is interrupted.
DIGEST="$(cd "$SOURCE" && find . -type f -exec shasum -a 256 -b {} + | LC_ALL=C sort | shasum -a 256 -b | cut -d ' ' -f 1)"
STAMP="$SCRATCH/loopsmith-inputs.sha256"
CACHED_DIGEST=
if [[ -f "$STAMP" ]]; then CACHED_DIGEST="$(<"$STAMP")"; fi
rm -f "$STAMP"
if (( CLEAN )) || [[ "$CACHED_DIGEST" != "$DIGEST" ]]; then rm -rf "$SCRATCH"; fi
# Command Line Tools can record the deployment target as the SDK, which
# opts the whole app into legacy AppKit controls even on current macOS.
MINIMUM_MACOS=14.0
SDK_VERSION="$(xcrun --sdk macosx --show-sdk-version)"
swift build --package-path "$SOURCE" -c release --arch arm64 --scratch-path "$SCRATCH" --cache-path "$SCRATCH/cache" \
  -Xlinker -platform_version -Xlinker macos -Xlinker "$MINIMUM_MACOS" -Xlinker "$SDK_VERSION"
printf '%s\n' "$DIGEST" > "$STAMP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
bash "$SOURCE/scripts/build-icon.sh"
cp "$SOURCE/.build/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"
cp "$SOURCE/LICENSE" "$SOURCE/THIRD_PARTY_NOTICES.md" "$APP/Contents/Resources/"
mkdir -p "$APP/Contents/Resources/libwebp"
cp "$SOURCE/Vendor/libwebp/"{COPYING,AUTHORS,PATENTS} "$APP/Contents/Resources/libwebp/"
BIN_DIR="$(swift build --package-path "$SOURCE" -c release --arch arm64 --scratch-path "$SCRATCH" --cache-path "$SCRATCH/cache" --show-bin-path)"
# Remove the linker's debug map, which embeds absolute paths from the build machine.
# Strip only the bundled copy, before signing, so local SwiftPM builds remain debuggable.
strip -S -o "$APP/Contents/MacOS/Loopsmith" "$BIN_DIR/Loopsmith"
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
<key>LSMinimumSystemVersion</key><string>$MINIMUM_MACOS</string>
<key>NSHighResolutionCapable</key><true/>
<key>NSPrincipalClass</key><string>NSApplication</string>
</dict></plist>
PLIST
codesign --force --sign - "$APP"
codesign --verify --strict "$APP"
# Both moves are renames within dist. Keep the previous app in staging until the new one is in place.
if [[ -L "$FINAL" || ( -e "$FINAL" && ! -f "$FINAL/Contents/Info.plist" ) ]]; then
  printf 'Refusing to replace an unexpected destination at %s\n' "$FINAL" >&2
  exit 1
fi
if [[ -e "$FINAL" ]]; then mv "$FINAL" "$STAGE/previous.app"; fi
# mv would move the app into an existing directory instead of replacing it.
if [[ -e "$FINAL" || -L "$FINAL" ]]; then printf '%s reappeared during the handoff.\n' "$FINAL" >&2; exit 1; fi
mv "$APP" "$FINAL"
INSTALLED=1
printf 'Built %s %s (build %s)\n' "$FINAL" "$VERSION" "$BUILD"
