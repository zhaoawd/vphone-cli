/// AP test peer. Run the documented management sequence through the same
/// MMIO path that a CPU uses. The controller never reads expected replies.
struct VPhoneRTKitDiagnostic {
    struct Report: Encodable {
        let controller: String
        let version: UInt16
        let endpoints: [UInt8]
    }

    private let bus: VPhoneD16Bus
    private let role: VPhoneRTKit.Role
    private let base: UInt64

    init(_ bus: VPhoneD16Bus, _ role: VPhoneRTKit.Role) throws {
        guard let device = bus.board.devices[role.rawValue] else { throw VPhoneT8110Error("Missing ASC") }
        self.bus = bus
        self.role = role
        base = device.base
    }

    func send(_ data: UInt64, endpoint: UInt8 = 0) throws {
        guard try bus.read(base + 0x8110, size: 4) & (1 << 16) == 0 else {
            throw VPhoneT8110Error("ASC inbox full")
        }
        try bus.write(base + 0x8800, size: 8, value: data)
        try bus.write(base + 0x8808, size: 8, value: UInt64(endpoint))
    }

    func receive() throws -> VPhoneASCMailbox.Message {
        guard try bus.read(base + 0x8114, size: 4) & (1 << 17) == 0 else {
            throw VPhoneT8110Error("No pending ASC message")
        }
        let data = try bus.read(base + 0x8830, size: 8)
        let ep = try bus.read(base + 0x8838, size: 8)
        return .init(endpoint: UInt8(truncatingIfNeeded: ep), data: data)
    }

    private func expect(_ type: UInt64) throws -> UInt64 {
        let response = try receive()
        guard response.endpoint == 0, response.data >> 52 == type else {
            throw VPhoneT8110Error("Unexpected \(role.rawValue) management response")
        }
        return response.data & ((1 << 52) - 1)
    }

    func start() throws -> Report {
        try bus.activate(role)
        try bus.write(base + 0x44, size: 4, value: 0)
        try bus.write(base + 0x44, size: 4, value: 16)
        let hello = try expect(1)
        let minimum = UInt16(truncatingIfNeeded: hello)
        let maximum = UInt16(truncatingIfNeeded: hello >> 16)
        let version = min(12, maximum)
        guard version >= max(11, minimum) else { throw VPhoneT8110Error("Incompatible RTKit version") }
        try send(6 << 52 | 0x220)
        guard try expect(7) == 0x20 else { throw VPhoneT8110Error("IOP power mismatch") }
        try send(2 << 52 | UInt64(version) << 16 | UInt64(version))
        var endpoints = [UInt8]()
        for page in 0 ..< 8 {
            let map = try expect(8)
            let last = map & (1 << 51) != 0
            guard (map >> 32) & 7 == page, last || page < 7 else { throw VPhoneT8110Error("Invalid endpoint map") }
            for bit in 0 ..< 32 where (page != 0 || bit != 0) && map & (1 << bit) != 0 {
                endpoints.append(UInt8(page * 32 + bit))
            }
            try send(8 << 52 | UInt64(page) << 32 | (last ? 1 << 51 : 1))
            if last { break }
        }
        for ep in endpoints { try send(5 << 52 | UInt64(ep) << 32 | 2) }
        try send(11 << 52 | 0x20)
        guard try expect(11) == 0x20 else { throw VPhoneT8110Error("AP power mismatch") }
        return Report(controller: role.rawValue, version: version, endpoints: endpoints)
    }
}
