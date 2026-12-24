#!/bin/zsh
set -euo pipefail
tests=${0:a:h}
devices="$tests/../UI/HostDevices"
out="$tests/../../../.build/autophone-compat/camera-tests"
mkdir -p "$out"

# Most tests use the RPC fixture; the in-flight frame test supplies a socket pair.
root="$tests/../../.."
{
    print 'import Foundation'
    sed -n '/^public enum VPhoneGuestProcesses {/,/^}/p' "$root/VPhoneKit/VPhoneCoreKit/VirtualMachine/VPhoneLaunchLayout.swift"
} > "$out/GuestProcesses.swift"
xcrun --sdk macosx swiftc -swift-version 6 -parse-as-library -module-cache-path "$out/modules" \
    -emit-module -emit-library -static -module-name VPhoneCoreKit \
    -emit-module-path "$out/VPhoneCoreKit.swiftmodule" -o "$out/libVPhoneCoreKit.a" \
    "$out/GuestProcesses.swift" \
    "$root/VPhoneKit/VPhoneCoreKit/Process/VPhoneUnixSocket.swift" \
    "$root/VPhoneKit/VPhoneCoreKit/VirtualMachine/VPhoneCameraSource.swift"
cat "$devices/VPhoneCameraServer.swift" > "$out/CameraServer.swift"
cat >> "$out/CameraServer.swift" <<'SWIFT'
extension VPhoneCameraServer {
    func connectTestTransport() { isConnected = true }

    func presentTestProducer(_ producer: any VPhoneFrameProducer, fd: Int32) -> Bool {
        _ = fcntl(fd, F_SETNOSIGPIPE, 1)
        connectionFD = fd
        producerFD = fd
        return beginPresentation(producer, sourceKind: .videoFile, generation: "blocked", role: "test", fps: 1)
    }

    func drainTestProducerQueue() async {
        await withCheckedContinuation { continuation in
            producerQueue.async { continuation.resume() }
        }
    }
}
SWIFT
xcrun --sdk macosx swiftc -swift-version 6 -parse-as-library -module-cache-path "$out/modules" \
    -I "$out" -L "$out" -lVPhoneCoreKit \
    "$tests/../UI/GuestCommunication/VPhoneGuestTransport.swift" \
    "$out/CameraServer.swift" "$devices/VPhoneFrameProducer.swift" "$devices/VPhoneSystemCameraProducer.swift" \
    "$devices/VPhoneCameraAutomation.swift" "$tests/CameraAutomationTests.swift" -o "$out/camera-tests"
"$out/camera-tests"
