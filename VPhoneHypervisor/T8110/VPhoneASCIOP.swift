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
    enum Profile { case control, ipi, mailbox, fifo }
    private let profile: Profile
    private(set) var log: [Access] = []
    private var values: [UInt64: UInt32] = [:]
    private(set) var masks = [UInt32](repeating: 0, count: 6)
    private(set) var ipi: UInt32 = 0
    private(set) var fifoMask: UInt32 = 0

    init(_ device: VPhoneD16Device?, profile: Profile = .control) throws {
        guard let device, device.compatible == "iop,ascwrap-v4",
              let window = device.windows.first, window.index == 0, window.size >= 0x8840 else {
            throw VPhoneT8110Error("No ASC v4 window")
        }
        self.window = window
        self.profile = profile
    }

    /// The reset values here are a zero-initialized experiment. Admit
    /// only the control fields modified by the observed DCP startup code.
    mutating func access(ipa: UInt64, write: UInt32?) -> UInt32? {
        guard log.count < 1024, ipa >= window.base, ipa - window.base <= window.size - 4,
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
                guard profile == .mailbox || profile == .fifo else { return nil }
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
        case 0x4100, 0x4108:
            // Candidate IOP mask set/clear pair. Retain the original
            // mailbox profile as a separate startup observation.
            guard profile == .fifo, let write, write & ~0x1111 == 0 else { return nil }
            if offset == 0x4100 { fifoMask |= write } else { fifoMask &= ~write }
            log.append(.init(offset: offset, write: true, value: write))
            return write
        case 0x1010, 0x1018:
            guard let write, write & ~3 == 0 else { return nil }
            if offset == 0x1010 { ipi |= write } else { ipi &= ~write }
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
