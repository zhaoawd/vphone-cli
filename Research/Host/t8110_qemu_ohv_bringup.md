# T8110 (`iPhone14,4` / `D16AP`) iOS 27.0 (`24A437`) Bring-Up on `QEMU + OHV`

Architecture, hardware register contracts, SPTM/GXF translation, sub-page-aligned userland shadow page tables, and dual-VM `OpenSEP -> SEPOS` (`0x3_4000_0000`) co-processor design for booting production **A15 Bionic (`t8110` / `iPhone 13 mini` / `D16AP`) iOS 27.0 (`24A437`)** firmware on Apple Silicon Macs with **SIP fully enabled**.

All host code lives under `T8110QEMU/` and runs exclusively on Apple's public `Hypervisor.framework` (`com.apple.security.hypervisor` entitlement only; zero private entitlements, zero Python). **Stage 4 (`agx` G14P GPU shader lifting / Metal display pipeline)** is intentionally deferred (`nodcp=1`, `/arm-io/sgx` and `/arm-io/dcp` pruned).

---

## 1. Threat / Security Boundary & Process Topology

Apple's public `Hypervisor.framework` enforces two hard host constraints when SIP is enabled:

1. **One `hv_vm_create()` per host process**, with no public nested-EL2 or GXF (`genter`/`gexit`/`SPRR`) enablement bits exposed to unprivileged callers.
2. **40-bit Guest Physical Address (IPA) space** (`hv_vm_config_set_ipa_size(cfg, 40)`), required because `t8110` places MMIO at `0x2_0000_0000..0x2_7fff_ffff`, SEPOS runtime RAM at `0x3_4000_0000`, PCIe PMGR at `0x6_0c00_0000`, and main DRAM at `0x8_0000_0000`.

To run both the AP (`OpenAVB -> SPTM -> TXM -> XNU -> arm64e EL0`) and the SEP (`OpenSEP -> 24A437 SEPOS`) concurrently under Full SIP without private entitlements, `T8110QEMU` splits execution across two `com.apple.security.hypervisor`-signed processes sharing memory via unlinked anonymous `/tmp` file descriptors (`ohv_create_shared_anon_fd`):

| Process | Role | Shared Memory Windows | Hardware Bridges |
| --- | --- | --- | --- |
| `qemu-system-aarch64 -accel ohv -M t8110` | AP vCPU(s) + SoC device tree + DART IOMMU + USB/AES/SMC/SPMI | `0x8_0000_0000` (4 GiB AP DRAM, `fd 5`), `0x7000_0000` (32 MiB Work RAM, `fd 6`), `OHVSEPSharedState` (`fd 3`) | `0x3025_0000` early AKF Mailbox, `0x2_5e40_0000` `AppleASCWrapV4SEP`, `0x2_5d2c_0000` `dart-sep`, `0x2_3d2e_4804` SIDP warm-boot word |
| `t8110-sep-worker <OpenSEP.bin>` | Dedicated 64-bit SEP `hv_vcpu_t` running `OpenSEP` (`PLATFORM=t8110`) and decrypted `24A437` `SEPOS` | Maps AP DRAM (`0x8_0000_0000`), Work RAM (`0x7000_0000`), and 128 MiB TZ0/SEPOS RAM aliased at both `0x0600_0000` and `0x3_4000_0000` (`fd 4`) | `0x3025_0000` SEPROM AKF Mailbox, `0x2_5c20_4100` / `0x2_5e40_4100` V4 IOP Mailbox + KIC timer, live `dart-sep` Stream 0 page-table walker |

---

## 2. 40-Bit T8110 Physical Memory Map

| GPA Range | Size | Backing / Function |
| --- | --- | --- |
| `0x0000_0010_0000 .. 0x0000_001f_ffff` | 1 MiB | `OpenAVB.bin` (`0x10_0000` cold reset, `0x16_0000` scratch, `0x17_0000` `.handoff` `sptm_handoff`, `0x1c_0000` stack) |
| `0x0000_0040_0000 .. 0x0000_0040_3fff` | 16 KiB | AVP Platform Identity (`chip-id = 0x8110`, `board-id = 0x08` `D16AP`, `chip-rev = 0x11`, ECID) |
| `0x0000_0060_0000 .. 0x0000_0060_3fff` | 16 KiB | Hardware entropy window |
| `0x0000_2001_0000 .. 0x0000_2001_0fff` | 4 KiB | OpenAVB early debug UART |
| `0x0000_3000_0000 .. 0x0000_3010_3fff` | 3 x 16 KiB | SimpleVirtio Root Block (`0x3000_0000`), Utility HUFA Block (`0x3001_0000`), SimpleVirtio DFU USB (`0x3010_0000`) |
| `0x0000_3025_0000 .. 0x0000_3025_3fff` | 16 KiB | Early AKF AP<->SEP Boot Mailbox |
| `0x0000_7000_0000 .. 0x0000_71ff_ffff` | 32 MiB | Shared Work RAM (OpenAVB DFU / LLB handoff arena) |
| `0x0001_fc05_0000 .. 0x0001_fc44_ffff` | 4 MiB | T8110 SRAM |
| `0x0002_0000_0000 .. 0x0002_000f_ffff` | 1 MiB | `AMCC` (4 planes x `0x40000` stride, `CTRR-A` lock registers `+0x680..0x68c`, cache status `+0x1c00`) |
| `0x0002_3500_4000 .. 0x0002_3500_ffff` | 48 KiB | `dart-sio` (`0x2_3500_4000`) + `AppleS8000AES` (`0x2_3500_c000`, `dart-sio` SID 1, IRQ 659) |
| `0x0002_3520_0000 .. 0x0002_3520_3fff` | 16 KiB | Samsung S5L `uart0` (`/dev/console`, `UTRSTAT_Tx_THRESH` IRQ 639) |
| `0x0002_3b0c_0000 .. 0x0002_3b0d_ffff` | 128 KiB | `AppleInterruptControllerV2` (`aic,2`, `aic-iack-offset = 0xc000`, `aic-timebase` @ `0x2_3b0d_c000`) |
| `0x0002_3b70_0000 .. 0x0006_0cff_ffff` | 26 windows | `AppleT8110PMGR` main/mini/CPU/PCIe power & clock clusters + `SIDP` (`0x2_3d2e_0000`) + `SARTv3` (`0x2_7bc5_0000`) |
| `0x0002_3d71_4000 .. 0x0002_4a8d_7fff` | 4 buses | Gen2 `AppleSPMI` (`nub-spmi0/1`, `aop-spmi0/1`, bank-8 `0x100` status) + `AppleDialogSPMIPMU` + RTC |
| `0x0002_3e40_0000 .. 0x0002_3e83_ffff` | IOP + SRAM | `AppleSMC` (`APPLE_A7IOP_V4`, `iop-version = 1`, 79 target SMC keys) |
| `0x0002_5d2c_0000 .. 0x0002_5e46_bfff` | DART + IOP | `dart-sep` (`0x2_5d2c_0000`) + `AppleASCWrapV4SEP` (`0x2_5e40_0000`) |
| `0x0002_6100_0000 .. 0x0002_611f_ffff` | USB DRD | `AppleT8101TypeCPhy` (`0x2_6100_0000`) + `DWC3`/`DWC2` (`0x2_6101_0000`) + `dart-usb` (`0x2_6103_0000`, SID 3 & 0) |
| `0x0008_0000_0000 .. 0x0008_ffff_ffff` | 4 GiB | Main AP DRAM (CTRR-A lock group at `0x8_0000_4000`, 32 MiB framebuffer carveout at top) |
| `0x0009_0000_0000 .. 0x0009_1fff_ffff` | 512 MiB | `Shadow TTBR0_EL1` & `Shadow TTBR1_EL1` page-table arena (`0x4000` x 16 KiB shadow frames) |

---

## 3. CTRR-A Zero-Gap Layout & `OpenAVB` `0x0017_0000` Handoff

`sptm.t8110.release` (`validate_region_order` @ `0xfffffff0270b269c`) validates that every physical 16 KiB page in `[physBase + 0x4000, topOfKernelData)` is accounted for in `/chosen/memory-map` and that the CTRR-A read-only/executable lock group has **zero physical gaps** in exact order:

```text
TXM-ro -> TXM-rx -> TXM-bx -> TrustCache -> BootKC-rx -> BootKC-bx ->
BootKC-ro -> BootKC-rs -> DeviceTree (0x60000 B) -> SPTM-ro -> SPTM-rx -> SPTM-rw
```

followed contiguously by:

```text
SPTM-le -> TXM-rw -> TXM-le -> BootKC-rw -> BootKC-le -> [RAMDisk] -> [SEPFW] -> BootArgs -> topOfKernelData
```

Note that `BootKC-rx` and `BootKC-bx` physically precede `BootKC-ro` and `BootKC-rs` (`__DATA_SPTM`), unlike Mach-O segment file order.

At reset, AP vCPU 0 enters `OpenAVB.bin`'s `.handoff` entry (`0x0017_0000`) with `X0 = boot_args_pa` and `X30 = sptm_entry_pa`. `OpenAVB` inspects the D16AP DeviceTree, injects `t8110` voltage/performance tables and kernel/SPTM handoff fixups, and branches into `sptm.t8110.release`.

---

## 4. Guest-EL1 GXF Translation & Sub-Page-Aligned `Shadow TTBR0/TTBR1`

Because `Hypervisor.framework` exposes standard ARMv8 EL1/EL0 without Apple GXF or SPRR hardware registers, `ohv-sptm.c` implements a static + trap-assisted hypervisor layer:

1. **Static Binary Translation (`ohv_sptm_translate_boot_images`)**:
   - At the first entry into `sptm_entry_pa`, `ohv-sptm.c` scans `SPTM-rx` (1381 sites), `TXM-rx` (23 sites), `BootKC-rx` (1137 sites), and `BootKC-bx` (5 sites), rewriting `genter`, `gexit`, `nop`-padded PAC/GXF sequences, and Apple implementation-defined `MRS`/`MSR` instructions (`op0 == 3`, `crn in {11, 15}`) into `HVC #imm16` hypercalls indexed into an in-host patch table.
   - Locates XNU's `arm64e` `EL0` synchronous exception vector (`el0_ec0_hook`) so `EC == 0` traps from userland instructions (such as `MRS S3_6_c15_c1_5` SPRR user-permission reads) are handled transparently in OHV before guest vector entry.
2. **Guarded Mode (`in_gl == true`) & CTRR Stash**:
   - Tracks `GL1`/`GL0` state (`VBAR_GL1`, `SP_GL1`, `ELR_GL1`, `SPSR_GL1`, `ESR_GL1`, `FAR_GL1`, `ASPSR_GL1`, `TPIDR_GL1`) across nested `genter` / `gexit` transitions (`SPTM <-> TXM <-> XNU`).
   - Returns `[txm_ro_pa, sptm_rx_end - 0x1000]` for unguarded XNU reads of `CTRR_A_LWR_EL1` (`S3_4_c15_c2_3`) and `CTRR_A_UPR_EL1` (`S3_4_c15_c2_4`) so XNU `zalloc_ro_mut` / `rorgn_stash` validates `__DATA_CONST` bounds without panic.
3. **Dynamic `T0SZ`/`T1SZ` & Sub-Page-Aligned `Shadow TTBR0_EL1` (`0x800`-Byte Root Tables)**:
   - SPTM and XNU encode page permissions via 4-bit SPRR indices (`AF`, `AP[2:1]`, `UXN/PXN`) that standard ARMv8 Stage-1 MMUs interpret as non-executable or privileged-only. `ohv-sptm.c` mirrors guest page tables into the 512 MiB shadow arena at `0x9_0000_0000`, converting SPRR nibbles into architectural ARMv8 `AP`/`UXN`/`PXN`/`AF` bits through the live `SPRR_PERM_EL1` / `SPRR_PERM_EL0` (`S3_6_c15_c1_5`) registers.
   - **Critical `t8110` difference vs 47-bit `vresearch1`**: On 4 GiB `t8110` (`iPhone14,4`), XNU runs 33-bit/36-bit userland processes (`TCR_EL1.T0SZ = 31` -> 33-bit VA, 2-level `L2 -> L3` walk with 256 root entries = `0x800` bytes) and packs up to **eight** userland root L2 tables into a single 16 KiB physical page (`0x8_1f45_4000`, `0x8_1f45_4800`, ...). `ohv-sptm.c` masks `TTBR0_EL1.BADDR` with `OHV_TTBR_PA_MASK = 0x0000ffffffffffc0ULL` (preserving bits `[13:6]`), hashes `(gpa >> 6) ^ lvl` in a 32,768-slot open-addressed table (`g_sh_hash`), and caches 16 KiB L3 snapshots (`g_sh_last_guest`) to skip unchanged userland tables in $O(1)$.
   - Demand-syncs `Shadow TTBR1_EL1` / `Shadow TTBR0_EL1` on Stage-1 translation/permission faults inside GL1 (handling SPTM's temporary MMIO apertures mapped without explicit `TLBI`), and invalidates vCPU TLBs via `hv_vcpu_invalidate_tlb`.

---

## 5. `OpenSEP (PLATFORM=t8110)` -> Live `24A437` `SEPOS` Handoff

Booting unmodified `24A437` `sep-firmware.d16.RELEASE.im4p` (`SEPI`) from `OpenSEP` (`PLATFORM=t8110`) into live `SEPOS` during direct kernel + RAMDisk boot required resolving five protocol contracts discovered in `24A437` `AppleSEPManager` / `AppleSEPBooter` and `OpenSEP`:

1. **`sepfw-loaded` on `/arm-io/sep/iop-sep-nub`**:
   - In `24A437`, `AppleSEPManager::start` (`foff 0x2173e24`) gates `AppleSEPFirmware::fromPreload` (`/chosen/memory-map/SEPFW`) on `provider->getProperty("sepfw-loaded", gIODTPlane)`. When present, `AppleSEPManager::setPowerState(0 -> 2)` (`foff 0x2178d60`) automatically invokes `AppleSEPManager::_bootSEP`.
   - On Restore RAMDisk boots (`ramdisk_alloc > 0`), `has-art` and `ap-manifest` on `iop-sep-nub` are omitted because effaceable ART storage is absent prior to restore.
2. **Phase-1 TZ0 Sizing (`0x11` = `0x8000` KiB) Without Advancing Past Phase 1**:
   - `OpenSEP`'s `sep_runtime_region_table_initialize(region_size_kib)` enforces `0 < region_size_kib <= 0x8000` (32 MiB) while separately reporting `runtime_region_length = 0x8000000` (128 MiB) in the `t8110` SEPOS handoff struct.
   - `XNU`'s `AppleSEPBooter::bootSEP` requires `SEP status == 1` at entry ("status check 1") so it can drive opcode `0x05` (`BootTz0` -> Phase 2) and "status check 2" (`SEP status == 2`) itself. `ohv_sep_t8110_preboot_phase1` therefore executes iBoot's Phase-1 TZ0 sizing (`0x01`, `0x02`, `0x03`, `0x04` x 5, `0x11` = `0x8000`), stops before `0x05`, and re-queues the Phase-1 announce (`0x1_00d2_00ff`).
3. **Real-Time `SEP -> AP` V4 Mailbox Wakeup & iOS 27 `_captureiBICKCV` (`0x1e`)**:
   - Before `BootTz0`, iOS 27 `AppleSEPBooter::_captureiBICKCV()` sends SEPROM opcode `0x1e`. `OpenSEP` replies with `0xc7` (unsupported opcode, payload `0x1e`), which `AppleSEPBooter::_bootAction` gracefully accepts (`Platform doesn't support SEPROM iBIC retrieval`).
   - `ap_update_irqs` in `ohv_sep_t8110.c` triggers `AppleASCWrapV4SEP` RX bottom-halves whenever `mbox[0].count > 0`, independent of legacy `0x3025_0018` `irq_en` bits (which XNU never sets because XNU uses V4 `0x2_5e40_4100` interrupt masks).
4. **iOS 27 `PUBLISH_SHARED_REGION` (`0x06`) Slot-ID High Nibble**:
   - iOS 27 `AppleSEPBooter::bootSEP` packs `(slot_id << 4) | mode` (`0x20` for default slot 2, `SEPI` mode 0) into byte 3 (`argument`) of opcode `0x06`, whereas `OpenSEP` (`protocol.c:231`) halts if `argument > 1`. `ohv_sep_t8110_ap_send_msg` strips the slot nibble (`lo &= ~(0xf0ULL << 24)`) while `!in_sepos`.
5. **`dart-sep` Stream 0 Walk, `Rave_24A437` Decryption, & `0x3_4000_0000` Entry**:
   - `OpenSEP` reads `dart-sep` (`0x2_5d2c_0000`, where `t8110-sep-worker` transparently folds 3-level `TCR[3]` L0 tables into 2-level `L1 -> L2` TTBRs), translates the `SEPFW` DVA into shared AP DRAM (`0x8_12a1_c000`), trial-decrypts `24A437` `sepfw.im4p` using its built-in public `Rave_24A437_(iPhone14,4)` key, builds `WXN`-split `TTBR0`/`TTBR1` tables, sends `0x6a` (`SEP accepted IMG4`), sets `S3_7_c15_c2_0 = handoff_pa | 1`, and enters live `24A437` `SEPOS` at `0x3_4000_0000` (`in_sepos = 1`).

---

## 6. Design review and failure handling

The two-process design fits this experiment. Each process owns one VM and
its vCPU execution. The AP owns device dispatch and the lifetime of the
SEP worker. A failure of either process invalidates the shared device state,
so the surviving process stops. An independent worker restart would require
restoring both VMs and both mailbox queues to a common point.

- **Execution.** The vCPU loop releases the Big QEMU Lock (BQL) around
  `hv_vcpu_run` and reacquires it before dispatching PSCI. Power operations
  run under the caller's lock. The SEP event thread schedules a QEMU bottom half
  for device work. It can report a disconnect without taking the mailbox
  mutex, even if the worker exited while holding it.
- **Startup and exit.** The worker checks all requested memory mappings
  before reporting success. The AP stops on a failed startup or unexpected
  pipe closure and reaps the child during teardown. The worker also watches
  the AP pipe for EOF while its vCPU is running. During orderly teardown the
  AP sets `quit`, wakes the worker and keeps its writer open until it reaps
  the worker.
- **Mailbox capacity.** The shared FIFO carries 128 messages per direction.
  Pipes signal state changes. A full FIFO leaves the A7IOP message with
  the AP until the next dequeue notification. The early AKF interface can
  retain one outstanding register write and signals full until it drains.
  A second write while still full is an error. The SEP can wait for space
  outside the shared lock. Message counters advance only on successful sends.
- **Device state.** A fixed shadow arena limits DRAM to 4 GiB. SPMI advances
  the PMU register address for each payload word. The block device reports
  I/O failure on header or data DMA errors. If it cannot read the descriptor
  or write the status byte, it requests a failed QEMU shutdown.

Run `zsh T8110QEMU/Tests/run.zsh` for the host tests. These exercise the
production callbacks with simulated QEMU and Hypervisor interfaces, real
child processes and pipes, and temporary source trees and signed executables.
The separate stage run requires a prepared external checkout and guest
firmware. Its scope ends at the restore service waiting for a host request.

## 7. Original stage measurements

The following results were recorded for the original experiment in
`7cc199c85`. Repeat `zsh T8110QEMU/Scripts/verify-stages.zsh` with the
inputs listed in the [overlay README](../../T8110QEMU/README.md) to
measure a new build. The table does not establish the results of later builds.

| Stage | Configuration | Verified Milestones | Wall Time |
| --- | --- | --- | --- |
| **Gate 0** | `codesign -d --entitlements` | Both `qemu-system-aarch64` and `t8110-sep-worker` carry **only** `com.apple.security.hypervisor` | < 1 s |
| **Stage 1A** | `OpenAVB.bin` + `OpenSEP.bin` (`t8110`), `force-dfu=on` | `OpenBootROM: SEP bootstrap complete` -> `OpenBootROM: [dfu] ready for image upload` (`exit 0`) | ~1 s |
| **Stage 1B** | `OpenAVB.bin` + `OpenSEP.bin` (`t8110`) + HUFA `LLB.d16.RELEASE.im4p` | `OpenBootROM: SEP bootstrap complete` -> `OpenBootROM: [handoff] entering installed firmware` (`exit 0`) | ~1 s |
| **Stage 2** | `24A437` `sptm` + `txm` + `kernelcache.release.iphone14` + `DeviceTree.d16ap` | `[SPTM] TXM bootstrap complete.` -> `iPhone14,4` -> `AICv2`, `AppleT8110PMGR`, `AppleSMC` (79 keys), `AppleDialogSPMIPMU`, `apfs` -> `Waiting on ... IOMedia` (`exit 0`) | ~7 s |
| **Stage 3** | Stage 2 + `dart-{sep,sio,usb}` + `AppleS8000AES` + `TYPE_APPLE_TYPEC` + `OpenSEP->SEPOS` + `ramdisk.dmg` | `AppleS8000AESAccelerator` -> `OpenSEP entered live 24A437 SEPOS runtime at pc=0x340004004` (`SEP accepted IMG4`, `in_sepos=1`) -> `BSD root: md0` (`md0s1 mount-complete`) -> `arm64e` `EL0` `launchd` (PID 1), `driverkitd` (PID 4), `mount_tmpfs /mnt5`, `restored_external` (`[::]:62078`, `enabling USB finished: success (0)`, `waiting for host to trigger start of restore`, `exit 0`) | ~68 s |
