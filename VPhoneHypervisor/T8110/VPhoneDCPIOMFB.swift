import Foundation

/// Synchronous reference IOMFB endpoint for DCP, one outstanding swap.
/// The DCP DART carries RPC data. The display DART supplies scanout.
final class VPhoneDCPIOMFB {
    static let sharedSize = 1 << 20
    private enum Phase {
        case waiting, idle, started(UInt32), queued(VPhoneDCPSwap, VPhoneDMA.Mapping), callback
    }
    private let controller: VPhoneASC
    private let epoch: UInt64
    private let rpc: VPhoneDMA
    private let display: VPhoneDMA
    private let width: Int
    private let height: Int
    private var shared: VPhoneDMA.Mapping?
    private var address: UInt64 = 0
    private var phase = Phase.waiting
    private var nextID: UInt32 = 1
    var hasQueuedSwap: Bool {
        if case .queued = phase { return true }
        return false
    }
    var idle: Bool {
        if case .idle = phase { return true }
        return false
    }

    init(_ memory: VPhoneFrameMemory, timing: VPhoneDCPAFK.Timing? = nil) throws {
        let bus = memory.bus
        controller = try bus.coprocessor(.display)
        guard controller.service.ready, controller.service.started.contains(0x37) else {
            throw VPhoneT8110Error("Inactive DCP endpoint 0x37")
        }
        epoch = controller.epoch
        rpc = try bus.client(mapper: "mapper-dcp", bank: 0, ram: memory.ram)
        display = try bus.client(mapper: "mapper-disp0", bank: memory.trace.displayBank, ram: memory.ram)
        if let timing {
            guard memory.trace.origin == .synthetic, timing.valid == 1, timing.fpsRaw > 0,
                  timing.width == memory.trace.target.width, timing.height == memory.trace.target.height else {
                throw VPhoneT8110Error("Inconsistent diagnostic DCP timing")
            }
            width = Int(timing.width)
            height = Int(timing.height)
        } else {
            width = bus.board.width
            height = bus.board.height
        }
    }

    func process() throws {
        guard epoch == controller.epoch,
              case let .display(message) = controller.pop(), message.endpoint == 0x37 else {
            throw VPhoneT8110Error("Missing or stale IOMFB message")
        }
        let value = message.data
        if case .waiting = phase {
            let base = value >> 16
            guard value & 0xFFFF == 0x40, base.isMultiple(of: UInt64(VPhoneDeviceRAM.pageSize)) else {
                throw VPhoneT8110Error("Invalid DCP shared memory setup")
            }
            let channel = try rpc.destination(at: base, count: Self.sharedSize)
            _ = try rpc.mapping(at: base, count: Self.sharedSize)
            try controller.displayReply(1, epoch: epoch)
            address = base
            shared = channel.reservation
            phase = .idle
            return
        }
        guard let shared else { throw VPhoneT8110Error("Missing DCP shared memory") }
        try shared.validateTranslation()
        if value == 0x342 {
            guard case .callback = phase else { throw VPhoneT8110Error("Unexpected DCP callback acknowledgement") }
            phase = .idle
            return
        }
        let offset = Int((value >> 16) & 0xFFFF), count = Int(value >> 32)
        guard value & 0xFFFF == 0x202, offset.isMultiple(of: 64), count >= 12,
              offset + count <= VPhoneDCPPacket.channelSize else { throw VPhoneT8110Error("Invalid DCP command range") }
        let start = address + UInt64(offset)
        let command = try rpc.capture(at: start, count: count)
        let packet = try VPhoneDCPPacket(command.data)
        let after: Phase
        var reply = Data()
        switch (phase, packet.tag) {
        case (.idle, "A103") where packet.input.count == 12 && packet.outputBytes == 8:
            // The reference client supplies two non-null in/out values,
            // followed by the null flags and zero alignment padding.
            guard packet.input.u32(8) == 0 else { throw VPhoneT8110Error("Invalid A103 output arguments") }
            reply = Data(count: 8)
            reply.putLE(UInt32(width), at: 0)
            reply.putLE(UInt32(height), at: 4)
            after = .idle
        case (.idle, "A406") where packet.input.count == 16 && packet.outputBytes == 8:
            guard packet.input[12] == 0, nextID != 0 else { throw VPhoneT8110Error("Invalid DCP swap start") }
            reply = Data(count: 8)
            reply.putLE(nextID, at: 0)
            after = .started(nextID)
        case let (.started(id), "A407") where packet.outputBytes == 12:
            let swap = try VPhoneDCPSwap(packet.input, expected: id)
            guard swap.frame.width == width, swap.frame.height == height else {
                throw VPhoneT8110Error("DCP scanout differs from the selected canvas")
            }
            let pages = try display.mapping(at: swap.frame.address, count: swap.frame.byteCount())
            try pages.checkIsolation(from: shared)
            reply = Data(count: 12)
            after = .queued(swap, pages)
        default: throw VPhoneT8110Error("Unsupported or out-of-order DCP call \(packet.tag)")
        }
        let output = try rpc.destination(at: start + UInt64(count - reply.count), count: reply.count,
                                         protecting: [command.mapping])
        try controller.displayReply(0x242, epoch: epoch) { try output.commit(reply) }
        if case .started = after { nextID &+= 1 }
        phase = after
    }

    /// A407 acknowledgement means the request was queued. Send D589 only
    /// after the consumer has accepted every byte of this particular frame.
    func present(_ sink: (VPhoneFrameSurface, Data) throws -> Void) throws {
        guard case let .queued(swap, pages) = phase, let shared, controller.epoch == epoch else {
            throw VPhoneT8110Error("No live queued DCP swap")
        }
        try shared.validateTranslation()
        try pages.validate()
        let frame = try display.capture(at: swap.frame.address, count: swap.frame.byteCount())
        guard frame.ranges == pages.ranges else { throw VPhoneT8110Error("Remapped DCP surface") }
        var input = Data(count: 1751)
        input.putLE(swap.id, at: 0)
        input[input.count - 1] = 1
        let callback = try VPhoneDCPPacket("D589", input: input, outputBytes: 0)
        let result = try rpc.destination(at: address + 0x40000, count: callback.data.count, protecting: [pages])
        try sink(swap.frame, frame.data)
        try shared.validateTranslation()
        try pages.validate()
        try controller.displayReply(UInt64(callback.data.count) << 32 | 0x302, epoch: epoch) {
            try result.commit(callback.data)
        }
        phase = .callback
    }
}
