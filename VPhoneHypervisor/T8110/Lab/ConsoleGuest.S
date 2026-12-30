// Original position-independent EL1h diagnostic. The lab supplies MMIO
// addresses, interrupt parameters and optional queue and readback addresses.
// x0 uart0, x1 AIC, x2 mask-clear word, w3 bit, x4 event, w5 expected event.
.section __TEXT,__const
.p2align 12
.globl _vphone_d16_console_guest
_vphone_d16_console_guest:
    adr x8, Lvectors
    msr vbar_el1, x8
    isb
    mov w6, #0
    mov w7, #0
    ldr w8, [x0, #0x10]
    tbz w8, #1, Lfailed
    mov w8, #'D'
    strb w8, [x0, #0x20]
    mov w8, #1
    str w8, [x1, #0x14]
    mov w8, #0x1001
    str w8, [x0, #4]
    str w3, [x2]
    msr daifclr, #2
    isb
    cbz w6, Lfailed

    // Exercise both the first timer delivery and rearming after an ERET.
Ltimer:
    msr daifset, #1
    mrs x8, cntfrq_el0
    lsr x8, x8, #9
    msr cntv_tval_el0, x8
    mov x8, #1
    msr cntv_ctl_el0, x8
    isb
    wfi
    msr daifclr, #1
    isb
    cmp w7, #2
    b.lo Ltimer
    cbnz x10, Ldisplay
    cbz x30, Ldone
    cbz x11, Lans
    mov x12, #0                  // No ANS continuation for standalone staging
    b Lstage
Ldisplay:
    sub w3, w6, #1              // Prior ANS IRQs, excluding the UART
    // Optional display test. Read the UAT context from mapped guest RAM,
    // then program the display's stream 0. No AGX firmware ABI is implied.
    ldr x13, [x12]
    tbz w13, #0, Lfailed
    str w11, [x10, #0x1400]
    mov w9, #1
    str w9, [x10, #0x1000]
    str w9, [x10, #0xc00]
    ldr w9, [x10, #0x1400]
    cmp w9, w11
    b.ne Lfailed
    cbz x14, Ldone
    mov x12, x16
    mov w11, #1

    // Optional G14 test. The AP drives the ASC via the DT window. Keep
    // receive IRQ masked until the management replies have been consumed.
    mov w8, #15
    str w8, [x15]
    ldr w8, [x15]
    and w8, w8, #0xf0
    cmp w8, #0xf0
    b.ne Lfailed
    mov w8, #0x10
    str w8, [x14, #0x44]
    add x14, x14, #8, lsl #12
    adr x15, Lmanagement
    adr x16, LmanagementEnd
Lstep:
    ldp x17, x18, [x15], #16
    cbz x17, Lread
    ldr w19, [x14, #0x110]
    tbnz w19, #16, Lfailed
    str x17, [x14, #0x800]
    str xzr, [x14, #0x808]
Lread:
    cbz x18, Lnext
    ldr w19, [x14, #0x114]
    tbnz w19, #17, Lfailed
    ldr x19, [x14, #0x830]
    ldr x20, [x14, #0x838]
    tst x20, #0xff
    b.ne Lfailed
    cmp x19, x18
    b.ne Lfailed
Lnext:
    cbz x10, LansNext
    cmp x15, x16
    b.lo Lstep
    cbz w11, Lswap
    mov w20, #0x20
    str x24, [x14, #0x800]
    str x20, [x14, #0x808]
    mov w20, #0x21
    str w22, [x21]
    str x25, [x14, #0x800]
    str x20, [x14, #0x808]
    isb
    add w9, w3, #2
    cmp w6, w9
    b.ne Lfailed
    mov w25, #0
    mov w1, #0                  // Additional CDM completions since the first draw
    cbz x12, LafterDraw
    // Both doorbells belong to the initialized GFX ASC. Wait for a
    // second mailbox IRQ carrying both TA and 3D completion flags.
Ldraw:
    ldp x17, x18, [x12]
    str x17, [x14, #0x800]
    str x20, [x14, #0x808]
    str x18, [x14, #0x800]
    str x20, [x14, #0x808]
    isb
    add w9, w3, #3
    add w9, w9, w25, lsl #1
    add w9, w9, w1
    cmp w6, w9
    b.ne Lfailed
LafterDraw:
    cbnz w25, LrepeatDcp
    cbnz x30, Ldcp
Ldone:
    hvc #0
Lfailed:
    hvc #1

    // x30 points to x11 diagnostic descriptors. Check all bytes, including
    // zero-filled page tails, using the architectural CRC-32 instruction.
Lstage:
    mov x13, #0
    // X19 is nonzero only for the read-only AP layout test. The
    // ordinary five-image staging page leaves this slot clear.
    ldr x19, [x30, #0x800]
    cbz x19, Lregion
    mov x27, x30
    mov x28, x11
    add x25, x30, #4, lsl #12
    mov x26, #0
    ldr w8, [x19]
    mov w9, #2
    orr w9, w9, w9, lsl #16
    cmp w8, w9
    b.ne LbadHandoff
    ldp x20, x21, [x19, #16]      // Physical base and RAM size
    ldr x22, [x19, #32]           // First free byte
    ldr x8, [x19, #0x478]
    cmp x8, x21
    b.ne LbadHandoff
    adds x8, x20, x21
    b.cs LbadHandoff
    cmp x8, x22
    b.lo LbadHandoff
    add x8, x19, #4, lsl #12
    cmp x8, x22
    b.ne LbadHandoff
    cmp x25, x20
    b.lo LbadHandoff
    ldr x8, [x19, #8]
    ldr x23, [x19, #0x60]
    ldr w24, [x19, #0x68]
    cbz w24, LbadHandoff
    subs x23, x23, x8             // DeviceTree virtual to physical
    b.lo LbadHandoff
    adds x23, x23, x20
    b.cs LbadHandoff
Lregion:
    ldp x9, x15, [x30]
    cbz x19, LregionCRC
    cmp x9, x25
    b.ne LbadHandoff
    cbz x15, LbadHandoff
    tst x15, #0x3fff
    b.ne LbadHandoff
    adds x25, x25, x15
    b.cs LbadHandoff
    cmp x25, x22
    b.hi LbadHandoff
    cmp x9, x23
    b.ne LregionCRC
    cmp x15, x24
    b.lo LbadHandoff
    add x26, x26, #1
LregionCRC:
    ldr x17, [x30, #16]
    add x30, x30, #24
    add x13, x13, x15
    mov w8, #-1
Lcrc:
    ldr x16, [x9], #8
    crc32x w8, w8, x16
    subs x15, x15, #8
    b.ne Lcrc
    mvn w8, w8
    cmp x8, x17
    b.ne Lfailed
    subs x11, x11, #1
    b.ne Lregion
    cbz x19, LstageReady
    cmp x25, x22
    b.ne LbadHandoff
    cmp x26, #1
    b.ne LbadHandoff
    ldr x8, [x27, #0x808]
    cbz x8, LstageReady
    cmp x8, x28
    b.ne LbadHandoff
    cmp x8, #85                   // 24-byte descriptors below +0x800
    b.hi LbadHandoff
    b Ltree
LstageReady:
    mov w8, #'M'
    strb w8, [x0, #0x20]
    cbz x12, Ldone
    msr tpidr_el1, x13           // Staged byte count across later IRQs
    b LansStart
LbadHandoff:
    hvc #3

Lirq:
    ldr w9, [x4]
    cmp w9, w5
    b.ne Lgraphics
    cbnz w6, Lfailed             // x2 and w3 are reused after this IRQ
    ldrb w9, [x0, #0x24]
    strb w9, [x0, #0x20]
    mov w9, #0x10
    str w9, [x0, #0x10]
    str w3, [x2]
    add w6, w6, #1
    eret

Lgraphics:
    cbz x14, Lfailed
    cmp w9, w23
    b.ne Lfailed
    cbz x10, LansIRQ
    cbz w11, Lpresented
    ldr x8, [x14, #0x830]
    ldr x9, [x14, #0x838]
    and x9, x9, #0xff
    cmp x9, #0x20
    b.ne Lfailed
    movz x9, #0x42, lsl #48
    cmp x8, x9
    b.ne Lfailed
    dmb sy
    cmp w11, #2
    b.eq LcheckFrameCompute
    add w9, w3, #2
    cmp w6, w9
    b.hs LcheckDraw
    ldr w8, [x26]
    cmp w8, w27
    b.ne Lfailed
    ldrb w8, [x28]
    tst w8, w29
    b.eq Lfailed
    mov w9, #'G'
    b LfinishGraphics
LcheckDraw:
    cbz x12, Lfailed
    add x15, x12, #16
    mov w16, #2
LcheckStage:
    ldp x17, x18, [x15]
    ldr x19, [x15, #16]
    add w19, w19, w25, lsl #8
    ldr w8, [x17]
    cmp w8, w19
    b.ne Lfailed
    ldr w8, [x18]
    cmp w8, w19
    b.ne Lfailed
    ldp x17, x18, [x15, #24]
    add x8, x25, x1
    and x8, x8, #255
    mov x9, #56
    madd x17, x8, x9, x17
    ldrb w8, [x17]
    tst w8, w18
    b.eq Lfailed
    add x15, x15, #40
    subs w16, w16, #1
    b.ne LcheckStage
    mov w9, #'R'
LfinishGraphics:
    str w22, [x21]
    strb w9, [x0, #0x20]
    add w6, w6, #1
    eret

    // The optional DCP descriptor supplies four power registers and three
    // DART register/value pairs, then ASC, IPC and AIC parameters.
Ldcp:
    mov x10, x30
    mov w11, #4
LdcpPower:
    ldr x15, [x10], #8
    mov w8, #15
    str w8, [x15]
    ldr w8, [x15]
    and w8, w8, #0xf0
    cmp w8, #0xf0
    b.ne Lfailed
    subs w11, w11, #1
    b.ne LdcpPower
    mov w11, #3
LdcpDart:
    ldp x15, x16, [x10], #16
    str w16, [x15]
    subs w11, w11, #1
    b.ne LdcpDart
    ldp x14, x26, [x10]
    ldp x24, x21, [x10, #16]
    ldp x22, x23, [x10, #32]
    mov w8, #16
    str w8, [x14, #0x44]
    add x14, x14, #8, lsl #12
    adr x15, LdcpManagement
    adr x16, LdcpManagementEnd
    b Lstep

Lswap:
    mov x17, x24
    mov x18, #1
    bl LdcpCall

    // Read the modeled canvas once per connection. Match both dimensions
    // against the first source rectangle before requesting a swap ID.
    adr x15, LframeSizePacket
    ldp x8, x9, [x15]
    stp x8, x9, [x26, #64]
    ldp x8, x9, [x15, #16]
    stp x8, x9, [x26, #80]
    movz x17, #32, lsl #32
    movk x17, #64, lsl #16
    movk x17, #0x202
    mov x18, #0x242
    bl LdcpCall
    ldp w8, w9, [x26, #88]
    mov x15, #0x3fc0
    add x15, x26, x15
    ldp w16, w17, [x15, #192]
    cmp w8, w16
    ccmp w9, w17, #0, eq
    b.ne Lfailed
LswapStart:
    adr x15, LstartHeader
    ldp w8, w9, [x15]
    stp w8, w9, [x26]
    mov w8, #8
    str w8, [x26, #8]
    movz x17, #36, lsl #32
    movk x17, #0x202
    mov x18, #0x242
    bl LdcpCall
    ldp w27, w8, [x26, #28]
    cbnz w8, Lfailed
    cbz w27, Lfailed

    // The host prepared the plane fields. Copy the returned swap ID into
    // the A407 record. Its header begins 64 bytes before a page boundary.
    mov x15, #0x3fc0
    add x15, x26, x15
    adr x16, LsubmitHeader
    ldp w8, w9, [x16]
    stp w8, w9, [x15]
    mov w8, #12
    str w8, [x15, #8]
    str w27, [x15, #164]
    movz x17, #7024, lsl #32
    movk x17, #0x3fc0, lsl #16
    movk x17, #0x202
    bl LdcpCall
    // The A407 status word starts at response byte 5. Device accesses
    // with the MMU off must be aligned, including this packed field.
    ldr w8, [x15, #7016]
    ldr w9, [x15, #7020]
    extr w8, w9, w8, #8
    cbnz w8, Lfailed
    str w22, [x21]
    isb
    cmp x12, #0
    cset w9, ne
    add w9, w9, w3
    add w9, w9, #3
    add w9, w9, w25, lsl #1
    add w9, w9, w1
    cmp w6, w9
    b.ne Lfailed
    b LnextFrame

LdcpCall:
    dmb sy
    mov x8, #0x37
    str x17, [x14, #0x800]
    str x8, [x14, #0x808]
    ldr w8, [x14, #0x114]
    tbnz w8, #17, Lfailed
    ldr x8, [x14, #0x830]
    ldr x9, [x14, #0x838]
    cmp x8, x18
    b.ne Lfailed
    and x9, x9, #0xff
    cmp x9, #0x37
    b.ne Lfailed
    dmb sy
    ret

Lpresented:
    ldr x8, [x14, #0x830]
    ldr x9, [x14, #0x838]
    and x9, x9, #0xff
    cmp x9, #0x37
    b.ne Lfailed
    movz x9, #1763, lsl #32
    movk x9, #0x302
    cmp x8, x9
    b.ne Lfailed
    dmb sy
    add x16, x26, #0x40, lsl #12
    ldr w8, [x16]
    adr x9, LswapCompleteTag
    ldr w9, [x9]
    cmp w8, w9
    b.ne Lfailed
    ldp w8, w9, [x16, #4]
    cmp w8, #1751
    b.ne Lfailed
    cbnz w9, Lfailed
    ldr w8, [x16, #12]
    cmp w8, w27
    b.ne Lfailed
    mov x8, #0x342
    mov x9, #0x37
    str x8, [x14, #0x800]
    str x9, [x14, #0x808]
    // Keep the DCP interrupt masked during the next synchronous call.
    // Unmask after A407, when the D589 callback is ready.
    cbz x12, LdisplayUnmask
    ldr w8, [x12, #96]
    cmp w8, w27
    b.ne LdisplayAck
LdisplayUnmask:
    str w22, [x21]
LdisplayAck:
    mov w8, #'P'
    strb w8, [x0, #0x20]
    add w6, w6, #1
    eret

Lfiq:
    msr cntv_ctl_el0, xzr
    isb
    add w7, w7, #1
    mov w9, #'T'
    strb w9, [x0, #0x20]
    eret

.p2align 3
// RTKit 12 management requests and expected replies. Zero omits that
// half of the exchange. This is the fixed profile of the diagnostic.
Lmanagement:
    .quad 0, 0x00100000000c000b
    .quad 0x0060000000000220, 0x0070000000000020
    .quad 0x00200000000c000c, 0x0080000000000001
    .quad 0x0080000000000001, 0x0088000100000003
    .quad 0x0088000100000000, 0
    .quad 0x0050002000000002, 0
    .quad 0x0050002100000002, 0
    .quad 0x00b0000000000020, 0x00b0000000000020
LmanagementEnd:
LdcpManagement:
    .quad 0, 0x00100000000c000c
    .quad 0x0060000000000220, 0x0070000000000020
    .quad 0x00200000000c000c, 0x0080000000000001
    .quad 0x0080000000000001, 0x0088000100800001
    .quad 0x0088000100000000, 0
    .quad 0x0050002000000002, 0
    .quad 0x0050003700000002, 0
    .quad 0x00b0000000000020, 0x00b0000000000020
LdcpManagementEnd:
LframeSizePacket:
    .ascii "301A"
    .long 12, 8, 0, 0, 0
    .quad 0xa5a5a5a5a5a5a5a5
LstartHeader:
    .ascii "604A"
    .long 16
LsubmitHeader:
    .ascii "704A"
    .long 7000
LswapCompleteTag:
    .ascii "985D"

.p2align 11
Lvectors:
.rept 5
    b Lfailed
    .space 124
.endr
    b Lirq
    .space 124
    b Lfiq
    .space 124
.rept 9
    b Lfailed
    .space 124
.endr

#include "StorageGuest.inc"
#include "ANSVolume.inc"
#include "G14Loop.inc"
#include "TreeGuest.inc"
.p2align 3
.globl _vphone_d16_console_guest_end
_vphone_d16_console_guest_end:
