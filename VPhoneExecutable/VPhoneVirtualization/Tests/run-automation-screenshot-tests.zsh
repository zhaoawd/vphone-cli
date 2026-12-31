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
    # Keep the production request parser, dispatcher and response encoder together.
    # Only the device accessors are supplied by the fixture.
    awk '
        /^    \/\/ MARK: - Commands/ { copying=1 }
        /^    (private )?func (connectedControl|touchControl|captureScreenImage)\(/ || /^    var windowedView:/ { skip=1 }
        copying && /^}/ { exit }
        copying && !skip { print }
        skip && /^    }$/ { skip=0 }
    ' "$server"
    awk '/^    func (stop|stopAndDrain|handleClientCommand)\(|^    private final class ClientState:|^    nonisolated static func (serveClient|readCommand|shellRequest|write)\(/ { copying=1 } copying; copying && /^    }$/ { copying=0 }' "$socket"
    print '}'
    cat "$tests/AutomationScreenshotTests.swift"
} > "$out/Fixture.swift"

xcrun --sdk macosx swiftc -swift-version 6 -parse-as-library -warnings-as-errors \
    -module-cache-path "$out/modules" \
    "$out/GuestProcesses.swift" \
    "$tests/../../../VPhoneKit/VPhoneCoreKit/Process/VPhoneUnixSocket.swift" \
    "$tests/../../../VPhoneKit/VPhoneCoreKit/VirtualMachine/VPhoneDisplayOrientation.swift" \
    "$out/Fixture.swift" "$tests/AutomationReceiptTests.swift" -o "$out/screenshot-tests"
"$out/screenshot-tests"
