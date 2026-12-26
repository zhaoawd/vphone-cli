import Foundation

/// Read-only decoder for the public Asahi G14 (13.2+) reference layout.
/// The reader supplies bytes at already translated firmware addresses.
/// Never execute work, update guest pointers or signal completion here.
struct VPhoneG14Queue {
    typealias Reader = (_ address: UInt64, _ count: Int) throws -> Data

    enum QueueType: UInt32, Encodable {
        case tiler = 0, render = 1, compute = 2
    }

    enum WorkKind: String, Encodable {
        case tiler, render, blit, compute, barrier, bufferManager, unknown
    }

    struct Barrier: Encodable {
        let stamp: UInt64
        let expected: UInt32
        let current: UInt32
        let event: UInt32
    }

    struct Work: Encodable {
        let slot: UInt32
        let address: UInt64
        let id: UInt32
        let kind: WorkKind
        let barrier: Barrier?
    }

    struct Submission: Encodable {
        let type: QueueType
        let queue: UInt64
        let head: UInt32
        let consumer: UInt32
        let producer: UInt32
        let event: UInt32
        let timestamp: UInt64
        let work: [Work]
    }

    private struct Cursor {
        let type: QueueType
        let pointers: UInt64
        let ring: UInt64
        let capacity: UInt32
        let next: UInt32
    }

    private var cursors: [UInt64: Cursor] = [:]

    mutating func decode(_ message: Data, read: Reader) throws -> Submission {
        func fetch(_ address: UInt64, _ count: Int) throws -> Data {
            guard address != 0, address % 4 == 0, address <= .max - UInt64(count - 1) else {
                throw VPhoneT8110Error("Invalid G14 pointer 0x\(String(address, radix: 16))")
            }
            let data = try read(address, count)
            guard data.count == count else { throw VPhoneT8110Error("Incomplete G14 capture") }
            return data
        }
        guard message.count == 64, let type = QueueType(rawValue: message.u32(0)),
              message.u32(20) <= 1, message.suffix(16).allSatisfy({ $0 == 0 }) else {
            throw VPhoneT8110Error("Unexpected G14 reference message")
        }
        let address = message.u64(4), head = message.u32(12)
        let queue = try fetch(address, 16)
        let pointers = queue.u64(0), ring = queue.u64(8)
        let state = try fetch(pointers, 0x54)
        let capacity = state.u32(0x50), producer = state.u32(0x40), completed = state.u32(0)
        guard (2 ... 4096).contains(capacity), head < capacity, completed < capacity, producer < capacity,
              state.u32(0x30) < capacity, ring != 0, ring % 8 == 0, ring <= .max - UInt64(capacity) * 8 else {
            throw VPhoneT8110Error("Invalid G14 ring geometry")
        }
        let start: UInt32
        if message.u32(20) == 0, let previous = cursors[address] {
            guard previous.type == type, previous.ring == ring, previous.pointers == pointers,
                  previous.capacity == capacity else { throw VPhoneT8110Error("G14 queue changed without reset") }
            start = previous.next
        } else {
            start = completed
        }

        var work: [Work] = []
        var slot = start
        while slot != head {
            let pointer = try fetch(ring + UInt64(slot) * 8, 8).u64(0)
            let id = try fetch(pointer, 4).u32(0)
            var barrier: Barrier?
            let kind: WorkKind
            switch id {
            case 0: kind = .tiler
            case 1: kind = .render
            case 2: kind = .blit
            case 3: kind = .compute
            case 4:
                kind = .barrier
                let fields = try fetch(pointer, 32)
                let stamp = fields.u64(4)
                let current = try fetch(stamp, 4).u32(0)
                barrier = Barrier(stamp: stamp, expected: fields.u32(12), current: current, event: fields.u32(16))
            case 6: kind = .bufferManager
            default: kind = .unknown
            }
            work.append(Work(slot: slot, address: pointer, id: id, kind: kind, barrier: barrier))
            slot = (slot + 1) % capacity
        }
        cursors[address] = Cursor(type: type, pointers: pointers, ring: ring, capacity: capacity, next: head)
        return Submission(type: type, queue: address, head: head, consumer: start, producer: producer,
                          event: message.u32(16), timestamp: message.u64(24), work: work)
    }
}

private extension Data {
    func u32(_ offset: Int) -> UInt32 {
        withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self)) }
    }

    func u64(_ offset: Int) -> UInt64 {
        withUnsafeBytes { UInt64(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: UInt64.self)) }
    }
}
