#!/bin/zsh
# vphone-tier: live
# Use an isolated Duo VM with English Settings. Pass its socket and an empty
# directory for screenshots. Append --setup-languages to scroll the initial
# language list instead. The test ends with the cover display active.
set -euo pipefail
tests=${0:a:h}
root=${tests:h:h:h}
out="$root/.build/display-live"
kit="${VPHONE_KIT_PRODUCTS:-$root/.build/XcodeKit/Build/Products/Debug}"
mkdir -p "$out"
xcrun --sdk macosx swiftc -swift-version 6 -parse-as-library -module-cache-path "$out/modules" \
    -I "$kit" -L "$kit" -lVPhoneCoreKit \
    "$tests/DisplayLiveTests.swift" -o "$out/display-live-tests"
"$out/display-live-tests" "$@"
