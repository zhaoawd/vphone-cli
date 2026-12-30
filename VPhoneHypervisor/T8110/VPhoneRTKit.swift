/// AP view of an ordered RTKit endpoint advertisement. The last flag
/// occupies bit 51 and the page number bits 34:32. Do not interpret any
/// reserved bits or acknowledge a page after the final one.
struct VPhoneRTKitEndpointMap: Equatable, Encodable {
    private(set) var pages = [UInt32]()
    private(set) var complete = false
    private(set) var endpoints = [UInt8]()

    mutating func accept(_ message: VPhoneASCMailbox.Message) -> UInt64? {
        let word = message.data
        let page = Int((word >> 32) & 7)
        let last = word & (1 << 51) != 0
        guard !complete, message.endpoint == 0, word >> 52 == 8,
              (word >> 35) & 0xFFFF == 0, page == pages.count,
              last || page < 7 else { return nil }
        let bitmap = UInt32(truncatingIfNeeded: word)
        pages.append(bitmap)
        complete = last
        for bit in 0 ..< 32 where bitmap & (1 << bit) != 0 {
            endpoints.append(UInt8(page * 32 + bit))
        }
        return UInt64(8) << 52 | UInt64(page) << 32 | (last ? 1 << 51 : 1)
    }
}

/// Explicit lab profile for the public RTKit 11/12 management messages.
/// This endpoint set is deliberately small. It does not boot RTKit firmware.
struct VPhoneRTKit {
    enum StorageProfile { case management, endpoint1 }

    enum Role: String, CaseIterable, Encodable {
        case graphics = "gfx-asc", display = "dcp", storage = "ans"

        var endpoints: [UInt8] {
            switch self {
            case .graphics: [0x20, 0x21]
            case .display: [0x20, 0x37]
            case .storage: []
            }
        }
    }

    enum Request: Equatable {
        case initialize(UInt64)
        case doorbell(UInt16)
        case firmwareControl
        case display(VPhoneASCMailbox.Message)
    }

    private enum Phase: Equatable {
        case hello, map(Int), online
    }

    let role: Role
    let storageProfile: StorageProfile
    private var pendingIOPPower = false
    private var phase = Phase.hello
    private(set) var iopPower: UInt16 = 0
    private(set) var apPower: UInt16 = 0
    private var initialized = false
    private(set) var version: UInt16?
    private(set) var started = Set<UInt8>()
    var endpointMapAcknowledged: Bool { phase == .online }
    // In the optional storage experiment the controller also waits for
    // STARTEP. This is a diagnostic dependency, not a measured timing.
    var ready: Bool {
        endpointMapAcknowledged && iopPower == 0x20 && apPower == 0x20 &&
            (storageProfile == .management || started.contains(0x20))
    }
    var canNotify: Bool { role == .graphics && ready && initialized && started.contains(0x20) }
    // Retain the synthetic 11...12 GFX and ANS controls. D16AP 24A437
    // DCP and both isolated G14P images offered only 12. VPhoneGFXFIFO
    // checks that narrower offer separately from this synthetic peer.
    private var minimumVersion: UInt16 { role == .display ? 12 : 11 }
    var hello: UInt64 { 1 << 52 | 12 << 16 | UInt64(minimumVersion) }

    init(_ role: Role, storageProfile: StorageProfile = .management) {
        self.role = role
        self.storageProfile = role == .storage ? storageProfile : .management
    }

    mutating func reset() { self = Self(role, storageProfile: storageProfile) }

    private var endpoints: [UInt8] { storageProfile == .endpoint1 ? [0x20] : role.endpoints }
    private var lastPage: Int { endpoints.isEmpty ? 0 : 1 }

    private func map(_ page: Int) -> UInt64 {
        var value = UInt64(8) << 52 | UInt64(page) << 32
        if page == lastPage { value |= 1 << 51 }
        if page == 0 { value |= 1 }
        for ep in endpoints where ep / 32 == page { value |= 1 << (ep % 32) }
        return value
    }

    mutating func manage(_ word: UInt64) throws -> UInt64? {
        let type = word >> 52
        let body = word & ((1 << 52) - 1)
        let unsupported = VPhoneT8110Error("Unsupported \(role.rawValue) RTKit message 0x\(String(word, radix: 16))")
        switch type {
        case 2: // HELLO_REPLY
            let choice = UInt16(truncatingIfNeeded: body)
            guard phase == .hello, (minimumVersion ... 12).contains(choice), body >> 16 == choice else { throw unsupported }
            version = choice
            phase = .map(0)
            return map(0)
        case 3: return 4 << 52 | body
        case 5:
            let ep = UInt8(truncatingIfNeeded: body >> 32)
            guard phase == .online, endpoints.contains(ep), body == UInt64(ep) << 32 | 2 else {
                throw unsupported
            }
            started.insert(ep)
            return nil
        case 6: // IOP power
            guard body == 0x220 || body == 0x20 || body == 0 else { throw unsupported }
            if body == 0 {
                reset()
            } else if storageProfile == .endpoint1, phase == .hello || pendingIOPPower {
                pendingIOPPower = true
                return nil
            } else {
                pendingIOPPower = false
                iopPower = 0x20
            }
            return 7 << 52 | UInt64(iopPower)
        case 8:
            guard case let .map(page) = phase else { throw unsupported }
            let last = page == lastPage
            let expected = UInt64(page) << 32 | (last ? 1 << 51 : 1)
            guard body == expected else { throw unsupported }
            if last {
                phase = .online
                if pendingIOPPower {
                    pendingIOPPower = false
                    iopPower = 0x20
                    return 7 << 52 | UInt64(iopPower)
                }
                return nil
            }
            phase = .map(page + 1)
            return map(page + 1)
        case 11: // AP power
            guard phase == .online, body == 0x20 || body == 0 else { throw unsupported }
            apPower = UInt16(body)
            return word
        default: throw unsupported
        }
    }

    mutating func request(_ message: VPhoneASCMailbox.Message) throws -> Request {
        guard ready, started.contains(message.endpoint) else {
            throw VPhoneT8110Error("RTKit endpoint \(message.endpoint) is not active")
        }
        if role == .display { return .display(message) }
        guard role == .graphics else { throw VPhoneT8110Error("Unsupported ANS application message") }
        let body = message.data & ((1 << 48) - 1)
        switch (message.endpoint, message.data >> 48) {
        case (0x20, 0x81) where !initialized && body != 0 && body < (1 << 44):
            initialized = true
            return .initialize(body)
        case (0x21, 0x83) where initialized && body <= UInt16.max:
            return .doorbell(UInt16(body))
        case (0x21, 0x84) where initialized && body == 0:
            return .firmwareControl
        default: throw VPhoneT8110Error("Unsupported AGX notification or initialization order")
        }
    }
}
