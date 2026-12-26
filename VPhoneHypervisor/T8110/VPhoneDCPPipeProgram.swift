/// Window 1 programming after the ADS version check. The original
/// tunables stay intact for comparison with the saved pipe state.
struct VPhoneDCPPipeProgram: Encodable {
    enum Mode: String, Encodable { case restore, tables, held, clear }
    enum Timing: String, Encodable { case setup, zero, eight }
    private enum CodingKeys: CodingKey { case mode, timing, started, restored, writes, runs, resetRequested }
    let mode: Mode
    let timing: Timing?
    private(set) var started = false
    private(set) var restored = 0
    private(set) var writes = 0
    private(set) var runs = [VPhoneDCPTunables.Run]()
    private(set) var resetRequested = false
    private(set) var resetObserved = false
    private(set) var displayMask: UInt32?
    private var saved = [UInt64: UInt32]()
    private var values = [UInt64: UInt32]()

    init(_ mode: Mode, timing: Timing?) {
        self.mode = mode
        self.timing = timing
    }

    func timingRead(_ offset: UInt64) -> UInt32? {
        guard resetObserved, let timing, timing != .setup else { return nil }
        switch offset {
        case 0x460E4: return timing == .eight ? 8 << 28 : 0
        case 0x46378, 0x4637C: return 0
        default: return nil
        }
    }

    mutating func captureStore(_ offset: UInt64, value: UInt32) {
        if (0x48200 ... 0x4827C).contains(offset) { values[offset] = value }
    }

    mutating func captureRead(_ offset: UInt64, value: UInt32) {
        if offset == 0x184030, resetRequested, value == 0 { resetObserved = true }
        guard !started else { return }
        if offset == 0x46030 {
            started = true
        } else if (0x46088 ... 0x46380).contains(offset) {
            saved[offset] = value
        }
    }

    func read(_ offset: UInt64) -> UInt32? {
        // The firmware extracts bits 8...11. No preceding write supplied them.
        if offset == 0x46030 && !started && saved.count == 56 { return 0 }
        guard started, restored == 56, mode != .restore else { return nil }
        if offset == 0x184030, resetRequested {
            switch mode {
            case .held: return 1
            case .clear: return 0
            default: return nil
            }
        }
        switch offset {
        case 0x48020, 0x4815C ... 0x48164, 0x48170, 0x48804: return 0
        default: return values[offset]
        }
    }

    // The first writes echo the 56 fields from the preceding snapshot.
    // Later transfers include two consecutive uploads to the same table.
    private func accepts(_ offset: UInt64, value: UInt32) -> Bool {
        if restored < 56 { return saved[offset] == value }
        guard mode != .restore else { return false }
        switch offset {
        case 0x48154, 0x48928, 0x120000, 0x184030: return value == 1
        case 0x48024: return value == 0x2000_0000
        case 0x48050, 0x48148 ... 0x48150, 0x180018 ... 0x18001C,
             0xACD00 ... 0xACD04, 0xACD0C, 0xACD1C ... 0xACD20, 0xACD28, 0xACD38,
             0xACD44 ... 0xACD48, 0xACD50, 0xACD60 ... 0xACD64, 0xACD7C,
             0x180004, 0x180044, 0x180050: return value == 0
        case 0xACD6C: return value == 0x1FF
        case 0x180000: return value == 0x10000
        case 0x180024: return value == 4
        case 0x180048: return value == 0x1F_FFFF
        case 0x18004C: return value == 0x10_0000
        case 0x70000 ... 0x72408, 0x111000 ... 0x114608, 0xAC008, 0xAC014 ... 0xAC01C,
             0xAC108 ... 0xAC13C, 0xACD18, 0xACD34, 0xACD3C ... 0xACD40, 0xACD5C, 0xACD78,
             0xACF54 ... 0xACF58: return true
        default: break
        }
        guard mode == .clear, resetObserved else { return false }
        if let timing {
            switch offset {
            case 0x97F8C, 0xFFF8C, 0x121F8C: return value == 1
            case 0x187F8C where value == 0x200: return true
            case 0x45864: return value == 0xC010_0C08
            case 0x461D0: return timing != .setup && value == (timing == .eight ? 0x202 : 0x303)
            default: break
            }
        }
        return switch offset {
        case 0x187F88, 0x18411C: value == .max
        case 0x187F8C, 0x184120, 0x184108: value == 0
        case 0x184104: value == 0x801
        case 0x184018: value == 0x2000_0000
        case 0x184038: value == 9
        case 0x184010: value == 0x7C6
        case 0x184020, 0x184024: value == 0x1000
        default: false
        }
    }

    mutating func store(_ offset: UInt64, value: UInt32, logIndex: Int, accessIndex: Int) -> VPhoneDCPPipe.Pending.Reason? {
        guard started, accepts(offset, value: value) else { return .unsupported }
        guard writes < 16384, VPhoneDCPTunables.append(offset, value: value, logIndex: logIndex,
                                                       accessIndex: accessIndex, source: nil, to: &runs)
        else { return .programFull }
        if saved.removeValue(forKey: offset) != nil { restored += 1 }
        if offset == 0x184030 {
            resetRequested = true
            resetObserved = false
        }
        if offset == 0x48024 || offset == 0x48050 { values[offset] = value }
        if offset == 0x45864 { displayMask = value }
        writes += 1
        return nil
    }
}
