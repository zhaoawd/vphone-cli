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
    enum OffTail: Equatable {
        case dsi, mode, masks, bankZero, bankIdle, bankEcho, bankPrior, bankControl, bankWrites, m3Zero, m3Echo
        case m3Cycle, poll(Int)

        var readsM3: Bool { self == .m3Zero || self == .m3Echo || self == .m3Cycle }
        var writesM3: Bool { self == .bankWrites || readsM3 }
        var acceptsControl: Bool { self == .bankControl || writesM3 }
        var usesPrior: Bool { self == .bankPrior || acceptsControl }
        var readsBankWord: Bool { self == .bankIdle || self == .bankEcho || usesPrior }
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
    private static let offStatusCount = 10 + offControls.count
    private static let offMasks: [UInt64] = [0x97F8C, 0x187F8C, 0xFFF8C, 0x121F8C, 0x45864]
    var offStatusRead: Bool { offStep == .status && log.count >= Self.offStatusCount }
    private static let offBankCount = offStatusCount + 2 + offMasks.count + 6
    private static let offWrites: [(offset: UInt64, value: UInt32)] = [
        (0x184010, 0), (0x184014, 0), (0x1D4008, 2), (0x1D4048, 0),
    ]
    private static let m3Offsets: [UInt64] = [0x1D405C, 0x1D4050]
    private static let firstOffWrite = offBankCount + 1
    var offBankRead: Bool { offStatusRead && log.count == Self.offBankCount }
    var completedM3: Bool {
        offStatusRead && log.count == Self.firstOffWrite + Self.offWrites.count + 3 * Self.m3Offsets.count &&
            log.last?.offset == Self.m3Offsets.last && log.last?.write == true && log.last?.value == 0x2_0000
    }

    // The two same-offset reads in window 0 are diagnostic inputs.
    // Each requires the matching store in window 1 immediately before it.
    private func afterControl(_ window: Int, _ offset: UInt64, _ write: UInt32?, tail: OffTail) -> UInt32? {
        let index = log.count - Self.firstOffWrite
        if Self.offWrites.indices.contains(index) {
            let expected = Self.offWrites[index]
            guard window == 1, offset == expected.offset, write == expected.value else { return nil }
            return expected.value
        }
        let step = index - Self.offWrites.count
        guard step >= 0, Self.m3Offsets.indices.contains(step / 3),
              Self.m3Offsets[step / 3] == offset, step < 2 || tail == .m3Cycle else { return nil }
        switch (step % 3, window, write) {
        case (0, 1, 0x2_0001): return 0x2_0001
        case (1, 0, nil) where tail.readsM3:
            guard let last = log.last, last.window == 1, last.write, last.offset == offset else { return nil }
            return tail == .m3Zero ? 0 : last.value
        case (2, 1, 0x2_0000) where log.last?.value == 0x2_0001: return 0x2_0000
        default: return nil
        }
    }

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

    mutating func access(_ window: Int, _ offset: UInt64, _ write: UInt32?, afterDSI tail: OffTail? = nil,
                         stored: UInt32? = nil, prior: UInt32? = nil) -> UInt32? {
        guard !pending, input != .unanswered else { return nil }
        let value: UInt32
        if offStatusRead {
            guard let tail, tail != .dsi else { return nil }
            if case .poll(let ticks) = tail {
                guard ticks > 0, log.count - Self.offBankCount == ticks - 1, window == 1,
                      offset == 0x48930, write == nil, log.last?.offset == offset,
                      log.last?.write == false, log.last?.value == 0 else { return nil }
                log.append(.init(window: window, offset: offset, write: false, value: 0))
                return 0
            }
            let index = log.count - Self.offStatusCount
            switch (index, window, offset, write) {
            case (0, 0, 0x489B8, nil), (1, 0, 0x4803C, nil):
                value = 0
            case (_, 1, _, 0) where tail != .mode && Self.offMasks.indices.contains(index - 2):
                guard offset == Self.offMasks[index - 2] else { return nil }
                value = 0
            case _ where tail.writesM3 && log.count >= Self.firstOffWrite:
                guard let word = afterControl(window, offset, write, tail: tail) else { return nil }
                value = word
            case (_, 1, _, _) where tail == .bankZero || tail.readsBankWord:
                let step = index - 2 - Self.offMasks.count
                switch (step, offset, write) {
                case (0, 0x45004, nil), (2, 0x4803C, nil), (3, 0x45004, nil): value = 0
                case (1, 0x489B8, nil):
                    guard let stored else { return nil }
                    value = stored
                case (4, 0x4892C, 0x40) where tail.readsBankWord: value = 0x40
                case (5, 0x48930, nil) where tail == .bankIdle: value = 0
                // Diagnostic inputs from observed +0x4892c writes.
                // Neither is a measured +0x48930 hardware value.
                case (5, 0x48930, nil) where tail == .bankEcho:
                    guard let last = log.last, last.write, last.window == 1, last.offset == 0x4892C else { return nil }
                    value = last.value
                case (5, 0x48930, nil) where tail.usesPrior:
                    guard let prior, prior == 0x51 else { return nil }
                    value = prior
                case (6, 0x48024, 0x2000_8000) where tail.acceptsControl && log.last?.value == 0x51:
                    value = 0x2000_8000
                default: return nil
                }
            default: return nil
            }
        } else {
            guard tail == nil else { return nil }
            guard let initial = beforeDSI(window, offset, write) else { return nil }
            value = initial
        }
        log.append(.init(window: window, offset: offset, write: write != nil, value: value))
        return value
    }

    private func beforeDSI(_ window: Int, _ offset: UInt64, _ write: UInt32?) -> UInt32? {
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
        return value
    }
}
