import Foundation

/// Read-only evidence at the caller's EL1 vector after the isolated
/// command 1. This profile makes no assignment of FAR to a device.
struct VPhoneGFXSyncFault: Encodable {
    struct Access: Encodable {
        let word: String
        let width, baseRegister, targetRegister: Int
        let baseValue: String
        let offset: UInt64
        let computedAddress: String
    }

    struct BaseLoad: Encodable {
        let sourceOffset, objectRegister: Int
        let objectAddress: String
        let fieldOffset: UInt64
        let loadedValue: String
        let matchesBase: Bool
    }

    struct Parameter: Encodable {
        let tag: String
        let offset, width: Int
        let value: UInt64
    }

    let faultPCOffset: Int
    let linkOffset: Int?
    let epd0: Bool
    let ttbr0Base: String
    let access: Access
    let baseLoad: BaseLoad?
    let platformParameters: [Parameter]

    static func parameters(in preload: Data, section: VPhoneASCPreload.Section) throws -> [Parameter] {
        guard section.offset >= 0, section.size > 0, section.offset <= preload.count,
              section.size <= preload.count - section.offset else {
            throw VPhoneT8110Error("Invalid GFX parameter section")
        }
        let start = preload.startIndex + section.offset
        let args = try VPhoneRTKitParameters(preload[start ..< start + section.size])
        var fields = try ["CpAd", "WrAd", "IOBA"].map { tag in
            try Parameter(tag: tag, offset: section.offset + args.wordOffset(tag), width: 8, value: args.word(tag))
        }
        fields.append(try Parameter(tag: "IOSZ", offset: section.offset + args.uint32Offset("IOSZ"),
                                    width: 4, value: UInt64(args.uint32("IOSZ"))))
        return fields
    }

    /// A same-EL level-zero translation fault on a scalar LDR Wt.
    /// Invalid FAR, different transfer direction or a different caller
    /// state leaves the original terminal observation unclassified.
    init?(elr: UInt64, esr: UInt64, far: UInt64, spsr: UInt64, tcr: UInt64, ttbr0: UInt64,
          virtual: UInt64, text: Data, parameters: [Parameter],
          register: (UInt32) throws -> UInt64, readWord64: (UInt64) throws -> UInt64?) rethrows {
        func hex(_ v: UInt64) -> String { "0x" + String(v, radix: 16) }
        func offset(_ pc: UInt64) -> Int? {
            guard text.count >= 4, pc >= virtual, pc.isMultiple(of: 4),
                  pc - virtual <= UInt64(text.count - 4) else { return nil }
            return Int(pc - virtual)
        }
        let base = ttbr0 & 0x0000_FFFF_FFFF_FFFF
        guard spsr & 0x1F == 4, esr == 0x9600_0004, far == 0x40,
              tcr == 0x1_4019_8080, base == 0, let pc = offset(elr) else { return nil }
        let word = text.u32(pc)
        let rn = (word >> 5) & 31, rt = word & 31
        let delta = UInt64((word >> 10) & 0xFFF) << 2
        guard word & 0xFFC0_0000 == 0xB940_0000, rn != 31 else { return nil }
        let address = try register(rn)
        guard address == 0, address + delta == far else { return nil }
        faultPCOffset = pc
        linkOffset = try offset(register(30))
        epd0 = tcr & (1 << 7) != 0
        ttbr0Base = hex(base)
        access = Access(word: hex(UInt64(word)), width: 4, baseRegister: Int(rn), targetRegister: Int(rt),
                        baseValue: hex(address), offset: delta, computedAddress: hex(address + delta))
        platformParameters = parameters

        // Check the two immediately preceding instructions. A matching
        // current slot is corroborating evidence, not a trace of the load.
        guard pc >= 8 else { baseLoad = nil; return }
        let source = text.u32(pc - 8), middle = text.u32(pc - 4)
        let obj = (source >> 5) & 31, other = middle & 31
        guard source & 0xFFC0_0000 == 0xF940_0000, source & 31 == rn, obj != 31, obj != rn,
              middle & 0xFFC0_0000 == 0xB940_0000, other != obj, other != rn else {
            baseLoad = nil
            return
        }
        let object = try register(obj), field = UInt64((source >> 10) & 0xFFF) << 3
        let (slot, overflow) = object.addingReportingOverflow(field)
        guard !overflow, slot.isMultiple(of: 8), let value = try readWord64(slot) else {
            baseLoad = nil
            return
        }
        baseLoad = BaseLoad(sourceOffset: pc - 8, objectRegister: Int(obj), objectAddress: hex(object),
                            fieldOffset: field, loadedValue: hex(value), matchesBase: value == address)
    }
}
