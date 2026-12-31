# H32 · D16AP disk boot and native launchd

Branch `gemini/t8110-gfx-agx-h32` starts at H31 `8e8c76e2b`. This is the
standalone Hypervisor.framework research target. The tests boot six cores,
the D16AP 24A437 BootKC, SPTM and TXM, with the G14P and DCP workers enabled.
The experiment changes device and CPU emulation. It does not modify guest
executables, add code hashes, install a synthetic init or start a RAMDisk.

## Reproduction

From the H32 worktree, point `inputs` at the prepared local directory.
The example assumes the worktree lives under `.build/t8110-agx-gl1/tree`.

```zsh
set -euo pipefail
inputs="${PWD:h:h}/t8110-inputs/24A437__iPhone14,4"
out="${PWD:h}/h32/reproduce"
make -C VPhoneHypervisor OUT="$out" T8110_INPUTS="$inputs" test-t8110-rootfs-map
T8110_H32_DUMP_UART=1 T8110_TRACE_EL0=1 make -C VPhoneHypervisor \
    OUT="$out" T8110_INPUTS="$inputs" T8110_BOOT_ARGS=--only-3g test-t8110-hv-boot
```

The direct CLI equivalent uses the same disk policy.

```zsh
"$out/vphone-hv" --board t8110 --t8110-direct-boot --t8110-rootfs \
    --fw-dir "$inputs" --headless --wd 300
```

Rootfs mode opens a temporary writable clone beside the source image and
unlinks the temporary path once ANS2 has opened it. The parent directory must
be writable. An explicit `--disk` selects another local source. The original
T8110 `--disk` mode without `--t8110-rootfs` still opens the file for writing.
The embedded session sets `t8110_direct_boot` and `t8110_rootfs`. Defaults
are six cores and 1152 MiB including 192 MiB for shadow translation tables.

## Storage and boot inputs

| Measurement | Result |
| --- | --- |
| GPT image | 34,359,783,424 bytes, 4096-byte logical blocks, partition 1 at LBAs 6 through 8,388,613 |
| APFS container | 8,388,608 blocks, 32 GiB, checkpoint 510 |
| Volumes | Rave24A437.D16OS, Data, xART, Hardware, Preboot, VM, Update, Baseband |
| SSV | 208-byte v2 blob. The first digest matches the System root tree block and the snapshot name |
| Combined TrustCache | 94,128 bytes, 3,921 distinct v2 records. The records equal the union of the static and two Cryptex caches in the firmware |
| Cryptex TrustCache | 3,960 bytes, all 164 records included in the combined cache |

The disk's System root digest is
`1887d42dbe08d30342d73d4e02dd90dcbb8d752ad192c3c37ffd6a4bec75518e`.
The supplied `root_hash.raw` differs from the IPSW SystemVolume payload.
The evidence establishes validation against the supplied disk's root hash.
It does not establish that the prepared disk matches the original IPSW.

Test 3G compares the serialized TrustCache bytes and the range in
`/chosen/memory-map/TrustCache` after staging. The host places the SSV blob
and snapshot name in `/chosen/system-volume-auth-blob` and
`/chosen/root-snapshot-name`. No RAMDisk range is present. The default
arguments are `rd=disk0s1 serial=3 debug=0x8 -v keepsyms=1`. The earlier
`rd=disk0s1s1` trial did not find the root. XNU opens the physical store
`disk0s1` and synthesizes `disk1s1` for the System volume.

ANS2 uses checked 64-bit file offsets, 4 KiB PRP pages, chained PRP lists
and unkeyed address SGLs. The maximum transfer is 512 KiB (MDTS 7).
At 128 KiB the guest reported a PRP entry count failure and failed a 256 KiB
read. Test 8B checks sparse 32 GiB media, bounds, discontiguous transfers,
invalid descriptors and queue wrap with six submitters. The board lock
serializes the commands. Parallel throughput remains unmeasured.
Guest RAM bounds and SART checks do not establish full per-tag NVMMU
permission enforcement. The UART still reports an AppleNVMe
`capacity ReleaseArray` assertion during startup. Its cause is unknown.

## Native user space

The first native process initially exited with SIGILL. Tracing identified
EL0 access to SPRR_PERM_EL0. The VMM models the observed non-executable
read-only and read-write transition under the guest's configured masks.
Other writes still reach the guest exception path. The VMM also keeps
per-CPU state for the register accessed by the Objective-C setup path.

XNU preallocates empty L3 tables across the dyld shared region. The shadow
builder omits empty tables and revisits them on rebuild. ASID allocation
reserves EL0/EL1 pairs in each normal permission bank and leaves the first
32 ASIDs for early process switches. In earlier trials a guarded vector
fetch faulted during context switches. The new assignment reached fsck
and mount. Coverage of arbitrary long-lived process churn remains open.

The guest reported on-disk root hash validation, a read-only sealed root,
Preboot mounted by `launchd (pid 1)`, and `dyld cache mapped system-wide`.
The launchd UUID was `CA54230D-4005-3131-8DC3-CCB7E7EF18E6`.
The fsck task ran `fsck_apfs` and reported a clean quick check.
`mount_apfs (pid 5)` with parent `mount (pid 4)` mounted xART at
`/private/xarts`. The mount utility identified `disk1s2` as Data.
Identifying the device alone does not establish a successful Data mount.

The prepared System tree contains the dyld cache under
`/System/Cryptexes/OS`. The dyld cache path is a symlink there. Offline
inspection found 79 arm64e cache or symbols files with dyld headers and an
atlas. The live log reports `cryptex1 sniff: ignition failed: 8` and
`ignition disabled`. A separate Cryptex mount has not been demonstrated.

## Remaining boot failures

The launchd `data-protection` task attempted to start
`/usr/libexec/init_data_protection`. Its output identifies a missing
`/private/xarts/AF1072F1-11EE-5128-BC25-ACC8D727E125.gl` and error 2.
An independent read-only directory enumeration at checkpoint 510 found
zero visible entries on xART, 229 on Data and an empty Data `/Keychains`.
These are directory observations. No keybag contents were inspected.

The D16AP SEP model answers the boot handoff and tagged EP0 control
messages. AppleSEPManager reported OS active. The log also contains
repeated timeouts for `sep-endpoint,scrd`, and AppleImage4 reported
failure to set the boot UUID in the supervisor. This test does not establish
a functioning KeyStore, device key slots or a matched SEP and xART state.
No substitute gigalocker, key or success response was added.

The later XNU panic is a spinlock timeout. The reason for the timeout and
its relationship to the missing file are unknown. CPU 4 and CPU 5 exchanged
the owner and waiter roles between runs. At stop, the owner was sampled
in the ApplePMGR MMIO read helper at `0xfffffff029a7ac84`. To correlate
that sample, the investigation read the 24A437 BootKC fileset commands,
matched the panic instruction within the kernel executable segment at the
same 16 KiB page offset, and checked the resulting slide against the live
VBAR. The computed slide for these runs was `0x20b30000`. The unslid PC
belongs to `com.apple.driver.ApplePMGR`. The sampled caller in
`AppleT8110PMGR` reads the performance cluster's register at offset
`0x588` and checks bit 31 at offset `0x20`. A sampled PC alone cannot
show that an entire timeout was spent in this helper. The Linux
[Apple CPU frequency driver](https://github.com/torvalds/linux/blob/master/drivers/cpufreq/apple-soc-cpufreq.c)
also describes the command busy bit on the platforms it supports.

In rootfs mode secondary CPUs recheck their own timer and IPI after a
broadcast wakeup. The board delivers the device IRQ to CPU 0. This change
reduced WFI exits from 532,792 in one run to 53,999 in another. Both
runs still panicked. A subsequent test needs to measure guest lock hold
times separately from host scheduling delays. The next data-protection
experiment needs a provisioned D16AP test state or a validated unencrypted
initialization path. The restore flow for a different machine type
[runs a separate provisioning step](../Restore/hypervisor_blk_indirect_descriptors.md).
Its compatibility with this D16AP input is unverified.

## Test criteria and regression evidence

The default suite attempts 3G when `Disk.img` exists. Missing media
produces an explicit skip, also with `--only-3g`. A malformed GPT, cache
or root hash fails setup. With media present, the test requires System
validation, a sealed read-only mount, Preboot by PID 1, dyld cache mapping,
the launchd greeting, a completed mount by a child, Data mount completion,
further launchd output and a session running for at least ten seconds after
the mount milestones. A controlled stop, six active CPUs, zero NVMe queue
and I/O errors, zero unhandled MMIO and sysreg traps and no panic are
required. The UART timeout check covers the recognized NVMe messages.
The host does not measure every command's latency.

**Test 3G fails.** No Data mount completion, steady launchd operation or
startup of logd, notifyd, trustd or backboardd was verified. The session and
CLI now propagate a guest fault even if a secondary CPU asked CPU 0 to stop.

| Check | Observed result |
| --- | --- |
| Swift 6 ap-rootfs-map | 20 of 20 runs matched the [frozen JSON](../../VPhoneHypervisor/Tests/T8110/Baselines/ap-rootfs-map.h32.json), SHA-256 `5f66e22f8c83f894901d05f12794cb3c50a57c071be45b117a12cb517be90d87` |
| Earlier 131 baselines | The 131 original files retained their hashes. New runs matched 29 byte for byte, 22 after JSON formatting and 80 after excluding elapsed `counterTicks`. Four host capability cases needed unsandboxed runs and one DCP deadline case needed a retry |
| Native controls | Test 1 through 3F passed outside the sandbox, including Metal and both workers. With the disk omitted, 3G skipped |
| C and Objective-C | 17 sanitizer targets passed during development. Test 8B passed 20 repeats. The host board and coprocessor reruns used a reduced ASan quarantine to stay within the worker memory limit |
| Swift and APFS | 11 Makefile targets and 21 APFS tests passed. DCP and DCPFrame required retries. The Metal comparisons used the existing 18 shader archives because no Metal compiler was registered |
| Support targets | USB, USB/IP, block I/O and snapshot targets returned zero. The SME round-trip and qemu-nbd cases were unavailable |

The first fully instrumented native boot found a misaligned 64-bit read
in the incremental L1 snapshot. The L1 and L2 snapshots now use arrays
of 64-bit descriptors. The earlier test harness linked against a normal
library did not expose this finding. The rerun with the instrumented library
reported no further sanitizer errors before the guest panic.

| Final 3G observation | Standard library build | ASan and UBSan library build |
| --- | --- | --- |
| Evidence | `3g-6.log` | `3g-asan2.log` |
| Participating CPUs | 6 | 6 |
| ANS2 reads / writes | 2401 / 2 | 2401 / 2 |
| ANS2 I/O / queue errors | 0 / 0 | 0 / 0 |
| Unhandled MMIO / sysreg | 0 / 0 | 0 / 0 |
| EL0 SVCs / faults | 4605 / 3910 | 5263 / 4587 |
| Data mounted / stable window | No / No | No / No |
| Session exit | 1, panic | 1, panic |

The instrumented run logged a single SEP boot request and twelve EP0
requests with opcode `0x36`. This trace did not provide a KeyStore request
and response pair from which to validate an RPC implementation.

The local archive under `../h32` relative to this worktree holds the
selected UART logs, `swift/apfs-early-boot.log`, `swift/summary.log`,
`legacy/RESULTS.md`, `asan/summary.md` and the checksum manifest.
Development runs are separate from final reruns. No guest image or
firmware is included in the report archive.
