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
    // Optional display test. Read the UAT context from mapped guest RAM,
    // then program the display's stream 0. No AGX firmware ABI is implied.
    cbz x10, Ldone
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

    // Optional G14 test. The AP drives the ASC via the DT window. Keep
    // receive IRQ masked until the management replies have been consumed.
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
    cmp x15, x16
    b.lo Lstep
    mov w20, #0x20
    str x24, [x14, #0x800]
    str x20, [x14, #0x808]
    mov w20, #0x21
    str w22, [x21]
    str x25, [x14, #0x800]
    str x20, [x14, #0x808]
    isb
    cmp w6, #2
    b.ne Lfailed
Ldone:
    hvc #0
Lfailed:
    hvc #1

Lirq:
    ldr w9, [x4]
    cmp w9, w5
    b.ne Lgraphics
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
    ldr x8, [x14, #0x830]
    ldr x9, [x14, #0x838]
    and x9, x9, #0xff
    cmp x9, #0x20
    b.ne Lfailed
    movz x9, #0x42, lsl #48
    cmp x8, x9
    b.ne Lfailed
    dmb sy
    ldr w8, [x26]
    cmp w8, w27
    b.ne Lfailed
    ldrb w8, [x28]
    tst w8, w29
    b.eq Lfailed
    str w22, [x21]
    mov w9, #'G'
    strb w9, [x0, #0x20]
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
