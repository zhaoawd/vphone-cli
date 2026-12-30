import Foundation

// MARK: - Dual-View EL1/GL1 Shadow Stage-1 Tables

/// Pure dual-view shadow stage-1 page table model for the isolated G14P GL1
/// experiment. Keeps the guest's eight-page SPRR-encoded table reservation as
/// the authoritative source and synthesizes separate non-global (nG=1) EL1
/// and GL1 shadow stage-1 tables for standard ARMv8-A hardware translation.
struct VPhoneH26GFXShadowTables {
    static let tablePages = 8
    static let tableBytes = tablePages * VPhoneDeviceRAM.pageSize
    static let el1ShadowOffset: UInt64 = 0x20_0000
    static let gl1ShadowOffset: UInt64 = 0x22_0000
    static let el1ASID: UInt64 = 1
    static let gl1ASID: UInt64 = 2
    /// RTKit invalid-slot sentinels written by `_mmu_get_tt_info+0x68` when
    /// initializing newly allocated L2 (`bit 0 = 0`) and L3 (`bit 1 = 1, bit 0 = 0`)
    /// page-table pages. Architecturally invalid (faulting) in ARMv8-A.
    static let invalidTableSentinel: UInt64 = 0x0000_03FF_FFFF_C000
    static let invalidLeafSentinel: UInt64 = 0x0000_03FF_FFFF_C002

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

    struct TableLink: Encodable, Equatable {
        let source, level, offset, childPage: Int
        let address: String
        let before, after: UInt64
    }

    struct WriteResult: Equatable {
        enum Kind: Equatable {
            case initializedEntry
            case tableLink(TableLink)
            case leafUpdate(Update)
        }

        let offset: Int
        let after: UInt64
        let kind: Kind

        var shadowChanged: Bool {
            if case .initializedEntry = kind { return false }
            return true
        }
    }

    struct SharedRegion: Equatable {
        let guestL2Base: UInt64
        let el1ShadowL2Base: UInt64
        let gl1ShadowL2Base: UInt64
        let guestTables: Data
    }

    struct Report: Encodable, Equatable {
        let el1Root, gl1Root: String
        let el1ASID, gl1ASID: UInt64
        let updates: [Update]
        let dispatcherReturnedTo: Int?
        let el1RestrictedPages: Int
        let gl1WritableProtectedPages: Int
        let initializedTableEntries: Int?
        let tableLinks: [TableLink]?
        let mappedDevicePages: Int?
        let sharedRegionLinked: Bool?
    }

    let guestRoot: UInt64
    let el1ShadowBase: UInt64
    let gl1ShadowBase: UInt64
    let sprrEL1: UInt64
    let control: UInt64
    let sharedRegion: SharedRegion?
    let el1SharedShadow: Data?
    let gl1SharedShadow: Data?

    private(set) var guestTables: Data
    private(set) var el1Shadow: Data
    private(set) var gl1Shadow: Data
    private(set) var pageLevels: [Int: Int]
    private(set) var updates: [Update] = []
    private(set) var tableLinks: [TableLink] = []
    private(set) var initializedTableEntries = 0

    init(guestRoot: UInt64, el1ShadowBase: UInt64, gl1ShadowBase: UInt64,
         sprrEL1: UInt64, control: UInt64, guestTables: Data,
         sharedRegion: SharedRegion? = nil) throws {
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
        let synthesizedShared: (el1: Data, gl1: Data)?
        if let sharedRegion {
            let sharedBytes = UInt64(sharedRegion.guestTables.count)
            guard sharedRegion.guestTables.count >= 2 * Int(page),
                  sharedRegion.guestTables.count.isMultiple(of: Int(page)),
                  sharedRegion.guestL2Base.isMultiple(of: page),
                  sharedRegion.el1ShadowL2Base.isMultiple(of: page),
                  sharedRegion.gl1ShadowL2Base.isMultiple(of: page),
                  sharedRegion.guestL2Base <= Self.ipaLimit - sharedBytes,
                  sharedRegion.el1ShadowL2Base <= Self.ipaLimit - sharedBytes,
                  sharedRegion.gl1ShadowL2Base <= Self.ipaLimit - sharedBytes else { throw invalid }
            let bases: [(UInt64, UInt64)] = [
                (guestRoot, bytes), (el1ShadowBase, bytes), (gl1ShadowBase, bytes),
                (sharedRegion.guestL2Base, sharedBytes),
                (sharedRegion.el1ShadowL2Base, sharedBytes),
                (sharedRegion.gl1ShadowL2Base, sharedBytes),
            ]
            for i in 0 ..< bases.count {
                for j in (i + 1) ..< bases.count {
                    guard !Self.overlaps(bases[i].0, bases[i].1, bases[j].0, bases[j].1) else { throw invalid }
                }
            }
            synthesizedShared = try Self.synthesizeSharedRegion(sharedRegion, sprrEL1: sprrEL1)
        } else {
            synthesizedShared = nil
        }
        self.guestRoot = guestRoot
        self.el1ShadowBase = el1ShadowBase
        self.gl1ShadowBase = gl1ShadowBase
        self.sprrEL1 = sprrEL1
        self.control = control
        self.sharedRegion = sharedRegion
        self.el1SharedShadow = synthesizedShared?.el1
        self.gl1SharedShadow = synthesizedShared?.gl1
        self.guestTables = guestTables
        let synced = try Self.synthesizeWithLevels(guestTables: guestTables, guestRoot: guestRoot,
                                                   el1ShadowBase: el1ShadowBase, gl1ShadowBase: gl1ShadowBase,
                                                   sprrEL1: sprrEL1, sharedRegion: sharedRegion)
        el1Shadow = synced.el1
        gl1Shadow = synced.gl1
        pageLevels = synced.levels
    }

    // MARK: - SPRR Permission Decoding & Leaf Translation

    static func permission(forLeaf descriptor: UInt64, sprrEL1: UInt64, guarded: Bool) throws -> Permission {
        if descriptor == 0 || descriptor == Self.invalidLeafSentinel { return .none }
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
        let result = try synthesizeWithLevels(guestTables: guestTables, guestRoot: guestRoot,
                                              el1ShadowBase: el1ShadowBase, gl1ShadowBase: gl1ShadowBase,
                                              sprrEL1: sprrEL1)
        return (result.el1, result.gl1)
    }

    private static func synthesizeSharedRegion(_ sharedRegion: SharedRegion,
                                               sprrEL1: UInt64) throws -> (el1: Data, gl1: Data) {
        let page = VPhoneDeviceRAM.pageSize
        let invalid = VPhoneT8110Error("Unsupported GFX shared-region translation hierarchy")
        let bytes = sharedRegion.guestTables.count
        guard bytes >= 2 * page, bytes.isMultiple(of: page) else { throw invalid }
        var el1 = Data(count: bytes)
        var gl1 = Data(count: bytes)
        var seenL3 = Set<Int>()
        for l2Index in 0 ..< (page / 8) {
            let l2Offset = l2Index * 8
            let l2Desc = sharedRegion.guestTables.u64(l2Offset)
            if l2Desc == 0 || l2Desc == Self.invalidTableSentinel { continue }
            guard l2Desc & 3 == 3 else { throw invalid }
            let next = l2Desc & paMask
            guard l2Desc == next | 0x403, next >= sharedRegion.guestL2Base + UInt64(page),
                  next - sharedRegion.guestL2Base < UInt64(bytes),
                  (next - sharedRegion.guestL2Base).isMultiple(of: UInt64(page)) else { throw invalid }
            let childPage = Int(next - sharedRegion.guestL2Base) / page
            let childByteOffset = UInt64(childPage * page)
            el1.putLE((sharedRegion.el1ShadowL2Base + childByteOffset) | 0x403, at: l2Offset)
            gl1.putLE((sharedRegion.gl1ShadowL2Base + childByteOffset) | 0x403, at: l2Offset)
            guard seenL3.insert(childPage).inserted else { continue }
            for l3Index in 0 ..< (page / 8) {
                let l3Offset = childPage * page + l3Index * 8
                let leaf = sharedRegion.guestTables.u64(l3Offset)
                if leaf == 0 || leaf == Self.invalidLeafSentinel { continue }
                el1.putLE(try translateLeaf(leaf, sprrEL1: sprrEL1, guarded: false), at: l3Offset)
                gl1.putLE(try translateLeaf(leaf, sprrEL1: sprrEL1, guarded: true), at: l3Offset)
            }
        }
        return (el1, gl1)
    }

    private static func synthesizeWithLevels(guestTables: Data, guestRoot: UInt64,
                                             el1ShadowBase: UInt64, gl1ShadowBase: UInt64,
                                             sprrEL1: UInt64,
                                             sharedRegion: SharedRegion? = nil) throws -> (el1: Data, gl1: Data, levels: [Int: Int]) {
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
            if l1Desc == 0 || l1Desc == Self.invalidTableSentinel { continue }
            if l1Index == 2, let sharedRegion, l1Desc == sharedRegion.guestL2Base | 0x403 {
                el1.putLE(sharedRegion.el1ShadowL2Base | 0x403, at: l1Offset)
                gl1.putLE(sharedRegion.gl1ShadowL2Base | 0x403, at: l1Offset)
                continue
            }
            let l2Page = try tableChildPage(l1Desc, expectedLevel: 2)
            let l2ByteOffset = UInt64(l2Page * page)
            el1.putLE((el1ShadowBase + l2ByteOffset) | 0x403, at: l1Offset)
            gl1.putLE((gl1ShadowBase + l2ByteOffset) | 0x403, at: l1Offset)
            if pageLevel[l2Page] != nil { continue }
            pageLevel[l2Page] = 2

            for l2Index in 0 ..< (page / 8) {
                let l2Offset = l2Page * page + l2Index * 8
                let l2Desc = guestTables.u64(l2Offset)
                if l2Desc == 0 || l2Desc == Self.invalidTableSentinel { continue }
                let l3Page = try tableChildPage(l2Desc, expectedLevel: 3)
                let l3ByteOffset = UInt64(l3Page * page)
                el1.putLE((el1ShadowBase + l3ByteOffset) | 0x403, at: l2Offset)
                gl1.putLE((gl1ShadowBase + l3ByteOffset) | 0x403, at: l2Offset)
                if pageLevel[l3Page] != nil { continue }
                pageLevel[l3Page] = 3

                for l3Index in 0 ..< (page / 8) {
                    let l3Offset = l3Page * page + l3Index * 8
                    let leaf = guestTables.u64(l3Offset)
                    if leaf == 0 || leaf == Self.invalidLeafSentinel { continue }
                    el1.putLE(try translateLeaf(leaf, sprrEL1: sprrEL1, guarded: false), at: l3Offset)
                    gl1.putLE(try translateLeaf(leaf, sprrEL1: sprrEL1, guarded: true), at: l3Offset)
                }
            }
        }
        return (el1, gl1, pageLevel)
    }

    // MARK: - Guarded Stage-2 Table Write Emulation

    /// Decode and atomically apply a GL1 stage-2 trapped 64-bit store targeting
    /// the write-protected guest page-table reservation: register-offset
    /// (`STR Xt, [Xn, Xm, LSL #3]` / `STR Xt, [Xn, Wm, UXTW #3]`), or optionally
    /// unsigned-immediate (`STR Xt, [Xn, #pimm]`) strictly for `L1[2]` shared-region
    /// link/unlink (`__rtk_mmu_disable_shared_region` / `__rtk_mmu_set_shared_region`).
    mutating func applyGuardedTableWrite(guarded: Bool, pc: UInt64, instruction: UInt32,
                                         far: UInt64, ipa: UInt64, virtual: UInt64, text: Int,
                                         allowHierarchyGrowth: Bool,
                                         allowSharedRegionToggle: Bool = false,
                                         register: (UInt32) throws -> UInt64) throws -> WriteResult {
        let bad = VPhoneT8110Error("Unsupported guarded GFX shadow table write")
        let size = UInt64(VPhoneDeviceRAM.pageSize)
        let masked = instruction & 0xFFE0_FC00
        let isLSL3 = masked == 0xF820_7800
        let isUXTW3 = allowHierarchyGrowth && masked == 0xF820_5800
        let isImm64 = allowSharedRegionToggle && (instruction & 0xFFC0_0000) == 0xF900_0000
        guard guarded, text >= Int(size), virtual <= .max - UInt64(text), text.isMultiple(of: Int(size)),
              pc >= virtual, pc - virtual <= UInt64(text - 4), pc.isMultiple(of: 4),
              isLSL3 || isUXTW3 || isImm64,
              ipa >= guestRoot, ipa - guestRoot <= UInt64(Self.tableBytes - 8),
              ipa.isMultiple(of: 8), far.isMultiple(of: 8) else { throw bad }
        let rn = (instruction >> 5) & 31, rt = instruction & 31
        guard rn != 31 else { throw bad }
        let baseAddress = try register(rn)
        let value: UInt64 = rt == 31 ? 0 : try register(rt)
        if isImm64 {
            let byteOffset = UInt64((instruction >> 10) & 0xFFF) << 3
            guard baseAddress <= .max - byteOffset, far == baseAddress + byteOffset else { throw bad }
        } else {
            let rm = (instruction >> 16) & 31
            guard rm != 31 else { throw bad }
            let rawIndex = try register(rm)
            let index: UInt64 = isUXTW3 ? UInt64(UInt32(truncatingIfNeeded: rawIndex)) : rawIndex
            guard index < (1 << 58), baseAddress <= .max - (index << 3),
                  far == baseAddress + (index << 3) else { throw bad }
        }

        // Verify the guest VA resolves through authoritative tables to this exact
        // table IPA and that SPRR GL1 permits writes through that mapping.
        let slot = try VPhoneH26GFXWalk.resolve(address: far, control: control, root: guestRoot,
                                             base: guestRoot, tables: guestTables)
        guard slot.plainTables, slot.physical == ipa,
              try Self.permission(forLeaf: slot.leaf, sprrEL1: sprrEL1, guarded: true) == .rw else {
            throw bad
        }

        let offset = Int(ipa - guestRoot)
        let pageIndex = offset / Int(size)
        let before = guestTables.u64(offset)

        if isImm64 {
            guard pageLevels[pageIndex] == 1, offset == 2 * 8, let sharedRegion,
                  value == 0 || value == sharedRegion.guestL2Base | 0x403 else { throw bad }
        }

        switch pageLevels[pageIndex] {
        case nil:
            guard allowHierarchyGrowth,
                  value == 0 || value == Self.invalidTableSentinel || value == Self.invalidLeafSentinel else {
                throw bad
            }
            guestTables.putLE(value, at: offset)
            initializedTableEntries += 1
            return WriteResult(offset: offset, after: value, kind: .initializedEntry)

        case let level? where level == 1 || level == 2:
            guard allowHierarchyGrowth || isImm64 else { throw bad }
            if level == 1 { guard (offset % Int(size)) / 8 < 8 else { throw bad } }
            let childPage: Int
            if value == 0 || value == Self.invalidTableSentinel {
                childPage = -1
            } else if level == 1, offset == 2 * 8, let sharedRegion, value == sharedRegion.guestL2Base | 0x403 {
                childPage = -2
            } else {
                let next = value & Self.paMask
                guard value == next | 0x403, next >= guestRoot,
                      next - guestRoot < UInt64(Self.tableBytes),
                      (next - guestRoot).isMultiple(of: size) else { throw bad }
                childPage = Int(next - guestRoot) / Int(size)
                guard childPage != 0 else { throw bad }
            }
            var candidate = guestTables
            candidate.putLE(value, at: offset)
            let synced = try Self.synthesizeWithLevels(guestTables: candidate, guestRoot: guestRoot,
                                                       el1ShadowBase: el1ShadowBase, gl1ShadowBase: gl1ShadowBase,
                                                       sprrEL1: sprrEL1, sharedRegion: sharedRegion)
            guestTables = candidate
            el1Shadow = synced.el1
            gl1Shadow = synced.gl1
            pageLevels = synced.levels
            let link = TableLink(source: Int(pc - virtual), level: level, offset: offset,
                                 childPage: childPage, address: "0x" + String(far, radix: 16),
                                 before: before, after: value)
            tableLinks.append(link)
            return WriteResult(offset: offset, after: value, kind: .tableLink(link))

        case 3?:
            let el1Before = try Self.permission(forLeaf: before, sprrEL1: sprrEL1, guarded: false)
            let gl1Before = try Self.permission(forLeaf: before, sprrEL1: sprrEL1, guarded: true)
            let el1After = try Self.permission(forLeaf: value, sprrEL1: sprrEL1, guarded: false)
            let gl1After = try Self.permission(forLeaf: value, sprrEL1: sprrEL1, guarded: true)
            let el1Leaf = try Self.translateLeaf(value, sprrEL1: sprrEL1, guarded: false)
            let gl1Leaf = try Self.translateLeaf(value, sprrEL1: sprrEL1, guarded: true)
            guestTables.putLE(value, at: offset)
            el1Shadow.putLE(el1Leaf, at: offset)
            gl1Shadow.putLE(gl1Leaf, at: offset)
            let update = Update(source: Int(pc - virtual), offset: offset,
                                address: "0x" + String(far, radix: 16),
                                before: before, after: value,
                                el1Before: el1Before, el1After: el1After,
                                gl1Before: gl1Before, gl1After: gl1After)
            updates.append(update)
            return WriteResult(offset: offset, after: value, kind: .leafUpdate(update))

        default:
            throw bad
        }
    }

    /// Decode and atomically apply a GL1 stage-2 trapped 64-bit register-offset
    /// leaf store (`STR Xt, [Xn, Xm, LSL #3]`) targeting an active L3 page.
    mutating func applyTableWrite(guarded: Bool, pc: UInt64, instruction: UInt32,
                                  far: UInt64, ipa: UInt64, virtual: UInt64, text: Int,
                                  register: (UInt32) throws -> UInt64) throws -> Update {
        let result = try applyGuardedTableWrite(guarded: guarded, pc: pc, instruction: instruction,
                                                far: far, ipa: ipa, virtual: virtual, text: text,
                                                allowHierarchyGrowth: false, register: register)
        guard case let .leafUpdate(update) = result.kind else {
            throw VPhoneT8110Error("Unsupported guarded GFX shadow table write")
        }
        return update
    }

    /// Independently re-synthesize both EL1 and GL1 shadow tables from the
    /// authoritative guest tables and verify bit-for-bit parity with the
    /// incrementally updated shadow buffers and page-level map.
    func verifySynthesisParity() throws {
        let synced = try Self.synthesizeWithLevels(guestTables: guestTables, guestRoot: guestRoot,
                                                   el1ShadowBase: el1ShadowBase, gl1ShadowBase: gl1ShadowBase,
                                                   sprrEL1: sprrEL1, sharedRegion: sharedRegion)
        guard synced.el1 == el1Shadow, synced.gl1 == gl1Shadow, synced.levels == pageLevels else {
            throw VPhoneT8110Error("GFX shadow tables failed synthesis parity check")
        }
        if let sharedRegion {
            let syncedShared = try Self.synthesizeSharedRegion(sharedRegion, sprrEL1: sprrEL1)
            guard syncedShared.el1 == el1SharedShadow, syncedShared.gl1 == gl1SharedShadow else {
                throw VPhoneT8110Error("GFX shared-region shadow tables failed synthesis parity check")
            }
        }
    }

    /// Count leaf mappings where EL1 is restricted relative to GL1 (e.g. EL1 RO/NX
    /// while GL1 retains RW or RX), plus mapped device-memory leaves (AttrIndx == 1).
    func mappingCounts() throws -> (el1Restricted: Int, gl1WritableProtected: Int, devicePages: Int) {
        let page = VPhoneDeviceRAM.pageSize
        var el1Restricted = 0, gl1WritableProtected = 0, devicePages = 0
        var seenL2 = Set<Int>(), seenL3 = Set<Int>()
        for l1Index in 0 ..< 8 {
            let l1Desc = guestTables.u64(l1Index * 8)
            guard l1Desc & 3 == 3 else { continue }
            if l1Index == 2, let sharedRegion, l1Desc == sharedRegion.guestL2Base | 0x403 { continue }
            let l2Page = Int((l1Desc & Self.paMask) - guestRoot) / page
            guard seenL2.insert(l2Page).inserted else { continue }
            for l2Index in 0 ..< (page / 8) {
                let l2Desc = guestTables.u64(l2Page * page + l2Index * 8)
                guard l2Desc & 3 == 3 else { continue }
                let l3Page = Int((l2Desc & Self.paMask) - guestRoot) / page
                guard seenL3.insert(l3Page).inserted else { continue }
                for l3Index in 0 ..< (page / 8) {
                    let leaf = guestTables.u64(l3Page * page + l3Index * 8)
                    if leaf == 0 || leaf == Self.invalidLeafSentinel { continue }
                    let el1Perm = try Self.permission(forLeaf: leaf, sprrEL1: sprrEL1, guarded: false)
                    let gl1Perm = try Self.permission(forLeaf: leaf, sprrEL1: sprrEL1, guarded: true)
                    if el1Perm != gl1Perm { el1Restricted += 1 }
                    if gl1Perm == .rw && el1Perm != .rw { gl1WritableProtected += 1 }
                    if ((leaf >> 2) & 7) == 1 { devicePages += 1 }
                }
            }
        }
        return (el1Restricted, gl1WritableProtected, devicePages)
    }

    func isolationCounts() throws -> (el1Restricted: Int, gl1WritableProtected: Int) {
        let counts = try mappingCounts()
        return (counts.el1Restricted, counts.gl1WritableProtected)
    }

    func report(dispatcherReturnedTo: Int?) throws -> Report {
        let counts = try mappingCounts()
        let linked = sharedRegion.map { guestTables.u64(2 * 8) == $0.guestL2Base | 0x403 }
        return Report(el1Root: "0x" + String(el1ShadowBase, radix: 16),
                      gl1Root: "0x" + String(gl1ShadowBase, radix: 16),
                      el1ASID: Self.el1ASID,
                      gl1ASID: Self.gl1ASID,
                      updates: updates,
                      dispatcherReturnedTo: dispatcherReturnedTo,
                      el1RestrictedPages: counts.el1Restricted,
                      gl1WritableProtectedPages: counts.gl1WritableProtected,
                      initializedTableEntries: initializedTableEntries == 0 ? nil : initializedTableEntries,
                      tableLinks: tableLinks.isEmpty ? nil : tableLinks,
                      mappedDevicePages: counts.devicePages == 0 ? nil : counts.devicePages,
                      sharedRegionLinked: linked)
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
        overlaps(a, size, b, size)
    }

    private static func overlaps(_ a: UInt64, _ aSize: UInt64, _ b: UInt64, _ bSize: UInt64) -> Bool {
        a < b + bSize && b < a + aSize
    }
}
