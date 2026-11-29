#!/bin/zsh
set -euo pipefail
tests=${0:a:h}
daemon="$tests/../Daemon"
out="$tests/../../.build/autophone-compat/shell-tests"
mkdir -p "$out"
# Use the daemon basename so the real self-identity check also runs on macOS.
xcrun --sdk macosx swiftc -swift-version 6 -parse-as-library -warnings-as-errors \
    -module-cache-path "$out/modules" "$daemon/GuestMethodSpec.swift" "$daemon/GuestAPICoreMethods.swift" \
    "$tests/GuestAPIStub.swift" "$daemon/GuestPaging.swift" "$daemon/GuestProcessSpawnPolicy.swift" \
    "$daemon/GuestAutoPhonePackageInbox.swift" \
    "$daemon/GuestAutoPhoneShell.swift" "$tests/AutoPhoneShellTests.swift" -o "$out/vphoned"
"$out/vphoned"
