#!/bin/zsh
set -euo pipefail

tests=${0:a:h}
ui="$tests/../UI"
server="$ui/VPhoneHostAutomationServer.swift"
recorder="$ui/HostDevices/VPhoneScreenRecorder.swift"
out="$tests/../../../.build/autophone-compat/screenshot-tests"
mkdir -p "$out"

# Compile the production JSON handlers, viewport checks, PNG writer and JPEG preview.
# The fixture supplies the display, guest connection and fallback JPEG.
{
    cat "$tests/AutomationScreenshotFixture.swiftfrag"
    awk '/^    func saveScreenshot\(/ { copying=1 } copying; copying && /^    }$/ { copying=0 }' "$recorder"
    print '}'
    print 'extension FixtureServer {'
    awk '/^    private func (capabilitiesReply|screenshotReply|activePanelReply|jpegScreenshotReply|losslessScreenshot|standardDisplaySource|displayModeBounds|compactJPEG)\(|^    private nonisolated static func reply\(/ { copying=1 } copying; copying && /^    }$/ { copying=0 }' "$server"
    awk '/^    private final class ClientState:|^    private nonisolated static func (serveClient|readCommand|shellRequest|write)\(/ { copying=1 } copying; copying && /^    }$/ { copying=0 }' "$server"
    print '}'
    print 'extension FixtureServer {'
    print '    func handle(_ json: [String: Any]) async throws -> Data {'
    print '        switch json["t"] as? String {'
    awk '/^            case "(capabilities|screenshot)":$/ { copying=1 } /^            case / && !/^            case "(capabilities|screenshot)":$/ { copying=0 } copying' "$server"
    print '        default: throw CocoaError(.featureUnsupported)'
    print '        }'
    print '    }'
    print '}'
    cat "$tests/AutomationScreenshotTests.swift"
} > "$out/Fixture.swift"
xcrun --sdk macosx swiftc -swift-version 6 -parse-as-library -warnings-as-errors \
    -module-cache-path "$out/modules" "$tests/../../../VPhoneKit/VPhoneCoreKit/VirtualMachine/VPhoneDisplayOrientation.swift" \
    "$out/Fixture.swift" -o "$out/screenshot-tests"
"$out/screenshot-tests"
