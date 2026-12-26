import Foundation

let scaleCode = Data(base64Encoded: "chkQBAURwA4AyPIAOAA6AcgCAhAahcYCAQAaicSCAgB+DcoKgABFAcQOAMjyAIgA")!

func testG14Graphics(_ board: VPhoneD16Board) throws {
    let program = try VPhoneAGXRenderProgram(vertex: clipCode, fragment: amberCode)
    let basic = try VPhoneFrameTrace.diagnostic(board, shader: scaleCode, useCDM: true)
    let queued = try basic.withFirmwareQueue().withGeometry(program)
    let sample = try queued.withGraphicsQueues()
    let trace = try JSONDecoder().decode(VPhoneFrameTrace.self, from: JSONEncoder().encode(sample))
    try check(trace.geometry == nil && trace.graphics != nil)
    let frame = try VPhoneFrameMemory(trace, board: board)
    let job = try frame.inspectGraphics()
    try check(job.tiler.event == 17 && job.render.event == 73)
    try check(job.tiler.head == 0 && job.render.head == 1)
    try check(job.tiler.stampValue == 0x300 && job.render.stampValue == 0x400)
    try check(job.commands.address == queued.geometry?.first?.address)
    try check(job.commands.layer == queued.layers.count - 1 && job.commands.length == 72)
    try check(job.tilesX == 8 && job.tilesY == 4 && job.cacheLines == 1024)
    let writer = VPhoneDMA(frame.ram, .uat(contexts: trace.contexts, context: 0))
    func corrupt(_ address: UInt64) throws {
        let original = try writer.capture(at: address, count: 1).data
        try writer.destination(at: address, count: 1).commit(Data([original[0] ^ 1]))
        try rejects { _ = try frame.inspectGraphics() }
        try writer.destination(at: address, count: 1).commit(original)
    }
    for offset: UInt64 in [0, 0xC, 0x50, 0xB0, 0xE8, 0xF8, 0x3D0, 0x3D4, 0x474, 0x47C,
                           0x480, 0x484, 0x570, 0x578, 0x580, 0x584] {
        try corrupt(job.tiler.workAddress + offset)
    }
    for offset: UInt64 in [0, 0xC, 0x14, 0x1C, 0x40, 0x50, 0x78, 0xB8, 0xBC, 0x190, 0x1F0,
                           0x200, 0x3F0, 0x408, 0x8D0, 0x8D8, 0x8E0, 0x8E4] {
        try corrupt(job.render.workAddress + offset)
    }
    for offset: UInt64 in [0, 4, 12, 16, 20] { try corrupt(job.barrier + offset) }
    for offset: UInt64 in [0, 4, 12, 0x2C, 0x34, 0x54] { try corrupt(job.startTiler + offset) }
    for offset: UInt64 in [0, 4, 12, 0x2C, 0x34, 0x3C, 0x44, 0x4C, 0x8C, 0x94, 0x18C] {
        try corrupt(job.startRender + offset)
    }
    var invalid = trace
    invalid.geometry = queued.geometry
    try rejects { _ = try VPhoneFrameMemory(invalid, board: board) }
    invalid = trace
    invalid.graphics?.render = 0
    try rejects { _ = try VPhoneFrameMemory(invalid, board: board).inspectGraphics() }
    invalid = trace
    invalid.layers[job.commands.layer].source.stride += 4
    try rejects { _ = try VPhoneFrameMemory(invalid, board: board).inspectGraphics() }
    try rejects { _ = try basic.withGeometry(program).withGraphicsQueues() }
    var truncated = try basic.withFirmwareQueue().withGeometry(program, shape: .multi)
    truncated.geometry?[0].length = 80
    try rejects { _ = try truncated.withGraphicsQueues() }
    try testRemappedEncoder(queued, board)
    try check(try frame.inspectGraphics().tiler.stampValue == 0x300)
    try testGraphicsCompletion(trace, board)
    try testIndexedGraphics(basic, board)
    try testProgramChanges(basic, board)
    try testG14IndexPages(board)
    try testG14VertexDispatch(board)
    print("Verified G14 TA, barrier, 3D, StartTA/Start3D and attachment binding")
}

private func testRemappedEncoder(_ sample: VPhoneFrameTrace, _ board: VPhoneD16Board) throws {
    var trace = sample
    guard let source = trace.geometry?.first,
          let region = trace.regions.firstIndex(where: { $0.address == trace.ramBase + source.address }),
          let tables = trace.regions.firstIndex(where: { $0.address == trace.contexts }) else {
        throw TestFailure("Missing synthetic VDM or UAT")
    }
    // Keep the encoder VA and move its page, including all referenced state.
    let physical = trace.ramBase + 0xFC_8000
    let page = VPhoneDeviceRAM.pageSize
    let pte = 3 * page + Int(source.address / UInt64(page)) * 8
    var data = trace.regions[tables].data
    data.putLE(physical | 0x00E0_0000_0000_0443, at: pte)
    trace.regions[tables] = .init(address: trace.contexts, data: data)
    trace.regions[region] = .init(address: physical, data: trace.regions[region].data)
    let converted = try trace.withGraphicsQueues()
    let commands = try VPhoneFrameMemory(converted, board: board).inspectGraphics().commands
    try check(commands.address == source.address && commands.length == source.length)
    trace.geometry?[0].length = source.length + 16
    try rejects { _ = try trace.withGraphicsQueues() }
}

private func testProgramChanges(_ basic: VPhoneFrameTrace, _ board: VPhoneD16Board) throws {
    let fill = try VPhoneAGXRenderProgram(vertex: clipCode, fragment: amberCode)
    let sample = try VPhoneAGXRenderProgram(vertex: uvVertex, fragment: textureFragment)
    let color = try VPhoneAGXRenderProgram(vertex: colorVertex, fragment: colorFragment)
    let base = try basic.withFirmwareQueue()
    try rejects { _ = try base.withGeometry(fill, textureLayout: .gpu, overlay: color) }
    for (background, overlay) in [(fill, sample), (sample, fill), (sample, color), (color, sample)] {
        let trace = try base.withGeometry(background, textureLayout: .gpu, shape: .rebind,
                                          overlay: overlay).withGraphicsQueues()
        let frame = try VPhoneFrameMemory(trace, board: board)
        try frame.configureDisplay()
        let job = try frame.inspectGraphics(reservingComputeSlot: true)
        let stream = job.commands
        try check(stream.length == 184)
        _ = try frame.runCompute { bytes, input, count in
            (try VPhoneAGXComputeProgram(code: bytes).evaluate(input, threads: count), false)
        }
        let app = VPhoneDMA(frame.ram, .uat(contexts: trace.contexts, context: trace.context))
        let fw = VPhoneDMA(frame.ram, .uat(contexts: trace.contexts, context: 0))
        let page = UInt64(VPhoneDeviceRAM.pageSize)
        let pte = trace.contexts + 3 * page + (stream.address / page + 1) * 8
        let entry = try frame.ram.word(at: pte)
        try frame.ram.storeWord(0, at: pte)
        try rejects { _ = try frame.prepare() }
        try frame.ram.storeWord(entry, at: pte)
        let pending = try frame.prepare()
        guard let pass = pending.input.passes[stream.layer] else { throw TestFailure("Missing multi-program layer") }
        try check(pass.meshes.map(\.program) == [background, overlay])
        try check(pass.meshes.map(\.triangleCount) == [6, 3])
        let back = pass.meshes[0].reference(), front = pass.meshes[1].reference(), pixels = pass.reference()
        try check(pixels != back && pixels != front)
        for i in stride(from: 0, to: pixels.count, by: 4) {
            try check(pixels.u32(i) == (front[i + 3] == 255 ? front.u32(i) : back.u32(i)))
        }
        let target = try app.mapping(at: trace.target.address, count: trace.target.byteCount())
        let event = try fw.mapping(at: job.eventMessage, count: 56)
        let output = pending.input.reference()
        let shader = trace.ramBase + stream.address + page + 0x600
        let original = try frame.ram.word(at: shader)
        try frame.ram.storeWord(original ^ 1, at: shader)
        try rejects { try frame.commit(pending, bytes: output) }
        try check(frame.graphicsCompletion == nil)
        try target.validate()
        try event.validate()
        try frame.ram.storeWord(original, at: shader)
        let recovered = try frame.prepare()
        try check(recovered.input.reference() == output)
        try check(try frame.publish(recovered, bytes: output) == output)
        try check(frame.graphicsCompletion?.map(\.event) == [17, 73])
    }
    print("Verified G14 program changes through TA and 3D, missing second bindings and stale fragment programs")
}

private func testIndexedGraphics(_ basic: VPhoneFrameTrace, _ board: VPhoneD16Board) throws {
    let program = try VPhoneAGXRenderProgram(vertex: uvVertex, fragment: textureFragment)
    let queued = try basic.withFirmwareQueue()
    var reference: Data?
    for shape: VPhoneG14Geometry in [.quads, .u8, .u16, .u32, .strip, .strip8, .strip16, .strip32,
                                     .restart8, .restart16, .restart32, .multi, .rebind,
                                     .indirect, .indirect16, .indirectRestart] {
        let trace = try queued.withGeometry(program, textureLayout: .gpu, shape: shape).withGraphicsQueues()
        let frame = try VPhoneFrameMemory(trace, board: board)
        try frame.configureDisplay()
        let vdm = try frame.inspectGraphics(reservingComputeSlot: true).commands
        let length = switch shape {
        case .multi: 112
        case .rebind: 144
        case .restart8, .restart16, .restart32: 84
        case .indirect: 68
        case .indirect16: 76
        case .indirectRestart: 80
        default: shape.indexCode == nil ? 72 : 80
        }
        try check(vdm.length == length)
        _ = try frame.runCompute { bytes, input, count in
            (try VPhoneAGXComputeProgram(code: bytes).evaluate(input, threads: count), false)
        }
        let command = try frame.prepare()
        guard let mesh = command.input.geometry[vdm.layer] else { throw TestFailure("Missing quads") }
        let pixels = mesh.reference()
        let strip = [VPhoneG14Geometry.strip, .strip8, .strip16, .strip32].contains(shape)
        try check(mesh.primitive == (strip ? .triangleStrip : .triangles))
        try check(mesh.triangleCount == (strip ? 14 : 6) && pixels.contains(255))
        if shape == .quads || shape == .indirect {
            try check(mesh.indices == nil && mesh.vertices.count == 18)
            if shape == .quads { reference = pixels }
            else { try check(pixels == reference) }
        } else if shape == .strip {
            try check(mesh.indices == nil && mesh.vertices.count == 16 && pixels == reference)
        } else {
            try check(mesh.indices?.count == (strip ? 16 : 18) && mesh.vertices.count == 12 && pixels == reference)
        }
    }
    print("Verified direct, indexed and mixed VDM draws through TA and 3D")
    guard let reference else { throw TestFailure("Missing expanded triangle reference") }
    for shape: VPhoneG14Geometry in [.u8, .restart8, .multi, .rebind] {
        try testSparseVertexPages(board, base: queued, program: program, reference: reference, shape: shape)
    }
}

private func testGraphicsCompletion(_ trace: VPhoneFrameTrace, _ board: VPhoneD16Board) throws {
    func start() throws -> VPhoneFrameMemory {
        let frame = try VPhoneFrameMemory(trace, board: board)
        try frame.configureDisplay()
        _ = try frame.runCompute { bytes, input, count in
            (try VPhoneAGXComputeProgram(code: bytes).evaluate(input, threads: count), false)
        }
        return frame
    }
    let frame = try start()
    let pending = try frame.inspectGraphics()
    let command = try frame.prepare()
    try check(command.input.geometry[pending.commands.layer]?.vertices.count == 9)
    let firmware = VPhoneDMA(frame.ram, .uat(contexts: trace.contexts, context: 0))
    func word(_ address: UInt64) throws -> UInt32 { try firmware.capture(at: address, count: 4).data.u32(0) }
    try check(try word(pending.eventState + 32) == 0 && word(pending.render.stamp) == 0x300)
    try check(frame.graphicsCompletion == nil)
    try rejects { try frame.commit(command, bytes: Data()) }
    try check(try word(pending.tiler.stamp) == 0x200 && word(pending.render.channelState) == 255)
    let bytes = command.input.reference()
    try check(try frame.publish(command, bytes: bytes) == bytes)
    try check(try word(pending.eventState + 32) == 1 && word(pending.eventMessage) == 1)
    for stage in [pending.tiler, pending.render] {
        try check(try word(stage.stamp) == stage.stampValue && word(stage.firmwareStamp) == stage.stampValue)
        try check(try word(stage.queuePointers) == stage.head && word(stage.queuePointers + 0x30) == stage.head)
        try check(try word(stage.channelState) == 0)
        let event = try word(pending.eventMessage + 4 + UInt64(stage.event / 32) * 4)
        try check(event & (1 << (stage.event % 32)) != 0)
    }
    try check(frame.graphicsCompletion?.map(\.event) == [17, 73])
    try rejects { try frame.commit(command, bytes: bytes) }
    try rejects { _ = try frame.prepare() }
    for reset in [false, true] {
        let failed = try start()
        let work = try failed.prepare()
        let fw = VPhoneDMA(failed.ram, .uat(contexts: trace.contexts, context: 0))
        let app = VPhoneDMA(failed.ram, .uat(contexts: trace.contexts, context: trace.context))
        let before = try app.capture(at: trace.target.address, count: 64).data
        if reset {
            try failed.bus.coprocessor(.graphics).write(0x44, 4, 0)
        } else {
            let va = pending.startRender
            try fw.destination(at: va, count: 1).commit(Data([0]))
        }
        try rejects { try failed.commit(work, bytes: bytes) }
        try check(try fw.capture(at: pending.tiler.stamp, count: 4).data.u32(0) == 0x200)
        try check(try fw.capture(at: pending.eventState + 32, count: 4).data.u32(0) == 0)
        try check(try app.capture(at: trace.target.address, count: 64).data == before)
        try check(failed.graphicsCompletion == nil)
    }
}
