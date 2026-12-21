#!/bin/zsh
set -euo pipefail

daemon="${0:a:h:h}"
temporary="$(mktemp -d "${TMPDIR:-/tmp}/vphone-display-metrics-tests.XXXXXX")"
trap 'rm -rf "$temporary"' EXIT

# Build the production registry and methods.list dispatch. Only the other
# handlers require guest frameworks and must never run during discovery.
{
    print 'extension GuestAPI {'
    print '    static func executeCore(_ m: CoreMethod, _ params: [String: Any]) throws -> [String: Any] {'
    print '        switch m {'
    /usr/bin/awk '/^        case \.methodsList:/ { copying=1 }
        copying && !/case \.methodsList:/ && /^        (case |default:|})/ { exit }
        copying' "$daemon/Daemon/GuestAPI+Core.swift"
    print '        default: fatalError("Unexpected core handler")'
    print '        }'
    print '    }'
    /usr/bin/awk -F '[(),. ]+' '/\.make\(/ && !/executeCore/ {
        print "    static func " $5 "(_ method: " $3 ", _ params: [String: Any]) throws -> [String: Any] { fatalError() }"
    }' "$daemon/Daemon/GuestAPI+Extended.swift"
    print '}'
} > "$temporary/Handlers.swift"

compiler=(swiftc)
if [[ -x /usr/bin/xcrun ]]; then compiler=(/usr/bin/xcrun --sdk macosx swiftc); fi
"${compiler[@]}" -swift-version 6 -parse-as-library \
    -module-cache-path "$temporary/module-cache" \
    "$daemon/Daemon/GuestDisplayMetrics.swift" \
    "$daemon/Daemon/GuestMethodSpec.swift" "$daemon/Daemon/GuestPaging.swift" \
    "$daemon/Daemon/GuestProcessSpawnPolicy.swift" "$daemon/Daemon/GuestBootstrapProgram.swift" \
    "$daemon/Daemon/GuestAPI+Extended.swift" "$daemon/Daemon"/GuestAPI*Methods.swift \
    "$daemon/Tests/GuestAPIStub.swift" "$temporary/Handlers.swift" \
    "$daemon/Tests/DisplayMetricsTests.swift" \
    -o "$temporary/display-metrics-tests"
"$temporary/display-metrics-tests" "$daemon/Tests/methods-catalog.tsv"
