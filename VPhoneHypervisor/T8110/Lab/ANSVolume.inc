// Four-slot I/O queues, one outstanding read. x27 is the current LBA
// and w18 is the zero-based length. The read-only window at x29 is
// reused only after the AP has handled and acknowledged the IRQ.
LansVolume:
    tbz w8, #8, LansVolumeStart
    mov w8, #1
    str w8, [x14, #0xc]         // Mask the controller after the sixth admin IRQ.
    ldr w8, [x14, #0xc]
    cmp w8, #1
    b.ne Lfailed
LansVolumeStart:
    mov x27, #0
    mov w18, #1
    bl LansVolumeRead
    ldrh w8, [x29, #510]
    mov w9, #0xaa55
    cmp w8, w9
    b.ne Lfailed
    ldrb w8, [x29, #450]
    cmp w8, #0xee
    b.ne Lfailed
    add x20, x29, #1, lsl #12
    bl LansVolumeHeader
    ldp x8, x9, [x20, #24]
    cmp x8, #1
    b.ne Lfailed
    ldr x8, [x12, #72]
    sub x8, x8, #1
    cmp x9, x8
    b.ne Lfailed
    ldr x27, [x20, #72]
    cmp x27, #2
    b.ne Lfailed
    ldr w8, [x20, #88]
    msr tpidr_el0, x8            // CRC of both partition entry arrays
    mov w13, #-1
    mov x8, x29
    mov x9, #8192
    bl LansVolumeCRC
    mvn w13, w13
    hvc #13                      // Verify both blocks before reusing the window

    mov w18, #3
    bl LansVolumeRead
    bl LansVolumeTable
    adr x8, LansVolumeType
    ldp x8, x9, [x8]
    ldp x19, x20, [x29]
    cmp x8, x19
    ccmp x9, x20, #0, eq
    b.ne Lfailed
    ldp x8, x9, [x29, #32]
    cmp x8, #6
    b.ne Lfailed
    ldr x27, [x12, #72]
    sub x27, x27, #5
    add x9, x9, #1
    cmp x9, x27
    b.ne Lfailed
    // The second PRP list page is unused by this diagnostic.
    add x20, x12, #13, lsl #12
    stp x8, x9, [x20]            // Half-open range from the primary entry

    mov w18, #4
    bl LansVolumeRead
    bl LansVolumeTable
    add x20, x29, #4, lsl #12
    bl LansVolumeHeader
    ldp x8, x9, [x20, #24]
    cmp x9, #1
    b.ne Lfailed
    sub x8, x8, #4
    cmp x8, x27
    b.ne Lfailed
    ldr x8, [x20, #72]
    cmp x8, x27
    b.ne Lfailed
    ldr w8, [x20, #88]
    mrs x9, tpidr_el0
    cmp w8, w9
    b.ne Lfailed

    // Optional APFS metadata replay. Keep the three GPT requests and
    // the subsequent linear sweep on the same four-slot I/O queue.
    ldr w8, [x12, #136]
    tbnz w8, #10, LansVolumeDemand
    tbz w8, #9, LansVolumeLinear
    ldr x8, [x12, #144]
    cbz x8, Lfailed
    cmp x8, #512
    b.hi Lfailed
LansVolumeMetadata:
    sub x9, x16, #3             // Completed metadata reads
    ldr x8, [x12, #144]
    cmp x9, x8
    b.lo LansVolumeBlock
    sub x9, x9, x8
    cmp x9, x8
    b.hs LansVolumeLinear
LansVolumeBlock:
    add x8, x12, #1, lsl #12
    ldr x27, [x8, x9, lsl #3]
    add x20, x12, #13, lsl #12
    ldp x8, x9, [x20]
    adds x27, x27, x8
    b.cs Lfailed
    cmp x27, x9
    b.hs Lfailed
    mov w18, #0
    bl LansVolumeRead
    b LansVolumeMetadata
LansVolumeDemand:
    // An empty reply ends the host mount. Bounds come from the GPT entry.
    hvc #15
    cbz x18, LansVolumeLinear
    cmp x18, #32
    b.hi Lfailed
    add x20, x12, #13, lsl #12
    ldp x8, x9, [x20]
    adds x27, x27, x8
    b.cs Lfailed
    adds x8, x27, x18
    b.cs Lfailed
    cmp x8, x9
    b.hi Lfailed
    sub x18, x18, #1
    bl LansVolumeRead
    mov w13, #-1
    mov x8, x29
    add x9, x18, #1
    lsl x9, x9, #12
    bl LansVolumeCRC
    mvn w13, w13
    b LansVolumeDemand
LansVolumeLinear:
    add x20, x12, #13, lsl #12
    ldr x27, [x20]
    mov w13, #-1
LansVolumeChunk:
    msr tpidr_el0, x13           // Preserve running container CRC across IRQs
    ldr x9, [x20, #8]
    sub x9, x9, x27
    mov x18, #32
    cmp x9, x18
    csel x18, x9, x18, lo
    ldr x8, [x20]
    cmp x27, x8
    b.ne LansVolumeLength
    mov x18, #1                  // Probe only the container header first
LansVolumeLength:
    sub x18, x18, #1
    bl LansVolumeRead
    add x20, x12, #13, lsl #12
    ldp x8, x9, [x20]
    cmp x27, x8
    b.ne LansVolumeData
    sub x9, x9, x8
    ldr x8, [x29, #40]
    cmp x8, x9
    b.ne Lfailed
    ldr w8, [x29, #36]
    cmp w8, #4096
    b.ne Lfailed
    adr x9, LansVolumeNX
    ldr w9, [x9]
    ldr w8, [x29, #32]
    cmp w8, w9
    b.ne Lfailed
LansVolumeData:
    mrs x13, tpidr_el0
    mov x8, x29
    add x9, x18, #1
    add x27, x27, x9
    lsl x9, x9, #12
    bl LansVolumeCRC
    ldr x9, [x20, #8]
    cmp x27, x9
    b.lo LansVolumeChunk
    b.ne Lfailed
    ldr x8, [x20]
    sub x9, x9, x8
    lsl x9, x9, #12
    msr tpidr_el0, x9            // Bytes included in the final CRC
    b LansChecksum

// The first entry must show tag zero, success and phase one. Check
// the DMA window before allowing the usual IRQ handler to consume it.
LansVolumePolled:
    cmp w8, #0x10000
    b.ne Lfailed
    dmb sy
    mov x20, x30
    mov w13, #-1
    mov x8, x29
    mov x9, #8192
    bl LansVolumeCRC
    mvn w13, w13
    mov x30, x20
    hvc #14
    mov w13, #0                 // Restore the tag for LansIRQ.
    mov w8, #1
    str w8, [x14, #0x10]
    isb
    cmp w6, w28
    b.ne Lfailed
    b LansPosted

LansVolumeHeader:
    adr x8, LansVolumeSignature
    ldr x8, [x8]
    ldr x9, [x20]
    cmp x8, x9
    b.ne Lfailed
    ldp x8, x9, [x20, #40]
    cmp x8, #6
    b.ne Lfailed
    ldr x8, [x12, #72]
    sub x8, x8, #6
    cmp x8, x9
    b.ne Lfailed
    ret
LansVolumeTable:
    mov w13, #-1
    mov x8, x29
    mov x9, #16384
    mov x20, x30
    bl LansVolumeCRC
    mov x30, x20
    mvn w13, w13
    mrs x8, tpidr_el0
    cmp w13, w8
    b.ne Lfailed
    ret
LansVolumeCRC:
    ldr x19, [x8], #8
    crc32x w13, w13, x19
    subs x9, x9, #8
    b.ne LansVolumeCRC
    ret

LansVolumeRead:
    mov x24, x29
    mov x25, #0
    cbz x18, LansVolumePost
    add x25, x29, #1, lsl #12
    cmp x18, #1
    b.eq LansVolumePost
    add x25, x12, #12, lsl #12
    mov x8, #0
LansVolumePRP:
    add x9, x8, #1
    add x9, x29, x9, lsl #12
    str x9, [x25, x8, lsl #3]
    add x8, x8, #1
    cmp x8, x18
    b.lo LansVolumePRP
LansVolumePost:
    mov w8, #2
    mov w9, #1
    b LansSubmit

.p2align 3
LansVolumeSignature:
    .ascii "EFI PART"
LansVolumeType:
    .byte 0xef, 0x57, 0x34, 0x7c, 0, 0, 0xaa, 0x11
    .byte 0xaa, 0x11, 0, 0x30, 0x65, 0x43, 0xec, 0xac
LansVolumeNX:
    .ascii "NXSB"
