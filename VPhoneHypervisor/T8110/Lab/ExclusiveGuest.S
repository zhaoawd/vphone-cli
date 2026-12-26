// Independent trials on a private word in normal, translated RAM.
// x0 word, x1 attempts, x2 trial. Report the successful store count in x3.
.section __TEXT,__const
.p2align 12
.globl _vphone_d16_exclusive_guest
_vphone_d16_exclusive_guest:
    adr x9, Lvectors
    msr vbar_el1, x9
    isb
    mov x3, #0
Lnext:
    cmp x2, #4
    b.ne Lbegin
    mrs x7, cntpct_el0
Lbegin:
.globl _vphone_exclusive_load
_vphone_exclusive_load:
    ldxr x4, [x0]
    cmp x2, #1
    b.ne Lphysical
    mrs x7, cntvct_el0
    b Lstore
Lphysical:
    cmp x2, #2
    b.ne Lclear
    mrs x7, cntpct_el0
    b Lstore
Lclear:
    cmp x2, #3
    b.ne Lconflict
.globl _vphone_exclusive_clear
_vphone_exclusive_clear:
    clrex
    b Lstore
Lconflict:
    cmp x2, #6
    b.lo Lstore
    cinc x8, x4, hi
    str x8, [x0]
Lstore:
    add x4, x4, #1
.globl _vphone_exclusive_store
_vphone_exclusive_store:
    stxr w5, x4, [x0]
    cmp w5, #0
    cinc x3, x3, eq
    subs x1, x1, #1
    b.ne Lnext
    dsb sy
    hvc #0
.p2align 11
Lvectors:
    .rept 16
    hvc #1
    .space 124
    .endr

.globl _vphone_d16_exclusive_guest_end
_vphone_d16_exclusive_guest_end:
