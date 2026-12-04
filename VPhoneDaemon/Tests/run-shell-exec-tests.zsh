#!/bin/zsh
set -euo pipefail
tests=${0:a:h}
root=${tests:h:h}
out="$root/.build/autophone-compat/shell-io"
mkdir -p "$out"

xcrun --sdk macosx clang -Wall -Wextra -Werror -I "$root/VPhoneDaemon/Native" -c "$root/VPhoneDaemon/Native/vphoned_shell_exec.c" -o "$out/vphoned_shell_exec.o"
xcrun --sdk macosx swiftc -swift-version 6 -parse-as-library -warnings-as-errors \
    -I "$root/VPhoneDaemon/Native/Include" -module-cache-path "$out/modules" \
    "$out/vphoned_shell_exec.o" "$root/VPhoneDaemon/Daemon/GuestShellCommand.swift" "$tests/ShellCommandTests.swift" \
    -o "$out/shell-tests"
"$out/shell-tests"

xcrun --sdk macosx swiftc -swift-version 6 -parse-as-library -warnings-as-errors \
    -module-cache-path "$out/modules" \
    "$root/VPhoneExecutable/VPhoneVirtualization/UI/VPhoneHostAutomationIO.swift" \
    "$root/VPhoneExecutable/VPhoneVirtualization/Tests/HostAutomationIOTests.swift" \
    -o "$out/host-io-tests"
"$out/host-io-tests"
