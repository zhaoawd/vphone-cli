#!/bin/zsh
# Run on macOS without a QEMU checkout or guest firmware.
set -euo pipefail

scripts="${0:a:h:h}/Scripts"
tmp="$(mktemp -d "${TMPDIR:-/tmp}/t8110-scripts.XXXXXX")"
trap 'rm -rf "$tmp"' EXIT
fail() { print -u2 -- "[FAIL] $*"; exit 1; }

# Stop at configure after checking the actual overlay and a populated dependency.
export QEMU_SRC_DIR="$tmp/external QEMU" QEMU_BUILD_DIR="$tmp/build" CCACHE_DIR="$tmp/ccache"
src="$QEMU_SRC_DIR"
mkdir -p "$src"/{accel,include/{system,hw/intc},hw/{arm/apple-silicon,intc,i2c,display,misc/apple-silicon/a7iop/mailbox},target/arm/hvf,subprojects/example}
print "subdir('hvf')" > "$src/accel/meson.build"
print "'t8030.c'," > "$src/hw/arm/apple-silicon/meson.build"
print "'apple_aic.c'" > "$src/hw/intc/meson.build"
print '#include "qemu/accel.h"' > "$src/include/system/hvf.h"
print 'depends on TCG && ARM && AARCH64' > "$src/hw/arm/Kconfig"
print 'PGNewDeviceWithDescriptor(desc)' > "$src/hw/display/apple-gfx.m"
print 'local i2c' > "$src/hw/i2c/apple_i2c.c"
print 'cached' > "$src/subprojects/example/data"
for f in target/arm/{cpu.c,cpu64.c,hvf/hvf.c}; do
    print '!hvf_enabled()' > "$src/$f"
done
cat > "$src/configure" <<'CONFIGURE'
#!/bin/zsh
set -euo pipefail
cd "${0:a:h}"
[[ "$PWD" != "${QEMU_SRC_DIR:A}" ]]
[[ "$(<subprojects/example/data)" == cached ]]
grep -q ohv_enabled target/arm/cpu.c
grep -q t8110_boot.c hw/arm/apple-silicon/meson.build
grep -q "local edit $RUN" target/arm/cpu.c
[[ "$(<hw/i2c/apple_i2c.c)" != 'local i2c' ]]
exit 42
CONFIGURE
chmod +x "$src/configure"
git -C "$src" init -q
git -C "$src" add .
mkdir -p "$QEMU_BUILD_DIR"
print 'stale build' > "$QEMU_BUILD_DIR/build.ninja"
for RUN in 1 2; do
    export RUN
    for f in target/arm/{cpu.c,cpu64.c,hvf/hvf.c}; do
        print "// local edit $RUN" >> "$src/$f"
    done
    print "local overlay $RUN" > "$src/hw/arm/apple-silicon/t8110.c"
    if (( RUN == 2 )); then
        mv "$src/hw/i2c/apple_i2c.c" "$tmp/local.c"
        ln -s "$tmp/local.c" "$src/hw/i2c/apple_i2c.c"
    fi
    cp -R "$src" "$tmp/before.$RUN"
    rc=0
    zsh "$scripts/sync-and-build-qemu.zsh" > "$tmp/sync.log" 2>&1 || rc=$?
    diff -qr "$tmp/before.$RUN" "$src" || fail "external QEMU checkout changed on run $RUN"
    [[ "$(<"$src/hw/i2c/apple_i2c.c")" == 'local i2c' ]] || fail "wrote through an external link"
    [[ "$(<"$QEMU_BUILD_DIR/build.ninja")" == 'stale build' ]] || fail "modified previous build"
    (( rc == 42 )) || { tail -20 "$tmp/sync.log"; fail "staged configure not reached on run $RUN ($rc)"; }
done
if QEMU_BUILD_DIR="$src/out" zsh "$scripts/sync-and-build-qemu.zsh" > "$tmp/sync.log" 2>&1 || [[ -e "$src/out" ]]; then
    fail "nested build directory accepted"
fi
print "External checkout isolation passed"

# Gate 0 must reject a mismatched signature before starting the test executable.
export T8110_VERIFY_LOG_DIR="$tmp/logs" T8110_FW_ROOT="$tmp/fw"
unset T8110_FW_RAW T8110_SEPFW_IM4P T8110_RAMDISK_DMG T8110_STAGE_TIMEOUT TEST_SLOW_STAGE
export OPENAVB_BIN="$tmp/OpenAVB.bin" OPENSEP_BIN="$tmp/OpenSEP.bin" T8110_LLB_IM4P="$tmp/llb"
mkdir -p "$T8110_FW_ROOT/raw"
touch "$OPENAVB_BIN" "$OPENSEP_BIN" "$T8110_LLB_IM4P" "$T8110_FW_ROOT/raw"/{sepfw.im4p,ramdisk.dmg,sptm.raw,txm.raw,kc.raw,dt.raw,trustcache.raw}
qemu="$QEMU_BUILD_DIR/qemu-system-aarch64"
worker="$QEMU_BUILD_DIR/t8110-sep-worker"
/usr/bin/clang -x c - -o "$qemu" <<'STUB'
#include <stdio.h>
#include <stdlib.h>
#include <unistd.h>
int main(void) {
    puts(getenv("T8110_SEP_WORKER"));
    if (getenv("TEST_SLOW_STAGE")) {
        fflush(stdout);
        pid_t worker = fork();
        if (worker < 0) return 1;
        if (worker > 0) fprintf(stderr, "%d\n", worker);
        sleep(6);
    }
    return 0;
}
STUB
cp "$qemu" "$worker"
export T8110_SEP_WORKER=/usr/bin/false
sign_test() {
    print -r -- "<plist version=\"1.0\"><dict><key>com.apple.security.hypervisor</key>$2</dict></plist>" > "$tmp/sign.plist"
    /usr/bin/codesign -f -s - --entitlements "$tmp/sign.plist" "$1" 2> "$tmp/sign.log" ||
        { tail -10 "$tmp/sign.log"; fail "could not sign $1"; }
}
verify_fails() {
    if zsh "$scripts/verify-stages.zsh" > "$tmp/verify.log" 2>&1; then
        fail "verification accepted a test stub"
    fi
}
sign_test "$qemu" '<true/>'
for invalid in '<true/><key>com.apple.security.app-sandbox</key><true/>' '<false/>' '<integer>1</integer>' '<string>true</string>'; do
    sign_test "$worker" "$invalid"
    verify_fails
    if grep -q 'Stage 1A' "$tmp/verify.log"; then fail "Gate 0 accepted $invalid"; fi
    grep -q 't8110-sep-worker' "$tmp/verify.log" || { tail -10 "$tmp/verify.log"; fail "missing Gate 0 diagnostic"; }
done
print "Entitlement checks passed"

sign_test "$worker" '<true/>'
verify_fails
grep -q 'Stage 1A' "$tmp/verify.log" || { tail -10 "$tmp/verify.log"; fail "valid pair rejected"; }
grep -Fxq "${worker:A}" "$T8110_VERIFY_LOG_DIR/stage1a_dfu.log" || fail "QEMU did not receive the checked SEP worker"
print "Verified SEP worker selection passed"

if [[ -x /usr/bin/timeout ]]; then
    export T8110_STAGE_TIMEOUT=1 TEST_SLOW_STAGE=1
    verify_fails
    grep -q 'timed out' "$tmp/verify.log" || fail "hung stage did not time out"
    child="$(<"$T8110_VERIFY_LOG_DIR/stage1a_dfu.err.log")"
    [[ "$child" == <1-> ]] || fail "child PID missing from log"
    if kill -0 "$child" 2>/dev/null; then fail "child $child survived timeout"; fi
    print "Stage timeout and subprocess cleanup passed"
fi
