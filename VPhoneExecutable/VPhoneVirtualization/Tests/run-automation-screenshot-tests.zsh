#!/bin/zsh
set -euo pipefail

tests=${0:a:h}
ui="$tests/../UI"
server="$ui/VPhoneHostAutomationServer.swift"
socket="$ui/VPhoneHostAutomationServer+Socket.swift"
recorder="$ui/HostDevices/VPhoneScreenRecorder.swift"
out="$tests/../../../.build/screenshot-tests"
mkdir -p "$out"
{
    print 'import Foundation'
    sed -n '/^public enum VPhoneGuestProcesses {/,/^}/p' "$tests/../../../VPhoneKit/VPhoneCoreKit/VirtualMachine/VPhoneLaunchLayout.swift"
} > "$out/GuestProcesses.swift"

# Compile the production screenshot, geometry and touch handlers against the
# fixture display and guest control with the same Swift 6 concurrency checks.
{
    cat "$tests/AutomationScreenshotFixture.swiftfrag"
    awk '/^    func saveScreenshot\(/ { copying=1 } copying; copying && /^    }$/ { copying=0 }' "$recorder"
    print '}'
    print 'extension FixtureServer {'
    awk '/^    (private )?(struct (ActivePanel|DisplaySource|JPEGScreenCapture)|enum LosslessCaptureOutcome|func (capabilitiesReply|activePanelCapture|nativePanelCapture|settledCompactScreenshot|activePanel|activePanelReply|uprightPanelImage|automationInputGeometry|tap|swipe|normalizedPoint|screenshotReply|screenDescriptor|standardDisplaySource|displayModeBounds|losslessScreenshot|automationScreenshotCapture|compactJPEG)\()|^    (private )?nonisolated static func (makeReply|reply)\(/ { copying=1 } copying; copying && /^    }$/ { copying=0 }' "$server"
    awk '/^    func (stop|stopAndDrain|handleClientCommand)\(|^    private final class ClientState:|^    nonisolated static func (serveClient|readCommand|shellRequest|write)\(/ { copying=1 } copying; copying && /^    }$/ { copying=0 }' "$socket"
    print '}'
    print 'extension FixtureServer {'
    print '    func handle(_ json: [String: Any]) async -> Data {'
    awk '/^        let (wantScreen|screenDelay) = /' "$server"
    print '        do {'
    print '            switch json["t"] as? String {'
    awk '/^            case / { copying = ($0 ~ /^            case "(capabilities|screenshot|display\.geometry|tap|swipe)":$/) } copying' "$server"
    print '            default: return Self.reply(ok: false, error: "unsupported command")'
    print '            }'
    awk '/^            if wantScreen \{/ { copying=1 } copying; copying && /^            return Self\.reply\(ok: true\)/ { exit }' "$server"
    print '        } catch {'
    print -r '            return Self.reply(ok: false, error: "\(error)")'
    print '        }'
    print '    }'
    print '}'
    cat "$tests/AutomationScreenshotTests.swift"
} > "$out/Fixture.swift"

xcrun --sdk macosx swiftc -swift-version 6 -parse-as-library -warnings-as-errors \
    -module-cache-path "$out/modules" \
    "$out/GuestProcesses.swift" \
    "$tests/../../../VPhoneKit/VPhoneCoreKit/Process/VPhoneUnixSocket.swift" \
    "$tests/../../../VPhoneKit/VPhoneCoreKit/VirtualMachine/VPhoneDisplayOrientation.swift" \
    "$out/Fixture.swift" -o "$out/screenshot-tests"
"$out/screenshot-tests"
