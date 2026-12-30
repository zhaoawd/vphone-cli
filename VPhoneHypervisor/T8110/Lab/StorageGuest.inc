// ANS diagnostic. x12 points at the immutable power, device and check
// parameters. The AP builds the command, TCB and PRP pages in writable
// RAM at +0x4000 ..< +0x10000. Data at +0x10000 is read-only to the AP.
Lans:
    mov x12, x30
    ldp x30, x11, [x12, #96]
    cbnz x30, Lstage
LansStart:
    mov x15, x12
    mov w11, #4
LansPower:
    ldr x16, [x15], #8
    mov w8, #15
    str w8, [x16]
    ldr w8, [x16]
    and w8, w8, #0xf0
    cmp w8, #0xf0
    b.ne Lfailed
    subs w11, w11, #1
    b.ne LansPower
    ldr w9, [x12, #136]
    tbz w9, #2, LansStartASC
    ldr x8, [x12, #40]
    ldr w8, [x8, #0x1300]
    ldr w17, [x12, #152]
    cmp w8, w17
    b.ne Lfailed
LansStartASC:
    ldr x14, [x12, #32]
    ldp x21, x22, [x12, #48]
    ldr x23, [x12, #64]
    mov w8, #16
    str w8, [x14, #0x44]
    add x14, x14, #8, lsl #12
    tbnz w9, #6, LansTwoPages
    adr x15, LansManagement
    adr x16, LansManagementEnd
    tbz w9, #3, Lstep
    adr x15, LansLateIOP
    adr x16, LansLateIOPEnd
    b Lstep
LansTwoPages:
    adr x15, LansEndpoint
    adr x16, LansEndpointEnd
    tbz w9, #7, Lstep
    adr x15, LansAPFirst
    adr x16, LansAPFirstEnd
    b Lstep

// A prebooted ASC reports the magic value throughout negotiation.
// Check its pre-pop count on each reply and still finish every step.
// The other profiles retain the zero intermediate status check.
LansNext:
    ldr w17, [x12, #152]
    cbz w17, LansNextStatus
    cbz x18, LansNextStatus
    ubfx x8, x20, #52, #4
    cmp x8, #1
    b.ne Lfailed
LansNextStatus:
    cmp x15, x16
    b.hs LansSetup
    tbz w9, #2, Lstep
    ldr x8, [x12, #40]
    ldr w8, [x8, #0x1300]
    cmp w8, w17
    b.ne Lfailed
    b Lstep

LansSetup:
    ldr x14, [x12, #40]
    // HVC 10 advances one synthetic step. HVC 11 reports exhaustion.
    // Every stage allows one initial observation and four retries.
    mov w20, #4
LansBootPoll:
    ldr w8, [x14, #0x1300]
    cbnz w8, LansBootReady
    tbz w9, #4, Lfailed
    cbz w20, LansTimeout
    sub w20, w20, #1
    hvc #10
    b LansBootPoll
LansBootReady:
    tbz w9, #2, LansCheckReady
    ldr w9, [x14, #0x1c]
    cbnz w9, Lfailed
LansCheckReady:
    mov w9, #0xce55
    movk w9, #0xde71, lsl #16
    cmp w8, w9
    b.ne Lfailed
    add x11, x14, #0x24, lsl #12
    add x15, x14, #0x28, lsl #12
    mov w8, #1
    str w8, [x11, #0x908]
    mov w8, #63
    str w8, [x15, #0x100]
    orr w8, w8, w8, lsl #16
    str w8, [x14, #0x1210]
    add x1, x12, #4, lsl #12
    add x2, x1, #1, lsl #12
    add x3, x2, #1, lsl #12
    str x3, [x15, #0x108]
    add x8, x3, #4, lsl #12
    str x8, [x15, #0x110]
    str x1, [x14, #0x28]
    str x2, [x14, #0x30]
    mov w8, #3
    orr w8, w8, w8, lsl #16
    str w8, [x14, #0x24]
    movz w8, #0x46, lsl #16
    orr w8, w8, #1
    str w8, [x14, #0x14]
    mov w20, #4
LansEnablePoll:
    ldr w8, [x14, #0x1c]
    tbnz w8, #0, LansEnabled
    ldr w9, [x12, #136]
    tbz w9, #4, Lfailed
    cbz w20, LansTimeout
    sub w20, w20, #1
    hvc #10
    b LansEnablePoll
LansEnabled:
    str w22, [x21]
    add x17, x11, #0x90c
    add x26, x14, #1, lsl #12
    add x26, x26, #4
    mov x16, #0
    mov w11, #0

    // Identify controller, then namespace 1. Require one namespace and
    // one 4 KiB format matching the immutable test volume.
    mov w8, #6
    mov w9, #0
    mov w18, #0
    add x24, x12, #14, lsl #12
    mov x25, #0
    mov x27, #1
    bl LansSubmit
    ldr w8, [x24, #516]
    cmp w8, #1
    b.ne Lfailed
    mov w8, #6
    mov w9, #1
    add x24, x24, #1, lsl #12
    mov x27, #0
    bl LansSubmit
    ldr x8, [x24]
    ldr x9, [x12, #72]
    cmp x8, x9
    b.ne Lfailed
    ldrb w8, [x24, #130]
    cmp w8, #12
    b.ne Lfailed

    // Optional queue negotiation. A single allocated SQ/CQ pair has
    // DW0 zero for both commands. The IRQ handler checks this result.
    ldr w8, [x12, #88]
    cbz w8, LansCreate
    lsl x27, x8, #32
    orr x27, x27, #7
    mov x24, #0
    mov w8, #9
    mov w9, #0
    bl LansSubmit
    mov x27, #7
    mov w8, #10
    mov w9, #0
    bl LansSubmit

    // Create a four-entry CQ with IRQ delivery, then its SQ.
LansCreate:
    mov w8, #5
    mov w9, #0
    add x24, x2, #4, lsl #12
    // Admin ordinals 8 and 9 recreate the queues in the two retired
    // Identify pages. The first pair and both PRP lists stay in RAM.
    cmp x16, #8
    b.ne LansCreateCQ
    add x24, x12, #15, lsl #12
LansCreateCQ:
    mov x27, #1
    movk x27, #3, lsl #16
    movk x27, #3, lsl #32
    bl LansSubmit
    mov w8, #1
    mov w9, #0
    sub x24, x24, #1, lsl #12
    movk x27, #1, lsl #32
    movk x27, #1, lsl #48
    bl LansSubmit

    mov x1, x24
    add x2, x1, #1, lsl #12
    add x3, x3, #4, lsl #12
    add x17, x17, #4
    add x26, x26, #8
    cmp x16, #10
    mov x16, #0
    mov w11, #1
    add x29, x12, #16, lsl #12
    b.eq LansSecond
    ldr w8, [x12, #136]
    tbnz w8, #5, LansVolume
    mov x27, #0
    add x25, x12, #12, lsl #12
    b LansRead
LansSecond:
    mov x27, #32
    add x25, x12, #13, lsl #12
LansRead:
    // Place each pair of logical blocks in reverse physical order.
    // The PRP list starts with the second page of each request.
    add x24, x29, x27, lsl #12
    add x24, x24, #1, lsl #12
    mov w18, #31
    cbz x27, LansList
    ldr x18, [x12, #72]
    sub x18, x18, #33
    ldr x8, [x12, #128]         // Trailing blocks in direct PRP pairs
    sub x18, x18, x8
LansList:
    mov x8, #0
LansPage:
    add x9, x8, #1
    add x9, x27, x9
    eor x9, x9, #1
    add x9, x29, x9, lsl #12
    str x9, [x25, x8, lsl #3]
    add x8, x8, #1
    cmp x8, x18
    b.lo LansPage
    mov w8, #2
    mov w9, #1
    cbz x27, LansSingle
    ldr x13, [x12, #128]
    cbnz x13, LansBatch
LansSingle:
    bl LansSubmit
    cbnz x27, LansCompare
    ldr x8, [x12, #120]
    cbz x8, LansSecond

    // The first 32 blocks completed. Reuse admin slots 2 and 3
    // at phase 0, then slots 0 and 1 at phase 1. No CC reset.
    cmp w6, #8
    b.ne Lfailed
    ldr w8, [x12, #136]
    tbz w8, #4, LansReopen
    mov x20, #32
    b LansCompareCount
LansReopen:
    sub x1, x1, #4, lsl #12
    sub x2, x2, #4, lsl #12
    sub x3, x3, #4, lsl #12
    sub x17, x17, #4
    sub x26, x26, #8
    mov w11, #0
    mov x16, #6
    mov w8, #0                  // Delete SQ 1 before CQ 1
    mov w9, #0
    mov w18, #0
    mov x24, #0
    mov x25, #0
    mov x27, #1
    bl LansSubmit
    mov w8, #4
    mov w9, #0
    bl LansSubmit
    add x8, x12, #14, lsl #12
    add x9, x12, #16, lsl #12
LansClearIdentify:
    stp xzr, xzr, [x8], #16
    cmp x8, x9
    b.lo LansClearIdentify
    b LansCreate

    // Fill three of four entries before allowing one IRQ. SQ slots
    // are tag-indexed. CQ slots follow posting order, independent of CID.
LansBatch:
    mov w13, #1
    str w13, [x14, #0xC]
    ldr w13, [x14, #0xC]
    cmp w13, #1
    b.ne Lfailed
    mov x13, #2
    bl LansDeferred
    ldr x27, [x12, #72]
    ldr x8, [x12, #128]
    sub x27, x27, x8
    mov x13, #0
LansDirect:
    add x25, x29, x27, lsl #12
    add x24, x25, #1, lsl #12
    mov w18, #1
    mov w8, #2
    mov w9, #1
    bl LansDeferred
    add x27, x27, #2
    cmp x13, #1
    b.eq LansUnmask
    cmp x13, #2
    cset x13, ne                // 2 -> 0, 0 -> 1
    b LansDirect
LansUnmask:
    add w28, w6, #1
    mov w8, #1
    str w8, [x14, #0x10]
    isb
    cmp w6, w28
    b.ne Lfailed
    ldr x8, [x12, #72]
    cmp x27, x8
    b.eq LansCompare
    // Tags 2, 0, 1 have all been invalidated. The first command
    // used the list, followed by two direct pages per post.
    sub x8, x8, x27
    ldr x9, [x12, #128]
    add x9, x9, #2
    sub x9, x9, x16, lsl #1
    cmp x8, x9
    b.ne Lfailed
    cmp x8, #6
    ccmp x8, #12, #4, ne
    ccmp x8, #18, #4, ne
    b.ne Lfailed
    mov w13, #1
    str w13, [x14, #0xC]
    ldr w13, [x14, #0xC]
    cmp w13, #1
    b.ne Lfailed
    mov x13, #2
    b LansDirect

LansCompare:
    ldr x20, [x12, #72]
LansCompareCount:
    // Compare the staged DeviceTree and its zero padding in logical
    // block order, independently of the per-image CRC checks.
    ldr x27, [x12, #112]
    mov x16, #0
    mov w13, #-1
LansBlock:
    eor x8, x16, #1
    add x8, x29, x8, lsl #12
    mov x18, #512
LansCRC:
    ldr x9, [x8], #8
    cbz x27, LansUpdate
    ldr x19, [x27], #8
    cmp x9, x19
    b.eq LansUpdate
    hvc #2                       // Terminal mismatch with x27 past the word
LansUpdate:
    crc32x w13, w13, x9
    subs x18, x18, #1
    b.ne LansCRC
    add x16, x16, #1
    cmp x16, x20
    b.lo LansBlock
    // Every full namespace in this diagnostic has at least 35 blocks.
    cmp x20, #32
    b.ne LansFullComparison
    mvn w13, w13
    hvc #12                     // First read cursor and CRC before Delete SQ
    b LansReopen
LansFullComparison:
    cbz x27, LansChecksum
    ldr x8, [x12, #112]
    sub x27, x27, x8
    msr tpidr_el0, x27           // Bytes actually compared
LansChecksum:
    mvn w13, w13
    ldr x8, [x12, #80]
    cmp x8, x13
    b.ne Lfailed
    str wzr, [x14, #0x14]
    ldr w8, [x14, #0x1c]
    tbnz w8, #0, Lfailed
    mov w8, #'N'
    strb w8, [x0, #0x20]
    // A zero display bank terminates both standalone ANS controls.
    // Otherwise keep the CRC in x2 after the single UART interrupt.
    add x8, x12, #0x100
    ldp x10, x11, [x8]
    cbz x10, Ldone
    // Mount reads are known only after ejection. x16 counts the I/O
    // completions. The other seven events are UART and six admin IRQs.
    ldr w9, [x12, #136]
    tbz w9, #10, LansFixedIRQs
    add w9, w16, #7
    b LansCheckIRQs
LansFixedIRQs:
    ldr w9, [x12, #120]
    add w9, w9, #9              // UART, eight commands and optional reopen
LansCheckIRQs:
    cmp w6, w9
    b.ne Lfailed
    mov x2, x13
    ldp x12, x14, [x8, #16]
    ldp x15, x16, [x8, #32]
    ldp x21, x22, [x8, #48]
    ldp x23, x24, [x8, #64]
    ldp x25, x26, [x8, #80]
    ldp x27, x28, [x8, #96]
    ldp x29, x30, [x8, #112]
    b Ldisplay

// w8 opcode, w9 namespace, w11 SQID, x16 command ordinal, w18 zero-based length,
// x24/x25 PRPs and x27 command dwords 10 and 11.
LansSubmit:
    and x13, x16, #3
    add w28, w6, #1
    b LansPost
LansDeferred:
    mov w28, w6
LansPost:
    add x19, x1, x13, lsl #6
    add x20, x3, x13, lsl #7
    strb w8, [x19]
    strh w13, [x19, #2]
    str w9, [x19, #4]
    stp x24, x25, [x19, #24]
    str x27, [x19, #40]
    str w18, [x19, #48]
    and w8, w8, #1
    add w8, w8, #1
    cmp x24, #0
    csel w8, wzr, w8, eq
    strb w8, [x20, #1]
    strh w13, [x20, #2]
    str w18, [x20, #4]
    stp x24, x25, [x20, #24]
    dmb sy
    str w13, [x17]
    mov w20, #4
LansAwaitIRQ:
    isb
    cmp w6, w28
    b.eq LansPosted
    // Only the first I/O doorbell may wait for a deferred completion.
    cbz w11, Lfailed
    cbnz x16, Lfailed
    cbnz x27, Lfailed
    ldr w8, [x12, #136]
    tbz w8, #4, Lfailed
    tbz w8, #8, LansWaitStep
    ldr w8, [x2, #12]            // First I/O tag and CQ status
    cbnz w8, LansVolumePolled
LansWaitStep:
    cbz w20, LansTimeout
    sub w20, w20, #1
    hvc #10
    b LansAwaitIRQ
LansTimeout:
    hvc #11
    b Lfailed
LansPosted:
    add x16, x16, #1
    ret

LansIRQ:
    dmb sy
    mov x19, x16                // CQ ordinal including earlier wraps
    cbz w11, LansCQ
    ldr w9, [x12, #136]
    tbnz w9, #5, LansCQ          // Unbatched test volume
    cmp x16, #3                 // Each group has three masked posts
    b.lo LansCQ
    sub x19, x16, #3
    mov x13, #2
LansCQ:
    and x8, x19, #3
    add x8, x2, x8, lsl #4
    ldr w9, [x8]
    cbnz w9, Lfailed
    ldrh w9, [x8, #10]
    cmp w9, w11
    b.ne Lfailed
    ldr w8, [x8, #12]
    // The phase toggles every four completions on this queue.
    orr w9, w13, #0x10000
    tst w19, #4
    csel w9, w9, w13, eq
    cmp w8, w9
    b.ne Lfailed
    str w13, [x15, #0x118]
    ldr w8, [x15, #0x120]
    cbnz w8, Lfailed
    add w8, w19, #1
    cbz w11, LansHead
    ldr w9, [x12, #136]
    tbnz w9, #5, LansHead
    cmp x16, #3
    b.lo LansHead
    mov x19, x8
    add x13, x19, #2
    sub x13, x13, x16
    cmp x19, x16
    b.lo LansCQ
LansHead:
    and w8, w8, #3
    str w8, [x26]
    str w22, [x21]
    add w6, w6, #1
    eret

.p2align 3
LansManagement:
    .quad 0, 0x00100000000c000b
    .quad 0x0060000000000220, 0x0070000000000020
    .quad 0x00200000000c000c, 0x0088000000000001
    .quad 0x0088000000000000, 0
    .quad 0x00b0000000000020, 0x00b0000000000020
LansManagementEnd:
// Keep the same five transactions, moving IOP power after AP power.
LansLateIOP:
    .quad 0, 0x00100000000c000b
    .quad 0x00200000000c000c, 0x0088000000000001
    .quad 0x0088000000000000, 0
    .quad 0x00b0000000000020, 0x00b0000000000020
    .quad 0x0060000000000220, 0x0070000000000020
LansLateIOPEnd:

// The early IOP power request is acknowledged with the second page
// acknowledgment. Keep that exchange fixed and vary the final pair.
.macro ans_endpoint_map
    .quad 0, 0x00100000000c000b
    .quad 0x0060000000000220, 0
    .quad 0x00200000000c000c, 0x0080000000000001
    .quad 0x0080000000000001, 0x0088000100000001
    .quad 0x0088000100000000, 0x0070000000000020
.endm
LansEndpoint:
    ans_endpoint_map
    .quad 0x0050002000000002, 0
    .quad 0x00b0000000000020, 0x00b0000000000020
LansEndpointEnd:
LansAPFirst:
    ans_endpoint_map
    .quad 0x00b0000000000020, 0x00b0000000000020
    .quad 0x0050002000000002, 0
LansAPFirstEnd:
