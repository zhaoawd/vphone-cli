#!/bin/zsh
set -euo pipefail
tests=${0:a:h}
daemon="$tests/../Daemon"
out="$tests/../../.build/autophone-compat/install-preflight"
mkdir -p "$out"
xcrun --sdk macosx clang -Wall -Wextra -Werror "$tests/InstallDiagnosticAdmissionTests.c" -o "$out/admission"
"$out/admission"
xcrun --sdk macosx clang -Wall -Wextra -Werror -c "$daemon/../Native/vphoned_springboard_identity.c" -o "$out/identity.o"
xcrun --sdk macosx swiftc -swift-version 6 -parse-as-library -warnings-as-errors \
    -I "$daemon/../Native/Include" -module-cache-path "$out/modules" "$out/identity.o" \
    "$daemon/GuestSpringBoardIdentity.swift" "$daemon/GuestInstallPreflight.swift" "$tests/InstallPreflightTests.swift" -o "$out/vphoned"
"$out/vphoned"
