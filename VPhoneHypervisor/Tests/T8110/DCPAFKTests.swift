import Foundation

func testAFKBuffer(_ online: VPhoneASCFIFOTrace, _ memory: VPhoneDCPServiceMemory, _ base: UInt64) throws {
    typealias Pair = VPhoneASCFIFOTrace.Pair
    let read = Pair(offset: 0x4810, first: nil, second: nil)
    let ack = Pair(offset: 0x4820, first: 0x00A0_0000_0000_0100, second: 35)
    let request = Pair(offset: 0x4820, first: 0x0089_0000_0200_CAFE, second: 35)
    var peer = online
    try peer.startDisplayEndpoint(35)
    try check(peer.transfer(read)?.0 == 0x0050_0023_0000_0002)
    var boot = peer
    try boot.beginAFK(.boot, opening: .iBoot)
    try boot.beginAFK(.boot)
    try check(boot.messagesForIOP == 1 && boot.transfer(read)?.0 == 0x0080_0000_0000_0008)
    try check(boot.transfer(ack) != nil)
    try boot.offerAFKMemory(memory)
    try check(boot.afk?.opening == .iBoot && boot.afk?.phase == .awaitingBuffer)
    var system = online
    try system.startDisplayEndpoint(32)
    try check(system.transfer(read)?.0 == 0x0050_0020_0000_0002)
    try system.beginAFK(.system, opening: .iBoot)
    try check(system.messagesForIOP == 0)
    try peer.beginAFK(.boot)
    var early = peer
    try check(early.transfer(ack) != nil)
    try early.offerAFKMemory(memory)
    try check(try early.pendingMessages().count == 1 && early.afk == nil)
    try check(peer.transfer(read)?.0 == 0x0080_0000_0000_0000)
    for packet in [request, Pair(offset: 0x4820, first: ack.first, second: 32),
                   Pair(offset: 0x4820, first: 0x00A0_0000_0000_0101, second: 35)] {
        var bad = peer
        try check(bad.transfer(packet) != nil)
        try bad.offerAFKMemory(memory)
        try check(try bad.pendingMessages().count == 1 && bad.afk == nil)
    }
    try check(peer.transfer(ack) != nil)
    try peer.offerAFKMemory(memory)
    try check(try peer.pendingMessages().isEmpty && peer.afk?.phase == .awaitingBuffer && peer.messagesForIOP == 0)
    try check(peer.afk?.opening == .reference)
    for word: UInt64 in [ack.first!, 0x0089_0000_0000_CAFE, 0x0089_0000_01FF_CAFE,
                         0x0089_0000_0201_CAFE, 0x0089_0001_0200_CAFE] {
        var bad = peer
        try check(bad.transfer(.init(offset: 0x4820, first: word, second: 35)) != nil)
        try bad.offerAFKMemory(memory)
        try check(try bad.pendingMessages().count == 1 && bad.afk?.tag == nil && bad.messagesForIOP == 0)
    }
    try check(peer.transfer(request) != nil)
    try peer.offerAFKMemory(memory)
    try check(peer.afk?.phase == .offered && peer.afk?.tag == 0xCAFE && peer.messagesForIOP == 1)
    try check(peer.transfer(read)?.0 == 0x00A1_0000_0000_0000 | base && peer.receivedByIOP.last?.endpoint == 35)
    try testAFKRings(peer, memory)
    try check(peer.transfer(request) != nil)
    try peer.offerAFKMemory(memory)
    try check(try peer.pendingMessages().count == 1 && peer.messagesForIOP == 0)
}

private func testAFKRings(_ ready: VPhoneASCFIFOTrace, _ memory: VPhoneDCPServiceMemory) throws {
    let tx: UInt64 = 0x008A_0000_0100_CAFE
    let rx: UInt64 = 0x008B_0100_0100_CAFE
    func post(_ word: UInt64, to peer: inout VPhoneASCFIFOTrace, in buffer: Data) throws {
        try check(peer.transfer(.init(offset: 0x4820, first: word, second: 35)) != nil)
        try buffer.withUnsafeBytes { try peer.offerAFKMemory(memory, rings: $0) }
    }
    var shared = Data(count: 32768)
    shared.putLE(UInt32(16384 - 192), at: 0)
    shared.putLE(UInt32(16384 - 384), at: 16384)
    for word in [tx ^ 1, tx | (1 << 32), tx | (1 << 25), 0x008A_FFFF_0100_CAFE,
                 0x008B_0000_0000_CAFE, 0x008A_0000_0001_CAFE, 0x008C_0000_0100_CAFE] {
        var bad = ready
        try post(word, to: &bad, in: shared)
        try check(try bad.pendingMessages().count == 1 && bad.afk?.tx == nil && bad.afk?.rx == nil)
    }
    for (offset, value): (Int, UInt32) in [(0, 0), (0, .max), (0, 16384 - 191), (0, 16384 - 3 * 256),
                                           (64, 1), (128, 16384), (128, 64)] {
        var bytes = shared
        bytes.putLE(value, at: offset)
        var bad = ready
        try post(tx, to: &bad, in: bytes)
        try check(try bad.pendingMessages().count == 1 && bad.afk?.tx == nil && bad.messagesForIOP == 0)
    }
    var short = ready
    try post(tx, to: &short, in: shared.dropLast())
    try check(try short.pendingMessages().count == 1 && short.afk?.tx == nil)
    var first = ready
    try post(tx, to: &first, in: shared)
    try check(first.afk?.tx?.blockSize == 64 && first.afk?.rx == nil && first.messagesForIOP == 0)
    for word in [tx, rx ^ (1 << 40), rx ^ 1] {
        var bad = first
        try post(word, to: &bad, in: shared)
        try check(try bad.pendingMessages().count == 1 && bad.afk?.rx == nil && bad.messagesForIOP == 0)
    }
    var changed = shared
    changed.putLE(UInt32(64), at: 128)
    try post(rx, to: &first, in: changed)
    try check(try first.pendingMessages().count == 1 && first.afk?.rx == nil && first.messagesForIOP == 0)
    for pair in [[tx, rx], [rx, tx]] {
        var link = ready
        for word in pair { try post(word, to: &link, in: shared) }
        try check(link.afk?.phase == .starting && link.afk?.tx?.offset == 0 && link.afk?.rx?.offset == 16384)
        try check(link.afk?.tx?.capacity == 16192 && link.afk?.rx?.blockSize == 128 && link.afk?.rx?.capacity == 16000)
        try check(try link.pendingMessages().isEmpty && link.messagesForIOP == 1)
        try check(link.transfer(.init(offset: 0x4810, first: nil, second: nil))?.0 == 0x00A3_0000_0000_0000)
        try testAFKDiscovery(link, shared)
        try post(tx, to: &link, in: shared)
        try check(try link.pendingMessages().count == 1 && link.messagesForIOP == 0)
    }
}

private func testAFKDiscovery(_ starting: VPhoneASCFIFOTrace, _ shared: Data) throws {
    let ack: UInt64 = 0x0086_0000_0000_0000
    let receive: UInt64 = 0x0085_0000_0100_0000
    let ring = 16384
    let record = ring + 384
    var buffer = shared
    buffer.putLE(UInt32(256), at: ring + 256)
    for (index, value): (Int, UInt32) in [
        (0, 0x2050_4F49), (4, 116), (8, 7), (12, 0), (16, 0x0001_F000), (20, 108),
        (72, 0xD3), (76, 0x8100_0002), (80, 0x0900_000C), (96, 0x0400_0040),
        (100, 3), (108, 0x0900_000F), (128, 0x8B00_0001),
    ] { buffer.putLE(value, at: record + index) }
    for (index, name) in [(40, "disp0-service"), (84, "interface-id"), (112, "ep-has-desc-mgr")] {
        let start = record + index
        buffer.replaceSubrange(start ..< start + name.utf8.count, with: name.utf8)
    }
    // The fixed name slot and the property key can have nonzero padding.
    buffer[record + 60] = 0xFE
    buffer[record + 127] = 0xCD
    func post(_ word: UInt64, to peer: inout VPhoneASCFIFOTrace, in data: inout Data) throws {
        try check(peer.transfer(.init(offset: 0x4820, first: word, second: 35)) != nil)
        try data.withUnsafeMutableBytes { try peer.discoverAFK($0) }
    }
    var early = starting
    let initial = buffer
    try testAFKIBootAnnouncement(Data(buffer[record + 40 ..< record + 132]))
    try post(receive, to: &early, in: &buffer)
    try check(try early.pendingMessages().count == 1 && buffer == initial)
    var ready = starting
    try post(ack, to: &ready, in: &buffer)
    try check(try ready.pendingMessages().isEmpty && ready.afk?.phase == .started && buffer == initial)
    var wrongCursor = ready
    try post(receive ^ 0x40_0000, to: &wrongCursor, in: &buffer)
    try check(try wrongCursor.pendingMessages().count == 1 && buffer == initial)
    for (index, value): (Int, UInt32) in [
        (ring, 16192), (ring + 128, 1), (ring + 128, 256), (ring + 256, 128),
        (ring + 256, 16000), (ring + 256, .max), (record, 0), (record + 4, .max),
        (record + 4, 115), (record + 12, 4), (record + 20, 107), (record + 40, 0),
        (record + 72, 0), (record + 76, 0x8100_0003), (record + 80, 0x09FF_FFFF),
        (record + 96, 0x0400_0020), (record + 112, 0), (record + 128, 0x0B00_0001),
        (record + 128, 0x8B00_0002),
    ] {
        var bad = ready
        var bytes = initial
        bytes.putLE(value, at: index)
        let before = bytes
        try post(receive, to: &bad, in: &bytes)
        try check(try bad.pendingMessages().count == 1 && bytes == before && bad.afk?.service == nil)
    }
    try post(receive, to: &ready, in: &buffer)
    try check(try ready.pendingMessages().isEmpty && ready.afk?.phase == .announced)
    try check(ready.afk?.service?.name == "disp0-service" && ready.afk?.service?.channel == 7)
    try check(ready.afk?.service?.interfaceID == 3 && ready.afk?.service?.hasDescriptorManager == true)
    var expected = initial
    expected.putLE(UInt32(256), at: ring + 128)
    try check(buffer == expected && ready.messagesForIOP == 0)
    try post(receive, to: &ready, in: &buffer)
    try check(try ready.pendingMessages().count == 1 && buffer == expected)
}

private func testAFKIBootAnnouncement(_ payload: Data) throws {
    typealias Service = VPhoneDCPAFK.Service
    func parse(_ body: Data, _ opening: VPhoneDCPAFK.Opening = .iBoot) -> Service? {
        Service(.init(channel: 19, type: 0, body: body, next: 192), opening: opening)
    }
    var body = Data(count: 40)
    body[0] = 2
    body.putLE(UInt32(payload.count), at: 16)
    body[20] = 4
    body[22] = 0x30
    body += payload
    try check(parse(body)?.channel == 19 && parse(body)?.interfaceID == 3 && parse(body)?.name == "disp0-service")
    try check(parse(body, .reference) == nil && parse(body.dropLast()) == nil)
    for field in [0, 16, 20, 21, 22, 23, 40, 72, 128] {
        var bad = body
        bad[field] ^= 2
        try check(parse(bad) == nil)
    }
}
