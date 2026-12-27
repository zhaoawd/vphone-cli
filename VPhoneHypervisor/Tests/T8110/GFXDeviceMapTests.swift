import Foundation

/// Exercise the full sequence starting with each command 1 fixture.
func testGFXDeviceMap(_ restricted: VPhoneGFXShadowTables, text: Int) throws {
    let device = VPhoneD16Device(compatible: "iop,ascwrap-v4",
                                  windows: [.init(index: 0, base: 0x2_0640_0000, size: 0x6C000),
                                            .init(index: 1, base: 0x2_0605_0000, size: 8)],
                                  interrupts: [610, 609, 612, 611], mappers: ["mapper-gfx-asc"],
                                  clockGates: [261], powerGates: [261])
    let platform = try VPhoneGFXPlatform(device, inputs: .both)
    let original = try VPhoneGFXShadowTables(guestRoot: restricted.guestRoot,
                                             el1ShadowBase: restricted.el1ShadowBase,
                                             gl1ShadowBase: restricted.gl1ShadowBase,
                                             sprrEL1: restricted.sprrEL1, control: restricted.control,
                                             guestTables: gfxShadowFixture(restricted.guestRoot, text),
                                             textBytes: text, imageBytes: text + 41 * VPhoneDeviceRAM.pageSize)
    try rejects { _ = try VPhoneGFXDeviceMap(original, platform: platform) }
    for selection in [VPhoneGFXPlatform.Inputs.wrapper, .cpu] {
        try rejects { _ = try VPhoneGFXDeviceMap(restricted, platform: VPhoneGFXPlatform(device, inputs: selection)) }
    }
    var map = try VPhoneGFXDeviceMap(restricted, platform: platform)
    let page = 0x4000
    let high = UInt64.max << 39, root = restricted.guestRoot, alias = high + 0x1FE_0000
    let fill = UInt32(0xF828_780C), link = UInt32(0xF83B_5A88), leaf = UInt32(0xF836_7AA8)
    let source = high + UInt64(restricted.updates[0].source)
    let emptyTable: UInt64 = 0x3FF_FFFF_C000, emptyLeaf = emptyTable + 2

    @discardableResult
    func store(_ instruction: UInt32, _ offset: Int, _ value: UInt64, guarded: Bool = true,
               esr: UInt64? = nil, pc: UInt64? = nil, far: UInt64? = nil, ipa: UInt64? = nil,
               extra: UInt64 = 0, baseDelta: UInt64 = 0) throws -> VPhoneGFXDeviceMap.Store {
        let at = UInt64(offset)
        let site = instruction == fill ? source + 0x3780 : (instruction == link ? source + 0x1AC : source)
        let observed: UInt64 = instruction == fill ? 0x93CC_8047 :
            (instruction == leaf && offset < 4 * page + 64 ? 0x93C8_8047 : 0x93C8_804F)
        return try map.apply(guarded: guarded, pc: pc ?? site, instruction: instruction, syndrome: esr ?? observed,
                             far: far ?? alias + at, ipa: ipa ?? root + at) { register in
            switch (instruction, register) {
            case (fill, 0), (link, 20), (leaf, 21): alias + UInt64(offset / page * page) + baseDelta
            case (fill, 8), (link, 27), (leaf, 22): UInt64(offset % page / 8) | extra
            case (fill, 12), (link, 8), (leaf, 8): value
            default: throw TestFailure("Unexpected GFX store register")
            }
        }
    }
    func unchanged(_ body: () throws -> Void) throws {
        let saved = map
        try rejects { try body() }
        try check(map == saved)
    }
    try unchanged { try map.begin(.cpu) }
    try unchanged { try store(fill, 3 * page, emptyTable) }
    try map.begin(.wrapper)
    try unchanged { try map.begin(.wrapper) }
    try unchanged { try map.finish(result: 0) }
    try unchanged { try store(fill, 3 * page, emptyTable, guarded: false) }
    try unchanged { try store(fill, 3 * page, emptyTable, pc: high + UInt64(text)) }
    try unchanged { try store(fill, 3 * page, emptyTable, far: high) }
    try unchanged { try store(fill, 3 * page, emptyTable, ipa: root) }
    try unchanged { try store(fill, 3 * page, emptyTable, extra: 1 << 32) }
    try unchanged { try store(fill, 3 * page, emptyTable, baseDelta: 8) }
    for bad: UInt64 in [0x93CC_804F, 0x93C8_8047, 0x93CC_8007, 0x93CC_8046] {
        try unchanged { try store(fill, 3 * page, emptyTable, esr: bad) }
    }
    for bad in [0, emptyLeaf, root | 0x403] {
        try unchanged { try store(fill, 3 * page, bad) }
    }
    for i in 0 ..< 2 {
        let start = (3 + i) * page, invalid = i == 0 ? emptyTable : emptyLeaf
        let offset = i == 0 ? 8 : 3 * page + 0x400
        let child = root + UInt64(start) + 0x403
        try unchanged { try store(link, offset, child) }
        try unchanged { try store(fill, start + 8, invalid) }
        let originalEL1 = map.el1Shadow, originalGL1 = map.gl1Shadow
        for n in 0 ..< 2048 {
            let at = start + 8 * n
            let update = try store(fill, at, invalid)
            try check(!update.changesProjection && update.offset == at && map.guestTables.u64(at) == invalid)
            if n == 0 || n == 2047 {
                try map.verify()
                try unchanged { try store(fill, at, invalid) }
            }
            if n == 0 { try unchanged { try store(fill, at + 8, invalid, pc: source) } }
        }
        try check(map.el1Shadow == originalEL1 && map.gl1Shadow == originalGL1)
        try map.verify()
        for wrong in [0, emptyTable, root + 0x403, child + 0x4000, child ^ 0x400] {
            try unchanged { try store(link, offset, wrong) }
        }
        try unchanged { try store(link, offset, child, esr: 0x93C8_8047) }
        let result = try store(link, offset, child, extra: 0xDEAD_BEEF_0000_0000)
        try check(result.changesProjection && map.links.count == i + 1)
        try check(map.el1Shadow.u64(offset) == restricted.el1ShadowBase + UInt64(start) + 0x403)
        try check(map.gl1Shadow.u64(offset) == restricted.gl1ShadowBase + UInt64(start) + 0x403)
        try unchanged { try store(link, offset, child) }
        try map.verify()
    }
    try check(map.initialized == 4096)
    try unchanged { try map.finish(result: 0) }
    for region in [VPhoneGFXPlatform.Region.wrapper, .cpu] {
        if region == .cpu {
            try unchanged { try map.begin(.wrapper) }
            try map.begin(.cpu)
        }
        let start = (region == .wrapper ? 0 : 8), count = (region == .wrapper ? 8 : 256)
        let address: UInt64 = region == .wrapper ? 0x2_0640_0000 : 0x2_0600_0000
        let at = 4 * page + start * 8
        let first = address | 0x0060_0000_0000_0447
        for wrong in [0, emptyLeaf, first + 0x4000, first ^ 4, first ^ (1 << 53), root | 0x0060_0000_0000_0447] {
            try unchanged { try store(leaf, at, wrong) }
        }
        try unchanged { try store(leaf, at, first, esr: region == .wrapper ? 0x93C8_804F : 0x93C8_8047) }
        try unchanged { try store(leaf, at, first, pc: source + 4) }
        try unchanged { try store(leaf, 2 * page, first) }
        for n in 0 ..< count {
            let slot = at + n * 8, expected = address + UInt64(n * page)
            let update = try store(leaf, slot, first + UInt64(n * page))
            try check(update.changesProjection && update.offset == slot)
            if n == 0 { try map.verify() }
            for (base, view) in [(restricted.el1ShadowBase, map.el1Shadow), (restricted.gl1ShadowBase, map.gl1Shadow)] {
                let translation = try VPhoneGFXWalk.resolve(address: region.virtualBase + UInt64(n * page) + 0x3FFF,
                                                           control: restricted.control, root: base, base: base, tables: view)
                try check(translation.plainTables && translation.physical == expected + 0x3FFF)
                try check(translation.leaf == expected | 0x0060_0000_0000_0C07)
            }
        }
        try unchanged { try store(leaf, at + count * 8, first + UInt64(count * page)) }
        try unchanged { try map.begin(.cpu) }
        try unchanged { try map.finish(result: 1) }
        try map.finish(result: 0)
        try check(map.active == nil && map.leaves.count == start + count)
        try unchanged { try map.finish(result: 0) }
        try unchanged { try store(link, 3 * page + 0x400, emptyTable) }
        try check(map.links.count == 2 && map.initialized == 4096)
    }
    try unchanged { try map.begin(.cpu) }
    try map.verify()
    for (initial, final) in [(restricted.guestTables, map.guestTables), (restricted.el1Shadow, map.el1Shadow),
                              (restricted.gl1Shadow, map.gl1Shadow)] {
        try check(initial.prefix(8) == final.prefix(8))
        try check(initial[16 ..< 3 * page] == final[16 ..< 3 * page])
        try check(initial.suffix(3 * page) == final.suffix(3 * page))
    }
}
