/// MMIO for STR Wt, [Xn], #4 when the stage-2 abort lacks an
/// instruction syndrome. The caller commits both writes only after
/// the display port accepts the store.
struct VPhoneARM64PostIndex {
    let base, data: UInt32

    init?(word: UInt32, syndrome: UInt64) {
        guard syndrome == 0x9200_0046, word >> 24 == 0xB8, word >> 21 & 7 == 0,
              word >> 12 & 0x1FF == 4, word >> 10 & 3 == 1 else { return nil }
        base = word >> 5 & 31
        data = word & 31
        guard base != 31, data != 31, base != data else { return nil }
    }

    func writeback(base: UInt64, far: UInt64) -> UInt64? {
        guard base == far, base.isMultiple(of: 4), base <= UInt64.max - 4 else { return nil }
        return base + 4
    }
}

/// Bounded observation of the D16AP programming sequence after the
/// plane registers. No backing memory, display events or implicit reads.
struct VPhoneDCPSwapTables: Encodable {
    enum Mode: String, Encodable {
        case tables, ltm, firstZero, bothZero, secondWrites, second, repeated
        case wakeWrites, wakeFirst, wake, wakeSecondWrites, wakeSecond
        var firstAfterWake: Bool { self == .wakeWrites || self == .wakeFirst || self == .wake }
        var secondAfterWake: Bool { self == .wakeSecondWrites || self == .wakeSecond }
    }
    enum Kind: String, Encodable { case write, postIndex, zero }
    struct Run: Encodable {
        let kind: Kind
        let window: Int
        let start: UInt64
        let firstValue: UInt32
        var end: UInt64
        var lastValue: UInt32
    }
    private struct Span {
        let window: Int
        let start, end: UInt64
        let kind: Kind

        init(_ window: Int, _ start: UInt64, _ end: UInt64? = nil, kind: Kind = .write) {
            self.window = window
            self.start = start
            self.end = end ?? start
            self.kind = kind
        }
    }

    // Each span is one consecutive group, in order. Repeated offsets
    // start a new group even when only one register is repeated.
    private static let first = [
        Span(0, 0x57700, 0x57FFC), Span(0, 0x52000, 0x53E08),
        Span(0, 0x501C4, 0x501FC), Span(0, 0x54118, 0x569F4),
        Span(0, 0x50184), Span(0, 0x50200), Span(0, 0x500E0, 0x500EC),
        Span(0, 0x50218, 0x5021C), Span(0, 0x50228), Span(0, 0x50004), Span(0, 0x51004),
        Span(0, 0x58004), Span(0, 0x59004), Span(0, 0x58218), Span(0, 0x63C30),
        Span(0, 0x6001C, 0x63C24), Span(0, 0x60008, 0x60010),
        Span(0, 0x63C28), Span(0, 0x60014, 0x60018), Span(0, 0x60004),
        Span(0, 0x67308), Span(0, 0x64004), Span(0, 0x672F8),
        Span(0, 0x7240C, 0x73C14), Span(0, 0x64048),
        Span(0, 0x110004), Span(0, 0x110124), Span(0, 0x110008, 0x11011C),
        Span(0, 0x11460C, 0x114C08), Span(0, 0x11523C, 0x115838),
        Span(0, 0x114C0C, 0x114C20), Span(0, 0x11583C, 0x115850),
        Span(0, 0x114C24, 0x115220), Span(0, 0x115854, 0x115E50),
        Span(0, 0x115224, 0x115238), Span(0, 0x115E54, 0x115E68),
        Span(0, 0x80000, 0x8002C), Span(0, 0x82000, 0x825B0),
        Span(0, 0x83000, 0x835B0), Span(0, 0x81000, 0x81080),
        Span(0, 0x8000C), Span(1, 0x48024), Span(0, 0xFC014), Span(0, 0xFC010),
        Span(0, 0xFC008, 0xFC00C), Span(0, 0xFC004), Span(0, 0xA0004),
        Span(0, 0xA0004, 0xA0038),
        Span(1, 0xA0200, 0xA41FC, kind: .postIndex),
        Span(0, 0x94004), Span(0, 0x9400C, 0x94108), Span(0, 0x9430C, 0x94314),
        Span(0, 0xA8004), Span(0, 0x180050), Span(0, 0x180004), Span(0, 0x180048, 0x18004C),
        Span(0, 0x180000), Span(0, 0x180044), Span(1, 0x1D4008),
        // LTM M3 IMem and DMem lengths agree with the two syslog records.
        Span(1, 0x1A8000, 0x1B0C54), Span(1, 0x1BC000, 0x1CADE0),
        Span(1, 0x1C1BD8), Span(1, 0x1C1BD4), Span(1, 0x1C1BD0),
        Span(1, 0x1D4048), Span(1, 0x1D4008), Span(0, 0x187C00),
        Span(0, 0x46044), Span(0, 0x46094), Span(0, 0x46134),
        Span(0, 0x88004, kind: .zero), Span(0, 0x88004, 0x882A4),
        Span(0, 0x8A000, 0x8A62C), Span(0, 0x90638), Span(0, 0x90E28),
        Span(0, 0xC258, kind: .zero), Span(1, 0xC258),
        Span(0, 0xF4004), Span(0, 0xF4004, 0xF4038),
        Span(1, 0xF4200, 0xF81FC, kind: .postIndex),
        Span(0, 0xF403C), Span(1, 0x14798), Span(0, 0x4602C),
    ]

    // The post-IRQ swap omits the two post-index LTM ranges. It has
    // new window 0 writes at +0x100004 and a single read at +0xc258.
    private static let planeControls = [
        Span(0, 0x50184), Span(0, 0x500E0, 0x500EC), Span(0, 0x50218, 0x5021C), Span(0, 0x50228),
        Span(0, 0x50004), Span(0, 0x51004), Span(0, 0x58004), Span(0, 0x59004), Span(0, 0x58218),
        Span(0, 0x60014, 0x60018), Span(0, 0x60004),
    ]
    private static let secondOnly = [
        Span(0, 0x100004), Span(0, 0x100808), Span(0, 0x100800),
        Span(0, 0x100008, 0x100018), Span(0, 0x100040, 0x100048), Span(0, 0x10001C, 0x10003C),
        Span(0, 0x100338, 0x100400), Span(0, 0x1002B4, 0x100334), Span(0, 0x1002B0),
    ]
    private static let update = [
        Span(0, 0x180050), Span(0, 0x180004), Span(0, 0x180048, 0x18004C), Span(0, 0x180000),
        Span(0, 0x180044),
    ]
    private static let finish = [
        Span(0, 0xC258, kind: .zero), Span(1, 0xC258), Span(1, 0x14798), Span(0, 0x4602C),
    ]
    private static let second = planeControls + secondOnly + update + [Span(0, 0x184010)] + finish
    private static let wakeSecond = planeControls + update + [Span(0, 0x184010)] + finish
    private static let repeated = planeControls + update + finish

    // D16AP programs most of the cold tables again after SET_MODE.
    // Derive one fixed list, including the changes on both windows.
    // An omitted or additional store still stops at its own offset.
    private static let wake: [Span] = {
        var result = [Span]()
        for span in first {
            switch (span.window, span.start) {
            case (0, 0x63C30), (0, 0x67308): continue
            case (0, 0x7240C): result.append(Span(0, 0x672F4))
            case (0, 0x110004): result += secondOnly.filter { $0.start != 0x100808 }
            case (0, 0x115E54):
                result.append(Span(0, 0x115E54, 0x1161F8))
                continue
            case (1, 0x48024):
                result += [
                    Span(1, 0x488D0, 0x488E0), Span(1, 0x488EC), Span(1, 0x488F8), Span(1, 0x48904),
                    Span(1, 0x488E4), Span(1, 0x488F0), Span(1, 0x488FC), Span(1, 0x48908),
                    Span(1, 0x488E8), Span(1, 0x488F4), Span(1, 0x48900), Span(1, 0x4890C),
                ]
            case (0, 0x46134): result.append(Span(0, 0x4615C))
            default: break
            }
            result.append(span)
        }
        return result
    }()

    let mode: Mode
    private var spans: [Span] {
        switch mode {
        case .secondWrites, .second: Self.second
        case .repeated: Self.repeated
        case .wakeWrites, .wakeFirst, .wake: Self.wake
        case .wakeSecondWrites, .wakeSecond: Self.wakeSecond
        default: Self.first
        }
    }
    private(set) var runs = [Run]()
    private(set) var writes = 0
    private(set) var postIndexed = 0
    private(set) var zeroInputs = 0
    var complete: Bool { runs.count == spans.count && runs.last?.end == spans.last?.end }

    mutating func access(_ window: Int, _ offset: UInt64, _ write: UInt32?, postIndex: Bool = false) -> UInt32? {
        let extend = !runs.isEmpty && runs[runs.count - 1].end < spans[runs.count - 1].end
        let index = extend ? runs.count - 1 : runs.count
        guard index < spans.count else { return nil }
        let span = spans[index]
        guard window == span.window, postIndex == (span.kind == .postIndex),
              offset == (extend ? runs[index].end + 4 : span.start) else { return nil }
        let value: UInt32
        if span.kind == .zero {
            guard write == nil, mode == .bothZero || mode == .second || mode == .repeated ||
                    mode == .wake || mode == .wakeSecond ||
                    ((mode == .firstZero || mode == .wakeFirst) && zeroInputs == 0) else { return nil }
            zeroInputs += 1
            value = 0
        } else {
            guard let write, !postIndex || mode != .tables else { return nil }
            writes += 1
            if postIndex { postIndexed += 1 }
            value = write
        }
        if extend {
            runs[index].end = offset
            runs[index].lastValue = value
        } else {
            runs.append(.init(kind: span.kind, window: window, start: offset, firstValue: value, end: offset, lastValue: value))
        }
        return value
    }
}
