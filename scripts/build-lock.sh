# Sourced by build-app.sh and package-release.sh after changing to the repository root.
BUILD_LOCK="$PWD/dist/.build.lock"
BUILD_LOCK_HELD=0

acquire_build_lock() {
  local attempt
  for (( attempt = 0; ; attempt++ )); do
    if mkdir "$BUILD_LOCK" 2>/dev/null; then BUILD_LOCK_HELD=1; return 0; fi
    if (( attempt >= 600 )); then
      printf 'A build or package operation has held %s for a minute; remove it only if neither is running.\n' "$BUILD_LOCK" >&2
      return 1
    fi
    sleep 0.1
  done
}

release_build_lock() {
  if (( BUILD_LOCK_HELD )); then
    rmdir "$BUILD_LOCK"
    BUILD_LOCK_HELD=0
  fi
}
