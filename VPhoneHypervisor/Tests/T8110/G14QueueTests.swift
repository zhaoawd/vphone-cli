import Foundation

private func bytes<T: FixedWidthInteger>(_ value: T) -> Data {
    var little = value.littleEndian
    return withUnsafeBytes(of: &little) { Data($0) }
}

private func message(_ head: UInt32, kind: UInt32 = 1, new: UInt32 = 0) -> Data {
    var data = bytes(kind)
    data += bytes(UInt64(0x1000))
    data += bytes(head) + bytes(UInt32(17)) + bytes(new)
    data += bytes(UInt64(42)) + Data(repeating: 0, count: 32)
    return data
}

func testG14Queue() throws {
    // Non-contiguous snapshot. The consumer wraps from slot 3 to 0.
    var ram = Data(repeating: 0, count: 0x8000)
    func put<T: FixedWidthInteger>(_ offset: Int, _ value: T) {
        ram.replaceSubrange(offset ..< offset + MemoryLayout<T>.size, with: bytes(value))
    }
    put(0x1000, UInt64(0x2000))
    put(0x1008, UInt64(0x3000))
    put(0x2000, UInt32(3))
    put(0x2030, UInt32(0))
    put(0x2040, UInt32(2))
    put(0x2050, UInt32(4))
    put(0x3018, UInt64(0x4000))
    put(0x3000, UInt64(0x5000))
    put(0x3008, UInt64(0x6000))
    put(0x4000, UInt32(4))
    put(0x4004, UInt64(0x7000))
    put(0x400C, UInt32(512))
    put(0x4010, UInt32(13))
    put(0x5000, UInt32(1))
    put(0x6000, UInt32(0xF00D))
    put(0x7000, UInt32(256))
    let read: VPhoneG14Queue.Reader = { address, count in
        guard address <= ram.count - count else { throw VPhoneT8110Error("Missing data") }
        return ram[Int(address) ..< Int(address) + count]
    }
    var queue = VPhoneG14Queue()
    let result = try queue.decode(message(1, new: 1), read: read)
    try check(result.type == .render && result.head == 1 && result.consumer == 3)
    try check(result.work.map(\.kind) == [.barrier, .render])
    try check(result.work[0].barrier?.expected == 512 && result.work[0].barrier?.current == 256)
    try check(result.work[0].barrier?.event == 13)
    let capture = VPhoneG14Capture(version: 1, layout: "asahi-g14-13.2", messages: [message(1, new: 1), message(2)],
                                 regions: [.init(address: 0x2002, data: ram[0x2002...]),
                                           .init(address: 0x1000, data: ram[0x1000 ..< 0x2002])])
    let roundTrip = try JSONDecoder().decode(VPhoneG14Capture.self, from: JSONEncoder().encode(capture))
    let decoded = try roundTrip.decode()
    try check(decoded.count == 2 && decoded[0].work.count == 2 && decoded[1].work.count == 1)
    var wrong = capture
    wrong.layout = "24A437"
    try rejects { _ = try wrong.decode() }
    var overlap = capture
    overlap.regions.append(.init(address: 0x1000, data: Data([0])))
    try rejects { _ = try overlap.decode() }
    var truncated = capture
    truncated.regions[0] = .init(address: 0x2003, data: ram[0x2003...])
    try rejects { _ = try truncated.decode() }
    try check(try queue.decode(message(1), read: read).work.isEmpty)
    try rejects { _ = try queue.decode(message(4), read: read) }
    try rejects { _ = try queue.decode(message(2), read: { _, _ in Data() }) }
    let unknown = try queue.decode(message(2), read: read)
    try check(unknown.work.count == 1 && unknown.work.first?.kind == .unknown)
    try check(unknown.work.first?.id == 0xF00D)
    try rejects { _ = try queue.decode(message(1, kind: 99), read: read) }
    try rejects { _ = try queue.decode(message(1).prefix(48), read: read) }
    put(0x2050, UInt32.max)
    try rejects { _ = try queue.decode(message(1), read: read) }
}
