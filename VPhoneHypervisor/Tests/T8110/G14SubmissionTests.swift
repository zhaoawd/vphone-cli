import Foundation

func testG14Submission(_ board: VPhoneD16Board) throws {
    let code = Data(base64Encoded: "chkQBAURwA4AyPIAOAA6AcgCAhAahcYCAQAaicSCAgB+DcoKgABFAcQOAMjyAIgA")!
    let diagnostic = try VPhoneFrameTrace.diagnostic(board, shader: code, useCDM: true)
    try testCDMGridPages(board, shader: code)
    let sample = try diagnostic.withFirmwareQueue()
    let trace = try JSONDecoder().decode(VPhoneFrameTrace.self, from: JSONEncoder().encode(sample))
    try check(trace.commandStream == nil && trace.dispatches == nil && trace.submission?.channel == 2)
    let memory = try VPhoneFrameMemory(trace, board: board)
    try memory.configureDisplay()
    let work = try memory.inspectSubmission()
    try check(work.commands.address == diagnostic.commandStream?.address)
    try check(work.commands.length == 40 && work.event == 67 && work.stampValue == 0x200)
    try check(work.consumer == 0xFF && work.next == 0 && work.context == 2)
    let fw = VPhoneDMA(memory.ram, .uat(contexts: trace.contexts, context: 0))
    func read(_ address: UInt64) throws -> UInt32 { try fw.capture(at: address, count: 4).data.u32(0) }
    try check(try read(work.stamp) == 0x100 && read(work.firmwareStamp) == 0x100)
    try check(try read(work.queuePointers) == 3 && read(work.channelState) == 255)
    try check(try read(work.eventState + 0x20) == 255)
    let scalar: VPhoneAGXDispatch.Run = { bytes, input, count in
        try check(bytes == code)
        return (try VPhoneAGXComputeProgram(code: bytes).evaluate(input, threads: count), false)
    }
    try check(try memory.runCompute(scalar).count == 1)
    try check(try read(work.stamp) == 512 && read(work.firmwareStamp) == 512)
    try check(try read(work.queuePointers) == 0 && read(work.queuePointers + 0x30) == 0)
    try check(try read(work.channelState) == 0 && read(work.eventState + 0x20) == 0)
    try check(try read(work.eventMessage) == 1 && read(work.eventMessage + 12) == 8)
    try check(memory.completion?.event == 67)
    try check(try memory.prepare().input.pixels.last?.prefix(4) == Data([0, 0, 64, 255]))
    try rejects { _ = try memory.inspectSubmission() }
    let broken = try VPhoneFrameMemory(trace, board: board)
    try broken.configureDisplay()
    try rejects { _ = try broken.runCompute { _, _, _ in ([], false) } }
    try check(broken.completion == nil)
    try rejects { _ = try broken.prepare() }
    try check(try broken.inspectSubmission().event == 67)
    let external = try VPhoneFrameMemory(trace, board: board)
    try external.configureDisplay()
    let ap = try VPhoneRTKitDiagnostic(external.bus, .graphics)
    _ = try ap.start()
    try rejects { _ = try external.runCompute(guestSubmitted: true, scalar) }
    try ap.send(0x0081_0080_0000_4000, endpoint: 32)
    try ap.send(0x0083_0000_0000_0002, endpoint: 33)
    try check(try external.bus.coprocessor(.graphics).hasSubmission)
    _ = try external.runCompute(guestSubmitted: true, scalar)
    try check(try ap.receive().data == 0x42 << 48)
    try rejects { _ = try ap.receive() }
    try check(try !external.bus.coprocessor(.graphics).hasSubmission)
    let stale = try VPhoneFrameMemory(trace, board: board)
    try stale.configureDisplay()
    try rejects {
        _ = try stale.runCompute { bytes, input, count in
            let controller = try stale.bus.coprocessor(.graphics)
            try controller.write(0x44, 4, 0)
            return try scalar(bytes, input, count)
        }
    }
    try check(stale.completion == nil)
    try check(try stale.inspectSubmission().stampValue == 512)
    let gated = try VPhoneFrameMemory(trace, board: board)
    try gated.configureDisplay()
    guard let address = try board.powerPath("gfx-asc").first?.address else { throw TestFailure("Missing GFX gate") }
    var powerLost = false
    try rejects {
        _ = try gated.runCompute { bytes, input, count in
            try gated.bus.write(address, size: 4, value: 0)
            powerLost = true
            return try scalar(bytes, input, count)
        }
    }
    try check(powerLost && gated.completion == nil)
    try check(try gated.inspectSubmission().stampValue == 512)
    var invalid = trace
    invalid.submission?.channel = 3
    try rejects { _ = try VPhoneFrameMemory(invalid, board: board).inspectSubmission() }
    invalid = trace
    invalid.submission?.initData = .max
    try rejects { _ = try VPhoneFrameMemory(invalid, board: board).inspectSubmission() }
    invalid = trace
    invalid.commandStream = diagnostic.commandStream
    try rejects { _ = try VPhoneFrameMemory(invalid, board: board) }
    let changed = try VPhoneFrameMemory(trace, board: board)
    let writer = VPhoneDMA(changed.ram, .uat(contexts: trace.contexts, context: 0))
    func set(_ address: UInt64, _ value: UInt32) throws {
        let output = try writer.destination(at: address, count: 4)
        try output.commit(withUnsafeBytes(of: value.littleEndian) { Data($0) })
    }
    try set(work.eventState, 0) // next write would consume the last free slot
    try rejects { _ = try changed.inspectSubmission() }
    try set(work.eventState, 255)
    try set(work.workAddress + 0x10, 3)
    try rejects { _ = try changed.inspectSubmission() }
    try set(work.workAddress + 0x10, 2)
    try set(work.workAddress + 0x22C, 0)
    try rejects { _ = try changed.inspectSubmission() }
}
