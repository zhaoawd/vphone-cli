/// Window 0 stores following each swap PTD notification.
/// Decode the two addresses from DCP writes independently of the
/// AFK descriptor. No display reads or completions are implied.
struct VPhoneDCPPlane: Encodable {
    private static let offsets: [UInt64] = [
        0x50238, 0x50030, 0x51008, 0x50034, 0x50010, 0x5000C, 0x50008,
        0x50060, 0x50054, 0x51018, 0x5100C, 0x500B4, 0x500C0, 0x500CC,
        0x500F4, 0x50124, 0x500F0, 0x50014, 0x50018, 0x5001C, 0x50020, 0x500D8, 0x500DC,
        0x50154, 0x5015C, 0x50164, 0x50174, 0x5017C, 0x5016C,
        0x50158, 0x50160, 0x50168, 0x50178, 0x50180, 0x50170,
    ]

    private(set) var writes = 0
    private(set) var firstAddress, secondAddress: UInt64?
    private(set) var stride, width, height: UInt32?
    private var low: UInt32?
    private let second: Bool
    // The second submission starts at +0x50030. Count actual stores only.
    private var index: Int { writes + (second ? 1 : 0) }
    var complete: Bool { index == Self.offsets.count }

    init(second: Bool = false) { self.second = second }

    mutating func store(_ offset: UInt64, value: UInt32) -> Bool {
        guard !complete, offset == Self.offsets[index] else { return false }
        switch offset {
        case 0x50238: guard value == 4 else { return false }
        case 0x50030, 0x51008: guard value == 0x1000 else { return false }
        case 0x50034: guard value == 0x3210 else { return false }
        case 0x50060, 0x51018: low = value
        case 0x50054, 0x5100C:
            guard let low else { return false }
            let address = UInt64(value) << 32 | UInt64(low)
            if offset == 0x50054 { firstAddress = address } else { secondAddress = address }
            self.low = nil
        case 0x500B4: stride = value
        case 0x500CC: width = value >> 16; height = value & 0xFFFF
        case 0x50124, 0x500DC:
            guard width == value >> 16, height == value & 0xFFFF else { return false }
        case 0x500F0: guard value == 0x101 else { return false }
        case 0x50014 ... 0x50020: guard value == 8 else { return false }
        case 0x5015C ... 0x50170, 0x5017C ... 0x50180: guard value == 0x10_0000 else { return false }
        default: guard value == 0 else { return false }
        }
        writes += 1
        return true
    }
}
