import Foundation

func testG14VertexDispatch(_ board: VPhoneD16Board) throws {
    let program = try VPhoneAGXRenderProgram(vertex: uvVertex, fragment: textureFragment)
    let vertices = VPhoneG14VertexDispatch()
    let sample = try VPhoneFrameTrace.diagnostic(board, shader: scaleCode, useCDM: true, vertices: vertices)
    let queued = try sample.withFirmwareQueue()
    let trace = try queued.withGeometry(program, textureLayout: .gpu, shape: .rebind, vertices: vertices)
        .withGraphicsQueues()
    let control = try VPhoneFrameTrace.diagnostic(board).withGeometry(program, textureLayout: .gpu, shape: .rebind)
    let standard = try VPhoneFrameMemory(control, board: board)
    try standard.configureDisplay()
    guard let expected = try standard.prepare().input.geometry.values.first else { throw TestFailure("Missing rebind mesh") }
    try rejects { _ = try VPhoneFrameTrace.diagnostic(board, vertices: vertices) }
    try rejects { _ = try queued.withGeometry(program, shape: .strip, vertices: vertices) }
    try rejects { _ = try VPhoneFrameTrace.diagnostic(board).withGeometry(program, shape: .rebind, vertices: vertices) }
    for fail in [true, false] {
        let memory = try VPhoneFrameMemory(trace, board: board)
        let gpu = VPhoneDMA(memory.ram, .uat(contexts: trace.contexts, context: trace.context))
        try memory.configureDisplay()
        let launches = try memory.decodeCommands()
        try check(launches.map { $0.dispatch.threads } == [16384, 12])
        try check(launches[1].dispatch.inputAddress == vertices.input && launches[1].dispatch.outputAddress == vertices.output)
        let work = try memory.inspectGraphics(reservingComputeSlot: true)
        let page = work.commands.address
        let empty = Data(count: 12 * 16)
        try rejects { _ = try gpu.destination(at: vertices.input, count: empty.count) }
        _ = try gpu.destination(at: vertices.output, count: empty.count)
        try check(try gpu.capture(at: vertices.output, count: empty.count).data == empty)
        try check(try gpu.capture(at: page + 0xC00, count: empty.count).data == empty)
        for i in 0 ..< 3 {
            let table = try gpu.capture(at: page + 0x400 + UInt64(16 * i), count: 16).data
            try check(table.u64(0) == vertices.output + UInt64(64 * i))
            try check(table.u64(8) == page + 0xE00 + UInt64(32 * i))
        }
        try rejects { _ = try memory.prepare() }
        let compute: VPhoneAGXDispatch.Run = { code, input, count in
            var values = try VPhoneAGXComputeProgram(code: code).evaluate(input, threads: count)
            if fail && count == 12 { values[0] = 0 }
            return (values, false)
        }
        if fail {
            try rejects { _ = try memory.runCompute(compute) }
            try check(memory.completion == nil && memory.graphicsCompletion == nil)
            try check(try gpu.capture(at: vertices.output, count: empty.count).data == empty)
            try rejects { _ = try memory.prepare() }
            continue
        }
        let reports = try memory.runCompute(compute)
        try check(reports.map(\.outputBytes) == [262144, 192] && memory.completion?.event == 67)
        let target = try gpu.mapping(at: trace.target.address, count: trace.target.byteCount())
        let submission = try memory.prepare()
        guard let mesh = submission.input.geometry[work.commands.layer] else { throw TestFailure("Missing generated mesh") }
        try check(mesh.vertices == expected.vertices && mesh.indices == expected.indices)
        try check(mesh.reference() == expected.reference())
        let output = try gpu.capture(at: vertices.output, count: empty.count)
        try memory.ram.store(Data([output.data[0] ^ 1]), at: output.ranges[0].lowerBound)
        try rejects { try memory.commit(submission, bytes: Data(count: try trace.target.byteCount())) }
        try target.validate()
        try check(memory.graphicsCompletion == nil)
    }
    // Move one corner through the compute input alone, leaving the VDM
    // and its uniform table unchanged.
    let moved = try VPhoneFrameMemory(trace, board: board)
    try moved.configureDisplay()
    let original = try moved.ram.copy(at: trace.ramBase + vertices.input, count: 16)
    var input = original
    input.putLE((Float(bitPattern: original.u32(8)) + 0.25).bitPattern, at: 8)
    try moved.ram.store(input, at: trace.ramBase + vertices.input)
    _ = try moved.runCompute { code, values, count in
        (try VPhoneAGXComputeProgram(code: code).evaluate(values, threads: count), false)
    }
    guard let changed = try moved.prepare().input.geometry.values.first else { throw TestFailure("Missing moved mesh") }
    try check(changed.vertices[0].x == expected.vertices[0].x + 0.125)
    try check(changed.vertices.dropFirst() == expected.vertices.dropFirst() && changed.reference() != expected.reference())
    print("Verified a second CDM launch supplying 12 positions to three VDM bindings and stale output rejection")
}
