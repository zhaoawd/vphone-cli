# H32 D16AP 24A437 compatibility review

## Scope

The first integration at `4f0f77fe5` uses
[`527cf3234`](https://github.com/zhaoawd/vphone-cli/blob/527cf32349ecf84a24df4ffbbe75c7309bc51280/Research/Host/t8110-rootfs-h32.md)
on top of `8e8c76e2b`. The integration retains the H31 CLI, session,
vCPU and boot paths, including its boot test executable and
`APEntry.zsh`. The H32 changes under review are the shared ANS2
device, temporary-disk tests, APFS metadata reader and read-only
inventory. The original H32 report and its acceptance criteria
remain in the fixed merge parent. The [separate review](#review-of-the-independent-continuation)
at the end covers selected device changes from its immediate successor.

## Evidence from the fixed commit

The source report records a validated read-only System mount, a
Preboot mount by launchd (PID 1), a mapped dyld cache and an xART
mount by a child process. It reports identification of a Data
device. Data mount completion and a stable userspace session were
unverified. This integration did not launch the guest or inspect
the separate UART archive.

**Test 3G failed in both reported runs.** These are the source
report's observations, including the final failures.

| Observation | Standard build | ASan and UBSan build |
| --- | --- | --- |
| Participating CPUs | 6 | 6 |
| ANS2 reads / writes | 2,401 / 2 | 2,401 / 2 |
| ANS2 I/O / queue errors | 0 / 0 | 0 / 0 |
| Unhandled MMIO / system register accesses | 0 / 0 | 0 / 0 |
| Data mount / stable interval | No / No | No / No |
| Session exit | 1, panic | 1, panic |

The first fully instrumented run reported a misaligned read in the
L1 snapshot. The reported repeat had no further sanitizer error
before the panic. The original report also describes an unsuccessful
256 KiB read with the 128 KiB transfer limit and a startup assertion
in AppleNVMe. The cause of the assertion remains unknown. Passing
the synthetic queue cases below cannot resolve it.

The [original criteria](https://github.com/zhaoawd/vphone-cli/blob/527cf32349ecf84a24df4ffbbe75c7309bc51280/Research/Host/t8110-rootfs-h32.md#L142-L157)
require System validation and a sealed read-only root, Preboot by
PID 1, dyld mapping, the launchd greeting, a completed child mount,
Data mount completion, further launchd output and at least ten
seconds of continued operation after the mount milestones. The
session must stop under control with six active CPUs, no NVMe I/O
or queue errors, no recognized NVMe timeout, no unhandled MMIO
or system register traps and no panic. A missing disk is a skip.
The source report's separate 131-file comparison used a mixture
of byte comparison, JSON reformatting and exclusion of elapsed
counters. Its host retries and its boot results remain separate
from the integration's 126 H26 checksums.

## ANS2 board results in this integration

Tests 1–20 retained their functions, calls and passing messages
from `b92155301`. The added H32 checks from test 8 run on an
independent controller. H32 test 8B runs as test 21. It uses a
temporary 32 GiB sparse file with 4 KiB blocks and checks large
offsets, controller limits, PRP lists, SGL descriptors, queue
saturation and six submitting threads. The device holds the board
lock while executing commands. This test does not measure parallel
throughput or prove per-tag NVMMU permission enforcement.

On the first combined run, tests 1–17 passed. Test 18 stopped on
pass 2 when an 8,192-byte request reached a file shortened to
4,096 bytes. A separate trace found status `0x90000`, one error
interrupt, zero successful reads and zero counted file bytes.
Exactly 4,096 destination bytes had changed. The independent H32
sparse test passed at the same revision. The first added scatter
test also failed on the first destination page.

The vectored read had copied a prefix directly into guest memory
before the host reported EOF. File reads now stage at most the
advertised 512 KiB and copy the validated vectors only after a
complete read. A delayed linear read reserves the checked completion
slot. Disabling or resetting the controller cancels that reservation.
The six test 18 combinations of 0, 4,096 or 8,191 available bytes
with masked and unmasked interrupts all left zero changed bytes
on failure. The same tag then completed successfully.

Test 22 repeats short reads on three disjoint destinations using
a PRP list and an SGL. It checks error completion, same-tag retry
and cumulative byte, I/O error and queue error counts over cold
reset. All 22 board tests passed at this point.

### Transfer limits and the first native comparison

The first `test-t8110-storage-native` run stopped at
`storage-volume-endpoint --steps=0,0,0` with
`Native ANS controller Identify mismatch`. The H32 board reported
MDTS 7. The Swift comparison expects 32 blocks (MDTS 5) and checks
the value for equality. With the same temporary image, the H31 lab
completed 42 commands and 36 reads. The initial H32 integration
reproduced the error without producing a readback or report.

The shared board now uses a single configured limit for Identify
and I/O admission. The Swift diagnostic selects its existing 32-block
limit. The standalone board defaults to 128 blocks. Test 23 covers
32 versus 33 and 128 versus 129 blocks before and after a cold reset.
The original Identify assertion is unchanged. The corrected lab's
output image and JSON report matched H31 byte for byte on the
retained fixture. All 47 verification messages from the four
native storage targets matched H31.

All 23 board tests passed. Tests 8–23 passed with ASan and UBSan
on the board and rendering implementations using host Metal and
again with forced software rendering. The focused set of tests 8,
21, 22 and 23 passed all 20 instrumented repeats.
The same four tests also passed five times with ThreadSanitizer
on the board and test code. No data race was reported in those
runs.

## Shared APFS reader

File metadata and callback-based block reads share checkpoint
and volume selection. The file API returns the partition, volume
list and selected roots. The existing block API still returns a
UUID and inode table for the same selection. An ordinary root has
a Fletcher checksum. The H32 inventory compares the sealed System
root with its supplied digest separately.

An initial test with temporary 512-byte and 4 KiB sector fixtures
recorded 12 failed expectations. Each sector size accepted five
invalid partition ends and a damaged unsealed root. The reader
now checks the GPT bounds, limits block accesses and checkpoint
geometry to the declared partition, and checks the ordinary root
checksum. The same two parameter cases then passed. Both use a
raw container and a second-entry GPT representation and compare
the selected volume with the callback-based reader.

The original three block-reader tests, six inode and ledger tests,
15 snapshot tests and the new parameterized test passed without
skips. Xcode emitted a SwiftCompile diagnostic mentioning exit
code zero and no output during the first metadata rerun. The
command returned zero and the result bundle recorded a pass.
A separate repeat passed without that diagnostic. Its cause is
unknown.

## Offline map and storage checks

The separate `test-t8110-rootfs-map` target runs the inventory on
the research input only. It opens the file read-only and never
attaches it. The final build matched the
[frozen H32 report](../../VPhoneHypervisor/Tests/T8110/Baselines/ap-rootfs-map.h32.json)
byte for byte on all 20 runs. Its SHA-256 is
`5f66e22f8c83f894901d05f12794cb3c50a57c071be45b117a12cb517be90d87`.
The image's device and file identifiers, length, modification and
status change times were unchanged. Checksums of the manifest and
the three raw inventory inputs were unchanged.

All 31 explicit fields matched. The eight volume roles, 4 KiB
sectors and partition LBAs 6 through 8,388,613 agree with the
source report. The snapshot name and System tree match the digest
in the supplied `root_hash.raw`. The raw file differs from the
firmware SystemVolume payload, so `rootHashMatchesFirmware` remains
`false`. Equality to this reference records the fixture's identity.
It cannot establish acceptance by the guest. The inventory matched
3,921 combined records and 164 Cryptex records. The comparison
checks access to metadata only. It establishes no Data mount.

On disposable report copies, changing the Data role, either the
System tree or firmware comparison flag, or the Cryptex count
failed at the changed field. An added newline failed the full
comparison. Omitting the image returned the explicit skip. The
H27–H31 comparisons and negative controls run independently.

The storage targets mounted fresh unencrypted fixtures read-only
on macOS 36 times. Each run read 21,124,749 bytes in 73 range
requests and 210 ANS commands using 5,167 DMA pages. All 24
directory and UUID checks and first-response events matched the
archived controls. The sync and stepped paths matched the order
through compute, draw and swap for 704 post-mount frames and
176 linear frames. The six-core case transferred 62 ANS2 blocks
and acknowledged 192 IPIs. No early data or IRQ appeared on the
boot, enable or first-read timeout paths.

## Display observations

The first storage-volume run passed five six-frame wake pairs.
The 82-frame display control completed. The first combined run
then stopped at `requestingPower`, sequence 1, after 2,004,300,167 ns
with a 1,000 ms budget. The joined report was empty. On the same
retained temporary image, six alternating pairs gave six passes
with the integrated H32 lab and five with H31. H31 trial 3
stopped at `settingLayer`, sequence 257. The causes remain unknown.
All 11 completed runs matched the independent storage and display
reports. The last read, first compute, first draw and first swap
were events 43, 44, 45 and 46. Each checked 82 surfaces with a
maximum reference error of one. A fresh full run of the original
storage targets passed with the original time limits. The
diagnostic trials are separate from the regression totals.

The first delay run matched all 864 cases in its four initial
profiles and completed five six-frame wake pairs. The standalone
82-frame display control then stopped at `settingLayer`, sequence
251, before the paired run. Its report was empty. The cause is
unknown. The unmodified repeat passed that control, all five
82-frame pairs and the full set of delay checks.

All 12 delay summaries matched `d7070ff8b` in order. Of the 2,592
combinations, 1,500 completed and 432, 360 and 300 reached the
expected boot, enable and first-read timeouts. No timeout returned
a report or a readback image. Delays are measured in model steps.
This result provides no physical iPhone latency measurement.

All nine 1,024-frame runs matched the archived order, 3,275
events and 1,006 samples per run. The masked runs had 35,195
MMIO accesses and the others had 35,192. The sum of the nine
elapsed times was 437.778 s. Per-run frame medians ranged from
34.793 to 58.007 ms and p95 from 44.767 to 113.220 ms. Host
load varied over the runs. These observations do not isolate
a performance change due to H32.

The 76 whole-board pairs matched `d7070ff8b` and three earlier
archived lists with 3,745 swaps per side. All nine redraw checks
matched through the final `SWAP_END`. The 250-frame wake case
passed. The standalone DCP frame comparison matched both 130-line
archives. The H31 host render fixture and 240 additional scissor
and alpha-blend comparisons retained a maximum channel difference
of one. The additional cases checked 45,280 active pixels per
backend and left padding unchanged. Both optional live worker
inputs remained disabled in the board tests.

## Review of the independent continuation

The second review compares the fixed commit above with its direct child,
[`7f2cdbd8a`](https://github.com/zhaoawd/vphone-cli/blob/7f2cdbd8a4966a939e8b955b20603ee05117f9e9/Research/Host/t8110-rootfs-h32.md).
The independent session used different guest execution and boot code.
This integration retains the earlier launch, boot and vCPU paths. It
uses selected controller code and synthetic tests only. It does not
start the guest, use a physical USB device or run a restore session.

### Independent observations

Both six-core Test 3G logs report `data=1 stable=1`, a controlled stop,
exit 0, zero I/O and queue errors, and zero unhandled MMIO and system
register accesses. The acceptance interval in both logs is **10 seconds**.
The source report also records an earlier standard run with a
`pset0.lock` timeout. Its cause has not been established in this review.
Both failures at `527cf3234` remain recorded above.

| Independent build | Log and lines under `h32-cont/` | ANS2 reads / writes | Test 3G |
| --- | --- | ---: | --- |
| Standard | `reg-std-p0.log` 104–106 | 2,522 / 1 | Pass |
| ASan and UBSan | `reg-full-p0.log` 112–114 | 2,462 / 28 | Pass |

Both short runs list zero spawn reports for logd, notifyd, trustd and
backboardd. A **separate** 300-second observation in
`rootfs-daemons-tcrguard-300s.log` records 52 distinct services entering
the running state, including SpringBoard at line 2173. Lines 2677–2678
report `frames=0` and `scanouts=(0/0)`. These logs establish neither a
visible desktop nor interactive use. None of the three observations is a
boot result for the integration branch.

### Integrated ANS2 concurrency and cold reset

The selected controller and Flush test changes come from
`527cf3234..7f2cdbd8a`. The integration also uses the ANS mutex for
the stepped first read, power transitions, SART, the existing cold
reset, media attachment and the complete ANS statistics. Board and
ANS statistics are sampled under separate locks. They are not a
single atomic snapshot. The optional completion trace measures host
ticks for command execution including a deferred read when it runs.

- New Test 24 first failed with `PMGR reads blocked by ANS2 fsync`
  after Tests 1–23 passed. The probe holds only the submitting thread's
  synchronization of an unlinked test file. The original five-second
  guard remains. With the separate ANS lock both PMGR reads completed
  before the test released the Flush. A second pass starts cold reset
  during the held Flush, observes the display sink epoch advance, then
  releases the operation. Both passes check the completion ID and status,
  cumulative counters, cleared ready bit and deasserted NVMe line.
- New Test 25 first failed with `stale HELLO interrupt survived reset
  in the ANS wake callback`. The callback reset the controller during
  the first line update. Remaining bits of the earlier interrupt mask
  were subsequently applied. The integration now updates the ANS lines
  together under the AIC lock before releasing the controller mutex
  and invoking the wake callback. The repeat found both FIFOs empty,
  the four corresponding AIC levels correct and a fresh HELLO exchange.

The 25-test run passed. Lines for Tests 1–23 matched the original
integration archive exactly. The three-process coprocessor control also
passed. Tests 8 and 21–23 passed with the board and test code compiled
under ASan/UBSan and separately TSan. Tests 24–25 passed 20 runs under
each configuration. The focused executable selects the additions with
`--only-compat`. The original `--only-ans` selection is unchanged.

### Integrated USB transport and reset

The local callback path and the replug control are selected from
`527cf3234..7f2cdbd8a`. The control passed on its first run. The first
configuration read triggers a replug. A bulk IN spans another replug
while OUT completes independently. The late IN reports no device and
zero bytes. The test requires three resets, twelve control transfers,
three bulk transfers and no VirtIO queue traffic.

Two additional tests exposed distinct failures on this branch.

- `test_usb_native_reset_isolation` first failed after legacy MMIO and
  PCI writes changed the transport or disconnected it. Registration now
  rejects incomplete tables, repeated registration and conflicting
  transports. Legacy writes leave the registered controller unchanged,
  including after a host reset. USB/IP export stays unavailable for
  native callbacks. The repeat also covered a reset timeout and a
  disconnect during a second reset before successful enumeration.
- `test_usb_native_enum_replug` first observed a fourth descriptor
  step after a replug at the third step, the language descriptor.
  The scan now excludes another scan across callbacks. A pending reset
  prevents further requests from that scan. The repeat stopped at the
  third step, rejected nested enumeration and bulk traffic during the
  replug, then enumerated the new attachment. Direct DRD requests
  outside an active scan remain available for the board controls.

The final `test-usb` and `test-usb-ip` runs passed, including the
existing loopback export tests under ASan/UBSan and TSan. The three
native cases passed 25 times with ASan/UBSan and 25 times with TSan
using `UsbTransportTests --only-native`. All endpoints were synthetic.
This stage introduced no launcher, external device or restore session.

### Integrated USB DART and DRD board tests

The D16AP model uses stream 3, four interrupt rings, EP0 and bulk
transfers. Only a board explicitly attached to a local USB controller
uses the DRD. Unattached boards keep the previous MMIO model. The lab
links the board dependencies, with no new launch or restore option.

- Tests 26 and 27 separate the DART checks and the former Test 7B from
  Test 7 of the fixed continuation. Both passed on the first board run.
  They cover split and five-page DMA, access failures without a partial
  destination write, fault masking, four IRQ lines, full event rings,
  EP0, timeout, reset, disconnect, soft reset and stop. The offline lab
  also linked with the additional objects.
- Test 28 first failed with `DRD state survived board cold reset`.
  The board now drops its lock before taking the DRD lock. Reset retires
  waiting requests, clears registers, endpoints, queue positions, DART
  state and IRQ levels, and retains the controller registration. On
  repeat the pending bulk IN returned no device with zero bytes, and
  the two new bus events went to the new ring. The old ring retained
  its original event.
- Test 29 first exceeded the five-second guard with `USB wake blocked
  on controller access (mode=0)`. The DRD invoked the AIC wake callback
  with its mutex held, and the callback tried to read the event count.
  DRD and DART now publish line levels with device state locked and
  dispatch the wake after unlocking. A waiter checks its generation
  and the same deadline on return. All three callbacks could read the
  count and cold-reset the board. The observed counts were 8 bytes for
  bus events, 0 for a DART fault and 4 for a pending bulk IN.

All 29 board tests and the three-process coprocessor test passed.
The first 23 result lines match the archive byte for byte. With the
board, DRD, changed USB transport sources and tests instrumented, Tests
8 and 21–23 passed once and Tests 24–29 passed 20 times per configuration
(ASan/UBSan and TSan). Both live input switches remained disabled.

### Integrated interrupt targets and Fast IPI

New Test 30 keeps the original Tests 1 and 7 intact. With only the
target query added, the first run failed at `cpu5 IPI_SR bit 0 asserts
pending`. The test had explicitly set the atomic status register to 3
while the separate pending flag was clear. This was a controlled
inconsistency before the concurrent loop. It does not establish a cause
for any guest timeout.

The selected changes from `7f2cdbd8a` derive pending directly from
`IPI_SR` bit 0. Send and write-one-to-clear update that same atomic
register. The repeat verified local CPU0 to CPU2 and global CPU0 to
CPU5 delivery, per-CPU clearing and the CPU0 target for UART interrupt
639. Each of 4,096 rounds alternated local CPU4 and global CPU0 sends
to CPU5 against a CPU5 clear. Either final bit value was accepted.
The register, CPU snapshot and pending level had to agree after both
operations. The wake counter had to include all sends.

All 30 board tests passed, including the 23 original result lines and
the three USB reset callback cases. The coprocessor control passed.
Tests 24–30 passed 20 rounds with ASan/UBSan and 20 with TSan.
This verifies the board query and register model only. The vCPU
execution path was left unchanged.

### Integrated GFX FIFO status

The seven source cases were first run against the common
`fifo_status` function extracted from `a3dfd34fd`. The first mismatch
was `AP FIFO status at depth 16`. At that depth the old five-bit
count is 16 and its low four bits read as zero. The selected header
matches `7f2cdbd8a` byte for byte. AP reads now saturate at 15. IOP
reads retain the low five bits. Each side uses its own encoding for
both status registers and the status returned with a dequeue.
The H31 shared-edge and clipping changes remain in place.

New Test 31 keeps Test 10 independent. It passed at depths 0, 1, 15,
16, 31, 32 and 64, then checked 65 depths, 64 head positions and
four enable/overflow combinations (16,640 cases). The full run passed
31 board tests. The first 23 result lines were unchanged. The
coprocessor, display sink, GPU task and RAM entry controls passed.
Tests 24–31 passed 20 rounds each under ASan/UBSan and TSan.

With ASan/UBSan applied to the board and render implementations,
Tests 8–31 passed with host Metal and again with software rendering.
Test 20 reported maximum interior channel differences of 1 and 0
respectively, with no pixels above 2. The separate H31 sweep passed
all 240 cases, including 111 fully clipped. Each backend issued
9,280 writes and checked 45,280 active pixels. The maximum channel
difference was 1 and padding was unchanged. No firmware input was
enabled for either graphics or display.
