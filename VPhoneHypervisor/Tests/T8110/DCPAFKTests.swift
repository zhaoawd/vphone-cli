import Foundation

func testDCPBootLayer(_ board: VPhoneD16Board, _ memory: VPhoneDCPServiceMemory) throws {
    let start = memory.reportBase + UInt64(memory.mappedSize)
    let dcp = board.dartMappers["mapper-dcp"], display = board.dartMappers["mapper-disp0"]
    func layer(_ address: UInt64, _ width: UInt32 = 1080, _ height: UInt32 = 2340) throws -> VPhoneDCPBootLayer {
        try VPhoneDCPBootLayer(address: address, width: width, height: height, dcp: dcp, display: display)
    }
    let valid = try layer(start)
    try check(valid.surface.stride == 4352 && valid.mappedBytes == 0x9B_8000)
    try check(try valid.surface.byteCount() == 10_183_680)
    for (placement, gap, pitch): (VPhoneDCPBootLayer.Placement, UInt64, Int) in [
        (.standard, 0, 4352), (.low, 0x40000, 4352), (.high, 1 << 32, 4352), (.pitch, 0, 4416),
    ] {
        let moved = try VPhoneDCPBootLayer(address: start, width: 1080, height: 2340,
                                           dcp: dcp, display: display, placement: placement)
        try check(moved.payload.u64(12) == start + gap && moved.payload.u32(24) == pitch)
    }
    try rejects {
        _ = try VPhoneDCPBootLayer(address: start, width: 1024, height: 2340,
                                   dcp: dcp, display: display, placement: .crop)
    }
    try rejects {
        _ = try VPhoneDCPBootLayer(address: UInt64.max - 16383, width: 1, height: 1,
                                   dcp: dcp, display: display, placement: .high)
    }
    for address: UInt64 in [0, start + 4, UInt64.max - 16383, 0xF_FFFF_0000 - 16384] {
        try rejects { _ = try layer(address) }
    }
    for (width, height): (UInt32, UInt32) in [(0, 1), (1, 0), (.max, .max), (4097, 1)] {
        try rejects { _ = try layer(start, width, height) }
    }
    try rejects { _ = try VPhoneDCPBootLayer(address: start, width: 1, height: 1, dcp: display, display: dcp) }
    for mapper in [dcp, display].compactMap({ $0 }) {
        let short = VPhoneDARTMapper(controller: mapper.controller, stream: mapper.stream, streamCount: mapper.streamCount,
                                     base: start, size: UInt64(valid.mappedBytes - 1))
        try rejects {
            _ = try VPhoneDCPBootLayer(address: start, width: 1080, height: 2340,
                                       dcp: mapper == dcp ? short : dcp, display: mapper == display ? short : display)
        }
    }
}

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
    try testAFKHPD(boot, memory)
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
    try testAFKWrap()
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

private func afkServicePayload() -> Data {
    var payload = Data(count: 92)
    for (index, value): (Int, UInt32) in [
        (32, 0xD3), (36, 0x8100_0002), (40, 0x0900_000C), (56, 0x0400_0040),
        (60, 3), (68, 0x0900_000F), (88, 0x8B00_0001),
    ] { payload.putLE(value, at: index) }
    for (start, name) in [(0, "disp0-service"), (44, "interface-id"), (72, "ep-has-desc-mgr")] {
        payload.replaceSubrange(start ..< start + name.utf8.count, with: name.utf8)
    }
    // The fixed name slot and the property key can have nonzero padding.
    payload[20] = 0xFE
    payload[87] = 0xCD
    return payload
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
    ] { buffer.putLE(value, at: record + index) }
    buffer.replaceSubrange(record + 40 ..< record + 132, with: afkServicePayload())
    func post(_ word: UInt64, to peer: inout VPhoneASCFIFOTrace, in data: inout Data) throws {
        try check(peer.transfer(.init(offset: 0x4820, first: word, second: 35)) != nil)
        try data.withUnsafeMutableBytes { try peer.receiveAFK($0) }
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
    try buffer.withUnsafeMutableBytes { try check(try !ready.sendAFK(.hpd, in: $0)) }
    try buffer.withUnsafeMutableBytes { try check(try !ready.sendAFK(.panelOn, in: $0)) }
    try check(buffer == expected && ready.messagesForIOP == 0)
    try post(receive, to: &ready, in: &buffer)
    try check(try ready.pendingMessages().count == 1 && buffer == expected)
}

private func testAFKHPD(_ boot: VPhoneASCFIFOTrace, _ memory: VPhoneDCPServiceMemory) throws {
    var peer = boot
    var bytes = Data(count: 32768)
    let read = VPhoneASCFIFOTrace.Pair(offset: 0x4810, first: nil, second: nil)
    let rx = 16384
    bytes.putLE(UInt32(16192), at: 0)
    bytes.putLE(UInt32(16192), at: rx)
    for word: UInt64 in [0x0089_0000_0200_CAFE, 0x008A_0000_0100_CAFE, 0x008B_0100_0100_CAFE] {
        try check(peer.transfer(.init(offset: 0x4820, first: word, second: 35)) != nil)
        try bytes.withUnsafeBytes { try peer.offerAFKMemory(memory, rings: $0) }
        if peer.messagesForIOP > 0 { try check(peer.transfer(read) != nil) }
    }
    try check(peer.afk?.phase == .starting)
    try check(peer.needsMailboxService)
    try bytes.withUnsafeMutableBytes { try check(try !peer.sendAFK(.hpd, in: $0)) }
    bytes.putLE(UInt32(192), at: rx + 128)
    let at = rx + 192
    for (index, value): (Int, UInt32) in [
        (0, 0x2050_4F49), (4, 132), (8, 19), (16, 2), (32, 92), (36, 0x0030_0004),
    ] { bytes.putLE(value, at: at + index) }
    bytes.replaceSubrange(at + 56 ..< at + 148, with: afkServicePayload())
    for word: UInt64 in [0x0086_0000_0000_0000, 0x0085_0000_00C0_0000] {
        try check(peer.transfer(.init(offset: 0x4820, first: word, second: 35)) != nil)
        try bytes.withUnsafeMutableBytes { try peer.receiveAFK($0) }
    }
    try check(peer.afk?.phase == .announced)
    try check(!peer.needsMailboxService)
    for index in [0, 64, 128, rx, rx + 64, rx + 128] {
        var bad = bytes
        bad.putLE(UInt32(256), at: index)
        let before = bad
        try bad.withUnsafeMutableBytes { try check(try !peer.sendAFK(.hpd, in: $0)) }
        try bad.withUnsafeMutableBytes { try check(try !peer.sendAFK(.panelOn, in: $0)) }
        try check(peer.messagesForIOP == 0 && before == bad && peer.afk?.phase == .announced)
    }
    var expected = bytes
    let tx = 192
    expected.putLE(UInt32(128), at: 128)
    for (index, value): (Int, UInt32) in [
        (0, 0x2050_4F49), (4, 60), (8, 19), (16, 0x102), (32, 20), (36, 0x00C0_1004),
        (48, 1), (52, 284), (60, 3), (64, 16),
    ] { expected.putLE(value, at: tx + index) }
    var panel = peer
    var powered = bytes
    try powered.withUnsafeMutableBytes { try check(try panel.sendAFK(.panelOn, in: $0)) }
    var setPower = expected
    setPower.putLE(UInt32(61), at: tx + 4)
    setPower.putLE(UInt32(21), at: tx + 32)
    setPower.putLE(UInt32(0), at: tx + 52)
    setPower.putLE(UInt32(2), at: tx + 60)
    setPower.putLE(UInt32(17), at: tx + 64)
    setPower[tx + 76] = 1
    try check(powered == setPower && panel.afk?.phase == .requestingPower)
    let queuedPower = panel
    try powered.withUnsafeBytes {
        let progress = panel.afk?.progress(in: $0)
        try check(progress?.tx.reader == 0 && progress?.tx.writer == 128)
        try check(progress?.rx.reader == 192 && progress?.rx.writer == 192)
    }
    for (index, value): (Int, UInt32) in [(0, 64), (64, 2), (128, 16192), (rx + 64, 193), (rx + 128, .max)] {
        var malformed = powered
        malformed.putLE(value, at: index)
        try malformed.withUnsafeBytes { try check(panel.afk?.progress(in: $0) == nil) }
    }
    try powered.dropLast().withUnsafeBytes { try check(panel.afk?.progress(in: $0) == nil) }
    try check(panel.transfer(read)?.0 == 0x00A2_0000_0000_0000 && panel.receivedByIOP.last?.endpoint == 35)
    try powered.withUnsafeMutableBytes { try check(try !panel.sendAFK(.panelOn, in: $0)) }
    try powered.withUnsafeMutableBytes { try check(try !panel.sendAFK(.hpd, in: $0)) }
    try check(powered == setPower && panel.messagesForIOP == 0)
    try testAFKPowerError(queuedPower, panel, powered)
    try bytes.withUnsafeMutableBytes { try check(try peer.sendAFK(.hpd, in: $0)) }
    try check(bytes == expected && peer.afk?.phase == .querying && peer.messagesForIOP == 1)
    let queued = peer
    try check(peer.transfer(read)?.0 == 0x00A2_0000_0000_0000 && peer.receivedByIOP.last?.endpoint == 35)
    try bytes.withUnsafeMutableBytes { try check(try !peer.sendAFK(.hpd, in: $0)) }
    try check(bytes == expected && peer.messagesForIOP == 0)
    try testAFKHPDReply(queued, peer, bytes)
}

private func testAFKPowerError(_ queued: VPhoneASCFIFOTrace, _ sent: VPhoneASCFIFOTrace, _ request: Data) throws {
    let rx = 16384, entry = rx + 192 + 192
    let recv: UInt64 = 0x0085_00C0_0100_00C0
    var bytes = request
    bytes.putLE(UInt32(128), at: 64)
    bytes.putLE(UInt32(256), at: rx + 128)
    for (index, value): (Int, UInt32) in [
        (0, 0x2050_4F49), (4, 44), (8, 19), (16, 0x102), (32, 4), (36, 0x00C0_2004),
        (40, 123), (48, 1), (56, 0xE000_02BC),
    ] { bytes.putLE(value, at: entry + index) }
    let reply = try testAFKReply(queued, sent, bytes, recv, next: 256, extraFields: [20, 24])
    try check(reply.phase == .powerReply && reply.powerResult == 0xE000_02BC && reply.hpd == nil)
    var refused = sent
    try check(refused.transfer(.init(offset: 0x4820, first: recv, second: 35)) != nil)
    try bytes.withUnsafeMutableBytes { try refused.receiveAFK($0) }
    let failed = bytes
    try bytes.withUnsafeMutableBytes { try check(try !refused.sendAFK(.hpd, in: $0)) }
    try check(bytes == failed && refused.messagesForIOP == 0)

    bytes.putLE(UInt32(192), at: rx + 64)
    bytes.putLE(UInt32(0), at: entry + 56)
    var ready = sent
    try check(!ready.needsMailboxService)
    try check(ready.transfer(.init(offset: 0x4820, first: recv, second: 35)) != nil)
    try check(ready.needsMailboxService)
    try bytes.withUnsafeMutableBytes { try ready.receiveAFK($0) }
    try check(!ready.needsMailboxService)
    try check(ready.afk?.phase == .powerReply && ready.afk?.powerResult == 0)
    try testAFKPoweredHPD(ready, bytes)
}

private func testAFKPoweredHPD(_ ready: VPhoneASCFIFOTrace, _ initial: Data) throws {
    let rx = 16384, entry = rx + 192 + 256, tx = 192 + 128
    var peer = ready, bytes = initial
    try bytes.withUnsafeMutableBytes { try check(try !peer.sendAFK(.panelOn, in: $0)) }
    try check(bytes == initial && peer.messagesForIOP == 0)
    for index in [64, 128, rx + 64, rx + 128] {
        var bad = initial
        bad.putLE(UInt32(0), at: index)
        let before = bad
        try bad.withUnsafeMutableBytes { try check(try !peer.sendAFK(.hpd, in: $0)) }
        try check(bad == before && peer.messagesForIOP == 0)
    }
    try bytes.withUnsafeMutableBytes { try check(try peer.sendAFK(.hpd, in: $0)) }
    var expected = initial
    expected.putLE(UInt32(256), at: 128)
    for (index, value): (Int, UInt32) in [
        (0, 0x2050_4F49), (4, 60), (8, 19), (16, 0x202), (32, 20), (36, 0x00C0_1004),
        (48, 1), (52, 284), (60, 3), (64, 16),
    ] { expected.putLE(value, at: tx + index) }
    try check(bytes == expected && peer.afk?.phase == .querying && peer.afk?.powerResult == 0)
    let queued = peer
    try check(peer.transfer(.init(offset: 0x4810, first: nil, second: nil))?.0 == 0x00A2_0000_0000_0000)
    try bytes.withUnsafeMutableBytes { try check(try !peer.sendAFK(.hpd, in: $0)) }
    try check(bytes == expected && peer.messagesForIOP == 0)
    bytes.putLE(UInt32(256), at: 64)
    bytes.putLE(UInt32(384), at: rx + 128)
    for (index, value): (Int, UInt32) in [
        (0, 0x2050_4F49), (4, 64), (8, 19), (16, 0x202), (32, 24), (36, 0x00C0_2004),
        (48, 1), (60, 3), (64, 20), (68, 1), (72, 1), (76, 1),
    ] { bytes.putLE(value, at: entry + index) }
    let recv: UInt64 = 0x0085_0100_0180_0100
    var stale = peer, replay = bytes
    replay[entry + 17] = 1
    let before = replay
    try check(stale.transfer(.init(offset: 0x4820, first: recv, second: 35)) != nil)
    try replay.withUnsafeMutableBytes { try stale.receiveAFK($0) }
    try check(try stale.pendingMessages().count == 1 && replay == before && stale.afk?.hpd == nil)
    let reply = try testAFKReply(queued, peer, bytes, recv, next: 384, extraFields: [56, 60, 64, 68])
    try check(reply.phase == .queried && reply.powerResult == 0 && reply.hpd?.connected == true)
    try check(reply.hpd?.timingCount == 1 && reply.hpd?.colorCount == 1)
    for (field, value): (Int, UInt32) in [(68, 0), (72, 0), (72, 2), (72, .max)] {
        var other = peer, changed = bytes
        changed.putLE(value, at: entry + field)
        try check(other.transfer(.init(offset: 0x4820, first: recv, second: 35)) != nil)
        try changed.withUnsafeMutableBytes { try other.receiveAFK($0) }
        try check(other.afk?.phase == .queried && other.afk?.canPost(.timing) == false)
    }
    try check(peer.transfer(.init(offset: 0x4820, first: recv, second: 35)) != nil)
    try bytes.withUnsafeMutableBytes { try peer.receiveAFK($0) }
    try testAFKDisplayModes(peer, bytes)
}

private func testAFKDisplayModes(_ ready: VPhoneASCFIFOTrace, _ initial: Data) throws {
    let rx = 16384
    var peer = ready, bytes = initial
    try bytes.withUnsafeMutableBytes { try check(try !peer.sendAFK(.color, in: $0)) }
    try check(bytes == initial && peer.messagesForIOP == 0)
    for op: VPhoneDCPAFK.Operation in [.timing, .color] {
        let timing = op == .timing
        let sequence: UInt32 = timing ? 3 : 4
        let cursor = Int(sequence) * 128
        let tx = 192 + cursor - 128, entry = rx + 192 + cursor
        let recv: UInt64 = timing ? 0x0085_0180_0200_0180 : 0x0085_0200_0280_0200
        var expected = bytes
        expected.putLE(UInt32(cursor), at: 128)
        for (index, value): (Int, UInt32) in [
            (0, 0x2050_4F49), (4, 60), (8, 19), (16, sequence << 8 | 2), (32, 20),
            (36, 0x00C0_1004), (48, 1), (52, 284), (60, timing ? 4 : 5), (64, 16),
        ] { expected.putLE(value, at: tx + index) }
        try bytes.withUnsafeMutableBytes { try check(try peer.sendAFK(op, in: $0)) }
        try check(bytes == expected && peer.afk?.query == op && peer.afk?.phase == .querying)
        let queued = peer
        try check(peer.transfer(.init(offset: 0x4810, first: nil, second: nil))?.0 == 0x00A2_0000_0000_0000)
        try bytes.withUnsafeMutableBytes { try check(try !peer.sendAFK(op, in: $0)) }
        try check(bytes == expected && peer.messagesForIOP == 0)
        bytes.putLE(UInt32(cursor), at: 64)
        bytes.putLE(UInt32(cursor + 128), at: rx + 128)
        for (index, value): (Int, UInt32) in [
            (0, 0x2050_4F49), (4, 80), (8, 19), (16, sequence << 8 | 2), (32, 40),
            (36, 0x00C0_2004), (40, 123), (48, 1), (60, op.opcode), (64, 36), (68, 1),
        ] { bytes.putLE(value, at: entry + index) }
        let words: [UInt32] = timing ? [1, 1080, 2340, 60 << 16, 0, 0] : [1, 1, 1, 2, 32, .max]
        for (i, word) in words.enumerated() { bytes.putLE(word, at: entry + 72 + 4 * i) }
        let reply = try testAFKReply(queued, peer, bytes, recv, next: cursor + 128,
                                     extraFields: [20, 24, 50, 56, 60, 64, 68])
        try check(reply.query == nil && reply.phase == (timing ? .timingReply : .colorReply))
        try check(reply.timing == .init(valid: 1, width: 1080, height: 2340, fpsRaw: 60 << 16, word4: 0, word5: 0))
        if timing {
            try check(reply.color == nil && reply.canPost(.color))
        } else {
            try check(reply.color == .init(valid: 1, colorimetry: 1, eotf: 1, encoding: 2, bpp: 32, word5: .max))
            try check(!reply.canPost(.color))
        }
        try check(!reply.canPost(.timing) && !reply.canPost(.hpd) && !reply.canPost(.panelOn))
        try check(reply.canPost(.setMode) == !timing)
        if !timing {
            var invalid = bytes, other = peer
            invalid[entry + 72] = 0
            try check(other.transfer(.init(offset: 0x4820, first: recv, second: 35)) != nil)
            try invalid.withUnsafeMutableBytes { try other.receiveAFK($0) }
            try check(other.afk?.color?.valid == 0 && other.afk?.canPost(.setMode) == false)
        }
        try check(peer.transfer(.init(offset: 0x4820, first: recv, second: 35)) != nil)
        try bytes.withUnsafeMutableBytes { try peer.receiveAFK($0) }
    }
    try testAFKSetMode(peer, bytes)
}

private func testAFKSetMode(_ ready: VPhoneASCFIFOTrace, _ initial: Data) throws {
    let tx = 192 + 512, rx = 16384, entry = rx + 192 + 640
    var peer = ready, bytes = initial, expected = initial
    expected.putLE(UInt32(640), at: 128)
    for (index, value): (Int, UInt32) in [
        (0, 0x2050_4F49), (4, 108), (8, 19), (16, 0x502), (32, 68), (36, 0x00C0_1004),
        (48, 1), (60, 6), (64, 64),
    ] { expected.putLE(value, at: tx + index) }
    let timing = rx + 192 + 384 + 72, color = rx + 192 + 512 + 72
    expected.replaceSubrange(tx + 76 ..< tx + 100, with: initial[timing ..< timing + 24])
    expected.replaceSubrange(tx + 100 ..< tx + 124, with: initial[color ..< color + 24])
    try bytes.withUnsafeMutableBytes { try check(try peer.sendAFK(.setMode, in: $0)) }
    try check(bytes == expected && peer.afk?.phase == .settingMode)
    let queued = peer
    try check(peer.transfer(.init(offset: 0x4810, first: nil, second: nil))?.0 == 0x00A2_0000_0000_0000)
    try bytes.withUnsafeMutableBytes { try check(try !peer.sendAFK(.setMode, in: $0)) }
    try check(bytes == expected && peer.messagesForIOP == 0)
    bytes.putLE(UInt32(640), at: 64)
    bytes.putLE(UInt32(704), at: rx + 128)
    for (index, value): (Int, UInt32) in [
        (0, 0x2050_4F49), (4, 44), (8, 19), (16, 0x502), (32, 4), (36, 0x00C0_2004),
        (40, 456), (48, 1),
    ] { bytes.putLE(value, at: entry + index) }
    let recv: UInt64 = 0x0085_0280_02C0_0280
    for result: UInt32 in [0xE000_02BC, 0] {
        bytes.putLE(result, at: entry + 56)
        let reply = try testAFKReply(queued, peer, bytes, recv, next: 704, extraFields: [20, 24])
        try check(reply.phase == .modeReply && reply.modeResult == result && reply.powerResult == 0)
        try check(!reply.canPost(.setMode) && reply.canPost(.swapBegin) == (result == 0))
    }
    try check(peer.transfer(.init(offset: 0x4820, first: recv, second: 35)) != nil)
    try bytes.withUnsafeMutableBytes { try peer.receiveAFK($0) }
    try testAFKSwapBegin(peer, bytes)
}

private func testAFKSwapBegin(_ ready: VPhoneASCFIFOTrace, _ initial: Data) throws {
    let tx = 192 + 640, rx = 16384, entry = rx + 192 + 704
    var peer = ready, bytes = initial, expected = initial
    expected.putLE(UInt32(768), at: 128)
    for (index, value): (Int, UInt32) in [
        (0, 0x2050_4F49), (4, 60), (8, 19), (16, 0x602), (32, 20), (36, 0x00C0_1004),
        (48, 1), (52, 284), (60, 15), (64, 16),
    ] { expected.putLE(value, at: tx + index) }
    try bytes.withUnsafeMutableBytes { try check(try peer.sendAFK(.swapBegin, in: $0)) }
    try check(bytes == expected && peer.afk?.query == .swapBegin && peer.afk?.swapID == nil)
    let queued = peer
    try check(peer.transfer(.init(offset: 0x4810, first: nil, second: nil))?.0 == 0x00A2_0000_0000_0000)
    try bytes.withUnsafeMutableBytes { try check(try !peer.sendAFK(.swapBegin, in: $0)) }
    try check(bytes == expected && peer.messagesForIOP == 0)
    bytes.putLE(UInt32(768), at: 64)
    bytes.putLE(UInt32(832), at: rx + 128)
    for (index, value): (Int, UInt32) in [
        (0, 0x2050_4F49), (4, 72), (8, 19), (16, 0x602), (32, 32), (36, 0x00C0_2004),
        (40, 777), (48, 1), (60, 15), (64, 284), (68, 21), (72, 22), (76, 23), (80, 37), (84, 42),
    ] { bytes.putLE(value, at: entry + index) }
    let recv: UInt64 = 0x0085_02C0_0340_02C0
    let reply = try testAFKReply(queued, peer, bytes, recv, next: 832, extraFields: [20, 24, 50, 56, 60, 64, 65])
    try check(reply.phase == .swapBegun && reply.swapID == 37 && reply.modeResult == 0)
    try check(!reply.canPost(.swapBegin) && !reply.canPost(.setMode))
    try check(peer.transfer(.init(offset: 0x4820, first: recv, second: 35)) != nil)
    try bytes.withUnsafeMutableBytes { try peer.receiveAFK($0) }
    try testAFKSwapLayer(peer, bytes, placement: .standard)
    try testAFKSwapLayer(peer, bytes, placement: .crop)
}

private func testAFKSwapLayer(_ ready: VPhoneASCFIFOTrace, _ initial: Data,
                              placement: VPhoneDCPBootLayer.Placement) throws {
    let address: UInt64 = 0x8_0200_0000
    let rectWidth: UInt32 = placement == .crop ? 1024 : 1080
    func layer(width: UInt32, height: UInt32) throws -> VPhoneDCPBootLayer {
        let dcp = VPhoneDARTMapper(controller: "dart-dcp", stream: 5, streamCount: 16, base: address, size: 16 << 20)
        let display = VPhoneDARTMapper(controller: "dart-disp0", stream: 0, streamCount: 16, base: address, size: 16 << 20)
        return try VPhoneDCPBootLayer(address: address, width: width, height: height, dcp: dcp, display: display,
                                      placement: placement)
    }
    let tx = 192 + 768, rx = 16384, entry = rx + 192 + 832
    var peer = ready, bytes = initial, expected = initial
    for wrong in [nil, try layer(width: 1081, height: 2340), try layer(width: 1080, height: 2339)] {
        try bytes.withUnsafeMutableBytes { try check(try !peer.sendAFK(.swapLayer, in: $0, layer: wrong)) }
        try check(bytes == initial && peer.messagesForIOP == 0 && peer.afk?.layer == nil)
    }
    try bytes.withUnsafeMutableBytes { try check(try !peer.sendAFK(.swapEnd, in: $0)) }
    let frame = try layer(width: 1080, height: 2340)
    expected.putLE(UInt32(1088), at: 128)
    for (index, value): (Int, UInt32) in [
        (0, 0x2050_4F49), (4, 276), (8, 19), (16, 0x702), (32, 236), (36, 0x00C0_1004),
        (48, 1), (60, 16), (64, 232), (100, 4352), (120, 1), (220, 1), (224, 1080), (228, 2340),
        (232, 1), (236, 2), (240, 1), (256, rectWidth), (260, 2340), (272, rectWidth), (276, 2340),
    ] { expected.putLE(value, at: tx + index) }
    expected.putLE(address, at: tx + 88)
    try bytes.withUnsafeMutableBytes { try check(try peer.sendAFK(.swapLayer, in: $0, layer: frame)) }
    try check(bytes == expected && peer.afk?.phase == .settingLayer && peer.afk?.layer == frame)
    let queued = peer
    try check(peer.transfer(.init(offset: 0x4810, first: nil, second: nil))?.0 == 0x00A2_0000_0000_0000)
    bytes.putLE(UInt32(1088), at: 64)
    bytes.putLE(UInt32(896), at: rx + 128)
    for (index, value): (Int, UInt32) in [
        (0, 0x2050_4F49), (4, 44), (8, 19), (16, 0x702), (32, 4), (36, 0x00C0_2004),
        (40, 789), (48, 1),
    ] { bytes.putLE(value, at: entry + index) }
    let recv: UInt64 = 0x0085_0340_0380_0340
    for result: UInt32 in [0xE000_02BC, 0] {
        bytes.putLE(result, at: entry + 56)
        let reply = try testAFKReply(queued, peer, bytes, recv, next: 896, extraFields: [20, 24])
        try check(reply.phase == .layerReply && reply.layerResult == result && reply.swapID == 37)
        try check(!reply.canPost(.swapLayer) && reply.canPost(.swapEnd) == (result == 0))
    }
    try check(peer.transfer(.init(offset: 0x4820, first: recv, second: 35)) != nil)
    try bytes.withUnsafeMutableBytes { try peer.receiveAFK($0) }
    expected = bytes
    expected.putLE(UInt32(1216), at: 128)
    for (index, value): (Int, UInt32) in [
        (0, 0x2050_4F49), (4, 72), (8, 19), (16, 0x802), (32, 32), (36, 0x00C0_1004),
        (48, 1), (60, 18), (64, 28),
    ] { expected.putLE(value, at: tx + 320 + index) }
    try bytes.withUnsafeMutableBytes { try check(try !peer.sendAFK(.swapEnd, in: $0, layer: frame)) }
    try bytes.withUnsafeMutableBytes { try check(try peer.sendAFK(.swapEnd, in: $0)) }
    try check(bytes == expected && peer.afk?.phase == .endingSwap && peer.afk?.endResult == nil)
    try testAFKSwapEnd(peer, bytes, surface: 1080, source: rectWidth)
}

private func testAFKSwapEnd(_ queued: VPhoneASCFIFOTrace, _ initial: Data, surface: UInt32, source: UInt32) throws {
    let rx = 16384, entry = rx + 192 + 896
    var peer = queued, bytes = initial
    try check(peer.transfer(.init(offset: 0x4810, first: nil, second: nil))?.0 == 0x00A2_0000_0000_0000)
    bytes.putLE(UInt32(1216), at: 64)
    bytes.putLE(UInt32(960), at: rx + 128)
    for (index, value): (Int, UInt32) in [
        (0, 0x2050_4F49), (4, 44), (8, 19), (16, 0x802), (20, surface), (32, 4), (36, 0x00C0_2004),
        (40, 789), (48, 1), (52, source),
    ] { bytes.putLE(value, at: entry + index) }
    let recv: UInt64 = 0x0085_0380_03C0_0380
    var control = peer
    let before = bytes
    try check(control.transfer(.init(offset: 0x4820, first: recv, second: 35)) != nil)
    try bytes.withUnsafeMutableBytes { try control.receiveAFK($0) }
    try check(bytes == before && control.afk?.phase == .endingSwap && control.afk?.readCursor == 896)
    try check(try control.pendingMessages().count == 1 && control.afk?.endResult == nil)
    for status: UInt32 in [0xE000_02BC, 0] {
        bytes.putLE(status, at: entry + 56)
        let reply = try testAFKReply(queued, peer, bytes, recv, next: 960, extraFields: [20, 24, 28], mode: .matchLayer)
        try check(reply.phase == .endReply && reply.endResult == status && reply.swapID == 37)
        try check(reply.endFields?.word4 == surface && reply.endFields?.word36 == source)
        try check(!reply.canPost(.swapEnd) && reply.canPost(.swapBegin) == (status == 0))
    }
    try check(peer.transfer(.init(offset: 0x4820, first: recv, second: 35)) != nil)
    try bytes.withUnsafeMutableBytes { try peer.receiveAFK($0, mode: .matchLayer) }
    try testAFKSecondSwap(peer, bytes)
}

private func testAFKSecondSwap(_ ready: VPhoneASCFIFOTrace, _ initial: Data) throws {
    guard let layer = ready.afk?.layer else { throw TestFailure("Missing first layer") }
    let rx = 16384
    var peer = ready, bytes = initial
    var busy = bytes
    busy.putLE(UInt32(1280), at: 128)
    try busy.withUnsafeMutableBytes { try check(try !peer.sendAFK(.swapBegin, in: $0)) }
    try check(peer.afk?.previousSwap == nil && peer.afk?.swapID == 37 && peer.afk?.endResult == 0)
    let steps: [(VPhoneDCPAFK.Operation, Int, Int, UInt64)] = [
        (.swapBegin, 1344, 1088, 0x0085_03C0_0440_03C0),
        (.swapLayer, 1664, 1152, 0x0085_0440_0480_0440),
        (.swapEnd, 1792, 1216, 0x0085_0480_04C0_0480),
    ]
    for (index, step) in steps.enumerated() {
        let (operation, txNext, rxNext, recv) = step
        let input = operation == .swapLayer ? layer : nil
        let sequence = UInt32(9 + index) << 8 | 2
        let write = 192 + Int(bytes.u32(128)), entry = rx + 192 + Int(bytes.u32(rx + 64))
        try bytes.withUnsafeMutableBytes { try check(try peer.sendAFK(operation, in: $0, layer: input)) }
        try check(bytes.u32(write + 16) == sequence && bytes.u32(write + 60) == operation.opcode)
        try check(peer.afk?.previousSwap?.id == 37 && peer.afk?.previousSwap?.layer == layer)
        try check(peer.afk?.endResult == nil && peer.afk?.endFields == nil)
        if operation == .swapBegin {
            try check(peer.afk?.swapID == nil && peer.afk?.layer == nil && peer.afk?.layerResult == nil)
        }
        let queued = peer
        try check(peer.transfer(.init(offset: 0x4810, first: nil, second: nil))?.0 == 0x00A2_0000_0000_0000)
        bytes.putLE(UInt32(txNext), at: 64)
        bytes.putLE(UInt32(rxNext), at: rx + 128)
        let begin = operation == .swapBegin
        for (offset, value): (Int, UInt32) in [
            (0, 0x2050_4F49), (4, begin ? 72 : 44), (8, 19), (16, sequence),
            (20, operation == .swapEnd ? 1 : 0), (32, begin ? 32 : 4), (36, 0x00C0_2004), (48, 1),
        ] { bytes.putLE(value, at: entry + offset) }
        if begin {
            bytes.putLE(UInt32(15), at: entry + 60)
            bytes.putLE(UInt32(284), at: entry + 64)
            bytes.putLE(UInt32(39), at: entry + 80)
        }
        let reply = try testAFKReply(queued, peer, bytes, recv, next: rxNext,
                                     extraFields: begin ? [20, 56, 60, 64, 80] : [20, 24], mode: .matchLayer)
        try check(reply.swapID == 39 && reply.previousSwap?.id == 37)
        if operation == .swapEnd {
            var updated = bytes
            updated.putLE(UInt32(0), at: entry + 20)
            let programmed = try testAFKReply(queued, peer, updated, recv, next: rxNext, extraFields: [20, 24])
            try check(programmed.endFields?.word4 == 0 && programmed.endFields?.word36 == 0 && programmed.endResult == 0)
            var withIRQ = peer
            try check(withIRQ.transfer(.init(offset: 0x4820, first: recv, second: 35)) != nil)
            try updated.withUnsafeMutableBytes { try withIRQ.receiveAFK($0) }
            try check(withIRQ.afk?.canPost(.swapBegin) == true)
            try testAFKRepeatedSwaps(withIRQ, updated, repeatIRQ: false)
            try testAFKRepeatedSwaps(withIRQ, updated, repeatIRQ: true)
            try testAFKAfterPair(withIRQ, updated)
            for match in [false, true] {
                var wrong = match ? updated : bytes, control = peer
                try check(control.transfer(.init(offset: 0x4820, first: recv, second: 35)) != nil)
                try wrong.withUnsafeMutableBytes { try control.receiveAFK($0, mode: match ? .matchLayer : .normal) }
                try check(control.afk?.phase == .endingSwap && control.afk?.readCursor == peer.afk?.readCursor)
                try check(wrong == (match ? updated : bytes))
            }
        }
        try check(peer.transfer(.init(offset: 0x4820, first: recv, second: 35)) != nil)
        try bytes.withUnsafeMutableBytes { try peer.receiveAFK($0, mode: .matchLayer) }
    }
    try check(peer.afk?.phase == .endReply && peer.afk?.endResult == 0)
    try check(peer.afk?.endFields?.word4 == 1 && peer.afk?.endFields?.word36 == 0)
    try check(peer.afk?.canPost(.swapBegin) == false)
}

private func testAFKAfterPair(_ start: VPhoneASCFIFOTrace, _ initial: Data) throws {
    guard let second = start.afk else { throw TestFailure("Missing second swap") }
    try check(!second.canPost(.hpd) && second.canPost(.hpd, hpdCheck: .afterPair))
    try check(!second.canPost(.hpd, hpdCheck: .afterRedraw))
    try check(!second.canPost(.timing, hpdCheck: .afterPair) && !second.canPost(.swapBegin, hpdCheck: .afterPair))
    let rx = 16384
    for changed: VPhoneDCPAFK.Operation? in [nil, .timing, .color] {
        var peer = start, bytes = initial
        for (index, op) in [VPhoneDCPAFK.Operation.hpd, .timing, .color].enumerated() {
            let cursor = 1216 + 128 * index, next = cursor + 128, entry = rx + 192 + cursor
            let word = UInt64(0x85) << 48 | UInt64(cursor) << 32 | UInt64(next) << 16 | UInt64(cursor)
            try bytes.withUnsafeMutableBytes { try check(try peer.sendAFK(op, in: $0, hpdCheck: index == 0 ? .afterPair : nil)) }
            try check(peer.afk?.sequence == UInt16(12 + index) && peer.afk?.swapID == second.swapID)
            try check(peer.transfer(.init(offset: 0x4810, first: nil, second: nil))?.0 == 0x00A2_0000_0000_0000)
            bytes.putLE(UInt32(1920 + 128 * index), at: 64)
            bytes.putLE(UInt32(next), at: rx + 128)
            let size: UInt32 = op == .hpd ? 64 : 80
            for (offset, value): (Int, UInt32) in [
                (0, 0x2050_4F49), (4, size), (8, 19), (16, UInt32(12 + index) << 8 | 2),
                (32, size - 40), (36, 0x00C0_2004), (48, 1), (60, op.opcode), (64, size - 44), (68, 1),
            ] { bytes.putLE(value, at: entry + offset) }
            let record: [UInt32] = op == .hpd ? [1, 1] : op == .timing ? [1, 1080, 2340, 60 << 16, 0, 0] : [1, 1, 1, 2, 32, .max]
            for (i, value) in record.enumerated() { bytes.putLE(value, at: entry + 72 + i * 4) }
            if changed == op { bytes[entry + 92] ^= 1 } // Last word of either list.
            try check(peer.transfer(.init(offset: 0x4820, first: word, second: 35)) != nil)
            try bytes.withUnsafeMutableBytes { try peer.receiveAFK($0) }
            guard let reply = peer.afk else { throw TestFailure("Missing pair query response") }
            try check(reply.readCursor == next && reply.priorCount == 1 && reply.pairModes == nil)
            try check(reply.canPost(.swapBegin) == (op == .color && changed == nil))
            try check(!reply.canPost(.hpd, hpdCheck: .afterPair) && !reply.canPost(.setMode))
        }
        let before = bytes
        try bytes.withUnsafeMutableBytes { try check(try !peer.sendAFK(.swapBegin, in: $0)) }
        try check(bytes == before && peer.afk?.swapID == second.swapID && peer.afk?.layer == second.layer)
        if changed == nil { try testAFKRepeatedSwaps(peer, bytes, repeatIRQ: true) }
        else {
            try bytes.withUnsafeMutableBytes { try check(try !peer.sendAFK(.swapBegin, in: $0, repeatIRQ: true)) }
            try check(bytes == before && peer.afk?.previousSwap == second.previousSwap)
        }
    }
}

private func testAFKRepeatedSwaps(_ start: VPhoneASCFIFOTrace, _ initial: Data, repeatIRQ: Bool) throws {
    guard let layer = start.afk?.layer else { throw TestFailure("Missing second layer") }
    var peer = start, bytes = initial
    let rx = 16384
    let operations: [VPhoneDCPAFK.Operation] = [.swapBegin, .swapLayer, .swapEnd]
    for number in 3 ... (repeatIRQ ? 8 : 3) {
        for operation in operations {
            let begin = operation == .swapBegin
            let input = operation == .swapLayer ? layer : nil
            let read = Int(bytes.u32(rx + 64)), entry = rx + 192 + read
            let next = read + (begin ? 128 : 64)
            let message = UInt64(0x85) << 48 | UInt64(read) << 32 | UInt64(next) << 16 | UInt64(read)
            let tx = bytes.u32(128) + (operation == .swapLayer ? 320 : 128)
            if begin {
                var busy = bytes
                busy.putLE(tx, at: 128)
                let before = busy, id = peer.afk?.swapID
                try busy.withUnsafeMutableBytes { try check(try !peer.sendAFK(.swapBegin, in: $0, repeatIRQ: repeatIRQ)) }
                try check(busy == before && peer.afk?.swapID == id && peer.afk?.priorCount == number - 2)
            }
            try bytes.withUnsafeMutableBytes {
                try check(try peer.sendAFK(operation, in: $0, layer: input, repeatIRQ: begin && repeatIRQ))
            }
            try check(peer.afk?.priorCount == number - 1 && bytes.u32(128) == tx)
            let queued = peer
            try check(peer.transfer(.init(offset: 0x4810, first: nil, second: nil))?.0 == 0x00A2_0000_0000_0000)
            bytes.putLE(tx, at: 64)
            bytes.putLE(UInt32(next), at: rx + 128)
            let word: UInt32 = repeatIRQ ? 0x100 : (operation == .swapEnd ? 1 : 0)
            guard let sequence = peer.afk?.sequence else { throw TestFailure("Missing AFK sequence") }
            for (offset, value): (Int, UInt32) in [
                (0, 0x2050_4F49), (4, begin ? 72 : 44), (8, 19), (16, UInt32(sequence) << 8 | 2),
                (20, word), (32, begin ? 32 : 4), (36, 0x00C0_2004), (48, 1),
            ] { bytes.putLE(value, at: entry + offset) }
            if begin {
                bytes.putLE(UInt32(15), at: entry + 60)
                bytes.putLE(UInt32(284), at: entry + 64)
                bytes.putLE(UInt32(37 + number), at: entry + 80)
            }
            let match = !repeatIRQ && operation == .swapEnd
            let reply = try testAFKReply(queued, peer, bytes, message, next: next,
                                         extraFields: begin ? [20, 21, 56, 60, 64] : [20, 21, 24, 52], mode: match ? .matchLayer : .normal)
            try check(reply.swapID == UInt32(37 + number) && reply.beginWord4 == (repeatIRQ ? 0x100 : 0))
            if !begin { try check(reply.layerWord4 == reply.beginWord4) }
            if operation == .swapEnd { try check(reply.endFields?.word4 == word && reply.endResult == 0) }
            if begin {
                for stale in [UInt32(37), 39] {
                    var old = bytes, bad = peer
                    old.putLE(stale, at: entry + 80)
                    try check(bad.transfer(.init(offset: 0x4820, first: message, second: 35)) != nil)
                    try old.withUnsafeMutableBytes { try bad.receiveAFK($0) }
                    try check(bad.afk?.swapID == nil && bad.afk?.readCursor == read)
                }
            }
            try check(peer.transfer(.init(offset: 0x4820, first: message, second: 35)) != nil)
            try bytes.withUnsafeMutableBytes { try peer.receiveAFK($0, mode: match ? .matchLayer : .normal) }
        }
    }
    try check(peer.afk?.canPost(.swapBegin) == false)
    if start.afk?.phase == .colorReply {
        guard let afk = peer.afk, let pair = afk.pairModes else { throw TestFailure("Missing mode records after pair") }
        try check(afk.sequence == 32 && afk.phase == .endReply && afk.swapID == 45 && afk.earlierSwaps.count == 6)
        try check(afk.readCursor == 3136 && afk.writeCursor == 5632 && afk.canPost(.hpd))
        try check(pair.sequence == 14 && pair.txCursor == 2176 && pair.rxCursor == 1600)
        try check(pair.hpd == afk.hpd && pair.timing == afk.timing && pair.color == afk.color)
        try check(afk.finalHPD == nil && afk.finalTiming == nil && afk.finalColor == nil && afk.finalHPDFields == nil)
        try check(!afk.canPost(.hpd, hpdCheck: .afterPair) && !afk.canPost(.hpd, hpdCheck: .afterRedraw))
        return
    }
    try check(peer.afk?.sequence == (repeatIRQ ? 29 : 14) && peer.afk?.phase == .endReply)
    try check(peer.afk?.readCursor == (repeatIRQ ? 2752 : 1472) && peer.afk?.writeCursor == (repeatIRQ ? 5248 : 2368))
    guard let afk = peer.afk else { throw TestFailure("Missing completed DCP swap") }
    func drained(_ data: Data) -> Bool {
        data.withUnsafeBytes { bytes in
            guard let progress = afk.progress(in: bytes) else { return false }
            return afk.drained(progress)
        }
    }
    try check(drained(bytes))
    try check(afk.canPost(.hpd) == repeatIRQ)
    try check(afk.canPost(.panelOff) == repeatIRQ)
    if repeatIRQ { try testAFKPanelOff(peer, bytes) }
    if repeatIRQ { try testAFKFinalHPD(peer, bytes) }
    // Aligned, equal cursors can still be stale. Check both rings against
    // the last accepted request and response at the idle boundary.
    for side in [0, 16384] {
        for fields in [[64], [128], [64, 128]] {
            var stale = bytes
            for field in fields { stale.putLE(UInt32(64), at: side + field) }
            try check(!drained(stale))
        }
    }
}

private func testAFKPanelOff(_ complete: VPhoneASCFIFOTrace, _ initial: Data) throws {
    guard let last = complete.afk else { throw TestFailure("Missing completed DCP swap") }
    var peer = complete, bytes = initial
    let rx = 16384, entry = rx + 192 + 2752, tx = 192 + 5248
    for index in [64, 128, rx + 64, rx + 128] {
        var busy = initial
        busy[index] ^= 64
        let saved = busy
        try busy.withUnsafeMutableBytes { try check(try !peer.sendAFK(.panelOff, in: $0)) }
        try check(busy == saved && peer.afk?.phase == .endReply && peer.afk?.sequence == 29)
    }
    bytes[tx + 76] = 0xA5
    try bytes.withUnsafeMutableBytes { try check(try peer.sendAFK(.panelOff, in: $0)) }
    try check(bytes.u32(tx + 16) == 0x1E02 && bytes.u32(tx + 32) == 21 && bytes.u32(tx + 52) == 0)
    try check(bytes.u32(tx + 60) == 2 && bytes.u32(tx + 64) == 17 && bytes.u64(tx + 68) == 0)
    try check(bytes[tx + 76] == 0 && bytes.u32(128) == 5376 && peer.afk?.phase == .requestingOff)
    let queued = peer
    try check(peer.transfer(.init(offset: 0x4810, first: nil, second: nil))?.0 == 0x00A2_0000_0000_0000)
    bytes.putLE(UInt32(5376), at: 64)
    bytes.putLE(UInt32(2816), at: rx + 128)
    for op: VPhoneDCPAFK.Operation in [.panelOff, .panelOn, .hpd, .swapBegin] {
        try bytes.withUnsafeMutableBytes { try check(try !peer.sendAFK(op, in: $0)) }
    }
    let notification: UInt64 = 0x0085_0AC0_0B00_0AC0
    for status in [UInt32(0), 0xE000_0001] {
        for (index, value): (Int, UInt32) in [
            (0, 0x2050_4F49), (4, 44), (8, 19), (16, 0x1E02), (20, 0x100),
            (32, 4), (36, 0x00C0_2004), (48, 1), (56, status),
        ] { bytes.putLE(value, at: entry + index) }
        let reply = try testAFKReply(queued, peer, bytes, notification, next: 2816, extraFields: [20, 21, 24])
        try check(reply.phase == .offReply && reply.offResult == status && reply.sequence == 30)
        try check(reply.offFields == .init(word4: 0x100, word36: 0))
        try check(reply.powerResult == 0 && reply.endResult == 0 && reply.swapID == last.swapID)
        try check(reply.endFields == last.endFields && reply.layer == last.layer && reply.previousSwap == last.previousSwap)
        try check(reply.earlierSwaps == last.earlierSwaps && reply.finalHPD == nil && reply.hpd == last.hpd)
        try check(!reply.canPost(.panelOff) && !reply.canPost(.panelOn) && !reply.canPost(.hpd) && !reply.canPost(.swapBegin))

        var observed = bytes
        observed.putLE(UInt32(0), at: entry + 20)
        observed.putLE(UInt32.max, at: entry + 52)
        let shutdown = try testAFKReply(queued, peer, observed, notification, next: 2816,
                                        extraFields: [20, 21, 22, 23, 24, 53, 54, 55], mode: .notifiedOff)
        try check(shutdown.phase == .offReply && shutdown.offResult == status && shutdown.sequence == 30)
        try check(shutdown.offFields == .init(word4: 0, word36: .max))
        try check(shutdown.canPost(.hpd) == (status == 0))
        if status == 0 { try testAFKOffHPD(peer, observed, notification) }
        try check(shutdown.endFields == last.endFields && shutdown.previousSwap == last.previousSwap)
        try check(shutdown.powerResult == 0 && shutdown.swapID == last.swapID && shutdown.endResult == 0)
        for notified in [false, true] {
            var wrong = peer
            var stale = notified ? bytes : observed
            let saved = stale
            try check(wrong.transfer(.init(offset: 0x4820, first: notification, second: 35)) != nil)
            try stale.withUnsafeMutableBytes { try wrong.receiveAFK($0, mode: notified ? .notifiedOff : .normal) }
            try check(stale == saved && wrong.afk?.phase == .requestingOff && wrong.afk?.offFields == nil)
            try check(try wrong.pendingMessages().count == 1 && wrong.afk?.offResult == nil)
        }
        var more = peer
        observed.putLE(UInt32(2880), at: rx + 128)
        let saved = observed
        try check(more.transfer(.init(offset: 0x4820, first: notification, second: 35)) != nil)
        try observed.withUnsafeMutableBytes { try more.receiveAFK($0, mode: .notifiedOff) }
        try check(try more.pendingMessages().count == 1 && observed == saved && more.afk?.offResult == nil)
    }
}

private func testAFKOffHPD(_ waiting: VPhoneASCFIFOTrace, _ initial: Data, _ notification: UInt64) throws {
    let rx = 16384, entry = rx + 192 + 2816, tx = 192 + 5376
    var peer = waiting, bytes = initial
    try check(peer.transfer(.init(offset: 0x4820, first: notification, second: 35)) != nil)
    try bytes.withUnsafeMutableBytes { try peer.receiveAFK($0, mode: .notifiedOff) }
    try check(peer.afk?.offResult == 0 && peer.afk?.phase == .offReply)
    for index in [64, 128, rx + 64, rx + 128] {
        var busy = bytes
        busy[index] ^= 64
        let saved = busy
        try busy.withUnsafeMutableBytes { try check(try !peer.sendAFK(.hpd, in: $0)) }
        try check(busy == saved && peer.afk?.phase == .offReply && peer.afk?.sequence == 30)
    }
    try bytes.withUnsafeMutableBytes { try check(try peer.sendAFK(.hpd, in: $0)) }
    try check(bytes.u32(tx + 16) == 0x1F02 && bytes.u32(tx + 60) == 3 && bytes.u32(128) == 5504)
    let queued = peer
    try check(peer.transfer(.init(offset: 0x4810, first: nil, second: nil))?.0 == 0x00A2_0000_0000_0000)
    bytes.putLE(UInt32(5504), at: 64)
    bytes.putLE(UInt32(2944), at: rx + 128)
    let message: UInt64 = 0x0085_0B00_0B80_0B00
    for (index, value): (Int, UInt32) in [
        (0, 0x2050_4F49), (4, 64), (8, 19), (16, 0x1F02), (20, .max),
        (32, 24), (36, 0x00C0_2004), (48, 1), (60, 3), (64, 20),
    ] { bytes.putLE(value, at: entry + index) }
    for word: UInt32 in [0x6254_09CB, 0xAD78_F7E6] {
        bytes.putLE(word, at: entry + 52)
        let reply = try testAFKReply(queued, peer, bytes, message, next: 2944,
                                     extraFields: [20, 21, 53, 54, 55, 56, 60, 64, 68, 69])
        try check(reply.hpd?.connected == true && reply.offResult == 0 && reply.sequence == 31)
        try check(reply.finalHPD == .init(result: 0, connected: false, timingCount: 0, colorCount: 0))
        try check(reply.finalHPDFields == .init(word4: .max, word36: word))
        try check(reply.offHPDWord52 == 0)
        try check(!reply.canPost(.timing) && !reply.canPost(.swapBegin) && !reply.canPost(.hpd))
        try testAFKWake(peer, bytes, message)
    }
    // Do not infer a disconnected status or zero counts from the power reply.
    bytes.putLE(UInt32(1), at: entry + 68)
    bytes.putLE(UInt32(3), at: entry + 72)
    bytes.putLE(UInt32(7), at: entry + 76)
    try check(peer.transfer(.init(offset: 0x4820, first: message, second: 35)) != nil)
    try bytes.withUnsafeMutableBytes { try peer.receiveAFK($0) }
    try check(peer.afk?.finalHPD == .init(result: 0, connected: true, timingCount: 3, colorCount: 7))
    try check(peer.afk?.offHPDWord52 == 1)
    try check(peer.afk?.hpd?.timingCount == 1 && peer.afk?.canPost(.timing) == false)
    try check(peer.afk?.canPost(.panelOn) == false)
}

private func testAFKWake(_ sent: VPhoneASCFIFOTrace, _ initial: Data, _ message: UInt64) throws {
    let rx = 16384, entry = rx + 192 + 2816, tx = 192 + 5504
    // Keep the original power and mode results when a second power
    // request follows an off reply and a disconnected GET_HPD.
    for changed in [68, 72, 76, 0] {
        var peer = sent, bytes = initial
        if changed != 0 { bytes[entry + changed] = 1 }
        try check(peer.transfer(.init(offset: 0x4820, first: message, second: 35)) != nil)
        try bytes.withUnsafeMutableBytes { try peer.receiveAFK($0) }
        try check(peer.afk?.phase == .queried && peer.afk?.sequence == 31)
        guard changed == 0 else {
            let saved = bytes
            try bytes.withUnsafeMutableBytes { try check(try !peer.sendAFK(.panelOn, in: $0)) }
            try check(bytes == saved && peer.afk?.sequence == 31)
            continue
        }
        for index in [64, 128, rx + 64, rx + 128] {
            var busy = bytes
            busy[index] ^= 64
            let saved = busy
            try busy.withUnsafeMutableBytes { try check(try !peer.sendAFK(.panelOn, in: $0)) }
            try check(busy == saved && peer.afk?.phase == .queried && peer.afk?.sequence == 31)
        }
        let before = peer.afk
        try bytes.withUnsafeMutableBytes { try check(try peer.sendAFK(.panelOn, in: $0)) }
        try check(bytes.u32(tx + 16) == 0x2002 && bytes.u32(tx + 32) == 21 && bytes.u32(tx + 52) == 0)
        try check(bytes.u32(tx + 60) == 2 && bytes.u32(tx + 64) == 17 && bytes.u64(tx + 68) == 0)
        try check(bytes[tx + 76] == 1 && bytes.u32(128) == 5632 && bytes.u32(rx + 64) == 2944)
        try check(peer.afk?.phase == .requestingWake && peer.afk?.sequence == 32)
        try check(peer.afk?.powerResult == 0 && peer.afk?.modeResult == 0 && peer.afk?.offResult == 0)
        try check(peer.afk?.hpd == before?.hpd && peer.afk?.finalHPD == before?.finalHPD)
        try check(peer.afk?.previousSwap == before?.previousSwap && peer.afk?.endFields == before?.endFields)
        let queued = peer
        try check(peer.transfer(.init(offset: 0x4810, first: nil, second: nil))?.0 == 0x00A2_0000_0000_0000)
        bytes.putLE(UInt32(5632), at: 64)
        let saved = bytes
        for op: VPhoneDCPAFK.Operation in [.panelOff, .panelOn, .hpd, .timing, .swapBegin] {
            try bytes.withUnsafeMutableBytes { try check(try !peer.sendAFK(op, in: $0)) }
        }
        try check(bytes == saved && peer.afk?.sequence == 32)
        try testAFKWakeReply(queued, peer, bytes)
    }
}

private func testAFKWakeReply(_ queued: VPhoneASCFIFOTrace, _ sent: VPhoneASCFIFOTrace, _ initial: Data) throws {
    let rx = 16384, entry = rx + 192 + 2944
    let doorbell: UInt64 = 0x0085_0B80_0BC0_0B80
    guard let before = sent.afk else { throw TestFailure("Missing second power request") }
    var bytes = initial
    bytes.putLE(UInt32(3008), at: rx + 128)
    for result in [UInt32(0), 0xE000_0001] {
        for (offset, value): (Int, UInt32) in [
            (0, 0x2050_4F49), (4, 44), (8, 19), (12, 0),
            (16, 0x4200_2002), (20, .max), (24, 0), (28, 0), (32, 4), (36, 0x00C0_2004),
            (40, 0x1234), (44, 0x5678), (48, 1), (52, .max), (56, result),
        ] { bytes.putLE(value, at: entry + offset) }
        let reply = try testAFKReply(queued, sent, bytes, doorbell, next: 3008,
                                     extraFields: [18, 19, 20, 21, 22, 23, 24, 28, 53, 54, 55], mode: .notifiedWake)
        try check(reply.phase == .wakeReply && reply.sequence == 32 && reply.wakeResult == result)
        try check(reply.wakeFields == .init(word4: .max, word36: .max))
        try check(reply.hpd == before.hpd && reply.finalHPD == before.finalHPD && reply.offHPDWord52 == before.offHPDWord52)
        try check(reply.powerResult == 0 && reply.offResult == 0 && reply.offFields == before.offFields)
        try check(reply.modeResult == 0 && reply.endResult == 0 && reply.previousSwap == before.previousSwap)
        try check(reply.canPost(.hpd) == (result == 0))
        try check(!reply.canPost(.panelOn) && !reply.canPost(.panelOff) && !reply.canPost(.swapBegin))
        if result == 0 { try testAFKWakeHPD(sent, bytes, doorbell) }
        for mode: VPhoneDCPAFK.ReplyMode in [.normal, .matchLayer, .notifiedOff, .notifiedWake] {
            var peer = sent, data = bytes
            if mode == .notifiedWake { data.putLE(UInt32(3072), at: rx + 128) }
            let saved = data
            try check(peer.transfer(.init(offset: 0x4820, first: doorbell, second: 35)) != nil)
            try data.withUnsafeMutableBytes { try peer.receiveAFK($0, mode: mode) }
            try check(try peer.pendingMessages().count == 1 && data == saved && peer.afk?.phase == .requestingWake)
            try check(peer.afk?.wakeResult == nil && peer.afk?.wakeFields == nil && peer.afk?.readCursor == 2944)
        }
        var extra = sent, duplicate = bytes
        for _ in 0 ..< 2 { try check(extra.transfer(.init(offset: 0x4820, first: doorbell, second: 35)) != nil) }
        try duplicate.withUnsafeMutableBytes { try extra.receiveAFK($0, mode: .notifiedWake) }
        try check(try extra.pendingMessages().count == 2 && duplicate == bytes && extra.afk?.wakeResult == nil)
    }
}

private func testAFKWakeHPD(_ waiting: VPhoneASCFIFOTrace, _ initial: Data, _ notification: UInt64) throws {
    let rx = 16384, entry = rx + 192 + 3008, tx = 192 + 5632
    var peer = waiting, bytes = initial
    try check(peer.transfer(.init(offset: 0x4820, first: notification, second: 35)) != nil)
    try bytes.withUnsafeMutableBytes { try peer.receiveAFK($0, mode: .notifiedWake) }
    guard let before = peer.afk else { throw TestFailure("Missing wake status") }
    try check(before.phase == .wakeReply && before.wakeResult == 0 && before.finalHPD?.connected == false)
    for index in [64, 128, rx + 64, rx + 128] {
        var busy = bytes
        busy[index] ^= 64
        let saved = busy
        try busy.withUnsafeMutableBytes { try check(try !peer.sendAFK(.hpd, in: $0)) }
        try check(busy == saved && peer.afk?.phase == .wakeReply && peer.afk?.sequence == 32)
    }
    try bytes.withUnsafeMutableBytes { try check(try peer.sendAFK(.hpd, in: $0)) }
    try check(bytes.u32(tx + 16) == 0x2102 && bytes.u32(tx + 60) == 3 && bytes.u32(128) == 5760)
    let queued = peer
    try check(peer.transfer(.init(offset: 0x4810, first: nil, second: nil))?.0 == 0x00A2_0000_0000_0000)
    bytes.putLE(UInt32(5760), at: 64)
    bytes.putLE(UInt32(3136), at: rx + 128)
    let doorbell: UInt64 = 0x0085_0BC0_0C40_0BC0
    for (index, value): (Int, UInt32) in [
        (0, 0x2050_4F49), (4, 64), (8, 19), (16, 0x2102),
        (32, 24), (36, 0x00C0_2004), (48, 1), (60, 3), (64, 20),
    ] { bytes.putLE(value, at: entry + index) }
    for (connected, timings, colors): (UInt32, UInt32, UInt32) in [
        (0, 0, 0), (0, 1, 1), (1, .max, 1), (1, 2, 1), (1, 1, 2), (1, 1, 1),
    ] {
        bytes.putLE(connected, at: entry + 68)
        bytes.putLE(timings, at: entry + 72)
        bytes.putLE(colors, at: entry + 76)
        let reply = try testAFKReply(queued, peer, bytes, doorbell, next: 3136,
                                     extraFields: [18, 19, 20, 21, 53, 54, 55, 56, 60, 64, 68, 69, 70, 71])
        try check(reply.phase == .queried && reply.sequence == 33 && reply.query == nil)
        try check(reply.wakeHPD == .init(result: 0, connected: connected == 1, timingCount: timings, colorCount: colors))
        try check(reply.wakeHPDHeader == 0x2102)
        try check(reply.wakeHPDFields == .init(word4: 0, word36: 0))
        try check(reply.hpd == before.hpd && reply.finalHPD == before.finalHPD && reply.finalHPDFields == before.finalHPDFields)
        try check(reply.offHPDWord52 == before.offHPDWord52 && reply.wakeResult == 0 && reply.wakeFields == before.wakeFields)
        try check(!reply.canPost(.panelOn) && !reply.canPost(.hpd) && !reply.canPost(.swapBegin))
        try check(reply.canPost(.timing) == (connected == 1 && timings == 1 && colors == 1))
        try check(!reply.canPost(.color) && reply.wakeTiming == nil && reply.wakeColor == nil)
    }
    // The second observed format has both a high byte and an all-ones
    // word at +4. Do not accept either change alone.
    for (header, word): (UInt32, UInt32) in [(0x4100_2102, 0), (0x2102, .max), (0x4200_2102, .max)] {
        var bad = peer, data = bytes
        data.putLE(header, at: entry + 16)
        data.putLE(word, at: entry + 20)
        let saved = data
        try check(bad.transfer(.init(offset: 0x4820, first: doorbell, second: 35)) != nil)
        try data.withUnsafeMutableBytes { try bad.receiveAFK($0) }
        try check(try bad.pendingMessages().count == 1 && data == saved && bad.afk?.wakeHPD == nil)
        try check(bad.afk?.wakeHPDHeader == nil && bad.afk?.wakeHPDFields == nil && bad.afk?.readCursor == 3008)
    }
    var alternate = bytes
    alternate.putLE(UInt32(0x4100_2102), at: entry + 16)
    alternate.putLE(UInt32.max, at: entry + 20)
    let reply = try testAFKReply(queued, peer, alternate, doorbell, next: 3136,
                                 extraFields: [18, 19, 20, 21, 22, 23, 53, 54, 55, 56, 60, 64, 68, 69])
    try check(reply.wakeHPDHeader == 0x4100_2102 && reply.wakeHPDFields == .init(word4: .max, word36: 0))
    try check(reply.wakeHPD == before.hpd && reply.finalHPD == before.finalHPD)
    for (fps, bpp): (UInt32, UInt32) in [(30, 24), (60, 24), (30, 32), (60, 32)] {
        try testAFKWakeModes(peer, bytes, doorbell, high: 0, fps: fps, bpp: bpp)
        try testAFKWakeModes(peer, alternate, doorbell, high: 0x4100_0000, fps: fps, bpp: bpp)
    }
    var extra = peer
    bytes.putLE(UInt32(3200), at: rx + 128)
    let saved = bytes
    try check(extra.transfer(.init(offset: 0x4820, first: doorbell, second: 35)) != nil)
    try bytes.withUnsafeMutableBytes { try extra.receiveAFK($0) }
    try check(try extra.pendingMessages().count == 1 && bytes == saved && extra.afk?.wakeHPD == nil)
}

private func testAFKWakeModes(_ sent: VPhoneASCFIFOTrace, _ initial: Data, _ notification: UInt64, high: UInt32,
                              fps: UInt32, bpp: UInt32) throws {
    let rx = 16384
    let compatible = fps == 60 && bpp == 32
    var peer = sent, bytes = initial
    try check(peer.transfer(.init(offset: 0x4820, first: notification, second: 35)) != nil)
    try bytes.withUnsafeMutableBytes { try peer.receiveAFK($0) }
    guard let before = peer.afk else { throw TestFailure("Missing wake HPD") }
    for op in [VPhoneDCPAFK.Operation.timing, .color] {
        let timing = op == .timing
        let cursor = timing ? 3136 : 3264, next = cursor + 128, entry = rx + 192 + cursor
        let doorbell = UInt64(0x85) << 48 | UInt64(cursor) << 32 | UInt64(next) << 16 | UInt64(cursor)
        let echo: UInt32 = timing ? 0x2202 : 0x2302
        try bytes.withUnsafeMutableBytes { try check(try peer.sendAFK(op, in: $0)) }
        let queued = peer
        try check(peer.transfer(.init(offset: 0x4810, first: nil, second: nil))?.0 == 0x00A2_0000_0000_0000)
        bytes.putLE(UInt32(timing ? 5888 : 6016), at: 64)
        bytes.putLE(UInt32(next), at: rx + 128)
        // Keep different trailing words even when the mode is unchanged.
        for (index, value): (Int, UInt32) in [
            (0, 0x2050_4F49), (4, 80), (8, 19), (16, high | echo), (20, high == 0 ? 0 : .max),
            (32, 40), (36, 0x00C0_2004), (48, 1), (60, op.opcode), (64, 36), (68, 1),
            (72, 1), (76, timing ? 1080 : 1), (80, timing ? 2340 : 1), (84, timing ? fps << 16 : 2),
            (88, timing ? 9 : bpp), (92, timing ? 10 : 11),
        ] { bytes.putLE(value, at: entry + index) }
        let reply = try testAFKReply(queued, peer, bytes, doorbell, next: next,
                                     extraFields: [18, 19, 20, 21, 22, 23, 53, 54, 55, 56, 60, 64, 68])
        try check(reply.timing == before.timing && reply.color == before.color && reply.finalTiming == nil && reply.finalColor == nil)
        try check(reply.wakeHPD == before.wakeHPD && reply.wakeHPDHeader == before.wakeHPDHeader)
        try check(reply.finalHPD == before.finalHPD && reply.wakeFields == before.wakeFields && reply.wakeResult == 0)
        try check(reply.wakeTiming == .init(valid: 1, width: 1080, height: 2340, fpsRaw: fps << 16, word4: 9, word5: 10))
        try check(reply.canPost(.color) == timing && !reply.canPost(.timing) && !reply.canPost(.swapBegin))
        try check(reply.canPost(.setMode) == (!timing && compatible))
        if !timing { try check(reply.wakeColor == .init(valid: 1, colorimetry: 1, eotf: 1, encoding: 2, bpp: bpp, word5: 11)) }
        for trailing in [false, true] {
            var bad = peer, data = bytes
            if trailing {
                data.putLE(UInt32(next + 64), at: rx + 128)
            } else {
                data.putLE((high ^ 0x4100_0000) | echo, at: entry + 16)
                data.putLE(high == 0 ? UInt32.max : 0, at: entry + 20)
            }
            let saved = data
            try check(bad.transfer(.init(offset: 0x4820, first: doorbell, second: 35)) != nil)
            try data.withUnsafeMutableBytes { try bad.receiveAFK($0) }
            try check(try bad.pendingMessages().count == 1 && data == saved && bad.afk?.readCursor == cursor)
            try check(bad.afk?.wakeTiming == peer.afk?.wakeTiming && bad.afk?.wakeColor == nil)
        }
        if timing {
            var invalid = peer, data = bytes
            data.putLE(UInt32(0), at: entry + 72)
            try check(invalid.transfer(.init(offset: 0x4820, first: doorbell, second: 35)) != nil)
            try data.withUnsafeMutableBytes { try invalid.receiveAFK($0) }
            try check(invalid.afk?.wakeTiming?.valid == 0 && invalid.afk?.canPost(.color) == false)
        }
        try check(peer.transfer(.init(offset: 0x4820, first: doorbell, second: 35)) != nil)
        try bytes.withUnsafeMutableBytes { try peer.receiveAFK($0) }
    }
    if compatible { try testAFKWakeSetMode(peer, bytes) }
}

private func testAFKWakeSetMode(_ ready: VPhoneASCFIFOTrace, _ initial: Data) throws {
    let tx = 192 + 6016, rx = 16384
    var peer = ready, bytes = initial, expected = initial
    for index in [64, rx + 128] {
        var busy = bytes
        busy.putLE(UInt32(0), at: index)
        let saved = busy
        try busy.withUnsafeMutableBytes { try check(try !peer.sendAFK(.setMode, in: $0)) }
        try check(busy == saved && peer.afk?.phase == .colorReply && peer.afk?.sequence == 35)
    }
    expected.putLE(UInt32(6144), at: 128)
    for (index, value): (Int, UInt32) in [
        (0, 0x2050_4F49), (4, 108), (8, 19), (16, 0x2402), (32, 68), (36, 0x00C0_1004),
        (48, 1), (60, 6), (64, 64),
    ] { expected.putLE(value, at: tx + index) }
    let timing = rx + 192 + 3136 + 72, color = rx + 192 + 3264 + 72
    expected.replaceSubrange(tx + 76 ..< tx + 100, with: initial[timing ..< timing + 24])
    expected.replaceSubrange(tx + 100 ..< tx + 124, with: initial[color ..< color + 24])
    try bytes.withUnsafeMutableBytes { try check(try peer.sendAFK(.setMode, in: $0)) }
    try check(bytes == expected && peer.afk?.phase == .settingMode && peer.afk?.sequence == 36)
    try check(peer.afk?.modeResult == 0 && peer.afk?.offResult == 0 && peer.afk?.wakeResult == 0)
    try check(peer.afk?.timing == ready.afk?.timing && peer.afk?.color == ready.afk?.color)
    let queued = peer
    try check(peer.transfer(.init(offset: 0x4810, first: nil, second: nil))?.0 == 0x00A2_0000_0000_0000)
    try bytes.withUnsafeMutableBytes { try check(try !peer.sendAFK(.setMode, in: $0)) }
    try check(bytes == expected && peer.messagesForIOP == 0 && peer.afk?.canPost(.swapBegin) == false)
    bytes.putLE(UInt32(6144), at: 64)
    let entry = rx + 192 + 3392
    let doorbell: UInt64 = 0x0085_0D40_0D80_0D40
    bytes.putLE(UInt32(3456), at: rx + 128)
    for (header, field): (UInt32, UInt32) in [(0x2402, 0), (0x6000_2402, 0xF812_FDC7)] {
        for result: UInt32 in [0, 0xE000_0001] {
            for (offset, value): (Int, UInt32) in [
                (0, 0x2050_4F49), (4, 44), (8, 19), (16, header), (20, field), (32, 4),
                (36, 0x00C0_2004), (40, 0x1234), (44, 0x5678), (48, 1), (56, result),
            ] { bytes.putLE(value, at: entry + offset) }
            let reply = try testAFKReply(queued, peer, bytes, doorbell, next: 3456,
                                         extraFields: [18, 19, 20, 21, 22, 23, 24, 28, 53, 54, 55], mode: .wakeMode)
            try check(reply.phase == .modeReply && reply.sequence == 36 && reply.wakeModeResult == result)
            try check(reply.wakeModeFields == .init(word4: field, word36: 0) && reply.wakeModeHeader == header)
            try check(reply.modeResult == 0 && reply.wakeResult == 0 && reply.wakeTiming == ready.afk?.wakeTiming)
            try check(reply.wakeHPDHeader == ready.afk?.wakeHPDHeader && reply.previousSwap == ready.afk?.previousSwap)
            try check(!reply.canPost(.panelOn) && !reply.canPost(.setMode) && !reply.canPost(.swapBegin))
            try testAFKRedraw(peer, bytes, doorbell, result: result)
            if result == 0 { try testAFKRedraw(peer, bytes, doorbell, result: result, total: 10) }
            for variant in 0 ... 2 {
                var bad = peer, data = bytes
                if variant == 1 { data.putLE(UInt32(3520), at: rx + 128) }
                if variant == 2 { data.putLE(field == 0 ? UInt32(0xF812_FDC7) : 0, at: entry + 20) }
                let before = data
                try check(bad.transfer(.init(offset: 0x4820, first: doorbell, second: 35)) != nil)
                try data.withUnsafeMutableBytes { try bad.receiveAFK($0, mode: variant == 0 ? .normal : .wakeMode) }
                try check(try bad.pendingMessages().count == 1 && data == before && bad.afk?.readCursor == 3392)
                try check(bad.afk?.wakeModeResult == nil && bad.afk?.modeResult == 0)
            }
        }
    }
}

private func testAFKRedraw(_ waiting: VPhoneASCFIFOTrace, _ initial: Data, _ doorbell: UInt64,
                           result: UInt32, total count: Int = 9) throws {
    let total = VPhoneDCPAFK.Series(rawValue: count)!
    var peer = waiting, bytes = initial
    try check(!peer.beginRedraw(total))
    try check(peer.transfer(.init(offset: 0x4820, first: doorbell, second: 35)) != nil)
    try check(!peer.beginRedraw(total))
    try bytes.withUnsafeMutableBytes { try peer.receiveAFK($0, mode: .wakeMode) }
    guard let original = peer.afk, let id = original.swapID, let layer = original.layer else {
        throw TestFailure("Missing last layer before DCP wake")
    }
    try check(!peer.beginRedraw(.cycle))
    // Only a two-swap shutdown has a checked third wake reply.
    try check(!peer.beginRedraw(VPhoneDCPAFK.Series(rawValue: 11)!))
    try check(peer.afk?.redrawSeries == nil && peer.afk?.swapID == id)
    try check(peer.beginRedraw(total) == (result == 0))
    guard result == 0 else {
        try check(peer.afk?.redrawSeries == nil && peer.afk?.canPost(.swapBegin) == false)
        return
    }
    try check(!peer.beginRedraw(total) && peer.afk?.redrawSeries == total && peer.afk?.redrawIndex == nil)
    try check(peer.afk?.canPost(.swapBegin) == true && peer.afk?.canPost(.panelOff) == false)
    for variant in 0 ... 2 {
        var busy = bytes
        if variant < 2 { busy.putLE(UInt32(0), at: variant == 0 ? 64 : 16384 + 128) }
        let saved = busy
        try busy.withUnsafeMutableBytes { try check(try !peer.sendAFK(.swapBegin, in: $0, repeatIRQ: variant == 2)) }
        try check(busy == saved && peer.afk?.swapID == id && peer.afk?.layer == layer)
        try check(peer.afk?.previousSwap == original.previousSwap && peer.afk?.earlierSwaps == original.earlierSwaps)
    }
    try bytes.withUnsafeMutableBytes { try check(try peer.sendAFK(.swapBegin, in: $0)) }
    try check(peer.afk?.sequence == 37 && peer.afk?.priorCount == 8 && peer.afk?.redrawIndex == 0)
    try check(peer.afk?.previousSwap?.id == id && peer.afk?.previousSwap?.layer == layer)
    try check(peer.afk?.earlierSwaps.last == original.previousSwap && peer.afk?.swapID == nil && peer.afk?.layer == nil)
    try check(peer.afk?.offResult == 0 && peer.afk?.wakeModeResult == 0 && peer.afk?.repeatIRQ == false)
    let queued = peer, rx = 16384, entry = rx + 192 + 3456
    let begin: UInt64 = 0x0085_0D80_0E00_0D80
    try check(peer.transfer(.init(offset: 0x4810, first: nil, second: nil))?.0 == 0x00A2_0000_0000_0000)
    bytes.putLE(UInt32(6272), at: 64)
    bytes.putLE(UInt32(3584), at: rx + 128)
    for (header, word): (UInt32, UInt32) in [(0x2502, 0), (0x6000_2502, 0xF812_FDC7)] {
        var current = peer, data = bytes
        for (offset, value): (Int, UInt32) in [
            (0, 0x2050_4F49), (4, 72), (8, 19), (16, header), (20, word), (32, 32),
            (36, 0x00C0_2004), (48, 1), (60, 15), (64, 284), (68, 1), (72, 1), (76, 1), (80, id + 2), (84, 2),
        ] { data.putLE(value, at: entry + offset) }
        let reply = try testAFKReply(queued, current, data, begin, next: 3584,
                                     extraFields: [18, 19, 20, 21, 22, 23, 24, 28, 56, 60, 64, 68, 72, 76, 80, 84])
        try check(reply.swapID == id + 2 && reply.beginWord4 == word && reply.canPost(.swapLayer))
        try check(!reply.canPost(.swapEnd) && !reply.canPost(.swapBegin))
        for variant in 0 ... 3 {
            var bad = current, changed = data
            switch variant {
            case 0: changed.putLE(id + 1, at: entry + 80)
            case 1: changed.putLE(id, at: entry + 80)
            case 2: changed.putLE(word == 0 ? UInt32(0xF812_FDC7) : 0, at: entry + 20)
            default: changed.putLE(UInt32(3648), at: rx + 128)
            }
            let before = changed
            try check(bad.transfer(.init(offset: 0x4820, first: begin, second: 35)) != nil)
            try changed.withUnsafeMutableBytes { try bad.receiveAFK($0) }
            try check(try bad.pendingMessages().count == 1 && changed == before && bad.afk?.swapID == nil)
        }
        try check(current.transfer(.init(offset: 0x4820, first: begin, second: 35)) != nil)
        try data.withUnsafeMutableBytes { try current.receiveAFK($0) }
        try data.withUnsafeMutableBytes { try check(try current.sendAFK(.swapLayer, in: $0, layer: layer)) }
        let pending = current, status: UInt64 = 0x0085_0E00_0E40_0E00
        try check(current.transfer(.init(offset: 0x4810, first: nil, second: nil))?.0 == 0x00A2_0000_0000_0000)
        data.putLE(UInt32(6592), at: 64)
        data.putLE(UInt32(3648), at: rx + 128)
        for (offset, value): (Int, UInt32) in [
            (0, 0x2050_4F49), (4, 44), (8, 19), (16, 0x2602), (32, 4), (36, 0x00C0_2004), (48, 1),
        ] { data.putLE(value, at: entry + 128 + offset) }
        for statusCode: UInt32 in [0, .max] {
            data.putLE(statusCode, at: entry + 128 + 56)
            let accepted = try testAFKReply(pending, current, data, status, next: 3648,
                                            extraFields: [18, 19, 20, 21, 24, 28], mode: .wakeSwap)
            try check(accepted.layerWord4 == 0 && accepted.layerResult == statusCode && accepted.beginWord4 == word)
            try check(accepted.canPost(.swapEnd) == (statusCode == 0) && accepted.previousSwap == reply.previousSwap)
        }
        try check(current.transfer(.init(offset: 0x4820, first: status, second: 35)) != nil)
        let before = data
        try data.withUnsafeMutableBytes { try current.receiveAFK($0) }
        try check(try current.pendingMessages().count == 1 && current.afk?.readCursor == 3584 && data == before)
        data.putLE(UInt32(0), at: entry + 128 + 56)
        try data.withUnsafeMutableBytes { try current.receiveAFK($0, mode: .wakeSwap) }
        try data.withUnsafeMutableBytes { try check(try current.sendAFK(.swapEnd, in: $0)) }
        let ending = current, end: UInt64 = 0x0085_0E40_0E80_0E40
        try check(current.afk?.sequence == 39 && current.afk?.phase == .endingSwap)
        try check(current.transfer(.init(offset: 0x4810, first: nil, second: nil))?.0 == 0x00A2_0000_0000_0000)
        data.putLE(UInt32(6720), at: 64)
        data.putLE(UInt32(3712), at: rx + 128)
        let last = entry + 192
        data.replaceSubrange(last ..< last + 64, with: data[last - 64 ..< last])
        data.putLE(UInt32(0x2702), at: last + 16)
        for statusCode: UInt32 in [0, .max] {
            data.putLE(statusCode, at: last + 56)
            let accepted = try testAFKReply(ending, current, data, end, next: 3712,
                                            extraFields: [18, 19, 20, 21, 24, 28], mode: .wakeSwap)
            try check(accepted.endResult == statusCode && accepted.endFields == .init(word4: 0, word36: 0))
            try check(accepted.swapID == id + 2 && accepted.layerResult == 0 && accepted.beginWord4 == word)
            try check(accepted.canPost(.swapBegin) == (statusCode == 0 && count == 10))
            try check(!accepted.canPost(.panelOff) && !accepted.canPost(.hpd))
            try check(accepted.canPost(.hpd, hpdCheck: .afterRedraw) == (statusCode == 0 && count == 9))
            try check(!accepted.canPost(.hpd, hpdCheck: .afterPair))
            try check(!accepted.canPost(.swapBegin, hpdCheck: .afterRedraw))
            if count == 9 && statusCode == 0 {
                var done = current, complete = data
                try check(done.transfer(.init(offset: 0x4820, first: end, second: 35)) != nil)
                try complete.withUnsafeMutableBytes { try done.receiveAFK($0, mode: .wakeSwap) }
                try testAFKRedrawHPD(done, complete, word52: 1)
            }
            if count == 10 && statusCode == 0 { try testAFKAfterRedraw(current, data, end) }
        }
        for variant in 0 ... 2 {
            var bad = current, changed = data
            if variant == 1 { changed.putLE(UInt32(3776), at: rx + 128) }
            if variant == 2 { changed.putLE(UInt32(1), at: last + 20) }
            let before = changed
            try check(bad.transfer(.init(offset: 0x4820, first: end, second: 35)) != nil)
            try changed.withUnsafeMutableBytes { try bad.receiveAFK($0, mode: variant == 0 ? .matchLayer : .wakeSwap) }
            try check(try bad.pendingMessages().count == 1 && changed == before && bad.afk?.endResult == nil)
        }
    }
}

private func testAFKAfterRedraw(_ current: VPhoneASCFIFOTrace, _ initial: Data, _ end: UInt64) throws {
    var ready = current, saved = initial
    try check(ready.transfer(.init(offset: 0x4820, first: end, second: 35)) != nil)
    try saved.withUnsafeMutableBytes { try ready.receiveAFK($0, mode: .wakeSwap) }
    guard let first = ready.afk, let id = first.swapID, let layer = first.previousSwap?.layer else {
        throw TestFailure("Missing first swap after wake")
    }
    let rx = 16384
    for repeatIRQ in [false, true] {
        var peer = ready, bytes = saved
        for op in [VPhoneDCPAFK.Operation.swapBegin, .swapLayer, .swapEnd] {
            let begin = op == .swapBegin
            let cursor = Int(bytes.u32(rx + 64)), next = cursor + (begin ? 128 : 64), entry = rx + 192 + cursor
            let word = UInt64(0x85) << 48 | UInt64(cursor) << 32 | UInt64(next) << 16 | UInt64(cursor)
            let input = op == .swapLayer ? layer : nil
            try bytes.withUnsafeMutableBytes { try check(try peer.sendAFK(op, in: $0, layer: input, repeatIRQ: begin && repeatIRQ)) }
            try check(peer.afk?.redrawIndex == 1 && peer.afk?.repeatIRQ == repeatIRQ)
            try check(peer.afk?.previousSwap?.id == id && peer.afk?.previousSwap?.beginWord4 == first.beginWord4)
            try check(peer.afk?.wakeBeginHeader == first.wakeBeginHeader && peer.afk?.earlierSwaps.last == first.previousSwap)
            let queued = peer
            try check(peer.transfer(.init(offset: 0x4810, first: nil, second: nil))?.0 == 0x00A2_0000_0000_0000)
            bytes.putLE(bytes.u32(128), at: 64)
            bytes.putLE(UInt32(next), at: rx + 128)
            guard let sequence = peer.afk?.sequence else { throw TestFailure("Missing sequence after redraw") }
            for (offset, value): (Int, UInt32) in [
                (0, 0x2050_4F49), (4, begin ? 72 : 44), (8, 19), (16, UInt32(sequence) << 8 | 2),
                (32, begin ? 32 : 4), (36, 0x00C0_2004), (48, 1),
            ] { bytes.putLE(value, at: entry + offset) }
            if begin {
                bytes.putLE(UInt32(15), at: entry + 60)
                bytes.putLE(UInt32(284), at: entry + 64)
                bytes.putLE(id + 1, at: entry + 80)
            }
            let mode: VPhoneDCPAFK.ReplyMode = begin ? .normal : .wakeSwap
            if op == .swapEnd && !repeatIRQ {
                let before = bytes
                try check(peer.transfer(.init(offset: 0x4820, first: word, second: 35)) != nil)
                try bytes.withUnsafeMutableBytes { try peer.receiveAFK($0, mode: mode) }
                try check(try peer.pendingMessages().count == 1 && bytes == before && peer.afk?.endResult == nil)
                break
            }
            let fields = begin ? [18, 19, 20, 24, 28, 56, 60, 64, 68, 72, 76, 80, 84] : [18, 19, 20, 24, 28]
            let reply = try testAFKReply(queued, peer, bytes, word, next: next, extraFields: fields, mode: mode)
            try check(reply.swapID == id + 1 && reply.wakeBeginHeader == first.wakeBeginHeader)
            if op == .swapEnd {
                try check(reply.endResult == 0 && reply.sequence == 42 && !reply.canPost(.swapBegin))
                try check(reply.nextEndHeader == 0x2A02 && !reply.canPost(.hpd) && !reply.canPost(.panelOff))
                try check(reply.canPost(.hpd, hpdCheck: .afterRedraw))
                var alternate = bytes
                alternate.putLE(UInt32(0x6000_2A02), at: entry + 16)
                alternate.putLE(UInt32(0xF812_FDC7), at: entry + 20)
                let high = try testAFKReply(queued, peer, alternate, word, next: next, extraFields: fields, mode: mode)
                try check(high.nextEndHeader == 0x6000_2A02 && high.endFields == .init(word4: 0xF812_FDC7, word36: 0))
                try check(high.endResult == 0 && high.wakeBeginHeader == first.wakeBeginHeader)
                for offset in [16, 20] {
                    var changed = alternate, bad = peer
                    changed.putLE(bytes.u32(entry + offset), at: entry + offset)
                    let before = changed
                    try check(bad.transfer(.init(offset: 0x4820, first: word, second: 35)) != nil)
                    try changed.withUnsafeMutableBytes { try bad.receiveAFK($0, mode: mode) }
                    try check(try bad.pendingMessages().count == 1 && changed == before && bad.afk?.nextEndHeader == nil)
                }
            }
            try check(peer.transfer(.init(offset: 0x4820, first: word, second: 35)) != nil)
            try bytes.withUnsafeMutableBytes { try peer.receiveAFK($0, mode: mode) }
        }
        if repeatIRQ { try testAFKRedrawHPD(peer, bytes, word52: 0x10001) }
    }
}

private func testAFKRedrawHPD(_ complete: VPhoneASCFIFOTrace, _ initial: Data, word52: UInt32) throws {
    guard let last = complete.afk, let cursor = last.readCursor else { throw TestFailure("Missing redraw") }
    let rx = 16384, entry = rx + 192 + cursor, next = cursor + 128
    let echo = VPhoneDCPAFK.commandHeader(last.sequence + 1)
    var peer = complete, bytes = initial
    for position in [64, rx + 128] {
        var busy = bytes
        busy.putLE(UInt32(0), at: position)
        let before = busy
        try busy.withUnsafeMutableBytes { try check(try !peer.sendAFK(.hpd, in: $0, hpdCheck: .afterRedraw)) }
        try check(busy == before && peer.afk?.phase == .endReply && peer.afk?.sequence == last.sequence)
    }
    try bytes.withUnsafeMutableBytes { try check(try peer.sendAFK(.hpd, in: $0, hpdCheck: .afterRedraw)) }
    try check(bytes.u32(192 + last.writeCursor + 16) == echo && bytes.u32(192 + last.writeCursor + 60) == 3)
    let queued = peer
    try check(peer.transfer(.init(offset: 0x4810, first: nil, second: nil))?.0 == 0x00A2_0000_0000_0000)
    bytes.putLE(UInt32(last.writeCursor + 128), at: 64)
    bytes.putLE(UInt32(next), at: rx + 128)
    let message = UInt64(0x85) << 48 | UInt64(cursor) << 32 | UInt64(next) << 16 | UInt64(cursor)
    for (offset, value): (Int, UInt32) in [
        (0, 0x2050_4F49), (4, 64), (8, 19), (32, 24), (36, 0x00C0_2004), (48, 1),
        (60, 3), (64, 20), (68, word52), (72, 1), (76, 1),
    ] { bytes.putLE(value, at: entry + offset) }
    for high in [false, true] {
        let header = high ? 0x6000_0000 | echo : echo
        let word4: UInt32 = high ? 0xF812_FDC7 : 0
        bytes.putLE(header, at: entry + 16)
        bytes.putLE(word4, at: entry + 20)
        let reply = try testAFKReply(queued, peer, bytes, message, next: next,
                                     extraFields: [18, 19, 20, 24, 28, 56, 60, 64, 68, 70, 72, 76])
        try check(reply.phase == .queried && reply.sequence == last.sequence + 1)
        try check(reply.redrawHPD?.header == header && reply.redrawHPD?.word52 == word52)
        try check(reply.canPost(.timing) && !reply.canPost(.color) && !reply.canPost(.setMode))
        try check(reply.redrawHPD?.fields == .init(word4: word4, word36: 0) && reply.redrawHPD?.hpd == last.hpd)
        try check(reply.finalHPD == last.finalHPD && reply.wakeHPD == last.wakeHPD && reply.wakeHPDHeader == last.wakeHPDHeader)
        try check(reply.swapID == last.swapID && reply.layer == last.layer && reply.endFields == last.endFields)
        try check(!reply.canPost(.hpd, hpdCheck: .afterRedraw) && !reply.canPost(.panelOff) && !reply.canPost(.swapBegin))
        try testAFKRedrawModes(peer, bytes, message, high: high)
    }
}

private func testAFKRedrawModes(_ sent: VPhoneASCFIFOTrace, _ initial: Data, _ notification: UInt64, high: Bool) throws {
    var peer = sent, bytes = initial
    try check(peer.transfer(.init(offset: 0x4820, first: notification, second: 35)) != nil)
    try bytes.withUnsafeMutableBytes { try peer.receiveAFK($0) }
    guard let last = peer.afk, last.redrawHPD != nil else { throw TestFailure("Missing HPD after the last redraw") }
    let rx = 16384
    for op in [VPhoneDCPAFK.Operation.timing, .color] {
        let timing = op == .timing
        let cursor = Int(bytes.u32(rx + 64)), next = cursor + 128, entry = rx + 192 + cursor
        let word = UInt64(0x85) << 48 | UInt64(cursor) << 32 | UInt64(next) << 16 | UInt64(cursor)
        try bytes.withUnsafeMutableBytes { try check(try peer.sendAFK(op, in: $0)) }
        let queued = peer
        try check(peer.transfer(.init(offset: 0x4810, first: nil, second: nil))?.0 == 0x00A2_0000_0000_0000)
        bytes.putLE(bytes.u32(128), at: 64)
        bytes.putLE(UInt32(next), at: rx + 128)
        let echo = VPhoneDCPAFK.commandHeader(last.sequence + (timing ? 1 : 2))
        // Vary the opaque words independently of the pre-redraw list.
        for (offset, value): (Int, UInt32) in [
            (0, 0x2050_4F49), (4, 80), (8, 19), (16, high ? 0x6000_0000 | echo : echo),
            (20, high ? 0xF812_FDC7 : 0), (32, 40), (36, 0x00C0_2004), (48, 1),
            (60, op.opcode), (64, 36), (68, 1), (72, 1), (76, timing ? 1080 : 1),
            (80, timing ? 2340 : 1), (84, timing ? 60 << 16 : 2), (88, timing ? 12 : 32), (92, 13),
        ] { bytes.putLE(value, at: entry + offset) }
        let changed = [18, 19, 20, 24, 28, 56, 60, 64, 68, 72, 76, 80, 84] + (timing ? [] : [88])
        let reply = try testAFKReply(queued, peer, bytes, word, next: next, extraFields: changed)
        try check(reply.redrawHPD == last.redrawHPD && reply.wakeTiming == last.wakeTiming && reply.wakeColor == last.wakeColor)
        try check(reply.timing == last.timing && reply.color == last.color && reply.finalTiming == nil && reply.finalColor == nil)
        try check(reply.layer == last.layer && reply.swapID == last.swapID && reply.endResult == 0)
        try check(reply.redrawTiming == .init(valid: 1, width: 1080, height: 2340, fpsRaw: 60 << 16, word4: 12, word5: 13))
        if timing { try check(reply.redrawColor == nil && reply.phase == .timingReply) }
        else {
            try check(reply.redrawColor == .init(valid: 1, colorimetry: 1, eotf: 1, encoding: 2, bpp: 32, word5: 13))
            try check(reply.phase == .colorReply)
        }
        try check(reply.canPost(.color) == timing && !reply.canPost(.timing) && !reply.canPost(.setMode))
        for extra in [false, true] {
            var bad = peer, copy = bytes
            if extra {
                copy.putLE(UInt32(next + 64), at: rx + 128)
            } else {
                copy.putLE(high ? echo : 0x6000_0000 | echo, at: entry + 16)
                copy.putLE(high ? UInt32(0) : 0xF812_FDC7, at: entry + 20)
            }
            let before = copy
            try check(bad.transfer(.init(offset: 0x4820, first: word, second: 35)) != nil)
            try copy.withUnsafeMutableBytes { try bad.receiveAFK($0) }
            try check(try bad.pendingMessages().count == 1 && before == copy && bad.afk?.query == op)
            try check(bad.afk?.redrawTiming == peer.afk?.redrawTiming && bad.afk?.redrawColor == nil)
        }
        try check(peer.transfer(.init(offset: 0x4820, first: word, second: 35)) != nil)
        try bytes.withUnsafeMutableBytes { try peer.receiveAFK($0) }
    }
}

private func testAFKFinalHPD(_ complete: VPhoneASCFIFOTrace, _ initial: Data) throws {
    guard let last = complete.afk else { throw TestFailure("Missing final swap") }
    var peer = complete, bytes = initial
    let rx = 16384, entry = rx + 192 + 2752, tx = 192 + 5248
    var busy = bytes
    busy.putLE(UInt32(0), at: 64)
    let before = busy
    try busy.withUnsafeMutableBytes { try check(try !peer.sendAFK(.hpd, in: $0)) }
    try check(busy == before && peer.afk?.phase == .endReply && peer.afk?.sequence == 29)
    try bytes.withUnsafeMutableBytes { try check(try peer.sendAFK(.hpd, in: $0)) }
    try check(bytes.u32(tx + 16) == 0x1E02 && bytes.u32(tx + 60) == 3 && bytes.u32(128) == 5376)
    let queued = peer
    try check(peer.transfer(.init(offset: 0x4810, first: nil, second: nil))?.0 == 0x00A2_0000_0000_0000)
    try bytes.withUnsafeMutableBytes { try check(try !peer.sendAFK(.hpd, in: $0)) }
    bytes.putLE(UInt32(5376), at: 64)
    bytes.putLE(UInt32(2880), at: rx + 128)
    for (index, value): (Int, UInt32) in [
        (0, 0x2050_4F49), (4, 64), (8, 19), (16, 0x1E02), (20, 0x438),
        (32, 24), (36, 0x00C0_2004), (48, 1), (52, 0x438), (60, 3), (64, 20), (68, 1), (72, 1), (76, 1),
    ] { bytes.putLE(value, at: entry + index) }
    let notification: UInt64 = 0x0085_0AC0_0B40_0AC0
    let reply = try testAFKReply(queued, peer, bytes, notification, next: 2880, extraFields: [20, 21, 56, 60, 64, 68])
    try check(reply.hpd == last.hpd && reply.finalHPD == last.hpd && reply.sequence == 30)
    try check(reply.finalHPDFields == .init(word4: 1080, word36: 1080))
    try check(reply.endResult == last.endResult && reply.endFields == last.endFields && reply.swapID == last.swapID)
    try check(reply.layer == last.layer && reply.previousSwap == last.previousSwap && reply.earlierSwaps == last.earlierSwaps)
    try check(!reply.canPost(.hpd) && !reply.canPost(.swapBegin) && reply.canPost(.timing))
    try check(!reply.canPost(.color) && !reply.canPost(.setMode))
    try testAFKFinalModes(peer, bytes, notification)
    for count in [UInt32(0), .max] {
        var other = peer, changed = bytes
        changed.putLE(count, at: entry + 72)
        try check(other.transfer(.init(offset: 0x4820, first: notification, second: 35)) != nil)
        try changed.withUnsafeMutableBytes { try other.receiveAFK($0) }
        try check(other.afk?.finalHPD?.timingCount == count && other.afk?.canPost(.timing) == false)
    }
    // Preserve both results if the response reports a changed connection.
    bytes.putLE(UInt32(0), at: entry + 68)
    try check(peer.transfer(.init(offset: 0x4820, first: notification, second: 35)) != nil)
    try bytes.withUnsafeMutableBytes { try peer.receiveAFK($0) }
    try check(peer.afk?.hpd?.connected == true && peer.afk?.finalHPD?.connected == false)
    try check(peer.afk?.canPost(.timing) == false)
}

private func testAFKFinalModes(_ sent: VPhoneASCFIFOTrace, _ initial: Data, _ notification: UInt64) throws {
    let rx = 16384, start = rx + 192
    for colors in [UInt32(1), 0, .max] {
        var peer = sent, bytes = initial
        bytes.putLE(colors, at: start + 2752 + 76)
        try check(peer.transfer(.init(offset: 0x4820, first: notification, second: 35)) != nil)
        try bytes.withUnsafeMutableBytes { try peer.receiveAFK($0) }
        for op in [VPhoneDCPAFK.Operation.timing, .color] {
            let timing = op == .timing
            let offset = timing ? 2880 : 3008, entry = start + offset
            let sequence: UInt32 = timing ? 31 : 32
            let next = offset + 128
            let word = UInt64(0x85) << 48 | UInt64(offset) << 32 | UInt64(next) << 16 | UInt64(offset)
            try bytes.withUnsafeMutableBytes { try check(try peer.sendAFK(op, in: $0)) }
            let queued = peer
            try check(peer.transfer(.init(offset: 0x4810, first: nil, second: nil))?.0 == 0x00A2_0000_0000_0000)
            bytes.putLE(UInt32(timing ? 5504 : 5632), at: 64)
            bytes.putLE(UInt32(next), at: rx + 128)
            for (index, value): (Int, UInt32) in [
                (0, 0x2050_4F49), (4, 80), (8, 19), (16, sequence << 8 | 2), (20, 1080),
                (32, 40), (36, 0x00C0_2004), (48, 1), (52, 1080), (60, op.opcode), (64, 36), (68, 1),
            ] { bytes.putLE(value, at: entry + index) }
            // Distinct records must not replace the ones used for SET_MODE.
            let words: [UInt32] = timing ? [1, 1080, 2340, 30 << 16, 2, 3] : [1, 1, 1, 2, 24, 7]
            for (i, value) in words.enumerated() { bytes.putLE(value, at: entry + 72 + i * 4) }
            let reply = try testAFKReply(queued, peer, bytes, word, next: next, extraFields: [20, 21, 56, 60, 64, 68])
            try check(reply.timing == sent.afk?.timing && reply.color == sent.afk?.color)
            try check(reply.finalTiming == .init(valid: 1, width: 1080, height: 2340, fpsRaw: 30 << 16, word4: 2, word5: 3))
            try check(reply.canPost(.color) == (timing && colors == 1))
            try check(!reply.canPost(.timing) && !reply.canPost(.setMode) && !reply.canPost(.swapBegin))
            if !timing {
                try check(reply.finalColor == .init(valid: 1, colorimetry: 1, eotf: 1, encoding: 2, bpp: 24, word5: 7))
            }
            if colors != 1 { break }
            try check(peer.transfer(.init(offset: 0x4820, first: word, second: 35)) != nil)
            try bytes.withUnsafeMutableBytes { try peer.receiveAFK($0) }
        }
    }
}

private func testAFKHPDReply(_ queued: VPhoneASCFIFOTrace, _ sent: VPhoneASCFIFOTrace, _ request: Data) throws {
    let rx = 16384
    let entry = rx + 192 + 192
    let recv: UInt64 = 0x0085_00C0_0140_00C0
    var bytes = request
    bytes.putLE(UInt32(128), at: 64)
    bytes.putLE(UInt32(320), at: rx + 128)
    for (index, value): (Int, UInt32) in [
        (0, 0x2050_4F49), (4, 64), (8, 19), (16, 0x102), (32, 24), (36, 0x00C0_2004),
        (48, 1), (60, 3), (64, 20), (68, 1), (72, 27), (76, 8),
    ] { bytes.putLE(value, at: entry + index) }
    let reply = try testAFKReply(queued, sent, bytes, recv, next: 320, extraFields: [56, 60, 64, 68])
    try check(reply.phase == .queried && reply.hpd?.connected == true && reply.powerResult == nil)
    try check(reply.hpd?.timingCount == 27 && reply.hpd?.colorCount == 8)
    try check(!reply.canPost(.timing) && !reply.canPost(.color))
}

private func testAFKReply(_ queued: VPhoneASCFIFOTrace, _ sent: VPhoneASCFIFOTrace, _ initial: Data,
                          _ recv: UInt64, next: Int, extraFields: [Int],
                          mode: VPhoneDCPAFK.ReplyMode = .normal) throws -> VPhoneDCPAFK {
    guard let cursor = sent.afk?.readCursor else { throw TestFailure("No AFK receive cursor") }
    let rx = 16384, entry = rx + 192 + cursor
    var bytes = initial
    func receive(_ peer: inout VPhoneASCFIFOTrace, _ data: inout Data, _ word: UInt64, _ endpoint: UInt64 = 35) throws {
        try check(peer.transfer(.init(offset: 0x4820, first: word, second: endpoint)) != nil)
        try data.withUnsafeMutableBytes { try peer.receiveAFK($0, mode: mode) }
    }
    func pending(_ peer: VPhoneASCFIFOTrace) throws {
        try check(try peer.pendingMessages().count == 1 && peer.afk?.phase == sent.afk?.phase)
        try check(peer.afk?.powerResult == sent.afk?.powerResult && peer.afk?.hpd == sent.afk?.hpd && peer.afk?.readCursor == cursor)
        try check(peer.afk?.offResult == sent.afk?.offResult && peer.afk?.offFields == sent.afk?.offFields)
        try check(peer.afk?.wakeResult == sent.afk?.wakeResult && peer.afk?.wakeFields == sent.afk?.wakeFields)
        try check(peer.afk?.wakeHPD == sent.afk?.wakeHPD && peer.afk?.wakeHPDFields == sent.afk?.wakeHPDFields)
        try check(peer.afk?.wakeHPDHeader == sent.afk?.wakeHPDHeader)
        try check(peer.afk?.redrawHPD == sent.afk?.redrawHPD)
        try check(peer.afk?.redrawTiming == sent.afk?.redrawTiming && peer.afk?.redrawColor == sent.afk?.redrawColor)
        try check(peer.afk?.wakeModeHeader == sent.afk?.wakeModeHeader && peer.afk?.wakeModeResult == sent.afk?.wakeModeResult)
        try check(peer.afk?.wakeModeFields == sent.afk?.wakeModeFields)
        try check(peer.afk?.wakeBeginHeader == sent.afk?.wakeBeginHeader && peer.afk?.nextEndHeader == sent.afk?.nextEndHeader)
        try check(peer.afk?.wakeTiming == sent.afk?.wakeTiming && peer.afk?.wakeColor == sent.afk?.wakeColor)
        try check(peer.afk?.query == sent.afk?.query && peer.afk?.timing == sent.afk?.timing && peer.afk?.color == sent.afk?.color)
        try check(peer.afk?.modeResult == sent.afk?.modeResult && peer.afk?.swapID == sent.afk?.swapID)
        try check(peer.afk?.layer == sent.afk?.layer && peer.afk?.layerResult == sent.afk?.layerResult)
        try check(peer.afk?.endResult == sent.afk?.endResult && peer.afk?.endFields == sent.afk?.endFields)
        try check(peer.afk?.previousSwap == sent.afk?.previousSwap)
        try check(peer.afk?.finalHPD == sent.afk?.finalHPD)
        try check(peer.afk?.finalHPDFields == sent.afk?.finalHPDFields)
        try check(peer.afk?.offHPDWord52 == sent.afk?.offHPDWord52)
        try check(peer.afk?.finalTiming == sent.afk?.finalTiming && peer.afk?.finalColor == sent.afk?.finalColor)
    }
    for (word, ep): (UInt64, UInt64) in [(recv, 32), (recv ^ 1, 35), (recv ^ (1 << 16), 35), (recv ^ (1 << 32), 35)] {
        var bad = sent
        try receive(&bad, &bytes, word, ep)
        try pending(bad)
        try check(bytes == initial)
    }
    var early = queued
    try receive(&early, &bytes, recv)
    try pending(early)
    try check(bytes == initial)
    let fields = [0, 4, 8, 12, 16, 17, 32, 36, 37, 38, 48, 52] + extraFields
    for index in [64, 128, rx + 64, rx + 128] + fields.map({ entry + $0 }) {
        var bad = sent
        var changed = initial
        changed[index] ^= 2
        let before = changed
        try receive(&bad, &changed, recv)
        try pending(bad)
        try check(changed == before)
    }
    var good = sent
    try receive(&good, &bytes, recv)
    guard let reply = good.afk else { throw TestFailure("Missing AFK reply") }
    try check(try good.pendingMessages().isEmpty && reply.readCursor == next)
    var expected = initial
    expected.putLE(UInt32(next), at: rx + 64)
    try check(bytes == expected)
    try receive(&good, &bytes, recv)
    try check(try good.pendingMessages().count == 1 && bytes == expected)
    return reply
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
