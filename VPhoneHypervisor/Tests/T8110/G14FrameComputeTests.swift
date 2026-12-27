import Foundation

func testG14FrameCompute(_ board: VPhoneD16Board, _ program: VPhoneAGXRenderProgram,
                         _ fill: VPhoneAGXRenderProgram) throws {
    let scalar: VPhoneAGXDispatch.Run = { bytes, input, count in
        (try VPhoneAGXComputeProgram(code: bytes).evaluate(input, threads: count), false)
    }
    for placement: VPhoneG14VDMPlacement in [.contiguous, .linked, .called] {
        let indirect = placement != .contiguous
        let loop = try VPhoneG14Loop(board: board, compute: scaleCode, draw: program, count: 260,
                                    background: indirect ? fill : nil, doubleBuffered: indirect,
                                    vdmPlacement: placement, indirectCDM: indirect, chainedCDM: indirect, frameCompute: true)
        let memory = loop.memory, args = loop.descriptor
        let trace = memory.trace, ram = memory.ram
        try memory.configureDisplay()
        let first = try memory.inspectSubmission()
        let launches = try memory.decodeCommands()
        let app = VPhoneDMA(ram, .uat(contexts: trace.contexts, context: trace.context))
        let fw = VPhoneDMA(ram, .uat(contexts: trace.contexts, context: 0))
        let input: UInt64 = 0xDC_8000, output: UInt64 = 0xDC_C000
        try check(loop.frameCompute != nil && args.u64(112) == 1 && args.u64(120) == input)
        try check(launches.last?.address == args.u64(128) && launches.last?.dispatch.threads == 9)
        try check(launches.last?.dispatch.outputAddress == output && launches.last?.dispatch.inputAddress == input)
        try check(loop.writablePages.count == 10)
        for page in [first.commands.address, 0x1C_0000, input, output] {
            try check(!loop.writablePages.contains(trace.ramBase + page - page % 0x4000))
        }
        try check(loop.writablePages.contains(args.u64(104)))
        try check(try ram.word(at: args.u64(104)) == input)
        let peer = try VPhoneRTKitDiagnostic(memory.bus, .graphics)
        _ = try peer.start()
        try peer.send(0x0081_0080_0000_4000, endpoint: 0x20)
        try peer.send(0x0083_0000_0000_0002, endpoint: 0x21)
        let reports = try memory.runCompute(guestSubmitted: true, scalar)
        try check(reports.map(\.threads) == (indirect ? [16384, 16384, 9] : [16384, 9]))
        try check(try peer.receive().data == 0x42 << 48)
        try loop.validateDraw(frame: 1)
        try rejects { try loop.validateDraw(frame: 2) }
        let positions = try app.capture(at: output, count: 288).data
        try check(positions.suffix(144) == Data(count: 144))
        try peer.send(0x0083_0000_0000_0000, endpoint: 0x21)
        try peer.send(0x0083_0000_0000_0001, endpoint: 0x21)
        let draw = try memory.prepare()
        try memory.commit(draw, bytes: draw.input.reference())
        try loop.validateCompletion(frame: 1)
        try check(try peer.receive().data == 0x42 << 48)
        func set(_ slot: Int, _ offset: UInt64, _ value: UInt32) throws {
            try ram.store(withUnsafeBytes(of: value.littleEndian) { Data($0) }, at: args.u64(slot) + offset)
        }
        func rejectNext() throws {
            try rejects { _ = try loop.runNextCompute(frame: 2, scalar) }
            try check(try app.capture(at: output, count: 288).data == positions)
            try check(try fw.capture(at: first.stamp, count: 4).data.u32(0) == 512)
        }
        try peer.send(0x0083_0000_0000_0002, endpoint: 0x21)
        try ram.storeWord(args.u64(128), at: args.u64(152) + 0x78)
        try set(152, 0x298, 768)
        try set(144, 0x40, 1)
        try set(136, 32, 1)
        try ram.storeWord(input + 144, at: args.u64(104))
        try rejectNext() // Unconsumed event pair
        try set(40, 0, 1)
        try set(144, 0x40, 2)
        try rejectNext()
        try set(144, 0x40, 1)
        try set(152, 0x298, 512)
        try rejectNext()
        try set(152, 0x298, 768)
        try ram.storeWord(input, at: args.u64(104))
        try rejectNext()
        try ram.storeWord(input + 144, at: args.u64(104))
        try ram.storeWord(first.commands.address, at: args.u64(152) + 0x78)
        try rejectNext()
        try ram.storeWord(args.u64(128), at: args.u64(152) + 0x78)
        if indirect {
            // A fresh RTKit session cannot continue the preceding session's draw.
            _ = try peer.start()
            try peer.send(0x0081_0080_0000_4000, endpoint: 0x20)
            _ = try memory.bus.coprocessor(.graphics).pop()
            try peer.send(0x0083_0000_0000_0002, endpoint: 0x21)
            try rejectNext()
            continue
        }
        let next = try loop.runNextCompute(frame: 2, scalar)
        try check(next.threads == 9 && next.outputBytes == 144)
        try check(try peer.receive().data == 0x42 << 48)
        try loop.validateDraw(frame: 2)
        try check(memory.completion?.stamp == 768 && memory.completion?.head == 1)
        let updated = try app.capture(at: output, count: 288).data
        for i in 0 ..< 9 {
            let x = i * 16
            try check(Float(bitPattern: updated.u32(x)) == Float(bitPattern: positions.u32(x)) + 1 / 128)
            try check(updated[x + 4 ..< x + 16] == positions[x + 4 ..< x + 16])
        }
        try check(updated.suffix(144) == positions.suffix(144))
        try rejects { _ = try loop.runNextCompute(frame: 2, scalar) }
        try rejects { try loop.validateDraw(frame: 3) }
    }
    print("Verified per-frame CDM queue, phase, event acknowledgement, stamp progression and reset rejection")
}
