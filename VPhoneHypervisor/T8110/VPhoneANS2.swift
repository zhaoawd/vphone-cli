import Foundation

/// Read-only reference controller. By default each doorbell completes
/// synchronously. The lab can advance selected transitions explicitly.
struct VPhoneANS2 {
    struct Delays {
        var boot: UInt32 = 0
        var enable: UInt32 = 0
        var firstRead: UInt32 = 0
    }

    private struct DeferredRead {
        let tag: UInt16
        let transfers: [VPhoneNVMMU.Write]
    }

    private struct Queue {
        let id: UInt16
        var submission: UInt64
        let completion: UInt64
        let controls: UInt64
        let depth: Int
        let interrupt: Bool
        var head = 0
        var tail = 0
        var phase: UInt16 = 1
        var pending = [UInt16]()

        mutating func acknowledge(_ value: UInt32) throws {
            let next = Int(value)
            guard next < depth else { throw VPhoneT8110Error("Invalid ANS completion head") }
            let count = (next + depth - head) % depth
            guard count <= pending.count else { throw VPhoneT8110Error("ANS completion head passed the tail") }
            pending.removeFirst(count)
            head = next
        }

        mutating func post(_ tag: UInt16, status: UInt16, ram: VPhoneDeviceRAM) throws {
            var result = Data(count: 16)
            result.putLE(id, at: 10)
            result.putLE(tag, at: 12)
            result.putLE((status << 1) | phase, at: 14)
            try ram.store(result, at: completion + UInt64(tail * 16))
            pending.append(tag)
            tail = (tail + 1) % depth
            if tail == 0 { phase ^= 1 }
        }
    }

    private let ram: VPhoneDeviceRAM
    private let image: Data
    private let asc: VPhoneASC
    private let ramEpoch: UInt64
    private let delays: Delays
    private var remaining: Delays
    private var deferred: DeferredRead?
    private var ascEpoch: UInt64
    private var config = [UInt64: UInt32]()
    private var masked = false
    private var admin: Queue?
    private var io: Queue?
    private var hasCreatedIOQueue = false
    private var tags = Set<UInt16>()
    private static let pairs: [UInt64] = [0x28, 0x30, 0x28108, 0x28110]
    private static let version: UInt32 = 0x0001_0300

    init(ram: VPhoneDeviceRAM, image: Data, asc: VPhoneASC, delays: Delays = .init()) throws {
        guard !image.isEmpty, image.count.isMultiple(of: VPhoneNVMMU.page),
              asc.service.role == .storage else { throw VPhoneT8110Error("Expected a block-aligned ANS namespace") }
        self.ram = ram
        self.image = image
        self.asc = asc
        self.delays = delays
        remaining = Delays(boot: delays.boot)
        ascEpoch = asc.epoch
        ramEpoch = ram.epoch
    }

    var pending: Bool {
        guard asc.service.ready, ascEpoch == asc.epoch, ram.epoch == ramEpoch, !masked else { return false }
        return [admin, io].compactMap { $0 }.contains { $0.interrupt && !$0.pending.isEmpty }
    }

    private mutating func resetQueues() {
        deferred = nil
        remaining.enable = 0
        remaining.firstRead = 0
        tags.removeAll()
        admin = nil
        io = nil
        hasCreatedIOQueue = false
    }

    private mutating func synchronize() throws {
        guard ram.epoch == ramEpoch else { throw VPhoneT8110Error("Stale ANS backing RAM") }
        if ascEpoch != asc.epoch {
            config.removeAll()
            masked = false
            resetQueues()
            remaining.boot = delays.boot
            ascEpoch = asc.epoch
        }
    }

    // A step belongs to one transition. Repeated MMIO reads do not
    // advance time. The accepted PRP destinations stay fixed until DMA.
    mutating func advance() throws {
        try synchronize()
        guard asc.service.ready else { return }
        if remaining.boot > 0 {
            remaining.boot -= 1
        } else if remaining.enable > 0 {
            remaining.enable -= 1
        } else if let deferred {
            if remaining.firstRead > 1 {
                remaining.firstRead -= 1
                return
            }
            guard var queue = io else { throw VPhoneT8110Error("Missing deferred ANS read queue") }
            for part in deferred.transfers { try ram.store(part.data, at: part.address) }
            try queue.post(deferred.tag, status: 0, ram: ram)
            tags.insert(deferred.tag)
            io = queue
            self.deferred = nil
            remaining.firstRead = 0
        }
    }

    private func pointer(_ offset: UInt64) -> UInt64 {
        UInt64(config[offset, default: 0]) | UInt64(config[offset + 4, default: 0]) << 32
    }

    private func word(_ offset: UInt64) throws -> UInt32 {
        if offset == 0x1300 { return asc.service.ready && remaining.boot == 0 ? 0xDE71_CE55 : 0 }
        guard asc.service.ready else { throw VPhoneT8110Error("ANS RTKit offline") }
        guard remaining.boot == 0 else { throw VPhoneT8110Error("ANS boot in progress") }
        switch offset {
        case 0: return 63 | 1 << 16 | 1 << 24
        case 4: return 1 << 5 // NVM command set, 4 KiB memory pages
        case 8: return Self.version
        case 0x0C, 0x10: return masked ? 1 : 0
        case 0x1C: return admin == nil || remaining.enable > 0 ? 0 : 1
        case 0x14, 0x24, 0x1210, 0x24908, 0x28100: return config[offset, default: 0]
        case 0x28120: return 0 // invalidation completes synchronously
        default:
            if Self.pairs.contains(offset & ~7) { return config[offset, default: 0] }
            throw VPhoneT8110Error("Unsupported ANS register read at 0x\(String(offset, radix: 16))")
        }
    }

    mutating func read(_ offset: UInt64, _ size: UInt32) throws -> UInt64 {
        try synchronize()
        if size == 4, offset.isMultiple(of: 4) { return try UInt64(word(offset)) }
        guard size == 8, offset == 0 || Self.pairs.contains(offset) else {
            throw VPhoneT8110Error("Invalid ANS read size or alignment")
        }
        return try UInt64(word(offset)) | UInt64(word(offset + 4)) << 32
    }

    mutating func write(_ offset: UInt64, _ size: UInt32, _ value: UInt64) throws {
        try synchronize()
        guard asc.service.ready else { throw VPhoneT8110Error("ANS RTKit offline") }
        guard remaining.boot == 0 else { throw VPhoneT8110Error("ANS boot in progress") }
        // Keep controller state unchanged when an invalid request fails.
        var next = self
        if size == 8, Self.pairs.contains(offset) {
            try next.set(offset, UInt32(truncatingIfNeeded: value))
            try next.set(offset + 4, UInt32(value >> 32))
        } else if size == 4, offset.isMultiple(of: 4) {
            try next.set(offset, UInt32(truncatingIfNeeded: value))
        } else {
            throw VPhoneT8110Error("Invalid ANS write size or alignment")
        }
        self = next
    }

    private mutating func set(_ offset: UInt64, _ value: UInt32) throws {
        switch offset {
        case 0x0C, 0x10:
            if value & 1 != 0 { masked = offset == 0x0C }
        case 0x14:
            guard value == 0 || value & ~1 == 0x46_0000 else { throw VPhoneT8110Error("Unsupported NVMe CC") }
            if value & 1 == 0 {
                resetQueues()
            } else if admin == nil {
                try enable()
                remaining.enable = delays.enable
                remaining.firstRead = delays.firstRead
            }
            config[offset] = value
        case 0x1004, 0x100C:
            if offset == 0x1004, admin != nil { try admin?.acknowledge(value) }
            else if offset == 0x100C, io != nil { try io?.acknowledge(value) }
            else { throw VPhoneT8110Error("No ANS completion queue") }
        case 0x2490C, 0x24910:
            guard value < 64 else { throw VPhoneT8110Error("Invalid ANS tag") }
            try submit(UInt16(value), isAdmin: offset == 0x2490C)
        case 0x28118:
            guard value < 64, tags.remove(UInt16(value)) != nil else { throw VPhoneT8110Error("Unknown NVMMU tag") }
        default:
            guard admin == nil, [0x24, 0x1210, 0x24908, 0x28100].contains(offset)
                    || Self.pairs.contains(offset & ~7) else {
                throw VPhoneT8110Error("Unsupported or active ANS register at 0x\(String(offset, radix: 16))")
            }
            config[offset] = value
        }
    }

    private mutating func enable() throws {
        let size = config[0x24, default: 0]
        let depth = Int(size & 0xFFFF) + 1
        guard config[0x24908] == 1, config[0x1210] == 0x003F_003F, config[0x28100] == 63, pointer(0x28) != 0,
              (2 ... 64).contains(depth), Int(size >> 16) + 1 == depth else {
            throw VPhoneT8110Error("Invalid ANS linear queue configuration")
        }
        admin = Queue(id: 0, submission: pointer(0x28), completion: pointer(0x30), controls: pointer(0x28108),
                      depth: depth, interrupt: true)
        _ = try buffers()
    }

    /// The SQ and TCB arrays are indexed by tag. Reserve complete pages
    /// independently of the smaller queue depth selected for a test.
    private func buffers() throws -> [Range<UInt64>] {
        var ranges = [Range<UInt64>]()
        func reserve(_ address: UInt64, pages: Int = 1) throws {
            let span = try VPhoneNVMMU.extent(address, pages * VPhoneNVMMU.page, in: ram)
            guard address.isMultiple(of: 4096), !ranges.contains(where: { $0.overlaps(span) }) else {
                throw VPhoneT8110Error("Invalid or overlapping ANS control buffers")
            }
            ranges.append(span)
        }
        try reserve(pointer(0x28108), pages: 2)
        try reserve(pointer(0x28110), pages: 2)
        for queue in [admin, io].compactMap({ $0 }) {
            try reserve(queue.completion)
            if queue.submission != 0 { try reserve(queue.submission) }
        }
        return ranges
    }

    private mutating func submit(_ tag: UInt16, isAdmin: Bool) throws {
        // The delayed profile serializes the first data read. Neither
        // queue may be reused or deleted before that read completes.
        guard remaining.enable == 0, deferred == nil else {
            throw VPhoneT8110Error("ANS controller enabling or first read in progress")
        }
        guard var queue = isAdmin ? admin : io, queue.submission != 0,
              tag < queue.depth, queue.pending.count < queue.depth - 1,
              !tags.contains(tag), admin?.pending.contains(tag) != true, io?.pending.contains(tag) != true else {
            throw VPhoneT8110Error("Unconfigured, full or busy ANS queue")
        }
        let command = try ram.copy(at: queue.submission + UInt64(tag) * 64, count: 64)
        let control = try ram.copy(at: queue.controls + UInt64(tag) * 128, count: 128)
        let request = try VPhoneNVMMU(command: command, control: control, tag: tag)
        let response = try isAdmin ? administrative(request) : ioRequest(request)
        if let payload = response.bytes {
            let parts = try request.transfers(payload, ram: ram, excluding: buffers())
            if !isAdmin, remaining.firstRead > 0 {
                deferred = DeferredRead(tag: tag, transfers: parts)
                return
            }
            for part in parts { try ram.store(part.data, at: part.address) }
        }
        try queue.post(tag, status: response.status, ram: ram)
        tags.insert(tag)
        if isAdmin { admin = queue } else { io = queue }
    }
}

private extension VPhoneANS2 {
    typealias Response = (status: UInt16, bytes: Data?)

    mutating func administrative(_ request: VPhoneNVMMU) throws -> Response {
        let low = request.cdw10, high = request.cdw11
        guard request.cdw12 == 0 else { return (2, nil) }
        if request.opcode == 6 {
            guard high == 0 else { return (2, nil) }
            var page = Data(count: VPhoneNVMMU.page)
            switch (low, request.namespace) {
            case (1, 0):
                page.replaceSubrange(4 ..< 72, with: repeatElement(UInt8(32), count: 68))
                let model = Data("vphone ANS2 read-only diagnostic".utf8)
                page.replaceSubrange(24 ..< 24 + model.count, with: model)
                page[77] = UInt8(VPhoneNVMMU.maxBlocks.trailingZeroBitCount)
                page.putLE(Self.version, at: 80)
                page[512] = 0x66
                page[513] = 0x44
                page.putLE(UInt32(1), at: 516)
            case (0, 1):
                let count = UInt64(image.count / VPhoneNVMMU.page)
                for offset in [0, 8, 16] { page.putLE(count, at: offset) }
                page[130] = 12 // LBA format zero, 4 KiB
            case (2, 0):
                page.putLE(UInt32(1), at: 0)
            default: return (2, nil)
            }
            return (0, page)
        }

        guard request.namespace == 0, request.prp2 == 0 else { return (2, nil) }
        if request.opcode == 9 || request.opcode == 10 {
            // Number of Queues, current value only. One SQ and one CQ
            // are both encoded as zero in completion DW0. Get ignores DW11.
            guard low == 7, request.prp1 == 0 else { return (2, nil) }
            if request.opcode == 9 {
                guard !hasCreatedIOQueue else { return (0x0C, nil) }
                guard high & 0xFFFF != 0xFFFF, high >> 16 != 0xFFFF else { return (2, nil) }
            }
            return (0, nil)
        }
        guard low & 0xFFFF == 1 else { return (2, nil) }
        let depth = Int(low >> 16) + 1
        switch request.opcode {
        case 5: // Create I/O completion queue
            guard io == nil, (2 ... 64).contains(depth), high == 1 || high == 3 else { return (2, nil) }
            io = Queue(id: 1, submission: 0, completion: request.prp1, controls: pointer(0x28110),
                       depth: depth, interrupt: high == 3)
            _ = try buffers()
            // Deleting the queue does not reopen negotiation before reset.
            hasCreatedIOQueue = true
        case 1: // Create I/O submission queue
            guard io?.submission == 0, io?.depth == depth, high == 0x1_0001, request.prp1 != 0 else { return (2, nil) }
            io?.submission = request.prp1
            _ = try buffers()
        case 0: // Delete SQ
            guard let queue = io, queue.submission != 0, queue.pending.isEmpty,
                  low == 1, high == 0, request.prp1 == 0 else { return (2, nil) }
            io?.submission = 0
        case 4: // Delete CQ
            guard io?.submission == 0, low == 1, high == 0, request.prp1 == 0 else { return (2, nil) }
            io = nil
        default: return (1, nil)
        }
        return (0, nil)
    }

    func ioRequest(_ request: VPhoneNVMMU) -> Response {
        guard request.namespace == 1 else { return (0x0B, nil) }
        if request.opcode == 1 { return (0x20, nil) } // Namespace write protected.
        guard request.opcode == 2 else { return (1, nil) }
        guard request.cdw12 < VPhoneNVMMU.maxBlocks else { return (2, nil) }
        let lba = UInt64(request.cdw10) | UInt64(request.cdw11) << 32
        let count = (Int(request.cdw12) + 1) * VPhoneNVMMU.page
        guard count <= image.count, lba <= UInt64((image.count - count) / VPhoneNVMMU.page) else {
            return (0x80, nil)
        }
        let start = image.startIndex + Int(lba) * VPhoneNVMMU.page
        return (0, image[start ..< start + count])
    }
}
