/// D16AP uart0 console subset. The host consumes TX immediately. RX uses
/// a FIFO and a latched threshold interrupt. There is no DMA or baud clock.
struct VPhoneSamsungUART {
    private static let rxEnable: UInt32 = 1 << 12
    private static let rxStatus: UInt32 = 1 << 4
    private var configuration: [UInt64: UInt32] = [:]
    private var input: [UInt8] = []
    private var latched: UInt32 = 0
    private(set) var transmitted: [UInt8] = []

    var pending: Bool {
        let control = configuration[4, default: 0]
        return (control & Self.rxEnable != 0 && latched & Self.rxStatus != 0)
            || (control & (1 << 13) != 0 && latched & (1 << 5) != 0)
    }

    mutating func receive(_ byte: UInt8) throws {
        guard input.count < 16 else { throw VPhoneT8110Error("UART receive FIFO full") }
        input.append(byte)
        latched |= Self.rxStatus
    }

    mutating func read(_ offset: UInt64) throws -> UInt32 {
        switch offset {
        case 0, 4, 8, 12, 0x28, 0x2C: return configuration[offset, default: 0]
        case 0x10: return latched | (input.isEmpty ? 6 : 7)
        case 0x14, 0x1C: return 0
        case 0x18: return input.count == 16 ? 1 << 8 : UInt32(input.count)
        case 0x24: return input.isEmpty ? 0 : UInt32(input.removeFirst())
        default: throw VPhoneT8110Error("Unsupported UART read at \(String(offset, radix: 16))")
        }
    }

    mutating func write(_ offset: UInt64, _ value: UInt32) throws {
        switch offset {
        case 0, 4, 12, 0x28, 0x2C: configuration[offset] = value
        case 8:
            if value & 2 != 0 { input.removeAll(); latched &= ~Self.rxStatus }
            configuration[offset] = value & ~6
        case 0x10:
            latched &= ~value
            if !input.isEmpty { latched |= Self.rxStatus }
        case 0x20:
            guard transmitted.count < 1 << 20 else { throw VPhoneT8110Error("UART capture limit reached") }
            transmitted.append(UInt8(truncatingIfNeeded: value))
            latched |= 1 << 5
        default: throw VPhoneT8110Error("Unsupported UART write at \(String(offset, radix: 16))")
        }
    }
}
