import Foundation
import Metal

// metal-tt 27B47, applegpu_g14p. These are the two main functions of
// vphone_clip and vphone_amber in our own Shaders/Triangle.metal.
let clipCode = Data(base64Encoded: "BQGgDgDI8gA4ABEAgIARBIGAEQiCgJEMg4CIAA==")!
let amberCode = Data(base64Encoded: "YoEAAIA/AEBiDQAAgD9iBQAAAD9iCQAAAD5IAMIASAwAAAkBAATw/IADiAA=")!

func testDrawDecoder() throws {
    _ = try orderedPasses()
    let program = try VPhoneAGXRenderProgram(vertex: clipCode, fragment: amberCode)
    try check(program.lanes == [0, 1, 2, 3])
    try check(program.operation == .constant([1, 0.5, 0.125, 1]))
    for i in 0 ..< clipCode.count {
        try rejects { _ = try VPhoneAGXRenderProgram(vertex: clipCode.prefix(i), fragment: amberCode) }
    }
    for i in 0 ..< amberCode.count {
        try rejects { _ = try VPhoneAGXRenderProgram(vertex: clipCode, fragment: amberCode.prefix(i)) }
    }
    var vertex = clipCode
    vertex[12] = 0x81
    try rejects { _ = try VPhoneAGXRenderProgram(vertex: vertex, fragment: amberCode) }
    for i in [14, 15, 26, 30, 35, 38, 41, 42] {
        var fragment = amberCode
        fragment[i] ^= 0x80
        try rejects { _ = try VPhoneAGXRenderProgram(vertex: clipCode, fragment: fragment) }
    }
    let target = VPhoneFrameSurface(address: 0x4000, width: 4, height: 4, stride: 24)
    let vertices: [SIMD4<Float>] = [[-1, 1, 0, 1], [1, 1, 0, 1], [-1, -1, 0, 1]]
    let mesh = try VPhoneAGXMesh(program: program, vertices: vertices, target: target)
    let pixels = mesh.reference()
    try check(pixels.count == 96)
    for y in 0 ..< 4 {
        for x in 0 ..< 6 {
            let offset = y * 24 + x * 4
            let expected = x + y < 3 ? Data([32, 128, 255, 255]) : Data(count: 4)
            try check(pixels[offset ..< offset + 4] == expected)
        }
    }
    let reversed = try VPhoneAGXMesh(program: program, vertices: vertices.reversed(), target: target)
    try check(reversed.reference() == pixels)
    let corners = vertices + [[1, -1, 0, 1]]
    let elements: [UInt16] = [0, 1, 2, 3, 1, 2]
    let indexed = try VPhoneAGXMesh(program: program, vertices: corners, target: target, indices: elements)
    let expanded = try VPhoneAGXMesh(program: program, vertices: elements.map { corners[Int($0)] }, target: target)
    let quads = indexed.reference()
    try check(indexed.triangleCount == 2 && quads == expanded.reference())
    let strip = try VPhoneAGXMesh(program: program, vertices: corners, target: target, primitive: .triangleStrip)
    let indexedStrip = try VPhoneAGXMesh(program: program, vertices: corners, target: target,
                                        indices: [0, 1, 2, 3, 3, 3], primitive: .triangleStrip)
    try check(strip.triangleCount == 2 && strip.reference() == quads)
    try check(indexedStrip.triangleCount == 4 && indexedStrip.reference() == quads)
    let large = VPhoneFrameSurface(address: 0x4000, width: 512, height: 512, stride: 2048)
    let budget = try VPhoneAGXMesh(program: program, vertices: corners, target: large,
                                  indices: Array(repeating: 0, count: 66), primitive: .triangleStrip)
    try check(budget.triangleCount == 64)
    try rejects { _ = try VPhoneAGXRenderPass([budget, budget]) }
    try rejects { _ = try VPhoneAGXRenderPass([budget, mesh]) }
    try rejects { _ = try VPhoneAGXRenderPass([]) }
    try rejects { _ = try VPhoneAGXRenderPass(Array(repeating: mesh, count: 9)) }
    try check(try VPhoneAGXRenderPass(Array(repeating: mesh, count: 8)).triangleCount == 8)
    for count in [0, 1, 2, 67, 193] {
        try rejects {
            _ = try VPhoneAGXMesh(program: program, vertices: corners, target: large,
                                  indices: Array(repeating: 0, count: count), primitive: .triangleStrip)
        }
    }
    for y in 0 ..< 4 {
        for x in 0 ..< 4 { try check(quads[y * 24 + x * 4 + 3] == 255) }
    }
    for indices: [UInt16] in [[], [0, 1], [0, 1, 4], [0, 1, 2, 3], Array(repeating: 0, count: 195)] {
        try rejects { _ = try VPhoneAGXMesh(program: program, vertices: corners, target: target, indices: indices) }
    }
    try rejects { _ = try VPhoneAGXMesh(program: program, vertices: corners, target: target) }
    try rejects { _ = try VPhoneAGXMesh(program: program, vertices: [], target: target) }
    var invalid = vertices
    invalid[0].x = .nan
    try rejects { _ = try VPhoneAGXMesh(program: program, vertices: invalid, target: target) }
    invalid[0] = [-1, 1, 0, 0]
    try rejects { _ = try VPhoneAGXMesh(program: program, vertices: invalid, target: target) }
}

func loadDrawArchive(_ url: URL) throws -> VPhoneAGXRenderProgram {
    let archive = try VPhoneMetalArchive(Data(contentsOf: url))
    let program = try VPhoneAGXRenderProgram(archive)
    let color = url.deletingPathExtension().lastPathComponent
    switch color {
    case "draw_amber": try check(program.operation == .constant([1, 0.5, 0.125, 1]))
    case "draw_cyan": try check(program.operation == .constant([0.125, 0.75, 1, 1]))
    case "draw_fill": try check(program.operation == .interpolate)
    case "draw_read": try check(program.operation == .read)
    case "draw_tex": try check(program.operation == .sample)
    case "draw_wash", "draw_pre", "draw_cap": try check(program.operation == .interpolate && program.color != nil)
    case "draw_fade", "draw_tint", "draw_mix", "draw_reverse":
        try check(program.operation == .sample && program.color != nil)
    default: throw TestFailure("Unknown render pipeline \(color)")
    }
    try check(program.lanes == [0, 1, 2, 3])
    return program
}

/// Build a second representation of each direct draw. Reverse the
/// vertex table and share corners only if *all* attributes agree.
/// Compare it with the independent, expanded native Metal draw.
func testAGXIndexedMetal(_ mesh: VPhoneAGXMesh, name: String, engine: VPhoneAGXDrawEngine,
                         native: MTLRenderPipelineState, original: Data, reference: Data) throws {
    func sameVertex(_ a: Int, _ b: Int) -> Bool {
        guard mesh.vertices[a] == mesh.vertices[b] else { return false }
        switch mesh.input {
        case .none, .read: return true
        case let .colors(c): return c[a] == c[b]
        case let .sample(uv, _, _): return uv[a] == uv[b]
        }
    }
    var table = [Int]()
    var indices = [UInt16](repeating: 0, count: mesh.vertices.count)
    for i in mesh.vertices.indices.reversed() {
        if let existing = table.firstIndex(where: { sameVertex(i, $0) }) {
            indices[i] = UInt16(existing)
        } else {
            indices[i] = UInt16(table.count)
            table.append(i)
        }
    }
    let input: VPhoneAGXMesh.Input
    switch mesh.input {
    case .none, .read: input = mesh.input
    case let .colors(c): input = .colors(table.map { c[$0] })
    case let .sample(uv, texture, sampler): input = .sample(table.map { uv[$0] }, texture, sampler)
    }
    let indexed = try VPhoneAGXMesh(program: mesh.program, vertices: table.map { mesh.vertices[$0] },
                                   target: mesh.target, input: input, indices: indices)
    try check(indexed.reference() == reference, "Indexed scalar mismatch for \(name)")
    try check(try engine.render(indexed, pipeline: native) == original, "Native indexed mismatch for \(name)")
    let translated = try engine.draw(indexed)
    try check(translated.cacheHit && translated.bytes == original, "Translated indexed mismatch for \(name)")

    // Convert each list to a strip, retaining seams between triangles
    // whose positions coincide but whose attributes do not.
    var strip = [UInt16]()
    for start in stride(from: 0, to: indices.count, by: 3) {
        if let last = strip.last { strip += [last, indices[start], indices[start]] }
        strip.append(contentsOf: indices[start ..< start + 3])
    }
    let joined = try VPhoneAGXMesh(program: mesh.program, vertices: indexed.vertices, target: mesh.target,
                                  input: input, indices: strip, primitive: .triangleStrip)
    try check(joined.reference() == reference, "Strip scalar mismatch for \(name)")
    try check(try engine.render(joined, pipeline: native) == original, "Native strip mismatch for \(name)")
    let converted = try engine.draw(joined)
    try check(converted.cacheHit && converted.bytes == original, "Translated strip mismatch for \(name)")
}

private func orderedPasses() throws -> [VPhoneAGXRenderPass] {
    let target = VPhoneFrameSurface(address: 0x4000, width: 16, height: 8, stride: 96)
    let fill = try VPhoneAGXRenderProgram(vertex: clipCode, fragment: amberCode)
    let varying = try VPhoneAGXRenderProgram(vertex: colorVertex, fragment: colorFragment)
    let sample = try VPhoneAGXRenderProgram(vertex: uvVertex, fragment: textureFragment)
    func quad(_ left: Float, _ right: Float) -> [SIMD4<Float>] {
        [[left, 1, 0, 1], [right, 1, 0, 1], [left, -1, 0, 1], [right, -1, 0, 1]]
    }
    let first = try VPhoneAGXMesh(program: fill, vertices: quad(-1, 0.5), target: target, primitive: .triangleStrip)
    let colors = [SIMD4<Float>](repeating: [0, 1, 0, 1], count: 4)
    let last = try VPhoneAGXMesh(program: varying, vertices: quad(0, 0.75), target: target,
                                 input: .colors(colors), indices: [0, 1, 2, 3, 2, 1])
    let texel = VPhoneFrameSurface(address: 0x8000, width: 1, height: 1, stride: 4)
    let image = try VPhoneAGXTexture(texel, Data([255, 0, 0, 255]))
    let coords = [SIMD2<Float>](repeating: [0.5, 0.5], count: 4)
    let middle = try VPhoneAGXMesh(program: sample, vertices: quad(-0.5, 0.5), target: target,
                                   input: .sample(coords, image, .nearest), primitive: .triangleStrip)
    let forward = try VPhoneAGXRenderPass([first, middle, last])
    let reverse = try VPhoneAGXRenderPass([last, middle, first])
    for (pass, limits) in [(forward, [4, 8]), (reverse, [12, 12])] {
        let pixels = pass.reference()
        try check(pass.triangleCount == 6 && pass.target == target)
        for y in 0 ..< target.height {
            for x in 0 ..< target.stride / 4 {
                let pixel: UInt32 = x < limits[0] ? 0xFFFF_8020 : x < limits[1] ? 0xFF00_00FF : x < 14 ? 0xFF00_FF00 : 0
                try check(pixels.u32(y * target.stride + x * 4) == pixel)
            }
        }
    }
    return [forward, reverse]
}

private func testOrderedMetal() throws {
    let renderer = try VPhoneAGXRenderer()
    for (i, pass) in try orderedPasses().enumerated() {
        let target = pass.target
        let layer = VPhoneRenderLayer(source: target, x: 0, y: 0, width: target.width, height: target.height,
                                      opacity: 255, operation: .copy)
        let input = try VPhoneRenderInput(target: target, layers: [layer], pixels: [nil], geometry: [0: pass])
        let frame = try renderer.render(input)
        try check(frame.bytes == input.reference() && frame.privateDraws == 3)
        try check(frame.pipelineHits == i * 3 && frame.textureHits == i && frame.textureUploads == 1 - i)
        try check(frame.privateAllocations == 1 - i && frame.privateReuses == i)
    }
    print("Verified ordered fill, sampled and interpolated draws on one private target in both directions")
}

func triangleTestLibrary(_ renderer: VPhoneAGXRenderer) throws -> MTLLibrary {
    let path = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Shaders/Triangle.metal")
    return try renderer.device.makeLibrary(source: String(contentsOf: path, encoding: .utf8), options: nil)
}

func testAGXRenderMetal(_ archives: [String]) throws {
    try testOrderedMetal()
    let renderer = try VPhoneAGXRenderer()
    let engine = VPhoneAGXDrawEngine(renderer)
    let library = try triangleTestLibrary(renderer)
    let shapes: [[SIMD4<Float>]] = [
        [[-1, 1, 0, 1], [1, 1, 0, 1], [-1, -1, 0, 1]],
        [[-1, -1, 0, 1], [0.125, 0.75, 0, 1], [0.75, -0.25, 0, 1]],
        [[-1, -1, 0, 1], [-1, -1, 0, 1], [0, 1, 0, 1]],
        [[-1, -1, 0, 1], [1, -1, 0, 1], [1, 1, 0, 1],
         [-1, -1, 0, 1], [1, 1, 0, 1], [-1, 1, 0, 1]],
    ]
    for path in archives {
        let url = URL(fileURLWithPath: path)
        let name = url.deletingPathExtension().lastPathComponent
        let program = try loadDrawArchive(url)
        guard case .constant = program.operation else {
            try testAGXLayerMetal(program, name: name, renderer: renderer, engine: engine, library: library)
            continue
        }
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = library.makeFunction(name: "vphone_clip")
        descriptor.fragmentFunction = library.makeFunction(name: name.replacingOccurrences(of: "draw_", with: "vphone_"))
        descriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
        let native = try renderer.device.makeRenderPipelineState(descriptor: descriptor)
        for (i, vertices) in shapes.enumerated() {
            let target = VPhoneFrameSurface(address: 0x4000, width: 256, height: 192, stride: 1088)
            let mesh = try VPhoneAGXMesh(program: program, vertices: vertices, target: target)
            let reference = mesh.reference()
            let original = try engine.render(mesh, pipeline: native)
            let translated = try engine.draw(mesh)
            try check(translated.cacheHit == (i > 0))
            try check(original == reference, "Scalar mismatch for \(name) shape \(i)")
            try check(translated.bytes == original, "Translation mismatch for \(name) shape \(i)")
            try testAGXIndexedMetal(mesh, name: name, engine: engine, native: native,
                                    original: original, reference: reference)
            let layer = VPhoneRenderLayer(source: target, x: 0, y: 0, width: 256, height: 192, opacity: 255, operation: .copy)
            let input = try VPhoneRenderInput(target: target, layers: [layer], pixels: [nil],
                                              geometry: [0: VPhoneAGXRenderPass([mesh])])
            let rendered = try renderer.render(input)
            let cpu = try VPhoneRenderInput(target: target, layers: [layer], pixels: [reference])
            try check(rendered.bytes == cpu.reference())
            try check(rendered.privateDraws == 1 && rendered.pipelineHits == (i == 0 ? 0 : 1))
            if i > 0 { try check(rendered.privateReuses == 1 && rendered.privateAllocations == 0) }
        }
        print("\(name): direct, indexed and strip Metal matched CPU for \(shapes.count) shapes")
    }
}
