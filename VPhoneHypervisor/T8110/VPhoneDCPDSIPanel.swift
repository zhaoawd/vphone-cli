/// Isolated DSI command and payload ports. The only panel data offered
/// here is a bounded number of zero words, independent of the AFK link.
struct VPhoneDCPDSIPanel: Encodable {
    enum Mode: String, Encodable { case dataPort, empty, short, second, zeros }
    struct Read: Encodable {
        let bytes: Int
        let available: Int
        var words = 0
    }
    let mode: Mode
    private let width, height: Int
    private var header: UInt32?
    private var maximum = 0
    private var ready = false
    private var cleared = false
    private var payload = [UInt32]()
    private(set) var reads = [Read]()
    private(set) var columns, rows: Int?
    private(set) var displayOn = false
    enum Display: Equatable {
        case afterIRQ, afterReturn, afterOffIRQ, afterOffTable, afterOffTimer, afterSleep, afterWake
        case afterWakeIRQ, afterWakeReturn
    }
    enum SwapCommand: String, Encodable { case issued, payload, sent }
    private(set) var swapCommand: SwapCommand?
    enum OffCommand: String, Encodable { case issued, empty, linkIssued, linkEmpty, sleepIssued, sleepEmpty, portZero }
    private(set) var offCommand: OffCommand?
    private enum CodingKeys: CodingKey { case mode, reads, columns, rows, displayOn, swapCommand, offCommand }
    var sleeping: Bool { header == 0x1005 }

    init(_ mode: Mode, width: Int, height: Int) {
        self.mode = mode
        self.width = width
        self.height = height
    }

    private var drained: Bool {
        guard let read = reads.last else { return true }
        return mode != .dataPort && read.words == read.available
    }

    mutating func read(_ offset: UInt64) -> UInt32? {
        if let offCommand {
            guard offset == 0x74, drained else { return nil }
            switch (offCommand, header) {
            case (.issued, 0x5315): self.offCommand = .empty
            case (.linkIssued, 0x2805): self.offCommand = .linkEmpty
            case (.sleepIssued, 0x1005): self.offCommand = .sleepEmpty
            default: return nil
            }
            return 0x15
        }
        switch offset {
        case 0xBC, 0xC0:
            return header == 0x1105 || !reads.isEmpty ? 0 : nil
        case 0xC0010:
            guard (header == 0x2037 && reads.isEmpty) || header == 0xB215 else { return nil }
            ready = true
            return 0
        case 0x74:
            guard header != nil else { return nil }
            // Command and write FIFOs empty. Bit 4 ends a read transfer.
            return !reads.isEmpty && drained ? 0x15 : 5
        case 0x70:
            guard let read = reads.last, read.words < read.available else { return nil }
            reads[reads.count - 1].words += 1
            return 0
        default: return nil
        }
    }

    mutating func write(_ offset: UInt64, _ value: UInt32, modeCommand: Bool = false, display: Display? = nil) -> Bool {
        if let offCommand {
            if display == .afterSleep, offCommand == .sleepEmpty, sleeping, offset == 4, value == 0 {
                self.offCommand = .portZero
                return true
            }
            guard drained, offset == 0x6C else { return false }
            switch (display, offCommand, header, value) {
            case (.afterOffTable, .empty, 0x5315, 0x2805): self.offCommand = .linkIssued
            case (.afterOffTimer, .linkEmpty, 0x2805, 0x1005): self.offCommand = .sleepIssued
            default: return false
            }
            header = value
            return true
        }
        // On the second initialization these commands precede the
        // column and row payloads. Neither starts a display IRQ swap.
        if display == .afterWake {
            guard mode == .zeros, !displayOn, reads.isEmpty, !ready, offset == 0x6C,
                  (header == 0x2037 && value == 0x14B815) || (header == 0x14B815 && value == 0x205315) else { return false }
            header = value
            return true
        }
        if let display {
            guard mode == .zeros, displayOn, drained else { return false }
            switch (display, swapCommand, header, offset, value) {
            case (.afterWakeIRQ, nil, 0x2905, 0x6C, 0x205315) where reads.isEmpty && !ready:
                swapCommand = .issued
                header = value
            case (.afterIRQ, nil, 0x14B815, 0x6C, 0x205315):
                swapCommand = .issued
                header = value
            case (.afterReturn, .issued, 0x205315, 0x70, 0x1F951) where !reads.isEmpty,
                 (.afterWakeReturn, .issued, 0x205315, 0x70, 0x1F951) where reads.isEmpty:
                swapCommand = .payload
            case (.afterReturn, .payload, 0x205315, 0x6C, 0x329) where !reads.isEmpty,
                 (.afterWakeReturn, .payload, 0x205315, 0x6C, 0x329) where reads.isEmpty:
                swapCommand = .sent
                header = value
            case (.afterOffIRQ, .sent, 0x329, 0x6C, 0x5315):
                offCommand = .issued
                header = value
            default: return false
            }
            return true
        }
        switch offset {
        case 0xC0:
            guard ready, !cleared, value == 0x1FFF else { return false }
            cleared = true
        case 0x6C:
            if value == 0x14B815 {
                guard modeCommand, mode == .zeros, displayOn, header == 0x2905 else { return false }
            } else if !acceptHeader(value) { return false }
            header = value
        case 0x70:
            guard (header == 0x205315 || header == 0x529), rows == nil else { return false }
            let column = columns == nil
            switch payload.count {
            case 0:
                guard value & 0xFF_FFFF == (column ? 0x2A : 0x2B) else { return false }
            case 1:
                guard value <= 0xFF, Int(payload[0] >> 24) * 256 + Int(value) < (column ? width : height)
                else { return false }
            default: return false
            }
            payload.append(value)
        case 4: return sleeping && value == 0
        case 0x34: return displayOn && value == 1
        default: return false
        }
        return true
    }

    private mutating func acceptHeader(_ value: UInt32) -> Bool {
        guard drained, payload.isEmpty || value == 0x529 else { return false }
        switch value {
        case 0x4905: return header == nil
        case 0x1105: return header == 0x4905
        case 0x2037, 0x3937:
            guard value == 0x2037 ? (header == 0x1105 || header == 0xACB215) : header == 0xCDB114
            else { return false }
            maximum = Int(value >> 8)
        case 0xB215: return header == 0x3937
        case 0xCDB114, 0x4EE414, 0x55E414:
            guard ready, cleared, reads.count < 2 else { return false }
            let first = reads.isEmpty
            guard first ? (header == 0x2037 && value == 0xCDB114) :
                (header == 0xB215 && value & 0xFFFF == 0xE414) else { return false }
            // The return limit counts bytes. The last read may include
            // padding in its high bytes (57 bytes need 15 words).
            let words = (maximum + 3) / 4
            let available: Int = switch mode {
            case .dataPort, .empty: 0
            case .short: first ? words : words - 1
            case .second: first ? 0 : words
            case .zeros: words
            }
            reads.append(.init(bytes: maximum, available: available))
            ready = false
            cleared = false
        case 0xACB215: return header == 0x4EE414 || header == 0x55E414
        case 0x2805, 0x205315: return header == 0x2037 && reads.count == 2
        case 0x1005: return header == 0x2805
        case 0x529:
            // Five bytes: column or page address, start zero and an
            // inclusive big-endian end. Retain the DCP's actual bounds.
            guard payload.count == 2 else { return false }
            let count = Int(payload[0] >> 24) * 256 + Int(payload[1]) + 1
            if columns == nil { columns = count } else { rows = count }
            payload.removeAll(keepingCapacity: true)
        case 0x2905:
            guard header == 0x529, columns != nil, rows != nil else { return false }
            displayOn = true
        default: return false
        }
        return true
    }
}
