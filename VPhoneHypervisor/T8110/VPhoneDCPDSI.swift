/// Isolated 32-bit MIPI DSI accesses observed after the gP13 exchange.
/// These three pages are outside the AP's declared disp0 windows. Do not
/// map them or dereference the port addresses written by the controller.
struct VPhoneDCPDSI: Encodable {
    enum Mode: String, Encodable { case setup, held, waiting, partial, stop, ports }
    let base: UInt64
    let mode: Mode
    private(set) var log = [VPhoneASCIOP.Access]()
    private(set) var pending: VPhoneASCIOP.Pending?
    private(set) var full = false
    private(set) var commandEmpty: Bool?
    private var values = [UInt64: UInt32]()
    private enum CodingKeys: CodingKey { case base, mode, log, pending, full, commandEmpty }

    init(_ board: VPhoneD16Board, mode: Mode) throws {
        guard let display = board.devices["disp0"], display.compatible == "disp0,t8110",
              let first = display.windows.first, first.index == 0, first.base.isMultiple(of: 0x4000),
              first.base <= UInt64.max - 0x10C4000
        else { throw VPhoneT8110Error("Missing DSI address reference") }
        base = first.base + 0x1000000
        self.mode = mode
        for offset: UInt64 in [0, 0x80000, 0xC0000] {
            try board.checkDisplayProbePage(base + offset)
        }
    }

    mutating func enableCommand(_ gp12: VPhoneDCPSMC.DisplayWrite?, empty: Bool) {
        guard mode == .ports, commandEmpty == nil, gp12?.status == 1,
              gp12?.consumed == true, gp12?.notification == 0x80,
              [0xC0020, 0xC0024, 0xC0028, 0xC002C].allSatisfy({ values[$0] != nil }) else { return }
        commandEmpty = empty
    }

    private func read(_ offset: UInt64) -> UInt32? {
        switch offset {
        case 0x74:
            return commandEmpty == true && values[0x6C] == 0x2805 ? 1 : nil
        case 0x94, 0xD0, 0xD4, 0x80024, 0x8005C:
            return values[offset, default: 0]
        case 0xB4:
            return values[offset]
        case 0xB8:
            return mode == .setup ? nil : values[offset, default: 0]
        case 0x80034:
            let value = values[offset, default: 0]
            return mode == .held || mode == .setup ? value : value & ~4
        case 0x80004:
            guard mode != .setup, mode != .held else { return nil }
            return mode == .waiting ? 0 : 0x10
        case 0xB0:
            // Two adjacent inputs from the firmware's stop-state table.
            switch mode {
            case .partial: return 0x94
            case .stop, .ports: return 0x294
            default: return nil
            }
        default: return nil
        }
    }

    private func accepts(_ offset: UInt64, _ value: UInt32) -> Bool {
        switch offset {
        case 0x04: return (mode == .stop || mode == .ports) && value == 1
        case 0x6C: return commandEmpty != nil && values[offset] == nil && value == 0x2805
        case 0xB4: return value <= 2
        case 0xB8: return mode != .setup && value & ~0x100FF == 0
        case 0x80034: return value & ~0x9A00_30B4 == 0
        case 0xC0020, 0xC0024, 0xC0028, 0xC002C:
            let port: UInt64 = offset < 0xC0028 ? 0x6C : 0x70
            return mode == .ports && values[4] == 1 && value == UInt32(truncatingIfNeeded: base + port)
        case 0x08 ... 0x18, 0x2C, 0x38 ... 0x3C, 0x48 ... 0x68, 0x7C ... 0xA4, 0xC4, 0xC8, 0xD0 ... 0xD4,
             0xE0 ... 0xEC, 0xF4, 0x104 ... 0x108, 0x114, 0x120, 0x8000C ... 0x80010, 0x80024 ... 0x80028,
             0x80038, 0x80054, 0x80068 ... 0x8006C: return true
        default: return false
        }
    }

    mutating func access(ipa: UInt64, write: UInt32?) -> UInt32? {
        pending = nil
        guard ipa >= base, ipa.isMultiple(of: 4) else { return nil }
        let offset = ipa - base
        guard offset < 0x4000 || (0x80000 ..< 0x84000).contains(offset) ||
              (0xC0000 ..< 0xC4000).contains(offset) else { return nil }
        pending = .init(offset: offset, width: 4, store: write.map(UInt64.init))
        let value: UInt32
        if let write {
            guard accepts(offset, write) else { return nil }
            value = write
        } else {
            guard let field = read(offset) else { return nil }
            value = field
        }
        guard log.count < 512 else { full = true; return nil }
        if let write { values[offset] = write }
        log.append(.init(offset: offset, write: write != nil, value: value))
        pending = nil
        return value
    }
}
