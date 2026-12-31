#!/bin/zsh
set -euo pipefail

# Always check this checkout. Additional arguments are read-only source roots
# or methods-catalog.tsv files. No guest, socket or candidate code is used.
tests=${0:a:h}
catalog=VPhoneDaemon/Tests/methods-catalog.tsv
catalogs=("${tests:h:h:h}/$catalog")
for candidate in "$@"; do
    if [[ -d "$candidate" ]]; then
        candidate="$candidate/$catalog"
    fi
    if [[ ! -f "$candidate" ]]; then
        print -u2 -r -- "Expected a source root or method catalog: $candidate"
        exit 2
    fi
    catalogs+=("$candidate")
done

temporary="$(mktemp -d "${TMPDIR:-/tmp}/vphone-automation-compatibility.XXXXXX")"
trap 'rm -rf "$temporary"' EXIT
xcrun --sdk macosx swiftc -swift-version 6 -parse-as-library -warnings-as-errors \
    -module-cache-path "$temporary/modules" \
    "$tests/AutomationCompatibilityTests.swift" -o "$temporary/automation-compatibility"
"$temporary/automation-compatibility" "${catalogs[@]}"
