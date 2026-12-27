import Foundation

func testGFXShadowTables() throws {
    let store: UInt32 = 0xF836_7AA8
    let permission: UInt64 = 0x93C8_804F
    try check(VPhoneGFXShadowTables.matchesTableExit(instruction: store, syndrome: permission))
    for bit in 0 ..< 64 {
        try check(!VPhoneGFXShadowTables.matchesTableExit(instruction: store, syndrome: permission ^ (UInt64(1) << bit)))
    }
    try check(!VPhoneGFXShadowTables.matchesTableExit(instruction: store ^ 1, syndrome: permission))
    try check(!VPhoneGFXShadowTables.matchesTableExit(instruction: store ^ (1 << 22), syndrome: permission))
    try testGFXShadowLeafTranslation()
    try testGFXShadowFullCommandOneSequence()
    try testGFXShadowRejectionsAndAtomicity()
    print("Verified both G14P stage-1 views, 11 restrictions, page identity and rejection without mutation")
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

    // Index 8 (0x483) selects GL1 r-x and EL1 r--.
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
    for bit in [10, 12, 13, 48, 55, 63] {
        let malformed = (pa | 0x4C3) ^ (UInt64(1) << bit)
        try rejects { _ = try VPhoneGFXShadowTables.translateLeaf(malformed, sprrEL1: sprr, guarded: false) }
    }
    // Enumerate both columns of the published SPRR table. An EL1
    // execute-only entry has no representation in this model.
    typealias Access = VPhoneGFXShadowTables.Permission
    let el1: [Access] = [.none, .rx, .ro, .rw, .none, .rx, .ro, .none,
                         .none, .none, .ro, .rw, .none, .rx, .ro, .rw]
    let gl1: [Access] = [.none, .rx, .ro, .rw]
    for n in 0 ..< 16 {
        let perms = UInt64(n) << 48
        let guarded = try VPhoneGFXShadowTables.permission(forLeaf: textBefore, sprrEL1: perms, guarded: true)
        try check(guarded == gl1[n / 4])
        if n == 9 {
            try rejects { _ = try VPhoneGFXShadowTables.permission(forLeaf: textBefore, sprrEL1: perms, guarded: false) }
        } else {
            try check(try VPhoneGFXShadowTables.permission(forLeaf: textBefore, sprrEL1: perms, guarded: false) == el1[n])
        }
    }
}

func gfxShadowFixture(_ root: UInt64, _ text: Int) -> Data {
    let page = VPhoneDeviceRAM.pageSize
    var guest = Data(count: 8 * page)
    guest.putLE(root + UInt64(page) + 0x403, at: 0)
    guest.putLE(root + UInt64(2 * page) + 0x403, at: page)
    for i in 0 ..< (text / page + 41) {
        let pa = VPhoneASCPreload.isolatedBase + UInt64(i * page)
        let flags: UInt64 = i * page < text ? 0x4C3 : 0x0060_0000_0000_0443
        guest.putLE(pa | flags, at: 2 * page + i * 8)
    }
    for i in 0 ..< 8 {
        guest.putLE((root + UInt64(i * page)) | 0x0060_0000_0000_044B, at: 2 * page + (2040 + i) * 8)
    }
    return guest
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
        let guest = gfxShadowFixture(root, textSize)

        var shadow = try VPhoneGFXShadowTables(guestRoot: root, el1ShadowBase: el1Base,
                                               gl1ShadowBase: gl1Base, sprrEL1: sprr,
                                               control: control, guestTables: guest, textBytes: textSize,
                                               imageBytes: textSize + 41 * page)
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

        // A restriction must keep the backing page. Reject this before either view changes.
        let initialEL1 = shadow.el1Shadow, initialGL1 = shadow.gl1Shadow
        try rejects("accepting a different backing page") {
            _ = try writeEntry(index: 2040, value: (root + UInt64(page)) | 0x0020_0000_0000_04CB)
        }
        try check(shadow.guestTables == guest && shadow.el1Shadow == initialEL1 &&
                  shadow.gl1Shadow == initialGL1 && shadow.updates.isEmpty)

        // Restrict the eight table aliases in the observed order.
        for i in 0 ..< 8 {
            let index = UInt64(2040 + i)
            let newPTE = (root + UInt64(i * page)) | 0x0020_0000_0000_04CB
            let update = try writeEntry(index: index, value: newPTE)
            try check(update.el1Before == .rw && update.el1After == .ro)
            try check(update.gl1Before == .rw && update.gl1After == .rw)
            // Check the leaf table alias immediately after its own update.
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
        let changed = Array(2040 ..< 2048) + [Int(codeIdx), Int(stackIdx), Int(stackIdx + 1)]
        try check(report.updates.map(\.offset) == changed.map { 2 * page + $0 * 8 })
        try check(report.updates.allSatisfy { $0.source == Int(siteOffset) })
        // Compare every L3 entry, including unpopulated slots, to the
        // original guest table independently of the update log.
        let pageMask: UInt64 = 0x0000_FFFF_FFFF_C000
        for i in 0 ..< 2048 {
            let at = 2 * page + i * 8
            let original = guest.u64(at), current = shadow.guestTables.u64(at)
            try check((original != current) == changed.contains(i))
            try check(original & pageMask == current & pageMask)
            for view in [shadow.el1Shadow, shadow.gl1Shadow] {
                let leaf = view.u64(at)
                guard original != 0 else { try check(leaf == 0); continue }
                try check(leaf & pageMask == original & pageMask)
                try check(leaf & 0x840 == 0x800 && leaf & (1 << 54) != 0)
                try check(leaf & 0x80 != 0 || leaf & (1 << 53) != 0)
            }
            if changed.contains(i) {
                let el1 = shadow.el1Shadow.u64(at)
                try check(el1 & 0x80 != 0 && el1 & (1 << 53) != 0)
            }
        }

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

        // The command ends after eleven restrictions. No extra leaf
        // removal, alias replay or change to an adjacent page is allowed.
        let final = shadow
        try rejects { _ = try writeEntry(index: 30, value: 0) }
        try rejects { _ = try writeEntry(index: 2040, value: root | 0x0020_0000_0000_04CB) }
        try check(shadow == final)
        try testGFXDeviceMap(final, text: textSize)
    }
}

private func testGFXShadowRejectionsAndAtomicity() throws {
    let page = VPhoneDeviceRAM.pageSize
    let high: UInt64 = 0xFFFF_FF80_0000_0000
    let base = VPhoneASCPreload.isolatedBase, root = base + 0x7C000
    let el1Base = base + VPhoneGFXShadowTables.el1ShadowOffset
    let gl1Base = base + VPhoneGFXShadowTables.gl1ShadowOffset
    let control: UInt64 = 0x1_4019_8080
    let sprr: UInt64 = 0xA0E5_8016_F030_C000
    let text = 0x54000, image = text + 41 * page
    let valid = gfxShadowFixture(root, text)
    func model(_ data: Data = valid, guestRoot: UInt64 = root, el1: UInt64 = el1Base, gl1: UInt64 = gl1Base,
               tcr: UInt64 = control, permissions: UInt64 = sprr, code: Int = text, extent: Int = image) throws -> VPhoneGFXShadowTables {
        try .init(guestRoot: guestRoot, el1ShadowBase: el1, gl1ShadowBase: gl1,
                  sprrEL1: permissions, control: tcr, guestTables: data, textBytes: code, imageBytes: extent)
    }
    try rejects { _ = try model(guestRoot: root + 8) }
    try rejects { _ = try model(guestRoot: .max - UInt64(page - 1)) }
    try rejects { _ = try model(el1: root) }
    try rejects { _ = try model(gl1: el1Base + UInt64(page)) }
    try rejects { _ = try model(tcr: control ^ 1) }
    try rejects { _ = try model(permissions: sprr ^ (1 << 52)) }
    try rejects { _ = try model(code: .max) }
    try rejects { _ = try model(extent: .max) }
    try rejects { _ = try model(valid.dropLast()) }
    var slice = Data([0])
    slice.append(valid)
    try rejects { _ = try model(slice.dropFirst()) }

    // Unknown tables, cycles, blocks, extra aliases, unreserved leaves,
    // shadow storage, missing leaves and unused table bytes all fail closed.
    for (offset, value): (Int, UInt64) in [
        (8, root + UInt64(page) + 0x403), (64, root + UInt64(page) + 0x403), (0, root | 0x403),
        (page, base | 0x401), (page, root + UInt64(page) + 0x403),
        (2 * page, 0), (2 * page + 8, base | 0x4C3), (2 * page + 18 * 8, el1Base | 0x4C3),
        (2 * page + 2041 * 8, gl1Base | 0x0060_0000_0000_044B), (2 * page + 2042 * 8, root | 0x0060_0000_0000_04CB),
        (2 * page + 2039 * 8, root | 0x0060_0000_0000_044B), (7 * page, 1),
    ] {
        var bad = valid
        bad.putLE(value, at: offset)
        try rejects { _ = try model(bad) }
    }

    let original = try model()
    var shadow = original
    let alias: UInt64 = high + 0x1FE_8000
    let instruction: UInt32 = 0xF836_7AA8
    let pc = high + 0x48D68
    let far = alias + 2040 * 8, ipa = root + UInt64(2 * page + 2040 * 8)
    let value = root | 0x0020_0000_0000_04CB
    func store(active: Bool = true, site: UInt64 = pc, word: UInt32 = instruction, va: UInt64 = far,
               physical: UInt64 = ipa, rn: UInt64 = alias, rm: UInt64 = 2040, rt: UInt64 = value) throws {
        _ = try shadow.applyTableWrite(guarded: active, pc: site, instruction: word, far: va, ipa: physical,
                                       virtual: high, text: text) { $0 == 21 ? rn : ($0 == 22 ? rm : rt) }
    }
    try rejects { try store(active: false) }
    try rejects { try store(site: high + UInt64(text)) }
    try rejects { try store(site: pc + 2) }
    try rejects { try store(word: instruction ^ (1 << 22)) }
    for shift: UInt32 in [0, 5, 16] {
        try rejects { try store(word: instruction | (31 << shift)) }
    }
    try rejects { try store(va: far + 8) }
    try rejects { try store(physical: ipa + 4) }
    try rejects { try store(physical: ipa + 8) }
    try rejects { try store(physical: root + UInt64(8 * page)) }
    try rejects { try store(va: high + ipa - base, rn: high + root - base + UInt64(2 * page)) }
    try rejects { try store(rn: alias + 8, rm: 2039) }
    try rejects { try store(rn: .max) }
    try rejects { try store(rm: .max) }
    try rejects { try store(rt: 0) }
    try rejects { try store(rt: root | 0x0060_0000_0000_044B) }
    try rejects { try store(rt: root | 0x4C3) }
    try rejects { try store(rt: value ^ 2) }
    try rejects { try store(rt: value | (1 << 51)) }
    try rejects { try store(va: far + 8, physical: ipa + 8, rm: 2041, rt: value + UInt64(page)) }
    try check(shadow == original)
    try store()
    let first = shadow
    try rejects { try store() }
    try rejects { try store(site: pc + 4, va: far + 8, physical: ipa + 8, rm: 2041, rt: value + UInt64(page)) }
    try check(shadow == first)
}
