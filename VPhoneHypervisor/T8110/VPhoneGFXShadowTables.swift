import Foundation

/// Stage-1 permission views for the isolated G14P command 1 profile.
/// Guest descriptors carry SPRR indices. Only the two projections use
/// ordinary ARM page permissions and non-global translations.
struct VPhoneGFXShadowTables: Equatable {
    static let tablePages = 8
    static let tableBytes = tablePages * VPhoneDeviceRAM.pageSize
    static let el1ShadowOffset: UInt64 = 0x20_0000
    static let gl1ShadowOffset: UInt64 = 0x22_0000
    static let el1ASID: UInt64 = 1
    static let gl1ASID: UInt64 = 2

    private static let paMask: UInt64 = 0x0000_FFFF_FFFF_C000
    private static let permMask: UInt64 = (UInt64(3) << 6) | (UInt64(3) << 53)
    private static let firstAlias = VPhoneDeviceRAM.pageSize / 8 - tablePages
    private static let nonGlobalBit: UInt64 = UInt64(1) << 11
    private static let ipaLimit: UInt64 = 1 << 36

    enum Permission: String, Encodable, Equatable {
        case none = "---"
        case rx = "r-x"
        case ro = "r--"
        case rw = "rw-"
    }

    struct Update: Encodable, Equatable {
        let source, offset: Int
        let address: String
        let before, after: UInt64
        let el1Before, el1After: Permission
        let gl1Before, gl1After: Permission
    }

    struct Report: Encodable, Equatable {
        let el1Root, gl1Root: String
        let el1ASID, gl1ASID: UInt64
        var updates: [Update]
        let dispatcherReturnedTo: Int?
        let el1RestrictedPages: Int
        let gl1WritableProtectedPages: Int
        var initializedTableEntries: Int?
        var tableLinks: [VPhoneGFXDeviceMap.Link]?
        var mappedDevicePages: Int?
    }

    let guestRoot: UInt64
    let textBytes: Int
    let el1ShadowBase: UInt64
    let gl1ShadowBase: UInt64
    let sprrEL1: UInt64
    let control: UInt64

    private(set) var guestTables: Data
    private(set) var el1Shadow: Data
    private(set) var gl1Shadow: Data
    private(set) var updates: [Update] = []

    // D16AP has one L1 child and one L2 child. The identity mapping
    // of the isolated image and the eight high table aliases are the
    // only permitted leaves. Verify the entire reservation, including
    // the unused pages, before projecting either view.
    init(guestRoot: UInt64, el1ShadowBase: UInt64, gl1ShadowBase: UInt64,
         sprrEL1: UInt64, control: UInt64, guestTables: Data, textBytes: Int, imageBytes: Int) throws {
        let size = VPhoneDeviceRAM.pageSize
        let page = UInt64(size), bytes = UInt64(Self.tableBytes)
        let physical = VPhoneASCPreload.isolatedBase
        let invalid = VPhoneT8110Error("Unexpected GFX shadow table layout")
        guard size == 1 << 14, guestTables.count == Self.tableBytes, guestTables.startIndex == 0,
              control == 0x1_4019_8080, sprrEL1 == 0xA0E5_8016_F030_C000,
              imageBytes > 0, imageBytes.isMultiple(of: size), UInt64(imageBytes) <= Self.el1ShadowOffset,
              textBytes >= size, textBytes <= imageBytes - 2 * size, textBytes.isMultiple(of: size),
              guestRoot.isMultiple(of: page), guestRoot >= physical + UInt64(textBytes + 2 * size),
              guestRoot <= physical + UInt64(imageBytes), physical + UInt64(imageBytes) - guestRoot >= bytes,
              el1ShadowBase == physical + Self.el1ShadowOffset,
              gl1ShadowBase == physical + Self.gl1ShadowOffset else { throw invalid }
        self.guestRoot = guestRoot
        self.el1ShadowBase = el1ShadowBase
        self.gl1ShadowBase = gl1ShadowBase
        self.sprrEL1 = sprrEL1
        self.control = control
        self.textBytes = textBytes
        self.guestTables = guestTables

        func hierarchy(_ base: UInt64) -> Data {
            var tables = Data(count: Self.tableBytes)
            tables.putLE(base + page + 0x403, at: 0)
            tables.putLE(base + 2 * page + 0x403, at: size)
            return tables
        }
        var expected = hierarchy(guestRoot)
        var el1 = hierarchy(el1ShadowBase), gl1 = hierarchy(gl1ShadowBase)
        func leaf(_ index: Int, _ address: UInt64, _ attributes: UInt64) throws {
            let entry = address | attributes
            let offset = 2 * size + index * 8
            expected.putLE(entry, at: offset)
            el1.putLE(try Self.translateLeaf(entry, sprrEL1: sprrEL1, guarded: false), at: offset)
            gl1.putLE(try Self.translateLeaf(entry, sprrEL1: sprrEL1, guarded: true), at: offset)
        }
        for i in 0 ..< imageBytes / size {
            try leaf(i, physical + UInt64(i * size), i * size < textBytes ? 0x4C3 : 0x0060_0000_0000_0443)
        }
        for i in 0 ..< Self.tablePages {
            try leaf(Self.firstAlias + i, guestRoot + UInt64(i * size), 0x0060_0000_0000_044B)
        }
        guard guestTables == expected else { throw invalid }
        el1Shadow = el1
        gl1Shadow = gl1
    }

    // MARK: - SPRR permission decoding

    static func permission(forLeaf descriptor: UInt64, sprrEL1: UInt64, guarded: Bool) throws -> Permission {
        if descriptor == 0 { return .none }
        guard descriptor & 0x403 == 0x403, descriptor & ~(paMask | permMask | 0x70F) == 0,
              (descriptor & paMask) < ipaLimit else {
            throw VPhoneT8110Error("Unsupported GFX shadow leaf descriptor")
        }
        let index = Int(((descriptor >> 6) & 3) << 2 | ((descriptor >> 53) & 3))
        let nibble = Int((sprrEL1 >> (index * 4)) & 15)
        if guarded {
            return decodeTwoBit(nibble >> 2)
        }
        switch nibble {
        case 7: return .none
        case 9: throw VPhoneT8110Error("Unsupported execute-only SPRR EL1 permission")
        default: return decodeTwoBit(nibble & 3)
        }
    }

    static func translateLeaf(_ descriptor: UInt64, sprrEL1: UInt64, guarded: Bool) throws -> UInt64 {
        let perm = try permission(forLeaf: descriptor, sprrEL1: sprrEL1, guarded: guarded)
        if perm == .none { return 0 }
        let preserved = (descriptor & ~permMask) | nonGlobalBit
        // Encode standard ARMv8-A EL1 permissions with AP[1]=0 (EL0 none, PAN-safe)
        // and UXN=1 (matching SPRR_PERM_EL0 == 0).
        let bits: UInt64 = switch perm {
        case .none: 0
        case .rx:   (UInt64(2) << 6) | (UInt64(1) << 54)                   // AP=10 (RO), PXN=0, UXN=1
        case .ro:   (UInt64(2) << 6) | (UInt64(3) << 53)                   // AP=10 (RO), PXN=1, UXN=1
        case .rw:   (UInt64(0) << 6) | (UInt64(3) << 53)                   // AP=00 (RW), PXN=1, UXN=1
        }
        return preserved | bits
    }

    // MARK: - Command 1 restrictions

    /// The isolated firmware may update an existing table only on a
    /// permission exit for this exact 64-bit store and data register.
    /// In particular, a translation fault is never a table update.
    static func matchesTableExit(instruction: UInt32, syndrome: UInt64) -> Bool {
        let rt = UInt64(instruction & 31)
        return instruction & 0xFFE0_FC00 == 0xF820_7800 && rt != 31 &&
            syndrome == 0x93C0_804F | (rt << 16)
    }

    /// Validate the address and both current views before committing any
    /// byte. Every transition preserves the physical page and GL1 rights
    /// and removes one EL1 right. The third alias maps this leaf table.
    mutating func applyTableWrite(guarded: Bool, pc: UInt64, instruction: UInt32,
                                  far: UInt64, ipa: UInt64, virtual: UInt64, text: Int,
                                  register: (UInt32) throws -> UInt64) throws -> Update {
        let bad = VPhoneT8110Error("Unsupported GFX shadow restriction")
        let size = VPhoneDeviceRAM.pageSize
        guard guarded, text == textBytes, virtual == UInt64.max << 39,
              pc >= virtual, pc - virtual <= UInt64(text - 4), pc.isMultiple(of: 4),
              instruction & 0xFFE0_FC00 == 0xF820_7800 else { throw bad }
        let source = Int(pc - virtual)
        if let first = updates.first, first.source != source { throw bad }
        let rn = (instruction >> 5) & 31, rm = (instruction >> 16) & 31, rt = instruction & 31
        guard rn != 31, rm != 31, rt != 31 else { throw bad }

        let index: Int
        let attributes: UInt64
        switch updates.count {
        case 0 ..< Self.tablePages:
            index = Self.firstAlias + updates.count
            attributes = 0x0020_0000_0000_04CB
        case Self.tablePages:
            index = source / size
            attributes = 0x483
        case Self.tablePages + 1, Self.tablePages + 2:
            index = text / size + updates.count - Self.tablePages - 1
            attributes = 0x0020_0000_0000_06C3
        default:
            throw bad
        }
        let offset = 2 * size + index * 8
        let alias = virtual + UInt64(Self.firstAlias * size)
        let base = try register(rn), scaled = try register(rm)
        guard ipa == guestRoot + UInt64(offset), far == alias + UInt64(offset),
              base == alias + UInt64(2 * size), scaled == UInt64(index) else { throw bad }
        let slot = try VPhoneGFXWalk.resolve(address: far, control: control, root: guestRoot, base: guestRoot, tables: guestTables)
        let before = guestTables.u64(offset), value = try register(rt)
        guard slot.plainTables, slot.physical == ipa,
              try Self.permission(forLeaf: slot.leaf, sprrEL1: sprrEL1, guarded: true) == .rw,
              value == (before & Self.paMask) | attributes else { throw bad }
        let update = try Update(source: source, offset: offset, address: "0x" + String(far, radix: 16),
                                before: before, after: value,
                                el1Before: Self.permission(forLeaf: before, sprrEL1: sprrEL1, guarded: false),
                                el1After: Self.permission(forLeaf: value, sprrEL1: sprrEL1, guarded: false),
                                gl1Before: Self.permission(forLeaf: before, sprrEL1: sprrEL1, guarded: true),
                                gl1After: Self.permission(forLeaf: value, sprrEL1: sprrEL1, guarded: true))
        guard update.el1Before == update.gl1Before, update.gl1Before == update.gl1After,
              update.el1Before == (updates.count == Self.tablePages ? .rx : .rw), update.el1After == .ro,
              try Self.translateLeaf(before, sprrEL1: sprrEL1, guarded: false) == el1Shadow.u64(offset),
              try Self.translateLeaf(before, sprrEL1: sprrEL1, guarded: true) == gl1Shadow.u64(offset) else { throw bad }
        let el1 = try Self.translateLeaf(value, sprrEL1: sprrEL1, guarded: false)
        let gl1 = try Self.translateLeaf(value, sprrEL1: sprrEL1, guarded: true)
        guestTables.putLE(value, at: offset)
        el1Shadow.putLE(el1, at: offset)
        gl1Shadow.putLE(gl1, at: offset)
        updates.append(update)
        return update
    }

    /// Count the changed stage-1 leaves. The original table reservation
    /// requires separate protection at stage 2.
    func isolationCounts() throws -> (el1Restricted: Int, gl1WritableProtected: Int) {
        var restricted = 0, writable = 0
        for change in updates {
            let raw = guestTables.u64(change.offset)
            guard raw == change.after,
                  try Self.translateLeaf(raw, sprrEL1: sprrEL1, guarded: false) == el1Shadow.u64(change.offset),
                  try Self.translateLeaf(raw, sprrEL1: sprrEL1, guarded: true) == gl1Shadow.u64(change.offset) else {
                throw VPhoneT8110Error("Inconsistent GFX shadow restriction")
            }
            if change.el1After == .ro && change.gl1After != .ro { restricted += 1 }
            if change.gl1After == .rw && change.el1After != .rw { writable += 1 }
        }
        return (restricted, writable)
    }

    func report(dispatcherReturnedTo: Int?) throws -> Report {
        let counts = try isolationCounts()
        return Report(el1Root: "0x" + String(el1ShadowBase, radix: 16),
                      gl1Root: "0x" + String(gl1ShadowBase, radix: 16),
                      el1ASID: Self.el1ASID,
                      gl1ASID: Self.gl1ASID,
                      updates: updates,
                      dispatcherReturnedTo: dispatcherReturnedTo,
                      el1RestrictedPages: counts.el1Restricted,
                      gl1WritableProtectedPages: counts.gl1WritableProtected)
    }

    private static func decodeTwoBit(_ value: Int) -> Permission {
        switch value & 3 {
        case 1: .rx
        case 2: .ro
        case 3: .rw
        default: .none
        }
    }
}
