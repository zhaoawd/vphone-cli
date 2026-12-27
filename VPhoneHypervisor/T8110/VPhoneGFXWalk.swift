import Foundation

/// Read-only reconstruction of the high address at the isolated GFX exit.
/// This handles the observed 39-bit VA, 36-bit IPA and 16 KiB TTBR1 pages.
/// Block descriptors and tables outside the firmware reservation are rejected.
/// Results never grant permissions and never supply translations to a vCPU.
struct VPhoneGFXWalk: Encodable {
    struct Step: Encodable {
        let entry: String
        let descriptor: String
    }

    let path: [Step]
    let ipa: String
    let physical, leaf, leafAddress: UInt64
    let plainTables: Bool
    private enum CodingKeys: CodingKey { case path, ipa }

    init(address: UInt64, control: UInt64, root: UInt64, base: UInt64, tables: Data) throws {
        var steps = [Step]()
        func hex(_ x: UInt64) -> String { "0x" + String(x, radix: 16) }
        let result = try Self.resolve(address: address, control: control, root: root, base: base, tables: tables) {
            steps.append(Step(entry: hex($0), descriptor: hex($1)))
        }
        path = steps
        leaf = result.leaf
        leafAddress = result.leafAddress
        plainTables = result.plainTables
        physical = result.physical
        ipa = hex(physical)
    }

    struct Translation {
        let physical, leaf, leafAddress: UInt64
        let plainTables: Bool
    }

    /// Use the same bounds and cycle checks for reported paths and for
    /// repeated lookups that need no strings or path array.
    static func resolve(address: UInt64, control: UInt64, root: UInt64, base: UInt64, tables: Data,
                        visit: (UInt64, UInt64) -> Void = { _, _ in }) throws -> Translation {
        let failure = VPhoneT8110Error("Unsupported GFX translation table or address")
        let page = UInt64(VPhoneDeviceRAM.pageSize)
        let limit: UInt64 = 1 << 36
        guard page == 1 << 14, control >> 32 == 1, (control >> 30) & 3 == 1,
              control & (1 << 23) == 0, (control >> 16) & 63 == 25, address | ((1 << 39) - 1) == .max,
              base < limit, base.isMultiple(of: page), root == base,
              tables.count == 8 * Int(page), UInt64(tables.count) <= limit - base else { throw failure }
        var next = root
        var visited: UInt8 = 0
        var descriptor: UInt64 = 0
        var entry: UInt64 = 0
        var plain = true
        for level in 0 ..< 3 {
            guard next >= base, next - base <= UInt64(tables.count) - page else { throw failure }
            let bit = UInt8(1) << ((next - base) / page)
            guard visited & bit == 0 else { throw failure }
            visited |= bit
            let shift = 36 - level * 11
            let index = (address >> shift) & (shift == 36 ? 7 : 2047)
            entry = next + index * 8
            descriptor = tables.u64(Int(entry - base))
            guard descriptor & 3 == 3 else { throw failure }
            visit(entry, descriptor)
            next = descriptor & 0x0000_FFFF_FFFF_C000
            guard next < limit else { throw failure }
            if shift != 14, descriptor != next | 0x403 { plain = false }
        }
        return Translation(physical: next | (address & (page - 1)), leaf: descriptor,
                           leafAddress: entry, plainTables: plain)
    }
}

/// Record only the observed GFX setup writes. No guarded execution,
/// change to SPRR, host register write or table modification is modeled.
struct VPhoneGFXVectorSetup: Encodable {
    struct Target: Encodable {
        let address: String
        let walk: VPhoneGFXWalk
    }

    private(set) var control: UInt64?
    private(set) var entry, vectors: Target?
    var complete: Bool { control == 9 }

    mutating func write(_ register: VPhoneARM64SysRegister, value: UInt64, config: UInt64,
                        virtual: UInt64, physical: UInt64, text: Int,
                        walk: (UInt64) throws -> VPhoneGFXWalk) rethrows -> Bool {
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
