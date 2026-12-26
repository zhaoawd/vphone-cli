#!/bin/zsh
# vphone-tier: build
# Run after building the VPhone scheme. Only the temporary machine is used.
set -euo pipefail

tests=${0:a:h}
products=${1:-$tests:h:h:h/.build/XcodeBundle/Build/Products/Debug}
cli="$products/VPhone.bundle/Contents/MacOS/vphone-cli"
out="$tests:h:h:h/.build/network-mode-tests"
mkdir -p "$out"
xcrun --sdk macosx swiftc -swift-version 6 -parse-as-library -target arm64-apple-macos15.2 \
    -module-cache-path "$out/ModuleCache" -I "$products" "$products/libVPhoneCoreKit.a" \
    "$tests:h/UI/VPhoneVirtualMachineAppDelegate+Network.swift" "$tests/NetworkModeTests.swift" \
    -o "$out/NetworkModeTests"
"$out/NetworkModeTests"

work=$(mktemp -d /private/tmp/vphone-network.XXXXXX)
listener=
trap '[[ -z $listener ]] || kill "$listener" 2>/dev/null || true; rm -rf "$work"' EXIT
mkdir "$work/phone"
"$cli" vm write-manifest --vm-dir "$work/phone" >/dev/null

# An older vphone-hv answers a mode change with a successful status reply
# containing no mode at all. Querying that same process must still work.
check_reply() {
    local expected=$1 result=$2 socket="$work/phone/vphone.sock" rc=0
    shift 2
    rm -f "$socket"
    /usr/bin/nc -lU "$socket" >"$work/request" <<<"{\"ok\":true,\"result\":$result}" &
    listener=$!
    for attempt in {1..200}; do [[ -S "$socket" ]] && break; sleep 0.01; done
    [[ -S "$socket" ]] || { print -u2 "No control socket"; exit 1; }
    "$cli" vm network -l "$work" phone "$@" >"$work/output" 2>&1 || rc=$?
    for attempt in {1..200}; do [[ -s "$work/request" ]] && break; sleep 0.01; done
    [[ -s "$work/request" ]] || { print -u2 "No network request"; exit 1; }
    wait "$listener"
    listener=
    if [[ $1 == --mode ]]; then
        grep -q '"mode":"none"' "$work/request" || { print -u2 "Missing requested mode"; exit 1; }
    fi
    if [[ $expected == success && $rc != 0 ]] || [[ $expected == failure && $rc == 0 ]]; then
        print -u2 "Expected $expected for $* with $result, got exit $rc"
        head -10 "$work/output" >&2
        exit 1
    fi
}

check_reply failure '{"device":true,"link":"up"}' --mode none --json
check_reply failure '{"mode":"nat","link":"up"}' --mode none
check_reply success '{"mode":"none","device":false}' --mode none --json
check_reply success '{"device":true,"link":"up"}' --json
print 'Network mode CLI replies passed'
