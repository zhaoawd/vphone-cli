import Foundation

// MARK: - Dual-View SPRR Shadow Stage-1 Table Tests

func testH26GFXShadowTables() throws {
    try testGFXShadowLeafTranslation()
    try testGFXShadowFullCommandOneSequence()
    try testGFXShadowCommandTenHierarchyGrowth()
    try testGFXShadowSharedRegion()
    try testGFXShadowRejectionsAndAtomicity()
    print("Verified dual-view EL1/GL1 SPRR shadow tables, command-1/0x10/shared-region sync and atomic rejections")
}

private func testGFXShadowLeafTranslation() throws {
    let sprr: UInt64 = 0xA0E5_8016_F030_C000
    let pa: UInt64 = 0x8_0005_4000
    let nG: UInt64 = 1 << 11

    // Zero descriptor and RTKit's 42-bit invalid-leaf sentinel stay unmapped in both views.
    try check(try VPhoneH26GFXShadowTables.translateLeaf(0, sprrEL1: sprr, guarded: false) == 0)
    try check(try VPhoneH26GFXShadowTables.translateLeaf(0, sprrEL1: sprr, guarded: true) == 0)
    try check(try VPhoneH26GFXShadowTables.translateLeaf(VPhoneH26GFXShadowTables.invalidLeafSentinel, sprrEL1: sprr, guarded: false) == 0)
    try check(try VPhoneH26GFXShadowTables.translateLeaf(VPhoneH26GFXShadowTables.invalidLeafSentinel, sprrEL1: sprr, guarded: true) == 0)
    // Device MMIO leaf (AttrIndx=1, AF=1, SPRR index 7 -> rw-/rw-).
    let mmioLeaf: UInt64 = 0x0060_0002_0640_0447
    try check(try VPhoneH26GFXShadowTables.permission(forLeaf: mmioLeaf, sprrEL1: sprr, guarded: false) == .rw)
    try check(try VPhoneH26GFXShadowTables.permission(forLeaf: mmioLeaf, sprrEL1: sprr, guarded: true) == .rw)
    let mmioShadow = try VPhoneH26GFXShadowTables.translateLeaf(mmioLeaf, sprrEL1: sprr, guarded: false)
    try check(mmioShadow == (0x0060_0002_0640_0407 | nG))
    try check(try VPhoneH26GFXShadowTables.translateLeaf(mmioLeaf, sprrEL1: sprr, guarded: true) == mmioShadow)

    // Index 12 (0x4c3): nibble 0x5 -> GL1 r-x, EL1 r-x.
    let textBefore = pa | 0x4C3
    let textBeforeEL1 = try VPhoneH26GFXShadowTables.translateLeaf(textBefore, sprrEL1: sprr, guarded: false)
    let textBeforeGL1 = try VPhoneH26GFXShadowTables.translateLeaf(textBefore, sprrEL1: sprr, guarded: true)
    try check(textBeforeEL1 == (pa | 0x0040_0000_0000_0483 | nG))
    try check(textBeforeGL1 == textBeforeEL1)

    // Index 8 (0x483): nibble 0x6 -> GL1 r-x, EL1 r-- (EL1 gets PXN=1!).
    let textAfter = pa | 0x483
    let textAfterEL1 = try VPhoneH26GFXShadowTables.translateLeaf(textAfter, sprrEL1: sprr, guarded: false)
    let textAfterGL1 = try VPhoneH26GFXShadowTables.translateLeaf(textAfter, sprrEL1: sprr, guarded: true)
    try check(textAfterEL1 == (pa | 0x0060_0000_0000_0483 | nG))
    try check(textAfterGL1 == (pa | 0x0040_0000_0000_0483 | nG))
    try check((textAfterEL1 >> 53) & 1 == 1 && (textAfterGL1 >> 53) & 1 == 0)

    // Index 7 (0x0060_..._0443): nibble 0xF -> GL1 rw-, EL1 rw- (AP=00, PXN=1, UXN=1, PAN-safe).
    let dataBefore = pa | 0x0060_0000_0000_0443
    let dataBeforeEL1 = try VPhoneH26GFXShadowTables.translateLeaf(dataBefore, sprrEL1: sprr, guarded: false)
    let dataBeforeGL1 = try VPhoneH26GFXShadowTables.translateLeaf(dataBefore, sprrEL1: sprr, guarded: true)
    try check(dataBeforeEL1 == (pa | 0x0060_0000_0000_0403 | nG))
    try check(dataBeforeGL1 == dataBeforeEL1)

    // Index 13 (0x0020_..._06c3 and 0x0020_..._04cb): nibble 0xE -> GL1 rw-, EL1 r-- (preserves SH/AttrIndx).
    let stackAfter = pa | 0x0020_0000_0000_06C3
    let stackAfterEL1 = try VPhoneH26GFXShadowTables.translateLeaf(stackAfter, sprrEL1: sprr, guarded: false)
    let stackAfterGL1 = try VPhoneH26GFXShadowTables.translateLeaf(stackAfter, sprrEL1: sprr, guarded: true)
    try check(stackAfterEL1 == (pa | 0x0060_0000_0000_0683 | nG))
    try check(stackAfterGL1 == (pa | 0x0060_0000_0000_0603 | nG))
    try check((stackAfterEL1 >> 6) & 3 == 2 && (stackAfterGL1 >> 6) & 3 == 0)

    let aliasAfter = pa | 0x0020_0000_0000_04CB
    let aliasAfterEL1 = try VPhoneH26GFXShadowTables.translateLeaf(aliasAfter, sprrEL1: sprr, guarded: false)
    let aliasAfterGL1 = try VPhoneH26GFXShadowTables.translateLeaf(aliasAfter, sprrEL1: sprr, guarded: true)
    try check(aliasAfterEL1 == (pa | 0x0060_0000_0000_048B | nG))
    try check(aliasAfterGL1 == (pa | 0x0060_0000_0000_040B | nG))

    // Index 11 (nibble 0x8 -> GL1 r--, EL1 ---): EL1 becomes invalid (0), GL1 gets r--.
    let idx11Leaf = pa | (UInt64(2) << 6) | (UInt64(3) << 53) | 0x403
    try check(try VPhoneH26GFXShadowTables.translateLeaf(idx11Leaf, sprrEL1: sprr, guarded: false) == 0)
    try check(try VPhoneH26GFXShadowTables.translateLeaf(idx11Leaf, sprrEL1: sprr, guarded: true) == (pa | 0x0060_0000_0000_0483 | nG))

    // Special SPRR EL1 nibbles: 7 -> --- (unmapped in EL1, r-x in GL1); 9 -> --x (rejected in EL1, r-- in GL1).
    let specialSPRR: UInt64 = 0x0000_0000_0000_0097 // index 0 = 0x7, index 1 = 0x9
    let idx0Leaf = pa | 0x403
    let idx1Leaf = pa | (UInt64(1) << 53) | 0x403
    try check(try VPhoneH26GFXShadowTables.translateLeaf(idx0Leaf, sprrEL1: specialSPRR, guarded: false) == 0)
    try check(try VPhoneH26GFXShadowTables.permission(forLeaf: idx0Leaf, sprrEL1: specialSPRR, guarded: true) == .rx)
    try rejects { _ = try VPhoneH26GFXShadowTables.translateLeaf(idx1Leaf, sprrEL1: specialSPRR, guarded: false) }
    try check(try VPhoneH26GFXShadowTables.permission(forLeaf: idx1Leaf, sprrEL1: specialSPRR, guarded: true) == .ro)

    // Invalid descriptor types, reserved bits (Contiguous/DBM), and PA >= 2^36 must be rejected.
    try rejects { _ = try VPhoneH26GFXShadowTables.translateLeaf(pa | 1, sprrEL1: sprr, guarded: true) }
    try rejects { _ = try VPhoneH26GFXShadowTables.translateLeaf(pa | 2, sprrEL1: sprr, guarded: true) }
    try rejects { _ = try VPhoneH26GFXShadowTables.translateLeaf(pa | 0x4C3 | (1 << 52), sprrEL1: sprr, guarded: true) }
    try rejects { _ = try VPhoneH26GFXShadowTables.translateLeaf(pa | 0x4C3 | (1 << 51), sprrEL1: sprr, guarded: true) }
    try rejects { _ = try VPhoneH26GFXShadowTables.translateLeaf((1 << 36) | 0x4C3, sprrEL1: sprr, guarded: true) }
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
        let el1Base = base + VPhoneH26GFXShadowTables.el1ShadowOffset
        let gl1Base = base + VPhoneH26GFXShadowTables.gl1ShadowOffset
        var guest = Data(count: VPhoneH26GFXShadowTables.tableBytes)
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

        var shadow = try VPhoneH26GFXShadowTables(guestRoot: root, el1ShadowBase: el1Base,
                                               gl1ShadowBase: gl1Base, sprrEL1: sprr,
                                               control: control, guestTables: guest)
        try check(try shadow.isolationCounts() == (0, 0))

        func writeEntry(index: UInt64, value: UInt64) throws -> VPhoneH26GFXShadowTables.Update {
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
                let gl1Walk = try VPhoneH26GFXWalk(address: l3Alias, control: control, root: gl1Base,
                                                base: gl1Base, tables: shadow.gl1Shadow)
                let el1Walk = try VPhoneH26GFXWalk(address: l3Alias, control: control, root: el1Base,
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
            let el1Walk = try VPhoneH26GFXWalk(address: va, control: control, root: el1Base,
                                            base: el1Base, tables: shadow.el1Shadow)
            let gl1Walk = try VPhoneH26GFXWalk(address: va, control: control, root: gl1Base,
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
        try shadow.verifySynthesisParity()
    }
}

private func testGFXShadowCommandTenHierarchyGrowth() throws {
    let page = VPhoneDeviceRAM.pageSize
    let high: UInt64 = 0xFFFF_FF80_0000_0000
    let base = VPhoneASCPreload.isolatedBase
    let control: UInt64 = 0x1_4019_8080
    let sprr: UInt64 = 0xA0E5_8016_F030_C000
    let aliasBase: UInt64 = high + 0x1FE_0000
    let fillInsn: UInt32 = 0xF828_780C   // STR X12, [X0, X8, LSL #3]
    let linkInsn: UInt32 = 0xF83B_5A88   // STR X8, [X20, W27, UXTW #3]
    let leafInsn: UInt32 = 0xF836_7AA8   // STR X8, [X21, X22, LSL #3]

    for (textSize, rootOffset, fillSite, linkSite, leafSite): (Int, UInt64, UInt64, UInt64, UInt64) in [
        (0x54000, 0x7C000, 0x4C4E8, 0x48F14, 0x48D68),
        (0x60000, 0x88000, 0x584E8, 0x54F14, 0x54D68),
    ] {
        let root = base + rootOffset
        let el1Base = base + VPhoneH26GFXShadowTables.el1ShadowOffset
        let gl1Base = base + VPhoneH26GFXShadowTables.gl1ShadowOffset
        var guest = Data(count: VPhoneH26GFXShadowTables.tableBytes)
        guest.putLE(root + UInt64(page) + 0x403, at: 0)
        guest.putLE(root + UInt64(2 * page) + 0x403, at: page)
        for i in 0 ..< 8 {
            // Post-command-1 alias permissions: EL1 r--, GL1 rw-.
            guest.putLE((root + UInt64(i * page)) | 0x0020_0000_0000_04CB, at: 2 * page + (2040 + i) * 8)
        }
        var shadow = try VPhoneH26GFXShadowTables(guestRoot: root, el1ShadowBase: el1Base,
                                               gl1ShadowBase: gl1Base, sprrEL1: sprr,
                                               control: control, guestTables: guest)

        // When allowHierarchyGrowth == false (gfx-shadow), unlinked fills, L1/L2 links and UXTW #3 are rejected.
        let p3Alias = aliasBase + UInt64(3 * page)
        let p3IPA = root + UInt64(3 * page)
        try rejects {
            _ = try shadow.applyGuardedTableWrite(guarded: true, pc: high + fillSite, instruction: fillInsn,
                                                  far: p3Alias, ipa: p3IPA, virtual: high, text: textSize,
                                                  allowHierarchyGrowth: false) {
                $0 == 0 ? p3Alias : ($0 == 8 ? 0 : VPhoneH26GFXShadowTables.invalidTableSentinel)
            }
        }
        try rejects {
            _ = try shadow.applyGuardedTableWrite(guarded: true, pc: high + linkSite, instruction: linkInsn,
                                                  far: aliasBase + 8, ipa: root + 8, virtual: high, text: textSize,
                                                  allowHierarchyGrowth: false) {
                $0 == 20 ? aliasBase : ($0 == 27 ? 1 : (p3IPA | 0x403))
            }
        }
        try check(shadow.initializedTableEntries == 0 && shadow.tableLinks.isEmpty && shadow.updates.isEmpty)

        // Unlinked page 3 must reject non-sentinel writes atomically.
        let beforeNonSentinel = shadow.guestTables
        try rejects {
            _ = try shadow.applyGuardedTableWrite(guarded: true, pc: high + fillSite, instruction: fillInsn,
                                                  far: p3Alias, ipa: p3IPA, virtual: high, text: textSize,
                                                  allowHierarchyGrowth: true) {
                $0 == 0 ? p3Alias : ($0 == 8 ? 0 : (0x206400000 | 0x447))
            }
        }
        try check(shadow.guestTables == beforeNonSentinel && shadow.initializedTableEntries == 0)

        // Initialize unlinked L2 page 3 with invalidTableSentinel (sample entries + L2[128]).
        let el1BeforeFill = shadow.el1Shadow, gl1BeforeFill = shadow.gl1Shadow
        for idx: UInt64 in [0, 1, 128, 2047] {
            let res = try shadow.applyGuardedTableWrite(guarded: true, pc: high + fillSite, instruction: fillInsn,
                                                        far: p3Alias + idx * 8, ipa: p3IPA + idx * 8,
                                                        virtual: high, text: textSize, allowHierarchyGrowth: true) {
                $0 == 0 ? p3Alias : ($0 == 8 ? idx : VPhoneH26GFXShadowTables.invalidTableSentinel)
            }
            try check(!res.shadowChanged && res.kind == .initializedEntry)
        }
        try check(shadow.initializedTableEntries == 4 && shadow.el1Shadow == el1BeforeFill && shadow.gl1Shadow == gl1BeforeFill)

        // Link L1[1] -> page 3 via UXTW #3 with nonzero upper 32 bits in X27 (verifies W27 zero-extension).
        let l1Link = try shadow.applyGuardedTableWrite(guarded: true, pc: high + linkSite, instruction: linkInsn,
                                                       far: aliasBase + 8, ipa: root + 8,
                                                       virtual: high, text: textSize, allowHierarchyGrowth: true) {
            switch $0 {
            case 20: aliasBase
            case 27: 0xDEAD_BEEF_0000_0001
            case 8: p3IPA | 0x403
            default: 0
            }
        }
        try check(l1Link.shadowChanged)
        guard case let .tableLink(link1) = l1Link.kind else { throw TestFailure("Expected L1 table link") }
        try check(link1.level == 1 && link1.childPage == 3 && link1.offset == 8)

        // Initialize unlinked L3 page 4 with invalidLeafSentinel and link L2[128] -> page 4.
        let p4Alias = aliasBase + UInt64(4 * page)
        let p4IPA = root + UInt64(4 * page)
        for idx: UInt64 in 0 ..< 8 {
            let res = try shadow.applyGuardedTableWrite(guarded: true, pc: high + fillSite, instruction: fillInsn,
                                                        far: p4Alias + idx * 8, ipa: p4IPA + idx * 8,
                                                        virtual: high, text: textSize, allowHierarchyGrowth: true) {
                $0 == 0 ? p4Alias : ($0 == 8 ? idx : VPhoneH26GFXShadowTables.invalidLeafSentinel)
            }
            try check(!res.shadowChanged)
        }
        let l2Link = try shadow.applyGuardedTableWrite(guarded: true, pc: high + linkSite, instruction: linkInsn,
                                                       far: p3Alias + 128 * 8, ipa: p3IPA + 128 * 8,
                                                       virtual: high, text: textSize, allowHierarchyGrowth: true) {
            switch $0 {
            case 20: p3Alias
            case 27: 0xCAFE_BABE_0000_0080
            case 8: p4IPA | 0x403
            default: 0
            }
        }
        guard case let .tableLink(link2) = l2Link.kind else { throw TestFailure("Expected L2 table link") }
        try check(link2.level == 2 && link2.childPage == 4 && link2.offset == 3 * page + 128 * 8)

        // Write 8 device leaves covering [0x206400000, +0x20000) at 0xffffff9100000000.
        for i: UInt64 in 0 ..< 8 {
            let pte = (0x2_0640_0000 + i * UInt64(page)) | 0x0060_0000_0000_0447
            let res = try shadow.applyGuardedTableWrite(guarded: true, pc: high + leafSite, instruction: leafInsn,
                                                        far: p4Alias + i * 8, ipa: p4IPA + i * 8,
                                                        virtual: high, text: textSize, allowHierarchyGrowth: true) {
                $0 == 21 ? p4Alias : ($0 == 22 ? i : pte)
            }
            guard case let .leafUpdate(upd) = res.kind else { throw TestFailure("Expected L3 leaf update") }
            try check(upd.el1Before == .none && upd.el1After == .rw && upd.gl1Before == .none && upd.gl1After == .rw)
        }

        // Verify shadow report and independent walks for 0xffffff9100000040 -> 0x206400040.
        try shadow.verifySynthesisParity()
        let report = try shadow.report(dispatcherReturnedTo: 0xA98)
        try check(report.initializedTableEntries == 12 && report.tableLinks?.count == 2 && report.mappedDevicePages == 8)
        let mmioVA: UInt64 = 0xFFFF_FF91_0000_0040
        let guestWalk = try VPhoneH26GFXWalk(address: mmioVA, control: control, root: root, base: root, tables: shadow.guestTables)
        let el1Walk = try VPhoneH26GFXWalk(address: mmioVA, control: control, root: el1Base, base: el1Base, tables: shadow.el1Shadow)
        let gl1Walk = try VPhoneH26GFXWalk(address: mmioVA, control: control, root: gl1Base, base: gl1Base, tables: shadow.gl1Shadow)
        try check(guestWalk.physical == 0x2_0640_0040 && el1Walk.physical == 0x2_0640_0040 && gl1Walk.physical == 0x2_0640_0040)
        try check(guestWalk.leaf == 0x0060_0002_0640_0447 && el1Walk.leaf == 0x0060_0002_0640_0C07 && gl1Walk.leaf == el1Walk.leaf)

        // Second command == 0x10 mapping: 256 device pages [0x206000000, +0x400000) at 0xffffff9100020000
        // reusing the already-linked L3 page 4 (slots 8..263, 0 new table links) via O(1) leaf updates.
        for i: UInt64 in 0 ..< 256 {
            let slot = 8 + i
            let pte = (0x2_0600_0000 + i * UInt64(page)) | 0x0060_0000_0000_0447
            let res = try shadow.applyGuardedTableWrite(guarded: true, pc: high + leafSite, instruction: leafInsn,
                                                        far: p4Alias + slot * 8, ipa: p4IPA + slot * 8,
                                                        virtual: high, text: textSize, allowHierarchyGrowth: true) {
                $0 == 21 ? p4Alias : ($0 == 22 ? slot : pte)
            }
            guard case let .leafUpdate(upd) = res.kind else { throw TestFailure("Expected CpAd L3 leaf update") }
            try check(upd.el1Before == .none && upd.el1After == .rw && upd.gl1Before == .none && upd.gl1After == .rw)
        }
        try shadow.verifySynthesisParity()
        let secondReport = try shadow.report(dispatcherReturnedTo: 0xA98)
        try check(secondReport.tableLinks?.count == 2 && secondReport.mappedDevicePages == 264 && secondReport.updates.count == 264)
        // Verify CpAd + 0x120008 translation (0xffffff9100140008 -> 0x206120008, L3[80]).
        let cpVA: UInt64 = 0xFFFF_FF91_0014_0008
        let cpGuest = try VPhoneH26GFXWalk(address: cpVA, control: control, root: root, base: root, tables: shadow.guestTables)
        let cpEL1 = try VPhoneH26GFXWalk(address: cpVA, control: control, root: el1Base, base: el1Base, tables: shadow.el1Shadow)
        let cpGL1 = try VPhoneH26GFXWalk(address: cpVA, control: control, root: gl1Base, base: gl1Base, tables: shadow.gl1Shadow)
        try check(cpGuest.physical == 0x2_0612_0008 && cpEL1.physical == 0x2_0612_0008 && cpGL1.physical == 0x2_0612_0008)
        try check(cpGuest.leaf == 0x0060_0002_0612_0447 && cpEL1.leaf == 0x0060_0002_0612_0C07 && cpGL1.leaf == cpEL1.leaf)

        // Reject invalid table links atomically: L1[8] out-of-range, cycle to page 0, cross-level page 3, wrong attrs.
        let savedGuest = shadow.guestTables, savedEL1 = shadow.el1Shadow, savedGL1 = shadow.gl1Shadow
        for (targetVA, targetIPA, idx, val): (UInt64, UInt64, UInt64, UInt64) in [
            (aliasBase + 8 * 8, root + 8 * 8, 8, (root + UInt64(5 * page)) | 0x403),
            (aliasBase + 2 * 8, root + 2 * 8, 2, root | 0x403),
            (p3Alias + 129 * 8, p3IPA + 129 * 8, 129, p3IPA | 0x403),
            (p3Alias + 129 * 8, p3IPA + 129 * 8, 129, (root + UInt64(5 * page)) | 0x401),
            (p3Alias + 129 * 8, p3IPA + 129 * 8, 129, (root + UInt64(8 * page)) | 0x403),
        ] {
            let baseAlias = targetVA - idx * 8
            try rejects {
                _ = try shadow.applyGuardedTableWrite(guarded: true, pc: high + linkSite, instruction: linkInsn,
                                                      far: targetVA, ipa: targetIPA, virtual: high, text: textSize,
                                                      allowHierarchyGrowth: true) {
                    $0 == 20 ? baseAlias : ($0 == 27 ? idx : val)
                }
            }
        }
        try check(shadow.guestTables == savedGuest && shadow.el1Shadow == savedEL1 && shadow.gl1Shadow == savedGL1)

        // Unlinking L2[128] back to invalidTableSentinel clears the mapped device pages cleanly.
        let unlink = try shadow.applyGuardedTableWrite(guarded: true, pc: high + linkSite, instruction: linkInsn,
                                                       far: p3Alias + 128 * 8, ipa: p3IPA + 128 * 8,
                                                       virtual: high, text: textSize, allowHierarchyGrowth: true) {
            $0 == 20 ? p3Alias : ($0 == 27 ? 128 : VPhoneH26GFXShadowTables.invalidTableSentinel)
        }
        guard case let .tableLink(unlinkRec) = unlink.kind else { throw TestFailure("Expected unlink record") }
        try check(unlinkRec.childPage == -1 && (try shadow.report(dispatcherReturnedTo: 0xA98).mappedDevicePages) == nil)
        try shadow.verifySynthesisParity()
    }
}

private func testGFXShadowRejectionsAndAtomicity() throws {
    let page = VPhoneDeviceRAM.pageSize
    let high: UInt64 = 0xFFFF_FF80_0000_0000
    let base = VPhoneASCPreload.isolatedBase
    let root = base + 0x7C000
    let el1Base = base + VPhoneH26GFXShadowTables.el1ShadowOffset
    let gl1Base = base + VPhoneH26GFXShadowTables.gl1ShadowOffset
    let control: UInt64 = 0x1_4019_8080
    let sprr: UInt64 = 0xA0E5_8016_F030_C000
    let l3Alias: UInt64 = high + 0x1FE_8000
    let instruction: UInt32 = 0xF836_7AA8

    var valid = Data(count: VPhoneH26GFXShadowTables.tableBytes)
    valid.putLE(root + UInt64(page) + 0x403, at: 0)
    valid.putLE(root + UInt64(2 * page) + 0x403, at: page)
    valid.putLE((base + 0x48000) | 0x4C3, at: 2 * page + 18 * 8)
    valid.putLE((root + UInt64(2 * page)) | 0x0020_0000_0000_04CB, at: 2 * page + 2042 * 8)

    // Init validation: overlapping shadow bases, misaligned roots, wrong control, wrong size,
    // L1 entries >= 8 nonzero, cycles, block descriptors, cross-level page reuse.
    try rejects { _ = try VPhoneH26GFXShadowTables(guestRoot: root, el1ShadowBase: root, gl1ShadowBase: gl1Base, sprrEL1: sprr, control: control, guestTables: valid) }
    try rejects { _ = try VPhoneH26GFXShadowTables(guestRoot: root, el1ShadowBase: el1Base, gl1ShadowBase: el1Base + UInt64(page), sprrEL1: sprr, control: control, guestTables: valid) }
    try rejects { _ = try VPhoneH26GFXShadowTables(guestRoot: root + 8, el1ShadowBase: el1Base, gl1ShadowBase: gl1Base, sprrEL1: sprr, control: control, guestTables: valid) }
    try rejects { _ = try VPhoneH26GFXShadowTables(guestRoot: root, el1ShadowBase: el1Base, gl1ShadowBase: gl1Base, sprrEL1: sprr, control: control ^ 1, guestTables: valid) }
    try rejects { _ = try VPhoneH26GFXShadowTables(guestRoot: root, el1ShadowBase: el1Base, gl1ShadowBase: gl1Base, sprrEL1: sprr, control: control, guestTables: valid.dropLast()) }

    var badL1High = valid; badL1High.putLE(root + UInt64(page) + 0x403, at: 8 * 8)
    try rejects { _ = try VPhoneH26GFXShadowTables(guestRoot: root, el1ShadowBase: el1Base, gl1ShadowBase: gl1Base, sprrEL1: sprr, control: control, guestTables: badL1High) }

    var l1Cycle = valid; l1Cycle.putLE(root | 0x403, at: 0)
    try rejects { _ = try VPhoneH26GFXShadowTables(guestRoot: root, el1ShadowBase: el1Base, gl1ShadowBase: gl1Base, sprrEL1: sprr, control: control, guestTables: l1Cycle) }

    var l2Block = valid; l2Block.putLE(base | 0x401, at: page)
    try rejects { _ = try VPhoneH26GFXShadowTables(guestRoot: root, el1ShadowBase: el1Base, gl1ShadowBase: gl1Base, sprrEL1: sprr, control: control, guestTables: l2Block) }

    var crossLevel = valid; crossLevel.putLE(root + UInt64(page) + 0x403, at: page)
    try rejects { _ = try VPhoneH26GFXShadowTables(guestRoot: root, el1ShadowBase: el1Base, gl1ShadowBase: gl1Base, sprrEL1: sprr, control: control, guestTables: crossLevel) }

    var shadow = try VPhoneH26GFXShadowTables(guestRoot: root, el1ShadowBase: el1Base,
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
    try shadow.verifySynthesisParity()

    // Reject writes through an alias that SPRR GL1 marks read-only (index 15 -> 0xA -> r--/r--).
    var roAlias = valid
    roAlias.putLE((root + UInt64(2 * page)) | 0x0060_0000_0000_04CB, at: 2 * page + 2042 * 8)
    var roShadow = try VPhoneH26GFXShadowTables(guestRoot: root, el1ShadowBase: el1Base,
                                             gl1ShadowBase: gl1Base, sprrEL1: sprr,
                                             control: control, guestTables: roAlias)
    try rejects {
        _ = try roShadow.applyTableWrite(guarded: true, pc: high + 0x48D68, instruction: instruction,
                                         far: goodFAR, ipa: goodIPA, virtual: high, text: 0x54000) {
            $0 == 21 ? l3Alias : ($0 == 22 ? 18 : goodValue)
        }
    }
}

private func testGFXShadowSharedRegion() throws {
    let page = VPhoneDeviceRAM.pageSize
    let high: UInt64 = 0xFFFF_FF80_0000_0000
    let base = VPhoneASCPreload.isolatedBase
    let root = base + 0x7C000
    let el1Base = base + VPhoneH26GFXShadowTables.el1ShadowOffset
    let gl1Base = base + VPhoneH26GFXShadowTables.gl1ShadowOffset
    let control: UInt64 = 0x1_4019_8080
    let sprr: UInt64 = 0xA0E5_8016_F030_C000
    let l3Alias: UInt64 = high + 0x1FE_8000
    let leafInsn: UInt32 = 0xF836_7AA8 // STR X8, [X21, X22, LSL #3]

    let sgx = VPhoneD16Device(compatible: "gpu,t8110",
                              windows: [.init(index: 0, base: 0x2_0400_0000, size: 0x400_0000)],
                              interrupts: [], mappers: [], clockGates: [], powerGates: [])
    let uat = try VPhoneGFXUATLayout(physical: base, sgx: sgx, variant: .minimal)

    var guest = Data(count: VPhoneH26GFXShadowTables.tableBytes)
    guest.putLE((root + UInt64(page)) | 0x403, at: 0)
    guest.putLE(uat.sharedL2Base | 0x403, at: 2 * 8) // L1[2] -> external Gx2S
    guest.putLE((root + UInt64(2 * page)) | 0x403, at: page)
    guest.putLE(uat.pplBase | 0x0060_0000_0000_044B, at: 2 * page + 2038 * 8)
    guest.putLE(uat.gptbatBase | 0x0060_0000_0000_04CB, at: 2 * page + 2039 * 8)
    for i in 0 ..< 8 {
        guest.putLE((root + UInt64(i * page)) | 0x0020_0000_0000_04CB, at: 2 * page + (2040 + i) * 8)
    }

    // Without sharedRegion, L1[2] pointing outside guestRoot must be rejected.
    try rejects {
        _ = try VPhoneH26GFXShadowTables(guestRoot: root, el1ShadowBase: el1Base, gl1ShadowBase: gl1Base,
                                      sprrEL1: sprr, control: control, guestTables: guest)
    }
    // Reject overlapping shared-region bases, unaligned bases, wrong size, and bad shared L2/L3 descriptors.
    try rejects {
        _ = try VPhoneH26GFXShadowTables(guestRoot: root, el1ShadowBase: el1Base, gl1ShadowBase: gl1Base,
                                      sprrEL1: sprr, control: control, guestTables: guest,
                                      sharedRegion: .init(guestL2Base: uat.sharedL2Base,
                                                          el1ShadowL2Base: el1Base,
                                                          gl1ShadowL2Base: uat.gl1SharedShadowBase,
                                                          guestTables: uat.sharedTables))
    }
    try rejects {
        _ = try VPhoneH26GFXShadowTables(guestRoot: root, el1ShadowBase: el1Base, gl1ShadowBase: gl1Base,
                                      sprrEL1: sprr, control: control, guestTables: guest,
                                      sharedRegion: .init(guestL2Base: uat.sharedL2Base,
                                                          el1ShadowL2Base: uat.el1SharedShadowBase,
                                                          gl1ShadowL2Base: uat.gl1SharedShadowBase,
                                                          guestTables: Data(count: page)))
    }
    var badShared = uat.sharedTables
    badShared.putLE(uat.sharedL2Base | 0x403, at: 0) // L2 pointing to itself
    try rejects {
        _ = try VPhoneH26GFXShadowTables(guestRoot: root, el1ShadowBase: el1Base, gl1ShadowBase: gl1Base,
                                      sprrEL1: sprr, control: control, guestTables: guest,
                                      sharedRegion: .init(guestL2Base: uat.sharedL2Base,
                                                          el1ShadowL2Base: uat.el1SharedShadowBase,
                                                          gl1ShadowL2Base: uat.gl1SharedShadowBase,
                                                          guestTables: badShared))
    }

    var shadow = try VPhoneH26GFXShadowTables(guestRoot: root, el1ShadowBase: el1Base, gl1ShadowBase: gl1Base,
                                           sprrEL1: sprr, control: control, guestTables: guest,
                                           sharedRegion: uat.shadowSharedRegion)
    try check(shadow.el1Shadow.u64(2 * 8) == uat.el1SharedShadowBase | 0x403)
    try check(shadow.gl1Shadow.u64(2 * 8) == uat.gl1SharedShadowBase | 0x403)
    try check(shadow.el1SharedShadow != nil && shadow.gl1SharedShadow != nil)
    try shadow.verifySynthesisParity()
    let beforeReport = try shadow.report(dispatcherReturnedTo: 0xA98)
    try check(beforeReport.sharedRegionLinked == true && beforeReport.el1RestrictedPages == 8 &&
              beforeReport.gl1WritableProtectedPages == 8 && beforeReport.mappedDevicePages == nil)

    // Protect PplB (L3[2038]) from 0x41b (rw-/rw-) to 0x40b (r--/rw-), as command 1 does.
    let pplUpdate = try shadow.applyGuardedTableWrite(guarded: true, pc: high + 0x48D68, instruction: leafInsn,
                                                      far: l3Alias + 2038 * 8, ipa: root + UInt64(2 * page + 2038 * 8),
                                                      virtual: high, text: 0x54000, allowHierarchyGrowth: true) {
        $0 == 21 ? l3Alias : ($0 == 22 ? 2038 : (uat.pplBase | 0x0020_0000_0000_04CB))
    }
    guard case let .leafUpdate(upd) = pplUpdate.kind else { throw TestFailure("Expected PplB leaf update") }
    try check(upd.el1Before == .rw && upd.el1After == .ro && upd.gl1Before == .rw && upd.gl1After == .rw)
    try shadow.verifySynthesisParity()
    let afterReport = try shadow.report(dispatcherReturnedTo: 0xA98)
    try check(afterReport.sharedRegionLinked == true && afterReport.el1RestrictedPages == 9 &&
              afterReport.gl1WritableProtectedPages == 9)

    // Verify independent EL1/GL1 shadow walks across L1[2] to InitData RAM and Fender MMIO.
    let el1Ext = VPhoneH26GFXWalk.ExternalTable(l1Index: 2, base: uat.el1SharedShadowBase, tables: shadow.el1SharedShadow!)
    let gl1Ext = VPhoneH26GFXWalk.ExternalTable(l1Index: 2, base: uat.gl1SharedShadowBase, tables: shadow.gl1SharedShadow!)
    for (va, expectedPA, expectedAttr): (UInt64, UInt64, UInt64) in [
        (VPhoneGFXUATLayout.sharedRegionVABase + 0x2C, uat.sharedDataBase + 0x2C, 0),
        (VPhoneGFXUATLayout.fenderVA + 0x1C, 0x2_0400_001C, 1),
    ] {
        let gWalk = try VPhoneH26GFXWalk(address: va, control: control, root: root, base: root,
                                      tables: shadow.guestTables, external: uat.externalWalkTable)
        let eWalk = try VPhoneH26GFXWalk(address: va, control: control, root: el1Base, base: el1Base,
                                      tables: shadow.el1Shadow, external: el1Ext)
        let lWalk = try VPhoneH26GFXWalk(address: va, control: control, root: gl1Base, base: gl1Base,
                                      tables: shadow.gl1Shadow, external: gl1Ext)
        try check(gWalk.physical == expectedPA && eWalk.physical == expectedPA && lWalk.physical == expectedPA)
        try check(((gWalk.leaf >> 2) & 7) == expectedAttr && eWalk.leaf == lWalk.leaf && (eWalk.leaf >> 11) & 1 == 1)
    }

    // Shared-region L1[2] unlink/relink via unsigned-immediate 64-bit stores
    // (`STR XZR, [X8, #0x10]` / `STR X8, [X9, #0x10]`) used by GL1 commands 2 & 3.
    let l1Alias: UInt64 = high + 0x1FE_0000
    let unlinkInsn: UInt32 = 0xF900_091F // STR XZR, [X8, #0x10]
    let relinkInsn: UInt32 = 0xF900_0928 // STR X8, [X9, #0x10]
    let l1Slot2IPA = root + 2 * 8
    let l1Slot2FAR = l1Alias + 2 * 8

    // Must be rejected when allowSharedRegionToggle is false.
    try rejects {
        _ = try shadow.applyGuardedTableWrite(guarded: true, pc: high + 0x48610, instruction: unlinkInsn,
                                              far: l1Slot2FAR, ipa: l1Slot2IPA,
                                              virtual: high, text: 0x54000, allowHierarchyGrowth: true,
                                              allowSharedRegionToggle: false) { $0 == 8 ? l1Alias : 0 }
    }
    // Reject EL1 mode, wrong L1 slot, wrong descriptor value, mismatched FAR, and SP as Rn.
    let beforeToggleGuest = shadow.guestTables
    let beforeToggleEL1 = shadow.el1Shadow
    let beforeToggleGL1 = shadow.gl1Shadow
    try rejects {
        _ = try shadow.applyGuardedTableWrite(guarded: false, pc: high + 0x48610, instruction: unlinkInsn,
                                              far: l1Slot2FAR, ipa: l1Slot2IPA,
                                              virtual: high, text: 0x54000, allowHierarchyGrowth: true,
                                              allowSharedRegionToggle: true) { $0 == 8 ? l1Alias : 0 }
    }
    try rejects {
        _ = try shadow.applyGuardedTableWrite(guarded: true, pc: high + 0x48610, instruction: 0xF900_051F, // #0x08 -> L1[1]
                                              far: l1Alias + 8, ipa: root + 8,
                                              virtual: high, text: 0x54000, allowHierarchyGrowth: true,
                                              allowSharedRegionToggle: true) { $0 == 8 ? l1Alias : 0 }
    }
    try rejects {
        _ = try shadow.applyGuardedTableWrite(guarded: true, pc: high + 0x48654, instruction: relinkInsn,
                                              far: l1Slot2FAR, ipa: l1Slot2IPA,
                                              virtual: high, text: 0x54000, allowHierarchyGrowth: true,
                                              allowSharedRegionToggle: true) {
            $0 == 9 ? l1Alias : ($0 == 8 ? ((uat.sharedL2Base + UInt64(page)) | 0x403) : 0)
        }
    }
    try rejects {
        _ = try shadow.applyGuardedTableWrite(guarded: true, pc: high + 0x48610, instruction: unlinkInsn,
                                              far: l1Slot2FAR + 8, ipa: l1Slot2IPA,
                                              virtual: high, text: 0x54000, allowHierarchyGrowth: true,
                                              allowSharedRegionToggle: true) { $0 == 8 ? l1Alias : 0 }
    }
    try check(shadow.guestTables == beforeToggleGuest && shadow.el1Shadow == beforeToggleEL1 &&
              shadow.gl1Shadow == beforeToggleGL1)

    // Unlink L1[2] (`__rtk_mmu_uat_idle`), verify shadow tables & parity.
    let unlinkResult = try shadow.applyGuardedTableWrite(guarded: true, pc: high + 0x48610, instruction: unlinkInsn,
                                                         far: l1Slot2FAR, ipa: l1Slot2IPA,
                                                         virtual: high, text: 0x54000, allowHierarchyGrowth: true,
                                                         allowSharedRegionToggle: true) { $0 == 8 ? l1Alias : 0 }
    guard case let .tableLink(unlink) = unlinkResult.kind else { throw TestFailure("Expected L1[2] unlink") }
    try check(unlink.level == 1 && unlink.offset == 16 && unlink.childPage == -1 &&
              unlink.before == (uat.sharedL2Base | 0x403) && unlink.after == 0)
    try check(shadow.el1Shadow.u64(16) == 0 && shadow.gl1Shadow.u64(16) == 0)
    try check(try shadow.report(dispatcherReturnedTo: 0xA98).sharedRegionLinked == false)
    try shadow.verifySynthesisParity()

    // Relink L1[2] (`__rtk_mmu_uat_wake`), verify shadow tables & parity restore bit-for-bit.
    let relinkResult = try shadow.applyGuardedTableWrite(guarded: true, pc: high + 0x48654, instruction: relinkInsn,
                                                         far: l1Slot2FAR, ipa: l1Slot2IPA,
                                                         virtual: high, text: 0x54000, allowHierarchyGrowth: true,
                                                         allowSharedRegionToggle: true) {
        $0 == 9 ? l1Alias : ($0 == 8 ? (uat.sharedL2Base | 0x403) : 0)
    }
    guard case let .tableLink(relink) = relinkResult.kind else { throw TestFailure("Expected L1[2] relink") }
    try check(relink.level == 1 && relink.offset == 16 && relink.childPage == -2 &&
              relink.before == 0 && relink.after == (uat.sharedL2Base | 0x403))
    try check(shadow.el1Shadow.u64(16) == (uat.el1SharedShadowBase | 0x403) &&
              shadow.gl1Shadow.u64(16) == (uat.gl1SharedShadowBase | 0x403))
    try check(try shadow.report(dispatcherReturnedTo: 0xA98).sharedRegionLinked == true)
    try check(shadow.guestTables == beforeToggleGuest && shadow.el1Shadow == beforeToggleEL1 &&
              shadow.gl1Shadow == beforeToggleGL1)
    try shadow.verifySynthesisParity()
}
