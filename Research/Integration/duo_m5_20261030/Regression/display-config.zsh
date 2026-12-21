#!/bin/zsh
# Firmware-free CLI regression. Creates only new fixture directories, keeps
# its evidence, and never launches a VM or uses the default machine library.
set -euo pipefail

repo_root="$(cd "${0:a:h}/../../../.." && pwd)"
cli_path="${1:?usage: display-config.zsh <vphone-cli> [new-evidence-directory]}"
cli_path="${cli_path:a}"
evidence_root="${2:-$repo_root/.build/validation/display/cli-$(uuidgen)}"
[[ -x "$cli_path" ]] || { print -u2 "CLI is not executable: $cli_path"; exit 1; }
[[ ! -e "$evidence_root" ]] || { print -u2 "Evidence directory must be new: $evidence_root"; exit 1; }
mkdir -p "$evidence_root/library/duo" "$evidence_root/library/plain"
export CFFIXED_USER_HOME="$evidence_root/home" VPHONE_LIBRARY_ROOT="$evidence_root/library"
export VPHONE_MAX_CONCURRENT_VMS=0 VPHONE_MAX_VM_MEMORY_MB=0 VPHONE_MAX_TOTAL_MEMORY_MB=0
mkdir "$CFFIXED_USER_HOME"
library_root="$evidence_root/library"
duo_config="$library_root/duo/config.plist"
plain_config="$library_root/plain/config.plist"

run_config() {
    "$cli_path" vm config "$1" -l "$library_root" "${@:2}"
}
expect_value() {
    local actual=$(/usr/bin/plutil -extract "$2" raw -o - "$1")
    [[ "$actual" == "$3" ]] || { print -u2 "$2: expected $3, got $actual"; exit 1; }
}
expect_failure() {
    local tag="$1"; shift
    if "$@" > "$evidence_root/$tag.log" 2>&1; then
        print -u2 "Unexpected success: $tag"
        exit 1
    fi
}
expect_screen() {
    expect_value "$duo_config" screenConfig.width "$1"
    expect_value "$duo_config" screenConfig.height "$2"
    expect_value "$duo_config" screenConfig.pixelsPerInch 460
    expect_value "$duo_config" guestProductType iPhone19,4
    expect_value "$duo_config" cpuCount 8
}
expect_backend() {
    "$cli_path" vm info "$1" -l "$library_root" --json > "$evidence_root/info.json"
    expect_value "$evidence_root/info.json" backend "$2"
}
# The isolated CLI has no VM binaries. Its missing-companion error identifies
# the selected executable before any firmware staging or guest launch.
probe_dir="$(mktemp -d)"
trap 'rm -rf "$probe_dir"' EXIT
cp "$cli_path" "$probe_dir/vphone-cli"
for framework in "${cli_path:h}/VPhonePatchKit.framework" "${cli_path:h:h}/Frameworks/VPhonePatchKit.framework"; do
    if [[ -d "$framework" ]]; then
        ln -s "$framework" "$probe_dir/VPhonePatchKit.framework"
        break
    fi
done
expect_launcher() {
    local tag="$1" name="$2" executable="$3"; shift 3
    cp "$library_root/$name/config.plist" "$evidence_root/before-launch.plist"
    expect_failure "$tag" "$probe_dir/vphone-cli" vm launch "$name" -l "$library_root" "$@"
    grep -qF "$executable not found at " "$evidence_root/$tag.log"
    cmp "$library_root/$name/config.plist" "$evidence_root/before-launch.plist"
}

"$cli_path" vm write-manifest --vm-dir "$library_root/duo" > "$evidence_root/create-duo.log"
"$cli_path" vm write-manifest --vm-dir "$library_root/plain" > "$evidence_root/create-plain.log"
/usr/bin/plutil -insert guestProductType -string iPhone19,4 "$duo_config"
expect_backend duo hypervisor
expect_backend plain hypervisor
expect_launcher duo-default duo vphone-hv
expect_launcher plain-default plain vphone-hv
expect_launcher once-pv3-from-default duo vphone-vm --backend pv3
expect_launcher dfu-duo-default duo vphone-hv --dfu
expect_launcher dfu-plain-default plain vphone-hv --dfu
expect_launcher dfu-duo-pv3 duo vphone-vm --dfu --backend pv3
expect_launcher ramdisk duo vphone-hv --restore-ramdisk --ecid 0x1234
expect_failure ramdisk-pv3 "$probe_dir/vphone-cli" vm launch duo -l "$library_root" --restore-ramdisk --backend pv3
expect_failure ramdisk-dfu "$probe_dir/vphone-cli" vm launch duo -l "$library_root" --restore-ramdisk --dfu
expect_failure ramdisk-detach "$probe_dir/vphone-cli" vm launch duo -l "$library_root" --restore-ramdisk --detach
for combination in pv3 dfu detach; do
    grep -qF -- '--restore-ramdisk requires' "$evidence_root/ramdisk-$combination.log"
done
expect_failure ecid-alone "$probe_dir/vphone-cli" vm launch duo -l "$library_root" --ecid 0x1234
grep -qF -- '--ecid requires --restore-ramdisk' "$evidence_root/ecid-alone.log"
cmp "$duo_config" "$evidence_root/before-launch.plist"
expect_launcher still-hypervisor duo vphone-hv
/usr/bin/plutil -insert cameraSources -json '[{"kind":"testPattern","front":true,"back":true}]' "$duo_config"
run_config duo --memory-min 1536 --hardware-bluetooth --bluetooth-capture > "$evidence_root/configure.log"
expect_value "$duo_config" minimumMemorySize 1610612736
"$cli_path" vm config --help > "$evidence_root/help.txt"
grep -q '>= 1536' "$evidence_root/help.txt"
/usr/bin/plutil -convert xml1 -o "$evidence_root/original.plist" "$duo_config"

run_config duo --display INNER > "$evidence_root/inner.log"
expect_screen 2007 2853
[[ "$(<"$library_root/duo/display-choice")" == inner ]]
/usr/bin/plutil -convert xml1 -o "$evidence_root/inner.plist" "$duo_config"
/usr/bin/plutil -remove screenConfig "$evidence_root/original.plist"
/usr/bin/plutil -remove screenConfig "$evidence_root/inner.plist"
cmp "$evidence_root/original.plist" "$evidence_root/inner.plist"

# Invalid display options must fail before writing any unrelated edit.
cp "$duo_config" "$evidence_root/before-invalid.plist"
expect_failure invalid-display run_config duo --display invalid --cpu 3 --backend hypervisor
cmp "$duo_config" "$evidence_root/before-invalid.plist"
[[ "$(<"$library_root/duo/display-choice")" == inner ]]

run_config duo --display outer > "$evidence_root/outer.log"
expect_screen 1398 2034
[[ "$(<"$library_root/duo/display-choice")" == outer ]]
run_config duo --display fold > "$evidence_root/fold.log"
expect_screen 1398 2034
[[ ! -e "$library_root/duo/display-choice" ]]

run_config duo --display inner --developer-tunnel on > "$evidence_root/inner-tunnel.log"
expect_screen 2007 2853
expect_value "$duo_config" holdsDeveloperTunnel true
[[ "$(<"$library_root/duo/display-choice")" == inner ]]
run_config duo --display outer > "$evidence_root/outer-keep-tunnel.log"
expect_screen 1398 2034
expect_value "$duo_config" holdsDeveloperTunnel true
run_config duo --developer-tunnel off > "$evidence_root/tunnel-off-keep-outer.log"
expect_screen 1398 2034
expect_value "$duo_config" holdsDeveloperTunnel false
[[ "$(<"$library_root/duo/display-choice")" == outer ]]

cp "$plain_config" "$evidence_root/before-unsupported.plist"
expect_failure single-display run_config plain --display inner --cpu 3 --backend pv3
cmp "$plain_config" "$evidence_root/before-unsupported.plist"
[[ ! -e "$library_root/plain/display-choice" ]]

# Duo manifests with no saved backend keep it absent after unrelated edits and default to hypervisor.
expect_failure implicit-backend /usr/bin/plutil -extract backend raw -o - "$duo_config"
expect_backend duo hypervisor
for backend in hypervisor pv3; do
    run_config duo --backend "$backend" --display inner > "$evidence_root/$backend-inner.log"
    expect_screen 2007 2853
    expect_backend duo "$backend"
    if [[ "$backend" == hypervisor ]]; then
        expect_launcher saved-hypervisor duo vphone-hv
        expect_launcher dfu-default-saved-hypervisor duo vphone-hv --dfu
        expect_launcher dfu-explicit-pv3 duo vphone-vm --dfu --backend pv3
        expect_launcher once-pv3 duo vphone-vm --backend pv3
    else
        expect_launcher saved-pv3 duo vphone-vm
    fi
    for mode in outer fold; do
        run_config duo --display "$mode" > "$evidence_root/$backend-$mode.log"
        expect_screen 1398 2034
        expect_value "$duo_config" backend "$backend"
        expect_backend duo "$backend"
    done
done
expect_launcher dfu-default-saved-pv3 duo vphone-vm --dfu
expect_launcher dfu-override-saved-pv3 duo vphone-hv --backend hypervisor --dfu
expect_failure dfu-detach "$probe_dir/vphone-cli" vm launch duo -l "$library_root" --backend hypervisor --dfu --detach
grep -qF -- '`--detach` is unavailable with `--dfu`' "$evidence_root/dfu-detach.log"
expect_failure dfu-ecid "$probe_dir/vphone-cli" vm launch duo -l "$library_root" --backend hypervisor --dfu --ecid 0x1234
grep -qF -- "--ecid requires --restore-ramdisk" "$evidence_root/dfu-ecid.log"
cmp "$duo_config" "$evidence_root/before-launch.plist"

print 'Display CLI regression: passed (device defaults, backend selection, inner/outer/fold, developer tunnel persistence, unchanged fields, invalid options, unsupported guest)'
print "Evidence: $evidence_root"
