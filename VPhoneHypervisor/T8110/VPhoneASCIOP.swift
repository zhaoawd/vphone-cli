/// Coprocessor-side view of the ASC startup registers. A private
/// instance is used for each isolated firmware run. No real peripherals
/// or synthetic RTKit peer are attached.
struct VPhoneASCIOP {
    struct Access: Encodable {
        let offset: UInt64
        let write: Bool
        let value: UInt32
    }

    /// Report a rejected access separately. A store has a source value,
    /// but a rejected read never receives a synthesized result.
    struct Pending: Encodable {
        let offset: UInt64
        let width: UInt32
        let store: UInt64?
    }

    func pending(ipa: UInt64, width: UInt32, store: UInt64?) -> Pending? {
        guard [4, 8].contains(width), ipa >= window.base, ipa - window.base <= window.size - UInt64(width),
              ipa.isMultiple(of: UInt64(width)) else { return nil }
        return Pending(offset: ipa - window.base, width: width,
                       store: store.map { width == 4 ? $0 & 0xFFFF_FFFF : $0 })
    }

    let window: VPhoneD16Device.Window
    enum Profile { case control, ipi, mailbox, fifo, gfxFIFO }
    enum LogCapacity {
        case standard, displayCommands, displaySequence, displayStream(VPhoneDCPAFK.Series)
        var rawValue: Int {
            switch self {
            case .standard: 1024
            case .displayCommands: 2048
            case .displaySequence: 4096
            case let .displayStream(series): 4096 + 224 * series.additionalSwaps
            }
        }
    }
    private let profile: Profile
    private let capacity: LogCapacity
    private let allowSleepDrain: Bool
    private(set) var log: [Access] = []
    var logFull: Bool { log.count == capacity.rawValue }
    private var values: [UInt64: UInt32] = [:]
    private(set) var masks = [UInt32](repeating: 0, count: 6)
    private(set) var ipi: UInt32 = 0
    private(set) var ipiB: UInt32 = 0
    private(set) var fifoMask: UInt32 = 0x1111
    // The two type-1 error interrupts use the normal mask bank. Type 4
    // routes the mailbox directly. The adjacent event is a deliberate
    // negative control for the same nonempty condition in the lab.
    enum InboxLine: UInt32 {
        case gpu = 0x10000
        case display = 0x10002
        case first = 0x100A5, second = 0x100A6
        case nonempty = 0x40000, adjacent = 0x40001, smc = 0x40004
        case timer = 0x70000

        var bankMask: (Int, UInt32)? {
            guard rawValue >> 16 == 1 else { return nil }
            let irq = rawValue & 0xFFF
            return (Int(irq / 32), 1 << (irq % 32))
        }
    }
    private var claimedSinceEmpty = 0
    private(set) var inboxLimit = false

    // An isolated GFX input only. It does not select any DCP event.
    enum GFXEvent: UInt32 { case nonempty = 0x40000, adjacent = 0x40001 }
    private(set) var gfxEvent: GFXEvent?

    mutating func claimGFX(_ request: Pending, event: GFXEvent, fifo: VPhoneGFXFIFO) -> UInt64? {
        guard !logFull, gfxInboxEnabled, gfxEvent == nil, fifo.wait?.level == true,
              fifo.trace.log.count == 5, fifo.trace.messagesForIOP == 1, fifo.trace.requestIRQ,
              request.offset == 0x818, request.width == 4, request.store == nil else { return nil }
        gfxEvent = event
        log.append(.init(offset: request.offset, write: false, value: event.rawValue))
        return UInt64(event.rawValue)
    }

    var gfxInboxEnabled: Bool {
        profile == .gfxFIFO && values[0x80C] == 0x6000_0001 && fifoMask == 0x1101
    }

    mutating func inboxIRQ(pending: Bool, line: InboxLine?, edge: Bool) -> Bool {
        if !pending { claimedSinceEmpty = 0 }
        guard pending, !edge || claimedSinceEmpty == 0 else { return false }
        return line.map(canReceive) ?? receiveUnmasked
    }

    func canReceive(on line: InboxLine) -> Bool {
        guard (values[0x80C] ?? 0) & 1 != 0, profile == .fifo else { return false }
        if line == .timer { return true }
        if line == .smc { return fifoMask & 0x40000 == 0 && values[0x4120] == 1 }
        guard line == .display || line == .gpu || fifoMask & 0x10 == 0 else { return false }
        guard let (index, bit) = line.bankMask else { return true }
        return masks[index] & bit == 0
    }

    mutating func claimInbox(ipa: UInt64, line: InboxLine, pending: Bool) -> UInt32? {
        guard !logFull, pending, canReceive(on: line), ipa >= window.base,
              ipa - window.base == 0x818 else { return nil }
        guard claimedSinceEmpty < 16 else {
            inboxLimit = true
            return nil
        }
        claimedSinceEmpty += 1
        let event = line.rawValue
        if let (index, bit) = line.bankMask { masks[index] |= bit }
        log.append(.init(offset: 0x818, write: false, value: event))
        return event
    }

    mutating func drainInbox(ipa: UInt64, pending: Bool) -> UInt32? {
        guard allowSleepDrain, !pending, !logFull, profile == .fifo,
              ipa >= window.base, ipa - window.base == 0x818 else { return nil }
        log.append(.init(offset: 0x818, write: false, value: 0))
        return 0
    }

    // For this observation require that DCP unmasked both candidate
    // A2I lines. No event number is selected by this condition.
    var receiveUnmasked: Bool {
        canReceive(on: .first) && canReceive(on: .second)
    }

    init(_ device: VPhoneD16Device?, profile: Profile = .control, capacity: LogCapacity = .standard,
         allowSleepDrain: Bool = false) throws {
        guard let device, device.compatible == "iop,ascwrap-v4",
              let window = device.windows.first, window.index == 0, window.size >= 0x8840 else {
            throw VPhoneT8110Error("No ASC v4 window")
        }
        if profile == .gfxFIFO { _ = try VPhoneGFXPlatform(device, inputs: .both) }
        self.window = window
        self.profile = profile
        self.capacity = capacity
        self.allowSleepDrain = allowSleepDrain
    }

    /// The reset values here are a zero-initialized experiment. Admit
    /// only control fields seen during ASC startup.
    mutating func access(ipa: UInt64, write: UInt32?) -> UInt32? {
        guard !logFull, ipa >= window.base, ipa - window.base <= window.size - 4,
              ipa.isMultiple(of: 4) else { return nil }
        let offset = ipa - window.base
        let mask: UInt32
        switch offset {
        case 0x40: mask = 0x000F_FF01
        case 0x400: mask = 0x400
        case 0x80C: mask = 0x6000_0001
        case 0xA00 ..< 0xA18, 0xA80 ..< 0xA98:
            let index = Int((offset & 0x7F) / 4)
            guard let write else {
                guard profile == .mailbox || profile == .fifo || profile == .gfxFIFO else { return nil }
                log.append(.init(offset: offset, write: false, value: masks[index]))
                return masks[index]
            }
            if offset < 0xA80 { masks[index] |= write } else { masks[index] &= ~write }
            log.append(.init(offset: offset, write: true, value: write))
            return write
        case 0x1000, 0x1004: mask = 0xA
        case 0x1018 where profile != .control && write == nil:
            // The DCP probes bit one before writing it to A_CLR. Test
            // a non-destructive read of the pending bits in this bank.
            log.append(.init(offset: offset, write: false, value: ipi))
            return ipi
        case 0x4100 where profile == .mailbox:
            // Observed mask only. No interrupt is inferred from these bits.
            mask = 0x1111
        case 0x4100 where profile == .fifo && write == nil:
            log.append(.init(offset: offset, write: false, value: fifoMask))
            return fifoMask
        case 0x4100, 0x4108:
            guard let write else { return nil }
            if profile == .gfxFIFO {
                // GFX mask changes do not select a DCP inbox, timer or SMC interrupt.
                guard offset == 0x4100 ? (write == 0x11 || write == 0x1100) : write == 0x10 else { return nil }
            } else {
                // After RTKit online DCP sets 0x50000, then clears 0x40000.
                // Bit 18 gates the separate SMC inbox in the init probe.
                // DCP also sets bits 24 and 26 after publishing SMCService.
                guard profile == .fifo, write & ~0x0505_1111 == 0 else { return nil }
            }
            if offset == 0x4100 { fifoMask |= write } else { fifoMask &= ~write }
            log.append(.init(offset: offset, write: true, value: write))
            return write
        // The writer at DCP 0x209d4 stores a Boolean. The optional SMC
        // peer owns the corresponding FIFO and its status reads.
        case 0x4120, 0x4128:
            guard profile == .fifo, write != nil else { return nil }
            mask = 1
        case 0x1010, 0x1018:
            guard let write, write & ~3 == 0 else { return nil }
            if offset == 0x1010 { ipi |= write } else { ipi &= ~write }
            log.append(.init(offset: offset, write: true, value: write))
            return write
        case 0x1014 where allowSleepDrain:
            guard let write, write & ~3 == 0 else { return nil }
            ipiB |= write
            log.append(.init(offset: offset, write: true, value: write))
            return write
        default: return nil
        }
        if let write {
            guard write & ~mask == 0 else { return nil }
            values[offset] = write
        }
        let value = values[offset] ?? 0
        log.append(.init(offset: offset, write: write != nil, value: value))
        return value
    }
}
