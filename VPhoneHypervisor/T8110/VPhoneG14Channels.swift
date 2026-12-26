import Foundation

/// G14 reference profile, four groups of TA, 3D and compute channels.
struct VPhoneG14Channels {
    struct Stage: Encodable {
        let channel: UInt16
        let channelState, queuePointers, workAddress: UInt64
        let next, head, event: UInt32
        let stamp, firmwareStamp: UInt64
        let stampValue: UInt32
    }

    struct Pending {
        let state, pointers: UInt64
        let consumer, next: UInt32
        let queue: VPhoneG14Queue.Submission
    }

    struct EventSlot {
        let state, message: UInt64
        let next: UInt32
    }

    private let memory: VPhoneAGXCommandMemory
    private let channels: Data

    init(_ initData: UInt64, memory: VPhoneAGXCommandMemory) throws {
        guard initData < 1 << 44 else { throw VPhoneT8110Error("Bad G14 InitData") }
        self.memory = memory
        let header = try Self.read(memory, initData, 32)
        channels = try Self.read(memory, header.u64(24), 14 * 16)
    }

    private static func read(_ memory: VPhoneAGXCommandMemory, _ raw: UInt64, _ count: Int) throws -> Data {
        let va = try VPhoneG14Submission.address(raw)
        guard va.isMultiple(of: 4), count > 0, count <= VPhoneDeviceRAM.pageSize,
              va <= (1 << 40) - UInt64(count) else { throw VPhoneT8110Error("Bad G14 firmware range") }
        return try memory.read(va, count)
    }

    func read(_ raw: UInt64, _ count: Int) throws -> Data {
        try Self.read(memory, raw, count)
    }

    func pending(_ channel: UInt16, _ kind: VPhoneG14Queue.QueueType) throws -> Pending {
        guard channel < 16, channel & 3 == kind.rawValue else { throw VPhoneT8110Error("Wrong G14 channel") }
        let index = Int(channel >> 2) * 3 + Int(kind.rawValue)
        let state = try VPhoneG14Submission.address(channels.u64(index * 16))
        let ring = try VPhoneG14Submission.address(channels.u64(index * 16 + 8))
        let bytes = try read(state, 0x24)
        let consumer = bytes.u32(0), producer = bytes.u32(0x20)
        guard consumer < 256, producer == (consumer + 1) % 256,
              ring <= (1 << 40) - 256 * 64 else {
            throw VPhoneT8110Error("Expected one pending G14 channel message")
        }
        let message = try read(ring + 64 * UInt64(consumer), 64)
        var decoder = VPhoneG14Queue()
        let queue = try decoder.decode(message, read: read)
        let pointers = try VPhoneG14Submission.address(read(queue.queue, 8).u64(0))
        guard queue.type == kind, queue.head == queue.producer, queue.event < 128,
              try read(pointers, 0x34).u32(0x30) == queue.consumer else {
            throw VPhoneT8110Error("Inconsistent G14 queue or work in progress")
        }
        return Pending(state: state, pointers: pointers, consumer: consumer, next: producer, queue: queue)
    }

    func eventSlot(reservingComputeSlot: Bool = false) throws -> EventSlot {
        let state = try VPhoneG14Submission.address(channels.u64(13 * 16))
        let ring = try VPhoneG14Submission.address(channels.u64(13 * 16 + 8))
        let bytes = try read(state, 0x24)
        let consumer = bytes.u32(0), producer = bytes.u32(0x20)
        guard consumer < 256, producer < 256, (producer + 1) % 256 != consumer,
              ring.isMultiple(of: 4), ring <= (1 << 40) - 256 * 56 else {
            throw VPhoneT8110Error("Invalid or full G14 event ring")
        }
        let slot = reservingComputeSlot ? (producer + 1) % 256 : producer
        guard (slot + 1) % 256 != consumer else { throw VPhoneT8110Error("No free G14 graphics event slot") }
        return EventSlot(state: state, message: ring + UInt64(slot) * 56, next: (slot + 1) % 256)
    }
}
