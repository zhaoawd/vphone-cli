/// Isolated 32-bit MIPI DSI accesses observed after the gP13 exchange.
/// These three pages are outside the AP's declared disp0 windows. Do not
/// map them or dereference the port addresses written by the controller.
struct VPhoneDCPDSI: Encodable {
    enum Mode: String, Encodable { case setup, held, waiting, partial, stop, ports }
    enum Restart: String, Encodable { case retained, zero }
    enum WakePanel: String, Encodable { case setup, command, bounds, on }
    let base: UInt64
    let mode: Mode
    private var width, height: Int
    private(set) var panel: VPhoneDCPDSIPanel?
    private(set) var log = [VPhoneASCIOP.Access]()
    private(set) var pending: VPhoneASCIOP.Pending?
    private(set) var full = false
    private(set) var commandEmpty: Bool?
    private(set) var restart: Restart?
    private(set) var wakePanel: WakePanel?
    private var values = [UInt64: UInt32]()
    private enum CodingKeys: CodingKey { case base, mode, log, pending, full, commandEmpty, panel, restart, wakePanel }

    init(_ board: VPhoneD16Board, mode: Mode) throws {
        guard let display = board.devices["disp0"], display.compatible == "disp0,t8110",
              let first = display.windows.first, first.index == 0, first.base.isMultiple(of: 0x4000),
              first.base <= UInt64.max - 0x10C4000
        else { throw VPhoneT8110Error("Missing DSI address reference") }
        base = first.base + 0x1000000
        width = board.width
        height = board.height
        self.mode = mode
        for offset: UInt64 in [0, 0x80000, 0xC0000] {
            try board.checkDisplayProbePage(base + offset)
        }
    }

    // Start a separate log only after the panel sleep and all 12 port
    // operations. Retention and clearing are independent model inputs.
    func restarted(_ input: Restart, timing: VPhoneDCPAFK.Timing?) -> Self? {
        guard mode == .ports, restart == nil, !full, pending == nil, commandEmpty == nil,
              let panel, panel.mode == .zeros, panel.displayOn, panel.sleeping, panel.swapCommand == .sent,
              panel.offCommand == .portZero, portIndex == 12, values[4] == 0,
              let columns = panel.columns, let rows = panel.rows, columns <= width, rows <= height,
              let timing, timing.valid == 1, timing.width == columns, timing.height == rows else { return nil }
        var next = self
        // The D16AP canvas bounds the first setup. For the restart
        // use the smaller panel dimensions confirmed by both sources.
        next.width = columns
        next.height = rows
        next.restart = input
        next.log = []
        next.panel = nil
        next.portIndex = 0
        if input == .zero { next.values = [:] }
        return next
    }

    var restartedPortsReady: Bool {
        guard restart != nil, !full, pending == nil, portsReady, log.count == 399 else { return false }
        // Require fresh port writes even when the old addresses were retained.
        let offsets: [UInt64] = [4, 0xC0020, 0xC0028, 0xC0024, 0xC002C, 0xC4, 0xC8]
        return values[4] == 1 && values[0xC4] == 0 && values[0xC8] == 0 &&
            zip(log.suffix(7), offsets).allSatisfy { $0.write && $0.offset == $1 }
    }

    private var portsReady: Bool {
        mode == .ports && commandEmpty == nil && panel == nil &&
            [0xC0020, 0xC0024, 0xC0028, 0xC002C].allSatisfy { values[$0] != nil }
    }

    mutating func enableCommand(_ gp12: VPhoneDCPSMC.DisplayWrite?, empty: Bool) {
        guard restart == nil, portsReady, gp12?.status == 1, gp12?.consumed == true, gp12?.notification == 0x80 else { return }
        commandEmpty = empty
    }

    mutating func enablePanel(_ next: VPhoneDCPSMC.DisplayWrite?, mode: VPhoneDCPDSIPanel.Mode) {
        guard restart == nil, portsReady, next?.value == 0x0080_0001, next?.status == 0,
              next?.consumed == true, next?.notification == 0x80 else { return }
        panel = .init(mode, width: width, height: height)
    }

    mutating func enableWakePanel(_ input: WakePanel, key: VPhoneDCPSMC.DisplayWrite?) -> Bool {
        guard restart == .retained, restartedPortsReady, wakePanel == nil,
              key?.value == 0x0080_0001, key?.status == 0, key?.consumed == true, key?.notification == 0x80 else { return false }
        wakePanel = input
        panel = .init(.zeros, width: width, height: height)
        return true
    }

    // The second setup did not issue the two original panel reads.
    // Retain the command FIFO status from the empty, unread panel.
    private func wakeAccess(_ step: Int, _ offset: UInt64, _ write: UInt32?, input: WakePanel) -> Bool {
        if input == .setup && step >= 12 || input == .command && step >= 14 || input == .bounds && step >= 26 {
            return false
        }
        switch (step, offset, write) {
        case (0, 0x6C, 0x4905), (2, 0x6C, 0x1105), (4, 0xBC, nil), (5, 0xC0, nil),
             (6, 0xC4, 0), (7, 0xC8, 0), (9, 0x94, 3), (10, 0x6C, 0x2037),
             (12, 0x6C, 0x14B815), (14, 0x6C, 0x205315),
             (16, 0x70, 0x0400_002A), (17, 0x70, 0x37), (18, 0x6C, 0x529),
             (21, 0x70, 0x0900_002B), (22, 0x70, 0x23), (23, 0x6C, 0x529): return true
        case (8, 0x94, nil): return values[offset] == 2
        case (1, 0x74, nil), (3, 0x74, nil), (11, 0x74, nil), (13, 0x74, nil), (15, 0x74, nil),
             (19, 0x74, nil), (20, 0x74, nil), (24, 0x74, nil), (25, 0x74, nil), (27, 0x74, nil): return true
        case (26, 0x6C, 0x2905): return panel?.columns == width && panel?.rows == height
        case (28, 0x34, 1): return panel?.displayOn == true
        case (29, 0x68, nil): return values[offset] == 0x010F_7F00
        case (30, 0x68, 0x0107_7F00): return true
        default: return false
        }
    }

    var wakePanelReady: Bool {
        wakePanel == .on && log.count == 430 && pending == nil && !full && panel?.displayOn == true &&
            panel?.columns == width && panel?.rows == height && panel?.reads.isEmpty == true
    }

    var wakeSwapIssued: Bool { log.count == 432 && wakePanel == .on && panel?.swapCommand == .issued }
    var wakeSwapSent: Bool { log.count == 436 && wakePanel == .on && panel?.swapCommand == .sent }

    static func wakeSwapAccess(_ step: Int, _ offset: UInt64, _ write: UInt32?,
                               display: VPhoneDCPDSIPanel.Display?) -> Bool {
        switch (step, display, offset, write) {
        case (0, .afterWakeIRQ, 0x6C, 0x205315), (1, .afterWakeIRQ, 0x74, nil),
             (2, .afterWakeReturn, 0x70, 0x1F951), (3, .afterWakeReturn, 0x6C, 0x329),
             (4, .afterWakeReturn, 0x74, nil), (5, .afterWakeReturn, 0x74, nil): true
        default: false
        }
    }

    private mutating func read(_ offset: UInt64) -> UInt32? {
        if panel != nil {
            if offset == 0x68 && panel?.displayOn == true || offset == 0xA0 && panel?.sleeping == true {
                return values[offset]
            }
            if let word = panel?.read(offset) { return word }
        }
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

    private mutating func accepts(_ offset: UInt64, _ value: UInt32, modeCommand: Bool,
                                  display: VPhoneDCPDSIPanel.Display?) -> Bool {
        if panel != nil, [0x04, 0x34, 0x6C, 0x70, 0xC0].contains(offset) {
            return panel?.write(offset, value, modeCommand: modeCommand, display: display) == true
        }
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

    // Require the observed control sequence and return the stored register
    // contents. The access index is local to this part of the power request.
    private var portIndex = 0
    var shortPanelStopped: Bool {
        guard let panel, panel.mode == .empty || panel.mode == .short, !panel.displayOn, panel.sleeping,
              panel.offCommand == nil, log.count >= 12 else { return false }
        return log.suffix(12).enumerated().allSatisfy { step, entry in
            Self.portAccess(step, entry.offset, entry.write ? entry.value : nil, stored: entry.value)
        }
    }
    static func portAccess(_ step: Int, _ offset: UInt64, _ write: UInt32?, stored: UInt32?) -> Bool {
        switch (step, offset, write) {
        case (0, 0xC4, 0), (1, 0xC8, 0), (3, 0x94, 2), (4, 0xC4, 0), (5, 0xC8, 0),
             (6, 0xB4, 1), (8, 0xA0, 2), (10, 0xA0, 0), (11, 4, 0): true
        case (2, 0x94, nil): stored == 3
        case (7, 0xA0, nil): stored == 15
        case (9, 0xA0, nil): stored == 2
        default: false
        }
    }

    mutating func access(ipa: UInt64, write: UInt32?, modeCommand: Bool = false,
                         display: VPhoneDCPDSIPanel.Display? = nil) -> UInt32? {
        pending = nil
        guard ipa >= base, ipa.isMultiple(of: 4) else { return nil }
        let offset = ipa - base
        guard offset < 0x4000 || (0x80000 ..< 0x84000).contains(offset) ||
              (0xC0000 ..< 0xC4000).contains(offset) else { return nil }
        pending = .init(offset: offset, width: 4, store: write.map(UInt64.init))
        var display = display
        if wakePanel == .on, log.count >= 430 {
            guard !modeCommand, Self.wakeSwapAccess(log.count - 430, offset, write, display: display) else { return nil }
        } else if let wakePanel {
            let step = log.count - 399
            guard display == nil, !modeCommand, wakeAccess(step, offset, write, input: wakePanel) else { return nil }
            if step == 12 || step == 14 { display = .afterWake }
        } else if display == .afterWakeIRQ || display == .afterWakeReturn {
            return nil
        } else if restart != nil {
            guard log.count < 399, !log.isEmpty || (offset == 0xC && write == 0) else { return nil }
        }
        if display == .afterSleep {
            guard panel?.offCommand == .sleepEmpty, panel?.sleeping == true,
                  Self.portAccess(portIndex, offset, write, stored: values[offset]) else { return nil }
        } else if display == .afterOffIRQ || display == .afterOffTable || display == .afterOffTimer || panel?.offCommand != nil {
            switch (display, panel?.offCommand, offset, write) {
            case (.afterOffIRQ, nil, 0x6C, 0x5315), (.afterOffIRQ, .issued, 0x74, nil),
                 (.afterOffTable, .empty, 0x6C, 0x2805), (.afterOffTable, .linkIssued, 0x74, nil),
                 (.afterOffTimer, .linkEmpty, 0x6C, 0x1005), (.afterOffTimer, .sleepIssued, 0x74, nil): break
            default: return nil
            }
        }
        let limit = switch display {
        case .afterOffTable: 517
        case .afterOffTimer: 519
        case .afterSleep: 531
        default: panel?.swapCommand == nil ? 512 : 515
        }
        guard log.count < limit else { full = true; return nil }
        let value: UInt32
        if let write {
            guard accepts(offset, write, modeCommand: modeCommand, display: display) else { return nil }
            value = write
        } else {
            guard let field = read(offset) else { return nil }
            value = field
        }
        if let write { values[offset] = write }
        if display == .afterSleep { portIndex += 1 }
        log.append(.init(offset: offset, write: write != nil, value: value))
        pending = nil
        return value
    }
}
