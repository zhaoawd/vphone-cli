#!/bin/zsh
# End-to-end hardware-accelerated verification suite for T8110 (iPhone 13 mini / D16AP)
# Stages 1A, 1B, 2, and 3 on QEMU + OHV (-accel ohv) with Full SIP enabled.
set -euo pipefail

script_dir="${0:a:h}"
t8110_root="${script_dir:h}"
repo_root="${t8110_root:h}"

qemu_build="${QEMU_BUILD_DIR:-/tmp/t8110-qemu-build}"
qemu_build="${qemu_build:A}"
qemu_bin="$qemu_build/qemu-system-aarch64"
sep_worker="$qemu_build/t8110-sep-worker"

openavb_bin="${OPENAVB_BIN:-$repo_root/VPhoneExecutable/VPhoneVirtualization/Resources/OpenAVB/OpenAVB.bin}"
opensep_bin="${OPENSEP_BIN:-/tmp/t8110-OpenSEP/build/OpenSEP.bin}"
fw_root="${T8110_FW_ROOT:-/tmp/t8110-fw-24A437}"
fw_raw="${T8110_FW_RAW:-$fw_root/raw}"
llb_im4p="${T8110_LLB_IM4P:-$fw_root/24A437__iPhone14,4/Firmware/all_flash/LLB.d16.RELEASE.im4p}"
sepfw_im4p="${T8110_SEPFW_IM4P:-$fw_raw/sepfw.im4p}"
ramdisk_dmg="${T8110_RAMDISK_DMG:-$fw_raw/ramdisk.dmg}"
log_dir="${T8110_VERIFY_LOG_DIR:-/tmp/t8110-verify-logs}"

mkdir -p "$log_dir"

assert_file() {
    local label="$1"
    local p="$2"
    if [[ ! -f "$p" ]]; then
        print -u2 "[FAIL] Missing $label at: $p"
        exit 1
    fi
}

assert_log_contains() {
    local log_file="$1"
    local needle="$2"
    local err_file="${log_file%.log}.err.log"
    if [[ -f "$err_file" ]]; then
        if ! /usr/bin/grep -Fq -- "$needle" "$log_file" "$err_file"; then
            print -u2 "[FAIL] Expected milestone '$needle' not found in $log_file (+ .err.log)"
            exit 1
        fi
    elif ! /usr/bin/grep -Fq -- "$needle" "$log_file"; then
        print -u2 "[FAIL] Expected milestone '$needle' not found in $log_file"
        exit 1
    fi
}

assert_no_panic() {
    local log_file="$1"
    local err_file="${log_file%.log}.err.log"
    if /usr/bin/grep -Fq "panic(cpu" "$log_file" "$err_file" 2>/dev/null; then
        print -u2 "[FAIL] Unexpected guest kernel panic detected in $log_file"
        exit 1
    fi
}

assert_file "qemu-system-aarch64" "$qemu_bin"
assert_file "t8110-sep-worker" "$sep_worker"
assert_file "OpenAVB.bin" "$openavb_bin"
assert_file "OpenSEP.bin (t8110)" "$opensep_bin"
assert_file "LLB.d16.RELEASE.im4p" "$llb_im4p"
assert_file "sepfw.im4p" "$sepfw_im4p"
assert_file "ramdisk.dmg" "$ramdisk_dmg"
assert_file "sptm.raw" "$fw_raw/sptm.raw"
assert_file "txm.raw" "$fw_raw/txm.raw"
assert_file "kc.raw" "$fw_raw/kc.raw"
assert_file "dt.raw" "$fw_raw/dt.raw"
assert_file "trustcache.raw" "$fw_raw/trustcache.raw"

# 0. Require a valid signature and the exact public entitlement dictionary.
print "==> [Gate 0] Checking public Hypervisor.framework entitlement hygiene..."
for bin in "$qemu_bin" "$sep_worker"; do
    ent_out="$log_dir/${bin:t}.entitlements.xml"
    if [[ ! -x "$bin" ]] || ! /usr/bin/codesign --verify --strict "$bin" ||
       ! /usr/bin/codesign -d --entitlements - --xml "$bin" > "$ent_out" 2>/dev/null ||
       ! entitlements="$(/usr/bin/plutil -convert json -o - "$ent_out")" ||
       [[ "$entitlements" != '{"com.apple.security.hypervisor":true}' ]]; then
        print -u2 "[FAIL] Expected a signed executable with only com.apple.security.hypervisor=true at $bin"
        exit 1
    fi
done
# resolve_worker_path() prefers this variable to the sibling executable.
export T8110_SEP_WORKER="$sep_worker"
print "    [PASS] Both binaries carry ONLY com.apple.security.hypervisor."

qemu_opt_escape() {
    print -r -- "${1//,/,,}"
}

openavb_opt="$(qemu_opt_escape "$openavb_bin")"
opensep_opt="$(qemu_opt_escape "$opensep_bin")"
fw_raw_opt="$(qemu_opt_escape "$fw_raw")"
llb_opt="$(qemu_opt_escape "$llb_im4p")"
sepfw_opt="$(qemu_opt_escape "$sepfw_im4p")"
ramdisk_opt="$(qemu_opt_escape "$ramdisk_dmg")"

stage_timeout="${T8110_STAGE_TIMEOUT:-300}"
if [[ "$stage_timeout" != <1-> ]]; then
    print -u2 "[FAIL] T8110_STAGE_TIMEOUT must be a positive number of seconds"
    exit 1
fi
runner=()
if [[ -x /usr/bin/timeout ]]; then
    # Signal QEMU and the SEP worker as a process group, then force exit after 5s.
    runner=(/usr/bin/timeout -k 5 "$stage_timeout")
else
    print -u2 "[WARN] /usr/bin/timeout unavailable, running stages without a deadline"
fi

run_stage() {
    local log="$1" err="${1%.log}.err.log" started=$SECONDS rc
    if "${runner[@]}" "$qemu_bin" -accel ohv -M "$2" -m 4G -smp 1 -nographic > "$log" 2> "$err"; then
        return 0
    else
        rc=$?
    fi
    if (( rc == 124 || (rc == 137 && SECONDS - started >= stage_timeout) )); then
        print -u2 "[FAIL] Stage timed out after ${stage_timeout}s. See $log and $err"
    else
        print -u2 "[FAIL] Stage exited with status $rc. See $log and $err"
    fi
    exit "$rc"
}

# 1. Stage 1A: OpenAVB + OpenSEP (t8110) DFU Bootstrap
s1a_log="$log_dir/stage1a_dfu.log"
print "==> [Stage 1A] Verifying OpenAVB + OpenSEP (t8110) DFU bootstrap..."
s1a_t0=$SECONDS
run_stage "$s1a_log" "t8110,avp-rom=$openavb_opt,sep-rom=$opensep_opt,force-dfu=on,exit-on-dfu-ready=on"
assert_log_contains "$s1a_log" "OpenBootROM: SEP bootstrap complete"
assert_log_contains "$s1a_log" "OpenBootROM: [dfu] ready for image upload"
assert_log_contains "$s1a_log" "sep_bootstrap=1"
print "    [PASS] Stage 1A DFU ready verified in $((SECONDS - s1a_t0))s ($s1a_log)."

# 2. Stage 1B: OpenAVB + OpenSEP (t8110) Normal Boot HUFA LLB.d16.RELEASE.im4p Handoff
s1b_log="$log_dir/stage1b_llb_handoff.log"
print "==> [Stage 1B] Verifying OpenAVB + OpenSEP (t8110) HUFA LLB.d16.RELEASE.im4p handoff..."
s1b_t0=$SECONDS
run_stage "$s1b_log" "t8110,avp-rom=$openavb_opt,sep-rom=$opensep_opt,llb=$llb_opt,exit-on-dfu-ready=on"
assert_log_contains "$s1b_log" "OpenBootROM: SEP bootstrap complete"
assert_log_contains "$s1b_log" "OpenBootROM: [handoff] entering installed firmware"
assert_log_contains "$s1b_log" "sep_bootstrap=1"
print "    [PASS] Stage 1B HUFA LLB handoff verified in $((SECONDS - s1b_t0))s ($s1b_log)."

# 3. Stage 2: Direct 24A437 SPTM -> TXM -> Production XNU KernelCache IOKit Bring-up
s2_log="$log_dir/stage2_sptm_txm_xnu.log"
print "==> [Stage 2] Verifying 24A437 SPTM -> TXM -> XNU (kernelcache.release.iphone14) IOKit boot..."
s2_t0=$SECONDS
run_stage "$s2_log" "t8110,avp-rom=$openavb_opt,fw-dir=$fw_raw_opt,exit-on-milestone=Waiting on"
assert_no_panic "$s2_log"
assert_log_contains "$s2_log" "[SPTM] TXM bootstrap complete."
assert_log_contains "$s2_log" "AMFI: queried model name from device tree: iPhone14,4"
assert_log_contains "$s2_log" "AppleInterruptControllerV2::start"
assert_log_contains "$s2_log" "ApplePMGR: Starting AppleT8110PMGR"
assert_log_contains "$s2_log" "RTBuddy(SMC): start"
assert_log_contains "$s2_log" "AppleDialogSPMIPMU::start: Primary PMU detected"
assert_log_contains "$s2_log" "apfs_module_start"
assert_log_contains "$s2_log" "IOMedia"
print "    [PASS] Stage 2 SPTM -> TXM -> XNU 24A437 verified in $((SECONDS - s2_t0))s ($s2_log)."

# 4. Stage 3: Full DART IOMMU + AppleS8000AES + TYPE_APPLE_TYPEC USB + OpenSEP->SEPOS + RAMDisk -> EL0 launchd & restored_external
s3_log="$log_dir/stage3_full_sepos_userland.log"
print "==> [Stage 3] Verifying DART + AES + USB + OpenSEP->24A437 SEPOS + APFS RAMDisk -> arm64e EL0 launchd/restored_external..."
s3_t0=$SECONDS
run_stage "$s3_log" "t8110,avp-rom=$openavb_opt,sep-rom=$opensep_opt,sepfw=$sepfw_opt,fw-dir=$fw_raw_opt,ramdisk=$ramdisk_opt,exit-on-milestone=waiting for host to trigger start of restore"
assert_no_panic "$s3_log"
assert_log_contains "$s3_log" "_smcInitKeyTableCache: Number of keys on this target: 79"
assert_log_contains "$s3_log" "ApplePMGR: Started AppleT8110PMGR"
assert_log_contains "$s3_log" "AppleS8000AESAccelerator"
assert_log_contains "$s3_log" "OpenSEP entered live 24A437 SEPOS runtime at pc=0x34000"
assert_log_contains "$s3_log" "SEP accepted IMG4"
assert_log_contains "$s3_log" "BSD root: md0"
assert_log_contains "$s3_log" "md0s1 mount-complete volume ramdisk"
assert_log_contains "$s3_log" "hello, launchd"
assert_log_contains "$s3_log" "Successfully spawned driverkitd"
assert_log_contains "$s3_log" "Successfully spawned restored_external"
assert_log_contains "$s3_log" "enabling USB finished: success (0)"
assert_log_contains "$s3_log" "waiting for host to trigger start of restore"
assert_log_contains "$s3_log" "in_sepos=1"
print "    [PASS] Stage 3 full SEPOS + arm64e EL0 userland verified in $((SECONDS - s3_t0))s ($s3_log)."

print ""
print "ALL T8110 (iPhone 13 mini / iOS 27.0 24A437) STAGES 1-3 PASSED (exit 0)."
