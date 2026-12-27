import Foundation

// MARK: - Dual-View SPRR Shadow Stage-1 Table Tests

func testGFXShadowTables() throws {
    try testGFXShadowLeafTranslation()
    try testGFXShadowFullCommandOneSequence()
    try testGFXShadowRejectionsAndAtomicity()
    print("Verified dual-view EL1/GL1 SPRR shadow tables, 11-entry command-1 sync and atomic rejections")
}

private func testGFXShadowLeafTranslation() throws {
    let sprr: UInt64 = 0xA0E5_8016_F030_C000
    let pa: UInt64 = 0x8_0005_4000
    let nG: UInt64 = 1 << 11

    // Zero descriptor stays zero in both views.
    try check(try VPhoneGFXShadowTables.translateLeaf(0, sprrEL1: sprr, guarded: false) == 0)
    try check(try VPhoneGFXShadowTables.translateLeaf(0, sprrEL1: sprr, guarded: true) == 0)

    // Index 12 (0x4c3): nibble 0x5 -> GL1 r-x, EL1 r-x.
    let textBefore = pa | 0x4C3
    let textBeforeEL1 = try VPhoneGFXShadowTables.translateLeaf(textBefore, sprrEL1: sprr, guarded: false)
    let textBeforeGL1 = try VPhoneGFXShadowTables.translateLeaf(textBefore, sprrEL1: sprr, guarded: true)
    try check(textBeforeEL1 == (pa | 0x0040_0000_0000_0483 | nG))
    try check(textBeforeGL1 == textBeforeEL1)

    // Index 8 (0x483): nibble 0x6 -> GL1 r-x, EL1 r-- (EL1 gets PXN=1!).
    let textAfter = pa | 0x483
    let textAfterEL1 = try VPhoneGFXShadowTables.translateLeaf(textAfter, sprrEL1: sprr, guarded: false)
    let textAfterGL1 = try VPhoneGFXShadowTables.translateLeaf(textAfter, sprrEL1: sprr, guarded: true)
    try check(textAfterEL1 == (pa | 0x0060_0000_0000_0483 | nG))
    try check(textAfterGL1 == (pa | 0x0040_0000_0000_0483 | nG))
    try check((textAfterEL1 >> 53) & 1 == 1 && (textAfterGL1 >> 53) & 1 == 0)

    // Index 7 (0x0060_..._0443): nibble 0xF -> GL1 rw-, EL1 rw- (AP=00, PXN=1, UXN=1, PAN-safe).
    let dataBefore = pa | 0x0060_0000_0000_0443
    let dataBeforeEL1 = try VPhoneGFXShadowTables.translateLeaf(dataBefore, sprrEL1: sprr, guarded: false)
    let dataBeforeGL1 = try VPhoneGFXShadowTables.translateLeaf(dataBefore, sprrEL1: sprr, guarded: true)
    try check(dataBeforeEL1 == (pa | 0x0060_0000_0000_0403 | nG))
    try check(dataBeforeGL1 == dataBeforeEL1)

    // Index 13 (0x0020_..._06c3 and 0x0020_..._04cb): nibble 0xE -> GL1 rw-, EL1 r-- (preserves SH/AttrIndx).
    let stackAfter = pa | 0x0020_0000_0000_06C3
    let stackAfterEL1 = try VPhoneGFXShadowTables.translateLeaf(stackAfter, sprrEL1: sprr, guarded: false)
    let stackAfterGL1 = try VPhoneGFXShadowTables.translateLeaf(stackAfter, sprrEL1: sprr, guarded: true)
    try check(stackAfterEL1 == (pa | 0x0060_0000_0000_0683 | nG))
    try check(stackAfterGL1 == (pa | 0x0060_0000_0000_0603 | nG))
    try check((stackAfterEL1 >> 6) & 3 == 2 && (stackAfterGL1 >> 6) & 3 == 0)

    let aliasAfter = pa | 0x0020_0000_0000_04CB
    let aliasAfterEL1 = try VPhoneGFXShadowTables.translateLeaf(aliasAfter, sprrEL1: sprr, guarded: false)
    let aliasAfterGL1 = try VPhoneGFXShadowTables.translateLeaf(aliasAfter, sprrEL1: sprr, guarded: true)
    try check(aliasAfterEL1 == (pa | 0x0060_0000_0000_048B | nG))
    try check(aliasAfterGL1 == (pa | 0x0060_0000_0000_040B | nG))

    // Index 11 (nibble 0x8 -> GL1 r--, EL1 ---): EL1 becomes invalid (0), GL1 gets r--.
    let idx11Leaf = pa | (UInt64(2) << 6) | (UInt64(3) << 53) | 0x403
    try check(try VPhoneGFXShadowTables.translateLeaf(idx11Leaf, sprrEL1: sprr, guarded: false) == 0)
    try check(try VPhoneGFXShadowTables.translateLeaf(idx11Leaf, sprrEL1: sprr, guarded: true) == (pa | 0x0060_0000_0000_0483 | nG))

    // Special SPRR EL1 nibbles: 7 -> --- (unmapped in EL1, r-x in GL1); 9 -> --x (rejected in EL1, r-- in GL1).
    let specialSPRR: UInt64 = 0x0000_0000_0000_0097 // index 0 = 0x7, index 1 = 0x9
    let idx0Leaf = pa | 0x403
    let idx1Leaf = pa | (UInt64(1) << 53) | 0x403
    try check(try VPhoneGFXShadowTables.translateLeaf(idx0Leaf, sprrEL1: specialSPRR, guarded: false) == 0)
    try check(try VPhoneGFXShadowTables.permission(forLeaf: idx0Leaf, sprrEL1: specialSPRR, guarded: true) == .rx)
    try rejects { _ = try VPhoneGFXShadowTables.translateLeaf(idx1Leaf, sprrEL1: specialSPRR, guarded: false) }
    try check(try VPhoneGFXShadowTables.permission(forLeaf: idx1Leaf, sprrEL1: specialSPRR, guarded: true) == .ro)

    // Invalid descriptor types, reserved bits (Contiguous/DBM), and PA >= 2^36 must be rejected.
    try rejects { _ = try VPhoneGFXShadowTables.translateLeaf(pa | 1, sprrEL1: sprr, guarded: true) }
    try rejects { _ = try VPhoneGFXShadowTables.translateLeaf(pa | 2, sprrEL1: sprr, guarded: true) }
    try rejects { _ = try VPhoneGFXShadowTables.translateLeaf(pa | 0x4C3 | (1 << 52), sprrEL1: sprr, guarded: true) }
    try rejects { _ = try VPhoneGFXShadowTables.translateLeaf(pa | 0x4C3 | (1 << 51), sprrEL1: sprr, guarded: true) }
    try rejects { _ = try VPhoneGFXShadowTables.translateLeaf((1 << 36) | 0x4C3, sprrEL1: sprr, guarded: true) }
}

private func testGFXShadowFullCommandOneSequence() throws {
    let page = VPhoneDeviceRAM.pageSize
    let high: UInt64 = 0xFFFF_FF80_0000_0000
    let base = VPhoneASCPreload.isolatedBase
    let control: UInt64 = 0x1_4019_8080
    let sprr: UInt64 = 0xA0E5_8016_F030_C000
    let aliasBase: UInt64 = high + 0x1FE_0000
    let l3Alias: UInt64 = high + 0x1FE_8000
    let instruction: UInt32 = 0xF836_7AA8 // STR X8, [X21, X22, LSL #3]

    for (textSize, rootOffset, codeIdx, stackIdx, siteOffset): (Int, UInt64, UInt64, UInt64, UInt64) in [
        (0x54000, 0x7C000, 18, 21, 0x48D68),
        (0x60000, 0x88000, 21, 24, 0x54D68),
    ] {
        let root = base + rootOffset
        let el1Base = base + VPhoneGFXShadowTables.el1ShadowOffset
        let gl1Base = base + VPhoneGFXShadowTables.gl1ShadowOffset
        var guest = Data(count: VPhoneGFXShadowTables.tableBytes)
        guest.putLE(root + UInt64(page) + 0x403, at: 0)
        guest.putLE(root + UInt64(2 * page) + 0x403, at: page)
        let textPages = textSize / page
        for i in 0 ..< (textPages + 41) {
            let pa = base + UInt64(i * page)
            let flags: UInt64 = i < textPages ? 0x4C3 : 0x0060_0000_0000_0443
            guest.putLE(pa | flags, at: 2 * page + i * 8)
        }
        for i in 0 ..< 8 {
            guest.putLE((root + UInt64(i * page)) | 0x0060_0000_0000_044B, at: 2 * page + (2040 + i) * 8)
        }

        var shadow = try VPhoneGFXShadowTables(guestRoot: root, el1ShadowBase: el1Base,
                                               gl1ShadowBase: gl1Base, sprrEL1: sprr,
                                               control: control, guestTables: guest)
        try check(try shadow.isolationCounts() == (0, 0))

        func writeEntry(index: UInt64, value: UInt64) throws -> VPhoneGFXShadowTables.Update {
            let far = l3Alias + index * 8
            let ipa = root + UInt64(2 * page) + index * 8
            return try shadow.applyTableWrite(guarded: true, pc: high + siteOffset,
                                              instruction: instruction, far: far, ipa: ipa,
                                              virtual: high, text: textSize) { reg in
                switch reg {
                case 21: l3Alias
                case 22: index
                case 8: value
                default: 0
                }
            }
        }

        // Region 0: all 8 table aliases (2040..2047) transition EL1 rw- -> r-- while GL1 stays rw-.
        // Crucially, iteration 3 (index 2043, +0x1febfd8) continues seamlessly after iteration 2 (2042).
        for i in 0 ..< 8 {
            let index = UInt64(2040 + i)
            let newPTE = (root + UInt64(i * page)) | 0x0020_0000_0000_04CB
            let update = try writeEntry(index: index, value: newPTE)
            try check(update.el1Before == .rw && update.el1After == .ro)
            try check(update.gl1Before == .rw && update.gl1After == .rw)
            // After updating alias page 2 (index 2042), verify GL1 shadow STILL maps +0x1fe8000 RW
            // while EL1 shadow maps +0x1fe8000 RO!
            if i == 2 {
                let gl1Walk = try VPhoneGFXWalk(address: l3Alias, control: control, root: gl1Base,
                                                base: gl1Base, tables: shadow.gl1Shadow)
                let el1Walk = try VPhoneGFXWalk(address: l3Alias, control: control, root: el1Base,
                                                base: el1Base, tables: shadow.el1Shadow)
                try check(gl1Walk.physical == root + UInt64(2 * page) && el1Walk.physical == root + UInt64(2 * page))
                try check((gl1Walk.leaf >> 6) & 3 == 0 && (el1Walk.leaf >> 6) & 3 == 2)
            }
        }

        // Region 3: __gxf_code (1 page) transitions EL1 r-x -> r-- (PXN=1), GL1 stays r-x (PXN=0).
        let codeUpdate = try writeEntry(index: codeIdx, value: (base + codeIdx * UInt64(page)) | 0x483)
        try check(codeUpdate.el1Before == .rx && codeUpdate.el1After == .ro)
        try check(codeUpdate.gl1Before == .rx && codeUpdate.gl1After == .rx)

        // Region 4: __gxf_data (both page 0 stack AND page 1 globals) transition EL1 rw- -> r--, GL1 stays rw-.
        for delta: UInt64 in [0, 1] {
            let idx = stackIdx + delta
            let update = try writeEntry(index: idx, value: (base + idx * UInt64(page)) | 0x0020_0000_0000_06C3)
            try check(update.el1Before == .rw && update.el1After == .ro)
            try check(update.gl1Before == .rw && update.gl1After == .rw)
        }

        try check(shadow.updates.count == 11)
        let report = try shadow.report(dispatcherReturnedTo: 0xA98)
        try check(report.el1RestrictedPages == 11 && report.gl1WritableProtectedPages == 10)
        try check(report.el1ASID == 1 && report.gl1ASID == 2 && report.dispatcherReturnedTo == 0xA98)

        // Verify independent TTBR1 walks through both shadow tables for code, stack, globals and aliases.
        let codeVA = high + codeIdx * UInt64(page)
        let stackVA = high + stackIdx * UInt64(page)
        let globalsVA = high + (stackIdx + 1) * UInt64(page)
        for (va, expectedPA, el1AP, el1PXN, gl1AP, gl1PXN): (UInt64, UInt64, UInt64, UInt64, UInt64, UInt64) in [
            (codeVA, base + codeIdx * UInt64(page), 2, 1, 2, 0),
            (stackVA, base + stackIdx * UInt64(page), 2, 1, 0, 1),
            (globalsVA, base + (stackIdx + 1) * UInt64(page), 2, 1, 0, 1),
            (aliasBase, root, 2, 1, 0, 1),
        ] {
            let el1Walk = try VPhoneGFXWalk(address: va, control: control, root: el1Base,
                                            base: el1Base, tables: shadow.el1Shadow)
            let gl1Walk = try VPhoneGFXWalk(address: va, control: control, root: gl1Base,
                                            base: gl1Base, tables: shadow.gl1Shadow)
            try check(el1Walk.physical == expectedPA && gl1Walk.physical == expectedPA)
            try check((el1Walk.leaf >> 6) & 3 == el1AP && (el1Walk.leaf >> 53) & 1 == el1PXN && (el1Walk.leaf >> 11) & 1 == 1)
            try check((gl1Walk.leaf >> 6) & 3 == gl1AP && (gl1Walk.leaf >> 53) & 1 == gl1PXN && (gl1Walk.leaf >> 11) & 1 == 1)
        }

        // Clearing a leaf with XZR (Rt == 31) is valid and sets both shadows to 0.
        let zeroStore: UInt32 = (instruction & ~31) | 31
        let clearUpdate = try shadow.applyTableWrite(guarded: true, pc: high + siteOffset,
                                                     instruction: zeroStore, far: l3Alias + 30 * 8,
                                                     ipa: root + UInt64(2 * page) + 30 * 8,
                                                     virtual: high, text: textSize) { reg in
            switch reg {
            case 21: l3Alias
            case 22: 30
            default: 0
            }
        }
        try check(clearUpdate.after == 0 && clearUpdate.el1After == .none && clearUpdate.gl1After == .none)
        try check(shadow.el1Shadow.u64(2 * page + 30 * 8) == 0 && shadow.gl1Shadow.u64(2 * page + 30 * 8) == 0)
    }
}

private func testGFXShadowRejectionsAndAtomicity() throws {
    let page = VPhoneDeviceRAM.pageSize
    let high: UInt64 = 0xFFFF_FF80_0000_0000
    let base = VPhoneASCPreload.isolatedBase
    let root = base + 0x7C000
    let el1Base = base + VPhoneGFXShadowTables.el1ShadowOffset
    let gl1Base = base + VPhoneGFXShadowTables.gl1ShadowOffset
    let control: UInt64 = 0x1_4019_8080
    let sprr: UInt64 = 0xA0E5_8016_F030_C000
    let l3Alias: UInt64 = high + 0x1FE_8000
    let instruction: UInt32 = 0xF836_7AA8

    var valid = Data(count: VPhoneGFXShadowTables.tableBytes)
    valid.putLE(root + UInt64(page) + 0x403, at: 0)
    valid.putLE(root + UInt64(2 * page) + 0x403, at: page)
    valid.putLE((base + 0x48000) | 0x4C3, at: 2 * page + 18 * 8)
    valid.putLE((root + UInt64(2 * page)) | 0x0020_0000_0000_04CB, at: 2 * page + 2042 * 8)

    // Init validation: overlapping shadow bases, misaligned roots, wrong control, wrong size,
    // L1 entries >= 8 nonzero, cycles, block descriptors, cross-level page reuse.
    try rejects { _ = try VPhoneGFXShadowTables(guestRoot: root, el1ShadowBase: root, gl1ShadowBase: gl1Base, sprrEL1: sprr, control: control, guestTables: valid) }
    try rejects { _ = try VPhoneGFXShadowTables(guestRoot: root, el1ShadowBase: el1Base, gl1ShadowBase: el1Base + UInt64(page), sprrEL1: sprr, control: control, guestTables: valid) }
    try rejects { _ = try VPhoneGFXShadowTables(guestRoot: root + 8, el1ShadowBase: el1Base, gl1ShadowBase: gl1Base, sprrEL1: sprr, control: control, guestTables: valid) }
    try rejects { _ = try VPhoneGFXShadowTables(guestRoot: root, el1ShadowBase: el1Base, gl1ShadowBase: gl1Base, sprrEL1: sprr, control: control ^ 1, guestTables: valid) }
    try rejects { _ = try VPhoneGFXShadowTables(guestRoot: root, el1ShadowBase: el1Base, gl1ShadowBase: gl1Base, sprrEL1: sprr, control: control, guestTables: valid.dropLast()) }

    var badL1High = valid; badL1High.putLE(root + UInt64(page) + 0x403, at: 8 * 8)
    try rejects { _ = try VPhoneGFXShadowTables(guestRoot: root, el1ShadowBase: el1Base, gl1ShadowBase: gl1Base, sprrEL1: sprr, control: control, guestTables: badL1High) }

    var l1Cycle = valid; l1Cycle.putLE(root | 0x403, at: 0)
    try rejects { _ = try VPhoneGFXShadowTables(guestRoot: root, el1ShadowBase: el1Base, gl1ShadowBase: gl1Base, sprrEL1: sprr, control: control, guestTables: l1Cycle) }

    var l2Block = valid; l2Block.putLE(base | 0x401, at: page)
    try rejects { _ = try VPhoneGFXShadowTables(guestRoot: root, el1ShadowBase: el1Base, gl1ShadowBase: gl1Base, sprrEL1: sprr, control: control, guestTables: l2Block) }

    var crossLevel = valid; crossLevel.putLE(root + UInt64(page) + 0x403, at: page)
    try rejects { _ = try VPhoneGFXShadowTables(guestRoot: root, el1ShadowBase: el1Base, gl1ShadowBase: gl1Base, sprrEL1: sprr, control: control, guestTables: crossLevel) }

    var shadow = try VPhoneGFXShadowTables(guestRoot: root, el1ShadowBase: el1Base,
                                           gl1ShadowBase: gl1Base, sprrEL1: sprr,
                                           control: control, guestTables: valid)
    let savedGuest = shadow.guestTables, savedEL1 = shadow.el1Shadow, savedGL1 = shadow.gl1Shadow

    let goodFAR = l3Alias + 18 * 8
    let goodIPA = root + UInt64(2 * page) + 18 * 8
    let goodValue = (base + 0x48000) | 0x483

    // Reject EL1 writes, wrong opcode, SP as Rn/Rm, mismatched FAR, misaligned IPA, out-of-range PC/IPA, invalid PTE.
    try rejects {
        _ = try shadow.applyTableWrite(guarded: false, pc: high + 0x48D68, instruction: instruction,
                                       far: goodFAR, ipa: goodIPA, virtual: high, text: 0x54000) {
            $0 == 21 ? l3Alias : ($0 == 22 ? 18 : goodValue)
        }
    }
    try rejects {
        _ = try shadow.applyTableWrite(guarded: true, pc: high + 0x48D68, instruction: instruction ^ (1 << 22),
                                       far: goodFAR, ipa: goodIPA, virtual: high, text: 0x54000) {
            $0 == 21 ? l3Alias : ($0 == 22 ? 18 : goodValue)
        }
    }
    try rejects {
        _ = try shadow.applyTableWrite(guarded: true, pc: high + 0x48D68, instruction: instruction,
                                       far: goodFAR + 8, ipa: goodIPA, virtual: high, text: 0x54000) {
            $0 == 21 ? l3Alias : ($0 == 22 ? 18 : goodValue)
        }
    }
    try rejects {
        _ = try shadow.applyTableWrite(guarded: true, pc: high + 0x48D68, instruction: instruction,
                                       far: goodFAR, ipa: goodIPA + 4, virtual: high, text: 0x54000) {
            $0 == 21 ? l3Alias : ($0 == 22 ? 18 : goodValue)
        }
    }
    try rejects {
        _ = try shadow.applyTableWrite(guarded: true, pc: high + 0x54000, instruction: instruction,
                                       far: goodFAR, ipa: goodIPA, virtual: high, text: 0x54000) {
            $0 == 21 ? l3Alias : ($0 == 22 ? 18 : goodValue)
        }
    }
    // Invalid leaf write (block bit 0b01) must fail atomically without mutating guest or shadow buffers!
    try rejects {
        _ = try shadow.applyTableWrite(guarded: true, pc: high + 0x48D68, instruction: instruction,
                                       far: goodFAR, ipa: goodIPA, virtual: high, text: 0x54000) {
            $0 == 21 ? l3Alias : ($0 == 22 ? 18 : (base + 0x48000) | 0x481)
        }
    }
    try check(shadow.guestTables == savedGuest && shadow.el1Shadow == savedEL1 &&
              shadow.gl1Shadow == savedGL1 && shadow.updates.isEmpty)

    // Reject writes through an alias that SPRR GL1 marks read-only (index 15 -> 0xA -> r--/r--).
    var roAlias = valid
    roAlias.putLE((root + UInt64(2 * page)) | 0x0060_0000_0000_04CB, at: 2 * page + 2042 * 8)
    var roShadow = try VPhoneGFXShadowTables(guestRoot: root, el1ShadowBase: el1Base,
                                             gl1ShadowBase: gl1Base, sprrEL1: sprr,
                                             control: control, guestTables: roAlias)
    try rejects {
        _ = try roShadow.applyTableWrite(guarded: true, pc: high + 0x48D68, instruction: instruction,
                                         far: goodFAR, ipa: goodIPA, virtual: high, text: 0x54000) {
            $0 == 21 ? l3Alias : ($0 == 22 ? 18 : goodValue)
        }
    }
}
