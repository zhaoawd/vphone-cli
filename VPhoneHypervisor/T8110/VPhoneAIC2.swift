/// Single die, one running CPU. AIC2 bank layout follows the public Linux
/// description. Count, capacity and event page are bring-up parameters,
/// since the D16AP tree supplies only the enclosing MMIO region.
struct VPhoneAIC2 {
    static let lineCount = 896
    static let capacity = 1024
    static let event: UInt64 = 0x4000
    private static let slots = capacity / 32
    private static let bankBytes = UInt64(slots * 4)
    private static let configuration: UInt64 = 0x2000
    static let softwareSet = configuration + UInt64(capacity * 4)
    static let softwareClear = softwareSet + bankBytes
    static let maskSet = softwareClear + bankBytes
    static let maskClear = maskSet + bankBytes
    static let hardwareState = maskClear + bankBytes

    private var control: UInt32 = 0
    private var routes = [UInt32](repeating: 0, count: capacity)
    private var lines = [UInt32](repeating: 0, count: slots)
    private var software = [UInt32](repeating: 0, count: slots)
    private var masked = [UInt32](repeating: .max, count: slots)

    private var asserted: Int? {
        guard control & 1 != 0 else { return nil }
        for index in 0 ..< Self.lineCount / 32 {
            let deliverable = (lines[index] | software[index]) & ~masked[index]
            if deliverable != 0 { return index * 32 + deliverable.trailingZeroBitCount }
        }
        return nil
    }

    var pending: Bool { asserted != nil }

    mutating func setLine(_ irq: UInt32, high: Bool) throws {
        guard irq < Self.lineCount else { throw VPhoneT8110Error("Invalid AIC interrupt \(irq)") }
        let index = Int(irq / 32)
        let bit: UInt32 = 1 << (irq % 32)
        if high { lines[index] |= bit } else { lines[index] &= ~bit }
    }

    mutating func read(_ offset: UInt64) throws -> UInt32 {
        guard offset % 4 == 0 else { throw VPhoneT8110Error("Unaligned AIC read") }
        switch offset {
        case 0: return 2
        case 4: return UInt32(Self.lineCount)
        case 8, 0x10: return 0
        case 12: return UInt32(Self.capacity) | (1 << 24)
        case 0x14: return control
        case Self.configuration ..< Self.softwareSet:
            return routes[Int((offset - Self.configuration) / 4)]
        case Self.softwareSet ..< Self.maskSet:
            return software[Int(offset % Self.bankBytes / 4)]
        case Self.maskSet ..< Self.hardwareState:
            return masked[Int(offset % Self.bankBytes / 4)]
        case Self.hardwareState ..< Self.hardwareState + Self.bankBytes:
            return lines[Int(offset % Self.bankBytes / 4)]
        case Self.event:
            guard let irq = asserted else { return 0 }
            masked[irq / 32] |= 1 << (irq % 32)
            return 0x1_0000 | UInt32(irq)
        default: throw VPhoneT8110Error("Unsupported AIC read at \(String(offset, radix: 16))")
        }
    }

    mutating func write(_ offset: UInt64, _ value: UInt32) throws {
        guard offset % 4 == 0 else { throw VPhoneT8110Error("Unaligned AIC write") }
        let slot = Int(offset % Self.bankBytes / 4)
        switch offset {
        case 0x10:
            if value & 1 != 0 {
                let active = lines
                self = VPhoneAIC2()
                lines = active
            }
        case 0x14: control = value
        case Self.configuration ..< Self.softwareSet:
            routes[Int((offset - Self.configuration) / 4)] = value
        case Self.softwareSet ..< Self.softwareClear: software[slot] |= value
        case Self.softwareClear ..< Self.maskSet: software[slot] &= ~value
        case Self.maskSet ..< Self.maskClear: masked[slot] |= value
        case Self.maskClear ..< Self.hardwareState: masked[slot] &= ~value
        default: throw VPhoneT8110Error("Unsupported AIC write at \(String(offset, radix: 16))")
        }
    }
}
