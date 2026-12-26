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
        case (7, 0, 0x45004, nil) where step != nil: value = 0
        default: return nil
        }
        log.append(.init(window: window, offset: offset, write: write != nil, value: value))
        return value
    }
}
