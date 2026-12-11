#!/bin/zsh
set -euo pipefail
tests=${0:a:h}
devices="$tests/../UI/HostDevices"
out="$tests/../../../.build/autophone-compat/camera-tests"
mkdir -p "$out"

# The fixture starts without a guest socket. Timer ticks skip frame writes.
root="$tests/../../.."
xcrun --sdk macosx swiftc -swift-version 6 -parse-as-library -module-cache-path "$out/modules" \
    -emit-module -emit-library -static -module-name VPhoneCoreKit \
    -emit-module-path "$out/VPhoneCoreKit.swiftmodule" -o "$out/libVPhoneCoreKit.a" \
    "$root/VPhoneKit/VPhoneCoreKit/VirtualMachine/VPhoneCameraSource.swift"
cat "$devices/VPhoneCameraServer.swift" > "$out/CameraServer.swift"
print 'extension VPhoneCameraServer { func connectTestTransport() { isConnected = true } }' >> "$out/CameraServer.swift"
xcrun --sdk macosx swiftc -swift-version 6 -parse-as-library -module-cache-path "$out/modules" \
    -I "$out" -L "$out" -lVPhoneCoreKit \
    "$out/CameraServer.swift" "$devices/VPhoneFrameProducer.swift" "$devices/VPhoneSystemCameraProducer.swift" \
    "$devices/VPhoneCameraAutomation.swift" "$tests/CameraAutomationTests.swift" -o "$out/camera-tests"
"$out/camera-tests"
