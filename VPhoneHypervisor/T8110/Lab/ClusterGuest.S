// EL1h, MMU off. x0 points to an immutable descriptor, x1 to six
// independently written 64-byte slots. No PSCI, GIC or host CPU index.
.section __TEXT,__const
.p2align 12
.globl _vphone_d16_cluster_guest
_vphone_d16_cluster_guest:
Lreset:
    adr x2, Lreset
    adr x8, Lvectors
    msr vbar_el1, x8
    isb
    mrs x3, mpidr_el1
    and x4, x3, #0xffff
    mov x5, #0
    mov x6, #0
    mov x7, #0
    mov x26, #0
    mov x27, #0                   // Tree LBA bitmap or volume block count
    mov w29, #-1                  // Running CRC for the per-core volume slice
    ldp x14, x15, [x0]
    ldp x16, x28, [x0, #16]      // Rounds and optional ANS parameters
    add x17, x0, #32
Lfind:
    lsl x8, x6, #4
    ldr x9, [x17, x8]
    cmp x4, x9
    b.eq Lidentified
    add x6, x6, #1
    cmp x6, x15
    b.lo Lfind
    b Lfailed

Lidentified:
    cbnz x6, Lroute
    mov x18, #1
Lstart:
    add x8, x17, x18, lsl #4
    ldp x9, x10, [x8]
    str x2, [x10]
    dsb sy
    ldr x8, [x10]
    cmp x8, x2
    b.ne Lfailed
    lsr x10, x9, #8
    and w9, w9, #0xff
    mov w11, #1
    lsl w11, w11, w9
    lsl w8, w10, #2
    lsl w12, w11, w8
    str w12, [x14, #4]
    add x8, x14, x10, lsl #2
    str w11, [x8, #8]
    add x18, x18, #1
    cmp x18, x15
    b.lo Lstart

Lroute:
    // x20 addresses the previous CPU's slot. x21 is the next affinity.
    sub x8, x6, #1
    cbnz x6, Lprev
    sub x8, x15, #1
Lprev:
    add x20, x1, x8, lsl #6
    add x8, x6, #1
    cmp x8, x15
    csel x8, x8, xzr, lo
    lsl x8, x8, #4
    ldr x21, [x17, x8]
    eor x22, x21, x4
    lsr x22, x22, #8
    add x25, x1, x6, lsl #6

Lround:
    madd x23, x5, x15, x6
    add x23, x23, #1
    sub x24, x23, #1
    cbnz x6, Lwait
    add x24, x24, x15
    b Lsend
Lwait:
    wfi
    msr daifclr, #1
    isb
    msr daifset, #1
    // WFI can complete without an interrupt. Wait for the handler's
    // counter and keep a separate count of these early returns.
    cmp x7, x5
    b.ne Lreceived
    add x26, x26, #1
    b Lwait
Lreceived:
    add x8, x5, #1
    cmp x7, x8
    b.ne LbadCount
    dmb sy
    ldr x8, [x20]
    cmp x8, x24
    b.ne LbadValue
    cbz x6, Ladvance
Lsend:
    ldp x9, x10, [x0, #256]      // Optional immutable volume and block count
    cbnz x9, Lvolume
    // With ANS data present each slot checks its own logical block
    // before signaling the next core. The two sources are read-only.
    cbz x28, Lpublish
    sub x9, x23, #1
    ldr x10, [x28, #72]
    cmp x9, x10
    b.hs Lpublish
    ldr x10, [x28, #112]
    add x10, x10, x9, lsl #12
    eor x11, x9, #1
    add x12, x28, #16, lsl #12
    add x11, x12, x11, lsl #12
    mov x12, #512
Lcompare:
    ldr x13, [x10], #8
    ldr x18, [x11], #8
    cmp x13, x18
    b.ne LbadBlock
    subs x12, x12, #1
    b.ne Lcompare
    mov x10, #1
    lsl x10, x10, x9
    orr x27, x27, x10
    b Lpublish

Lvolume:
    // Divide the container into cores * rounds adjacent pieces.
    // Current piece = core ID * rounds + round. Each CPU consumes a
    // contiguous slice even if the block count is not divisible by six.
    mul x11, x15, x16
    madd x12, x6, x16, x5
    mul x12, x12, x10
    add x13, x12, x10
    udiv x12, x12, x11
    udiv x13, x13, x11
    add x9, x9, x12, lsl #12
    subs x12, x13, x12
    b.eq Lpublish
    add x27, x27, x12
    lsl x12, x12, #9
LvolumeCRC:
    ldr x13, [x9], #8
    crc32x w29, w29, x13
    subs x12, x12, #1
    b.ne LvolumeCRC
Lpublish:
    str x23, [x25]
    dmb sy
    and x8, x21, #0xff
    cbnz x22, Lglobal
    msr S3_5_C15_C0_0, x8
    b Lsent
Lglobal:
    lsr x9, x21, #8
    orr x8, x8, x9, lsl #16
    msr S3_5_C15_C0_1, x8
Lsent:
    isb
    cbz x6, Lwait
Ladvance:
    add x5, x5, #1
    cmp x5, x16
    b.lo Lround
    mrs x8, S3_5_C15_C1_1
    cbnz x8, Lpending
    hvc #0
Lfailed:
    hvc #1
LbadCount:
    hvc #2
LbadValue:
    hvc #3
Lpending:
    hvc #4
LnoSource:
    hvc #5
LbadBlock:
    hvc #6

Lfiq:
    mrs x8, S3_5_C15_C1_1
    cmp x8, #1
    b.ne LnoSource
    msr S3_5_C15_C1_1, x8
    isb
    add x7, x7, #1
    eret

.p2align 11
Lvectors:
.rept 6
    b Lfailed
    .space 124
.endr
    b Lfiq
    .space 124
.rept 9
    b Lfailed
    .space 124
.endr
.globl _vphone_d16_cluster_guest_end
_vphone_d16_cluster_guest_end:
