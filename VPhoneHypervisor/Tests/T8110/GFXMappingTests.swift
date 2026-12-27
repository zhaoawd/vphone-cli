import Foundation

/// Both of these aliases name a single leaf table in the guest's
/// existing eight-page reservation. Only GL1 may write via the alias.
func testGFXMappingChange() throws {
    let page = VPhoneDeviceRAM.pageSize
    let high: UInt64 = 0xFFFF_FF80_0000_0000
    let base = VPhoneASCPreload.isolatedBase
    let root = base + 0x7C000, control: UInt64 = 0x1_4019_8080
    let alias: UInt64 = high + 0x1FE_8000
    let sprr: UInt64 = 0xA0E5_8016_F030_C000
    let site = high + 0x48D68, instruction: UInt32 = 0xF836_7AA8
    let index: UInt64 = 18, data: UInt64 = base + 0x4_8000
    let prior = data + 0x4C3, new = data + 0x483
    let fault = alias + index * 8
    var tables = Data(count: 8 * page)
    tables.putLE(root + UInt64(page) + 0x403, at: 0)
    tables.putLE(root + UInt64(2 * page) + 0x403, at: page)
    let leaf = 2 * page + Int(index * 8), aliasEntry = 2 * page + 2042 * 8
    tables.putLE(prior, at: leaf)
    tables.putLE(root + UInt64(2 * page) + 0x0020_0000_0000_04CB, at: aliasEntry)
    func change(_ bytes: Data, _ raw: UInt32, _ value: UInt64, _ address: UInt64, _ permissions: UInt64,
                _ active: Bool = true) throws -> VPhoneGFXMappingChange {
        try VPhoneGFXMappingChange(guarded: active, pc: site, instruction: raw, far: address,
                                   virtual: high, physical: base, text: 0x54000, sprr: permissions,
                                   control: control, root: root, tables: bytes) { field in
            switch field {
            case 21: return alias
            case 22: return index
            case 8: return value
            default: throw VPhoneT8110Error("Unknown operand")
            }
        }
    }
    let result = try change(tables, instruction, new, fault, sprr)
    try check(result.offset == leaf && result.page == 0x48000 && result.source == 0x48D68)
    try check(result.kind == .text)
    try check(result.before == prior && result.after == new && result.address == "0x" + String(fault, radix: 16))
    func commit(_ input: inout Data, _ current: inout Data, active: Bool = true) throws {
        try current.withUnsafeMutableBytes {
            try result.commit(guarded: active, snapshot: &input, live: $0)
        }
    }
    var expected = tables, live = tables
    try rejects { try commit(&expected, &live, active: false) }
    try check(live == tables && expected == tables)
    for at in [0, leaf, aliasEntry, tables.count - 1] {
        var stale = tables
        stale[at] ^= 1
        let backup = stale
        try rejects { try commit(&expected, &stale) }
        try check(stale == backup && expected == tables)
    }
    try commit(&expected, &live)
    var reference = tables
    reference.putLE(new, at: leaf)
    try check(live == reference && expected == reference)
    try rejects { try commit(&expected, &live) }
    try check(live == reference && expected == reference)
    try rejects { _ = try change(tables, instruction, new, fault, sprr, false) }
    for bit in [5, 10, 12, 15, 16, 22, 30, 31] {
        try rejects { _ = try change(tables, instruction ^ UInt32(1) << bit, new, fault, sprr) }
    }
    for bit in [0, 1, 6, 7, 14, 53, 54, 58] {
        try rejects { _ = try change(tables, instruction, new ^ UInt64(1) << bit, fault, sprr) }
    }
    for bit in [32, 34, 48, 50, 52, 54] {
        try rejects { _ = try change(tables, instruction, new, fault, sprr ^ UInt64(1) << bit) }
    }
    for bad in [fault + 8, fault - 1, fault + 1, high - 8, .max] {
        try rejects { _ = try change(tables, instruction, new, bad, sprr) }
    }
    for location in [leaf, aliasEntry] {
        for bit in [0, 6, 7, 14, 53, 54] {
            var altered = tables
            altered.putLE(tables.u64(location) ^ UInt64(1) << bit, at: location)
            try rejects { _ = try change(altered, instruction, new, fault, sprr) }
        }
    }
    try check(tables.u64(leaf) == prior)

    let stackPage = base + 0x54000
    let stackTarget = 2 * page + 21 * 8
    var stackTable = tables
    stackTable.putLE(stackPage | 0x0060_0000_0000_0443, at: stackTarget)
    func stackChange(_ proposed: UInt64, size: Int = 0x54000) throws -> VPhoneGFXMappingChange {
        try VPhoneGFXMappingChange(guarded: true, pc: site, instruction: instruction, far: alias + 21 * 8,
                                   virtual: high, physical: base, text: size, sprr: sprr,
                                   control: control, root: root, tables: stackTable) { field in
            switch field {
            case 21: alias
            case 22: 21
            case 8: proposed
            default: 0
            }
        }
    }
    let protected = stackPage | 0x0020_0000_0000_06C3
    let stack = try stackChange(protected)
    try check(stack.kind == .stack && stack.offset == stackTarget && stack.page == 0x54000)
    var stackLive = stackTable, stackExpected = stackTable
    try stackLive.withUnsafeMutableBytes {
        try stack.commit(guarded: true, snapshot: &stackExpected, live: $0)
    }
    try check(stackLive == stackExpected && stackLive.u64(stackTarget) == protected)
    try check(stackLive.u64(leaf) == prior && stackLive.u64(aliasEntry) == tables.u64(aliasEntry))
    try rejects { _ = try stackChange(protected, size: 0x50000) }
    for bit in [0, 6, 7, 9, 14, 53, 54] { try rejects { _ = try stackChange(protected ^ UInt64(1) << bit) } }

    let start = high + 0x1FE_0000
    var original = tables, restricted = tables
    let first = 2 * page + 2040 * 8
    for i in 0 ..< 8 {
        let backing = root + UInt64(i * page)
        original.putLE(backing + 0x0060_0000_0000_044B, at: first + i * 8)
        restricted.putLE(backing + 0x0020_0000_0000_04CB, at: first + i * 8)
    }
    func inspect(_ bytes: Data, _ state: UInt64 = sprr) throws -> VPhoneGFXTableAliases {
        try VPhoneGFXTableAliases(far: fault, sprr: state, control: control, root: root,
                                   before: original, after: bytes)
    }
    let aliases = try inspect(restricted)
    try check(aliases.address == "0x" + String(start, radix: 16) && aliases.offsets == (0 ..< 8).map { first + $0 * 8 })
    typealias Difference = VPhoneGFXTableAliases.Difference
    for mask in 0 ... 255 {
        var subset = original
        var offsets = [Int]()
        for (i, offset) in aliases.offsets.enumerated() where mask & (1 << i) != 0 {
            subset.putLE(restricted.u64(offset), at: offset)
            offsets.append(offset)
        }
        let difference = Difference(before: original, after: subset)
        try check(difference?.words == mask.nonzeroBitCount && difference?.offsets == offsets)
        if mask == 255 {
            try check(subset == restricted)
            try check(try inspect(subset) == aliases)
        } else {
            try rejects { _ = try inspect(subset) }
        }
    }
    var partial = restricted
    partial.putLE(partial.u64(leaf) ^ 1, at: leaf)
    let extra = Difference(before: original, after: partial)
    try check(extra?.words == 9 && extra?.offsets == [leaf] + Array(aliases.offsets.prefix(7)))
    try rejects { _ = try inspect(partial) }
    try check(Difference(before: original, after: original.dropLast()) == nil)
    try check(Difference(before: Data(), after: Data()) == nil)
    let slice = (Data([0]) + original).dropFirst()
    try check(Difference(before: slice, after: original) == nil)
    print("Verified bounded GFX table differences and rejected all 255 incomplete alias sets")
    try rejects { _ = try inspect(original) }
    for bit in [28, 30, 52, 54] { try rejects { _ = try inspect(restricted, sprr ^ UInt64(1) << bit) } }
    for location in [leaf, page, first - 8] + aliases.offsets {
        for bit in [0, 6, 7, 14, 53, 54] {
            var altered = restricted
            altered.putLE(restricted.u64(location) ^ UInt64(1) << bit, at: location)
            try rejects { _ = try inspect(altered) }
        }
    }
    print("Verified GFX table aliases, protected text transitions and rejected mapping changes")
}
