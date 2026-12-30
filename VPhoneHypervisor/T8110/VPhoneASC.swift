/// One ASC per DT controller. The vCPU owns both sides of management
/// messages. Application requests remain pending until a device handles
/// them. There is no generic success response for a GPU or display request.
final class VPhoneASC {
    private var mailbox = VPhoneASCMailbox()
    private(set) var service: VPhoneRTKit
    private(set) var epoch: UInt64 = 0
    private var requests = [VPhoneRTKit.Request]()
    var running: Bool { mailbox.running }
    var irqLevels: [Bool] { mailbox.irqLevels }
    var hasDisplayRequest: Bool {
        if case .display = requests.first { return true }
        return false
    }
    var hasSubmission: Bool {
        guard requests.count == 2, case .initialize = requests[0], case .doorbell = requests[1] else { return false }
        return true
    }
    var hasComputeDoorbell: Bool {
        guard requests.count == 1, case let .doorbell(channel) = requests[0] else { return false }
        return channel & 3 == 2
    }
    var hasGraphicsPair: Bool {
        guard requests.count == 2, case .doorbell = requests[0], case .doorbell = requests[1] else { return false }
        return true
    }

    init(_ role: VPhoneRTKit.Role, storageProfile: VPhoneRTKit.StorageProfile = .management) {
        service = VPhoneRTKit(role, storageProfile: storageProfile)
    }

    func read(_ offset: UInt64, _ size: UInt32) throws -> UInt64 {
        try mailbox.read(offset, size)
    }

    func write(_ offset: UInt64, _ size: UInt32, _ value: UInt64) throws {
        let running = mailbox.running
        try mailbox.write(offset, size, value)
        if !mailbox.running {
            if running { epoch &+= 1 }
            service.reset()
            requests.removeAll()
            return
        }
        if !running {
            try mailbox.send(.init(endpoint: 0, data: service.hello))
        }
        guard let message = mailbox.receive() else { return }
        var next = service
        if message.endpoint == 0 {
            if let reply = try next.manage(message.data) {
                try mailbox.send(.init(endpoint: 0, data: reply))
            }
            if service.ready && !next.ready {
                requests.removeAll()
                epoch &+= 1
            }
        } else {
            guard requests.count < 64 else { throw VPhoneT8110Error("ASC request queue full") }
            requests.append(try next.request(message))
        }
        service = next
    }

    func pop() -> VPhoneRTKit.Request? {
        requests.isEmpty ? nil : requests.removeFirst()
    }

    // Reserve an event first. Only publish once the owner has made every
    // completion store visible. The closure must not reenter the mailbox.
    func publishEvent(epoch: UInt64, updates: () throws -> Void) throws {
        guard self.epoch == epoch, service.canNotify else { throw VPhoneT8110Error("Stale AGX completion") }
        try publish(.init(endpoint: 0x20, data: 0x42 << 48), updates: updates)
    }

    func displayReply(_ data: UInt64, epoch: UInt64, updates: () throws -> Void = {}) throws {
        guard self.epoch == epoch, service.role == .display, service.ready, service.started.contains(0x37) else {
            throw VPhoneT8110Error("Stale DCP completion")
        }
        try publish(.init(endpoint: 0x37, data: data), updates: updates)
    }

    private func publish(_ message: VPhoneASCMailbox.Message, updates: () throws -> Void) throws {
        var pending = mailbox
        try pending.send(message)
        try updates()
        mailbox = pending
    }
}
