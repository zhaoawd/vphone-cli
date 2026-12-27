import Foundation

// MARK: - Dual-View EL1/GL1 Shadow Stage-1 Tables

/// Pure dual-view shadow stage-1 page table model for the isolated G14P GL1
/// experiment. Keeps the guest's eight-page SPRR-encoded table reservation as
/// the authoritative source and synthesizes separate non-global (nG=1) EL1
/// and GL1 shadow stage-1 tables for standard ARMv8-A hardware translation.
struct VPhoneGFXShadowTables {
    static let tablePages = 8
    static let tableBytes = tablePages * VPhoneDeviceRAM.pageSize
    static let el1ShadowOffset: UInt64 = 0x20_0000
    static let gl1ShadowOffset: UInt64 = 0x22_0000
    static let el1ASID: UInt64 = 1
    static let gl1ASID: UInt64 = 2

    private static let paMask: UInt64 = 0x0000_FFFF_FFFF_C000
    private static let permMask: UInt64 = (UInt64(3) << 6) | (UInt64(3) << 53)
    private static let reservedLeafMask: UInt64 = 0xF81F_0000_0000_0000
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
        let updates: [Update]
        let dispatcherReturnedTo: Int?
        let el1RestrictedPages: Int
        let gl1WritableProtectedPages: Int
    }

    let guestRoot: UInt64
    let el1ShadowBase: UInt64
    let gl1ShadowBase: UInt64
    let sprrEL1: UInt64
    let control: UInt64

    private(set) var guestTables: Data
    private(set) var el1Shadow: Data
    private(set) var gl1Shadow: Data
    private(set) var updates: [Update] = []

    init(guestRoot: UInt64, el1ShadowBase: UInt64, gl1ShadowBase: UInt64,
         sprrEL1: UInt64, control: UInt64, guestTables: Data) throws {
        let page = UInt64(VPhoneDeviceRAM.pageSize)
        let bytes = UInt64(Self.tableBytes)
        let invalid = VPhoneT8110Error("Invalid GFX shadow table configuration")
        guard page == 1 << 14, guestTables.count == Self.tableBytes,
              control == 0x1_4019_8080,
              guestRoot.isMultiple(of: page), el1ShadowBase.isMultiple(of: page), gl1ShadowBase.isMultiple(of: page),
              guestRoot <= Self.ipaLimit - bytes, el1ShadowBase <= Self.ipaLimit - bytes,
              gl1ShadowBase <= Self.ipaLimit - bytes,
              !Self.overlaps(guestRoot, el1ShadowBase, size: bytes),
              !Self.overlaps(guestRoot, gl1ShadowBase, size: bytes),
              !Self.overlaps(el1ShadowBase, gl1ShadowBase, size: bytes) else { throw invalid }
        self.guestRoot = guestRoot
        self.el1ShadowBase = el1ShadowBase
        self.gl1ShadowBase = gl1ShadowBase
        self.sprrEL1 = sprrEL1
        self.control = control
        self.guestTables = guestTables
        let synced = try Self.synthesize(guestTables: guestTables, guestRoot: guestRoot,
                                         el1ShadowBase: el1ShadowBase, gl1ShadowBase: gl1ShadowBase,
                                         sprrEL1: sprrEL1)
        el1Shadow = synced.el1
        gl1Shadow = synced.gl1
    }

    // MARK: - SPRR Permission Decoding & Leaf Translation

    static func permission(forLeaf descriptor: UInt64, sprrEL1: UInt64, guarded: Bool) throws -> Permission {
        if descriptor == 0 { return .none }
        guard descriptor & 3 == 3, descriptor & reservedLeafMask == 0,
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

    // MARK: - Table Tree Synchronization

    /// Atomically validate and translate the full three-level TTBR1 hierarchy
    /// from the authoritative eight-page guest table reservation into separate
    /// EL1 and GL1 shadow stage-1 tables.
    static func synthesize(guestTables: Data, guestRoot: UInt64,
                           el1ShadowBase: UInt64, gl1ShadowBase: UInt64,
                           sprrEL1: UInt64) throws -> (el1: Data, gl1: Data) {
        let page = VPhoneDeviceRAM.pageSize
        let invalid = VPhoneT8110Error("Unsupported GFX translation hierarchy for shadow tables")
        guard guestTables.count == tableBytes else { throw invalid }
        var el1 = Data(count: tableBytes)
        var gl1 = Data(count: tableBytes)
        var pageLevel: [Int: Int] = [0: 1]

        // T1SZ = 25 (39-bit VA) uses only the first 8 entries of the L1 table.
        for i in 8 ..< (page / 8) {
            guard guestTables.u64(i * 8) == 0 else { throw invalid }
        }

        func tableChildPage(_ descriptor: UInt64, expectedLevel: Int) throws -> Int {
            guard descriptor & 3 == 3 else { throw invalid }
            let next = descriptor & paMask
            guard descriptor == next | 0x403, next >= guestRoot,
                  next - guestRoot < UInt64(tableBytes),
                  (next - guestRoot).isMultiple(of: UInt64(page)) else { throw invalid }
            let child = Int(next - guestRoot) / page
            guard child != 0 else { throw invalid }
            if let existing = pageLevel[child] {
                guard existing == expectedLevel else { throw invalid }
            }
            return child
        }

        for l1Index in 0 ..< 8 {
            let l1Offset = l1Index * 8
            let l1Desc = guestTables.u64(l1Offset)
            if l1Desc == 0 { continue }
            let l2Page = try tableChildPage(l1Desc, expectedLevel: 2)
            let l2ByteOffset = UInt64(l2Page * page)
            el1.putLE((el1ShadowBase + l2ByteOffset) | 0x403, at: l1Offset)
            gl1.putLE((gl1ShadowBase + l2ByteOffset) | 0x403, at: l1Offset)
            if pageLevel[l2Page] != nil { continue }
            pageLevel[l2Page] = 2

            for l2Index in 0 ..< (page / 8) {
                let l2Offset = l2Page * page + l2Index * 8
                let l2Desc = guestTables.u64(l2Offset)
                if l2Desc == 0 { continue }
                let l3Page = try tableChildPage(l2Desc, expectedLevel: 3)
                let l3ByteOffset = UInt64(l3Page * page)
                el1.putLE((el1ShadowBase + l3ByteOffset) | 0x403, at: l2Offset)
                gl1.putLE((gl1ShadowBase + l3ByteOffset) | 0x403, at: l2Offset)
                if pageLevel[l3Page] != nil { continue }
                pageLevel[l3Page] = 3

                for l3Index in 0 ..< (page / 8) {
                    let l3Offset = l3Page * page + l3Index * 8
                    let leaf = guestTables.u64(l3Offset)
                    if leaf == 0 { continue }
                    el1.putLE(try translateLeaf(leaf, sprrEL1: sprrEL1, guarded: false), at: l3Offset)
                    gl1.putLE(try translateLeaf(leaf, sprrEL1: sprrEL1, guarded: true), at: l3Offset)
                }
            }
        }
        return (el1, gl1)
    }

    // MARK: - Guarded Stage-2 Table Write Emulation

    /// Decode and atomically apply a GL1 stage-2 trapped 64-bit register-offset
    /// store (`STR Xt, [Xn, Xm, LSL #3]`) targeting the write-protected guest
    /// page-table reservation, resynchronizing both shadow banks.
    mutating func applyTableWrite(guarded: Bool, pc: UInt64, instruction: UInt32,
                                  far: UInt64, ipa: UInt64, virtual: UInt64, text: Int,
                                  register: (UInt32) throws -> UInt64) throws -> Update {
        let bad = VPhoneT8110Error("Unsupported guarded GFX shadow table write")
        let size = UInt64(VPhoneDeviceRAM.pageSize)
        guard guarded, text >= Int(size), virtual <= .max - UInt64(text), text.isMultiple(of: Int(size)),
              pc >= virtual, pc - virtual <= UInt64(text - 4), pc.isMultiple(of: 4),
              instruction & 0xFFE0_FC00 == 0xF820_7800,
              ipa >= guestRoot, ipa - guestRoot <= UInt64(Self.tableBytes - 8),
              ipa.isMultiple(of: 8), far.isMultiple(of: 8) else { throw bad }
        let rn = (instruction >> 5) & 31, rm = (instruction >> 16) & 31, rt = instruction & 31
        guard rn != 31, rm != 31 else { throw bad }
        let baseAddress = try register(rn)
        let index = try register(rm)
        let value: UInt64 = rt == 31 ? 0 : try register(rt)
        guard index < (1 << 58), baseAddress <= .max - (index << 3),
              far == baseAddress + (index << 3) else { throw bad }

        // Verify the guest VA resolves through authoritative tables to this exact
        // table IPA and that SPRR GL1 permits writes through that mapping.
        let slot = try VPhoneGFXWalk(address: far, control: control, root: guestRoot,
                                     base: guestRoot, tables: guestTables)
        guard slot.plainTables, slot.physical == ipa,
              try Self.permission(forLeaf: slot.leaf, sprrEL1: sprrEL1, guarded: true) == .rw else {
            throw bad
        }

        let offset = Int(ipa - guestRoot)
        let before = guestTables.u64(offset)
        let el1Before = try Self.permission(forLeaf: before, sprrEL1: sprrEL1, guarded: false)
        let gl1Before = try Self.permission(forLeaf: before, sprrEL1: sprrEL1, guarded: true)
        let el1After = try Self.permission(forLeaf: value, sprrEL1: sprrEL1, guarded: false)
        let gl1After = try Self.permission(forLeaf: value, sprrEL1: sprrEL1, guarded: true)

        var candidate = guestTables
        candidate.putLE(value, at: offset)
        let synced = try Self.synthesize(guestTables: candidate, guestRoot: guestRoot,
                                         el1ShadowBase: el1ShadowBase, gl1ShadowBase: gl1ShadowBase,
                                         sprrEL1: sprrEL1)
        guestTables = candidate
        el1Shadow = synced.el1
        gl1Shadow = synced.gl1
        let update = Update(source: Int(pc - virtual), offset: offset,
                            address: "0x" + String(far, radix: 16),
                            before: before, after: value,
                            el1Before: el1Before, el1After: el1After,
                            gl1Before: gl1Before, gl1After: gl1After)
        updates.append(update)
        return update
    }

    /// Count leaf mappings where EL1 is restricted relative to GL1 (e.g. EL1 RO/NX
    /// while GL1 retains RW or RX).
    func isolationCounts() throws -> (el1Restricted: Int, gl1WritableProtected: Int) {
        let page = VPhoneDeviceRAM.pageSize
        var el1Restricted = 0, gl1WritableProtected = 0
        var seenL2 = Set<Int>(), seenL3 = Set<Int>()
        for l1Index in 0 ..< 8 {
            let l1Desc = guestTables.u64(l1Index * 8)
            guard l1Desc & 3 == 3 else { continue }
            let l2Page = Int((l1Desc & Self.paMask) - guestRoot) / page
            guard seenL2.insert(l2Page).inserted else { continue }
            for l2Index in 0 ..< (page / 8) {
                let l2Desc = guestTables.u64(l2Page * page + l2Index * 8)
                guard l2Desc & 3 == 3 else { continue }
                let l3Page = Int((l2Desc & Self.paMask) - guestRoot) / page
                guard seenL3.insert(l3Page).inserted else { continue }
                for l3Index in 0 ..< (page / 8) {
                    let leaf = guestTables.u64(l3Page * page + l3Index * 8)
                    if leaf == 0 { continue }
                    let el1Perm = try Self.permission(forLeaf: leaf, sprrEL1: sprrEL1, guarded: false)
                    let gl1Perm = try Self.permission(forLeaf: leaf, sprrEL1: sprrEL1, guarded: true)
                    if el1Perm != gl1Perm { el1Restricted += 1 }
                    if gl1Perm == .rw && el1Perm != .rw { gl1WritableProtected += 1 }
                }
            }
        }
        return (el1Restricted, gl1WritableProtected)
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

    private static func overlaps(_ a: UInt64, _ b: UInt64, size: UInt64) -> Bool {
        a < b + size && b < a + size
    }
}
