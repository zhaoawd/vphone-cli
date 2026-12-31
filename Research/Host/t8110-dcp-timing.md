# T8110 DCP timing and wake comparisons

## Controls

The starting point is the signed, optimized lab built from the integration
tree at `4f0f77fe5`. These tests use the synthetic D16AP program, DCP
display diagnostics and local Metal shaders on the M1 host with 24A437
inputs. They do not exercise a complete AP boot or a physical panel.
The fixed H32 review and the paused experiments are outside this study.

The existing [board](../../VPhoneHypervisor/Tests/T8110/BoardSequence.zsh)
and [volume](../../VPhoneHypervisor/Tests/T8110/StorageVolumeDisplay.zsh)
scripts remain the acceptance tests. The board comparison includes all of
`liveDisplay`, followed by an independent requirement of one completed
timer event at the sleep command. The general timer and link models can
represent one or two completed events. The board test still fails for two,
even if the two peers agree. No field is removed for this comparison.

### First observations

- The [H30 board failure](t8110.md) stopped at byte 737, line 31 after 40
  successful pairs. Neither input to that comparison survived. The three
  later pairs all had one event. The cause of that original failure is
  unknown.
- In H30 the first frame run reached `modeReply`, sequence 5, but failed
  the measured budget. Its 1,968,519,125 ns elapsed minus 525,817,393 ns
  credited wait left 1,442,701,732 ns against 1,000 ms. In the fixed H32
  integration the first 82-frame volume run stopped in
  `requestingPower`, sequence 1 at 2,004,300,167 ns with no wait credit.
  Both failures were during mode setup.
- The first delay run in the same integration and a separate H31 repeat
  stopped in `settingLayer`, sequences 251 and 257 respectively. Those
  reports contain no elapsed or callback times. The 82-frame synchronous
  stream has a separate watchdog. All original failure and repeat records
  remain in the [H32 review](t8110-rootfs-h32.md).

### Focused baseline repeats

Eight rounds ran four separate lab processes each, in this order.
Each process used `dcp-frames-metal`, the scale, texture and fill archives,
`--called-vdm --indirect-cdm --chained-cdm --frame-compute`.

| Frames | Operation | First process | Second process | Matched pairs |
| ---: | --- | --- | --- | ---: |
| 250 | `--display-wake` | Display only | `--storage-tree` | 7 / 8 |
| 82 | `--display-redraw-modes` | `--storage-timing` | `--storage-volume` with a copy of the synthetic 257-page test fixture | 8 / 8 |

All 32 commands exited successfully. The comparison failed in the first
round. Only `liveDisplay.powerOff.sleepTicks` differed in the compared
display fields. The XML comparison reported byte 737, line 31. The
independent one-event check also failed on the board side. These are two
failed checks of the same pair. The full new reports establish the differing
field for this run only.

| First pair | Elapsed seconds | Sleep events | HPD sequence | TX / RX cursor | TX / RX wraps |
| --- | ---: | ---: | ---: | ---: | ---: |
| Display | 24.810460 | 1 | 757 | 15808 / 128 | 8 / 4 |
| Storage tree | 31.988719 | 2 | 757 | 15808 / 128 | 8 / 4 |

The remaining fourteen 250-frame processes reported one event each.
The load samples here bracketed each command. They cannot distinguish
a storage effect from elapsed time, scheduling or the physical timer
state. Each 82-frame pair compared the storage fields to the independent
volume report and the display fields to its own timing control.
All eight joined reports retained events 43, 44, 45 and 46 for the
last read, first compute, first draw and first swap. Each had 289
interrupts, 82 submissions, 82 replies and 82 surface checks with
maximum sampled channel error 1. The focused repeats do not replace
the complete board or volume tests.

## Retaining command evidence

The first full board run through the recorder passed all 76 pairs,
3,745 swaps on each side, and all nine comparisons through the last
SWAP_END. The ordered matrix matched `d7070ff8b` and the three earlier
lists. All 283 invocations left separate records, including 119 expected
rejections. Of the 152 frame reports, 30 contained a final power-off
record. All 30 had one completed event. The 250-frame wake pair took
9.982646 and 10.531806 seconds. This pass leaves the earlier focused
failure in the record.

`RecordDCP` is an optional test executable. It can be passed as the lab
argument to the original scripts. Use a different empty output directory
for each run. The paths in the records are local to the test host.

```zsh
# In VPhoneHypervisor with an existing lab, inputs and shader directory.
make OUT="$out" test-t8110-dcp-recorder
export T8110_RECORD_LAB="${lab:A}"
export T8110_RECORD_DIR=$(mktemp -d "${TMPDIR:-/tmp}/board.XXXXXXXX")
zsh Tests/T8110/BoardSequence.zsh "$out/RecordDCP" "$inputs" "$shaders"

export T8110_RECORD_DIR=$(mktemp -d "${TMPDIR:-/tmp}/sequence.XXXXXXXX")
T8110_SHADERS="$shaders" zsh Tests/T8110/StorageVolume.zsh "$out/RecordDCP" "$inputs" --sequence
```

Each command has its own `stdout`, `stderr` and `run.json`, including
rejected inputs. The recorder forwards the two streams separately after
the lab exits. The fixture checks byte equality and exit statuses 0, 1
and 17. No retry or report editing occurs in the recorder. The original
scripts still compare reports and determine the result of the suite.

The host samples bracket the process, with a sample approximately every
second while it runs. They contain monotonic nanoseconds, cumulative
user, system, nice and idle CPU ticks, one-minute load and system thermal
state. CPU busy percentage is the non-idle tick delta divided by the total
tick delta across the command, times 100. Average load uses the trapezoid
rule over the actual sample intervals. Both metrics include all activity
on the host. The lab's own `elapsedSeconds` measures the frame loop.
The process duration includes setup and teardown.

### Long sequence comparison plan

Run the original 1,024-frame volume sequence serially, alternating the
order of the baseline and candidate across blocks. Compare the same
position and profile in each pair of runs. Keep all results. For the
performance comparison, use pairs with the same stable thermal state,
mean one-minute load within 2.0 and CPU busy percentage within 5 points.
These are selection criteria for comparing durations only. Every run
retains the original checks on ordering, content, events, MMIO, sample
counts and deadlines. A missed deadline is a failure at any host load.
There is no comparable host sample series for the earlier H30, H31 or H32
totals of 722.273, 324.304 and 437.778 seconds.
