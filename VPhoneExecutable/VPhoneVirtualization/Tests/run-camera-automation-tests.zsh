#!/bin/zsh
set -euo pipefail
tests=${0:a:h}
devices="$tests/../UI/HostDevices"
out="$tests/../../../.build/autophone-compat/camera-tests"
mkdir -p "$out"

# The fixture starts without a guest socket. Timer ticks skip frame writes.
cat "$devices/VPhoneCameraServer.swift" > "$out/CameraServer.swift"
print 'extension VPhoneCameraServer { func connectTestTransport() { isConnected = true } }' >> "$out/CameraServer.swift"
xcrun --sdk macosx swiftc -swift-version 6 -parse-as-library -module-cache-path "$out/modules" \
    "$out/CameraServer.swift" "$devices/VPhoneFrameProducer.swift" "$devices/VPhoneSystemCameraProducer.swift" \
    "$devices/VPhoneCameraAutomation.swift" "$tests/CameraAutomationTests.swift" -o "$out/camera-tests"
"$out/camera-tests"
