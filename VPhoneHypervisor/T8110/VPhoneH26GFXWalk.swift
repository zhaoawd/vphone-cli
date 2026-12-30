import Foundation

/// Read-only reconstruction of the high address at the isolated GFX exit.
/// This handles the observed 39-bit VA, 36-bit IPA and 16 KiB TTBR1 pages.
/// Block descriptors and tables outside the firmware reservation are rejected.
/// Results never grant permissions and never supply translations to a vCPU.
struct VPhoneH26GFXWalk: Encodable {
    struct Step: Encodable {
        let entry: String
        let descriptor: String
    }

    struct ExternalTable {
        let l1Index: Int
        let base: UInt64
        let tables: Data
    }

    let path: [Step]
    let ipa: String
    let physical, leaf, leafAddress: UInt64
    let plainTables: Bool
    private enum CodingKeys: CodingKey { case path, ipa }

    init(address: UInt64, control: UInt64, root: UInt64, base: UInt64, tables: Data,
         external: ExternalTable? = nil) throws {
        let failure = VPhoneT8110Error("Unsupported GFX translation table or address")
        let page = UInt64(VPhoneDeviceRAM.pageSize)
        let limit: UInt64 = 1 << 36
        guard page == 1 << 14, control >> 32 == 1, (control >> 30) & 3 == 1,
              control & (1 << 23) == 0, (control >> 16) & 63 == 25, address | ((1 << 39) - 1) == .max,
              base < limit, base.isMultiple(of: page), root == base,
              tables.count == 8 * Int(page), UInt64(tables.count) <= limit - base else { throw failure }
        if let external {
            guard (0 ..< 8).contains(external.l1Index), external.base < limit,
                  external.base.isMultiple(of: page), external.tables.count >= 2 * Int(page),
                  external.tables.count.isMultiple(of: Int(page)),
                  UInt64(external.tables.count) <= limit - external.base else { throw failure }
        }
        var activeBase = base
        var activeTables = tables
        var next = root
        var visited = Set<UInt64>()
        var steps = [Step]()
        func hex(_ x: UInt64) -> String { "0x" + String(x, radix: 16) }
        var descriptor: UInt64 = 0
        var entry: UInt64 = 0
        var plain = true
        for shift in [36, 25, 14] {
            guard next >= activeBase, next - activeBase <= UInt64(activeTables.count) - page,
                  visited.insert(next).inserted else { throw failure }
            let index = (address >> shift) & (shift == 36 ? 7 : 2047)
            entry = next + index * 8
            descriptor = activeTables.u64(Int(entry - activeBase))
            guard descriptor & 3 == 3 else { throw failure }
            steps.append(Step(entry: hex(entry), descriptor: hex(descriptor)))
            next = descriptor & 0x0000_FFFF_FFFF_C000
            guard next < limit else { throw failure }
            if shift != 14, descriptor != next | 0x403 { plain = false }
            if shift == 36, let external, Int(index) == external.l1Index, next == external.base {
                activeBase = external.base
                activeTables = external.tables
            }
        }
        path = steps
        leaf = descriptor
        leafAddress = entry
        plainTables = plain
        physical = next | (address & (page - 1))
        ipa = hex(physical)
    }

    /// Allocation-free three-level TTBR1 walk with identical validation to `init`,
    /// used on the hot guarded stage-2 table-store verification path.
    static func resolve(address: UInt64, control: UInt64, root: UInt64, base: UInt64,
                        tables: Data) throws -> (physical: UInt64, leaf: UInt64, plainTables: Bool) {
        let failure = VPhoneT8110Error("Unsupported GFX translation table or address")
        let page = UInt64(VPhoneDeviceRAM.pageSize)
        let limit: UInt64 = 1 << 36
        guard page == 1 << 14, control >> 32 == 1, (control >> 30) & 3 == 1,
              control & (1 << 23) == 0, (control >> 16) & 63 == 25, address | ((1 << 39) - 1) == .max,
              base < limit, base.isMultiple(of: page), root == base,
              tables.count == 8 * Int(page), UInt64(tables.count) <= limit - base else { throw failure }
        let maxOffset = UInt64(tables.count) - page
        let l1Desc = tables.u64(Int(((address >> 36) & 7) * 8))
        guard l1Desc & 3 == 3 else { throw failure }
        let l2Base = l1Desc & 0x0000_FFFF_FFFF_C000
        guard l2Base < limit, l2Base >= base, l2Base - base <= maxOffset, l2Base != root else { throw failure }
        var plain = l1Desc == l2Base | 0x403
        let l2Desc = tables.u64(Int((l2Base - base) + ((address >> 25) & 2047) * 8))
        guard l2Desc & 3 == 3 else { throw failure }
        let l3Base = l2Desc & 0x0000_FFFF_FFFF_C000
        guard l3Base < limit, l3Base >= base, l3Base - base <= maxOffset,
              l3Base != root, l3Base != l2Base else { throw failure }
        if l2Desc != l3Base | 0x403 { plain = false }
        let leaf = tables.u64(Int((l3Base - base) + ((address >> 14) & 2047) * 8))
        guard leaf & 3 == 3 else { throw failure }
        let pagePA = leaf & 0x0000_FFFF_FFFF_C000
        guard pagePA < limit else { throw failure }
        return (physical: pagePA | (address & (page - 1)), leaf: leaf, plainTables: plain)
    }
}

/// Record only the observed GFX setup writes. No guarded execution,
/// change to SPRR, host register write or table modification is modeled.
struct VPhoneH26GFXVectorSetup: Encodable {
    struct Target: Encodable {
        let address: String
        let walk: VPhoneH26GFXWalk
    }

    private(set) var control: UInt64?
    private(set) var entry, vectors: Target?
    var complete: Bool { control == 9 }

    mutating func write(_ register: VPhoneARM64SysRegister, value: UInt64, config: UInt64,
                        virtual: UInt64, physical: UInt64, text: Int,
                        walk: (UInt64) throws -> VPhoneH26GFXWalk) rethrows -> Bool {
        guard config == 0xF3, !register.read, register.op0 == 3, register.op1 == 6,
              register.crn == 15, !complete else { return false }
        switch (register.crm, register.op2) {
        case (1, 2):
            if control == nil {
                guard value == 0x11 else { return false }
            } else {
                guard entry != nil, vectors != nil, value == 9 else { return false }
            }
            control = value
        case (8, 1), (10, 2):
            let isEntry = register.crm == 8
            let size: UInt64 = isEntry ? 4 : 0x800
            guard control == 0x11, vectors == nil, isEntry == (entry == nil),
                  text >= size, value.isMultiple(of: size), value >= virtual,
                  value - virtual <= UInt64(text) - size,
                  physical <= UInt64.max - (value - virtual) else { return false }
            let translation = try walk(value)
            guard translation.physical == physical + (value - virtual) else { return false }
            let target = Target(address: "0x" + String(value, radix: 16), walk: translation)
            if isEntry { entry = target } else { vectors = target }
        default: return false
        }
        return true
    }
}
