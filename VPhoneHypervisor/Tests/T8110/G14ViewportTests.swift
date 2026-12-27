import Foundation

/// The first program covers the entire clip volume. The second covers
/// its right half. Derive the two rectangles independently of the rasterizer.
func testG14Viewports(_ board: VPhoneD16Board, renderer: VPhoneAGXRenderer? = nil) throws {
    let fill = try VPhoneAGXRenderProgram(vertex: clipCode, fragment: amberCode)
    let green = try VPhoneAGXRenderProgram(vertex: colorVertex, fragment: colorFragment)
    let basic = try VPhoneFrameTrace.diagnostic(board)
    let engine = renderer.map(VPhoneAGXDrawEngine.init)
    for (index, placement) in [VPhoneG14VDMPlacement.contiguous, .linked, .called].enumerated() {
        var trace = try basic.withGeometry(fill, overlay: green, vdmPlacement: placement)
        guard let stream = trace.geometry?.first else { throw TestFailure("Missing viewport fixture") }
        let command = trace.ramBase + stream.address
        // An odd inset, the final pixel, then the original full viewport.
        let first: [[Float]] = [[133.5, 50.5, 39.5, -28.5], [255.5, 0.5, 127.5, -0.5], [128, 128, 64, -64]]
        let second: [Float] = index == 0 ? [128, 128, 64, -64] : [64, 32, 81, -24]
        for (slot, viewport) in [first[index], second].enumerated() {
            let address = command + UInt64(slot) * 0x4000
            guard let region = trace.regions.firstIndex(where: { $0.address == address }) else {
                throw TestFailure("Missing viewport page")
            }
            var page = trace.regions[region].data
            for (i, value) in viewport.enumerated() { page.putLE(value.bitPattern, at: 0x108 + i * 4) }
            // Keep the original nine vertices. The last triangle has zero area.
            for (i, corner) in [0, 1, 2, 2, 1, 3, 3, 3, 3].enumerated() {
                let left: Float = slot == 0 ? -1 : 0
                let position: [Float] = [corner & 1 == 0 ? left : 1, corner < 2 ? 1 : -1, 0, 1]
                for (lane, value) in position.enumerated() {
                    page.putLE(value.bitPattern, at: 0x800 + i * 16 + lane * 4)
                    if slot == 1 {
                        let channel: Float = lane == 1 || lane == 3 ? 1 : 0
                        page.putLE(channel.bitPattern, at: 0x900 + i * 16 + lane * 4)
                    }
                }
            }
            trace.regions[region] = .init(address: address, data: page)
        }
        let frame = try VPhoneFrameMemory(trace, board: board)
        try frame.configureDisplay()
        let input = try frame.prepare().input
        guard let pass = input.passes[stream.layer], pass.meshes.count == 2 else {
            throw TestFailure("Missing second PPP binding")
        }
        var expected = Data(count: 128 * 1024)
        var firstDraw = expected, secondDraw = expected
        for y in 0 ..< 128 {
            for x in 0 ..< 256 {
                let amber = switch index {
                case 0: (83 ..< 184).contains(x) && (11 ..< 68).contains(y)
                case 1: x == 255 && y == 127
                default: true
                }
                let overlay = index == 0 ? x >= 128 : (64 ..< 96).contains(x) && (57 ..< 105).contains(y)
                let pixel: UInt32 = overlay ? 0xFF00_FF00 : amber ? 0xFFFF_8020 : 0
                let offset = y * 1024 + 4 * x
                expected.putLE(pixel, at: offset)
                if amber { firstDraw.putLE(UInt32(0xFFFF_8020), at: offset) }
                if overlay { secondDraw.putLE(UInt32(0xFF00_FF00), at: offset) }
            }
        }
        try check(input.pixels[stream.layer] == expected)
        if let renderer, let engine {
            // A single draw clears to transparent black. The compositor
            // clears to opaque black, even for a single copy layer.
            try check(try engine.draw(pass.meshes[0]).bytes == firstDraw)
            try check(try engine.draw(pass.meshes[1]).bytes == secondDraw)
            for i in stride(from: 3, to: expected.count, by: 4) { expected[i] = 255 }
            let target = pass.target
            let layer = VPhoneRenderLayer(source: target, x: 0, y: 0, width: target.width, height: target.height,
                                          opacity: 255, operation: .copy)
            let direct = try VPhoneRenderInput(target: target, layers: [layer], pixels: [nil], geometry: [0: pass])
            let result = try renderer.render(direct)
            try check(direct.reference() == expected)
            try check(result.bytes == expected && result.privateDraws == 2)
            try check(result.pipelineHits == (index == 0 ? 0 : 2))
        }
    }
    if renderer == nil {
        let trace = try basic.withGeometry(fill)
        let frame = try VPhoneFrameMemory(trace, board: board)
        try frame.configureDisplay()
        let viewport = trace.ramBase + 0xDC_0108
        let original = try frame.ram.copy(at: viewport, count: 24)
        for (i, value): (Int, Float) in [
            (0, .nan), (0, 127), (0, 129), (0, 127.5), (1, .infinity), (1, .greatestFiniteMagnitude),
            (1, -1), (1, 0), (1, 63.25), (1, 63), (2, 63), (2, 65), (3, 64), (3, 0), (4, 1), (5, 0),
        ] {
            var changed = original
            changed.putLE(value.bitPattern, at: 4 * i)
            try frame.ram.store(changed, at: viewport)
            try rejects("PPP field \(i) accepted \(value)") { _ = try frame.prepare() }
        }
        try frame.ram.store(original, at: viewport)
        _ = try frame.prepare()
    }
    print("Verified three pairs of G14 viewports on \(renderer == nil ? "CPU" : "Metal")")
}
