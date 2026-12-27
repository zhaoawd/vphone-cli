import Foundation

/// Only the two observed command 0x10 requests can extend the D16
/// command 1 view. The image, its aliases and the original hierarchy
/// are frozen. The guest never receives stage-2 device backing.
struct VPhoneGFXDeviceMap: Equatable {
    typealias Region = VPhoneGFXPlatform.Region
    typealias Shadow = VPhoneGFXShadowTables

    struct Link: Encodable, Equatable {
        let source, level, offset, childPage: Int
        let address: String
        let before, after: UInt64
    }

    struct Store {
        let offset: Int
        let value: UInt64
        let changesProjection: Bool
    }

    private static let page = VPhoneDeviceRAM.pageSize
    private static let entries = page / 8
    private static let emptyTable: UInt64 = 0x0000_03FF_FFFF_C000
    private static let emptyLeaf: UInt64 = 0x0000_03FF_FFFF_C002
    private static let deviceFlags: UInt64 = 0x0060_0000_0000_0447
    private static let high = UInt64.max << 39
    private static let aliases = high + 0x1FE_0000
    private let baseline: Shadow
    let platform: VPhoneGFXPlatform

    private(set) var guestTables, el1Shadow, gl1Shadow: Data
    private(set) var initialized = 0
    private var initializer: Int?
    private(set) var links = [Link]()
    private(set) var leaves = [Shadow.Update]()
    private(set) var active: Region?

    init(_ shadow: Shadow, platform: VPhoneGFXPlatform) throws {
        guard platform.inputs == .both, shadow.updates.count == 11,
              try shadow.isolationCounts() == (11, 10) else {
            throw VPhoneT8110Error("Incomplete GFX mapping prerequisites")
        }
        baseline = shadow
        self.platform = platform
        guestTables = shadow.guestTables
        el1Shadow = shadow.el1Shadow
        gl1Shadow = shadow.gl1Shadow
    }

    mutating func begin(_ region: Region) throws {
        guard active == nil, leaves.count == region.firstPage else {
            throw VPhoneT8110Error("Unexpected GFX mapping sequence")
        }
        active = region
    }

    mutating func finish(result: UInt32) throws {
        guard let region = active, result == 0, initialized == 2 * Self.entries, links.count == 2,
              leaves.count == region.firstPage + region.pageCount else {
            throw VPhoneT8110Error("Incomplete GFX device mapping")
        }
        try verify()
        active = nil
    }

    /// Match the decoded guest store to the next slot before committing
    /// any bytes. The alias, its original page and its two protected
    /// projections must already exist. No guest vector is resumed here.
    mutating func apply(guarded: Bool, pc: UInt64, instruction: UInt32, syndrome: UInt64,
                        far: UInt64, ipa: UInt64, register: (UInt32) throws -> UInt64) throws -> Store {
        let failure = VPhoneT8110Error("Unexpected GFX device table store")
        let page = Self.page
        guard guarded, let active, pc >= Self.high, pc.isMultiple(of: 4),
              pc - Self.high < UInt64(baseline.textBytes), ipa >= baseline.guestRoot,
              ipa - baseline.guestRoot < Shadow.tableBytes, ipa.isMultiple(of: 8),
              leaves.count < active.firstPage + active.pageCount else { throw failure }
        let source = Int(pc - Self.high), offset = Int(ipa - baseline.guestRoot)
        let raw = guestTables.u64(offset)
        let alias = Self.aliases + UInt64(offset / page * page)
        let slot = try VPhoneGFXWalk.resolve(address: far, control: baseline.control, root: baseline.guestRoot,
                                            base: baseline.guestRoot, tables: guestTables)
        guard far == Self.aliases + UInt64(offset), slot.plainTables, slot.physical == ipa,
              slot.leaf == (ipa & ~UInt64(page - 1)) | 0x0020_0000_0000_04CB,
              try Shadow.permission(forLeaf: slot.leaf, sprrEL1: baseline.sprrEL1, guarded: false) == .ro,
              try Shadow.permission(forLeaf: slot.leaf, sprrEL1: baseline.sprrEL1, guarded: true) == .rw,
              el1Shadow.u64(offset) == 0, gl1Shadow.u64(offset) == 0 else { throw failure }

        let linking = links.count < 2 && initialized == (links.count + 1) * Self.entries
        let filling = links.count < 2 && !linking
        let rn = (instruction >> 5) & 31, rm = (instruction >> 16) & 31, rt = instruction & 31
        let encoding: UInt32 = linking ? 0xF820_5800 : 0xF820_7800
        // The first 4096 initializers and the first eight new leaves
        // have a distinct host exit on M1. Never accept this for the
        // command 1 restrictions, links, or subsequent CPU pages.
        let expected: UInt64 = filling ? 0x93CC_8047 : (linking || active == .cpu ? 0x93C8_804F : 0x93C8_8047)
        guard instruction & 0xFFE0_FC00 == encoding, syndrome == expected,
              rn == (filling ? 0 : linking ? 20 : 21), rm == (filling ? 8 : linking ? 27 : 22),
              rt == (filling ? 12 : 8), try register(rn) == alias else { throw failure }
        let index = try register(rm), value = try register(rt)
        let scaled = linking ? UInt64(UInt32(truncatingIfNeeded: index)) : index
        guard scaled == UInt64(offset % page / 8) else { throw failure }
        if filling {
            let sentinel = links.isEmpty ? Self.emptyTable : Self.emptyLeaf
            guard offset == 3 * page + initialized * 8, raw == 0, value == sentinel,
                  initializer == nil || initializer == source else { throw failure }
            initializer = source
            guestTables.putLE(value, at: offset)
            initialized += 1
            return Store(offset: offset, value: value, changesProjection: false)
        }

        let el1, gl1: UInt64
        if linking {
            let child = links.count + 3
            let descriptor = UInt64(child * page) | 0x403
            guard offset == (child == 3 ? 8 : 3 * page + 0x400),
                  raw == (child == 3 ? 0 : Self.emptyTable), value == baseline.guestRoot + descriptor,
                  links.first == nil || links.first?.source == source else { throw failure }
            el1 = baseline.el1ShadowBase + descriptor
            gl1 = baseline.gl1ShadowBase + descriptor
            links.append(Link(source: source, level: links.count + 1, offset: offset, childPage: child,
                              address: "0x" + String(far, radix: 16), before: raw, after: value))
        } else {
            let physical = platform.base(active) + UInt64((leaves.count - active.firstPage) * page)
            guard source == baseline.updates.first?.source, offset == 4 * page + leaves.count * 8,
                  raw == Self.emptyLeaf, value == physical | Self.deviceFlags else { throw failure }
            el1 = try Shadow.translateLeaf(value, sprrEL1: baseline.sprrEL1, guarded: false)
            gl1 = try Shadow.translateLeaf(value, sprrEL1: baseline.sprrEL1, guarded: true)
            guard el1 == physical | 0x0060_0000_0000_0C07, gl1 == el1 else { throw failure }
            leaves.append(Shadow.Update(source: source, offset: offset, address: "0x" + String(far, radix: 16),
                                        before: raw, after: value, el1Before: .none, el1After: .rw,
                                        gl1Before: .none, gl1After: .rw))
        }
        guestTables.putLE(value, at: offset)
        el1Shadow.putLE(el1, at: offset)
        gl1Shadow.putLE(gl1, at: offset)
        return Store(offset: offset, value: value, changesProjection: true)
    }

    var textBytes: Int { baseline.textBytes }

    /// Accept an MMIO exit only after the corresponding request has
    /// returned and the authoritative and both projected paths agree.
    func translate(region: Region, far: UInt64, ipa: UInt64) throws
        -> (walk: VPhoneGFXWalk, projected: UInt64, el1: Shadow.Permission, gl1: Shadow.Permission) {
        let failure = VPhoneT8110Error("Invalid GFX device translation")
        guard active == nil, leaves.count >= region.firstPage + region.pageCount, far >= region.virtualBase,
              far - region.virtualBase < region.pageCount * Self.page,
              ipa == platform.base(region) + (far - region.virtualBase) else { throw failure }
        let root = baseline.guestRoot, el = baseline.el1ShadowBase, gl = baseline.gl1ShadowBase
        let walk = try VPhoneGFXWalk(address: far, control: baseline.control, root: root, base: root, tables: guestTables)
        let a = try VPhoneGFXWalk.resolve(address: far, control: baseline.control, root: el, base: el, tables: el1Shadow)
        let b = try VPhoneGFXWalk.resolve(address: far, control: baseline.control, root: gl, base: gl, tables: gl1Shadow)
        let pa = ipa & ~UInt64(Self.page - 1)
        let el1 = try Shadow.permission(forLeaf: walk.leaf, sprrEL1: baseline.sprrEL1, guarded: false)
        let gl1 = try Shadow.permission(forLeaf: walk.leaf, sprrEL1: baseline.sprrEL1, guarded: true)
        guard walk.plainTables, a.plainTables, b.plainTables, walk.physical == ipa, a.physical == ipa,
              b.physical == ipa, walk.leaf == pa | Self.deviceFlags, el1 == .rw, gl1 == .rw,
              a.leaf == pa | 0x0060_0000_0000_0C07, b.leaf == a.leaf else { throw failure }
        return (walk, a.leaf, el1, gl1)
    }

    func report(dispatcherReturnedTo: Int?) throws -> Shadow.Report {
        try verify()
        var result = try baseline.report(dispatcherReturnedTo: dispatcherReturnedTo)
        result.updates.append(contentsOf: leaves)
        result.initializedTableEntries = initialized
        result.tableLinks = links
        result.mappedDevicePages = leaves.count
        return result
    }

    /// Rebuild the entire reservation independently from the frozen
    /// command 1 state. This also verifies partial progress at a stop.
    func verify() throws {
        let failure = VPhoneT8110Error("Inconsistent GFX device translation tables")
        let page = Self.page
        guard initialized <= 2 * Self.entries, links.count <= 2, leaves.count <= 264,
              links.count * Self.entries <= initialized, initialized <= (links.count + 1) * Self.entries,
              leaves.isEmpty || links.count == 2 else { throw failure }
        var expected = baseline.guestTables
        var el1 = baseline.el1Shadow, gl1 = baseline.gl1Shadow
        for i in 0 ..< initialized {
            expected.putLE(i < Self.entries ? Self.emptyTable : Self.emptyLeaf, at: page * 3 + i * 8)
        }
        for (i, link) in links.enumerated() {
            let offset = i == 0 ? 8 : page * 3 + 128 * 8
            let child = UInt64((3 + i) * page) | 0x403
            guard link.level == i + 1, link.offset == offset, link.childPage == i + 3,
                  link.before == expected.u64(offset), link.after == baseline.guestRoot + child else { throw failure }
            expected.putLE(baseline.guestRoot + child, at: offset)
            el1.putLE(baseline.el1ShadowBase + child, at: offset)
            gl1.putLE(baseline.gl1ShadowBase + child, at: offset)
        }
        for (i, change) in leaves.enumerated() {
            let offset = 4 * page + i * 8
            let physical = i < 8 ? platform.wrapperBase + UInt64(i * page) : platform.cpuBase + UInt64((i - 8) * page)
            let leaf = physical | Self.deviceFlags
            guard change.offset == offset, change.before == Self.emptyLeaf, change.after == leaf,
                  change.gl1Before == .none, change.el1Before == .none,
                  change.gl1After == .rw, change.el1After == .rw else { throw failure }
            expected.putLE(leaf, at: offset)
            // TG1=16 KiB, device AttrIndx 1, AF and nG, EL1 RW, EL0
            // inaccessible and both execute-never bits set.
            let projection = physical | 0x0060_0000_0000_0C07
            el1.putLE(projection, at: offset)
            gl1.putLE(projection, at: offset)
        }
        guard expected == guestTables, el1 == el1Shadow, gl1 == gl1Shadow else { throw failure }
    }
}
