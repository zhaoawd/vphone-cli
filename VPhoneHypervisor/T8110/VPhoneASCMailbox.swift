/// Independent ASC ports. The isolated peer offers one scratch page
/// for initialization and can respond to ordered display key writes.
struct VPhoneDCPSMC: Encodable {
    enum Response { case observe, zero, one }
    struct DisplayWrite: Encodable {
        let value: UInt32
        let status: UInt64?
        var consumed = false
        var notification: UInt32?
    }
    let window: VPhoneD16Device.Window
    private var queue = VPhoneASCMailbox.FIFO()
    private var inbox = VPhoneASCMailbox.FIFO()
    private(set) var requests = [VPhoneASCMailbox.Message]()
    private(set) var statusReads = 0
    private(set) var replyReads = 0
    private(set) var offered: UInt64?
    private(set) var received: VPhoneASCMailbox.Message?
    private(set) var notification: UInt32?
    private(set) var gp13: DisplayWrite?
    private(set) var gp12: DisplayWrite?
    private(set) var nextGP13: DisplayWrite?
    private(set) var sleepGP13: DisplayWrite?
    private(set) var sleepGP12: DisplayWrite?
    private(set) var wakeGP13: DisplayWrite?
    private(set) var wakeGP12: DisplayWrite?
    private(set) var wakeNextGP13: DisplayWrite?
    private enum CodingKeys: CodingKey {
        case window, requests, statusReads, replyReads, offered, received, notification
        case gp13, gp12, nextGP13, sleepGP13, sleepGP12, wakeGP13, wakeGP12, wakeNextGP13
    }
    var hasReply: Bool { inbox.first != nil }

    mutating func readReplyStatus() -> UInt32? {
        guard offered != nil, replyReads < 1024 else { return nil }
        replyReads += 1
        return UInt32(truncatingIfNeeded: inbox.status)
    }

    init(_ device: VPhoneD16Device?) throws {
        guard let device, device.compatible == "iop,ascwrap-v4",
              let window = device.windows.first, window.index == 0,
              window.size >= 0x30004, window.base <= UInt64.max - window.size else {
            throw VPhoneT8110Error("Missing DCP to SMC mailbox window")
        }
        self.window = window
    }

    mutating func status(ipa: UInt64) -> UInt32? {
        guard ipa == window.base + 0xC110, statusReads < 1024 else { return nil }
        statusReads += 1
        return UInt32(truncatingIfNeeded: queue.status)
    }

    mutating func send(_ pair: VPhoneASCFIFOTrace.Pair) -> Bool {
        guard pair.offset == 0xC800, let data = pair.first, let target = pair.second,
              let endpoint = UInt8(exactly: target), queue.count < 16 else { return false }
        let message = VPhoneASCMailbox.Message(endpoint: endpoint, data: data)
        do { try queue.push(message) } catch { return false }
        requests.append(message)
        return true
    }

    mutating func offerBuffer(_ memory: VPhoneDCPServiceMemory) -> Bool {
        guard let base = memory.smcBase, offered == nil, queue.count == 1,
              queue.first == .init(endpoint: 32, data: 0x80017) else { return false }
        do { try inbox.push(.init(endpoint: 32, data: base)) } catch { return false }
        _ = queue.pop()
        offered = base
        return true
    }

    mutating func offerGP13(_ page: UnsafeRawBufferPointer, response: Response) -> Bool {
        guard gp13 == nil, let offered, received == .init(endpoint: 32, data: offered),
              notification == 0x80 else { return false }
        gp13 = offerWrite(page, command: 0x6750_3133_0004_0011, expected: 0x0080_0000, response: response)
        return gp13?.status != nil
    }

    mutating func offerGP12(_ page: UnsafeRawBufferPointer, response: Response) -> Bool {
        guard gp12 == nil, gp13?.status == 0, gp13?.consumed == true,
              gp13?.notification == 0x80 else { return false }
        gp12 = offerWrite(page, command: 0x6750_3132_0004_0011, expected: 0x0300_0002, response: response)
        return gp12?.status != nil
    }

    mutating func offerNextGP13(_ page: UnsafeRawBufferPointer, response: Response) -> Bool {
        guard nextGP13 == nil, gp12?.status == 0, gp12?.consumed == true,
              gp12?.notification == 0x80 else { return false }
        nextGP13 = offerWrite(page, command: 0x6750_3133_0004_0011, expected: 0x0080_0001, response: response)
        return nextGP13?.status != nil
    }

    mutating func offerSleepGP13(_ page: UnsafeRawBufferPointer, response: Response) -> Bool {
        guard sleepGP13 == nil, nextGP13?.status == 0, nextGP13?.consumed == true,
              nextGP13?.notification == 0x80 else { return false }
        sleepGP13 = offerWrite(page, command: 0x6750_3133_0004_0011, expected: 0x0080_0000, response: response)
        return sleepGP13?.status != nil
    }

    mutating func offerSleepGP12(_ page: UnsafeRawBufferPointer, response: Response) -> Bool {
        guard sleepGP12 == nil, sleepGP13?.consumed == true, sleepGP13?.notification == 0x80,
              response == .observe || sleepGP13?.status == 0 else { return false }
        sleepGP12 = offerWrite(page, command: 0x6750_3132_0004_0011, expected: 0x0300_0001, response: response)
        return sleepGP12?.status != nil
    }

    mutating func offerWakeGP13(_ page: UnsafeRawBufferPointer, response: Response) -> Bool {
        guard wakeGP13 == nil, sleepGP12?.status == 0, sleepGP12?.consumed == true,
              sleepGP12?.notification == 0x80 else { return false }
        wakeGP13 = offerWrite(page, command: 0x6750_3133_0004_0011, expected: 0x0080_0000, response: response)
        return wakeGP13?.status != nil
    }

    mutating func offerWakeGP12(_ page: UnsafeRawBufferPointer, response: Response) -> Bool {
        guard wakeGP12 == nil, wakeGP13?.status == 0, wakeGP13?.consumed == true,
              wakeGP13?.notification == 0x80 else { return false }
        wakeGP12 = offerWrite(page, command: 0x6750_3132_0004_0011, expected: 0x0300_0002, response: response)
        return wakeGP12?.status != nil
    }

    mutating func offerWakeNextGP13(_ page: UnsafeRawBufferPointer, response: Response) -> Bool {
        guard wakeNextGP13 == nil, wakeGP12?.status == 0, wakeGP12?.consumed == true,
              wakeGP12?.notification == 0x80 else { return false }
        wakeNextGP13 = offerWrite(page, command: 0x6750_3133_0004_0011, expected: 0x0080_0001, response: response)
        return wakeNextGP13?.status != nil
    }

    // Sample the page only at WFI. Match the key, tag, length and
    // payload before consuming the request. Passive probes leave it queued.
    private mutating func offerWrite(_ page: UnsafeRawBufferPointer, command: UInt64, expected: UInt32,
                                     response: Response) -> DisplayWrite? {
        guard !hasReply, queue.count == 1, queue.first == .init(endpoint: 32, data: command),
              page.count == VPhoneDeviceRAM.pageSize else { return nil }
        let value = UInt32(littleEndian: page.loadUnaligned(as: UInt32.self))
        guard value == expected else { return nil }
        if response == .observe { return .init(value: value, status: nil) }
        let status: UInt64 = response == .zero ? 0 : 1
        do { try inbox.push(.init(endpoint: 32, data: status)) } catch { return nil }
        _ = queue.pop()
        return .init(value: value, status: status)
    }

    mutating func receive(_ pair: VPhoneASCFIFOTrace.Pair) -> VPhoneASCMailbox.Message? {
        guard pair.offset == 0x4890, pair.first == nil, pair.second == nil,
              let reply = inbox.pop() else { return nil }
        if wakeNextGP13?.status != nil { wakeNextGP13?.consumed = true }
        else if wakeGP12?.status != nil { wakeGP12?.consumed = true }
        else if wakeGP13?.status != nil { wakeGP13?.consumed = true }
        else if sleepGP12?.status != nil { sleepGP12?.consumed = true }
        else if sleepGP13?.status != nil { sleepGP13?.consumed = true }
        else if nextGP13?.status != nil { nextGP13?.consumed = true }
        else if gp12?.status != nil { gp12?.consumed = true }
        else if gp13?.status != nil { gp13?.consumed = true }
        else { received = reply }
        return reply
    }

    mutating func signal(ipa: UInt64, value: UInt32) -> Bool {
        guard received != nil, ipa == window.base + 0x30000,
              value.nonzeroBitCount == 1 else { return false }
        if notification == nil {
            notification = value
        } else if wakeNextGP13?.consumed == true {
            guard wakeNextGP13?.notification == nil, value == 0x80 else { return false }
            wakeNextGP13?.notification = value
        } else if wakeGP12?.consumed == true {
            guard wakeGP12?.notification == nil, value == 0x80 else { return false }
            wakeGP12?.notification = value
        } else if wakeGP13?.consumed == true {
            guard wakeGP13?.notification == nil, value == 0x80 else { return false }
            wakeGP13?.notification = value
        } else if sleepGP12?.consumed == true {
            guard sleepGP12?.notification == nil, value == 0x80 else { return false }
            sleepGP12?.notification = value
        } else if sleepGP13?.consumed == true {
            guard sleepGP13?.notification == nil, value == 0x80 else { return false }
            sleepGP13?.notification = value
        } else if nextGP13?.consumed == true {
            guard nextGP13?.notification == nil, value == 0x80 else { return false }
            nextGP13?.notification = value
        } else if gp12?.consumed == true {
            guard gp12?.notification == nil, value == 0x80 else { return false }
            gp12?.notification = value
        } else {
            guard gp13?.consumed == true, gp13?.notification == nil, value == 0x80 else { return false }
            gp13?.notification = value
        }
        return true
    }
}

/// AP and IOP views of the same two ASC v4 FIFOs. Each producer stages
/// a payload before the endpoint write. Each consumer pops only on the
/// second read. No RTKit message is synthesized by this transport.
struct VPhoneASCMailbox {
    struct Message: Codable, Equatable {
        let endpoint: UInt8
        let data: UInt64
    }

    fileprivate struct FIFO {
        private var entries = [Message?](repeating: nil, count: 16)
        private(set) var head = 0
        private(set) var tail = 0
        private(set) var count = 0
        private var overflow = false
        private(set) var enabled = true
        var first: Message? { entries[head] }
        private(set) var reading = false
        private(set) var payload: UInt64?

        mutating func read(second: Bool) throws -> UInt64 {
            if second {
                guard reading, let message = pop() else { throw VPhoneT8110Error("Unpaired ASC receive") }
                reading = false
                return UInt64(message.endpoint)
            }
            guard enabled, let message = first else { throw VPhoneT8110Error("Inactive or empty ASC FIFO") }
            reading = true
            return message.data
        }

        mutating func write(_ value: UInt64, second: Bool) throws {
            if second {
                guard let payload, let endpoint = UInt8(exactly: value) else { throw VPhoneT8110Error("Unpaired ASC send") }
                try push(Message(endpoint: endpoint, data: payload))
                self.payload = nil
            } else {
                guard enabled, payload == nil else { throw VPhoneT8110Error("Invalid ASC send") }
                payload = value
            }
        }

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
    var pendingForIOP: Int { inbox.count }
    var pendingForAP: Int { outbox.count }
    var readingByIOP: Message? { inbox.reading ? inbox.first : nil }
    private(set) var running = false

    /// Candidate D16AP order. The first and third IRQs are the higher
    /// IRQ number within their pair. Linux lists the empty line first.
    var irqLevels: [Bool] {
        let send = running && inbox.enabled, receive = running && outbox.enabled
        return [send && inbox.count != 0, send && inbox.count == 0,
                receive && outbox.count != 0, receive && outbox.count == 0]
    }

    mutating func receive() -> Message? { inbox.reading ? nil : inbox.pop() }

    mutating func send(_ message: Message) throws {
        guard running, outbox.payload == nil else { throw VPhoneT8110Error("Inactive or busy ASC sender") }
        try outbox.push(message)
    }

    mutating func read(_ offset: UInt64, _ size: UInt32) throws -> UInt64 {
        switch (offset, size) {
        case (0x44, 4): return running ? 0x10 : 0
        case (0x48, 4): return running ? 1 : 2
        case (0x8110, 4): return inbox.status
        case (0x8114, 4): return outbox.status
        case (0x8830, 8), (0x8838, 8):
            guard running else { throw VPhoneT8110Error("Inactive ASC AP") }
            return try outbox.read(second: offset == 0x8838)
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
        case (0x8800, 8), (0x8808, 8):
            guard running else { throw VPhoneT8110Error("Inactive ASC AP") }
            try inbox.write(value, second: offset == 0x8808)
        default: throw VPhoneT8110Error("Unsupported ASC write at +0x\(String(offset, radix: 16))")
        }
    }

    mutating func readIOP(_ offset: UInt64, _ size: UInt32) throws -> UInt64 {
        guard running else { throw VPhoneT8110Error("Inactive ASC IOP") }
        switch (offset, size) {
        case (0x4110, 4): return inbox.status
        case (0x4114, 4): return outbox.status
        case (0x4810, 8), (0x4818, 8): return try inbox.read(second: offset == 0x4818)
        default: throw VPhoneT8110Error("Unsupported IOP FIFO read")
        }
    }

    mutating func writeIOP(_ offset: UInt64, _ size: UInt32, _ value: UInt64) throws {
        guard running else { throw VPhoneT8110Error("Inactive ASC IOP") }
        switch (offset, size) {
        case (0x4110, 4): try inbox.configure(value)
        case (0x4114, 4): try outbox.configure(value)
        case (0x4820, 8), (0x4828, 8): try outbox.write(value, second: offset == 0x4828)
        default: throw VPhoneT8110Error("Unsupported IOP FIFO write")
        }
    }
}

/// Reference links. Require an advertisement and a delivered STARTEP
/// before sending AFK INIT. Service names require a firmware response.
enum VPhoneDCPAFKLink: UInt8 {
    case system = 0x20, boot = 0x23
}

/// IOP MMIO with a passive AP snapshot by default. An explicit test
/// peer can submit management requests through the other FIFO.
struct VPhoneASCFIFOTrace {
    struct Access: Encodable {
        let offset: UInt64
        let width: UInt32
        let store: Bool
        let value: UInt64
    }
    private(set) var log = [Access]()
    private(set) var sentByAP = [VPhoneASCMailbox.Message]()
    private(set) var receivedByAP = [VPhoneASCMailbox.Message]()
    private(set) var receivedByIOP = [VPhoneASCMailbox.Message]()
    var readingByIOP: VPhoneASCMailbox.Message? { box.readingByIOP }
    private(set) var awaitingReply = false
    private(set) var map = VPhoneRTKitEndpointMap()
    private(set) var requestedSystemEndpoints: [UInt8]?
    enum Power: String, Encodable { case waitingForIOP, waitingForAP, online, quiesced }
    static let quiesceRequest: UInt64 = 6 << 52 | 0x201
    static let quiesceAck: UInt64 = 7 << 52 | 0x201
    static let wakeAck: UInt64 = 7 << 52 | 0x20
    private(set) var power = Power.waitingForIOP
    private enum WakeStage {
        case awaitingHello, awaitingMap, awaitingIOPPowerAck, startingEndpoints
    }
    private var wakeStage: WakeStage?
    private var wakeMap = VPhoneRTKitEndpointMap()
    private var wakePendingEndpoints = [UInt8]()
    private(set) var syslog: VPhoneDCPSyslog?
    private(set) var afk: VPhoneDCPAFK?
    private var box = VPhoneASCMailbox()
    private var savedOutboxStatus: UInt64?
    private let customLogLimit: Int?

    init(logLimit customLogLimit: Int? = nil) throws {
        self.customLogLimit = customLogLimit
        try box.write(0x44, 4, 0x10)
    }

    // The initial series ends at power-off. Reserve the rest of the
    // trace only after the second SET_MODE reply has been accepted.
    private var additionalSwaps: Int {
        (afk?.redrawSeries ?? afk?.series)?.additionalSwaps ?? 0
    }

    private mutating func submit(_ data: UInt64, endpoint: UInt8 = 0) throws {
        // Posting a layer passes 128 AP messages including the syslog
        // acknowledgements. The hardware FIFO depth stays at 16.
        let limit = afk?.swapID == nil && afk?.previousSwap == nil ? 128 : 256 + 4 * additionalSwaps
        guard sentByAP.count < limit else { throw VPhoneT8110Error("AP mailbox trace limit reached") }
        guard try box.read(0x8110, 4) & (1 << 16) == 0 else {
            throw VPhoneT8110Error("No room for an AP mailbox message")
        }
        try box.write(0x8800, 8, data)
        try box.write(0x8808, 8, UInt64(endpoint))
        sentByAP.append(.init(endpoint: endpoint, data: data))
    }

    mutating func wake() throws {
        guard sentByAP.isEmpty, receivedByAP.isEmpty else { throw VPhoneT8110Error("Duplicate IOP wake") }
        try submit(6 << 52 | 0x220)
    }

    mutating func receiveHello() throws {
        guard receivedByAP.isEmpty else { return }
        try receive { peer, message in
            let data = message.data
            guard message.endpoint == 0, data >> 32 == 1 << 20,
                  (data & 0xFFFF) <= 12, ((data >> 16) & 0xFFFF) >= 12 else { return false }
            peer.awaitingReply = true
            return true
        }
    }

    mutating func replyToHello() throws {
        guard awaitingReply || (receivedByAP.isEmpty && box.irqLevels[2]) else { return }
        var staged = self
        try staged.receiveHello()
        guard staged.awaitingReply else { return }
        try staged.submit(2 << 52 | 12 << 16 | 12)
        staged.awaitingReply = false
        self = staged
    }

    /// Commit the FIFO pop, bitmap and acknowledgement as a unit.
    /// A different protocol message remains visible in the snapshot.
    mutating func replyToMap() throws {
        guard !receivedByAP.isEmpty, !awaitingReply, !map.complete, messagesForIOP == 0 else { return }
        try receive { peer, message in
            guard let reply = peer.map.accept(message) else { return false }
            try peer.submit(reply)
            return true
        }
    }

    var messagesForIOP: Int { box.pendingForIOP }
    var requestIRQ: Bool { box.irqLevels[0] }

    // After service discovery, all remaining automatic mailbox actions
    // consume an IOP message. The AP issues display commands at WFI.
    var needsMailboxService: Bool { afk?.service == nil || box.irqLevels[2] }

    // Only start the public RTKit services that this IOP announced.
    // Application services are requested separately after power-up.
    mutating func startSystemEndpoints() throws {
        guard map.complete, requestedSystemEndpoints == nil, messagesForIOP == 0 else { return }
        var staged = self
        let endpoints = map.endpoints.filter { [1, 2, 3, 4, 8].contains($0) }
        for ep in endpoints { try staged.submit(5 << 52 | UInt64(ep) << 32 | 2) }
        staged.requestedSystemEndpoints = endpoints
        self = staged
    }

    mutating func startDisplayEndpoint(_ endpoint: UInt8) throws {
        guard power == .online, messagesForIOP == 0, map.endpoints.contains(endpoint),
              VPhoneRTKit.Role.display.endpoints.contains(endpoint) || VPhoneDCPAFKLink(rawValue: endpoint) != nil else { return }
        let request: UInt64 = 5 << 52 | UInt64(endpoint) << 32 | 2
        guard !sentByAP.contains(.init(endpoint: 0, data: request)) else { return }
        try submit(request)
    }

    mutating func startGraphicsEndpoint(_ endpoint: UInt8) throws {
        guard power == .online, messagesForIOP == 0, map.endpoints.contains(endpoint),
              VPhoneRTKit.Role.graphics.endpoints.contains(endpoint) else { return }
        let request: UInt64 = 5 << 52 | UInt64(endpoint) << 32 | 2
        guard !sentByAP.contains(.init(endpoint: 0, data: request)) else { return }
        try submit(request)
    }

    static let agxHostNotification: UInt64 = 0x0042_0000_0000_0000

    mutating func sendGraphicsMessage(_ data: UInt64, endpoint: UInt8 = 0x20, allowMultiple: Bool = false) throws {
        let start: UInt64 = 5 << 52 | UInt64(endpoint) << 32 | 2
        guard power == .online, messagesForIOP == 0, map.endpoints.contains(endpoint),
              VPhoneRTKit.Role.graphics.endpoints.contains(endpoint),
              receivedByIOP.contains(.init(endpoint: 0, data: start)),
              (allowMultiple && endpoint == 0x21) || !sentByAP.contains(where: { $0.endpoint == endpoint }) else { return }
        try submit(data, endpoint: endpoint)
    }

    /// Accept a firmware-initiated AGX host notification on `endpoint 0x20`
    /// (`0x0042_0000_0000_0000`). Sends no AP reply.
    mutating func acceptGraphicsNotification() throws {
        guard power == .online, map.endpoints.contains(0x20),
              receivedByIOP.contains(.init(endpoint: 0, data: 5 << 52 | 0x20 << 32 | 2)) else { return }
        try receive { _, message in
            message == .init(endpoint: 0x20, data: Self.agxHostNotification)
        }
    }

    /// Accept an IOP-owned GFX crashlog buffer announcement (endpoint 1)
    /// that matches the image's built-in `_RTK_EXT_SHD_DTA` section.
    /// Sends no AP reply because the firmware owns the buffer allocation.
    mutating func acceptGFXCrashlog(builtIn: Range<UInt64>) throws {
        guard let requestedSystemEndpoints, requestedSystemEndpoints.contains(1),
              receivedByIOP.contains(.init(endpoint: 0, data: 5 << 52 | 1 << 32 | 2)),
              !receivedByAP.contains(where: { $0.endpoint == 1 }) else { return }
        try receive { _, message in
            let data = message.data
            let bytes = (data >> 44 & 0xFF) << 12
            let address = data & ((1 << 44) - 1)
            return message.endpoint == 1 && data >> 52 == 1 &&
                bytes > 0 && bytes == builtIn.upperBound - builtIn.lowerBound &&
                address.isMultiple(of: 4096) && address == builtIn.lowerBound
        }
    }

    mutating func beginAFK(_ link: VPhoneDCPAFKLink, opening: VPhoneDCPAFK.Opening = .reference) throws {
        let start: UInt64 = 5 << 52 | UInt64(link.rawValue) << 32 | 2
        guard power == .online, messagesForIOP == 0, link == .boot || opening == .reference,
              receivedByIOP.contains(.init(endpoint: 0, data: start)),
              !sentByAP.contains(where: { $0.endpoint == link.rawValue }) else { return }
        try submit(opening.rawValue, endpoint: link.rawValue)
    }

    mutating func offerAFKMemory(_ memory: VPhoneDCPServiceMemory, rings: UnsafeRawBufferPointer? = nil,
                                 series: VPhoneDCPAFK.Series = .cycle) throws {
        let ep = VPhoneDCPAFK.endpoint
        guard memory.afkBase != nil, power == .online, messagesForIOP == 0, box.irqLevels[2],
              let initMessage = receivedByIOP.first(where: { $0.endpoint == ep }),
              let opening = VPhoneDCPAFK.Opening(rawValue: initMessage.data) else { return }
        try receive { peer, message in
            var link = peer.afk ?? VPhoneDCPAFK(opening: opening, series: series)
            guard let action = link.negotiate(message, memory, rings: rings) else { return false }
            if case let .send(word) = action { try peer.submit(word, endpoint: ep) }
            peer.afk = link
            return true
        }
    }

    mutating func receiveAFK(_ rings: UnsafeMutableRawBufferPointer, mode: VPhoneDCPAFK.ReplyMode = .normal) throws {
        let start = VPhoneASCMailbox.Message(endpoint: VPhoneDCPAFK.endpoint, data: 0xA3 << 48)
        guard box.irqLevels[2], messagesForIOP == 0, receivedByIOP.contains(start) else { return }
        if mode == .notifiedWake || afk?.wakeResult != nil, box.pendingForAP != 1 { return }
        try receive { peer, message in
            // No fallible operation after the RX cursor is committed.
            peer.afk?.receive(message, rings, mode: mode) == true
        }
    }

    mutating func beginRedraw(_ total: VPhoneDCPAFK.Series) -> Bool {
        messagesForIOP == 0 && box.pendingForAP == 0 && afk?.beginRedraw(total) == true
    }

    mutating func sendAFK(_ op: VPhoneDCPAFK.Operation, in rings: UnsafeMutableRawBufferPointer,
                          layer: VPhoneDCPBootLayer? = nil, repeatIRQ: Bool = false,
                          hpdCheck: VPhoneDCPAFK.HPDCheck? = nil) throws -> Bool {
        guard afk?.canPost(op, hpdCheck: hpdCheck) == true, messagesForIOP == 0, !box.irqLevels[2] else { return false }
        var staged = self
        try staged.submit(0xA2 << 48, endpoint: VPhoneDCPAFK.endpoint)
        guard staged.afk?.post(op, in: rings, layer: layer, repeatIRQ: repeatIRQ, hpdCheck: hpdCheck) == true else { return false }
        self = staged
        return true
    }

    /// The opening word is specific to this observation. Do not treat
    /// its upper bits as a memory address or a negotiated ABI version.
    mutating func offerDisplayMemory(_ memory: VPhoneDCPServiceMemory) throws {
        guard power == .online, let base = memory.iomfbBase, box.irqLevels[2] else { return }
        try receive { peer, message in
            guard message == .init(endpoint: 55, data: 0xD30100),
                  peer.receivedByIOP.contains(.init(endpoint: 0, data: 5 << 52 | 55 << 32 | 2)),
                  !peer.sentByAP.contains(where: { $0.endpoint == 55 }) else { return false }
            try peer.submit(base << 16 | 0x40, endpoint: 55)
            return true
        }
    }

    mutating func sendDisplayCommand(_ command: VPhoneDCPCommand, _ memory: VPhoneDCPServiceMemory,
                                     _ bytes: UnsafeMutableRawBufferPointer) throws {
        guard power == .online, let base = memory.iomfbBase, box.irqLevels[2], messagesForIOP == 0 else { return }
        try receive { peer, message in
            guard message.endpoint == 55, message.data & 0xFFFF == 0x101,
                  peer.receivedByIOP.contains(.init(endpoint: 55, data: base << 16 | 0x40)),
                  !peer.sentByAP.contains(.init(endpoint: 55, data: command.word)) else { return false }
            try peer.submit(command.word, endpoint: 55)
            return command.install(in: bytes)
        }
    }

    // A transport ACK releases the slot. The return value in memory
    // and the firmware log determine what happened to the operation.
    mutating func receiveDisplayAck(_ command: VPhoneDCPCommand) throws {
        try receive { peer, message in
            message == .init(endpoint: 55, data: 0x242) &&
                peer.receivedByIOP.contains(.init(endpoint: 55, data: command.word)) &&
                !peer.receivedByAP.contains(message)
        }
    }

    /// Dequeue a message only if its handler accepts it and any response
    /// fits. An unsupported message stays at the head for the observation.
    private mutating func receive(_ handle: (inout Self, VPhoneASCMailbox.Message) throws -> Bool) throws {
        guard box.irqLevels[2] else { return }
        var staged = self
        let data = try staged.box.read(0x8830, 8)
        let ep = try UInt8(staged.box.read(0x8838, 8))
        let message = VPhoneASCMailbox.Message(endpoint: ep, data: data)
        guard try handle(&staged, message) else { return }
        staged.receivedByAP.append(message)
        self = staged
    }

    mutating func replyToBuffer(_ memory: VPhoneDCPServiceMemory) throws {
        guard let requestedSystemEndpoints else { return }
        try receive { peer, message in
            let ep = message.endpoint
            guard requestedSystemEndpoints.contains(ep),
                  peer.receivedByIOP.contains(.init(endpoint: 0, data: 5 << 52 | UInt64(ep) << 32 | 2)),
                  !peer.receivedByAP.contains(where: { $0.endpoint == ep }),
                  let action = memory.action(message) else { return false }
            if case let .reply(word) = action { try peer.submit(word, endpoint: ep) }
            return true
        }
    }

    mutating func acknowledgeIOReport() throws {
        try receive { peer, message in
            guard message.endpoint == 4, message.data == 12 << 52 || message.data == 8 << 52,
                  peer.receivedByIOP.contains(where: { $0.endpoint == 4 && $0.data >> 52 == 1 }) else { return false }
            try peer.submit(message.data, endpoint: message.endpoint)
            return true
        }
    }

    mutating func advancePower() throws {
        guard power != .online, map.complete, requestedSystemEndpoints != nil, messagesForIOP == 0 else { return }
        try receive { peer, message in
            let apOn = VPhoneASCMailbox.Message(endpoint: 0, data: 11 << 52 | 0x20)
            switch peer.power {
            case .waitingForIOP:
                guard message == .init(endpoint: 0, data: 7 << 52 | 0x20),
                      peer.receivedByIOP.first == .init(endpoint: 0, data: 6 << 52 | 0x220) else { return false }
                try peer.submit(apOn.data)
                peer.power = .waitingForAP
            case .waitingForAP:
                guard message == apOn, peer.receivedByIOP.contains(apOn) else { return false }
                peer.power = .online
            case .online, .quiesced: return false
            }
            return true
        }
    }

    mutating func requestQuiesce() throws {
        guard power == .online, messagesForIOP == 0,
              !sentByAP.contains(.init(endpoint: 0, data: Self.quiesceRequest)) else { return }
        try submit(Self.quiesceRequest)
    }

    mutating func acceptQuiesceAck() throws {
        guard power == .online,
              receivedByIOP.contains(.init(endpoint: 0, data: Self.quiesceRequest)) else { return }
        try receive { peer, message in
            guard message == .init(endpoint: 0, data: Self.quiesceAck) else { return false }
            peer.power = .quiesced
            return true
        }
    }

    mutating func beginWakeHandshake() throws {
        guard power == .quiesced, wakeStage == nil, messagesForIOP == 0 else {
            throw VPhoneT8110Error("Invalid ASC state for post-quiesce wake handshake")
        }
        wakeMap = VPhoneRTKitEndpointMap()
        wakePendingEndpoints = []
        wakeStage = .awaitingHello
    }

    mutating func advanceWakeHandshake(endpoints: [UInt8]) throws {
        guard let stage = wakeStage, power == .quiesced, messagesForIOP == 0 else { return }
        if stage == .startingEndpoints {
            if let next = wakePendingEndpoints.first {
                try submit(5 << 52 | UInt64(next) << 32 | 2)
                wakePendingEndpoints.removeFirst()
            } else {
                power = .online
                wakeStage = nil
            }
            return
        }
        guard box.irqLevels[2] else { return }
        switch stage {
        case .awaitingHello:
            try receive { peer, message in
                let data = message.data
                guard message.endpoint == 0, data >> 32 == 1 << 20,
                      (data & 0xFFFF) <= 12, ((data >> 16) & 0xFFFF) >= 12 else { return false }
                try peer.submit(2 << 52 | 12 << 16 | 12)
                peer.wakeStage = .awaitingMap
                return true
            }
        case .awaitingMap:
            try receive { peer, message in
                guard let reply = peer.wakeMap.accept(message) else { return false }
                try peer.submit(reply)
                if peer.wakeMap.complete { peer.wakeStage = .awaitingIOPPowerAck }
                return true
            }
        case .awaitingIOPPowerAck:
            try receive { peer, message in
                guard message == .init(endpoint: 0, data: Self.wakeAck) else { return false }
                peer.wakePendingEndpoints = endpoints.filter { peer.wakeMap.endpoints.contains($0) }
                if let first = peer.wakePendingEndpoints.first {
                    try peer.submit(5 << 52 | UInt64(first) << 32 | 2)
                    peer.wakePendingEndpoints.removeFirst()
                    peer.wakeStage = .startingEndpoints
                } else {
                    peer.power = .online
                    peer.wakeStage = nil
                }
                return true
            }
        case .startingEndpoints:
            break
        }
    }

    mutating func configureSyslog(_ memory: VPhoneDCPServiceMemory) throws {
        guard power == .waitingForAP, let base = memory.syslogBase else { return }
        try receive { peer, message in
            guard message.endpoint == 2,
                  peer.receivedByIOP.contains(.init(endpoint: 0, data: 5 << 52 | 2 << 32 | 2)),
                  peer.receivedByIOP.contains(.init(endpoint: 0, data: 11 << 52 | 0x20)) else { return false }
            if peer.syslog == nil {
                guard let log = VPhoneDCPSyslog(setup: message.data) else { return false }
                peer.syslog = log
            } else {
                let pages = UInt64(VPhoneDCPSyslog.byteCount >> 12)
                guard message.data == 1 << 52 | pages << 44,
                      !peer.sentByAP.contains(where: { $0.endpoint == 2 }) else { return false }
                try peer.submit(message.data | base, endpoint: 2)
            }
            return true
        }
    }

    mutating func collectSyslog(_ bytes: UnsafeRawBufferPointer) throws {
        guard syslog != nil, messagesForIOP < 16 else { return }
        try receive { peer, message in
            guard message.endpoint == 2,
                  peer.receivedByIOP.contains(where: { $0.endpoint == 2 && $0.data >> 52 == 1 }),
                  peer.syslog?.capture(message.data, from: bytes) == true else { return false }
            try peer.submit(message.data, endpoint: message.endpoint)
            return true
        }
    }

    mutating func access(_ pending: VPhoneASCIOP.Pending) -> UInt64? {
        // A two-swap shutdown can cross 1024 accesses while acknowledging
        // syslog records. It has no third-swap IRQ to select the longer log.
        let extended = afk?.repeatIRQ == true || afk?.phase == .requestingOff || afk?.offResult != nil
        let limit = customLogLimit ?? (extended ? 2048 + 32 * additionalSwaps : 1024)
        guard log.count < limit else { return nil }
        let offset = pending.offset, width = pending.width
        let result: UInt64
        do {
            if offset == 0x8114 {
                // The idle/quiesce path saves the AP outbox status before
                // sleep and writes the same word back on wake. Queue head/tail
                // pointers (bits 8..15) remain hardware-owned and may advance
                // when IOP_PWR_ACK(0x201) is sent and drained while quiescing.
                let current = try box.read(offset, width)
                if let store = pending.store {
                    let pointersMatch = store == current ||
                        (power == .quiesced && (store & ~0xFF00) == (current & ~0xFF00))
                    guard store == savedOutboxStatus, pointersMatch, store & 0x40000 == 0 else { return nil }
                    try box.write(offset, width, store & 1)
                    savedOutboxStatus = nil
                } else {
                    savedOutboxStatus = current
                }
                result = current
            } else if let store = pending.store {
                try box.writeIOP(offset, width, store)
                result = store
            } else {
                // A payload read latches the head only. Record delivery
                // after the matching endpoint read has committed the pop.
                let latched = box.readingByIOP
                result = try box.readIOP(offset, width)
                if let latched, box.readingByIOP == nil { receivedByIOP.append(latched) }
            }
        } catch { return nil }
        log.append(.init(offset: offset, width: width, store: pending.store != nil, value: result))
        return result
    }

    struct Pair: Encodable {
        let offset: UInt64
        let first, second: UInt64?
    }

    /// Stage both halves locally. A rejected second write leaves the
    /// original FIFO and access log unchanged.
    mutating func transfer(_ pair: Pair) -> (UInt64, UInt64)? {
        guard (pair.first == nil) == (pair.second == nil),
              pair.offset == (pair.first == nil ? 0x4810 : 0x4820) else { return nil }
        var staged = self
        guard let first = staged.access(.init(offset: pair.offset, width: 8, store: pair.first)),
              let second = staged.access(.init(offset: pair.offset + 8, width: 8, store: pair.second)) else { return nil }
        self = staged
        return (first, second)
    }

    func pendingMessages() throws -> [VPhoneASCMailbox.Message] {
        var snapshot = box
        var messages = [VPhoneASCMailbox.Message]()
        while snapshot.irqLevels[2] {
            let data = try snapshot.read(0x8830, 8)
            let endpoint = try snapshot.read(0x8838, 8)
            messages.append(.init(endpoint: UInt8(endpoint), data: data))
        }
        return messages
    }
}

struct VPhoneASCPair {
    let first, second, base: UInt32
    let store: Bool

    /// Accept only the zero-offset 64-bit pair form with no writeback.
    init?(word: UInt32, syndrome: UInt64) {
        guard syndrome & ~UInt64(64) == 0x9200_0006,
              word & 0xFFBF_8000 == 0xA900_0000 else { return nil }
        first = word & 31
        second = word >> 10 & 31
        base = word >> 5 & 31
        store = word & (1 << 22) == 0
        // The DCP receive form loads X8 and X9 through X8. Read the
        // effective address before either destination is written.
        guard store == (syndrome & 64 != 0), first != second, !store || (base != first && base != second),
              first != 31, second != 31, base != 31 else { return nil }
    }
}
