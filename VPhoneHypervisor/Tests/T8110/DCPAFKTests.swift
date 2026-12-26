import Foundation

func testAFKBuffer(_ online: VPhoneASCFIFOTrace, _ memory: VPhoneDCPServiceMemory, _ base: UInt64) throws {
    typealias Pair = VPhoneASCFIFOTrace.Pair
    let read = Pair(offset: 0x4810, first: nil, second: nil)
    let ack = Pair(offset: 0x4820, first: 0x00A0_0000_0000_0100, second: 35)
    let request = Pair(offset: 0x4820, first: 0x0089_0000_0200_CAFE, second: 35)
    var peer = online
    try peer.startDisplayEndpoint(35)
    try check(peer.transfer(read)?.0 == 0x0050_0023_0000_0002)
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
        try post(tx, to: &link, in: shared)
        try check(try link.pendingMessages().count == 1 && link.messagesForIOP == 0)
    }
}
