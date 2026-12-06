#!/bin/zsh
set -euo pipefail

# Run as the machine owner. Only the CLI under test needs sudo.
if (( $# != 1 || EUID == 0 )); then
    print -u2 'Usage (from an ordinary user account): zsh test-environment-plan-cli.zsh <vphone-cli>'
    exit 2
fi
cli=${1:a}
[[ -x "$cli" ]] || { print -u2 "CLI is not executable: $cli"; exit 2; }
library=$(mktemp -d "${TMPDIR:-/tmp}/vphone-environment-plan.XXXXXXXX")
print "Fixture library: $library"

fixtures=(missing malformed wrong-schema valid)
for name in "${fixtures[@]}"; do
    machine="$library/$name"
    mkdir "$machine"
    "$cli" vm write-manifest --vm-dir "$machine"
    print -r -- '{"ios":{"version":"27.1","build":"24A94425"},"cloudOS":{"version":"27.1","build":"fixture"},"variant":"jb"}' > "$machine/restore-info.json"
    plutil -create xml1 "$machine/PatchReceipt.plist"
    plutil -insert Parts -json '{}' "$machine/PatchReceipt.plist"
    case "$name" in
        missing) ;;
        malformed) print -r -- 'invalid plist' > "$machine/PatchPlan.plist" ;;
        wrong-schema) plutil -create xml1 "$machine/PatchPlan.plist" ;;
        valid)
            plutil -create xml1 "$machine/PatchPlan.plist"
            plutil -insert Preset -string standard "$machine/PatchPlan.plist"
            plutil -insert EnabledPatches -json '[]' "$machine/PatchPlan.plist"
            ;;
    esac
done

snapshot() (
    cd "$1"
    shasum -a 256 -- *(DN)
)

sudo_args=()
[[ -t 0 ]] || sudo_args=(-n)
for name in "${fixtures[@]}"; do
    machine="$library/$name"
    output="$library/$name.log"
    before=$(snapshot "$machine")
    if sudo "${sudo_args[@]}" -- "$cli" cfw update-environment "$name" -l "$library" > "$output" 2>&1; then
        print -u2 "Unexpected success: $name"
        exit 1
    fi
    [[ "$before" == "$(snapshot "$machine")" && ! -e "$machine/Disk.img" ]] || {
        print -u2 "Fixture changed: $name"; exit 1
    }
    expected='cfw update-environment requires a readable PatchPlan.plist'
    if [[ "$name" == valid ]]; then
        expected="The VM disk image is missing: ${machine:A}/Disk.img"
    fi
    if ! grep -Fq -- "$expected" "$output"; then
        cat "$output" >&2
        print -u2 "Missing expected diagnostic: $name"
        exit 1
    fi
    print "PASS $name"
done
