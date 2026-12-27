/// One local ASC event after the first successful SWAP_END. Status is a
/// diagnostic input. The adjacent window 1 write only selects candidate bits.
struct VPhoneDCPDisplayIRQ: Encodable {
    enum Input: String, CaseIterable, Encodable {
        case unanswered, zero, bit3, bit10, bit11, bit20, bit30, bit31

        var bits: UInt32 {
            switch self {
            case .unanswered, .zero: 0
            case .bit3: 1 << 3
            case .bit10: 1 << 10
            case .bit11: 1 << 11
            case .bit20: 1 << 20
            case .bit30: 1 << 30
            case .bit31: 1 << 31
            }
        }
    }

    enum Step: String, Encodable {
        case dsi, request, plane, tables, returned, reply
        var programsPlane: Bool { self != .dsi && self != .request }
        var tablesMode: VPhoneDCPSwapTables.Mode? {
            switch self {
            case .tables: .secondWrites
            case .returned, .reply: .second
            default: nil
            }
        }
    }
    enum OffStep: String, CaseIterable, Encodable {
        case zero, bit10, read, controls, status
        var recordsControls: Bool { self == .controls || self == .status }
    }
    // Power-off writes are distinct from the preceding swap tables.
    // Record only the observed, ordered window 0 pairs.
    private static let offControls: [(offset: UInt64, value: UInt32)] = [
        (0x50004, 0x40000), (0x51004, 0x40000), (0x58004, 0x40000), (0x59004, 0x40000),
        (0x60008, 0), (0x6000C, 0), (0x60010, 0), (0x60004, 0),
        (0x60014, 0x3FFF_FC00), (0x60018, 0x3FFF_FC01),
        (0xA0004, 0), (0x110004, 8), (0x90004, 0), (0x90008, 0),
        (0xF4004, 0), (0x120004, 0), (0x4615C, 0), (0x4602C, 0),
    ]
    private(set) var offStep: OffStep?
    let input: Input
    let step: Step?
    let mask: UInt32
    private(set) var pending = true
    private(set) var log = [VPhoneDCPPipe.Access]()

    var commandReady: Bool { log.count == 8 && step != nil && step != .dsi }

    init?(_ input: Input, mask: UInt32?, step: Step? = nil) {
        guard let mask, mask != 0, input.bits & mask == input.bits, step == nil || input == .bit10 else { return nil }
        self.input = input
        self.step = step
        self.mask = mask
    }

    init?(powerOff: OffStep, mask: UInt32?) {
        self.init(powerOff == .zero ? .zero : .bit10, mask: mask)
        offStep = powerOff
    }

    mutating func claim(_ event: UInt32) -> Bool {
        guard pending, event == VPhoneASCIOP.InboxLine.display.rawValue else { return false }
        pending = false
        return true
    }

    mutating func access(_ window: Int, _ offset: UInt64, _ write: UInt32?) -> UInt32? {
        guard !pending, input != .unanswered else { return nil }
        let value: UInt32
        switch (log.count, window, offset, write) {
        case (0, 0, 0x45860, nil): value = input.bits
        case (1, 0, 0x45870, nil), (2, 0, 0x97F88, nil), (3, 0, 0xFFF88, nil), (4, 0, 0x121F88, nil):
            value = 0
        case (5, 1, 0x45860, input.bits) where input.bits != 0: value = input.bits
        case (6, 0, 0x46384, nil): value = 0
        case (7, 0, 0x45004, nil) where step != nil || offStep != nil: value = 0
        case (8, 0, 0x45004, nil) where offStep == .read || offStep?.recordsControls == true: value = 0
        case (let index, 0, _, let word?) where offStep?.recordsControls == true && Self.offControls.indices.contains(index - 9):
            let expected = Self.offControls[index - 9]
            guard offset == expected.offset, word == expected.value else { return nil }
            value = word
        case (let index, 0, 0x45004, nil) where offStep == .status && index == 9 + Self.offControls.count:
            value = 0
        default: return nil
        }
        log.append(.init(window: window, offset: offset, write: write != nil, value: value))
        return value
    }
}
