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
    try check(peer.transfer(request) != nil)
    try peer.offerAFKMemory(memory)
    try check(try peer.pendingMessages().count == 1 && peer.messagesForIOP == 0)
}
