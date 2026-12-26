#!/bin/zsh
# Overlay T8110QEMU on a private copy of QEMUAppleSilicon, build qemu-system-aarch64,
# and sign with only the public com.apple.security.hypervisor entitlement (Full SIP).
set -euo pipefail

script_dir="${0:a:h}"
t8110_root="${script_dir:h}"
repo_root="${t8110_root:h}"

checkout="${QEMU_SRC_DIR:-/tmp/t8110-QEMUAppleSilicon}"
output="${QEMU_BUILD_DIR:-/tmp/t8110-qemu-build}"
ccache_dir="${CCACHE_DIR:-/tmp/ccache}"

if [[ ! -x "$checkout/configure" ]]; then
    print -u2 "Missing QEMU source checkout at $checkout"
    exit 1
fi
checkout="${checkout:A}"
output="${output:A}"
ccache_dir="${ccache_dir:A}"
if [[ "$output/" == "$checkout/"* || "$checkout/" == "$output/"* ]]; then
    print -u2 "QEMU_BUILD_DIR and QEMU_SRC_DIR must be separate directories"
    exit 1
fi

# Keep populated submodules and local dependencies, but no links back to Git
# worktrees. A fresh build tree prevents Ninja reusing a previous source path.
mkdir -p "$output"
stage="$(mktemp -d "$output/.t8110.XXXXXX")"
trap 'rm -rf "$stage"' EXIT
qemu_src="$stage/source"
qemu_build="$stage/build"
/usr/bin/rsync -a --safe-links --exclude=.git --exclude=/build/ "$checkout/" "$qemu_src/"

# 1. Overlay tracked headers, accel/ohv, and hw/arm/apple-silicon/t8110* files
mkdir -p "$qemu_src/include/system" \
         "$qemu_src/include/hw/arm/apple-silicon" \
         "$qemu_src/accel/ohv" \
         "$qemu_src/hw/arm/apple-silicon"

cp -f "$t8110_root/include/system/"*.h "$qemu_src/include/system/"
cp -f "$t8110_root/include/hw/arm/apple-silicon/"*.h "$qemu_src/include/hw/arm/apple-silicon/"
cp -f "$t8110_root/accel/ohv/"* "$qemu_src/accel/ohv/"
cp -f "$t8110_root/hw/arm/apple-silicon/"*.c "$qemu_src/hw/arm/apple-silicon/"
if [[ -d "$t8110_root/hw/intc" ]]; then
    cp -f "$t8110_root/hw/intc/"* "$qemu_src/hw/intc/"
fi
if [[ -d "$t8110_root/include/hw/intc" ]]; then
    cp -f "$t8110_root/include/hw/intc/"* "$qemu_src/include/hw/intc/"
fi
if [[ -f "$t8110_root/hw/misc/apple-silicon/a7iop/mailbox/regs-v4.c" ]]; then
    cp -f "$t8110_root/hw/misc/apple-silicon/a7iop/mailbox/regs-v4.c" \
          "$qemu_src/hw/misc/apple-silicon/a7iop/mailbox/regs-v4.c"
fi
if [[ -f "$t8110_root/hw/i2c/apple_i2c.c" ]]; then
    cp -f "$t8110_root/hw/i2c/apple_i2c.c" \
          "$qemu_src/hw/i2c/apple_i2c.c"
fi

# 2. Idempotent QEMU build-tree wiring (pure sed/grep, zero Python)
if ! grep -q "subdir('ohv')" "$qemu_src/accel/meson.build"; then
    /usr/bin/sed -i '' "s/subdir('hvf')/subdir('hvf')\\
  subdir('ohv')/" "$qemu_src/accel/meson.build"
fi

if ! grep -q "'t8110.c'" "$qemu_src/hw/arm/apple-silicon/meson.build"; then
    /usr/bin/sed -i '' "s/'t8030.c',/'t8030.c',\\
    't8110.c',/" "$qemu_src/hw/arm/apple-silicon/meson.build"
fi

if ! grep -q "'t8110_boot.c'" "$qemu_src/hw/arm/apple-silicon/meson.build"; then
    /usr/bin/sed -i '' "s/'t8110.c',/'t8110.c',\\
    't8110_boot.c',/" "$qemu_src/hw/arm/apple-silicon/meson.build"
fi

if ! grep -q "'apple_aic2.c'" "$qemu_src/hw/intc/meson.build"; then
    /usr/bin/sed -i '' "s/'apple_aic.c'/'apple_aic.c', 'apple_aic2.c'/" "$qemu_src/hw/intc/meson.build"
fi

if grep -q "depends on TCG && ARM && AARCH64" "$qemu_src/hw/arm/Kconfig"; then
    /usr/bin/sed -i '' "s/depends on TCG && ARM && AARCH64/depends on (TCG || HVF) \&\& ARM \&\& AARCH64/" "$qemu_src/hw/arm/Kconfig"
fi

if grep -q "PGNewDeviceWithDescriptor(desc)" "$qemu_src/hw/display/apple-gfx.m"; then
    /usr/bin/sed -i '' "s/PGNewDeviceWithDescriptor(desc)/PGCreateDeviceWithDescriptor(desc)/" "$qemu_src/hw/display/apple-gfx.m"
fi

# Wire ohv_enabled() into include/system/hvf.h & target/arm/{cpu.c,cpu64.c} cleanly
if ! grep -q 'system/ohv.h' "$qemu_src/include/system/hvf.h"; then
    /usr/bin/sed -i '' 's|#include "qemu/accel.h"|#include "qemu/accel.h"\
#include "system/ohv.h"|' "$qemu_src/include/system/hvf.h"
fi

if ! grep -q 'ohv_enabled()' "$qemu_src/target/arm/cpu.c"; then
    /usr/bin/sed -i '' 's|hvf_enabled()|(hvf_enabled() \|\| ohv_enabled())|g' "$qemu_src/target/arm/cpu.c"
    /usr/bin/sed -i '' 's|hvf_enabled()|(hvf_enabled() \|\| ohv_enabled())|g' "$qemu_src/target/arm/cpu64.c"
    /usr/bin/sed -i '' 's|!hvf_enabled()|!(hvf_enabled() \|\| ohv_enabled())|g' "$qemu_src/target/arm/hvf/hvf.c"
fi

# 3. Configure and build in the private directory
mkdir -p "$qemu_build" "$ccache_dir"
export PATH="/opt/homebrew/bin:/opt/homebrew/opt/libtool/libexec/gnubin:$PATH"
export PKG_CONFIG_PATH="/opt/homebrew/lib/pkgconfig:/opt/homebrew/share/pkgconfig"
export LIBTOOL="/opt/homebrew/bin/glibtool"
export CCACHE_DIR="$ccache_dir"

cd "$qemu_build"
"$qemu_src/configure" \
    --target-list=aarch64-softmmu \
    --disable-guest-agent \
    --enable-slirp \
    --enable-lzfse \
    --enable-nettle \
    --enable-gnutls \
    --enable-zstd \
    --enable-cocoa \
    --disable-sdl \
    --disable-gtk \
    --disable-werror \
    --extra-cflags="-I/opt/homebrew/include -mmacosx-version-min=15.2" \
    --extra-ldflags="-L/opt/homebrew/lib -mmacosx-version-min=15.2"

/opt/homebrew/bin/ninja -C "$qemu_build" qemu-system-aarch64

# 4. Build standalone t8110-sep-worker (clean Hypervisor.framework process for OpenSEP + SEPOS t8110)
/usr/bin/clang -O2 -Wall -Wextra -mmacosx-version-min=15.2 \
    -I"$t8110_root/include" \
    -framework Hypervisor \
    "$t8110_root/accel/ohv/t8110_sep_worker.c" \
    -o "$qemu_build/t8110-sep-worker"

# 5. Strip resource-fork xattrs & ad-hoc sign with ONLY public com.apple.security.hypervisor entitlement (Full SIP)
/usr/bin/xattr -cr "$qemu_build/qemu-system-aarch64" "$qemu_build/t8110-sep-worker"
/usr/bin/codesign -s - --entitlements "$repo_root/VPhoneHypervisor/entitlements.plist" -f "$qemu_build/qemu-system-aarch64"
/usr/bin/codesign -s - --entitlements "$repo_root/VPhoneHypervisor/entitlements.plist" -f "$qemu_build/t8110-sep-worker"
cd "$output"
for bin in qemu-system-aarch64 t8110-sep-worker; do
    /bin/mv -fh "$qemu_build/$bin" "$output/$bin"
done
print "Built and signed: $output/qemu-system-aarch64 and $output/t8110-sep-worker"
