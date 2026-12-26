# T8110QEMU (`-accel ohv -M t8110`)

Hardware-accelerated Apple **T8110** (`A15 Bionic` — `iPhone 13 mini` / `D16AP` / `iPhone14,4`) SoC machine and **Open Hypervisor (`-accel ohv`)** accelerator overlay for `QEMUAppleSilicon`, running iOS 27.0 (`24A437`) on physical Apple Silicon Macs with **SIP fully enabled** and **only** the public `com.apple.security.hypervisor` entitlement.

> **Scope:** Covers **Stages 1, 2, and 3** (`OpenAVB` + `OpenSEP` -> `sptm.t8110.release` + `txm.iphoneos.release` + `kernelcache.release.iphone14` -> `AppleT8110DART` + `AppleS8000AES` + `TYPE_APPLE_TYPEC` USB + live `24A437` `SEPOS` + APFS `ramdisk.dmg` -> `arm64e` `EL0` `/sbin/launchd` & `restored_external`). **Stage 4 (`agx` G14P GPU paravirtualization / shader lifting)** is intentionally left out of scope (`nodcp=1`, `/arm-io/sgx` and `/arm-io/dcp` pruned).

## Directory Layout

- `include/system/ohv.h` — Public `accel/ohv` accelerator interface and direct-boot image descriptor (`OHVBootImages`).
- `include/system/ohv_sep_t8110.h` — Shared-memory IPC contract between AP QEMU (`-M t8110`) and the standalone `t8110-sep-worker` `Hypervisor.framework` process.
- `include/hw/arm/apple-silicon/t8110.h` — 40-bit T8110 physical address map constants (`0x0010_0000` OpenAVB aperture, `0x2_0000_0000` `/arm-io` MMIO, `0x8_0000_0000` DRAM, `0x9_0000_0000` Shadow TTBR arena).
- `include/hw/arm/apple-silicon/t8110_boot.h` — CTRR-A direct SPTM + TXM + XNU loader configuration.
- `include/hw/intc/apple_aic2.h` — `AppleInterruptControllerV2` (`aic,2`) header.
- `accel/ohv/`
  - `ohv-all.c`, `meson.build` — QEMU `-accel ohv` registration wrapping Apple's public `Hypervisor.framework` with 40-bit IPA space (`hv_vm_config_set_ipa_size(cfg, 40)`).
  - `ohv-sptm.c` — Guest-EL1 GXF (`GL1`/`GL0`) static binary translator (`genter`/`gexit`/`msr` -> `HVC #imm16`), Apple implementation-defined sysreg state (`SPRR`, `GXF`, `APRR`, `CTRR`, Fast IPI), demand-synced `Shadow TTBR1_EL1`, and dynamic `T0SZ`/sub-page-aligned (`0x800`-byte) `Shadow TTBR0_EL1` with `hv_vcpu_invalidate_tlb`.
  - `ohv_sep_t8110.c`, `t8110_sep_worker.c` — Dual-VM `OpenSEP` (`PLATFORM=t8110`) -> live `24A437` `SEPOS` (`0x3_4000_0000`) co-processor bridge over `posix_spawn` shared anonymous file descriptors.
- `hw/arm/apple-silicon/`
  - `t8110.c` — `t8110` (`D16AP`) machine wiring 40-bit RAM/MMIO, `OpenAVB`, `OpenSEP`/`SEPOS` (`AppleASCWrapV4SEP`), `AICv2`, 26 `AppleT8110PMGR` clusters, `AMCC`, `SARTv3`, 4x Gen2 `AppleSPMI` + PMU, `AppleSMC` (`APPLE_A7IOP_V4`), `AppleWDT`, 4x `AppleGPIO`, 9x `AppleS5L8940XI2C`, 3x `AppleT8110DART` (`dart-sep`, `dart-sio`, `dart-usb`), `AppleS8000AES`, `TYPE_APPLE_TYPEC` USB (`DWC3`/`DWC2`), and `uart0` (`AICv2` IRQ 639).
  - `t8110_boot.c` — Strict zero-gap CTRR-A physical region packer (`TXM -> TrustCache -> BootKC -> DeviceTree -> SPTM -> post-CTRR RW/LE -> RAMDisk -> SEPFW -> BootArgs`), Apple DeviceTree builder, and `OpenAVB` `0x0017_0000` `sptm_handoff` setup.
- `hw/intc/apple_aic2.c` — `AppleInterruptControllerV2` (`aic,2` @ `0x2_3b0c_0000`, `IACK` @ `+0xc000`, `aic-timebase` @ `0x2_3b0d_c000`).
- `hw/i2c/apple_i2c.c` — `AppleS5L8940XI2C` controller with `kSMSTAxen | kSMSTAmtn` NAK completion so probing absent audio amplifiers completes without 2s I2C timeouts.
- `hw/misc/apple-silicon/a7iop/mailbox/regs-v4.c` — `APPLE_A7IOP_V4` mailbox register interface reporting `iop-version = 1` (`+0x004c`) required by `RTBuddyV2` / `AppleASCWrapV4`.
- `Scripts/build-opensep-t8110.zsh` — Builds `OpenSEP.bin` (`PLATFORM=t8110`) from the pinned OpenSEP commit (`bcb8aad`) with Homebrew LLVM/LLD.
- `Scripts/sync-and-build-qemu.zsh` — Syncs `T8110QEMU` into a `QEMUAppleSilicon` checkout, compiles `qemu-system-aarch64` and `t8110-sep-worker`, and ad-hoc signs both with `VPhoneHypervisor/entitlements.plist` (`com.apple.security.hypervisor` only).
- `Scripts/verify-stages.zsh` — End-to-end automated verification script for Entitlement Gate, Stage 1A (DFU), Stage 1B (HUFA LLB handoff), Stage 2 (SPTM/TXM/XNU IOKit), and Stage 3 (SEPOS + AES + USB + RAMDisk + `arm64e` `EL0` `launchd`/`restored_external`).

## Scope and prerequisites

This is a standalone experiment. It does not change the VPhone bundle, the
default hypervisor or the public CLI. Use `-m 4G -smp 1` for the recorded
stage checks. The machine rejects RAM above 4 GiB because the shadow arena
starts immediately after that range.

- Set `QEMU_SRC_DIR` to a prepared QEMUAppleSilicon checkout with its
  submodules and local dependencies populated. The default is
  `/tmp/t8110-QEMUAppleSilicon`. The original experiment did not record its
  QEMU revision. Record the checkout revision when reporting a result.
- Set `QEMU_BUILD_DIR` to a separate directory outside that source tree
  (default `/tmp/t8110-qemu-build`). Each build stages a private copy, excluding
  Git metadata, the root build directory and external symlinks. The script
  applies the overlay there and publishes the two signed executables.
- Use the OpenSEP revision noted above in `OPENSEP_SRC_DIR`
  (default `/tmp/t8110-OpenSEP`). The build script runs `make clean` there.
  If the output location changes, set `OPENSEP_BIN` for verification.
- Supply the extracted 24A437 inputs under `T8110_FW_ROOT` (default
  `/tmp/t8110-fw-24A437`). See the file checks and path overrides in
  [verify-stages.zsh](Scripts/verify-stages.zsh).

## Build & Verify

```zsh
# Run the host regression tests without a QEMU checkout or guest firmware.
zsh T8110QEMU/Tests/run.zsh

# 0. Build OpenSEP.bin for PLATFORM=t8110 (if not already built)
zsh T8110QEMU/Scripts/build-opensep-t8110.zsh

# 1. Stage the overlay, build both executables and sign them.
zsh T8110QEMU/Scripts/sync-and-build-qemu.zsh

# 2. Run automated Stages 1A, 1B, 2, and 3 verification against iOS 27.0 (24A437) iPhone14,4 firmware
zsh T8110QEMU/Scripts/verify-stages.zsh
```

Gate 0 verifies both signatures and requires the sole entitlement
`com.apple.security.hypervisor` to have the Boolean value `true`. It selects
the verified worker for the run. Host SIP status is outside this check.
On hosts with `/usr/bin/timeout`, each stage has a 300-second limit, adjustable
with `T8110_STAGE_TIMEOUT`. Other hosts print a warning and run without a deadline.

See [t8110_qemu_ohv_bringup.md](../Research/Host/t8110_qemu_ohv_bringup.md)
for the design, failure handling and scope of the stage results.
