import Foundation

func testDCPSwap() throws {
    let frame = VPhoneFrameSurface(address: 65536, width: 1125, height: 2436, stride: 4544)
    let body = try VPhoneDCPDiagnostic.submitBody(frame, swap: 41, surface: 77)
    try check(body.count == 7000 && body.u32(152) == 41)
    try check(body.u32(1288 + 11) == 0x4247_5241 && body.u64(3512) == 65536)
    try check(body.u32(1288 + 41) == 4544 * 2436)
    let swap = try VPhoneDCPSwap(body, expected: 41)
    try check(swap.frame == frame && swap.surface == 77)
    try rejects { _ = try VPhoneDCPSwap(body, expected: 42) }
    try rejects { _ = try VPhoneDCPSwap(body.dropLast(), expected: 41) }
    try rejects { _ = try VPhoneDCPSwap(Data(count: 6276), expected: 41) }
    // Enabled layers, source clipping, tiling, format, stride, data offset,
    // width, protection, surface ID, plane layout, compression and null flags.
    for offset in [332, 172, 1288, 1299, 1309, 1317, 1321, 1333, 1341, 1418, 1625, 6986, 6988, 6991] {
        var broken = body
        broken[offset] ^= 1
        try rejects("Invalid DCP field at \(offset)") { _ = try VPhoneDCPSwap(broken, expected: 41) }
    }
    var overflow = body
    overflow.replaceSubrange(3512 ..< 3520, with: repeatElement(0xFF, count: 8))
    try rejects { _ = try VPhoneDCPSwap(overflow, expected: 41) }
    let message = try VPhoneDCPPacket("A407", input: body, outputBytes: 12)
    try check(message.data.prefix(4).elementsEqual("704A".utf8))
    try check(message.data.count == 7024)
    let parsed = try VPhoneDCPPacket(message.data)
    try check(parsed.input == body && parsed.outputBytes == 12 && parsed.tag == "A407")
    var bad = message.data
    bad[7] = 0xFF
    try rejects { _ = try VPhoneDCPPacket(bad) }
    try rejects { _ = try VPhoneDCPPacket(message.data.dropLast()) }
    try rejects { _ = try VPhoneDCPPacket("A407", input: Data(), outputBytes: .max) }
    try rejects { _ = try VPhoneDCPPacket("A4041", input: Data(), outputBytes: 0) }
}

func testTargetDCP(_ board: VPhoneD16Board) throws {
    let trace = try VPhoneFrameTrace.diagnostic(board)
    let memory = try VPhoneFrameMemory(trace, board: board, reserveDisplayIPC: true)
    try memory.configureDisplay()
    let work = try memory.prepare()
    var expected = Data(count: try trace.target.byteCount())
    expected[0] = 97
    expected[0x5001] = 64
    expected[expected.count - 1] = 78
    _ = try memory.publish(work, bytes: expected)
    let dcp = try VPhoneDCPDiagnostic(memory)
    func query(_ input: Data = Data(count: 12), outputBytes: Int = 8) throws -> Data {
        var command = try VPhoneDCPPacket("A103", input: input, outputBytes: outputBytes).data
        command.replaceSubrange(command.count - outputBytes ..< command.count,
                                with: repeatElement(0xA5, count: outputBytes))
        try memory.ram.store(command, at: dcp.shared + 64)
        try dcp.transfer(UInt64(command.count) << 32 | 64 << 16 | 0x202)
        try check(try dcp.ap.receive() == .init(endpoint: 0x37, data: 0x242))
        let response = try memory.ram.copy(at: dcp.shared + 64, count: command.count)
        try check(response.dropLast(outputBytes) == command.dropLast(outputBytes))
        return Data(response.suffix(outputBytes))
    }
    try rejects { _ = try query() }
    try dcp.connect()
    try rejects { _ = try query(Data(count: 8)) }
    try rejects { _ = try query(outputBytes: 4) }
    for index in [8, 9, 10, 11] {
        var input = Data(count: 12)
        input[index] = 1
        try rejects { _ = try query(input) }
        try check(try memory.ram.copy(at: dcp.shared + 88, count: 8) == Data(repeating: 0xA5, count: 8))
        try rejects { _ = try dcp.ap.receive() }
    }
    let size = try query()
    try check(size.u32(0) == board.width && size.u32(4) == board.height)
    try check(try query() == size && dcp.endpoint.idle)
    try rejects { try dcp.transfer(0x342) }
    try rejects { try dcp.transfer(0xFFFF_8000_0000_0202) }
    try rejects { try dcp.transfer(0x0000_0100_7FC0_0202) }
    let first = try dcp.begin()
    try check(first == 1)
    try rejects { _ = try query() }
    try rejects { _ = try dcp.begin() }
    try rejects { try dcp.submit(first + 1) }
    try dcp.submit(first)
    try rejects { _ = try query() }
    try rejects { _ = try dcp.ap.receive() }
    try rejects { _ = try dcp.begin() }
    try rejects { try dcp.complete(first) { _, _ in throw VPhoneT8110Error("Simulated presentation failure") } }
    try rejects { _ = try dcp.ap.receive() }
    let (link, remote) = try VPhoneDCPLiveLink.pair()
    let peer = try VPhoneDCPLiveLink(remote)
    let before = try memory.ram.copy(at: dcp.shared + 0x40000, count: 1763)
    try peer.sendReply(.init(id: 1, sequence: 8, writes: 35, first: trace.displayAddress,
                             second: trace.displayAddress, endResult: 1, txWraps: 0, rxWraps: 0,
                             txCursor: 1216, rxCursor: 960), Data([0]))
    try rejects {
        try dcp.complete(first) { layout, bytes in _ = try link.receiveReply(1, layout, bytes, after: nil) }
    }
    try check(try memory.ram.copy(at: dcp.shared + 0x40000, count: 1763) == before)
    try check(dcp.endpoint.hasQueuedSwap)
    try rejects { _ = try dcp.ap.receive() }
    var frames = 0
    try dcp.complete(first) { layout, bytes in
        try check(layout.address == trace.displayAddress && layout.width == board.width && layout.height == board.height)
        try check(bytes == expected && layout.stride == trace.target.stride)
        frames += 1
    }
    try check(frames == 1)
    try rejects { try dcp.complete(first) { _, _ in throw TestFailure("Repeated presentation") } }
    let second = try dcp.begin()
    try check(second == 2)
    try dcp.submit(second)
    let queued = try memory.ram.copy(at: dcp.shared + 0x40000, count: 1763)
    let prior = VPhoneDCPLiveLink.Reply(id: 1, sequence: 8, writes: 35, first: trace.displayAddress,
                                       second: trace.displayAddress, endResult: 0, txWraps: 0, rxWraps: 0,
                                       txCursor: 1216, rxCursor: 960)
    let (local, socket) = try VPhoneDCPLiveLink.pair()
    let worker = try VPhoneDCPLiveLink(socket)
    try worker.sendReply(.init(id: 2, sequence: 11, writes: 34, first: trace.displayAddress, second: trace.displayAddress,
                               endResult: 0, txWraps: 1, rxWraps: 0, txCursor: 1792, rxCursor: 1216), Data([0]))
    var delivered = false
    try rejects {
        try dcp.complete(second) { layout, bytes in
            delivered = true
            _ = try local.receiveReply(2, layout, bytes, after: prior)
        }
    }
    try check(delivered && dcp.endpoint.hasQueuedSwap)
    try check(try memory.ram.copy(at: dcp.shared + 0x40000, count: 1763) == queued)
    try rejects { _ = try dcp.ap.receive() }
    try memory.ram.storeWord(0, at: work.destination.ranges[0].lowerBound)
    try rejects { try dcp.complete(second) { _, _ in throw TestFailure("Stale display backing") } }
    try rejects { _ = try dcp.ap.receive() }
    let remapped = try VPhoneDCPDiagnostic(memory)
    try remapped.connect()
    try memory.bus.write(board.devices["dart-dcp"]!.base + 0x80, size: 4, value: 0)
    try rejects { _ = try remapped.begin() }
    let reset = try VPhoneDCPDiagnostic(memory)
    try reset.connect()
    let power = try board.powerPath("dcp").last!.address!
    try memory.bus.write(power, size: 4, value: 0)
    try memory.bus.write(power, size: 4, value: 15)
    try rejects { _ = try reset.begin() }
}
