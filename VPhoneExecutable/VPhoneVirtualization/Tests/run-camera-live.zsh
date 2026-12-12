#!/bin/zsh
# vphone-tier: live
# Run after building VPhoneCoreKit (Debug). Only use an isolated VM with an idle camera.
# Pass --qr as the second argument with CameraQRProbe running in the foreground
# and authorized to read the virtual camera to also verify the app callbacks.
# Use --video instead to generate a looping clip and check both stop policies.
# Alternatively pass the SHA-256 of a legacy vphoned. When the test
# reports that it is waiting, stage that build on the test VM, then restore it
# to the original build after the test. The test never changes guest software.
set -euo pipefail
tests=${0:a:h}
root=${tests:h:h:h}
out="$root/.build/camera-live"
kit="${VPHONE_KIT_PRODUCTS:-$root/.build/XcodeKit/Build/Products/Debug}"
mkdir -p "$out"
xcrun --sdk macosx swiftc -swift-version 6 -parse-as-library -module-cache-path "$out/modules" \
    -I "$kit" -L "$kit" -lVPhoneCoreKit \
    -import-objc-header "$root/VPhoneGuestComponents/VCamCaptured/VCamFrameProtocol.h" \
    "$tests/CameraLiveTests.swift" "$tests/CameraLoopTests.swift" -o "$out/camera-live-tests"
"$out/camera-live-tests" "$@"
