import Foundation

func testVDMResources(_ board: VPhoneD16Board) throws {
    let base = try VPhoneFrameTrace.diagnostic(board)
    try testVDMDrawOrder(base, board)
    let pairs = [(colorVertex, colorFragment), (clipCode, readFragment), (uvVertex, textureFragment)]
    for (vs, fs) in pairs {
        let program = try VPhoneAGXRenderProgram(vertex: vs, fragment: fs)
        let trace = try base.withGeometry(program)
        let frame = try VPhoneFrameMemory(trace, board: board)
        try frame.configureDisplay()
        let pending = try frame.prepare()
        guard let mesh = pending.input.geometry[4] else { throw TestFailure("No VDM resource draw") }
        try check(mesh.program == program)
        let pixels = pending.input.pixels[4]
        try check(pixels == mesh.reference() && pixels.contains(255))
        switch mesh.input {
        case let .colors(colors):
            try check(colors.count == 9 && colors[0] != colors[1] && program.operation == .interpolate)
        case let .read(image):
            try check(program.operation == .read && image.surface.stride == 1088)
            try check(pixels.u32(64 * 1024 + 128 * 4) == image.pixels.u32(64 * image.surface.stride + 128 * 4))
        case let .sample(coords, image, sampler):
            try check(coords.count == 9 && image.surface.width == 256 && sampler == .linear)
            try check(program.operation == .sample)
            try check(image.pixels.count == 139264 && image.pixels[1088 * 64 + 128 * 4 + 3] == 255)
        case .none: throw TestFailure("Missing vertex or texture resources")
        }
    }
    let sample = try VPhoneAGXRenderProgram(vertex: uvVertex, fragment: textureFragment)
    for (vs, fs, _) in fragmentCases {
        let program = try VPhoneAGXRenderProgram(vertex: vs, fragment: fs)
        let frame = try VPhoneFrameMemory(base.withGeometry(program), board: board)
        try frame.configureDisplay()
        let pending = try frame.prepare()
        guard let mesh = pending.input.geometry[4] else { throw TestFailure("No color program in VDM draw") }
        try check(mesh.program == program && pending.input.pixels[4] == mesh.reference())
    }
    let trace = try base.withGeometry(sample)
    try testVDMSampler(trace, board)
    for (vs, fs) in pairs.suffix(2) {
        let program = try VPhoneAGXRenderProgram(vertex: vs, fragment: fs)
        let linear = try VPhoneFrameMemory(base.withGeometry(program), board: board)
        try linear.configureDisplay()
        let reference = try linear.prepare().input.pixels[4]
        for layout in [VPhoneG14Texture.Layout.twiddled, .gpu] {
            let test = try VPhoneFrameMemory(base.withGeometry(program, textureLayout: layout), board: board)
            try test.configureDisplay()
            let prepared = try test.prepare()
            try check(prepared.input.pixels[4] == reference)
            guard let mesh = prepared.input.geometry[4] else { throw TestFailure("Missing tiled draw") }
            switch mesh.input {
            case let .read(image), let .sample(_, image, _):
                try check(image.tile?.side == (layout == .gpu ? 64 : 128))
                try check(image.pixels.count == 256 * 128 * 4)
            default: throw TestFailure("Expected texture binding")
            }
        }
    }
    try rejects {
        _ = try base.withGeometry(VPhoneAGXRenderProgram(vertex: clipCode, fragment: amberCode), textureLayout: .gpu)
    }
    let command = trace.ramBase + 0xDC_0000
    for offset: UInt64 in [0x14, 0x100, 0x120, 0x126, 0x128, 0x130, 0x200, 0x300, 0x308, 0x408,
                           0x700, 0x704, 0xA00, 0xA0C, 0xA40] {
        let frame = try VPhoneFrameMemory(trace, board: board)
        try frame.configureDisplay()
        let old = try frame.ram.copy(at: command + offset, count: 1)
        try frame.ram.store(Data([old[0] ^ 1]), at: command + offset)
        try rejects("VDM resource corrupted at \(offset)") { _ = try frame.prepare() }
    }
    // Truncated texture extent, invalid UV and out-of-range texture address.
    for (offset, value): (UInt64, UInt64) in [(0xA08, 0x3F_FFFF_FFFC), (0x900, 0x7FC0_0000), (0xA08, 0x4000)] {
        let frame = try VPhoneFrameMemory(trace, board: board)
        try frame.configureDisplay()
        try frame.ram.storeWord(value, at: command + offset)
        try rejects { _ = try frame.prepare() }
    }

    // Changing a texture after submission must leave the scanout, ring
    // positions and stamps untouched. The texture has its own physical pages.
    let queued = try VPhoneFrameTrace.diagnostic(board, shader: scaleCode, useCDM: true)
        .withFirmwareQueue().withGeometry(sample).withGraphicsQueues()
    let frame = try VPhoneFrameMemory(queued, board: board)
    try frame.configureDisplay()
    _ = try frame.runCompute { bytes, input, count in
        (try VPhoneAGXComputeProgram(code: bytes).evaluate(input, threads: count), false)
    }
    let job = try frame.inspectGraphics()
    let pending = try frame.prepare()
    let fw = VPhoneDMA(frame.ram, .uat(contexts: queued.contexts, context: 0))
    let app = VPhoneDMA(frame.ram, .uat(contexts: queued.contexts, context: 2))
    let size = try queued.target.byteCount()
    let before = try app.capture(at: queued.target.address, count: size).data
    func checkPending() throws {
        try check(try app.capture(at: queued.target.address, count: size).data == before)
        try check(try fw.capture(at: job.tiler.stamp, count: 4).data.u32(0) == 0x200)
        try check(try fw.capture(at: job.render.stamp, count: 4).data.u32(0) == 0x300)
        try check(try fw.capture(at: job.eventState + 32, count: 4).data.u32(0) == 0 && frame.graphicsCompletion == nil)
        let current = try frame.inspectGraphics()
        try check(current.tiler.next == job.tiler.next && current.render.next == job.render.next)
        try check(current.tiler.head == job.tiler.head && current.render.head == job.render.head)
    }
    try frame.ram.storeWord(1, at: queued.ramBase + 0xF0_0000)
    try rejects { try frame.commit(pending, bytes: Data(repeating: 17, count: size)) }
    try checkPending()

    let original = try frame.prepare()
    let state = queued.ramBase + 0xDC_0A40
    let sampler = try frame.ram.word(at: state)
    try frame.ram.storeWord(sampler | (1 << 29), at: state)
    try rejects { try frame.commit(original, bytes: Data(repeating: 21, count: size)) }
    try checkPending()
    try frame.ram.storeWord(sampler, at: state)

    let full = try frame.prepare()
    let viewport = queued.ramBase + 0xDC_0108
    let prior = try frame.ram.word(at: viewport)
    let narrower = (prior & 0xFFFF_FFFF) | UInt64(Float(64).bitPattern) << 32
    try frame.ram.storeWord(narrower, at: viewport)
    try rejects { try frame.commit(full, bytes: Data(repeating: 31, count: size)) }
    try checkPending()
    let inset = try frame.prepare()
    try check(inset.input.pixels[4] != full.input.pixels[4])
    try frame.ram.storeWord(prior, at: viewport)
    try rejects { try frame.commit(inset, bytes: Data(repeating: 32, count: size)) }
    try checkPending()

    // Change only the four channel selectors in the descriptor. The old
    // draw must stay pending. A fresh decode reads the same texture bytes.
    let bgra = try frame.prepare()
    let descriptor = queued.ramBase + 0xDC_0A00
    let shape = try frame.ram.word(at: descriptor)
    try check(shape >> 16 & 0xFFF == 0x60A)
    try frame.ram.storeWord(shape & ~(0xFFF << 16) | (0x688 << 16), at: descriptor)
    try rejects { try frame.commit(bgra, bytes: Data(repeating: 23, count: size)) }
    try checkPending()
    let rgba = try frame.prepare()
    let previous = bgra.input.pixels[4]
    var expected = previous
    for i in stride(from: 0, to: expected.count, by: 4) { expected.swapAt(i, i + 2) }
    try check(previous != expected && rgba.input.pixels[4] == expected)
    let output = rgba.input.reference()
    try check(try frame.publish(rgba, bytes: output) == output)
    try check(frame.graphicsCompletion?.map(\.event) == [17, 73])
    print("Verified G14 PPP varyings, USC textures and stale UAT resource rejection")
}

private func testVDMSampler(_ trace: VPhoneFrameTrace, _ board: VPhoneD16Board) throws {
    let frame = try VPhoneFrameMemory(trace, board: board)
    try frame.configureDisplay()
    let command = trace.ramBase + 0xDC_0000
    // Constant UV at texel (-63.5, 160.5) on a padded 256 × 128 input.
    let uv = UInt64(Float(-63.5 / 256).bitPattern) | UInt64(Float(160.5 / 128).bitPattern) << 32
    for vertex in 0 ..< 9 { try frame.ram.storeWord(uv, at: command + 0x900 + UInt64(vertex * 8)) }
    for (bits, x, y): (UInt64, Int, Int) in [
        (0, 0, 127), (1 << 29 | 2 << 32, 192, 95), (2 << 29 | 1 << 32, 63, 32),
    ] {
        try frame.ram.storeWord(bits, at: command + 0xA40)
        let prepared = try frame.prepare()
        guard let mesh = prepared.input.geometry[4], case let .sample(_, image, _) = mesh.input else {
            throw TestFailure("Expected VDM sampler input")
        }
        let pixel = image.pixels.u32(y * image.surface.stride + x * 4)
        try check(prepared.input.pixels[4].u32(64 * 1024 + 128 * 4) == pixel)
    }
}

private func testVDMDrawOrder(_ base: VPhoneFrameTrace, _ board: VPhoneD16Board) throws {
    let program = try VPhoneAGXRenderProgram(vertex: colorVertex, fragment: colorFragment)
    var trace = try base.withGeometry(program)
    guard var stream = trace.geometry?.first,
          let region = trace.regions.firstIndex(where: { $0.address == trace.ramBase + stream.address }) else {
        throw TestFailure("Missing VDM color fixture")
    }
    var page = trace.regions[region].data
    // Duplicate the direct draw before the padded terminator. Both draws
    // use the center triangle, with opaque red and blue vertex colors.
    page.putLE(UInt32(3), at: 28)
    page.replaceSubrange(40 ..< 56, with: page.subdata(in: 24 ..< 40))
    page.putLE(UInt32(6 << 29), at: 56)
    stream.length += 16
    trace.geometry = [stream]
    page.replaceSubrange(0x800 ..< 0x830, with: page.subdata(in: 0x830 ..< 0x860))
    for slot in 0 ..< 6 {
        let color: SIMD4<Float> = slot < 3 ? [1, 0, 0, 1] : [0, 0, 1, 1]
        for c in 0 ..< 4 { page.putLE(color[c].bitPattern, at: 0x900 + 16 * slot + 4 * c) }
    }
    for (first, second, expected): (UInt32, UInt32, UInt32) in [(0, 3, 0xFF00_00FF), (3, 0, 0xFFFF_0000)] {
        page.putLE(first, at: 36)
        page.putLE(second, at: 52)
        trace.regions[region] = .init(address: trace.ramBase + stream.address, data: page)
        let frame = try VPhoneFrameMemory(trace, board: board)
        try frame.configureDisplay()
        let input = try frame.prepare().input
        try check(input.geometry[stream.layer]?.triangleCount == 2)
        try check(input.pixels[stream.layer].u32(64 * 1024 + 128 * 4) == expected)
    }
}
