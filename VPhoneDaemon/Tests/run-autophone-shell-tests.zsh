#!/bin/zsh
set -euo pipefail
tests=${0:a:h}
daemon="$tests/../Daemon"
out="$tests/../../.build/autophone-compat/shell-tests"
mkdir -p "$out"
xcrun --sdk macosx clang -Wall -Wextra -Werror "$tests/InstallDiagnosticAdmissionTests.c" -o "$out/admission"
"$out/admission"
xcrun --sdk macosx clang -Wall -Wextra -Werror -c "$daemon/../Native/vphoned_springboard_identity.c" -o "$out/identity.o"
# Use the daemon basename so the real self-identity check also runs on macOS.
xcrun --sdk macosx swiftc -swift-version 6 -parse-as-library -warnings-as-errors \
    -I "$daemon/../Native/Include" "$out/identity.o" "$daemon/GuestSpringBoardIdentity.swift" "$daemon/GuestInstallPreflight.swift" \
    -module-cache-path "$out/modules" "$daemon/GuestMethodSpec.swift" "$daemon/GuestAPICoreMethods.swift" \
    "$tests/GuestAPIStub.swift" "$daemon/GuestPaging.swift" "$daemon/GuestBootstrapProgram.swift" "$daemon/GuestProcessSpawnPolicy.swift" \
    "$daemon/GuestAutoPhonePackageInbox.swift" "$daemon/GuestInstallInputs.swift" \
    "$daemon/GuestAutoPhoneShell.swift" "$tests/InstallPreflightTests.swift" "$tests/AutoPhoneShellTests.swift" -o "$out/vphoned"
"$out/vphoned"
