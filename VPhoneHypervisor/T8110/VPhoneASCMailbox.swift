/// AP view of the ASC v4 mailbox. Keep the register transport separate
/// from RTKit so a captured IOP exchange can also drive the same FIFOs.
struct VPhoneASCMailbox {
    struct Message: Codable, Equatable {
        let endpoint: UInt8
        let data: UInt64
    }

    private struct FIFO {
        private var entries = [Message?](repeating: nil, count: 16)
        private(set) var head = 0
        private(set) var tail = 0
        private(set) var count = 0
        private var overflow = false
        private(set) var enabled = true
        var first: Message? { entries[head] }

        var status: UInt64 {
            var value = UInt64(enabled ? 1 : 0)
            value |= UInt64(tail << 8 | head << 12)
            if count == 16 { value |= 1 << 16 }
            if count == 0 { value |= 1 << 17 }
            if overflow { value |= 1 << 18 }
            return value | UInt64(min(count, 15) << 20)
        }

        mutating func configure(_ value: UInt64) throws {
            guard value & ~0x40001 == 0 else { throw VPhoneT8110Error("Unsupported ASC FIFO control") }
            enabled = value & 1 != 0
            if value & 0x40000 != 0 { overflow = false }
        }

        mutating func push(_ message: Message) throws {
            guard enabled else { throw VPhoneT8110Error("Disabled ASC FIFO") }
            guard count < entries.count else {
                overflow = true
                throw VPhoneT8110Error("ASC FIFO overflow")
            }
            entries[tail] = message
            tail = (tail + 1) % entries.count
            count += 1
        }

        mutating func pop() -> Message? {
            guard enabled, let message = first else { return nil }
            entries[head] = nil
            head = (head + 1) % entries.count
            count -= 1
            return message
        }
    }

    private var inbox = FIFO()
    private var outbox = FIFO()
    private var payload: UInt64?
    private var reading = false
    private(set) var running = false

    /// Candidate D16AP order. The first and third IRQs are the higher
    /// IRQ number within their pair. Linux lists the empty line first.
    var irqLevels: [Bool] {
        let send = running && inbox.enabled, receive = running && outbox.enabled
        return [send && inbox.count != 0, send && inbox.count == 0,
                receive && outbox.count != 0, receive && outbox.count == 0]
    }

    mutating func receive() -> Message? { inbox.pop() }

    mutating func send(_ message: Message) throws {
        guard running else { throw VPhoneT8110Error("ASC is not running") }
        try outbox.push(message)
    }

    mutating func read(_ offset: UInt64, _ size: UInt32) throws -> UInt64 {
        switch (offset, size) {
        case (0x44, 4): return running ? 0x10 : 0
        case (0x48, 4): return running ? 1 : 2
        case (0x8110, 4): return inbox.status
        case (0x8114, 4): return outbox.status
        case (0x8830, 8):
            guard running, outbox.enabled, let message = outbox.first else {
                throw VPhoneT8110Error("Empty or inactive ASC outbox")
            }
            reading = true
            return message.data
        case (0x8838, 8):
            guard reading, let message = outbox.pop() else { throw VPhoneT8110Error("Unpaired ASC receive") }
            reading = false
            return UInt64(message.endpoint)
        default: throw VPhoneT8110Error("Unsupported ASC read at +0x\(String(offset, radix: 16))")
        }
    }

    mutating func write(_ offset: UInt64, _ size: UInt32, _ value: UInt64) throws {
        switch (offset, size) {
        case (0x44, 4):
            guard value == 0 || value == 0x10 else { throw VPhoneT8110Error("Unknown ASC CPU control") }
            if value == 0 { self = Self() } else { running = true }
        case (0x8110, 4): try inbox.configure(value)
        case (0x8114, 4): try outbox.configure(value)
        case (0x8800, 8):
            guard running, inbox.enabled, payload == nil else { throw VPhoneT8110Error("Invalid ASC send") }
            payload = value
        case (0x8808, 8):
            guard let payload, let endpoint = UInt8(exactly: value) else { throw VPhoneT8110Error("Unpaired ASC send") }
            try inbox.push(Message(endpoint: endpoint, data: payload))
            self.payload = nil
        default: throw VPhoneT8110Error("Unsupported ASC write at +0x\(String(offset, radix: 16))")
        }
    }
}
