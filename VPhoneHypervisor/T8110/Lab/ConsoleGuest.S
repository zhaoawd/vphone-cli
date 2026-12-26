// Original position-independent EL1h diagnostic. The only inputs are MMIO
// addresses and a UART interrupt number derived from the D16AP tree.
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
Ldone:
    hvc #0
Lfailed:
    hvc #1

Lirq:
    ldr w9, [x4]
    cmp w9, w5
    b.ne Lfailed
    ldrb w9, [x0, #0x24]
    strb w9, [x0, #0x20]
    mov w9, #0x10
    str w9, [x0, #0x10]
    str w3, [x2]
    add w6, w6, #1
    eret

Lfiq:
    msr cntv_ctl_el0, xzr
    isb
    add w7, w7, #1
    mov w9, #'T'
    strb w9, [x0, #0x20]
    eret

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
