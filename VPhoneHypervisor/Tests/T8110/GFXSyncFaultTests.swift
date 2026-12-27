import Foundation

func testGFXSyncFault() throws {
    let high: UInt64 = 0xFFFF_FF80_0000_0000
    var text = Data(count: 12)
    text.putLE(UInt32(0xF940_0408), at: 0) // LDR X8, [X0, #8]
    text.putLE(UInt32(0xB940_2009), at: 4) // LDR W9, [X0, #32]
    text.putLE(UInt32(0xB940_410A), at: 8) // LDR W10, [X8, #64]
    let tcr: UInt64 = 0x1_4019_8080
    let object = high + 0xEF2C8
    var lookups = [UInt64]()
    func observe(bytes: Data? = nil, pc: UInt64? = nil, esr: UInt64 = 0x9600_0004,
                 far: UInt64 = 0x40, spsr: UInt64 = 4, control: UInt64? = nil, ttbr0: UInt64 = 0,
                 x8: UInt64 = 0, x0: UInt64? = nil, slot: UInt64? = 0) throws -> VPhoneGFXSyncFault? {
        try VPhoneGFXSyncFault(elr: pc ?? high + 8, esr: esr, far: far, spsr: spsr,
                               tcr: control ?? tcr, ttbr0: ttbr0, virtual: high, text: bytes ?? text,
                               parameters: [], register: { index in
            switch index {
            case 0: x0 ?? object
            case 8: x8
            case 30: high + 4
            default: throw TestFailure("Unexpected GFX register")
            }
        }, readWord64: { address in lookups.append(address); return slot })
    }
    let report = try observe(ttbr0: 1 << 48)
    try check(report?.access.word == "0xb940410a" && report?.access.width == 4)
    try check(report?.access.baseRegister == 8 && report?.access.targetRegister == 10)
    try check(report?.access.baseValue == "0x0" && report?.access.offset == 64)
    try check(report?.access.computedAddress == "0x40" && report?.linkOffset == 4)
    try check(report?.baseLoad?.objectRegister == 0 && report?.baseLoad?.sourceOffset == 0)
    try check(report?.baseLoad?.fieldOffset == 8 && report?.baseLoad?.matchesBase == true)
    try check(lookups == [object + 8])
    try check(try observe(slot: 1)?.baseLoad?.matchesBase == false)
    try check(try observe(slot: nil)?.baseLoad == nil)
    lookups.removeAll()
    for pc in [0, high - 4, high + 2, high + 12, .max] {
        try check(try observe(pc: pc) == nil)
    }
    for esr: UInt64 in [0x9600_0044, 0x9600_000F, 0x9600_0005, 0x9600_0404, 0x9200_0004, 0x200_0000] {
        try check(try observe(esr: esr) == nil)
    }
    for state: UInt64 in [0, 5, 0x14] { try check(try observe(spsr: state) == nil) }
    for bit in [7, 23, 32] { try check(try observe(control: tcr ^ (1 << bit)) == nil) }
    try check(try observe(ttbr0: 0x4000) == nil)
    try check(try observe(bytes: text.dropLast()) == nil)
    try check(try observe(far: 0x44) == nil)
    try check(try observe(x8: 0x100) == nil)
    try check(try observe(far: 32, x8: UInt64.max - 31) == nil)
    for word: UInt32 in [0xB900_410A, 0xF940_410A, 0xB940_43EA, 0x3940_410A] {
        var changed = text
        changed.putLE(word, at: 8)
        try check(try observe(bytes: changed) == nil)
    }
    // A matching data abort alone does not identify the object slot.
    for (index, word): (Int, UInt32) in [(0, 0xF940_0508), (4, 0xB940_2000), (4, 0xB940_2008),
                                         (4, 0xF940_0820), (4, 0xD65F_03C0)] {
        var changed = text
        changed.putLE(word, at: index)
        let ambiguous = try observe(bytes: changed)
        try check(ambiguous != nil && ambiguous?.baseLoad == nil)
    }
    try check(try observe(x0: UInt64.max - 7)?.baseLoad == nil)
    try check(try observe(x0: object + 1)?.baseLoad == nil)
    try check(lookups.isEmpty)

    var packed = Data([1, 2])
    for (tag, size) in [("CpAd", 8), ("WrAd", 8), ("IOBA", 8), ("IOSZ", 4)] {
        packed.append(contentsOf: tag.utf8.reversed())
        packed.append(contentsOf: [UInt8(size), 0, 0, 0])
        packed.append(Data(count: size))
    }
    packed.putLE(UInt64(0x2_0640_0000), at: 26)
    packed.putLE(UInt32(0x10000), at: 58)
    let section = VPhoneASCPreload.Section(offset: 1, size: packed.count - 2)
    let fields = try VPhoneGFXSyncFault.parameters(in: packed.dropFirst(), section: section)
    try check(fields.map(\.offset) == [9, 25, 41, 57])
    try check(fields.map(\.value) == [0, 0x2_0640_0000, 0, 0x10000])
    for (start, size) in [(-1, 60), (0, -1), (2, 48), (3, 60), (Int.max, 1), (2, Int.max)] {
        try rejects { _ = try VPhoneGFXSyncFault.parameters(in: packed, section: .init(offset: start, size: size)) }
    }
    let parameters = try VPhoneRTKitParameters(packed.dropFirst(2))
    try rejects { _ = try parameters.uint32Offset("WrAd") }
    try rejects { _ = try parameters.uint32Offset("NONE") }
}
