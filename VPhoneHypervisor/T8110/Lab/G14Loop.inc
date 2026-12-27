// x12 points at the immutable diagnostic header. The first 96 bytes
// describe the two doorbells and stamp/event checks. The extension is
// present only for the internally generated multi-frame test.
LnextFrame:
    cbz x12, Ldone
    ldr x8, [x12, #96]
    cmp x8, #1
    b.ls Ldone
    add w25, w25, #1
    cmp w25, w27
    b.ne Lfailed
    // The initial compute occupied slot 255. At each display callback
    // consume all completed jobs, including any additional CDM launches.
    ldr x15, [x12, #136]
    ldr w17, [x15, #32]
    add w16, w25, w1
    and w16, w16, #255
    cmp w17, w16
    b.ne Lfailed
    str w17, [x15]
    dmb sy
    cmp x25, x8
    b.hs Ldone

    // Select one of 64 groups of nine float4s produced by CDM. Only the
    // binding table is writable by the AP in this mode.
    ldr x15, [x12, #200]
    and x17, x25, #63
    ldr x16, [x12, #208]
    cbz x16, LinlineVertices
    cmp x16, #1
    b.eq LframeCompute
    mov x18, #144
    madd x16, x17, x18, x16
    str x16, [x15]
    b LadvanceStamps

    // Select the next input through the CDM binding page. The VDM
    // pointer and both command streams remain read-only. Restart at
    // the last launch so the gradient is computed only once.
LframeCompute:
    ldp x16, x18, [x12, #216]
    mov x19, #144
    madd x16, x17, x19, x16
    str x16, [x15]
    ldp x15, x16, [x12, #232]
    ldr x17, [x12, #248]
    str x18, [x17, #0x78]
    mov w8, #512
    add w8, w8, w25, lsl #8
    str w8, [x17, #0x298]
    dmb sy
    and w8, w25, #3
    str w8, [x16, #0x40]
    dmb sy
    and w8, w25, #255
    str w8, [x15, #32]
    dmb sy
    ldp x14, x21, [x12, #104]
    ldp x22, x23, [x12, #120]
    mov w11, #2
    mov w20, #0x21
    movz x17, #0x83, lsl #48
    add x17, x17, #2
    str x17, [x14, #0x800]
    str x20, [x14, #0x808]
    isb
    cmp w1, w25
    b.ne Lfailed
    add w9, w25, w25, lsl #1
    add w9, w9, w3
    add w9, w9, #2
    cmp w6, w9
    b.ne Lfailed
    b LadvanceStamps

    // Check both stamps and event 67 before allowing the next TA pair.
LcheckFrameCompute:
    ldp x15, x16, [x12, #256]
    ldr w8, [x15]
    ldr w9, [x16]
    cmp w8, w9
    b.ne Lfailed
    mov w9, #512
    add w9, w9, w25, lsl #8
    cmp w8, w9
    b.ne Lfailed
    ldr x15, [x12, #272]
    add x8, x25, x1
    and x8, x8, #255
    mov x9, #56
    madd x15, x8, x9, x15
    ldr w8, [x15]
    cmp w8, #1
    b.ne Lfailed
    ldr w8, [x15, #12]
    cmp w8, #8
    b.ne Lfailed
    add w1, w1, #1
    mov w9, #'G'
    b LfinishGraphics

    // The control updates all nine X coordinates from an inline table.
LinlineVertices:
    add x16, x12, #216
    mov x18, #36
    madd x16, x17, x18, x16
    mov w19, #9
LmoveVertices:
    ldr w17, [x16], #4
    str w17, [x15], #16
    subs w19, w19, #1
    b.ne LmoveVertices

    // Advance JobMeta and the barrier to this frame's stamp values.
LadvanceStamps:
    ldr w8, [x12, #32]
    ldr w9, [x12, #72]
    add w8, w8, w25, lsl #8
    add w9, w9, w25, lsl #8
    ldp x15, x16, [x12, #176]
    ldr x17, [x12, #192]
    str w8, [x15, #0x580]
    str w8, [x15, #0x484]
    str w9, [x16, #0x8e0]
    str w8, [x17, #12]
    str w9, [x17, #20]

    // Both queues have four pointers. One TA and two 3D pointers
    // (barrier, draw) are consumed for each successive pair of messages.
    ldp x15, x16, [x12, #160]
    and w8, w25, #3
    mov w9, #1
    bfi w9, w25, #1, #1
    str w8, [x15, #0x40]
    str w9, [x16, #0x40]
    dmb sy
    ldp x15, x16, [x12, #144]
    and w8, w25, #255
    str w8, [x15, #32]
    str w8, [x16, #32]
    dmb sy
    ldp x14, x21, [x12, #104]
    ldp x22, x23, [x12, #120]
    mov w20, #0x21
    mov w11, #1
    b Ldraw

LrepeatDcp:
    // x10 still addresses the DCP transport descriptor. The endpoint
    // and its shared memory are already initialized.
    mov w11, #0
    ldp x14, x26, [x10]
    ldp x24, x21, [x10, #16]
    ldp x22, x23, [x10, #32]
    add x14, x14, #8, lsl #12
    // The next A407 uses the slot selected by the number of completed
    // swaps. The packed IOVA is aligned to four bytes with the MMU off.
    ldp x8, x9, [x10, #48]
    cmp x8, x9
    b.eq LswapStart
    tst w25, #1
    csel x8, x8, x9, eq
    ldr x17, [x10, #64]
    str w8, [x17]
    lsr x9, x8, #32
    str w9, [x17, #4]
    dmb sy
    b LswapStart
