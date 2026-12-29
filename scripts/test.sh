#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
SWIFT_BIN_DIR="$(dirname "$(xcrun --find swiftc)")"
TESTING_PLUGIN="$SWIFT_BIN_DIR/../lib/swift/host/plugins/testing/libTestingMacros.dylib"
EXTRA_FLAGS=()
# Some Command Line Tools versions omit the bundled Testing macro plug-in in Swift Build.
if [[ -f "$TESTING_PLUGIN" ]]; then
  EXTRA_FLAGS=(-Xswiftc -load-plugin-library -Xswiftc "$TESTING_PLUGIN")
fi
# Keep real-time player and hover checks clear of competing export suites
# on shared GitHub runners. This leaves compilation and encoder workers alone.
if [[ "${GITHUB_ACTIONS:-}" == true ]]; then
  EXTRA_FLAGS+=(--no-parallel)
fi
# The +-expansion keeps an empty array from tripping `set -u` in macOS's bash 3.2.
swift test --scratch-path .build --cache-path .build/cache ${EXTRA_FLAGS[@]+"${EXTRA_FLAGS[@]}"}
