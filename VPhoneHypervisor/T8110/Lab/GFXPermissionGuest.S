// One translated access per run. The first page executes the test,
// the second copy contains the execute target and the table store.
.section __TEXT,__const
.p2align 12
.globl _vphone_gfx_guest
_vphone_gfx_guest:
    adr x9, Lgfx_vectors
    msr vbar_el1, x9
    isb
    cbz x2, Lgfx_read
    cmp x2, #1
    b.eq Lgfx_write
    cmp x2, #2
    b.eq Lgfx_execute
    br x4
Lgfx_read:
    ldr x5, [x0]
    hvc #1
Lgfx_write:
    str x1, [x0]
    dsb sy
    hvc #2
Lgfx_execute:
    br x0
.globl _vphone_gfx_target
_vphone_gfx_target:
    hvc #3
.globl _vphone_gfx_store
_vphone_gfx_store:
    str x1, [x0, x3, lsl #3]
    hvc #5
.p2align 11
Lgfx_vectors:
    .rept 16
    hvc #4
    .space 124
    .endr
.globl _vphone_gfx_guest_end
_vphone_gfx_guest_end:
