.p2align 2
// Read-only D16 DeviceTree diagnostic. Walk the tree starting at the
// physical pointer from boot_args. The descriptor page supplies names,
// never offsets into the tree or copies of the property values.
// X27 descriptor base, X28 completed properties, X29 checked bytes.
// X14 current node, X15 end of tree, X16 key. X2 and X3 became free
// after the UART interrupt. X12 and X13 survive for ANS2.
.macro tree_device node
    mov x14, x23
    adr x16, LarmIOName
    bl LtreeChild
    adr x16, \node
    bl LtreeChild
    adr x16, LparentKey
    mov w2, #4
    bl LtreeProp
    mrs x29, tpidr_el0
    ldr w9, [x8]
    cmp w9, w29
    b.ne LbadTree
.endm

// X17 addresses a (mask-clear register, bit, event) triple used later
// by the diagnostic. W9 is the interrupt line read from the device.
.macro tree_event mismatch
    cmp w9, #896
    b.hs LbadTree
    ldr x18, [x17, #16]
    orr w11, w9, #0x10000
    cmp x11, x18
    b.ne \mismatch
    lsr x10, x9, #5
    add x10, x1, x10, lsl #2
    ldr x18, [x17]
    cmp x10, x18
    b.ne LbadRouteBank
    mov w10, #1
    lsl w10, w10, w9
    ldr x18, [x17, #8]
    cmp x10, x18
    b.ne LbadRouteBit
.endm

Ltree:
    mov x28, #0
    adds x15, x23, x24
    b.cs LbadTree
    tst x24, #3
    b.ne LbadTree
    cbz x12, LtreeMemory
    ldr x8, [x12, #136]
    cbz x8, LtreeMemory

    // The UART handler compared its event with W5. Check the bit
    // before tree lookup reuses X2 and X3.
    mov w9, #1
    lsl w9, w9, w5
    cmp x9, x3
    b.ne LbadTree
    ubfx x1, x5, #5, #11
    sub x1, x2, x1, lsl #2
    // Keep the AIC handle in the low half of TPIDR_EL0 until the
    // final parent comparison. X1 holds the mask-clear bank base.
    mov x14, x23
    adr x16, LarmIOName
    bl LtreeChild
    adr x16, LaicName
    bl LtreeChild
    adr x16, LhandleKey
    mov w2, #4
    bl LtreeProp
    ldr w9, [x8]
    cbz w9, LbadTree
    msr tpidr_el0, x9

    // Check the reference event against the serialized uart0 node
    // before using X1 to check any other device.
    tree_device LuartName
    adr x16, LinterruptsKey
    mov w2, #4
    bl LtreeProp
    ldr w9, [x8]
    cmp w9, #896
    b.hs LbadTree
    orr w11, w9, #0x10000
    cmp x11, x5
    b.ne LbadTree
    orr x29, x29, x9, lsl #32
    msr tpidr_el0, x29
    ldr x8, [x12, #0x100]       // Display DART base in the continuation
    cbz x8, LtreeANS

    // Both ASCs use the third mailbox IRQ. Check the actual X21-X23
    // inputs of the graphics continuation and the display descriptor.
    tree_device LgraphicsName
    adr x16, LinterruptsKey
    mov w2, #16
    bl LtreeProp
    ldr w9, [x8, #8]
    add x17, x12, #0x130
    tree_event LbadFrameEvent
    msr tpidr_el1, x9
    tree_device LdcpName
    adr x16, LinterruptsKey
    mov w2, #16
    bl LtreeProp
    ldr w9, [x8, #8]
    ldr x17, [x12, #0x178]     // Saved X30 points to the descriptor
    tst x17, #0x3fff
    b.ne LbadTree
    cmp x17, x20
    b.lo LbadTree
    cmp x17, x12
    b.hs LbadTree
    add x17, x17, #104         // Four gates, three DART pairs, three IPC words
    tree_event LbadFrameEvent
    // The host samples these lines at M. LstageReady then replaces
    // TPIDR_EL1 with the staged byte count before any ANS request.
    mrs x10, tpidr_el1
    orr x10, x10, x9, lsl #16
    msr tpidr_el1, x10
LtreeANS:
    tree_device LansName

    // D16AP has four mailbox vectors and one NVMe completion
    // vector. Read the index from the device before using the list.
    adr x16, LentriesKey
    bl LtreeProp
    ldr w29, [x8]
    cmp w29, #64
    b.ne LbadTree
    adr x16, LvectorKey
    bl LtreeProp
    ldr w9, [x8]
    cmp w9, #4
    b.ne LbadTree
    orr x29, x9, x29, lsl #16
    adr x16, LinterruptsKey
    mov w2, #20
    bl LtreeProp
    uxth w9, w29
    ldr w9, [x8, x9, lsl #2]
    orr x29, x29, x9, lsl #32
    add x17, x12, #48
    tree_event LbadANSEvent
    // Four 16-bit fields at M, from low to high. ANS vector index,
    // queue depth, completion line and the verified UART line.
    mrs x10, tpidr_el0
    lsr x10, x10, #32
    orr x29, x29, x10, lsl #48
    msr tpidr_el0, x29
    ldr x8, [x12, #136]
    tbz x8, #1, LtreeMemory

    // Read both D16AP arm-io range triples. The IRQ checks have
    // finished using X1, which now carries the gate ID to marker M.
    mov x14, x23
    adr x16, LarmIOName
    bl LtreeChild
    adr x16, LrangesKey
    mov w2, #48
    bl LtreeProp
    mov x28, x8
    adr x16, LansName
    bl LtreeChild
    adr x16, LpowerKey
    mov w2, #4
    bl LtreeProp
    ldr w1, [x8]
    adr x16, LclockKey
    bl LtreeProp
    ldr w9, [x8]
    cmp w9, w1
    b.ne LbadTree
    adr x16, LregKey
    mov w2, #224
    bl LtreeProp
    bl LtreeRange
    add x17, x12, #32
    bl LtreeWindow
    // reg[2] is empty. Preserve the original index of the NVMe bank.
    add x8, x8, #48
    bl LtreeRange
    add x17, x12, #40
    bl LtreeWindow
    mov x28, #0
LtreeMemory:
    mov x14, x23
    adr x16, LmemoryName
    bl LtreeChild
    adr x16, LregKey
    mov w2, #16
    bl LtreeProp
    bl LtreeRange
    cmp x9, x20
    b.ne LbadTree
    cmp x10, x21
    b.ne LbadTree
    mov x28, #1

    mov x14, x23
    adr x16, LchosenName
    bl LtreeChild
    adr x16, LchipKey
    mov w2, #4
    bl LtreeProp
    ldr w9, [x8]
    mov w10, #0x8110
    cmp w9, w10
    b.ne LbadTree
    add x28, x28, #1
    adr x16, LboardKey
    bl LtreeProp
    ldr w9, [x8]
    cmp w9, #8
    b.ne LbadTree
    add x28, x28, #1

    adr x16, LmapName
    bl LtreeChild
    mov x29, #24
    mov w2, #16
LtreeRegion:
    sub x9, x28, #3
    add x16, x27, #0x810
    add x16, x16, x9, lsl #5
    bl LtreeProp
    bl LtreeRange
    sub x11, x28, #3
    add x17, x11, x11, lsl #1
    add x17, x27, x17, lsl #3
    ldp x8, x18, [x17]
    cmp x9, x8
    b.ne LbadTree
    cmp x10, x18
    b.ne LbadTree
    add x28, x28, #1
    add x29, x29, #16
    add x11, x11, #1
    ldr x8, [x27, #0x808]
    cmp x11, x8
    b.lo LtreeRegion
    mov x10, #0
    mov x11, #0
    b LstageReady

// DeviceTree property values are only four-byte aligned.
LtreeRange:
    ldr w9, [x8]
    ldr w11, [x8, #4]
    orr x9, x9, x11, lsl #32
    ldr w10, [x8, #8]
    ldr w11, [x8, #12]
    orr x10, x10, x11, lsl #32
    ret

// Translate the complete reg span in X9:X10. Compare the result with
// the descriptor word at X17 before issuing any power or device access.
// The tree is four-byte aligned, so read each cell as two halves.
LtreeWindow:
    cbz x10, LbadTree
    mov x16, x28
LtreeWindowRange:
    ldr w2, [x16]
    ldr w3, [x16, #4]
    orr x2, x2, x3, lsl #32
    subs x2, x9, x2
    b.lo LtreeWindowNext
    ldr w11, [x16, #16]
    ldr w3, [x16, #20]
    orr x11, x11, x3, lsl #32
    subs x11, x11, x10
    b.lo LtreeWindowNext
    cmp x2, x11
    b.hi LtreeWindowNext
    ldr w9, [x16, #8]
    ldr w3, [x16, #12]
    orr x9, x9, x3, lsl #32
    adds x9, x9, x2
    b.cs LbadTree
    adds x11, x9, x10
    b.cs LbadTree
    ldr x18, [x17]
    cmp x9, x18
    b.ne LbadWindow
    ret
LtreeWindowNext:
    add x16, x16, #24
    add x2, x28, #48
    cmp x16, x2
    b.lo LtreeWindowRange
    b LbadTree

// X8 addresses a key. Check the header and padded payload before
// comparing any bytes. No template bit is valid in the serialized tree.
.macro tree_property
    add x9, x8, #36
    cmp x9, x15
    b.hi LbadTree
    ldr w11, [x8, #32]
    tbnz w11, #31, LbadTree
    add x18, x9, x11
    add x18, x18, #3
    and x18, x18, #-4
    cmp x18, x15
    b.hi LbadTree
.endm

// Search direct children only. Count outstanding descendants of each
// subtree in X3 so a nested node with the same name cannot match.
// X17 is nonzero only while visiting an immediate child.
LtreeChild:
    add x8, x14, #8
    cmp x8, x15
    b.hi LbadTree
    ldr w2, [x14, #4]
    ldr w10, [x14]
    mov x3, #0
    mov x17, #0
    mov x29, #0
LtreeChildProps:
    cbz w10, LtreeNextNode
    tree_property
    cbz x17, LtreeChildSkip
    adr x14, LnameKey
    ldr w14, [x14]
    ldr w9, [x8]
    cmp w9, w14
    b.ne LtreeChildSkip
    ldrb w9, [x8, #4]
    cbnz w9, LtreeChildSkip
    add x8, x8, #36
    mov x9, #0
LtreeNameByte:
    ldrb w14, [x16, x9]
    cmp x9, x11
    b.eq LtreeNameEnd
    ldrb w18, [x8, x9]
    cmp w14, w18
    b.ne LtreeNameNext
    add x9, x9, #1
    cbnz w14, LtreeNameByte
LtreeNameEnd:
    cbnz w14, LtreeNameNext
    cbnz x29, LbadTree
    mov x29, x17
LtreeNameNext:
    add x18, x8, x11
    add x18, x18, #3
    and x18, x18, #-4
LtreeChildSkip:
    mov x8, x18
    sub w10, w10, #1
    b LtreeChildProps
LtreeNextNode:
    mov x17, #0
    cbnz x3, LtreeDescendant
    cbz w2, LtreeFound
    sub w2, w2, #1
    mov x17, x8
    b LtreeNode
LtreeDescendant:
    sub x3, x3, #1
LtreeNode:
    add x9, x8, #8
    cmp x9, x15
    b.hi LbadTree
    ldr w10, [x8]
    ldr w11, [x8, #4]
    add x3, x3, x11
    mov x8, x9
    b LtreeChildProps
LtreeFound:
    cbz x29, LbadTree
    mov x14, x29
    ret

// Find exactly one property of W2 bytes at the selected node. The
// property's name must terminate within its 32-byte field.
LtreeProp:
    ldr w10, [x14]
    add x8, x14, #8
    mov x17, #0
LtreeKey:
    cbz w10, LtreeValue
    tree_property
    mov x3, #0
LtreeKeyByte:
    ldrb w9, [x8, x3]
    ldrb w11, [x16, x3]
    cmp w9, w11
    b.ne LtreePropNext
    cbz w9, LtreeKeyMatch
    add x3, x3, #1
    cmp x3, #32
    b.lo LtreeKeyByte
    b LbadTree
LtreeKeyMatch:
    cbnz x17, LbadTree
    ldr w11, [x8, #32]
    cmp w11, w2
    b.ne LbadTree
    add x17, x8, #36
LtreePropNext:
    mov x8, x18
    sub w10, w10, #1
    b LtreeKey
LtreeValue:
    cbz x17, LbadTree
    mov x8, x17
    ret
LbadTree:
    hvc #4
LbadANSEvent:
    hvc #5
LbadFrameEvent:
    hvc #6
LbadRouteBank:
    hvc #7
LbadRouteBit:
    hvc #8
LbadWindow:
    hvc #9

LnameKey:    .asciz "name"
LmemoryName: .asciz "memory"
LchosenName: .asciz "chosen"
LmapName:    .asciz "memory-map"
LregKey:     .asciz "reg"
LchipKey:    .asciz "chip-id"
LboardKey:   .asciz "board-id"
LarmIOName:  .asciz "arm-io"
LaicName:    .asciz "aic"
LuartName:   .asciz "uart0"
LansName:    .asciz "ans"
LgraphicsName: .asciz "gfx-asc"
LdcpName:    .asciz "dcp"
LhandleKey:  .asciz "AAPL,phandle"
LparentKey:  .asciz "interrupt-parent"
LentriesKey: .asciz "nvme-queue-entries"
LvectorKey:  .asciz "nvme-interrupt-idx"
LinterruptsKey: .asciz "interrupts"
LrangesKey:  .asciz "ranges"
LpowerKey:   .asciz "power-gates"
LclockKey:   .asciz "clock-gates"
