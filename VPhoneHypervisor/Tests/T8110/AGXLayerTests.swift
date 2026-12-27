import Foundation
import Metal

func testAGXLayerMetal(_ program: VPhoneAGXRenderProgram, name: String, renderer: VPhoneAGXRenderer,
                       engine: VPhoneAGXDrawEngine, library: MTLLibrary) throws {
    let width = 128, height = 64
    let target = VPhoneFrameSurface(address: 0x4000, width: width, height: height, stride: 528)
    let vertices: [SIMD4<Float>] = [[-1, 1, 0, 1], [1, 1, 0, 1], [-1, -1, 0, 1],
                                    [1, -1, 0, 1], [-1, -1, 0, 1], [1, 1, 0, 1]]
    let uv: [SIMD2<Float>] = [[0, 0], [1, 0], [0, 1], [1, 1], [0, 1], [1, 0]]
    func pattern(_ w: Int, _ h: Int, offset: Int) throws -> VPhoneAGXTexture {
        let surface = VPhoneFrameSurface(address: 0x10000, width: w, height: h, stride: w * 4 + 16)
        var pixels = Data(repeating: 0xAC, count: try surface.byteCount())
        for y in 0 ..< h {
            for x in 0 ..< w {
                let idx = y * surface.stride + x * 4
                pixels[idx] = UInt8((x * 13 + y * 5) & 255)
                pixels[idx + 1] = UInt8((y * 9 + offset) & 255)
                pixels[idx + 2] = UInt8((x * 2 + offset) & 255)
                pixels[idx + 3] = program.color == nil ? 255 : UInt8((x * 7 + y + 17) & 255)
            }
        }
        return try VPhoneAGXTexture(surface, pixels)
    }
    let inputs: [VPhoneAGXMesh.Input]
    let vertex: String
    let limits: [Int]
    switch program.operation {
    case .interpolate:
        vertex = "vphone_color"
        let colors = uv.map { SIMD4<Float>($0.x, $0.y, 1 - $0.y, program.color == nil ? 1 : 0.25 + $0.x * 0.5) }
        inputs = [.colors(colors), .colors(Array(colors.reversed()))]
        limits = program.color == nil ? [0, 0] : [1, 1]
    case .read:
        vertex = "vphone_clip"
        inputs = [.read(try pattern(width, height, offset: 0)), .read(try pattern(width, height, offset: 73))]
        limits = [0, 0]
    case .sample:
        vertex = "vphone_uv"
        let tile = try pattern(32, 16, offset: 37)
        inputs = [.sample(uv, tile, .nearest), .sample(uv, tile, .linear),
                  .sample(uv.map { 2 * $0 - SIMD2(repeating: 0.5) }, tile, .nearest),
                  .sample(uv.map { SIMD2(1 - $0.x, $0.y) }, tile, .linear)]
        limits = program.color == nil ? [0, 1, 0, 1] : [1, 1, 1, 1]
    case .constant: throw TestFailure("Unexpected constant program")
    }
    let descriptor = MTLRenderPipelineDescriptor()
    descriptor.vertexFunction = library.makeFunction(name: vertex)
    descriptor.fragmentFunction = library.makeFunction(name: name.replacingOccurrences(of: "draw_", with: "vphone_"))
    descriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
    let native = try renderer.device.makeRenderPipelineState(descriptor: descriptor)
    var previous: Data?
    var errors = [Int]()
    for (i, input) in inputs.enumerated() {
        let mesh = try VPhoneAGXMesh(program: program, vertices: vertices, target: target, input: input)
        let reference = mesh.reference()
        let original = try engine.render(mesh, pipeline: native)
        let translated = try engine.draw(mesh)
        try check(translated.cacheHit == (i > 0) && previous != original)
        try check(translated.bytes == original, "Translation mismatch for \(name) input \(i)")
        try testAGXIndexedMetal(mesh, name: name, engine: engine, native: native,
                                original: original, reference: reference)
        try check(original.count == reference.count)
        let difference = zip(original, reference).map { abs(Int($0) - Int($1)) }.max()!
        try check(difference <= limits[i], "Reference mismatch \(difference) for \(name) input \(i)")
        errors.append(difference)
        previous = original
    }
    print("\(name): direct, indexed and strip native and translated Metal identical, maximum CPU byte errors \(errors)")
    if name == "draw_read" {
        let source = try pattern(97, 47, offset: 19)
        let mesh = try VPhoneAGXMesh(program: program, vertices: vertices, target: target, input: .read(source),
                                    viewport: .init(x: 11, y: 8, width: 86, height: 39))
        var expected = Data(count: try target.byteCount())
        for y in 8 ..< 47 {
            let offset = y * source.surface.stride + 11 * 4, start = y * target.stride + 11 * 4
            expected.replaceSubrange(start ..< start + 86 * 4, with: source.pixels[offset ..< offset + 86 * 4])
        }
        try check(mesh.reference() == expected)
        try check(try engine.render(mesh, pipeline: native) == expected)
        let translated = try engine.draw(mesh)
        try check(translated.cacheHit && translated.bytes == expected)
        print("Verified absolute texel reads at both viewport limits with padded rows on native and translated Metal")
    }
    guard name == "draw_tex" else { return }
    // Walk through multiple periods on both axes. The second ramp
    // puts pixel centers on exact texel and period boundaries.
    let ramps = [(try pattern(7, 5, offset: 37), uv.map { 4 * $0 - SIMD2(repeating: 1.5) }),
                 (try pattern(4, 4, offset: 37), uv.map { 8 * $0 - SIMD2(3.53125, 3.5625) })]
    var maximum = 0
    for (image, coords) in ramps {
        for s in 0 ... 2 {
            for t in 0 ... 2 {
                for mode: UInt64 in [0, 0x2800000] {
                    let sampler = try VPhoneG14Texture.sampler(mode | UInt64(s) << 29 | UInt64(t) << 32)
                    let mesh = try VPhoneAGXMesh(program: program, vertices: vertices, target: target,
                                               input: .sample(coords, image, sampler))
                    let original = try engine.render(mesh, pipeline: native)
                    let translated = try engine.draw(mesh)
                    try check(translated.cacheHit && translated.bytes == original)
                    let reference = mesh.reference()
                    try check(original.count == reference.count)
                    let error = zip(original, reference).map { abs(Int($0) - Int($1)) }.max()!
                    try check(error <= (mode == 0 ? 0 : 1), "Sampler \(sampler) at width \(image.surface.width), error \(error)")
                    maximum = max(maximum, error)
                }
            }
        }
    }
    print("36 G14 sampler draws matched native Metal, maximum CPU byte error \(maximum)")
}

func testAGXLayerReference() throws {
    let surface = VPhoneFrameSurface(address: 0x4000, width: 2, height: 2, stride: 12)
    let target = VPhoneFrameSurface(address: 0x8000, width: 4, height: 4, stride: 20)
    let pixels = Data([0, 0, 255, 255, 0, 255, 0, 255, 253, 253, 253, 253,
                       255, 0, 0, 255, 255, 255, 255, 255, 253, 253, 253, 253])
    let texture = try VPhoneAGXTexture(surface, pixels)
    try rejects { _ = try VPhoneAGXTexture(surface, pixels.dropLast()) }
    let vertices: [SIMD4<Float>] = [[-1, 1, 0, 1], [1, 1, 0, 1], [-1, -1, 0, 1],
                                   [1, -1, 0, 1], [-1, -1, 0, 1], [1, 1, 0, 1]]
    let uv: [SIMD2<Float>] = [[0, 0], [1, 0], [0, 1], [1, 1], [0, 1], [1, 0]]
    let sample = try VPhoneAGXRenderProgram(vertex: uvVertex, fragment: textureFragment)
    func draw(_ coords: [SIMD2<Float>], _ sampler: VPhoneAGXTexture.Sampler) throws -> Data {
        try VPhoneAGXMesh(program: sample, vertices: vertices, target: target,
                          input: .sample(coords, texture, sampler)).reference()
    }
    let scaled = try draw(uv, .nearest)
    let linear = try draw(uv, .linear)
    for y in 0 ..< 4 {
        for x in 0 ..< 4 {
            let offset = y * 20 + x * 4, source = y / 2 * 12 + x / 2 * 4
            try check(scaled[offset ..< offset + 4] == pixels[source ..< source + 4])
        }
        try check(scaled.u32(y * 20 + 16) == 0)
    }
    try check(linear[24 ..< 28] == Data([64, 64, 159, 255]))
    try check(linear[0 ..< 4] == pixels[0 ..< 4])
    try check(try draw(uv.map { $0 - SIMD2<Float>(2, 2) }, .linear).u32(68) == pixels.u32(0))
    let read = try VPhoneAGXRenderProgram(vertex: clipCode, fragment: readFragment)
    let result = try VPhoneAGXMesh(program: read, vertices: vertices, target: surface, input: .read(texture)).reference()
    try check(result.prefix(8) == pixels.prefix(8) && result[12 ..< 20] == pixels[12 ..< 20])
    try check(result.u32(8) == 0 && result.u32(20) == 0)
    try rejects { _ = try VPhoneAGXMesh(program: read, vertices: vertices, target: target, input: .read(texture)) }
    func readView(_ view: VPhoneAGXMesh.Viewport) throws -> Data {
        try VPhoneAGXMesh(program: read, vertices: vertices, target: target, input: .read(texture),
                          viewport: view).reference()
    }
    var corner = Data(count: try target.byteCount())
    corner.replaceSubrange(24 ..< 28, with: pixels[16 ..< 20])
    try check(try readView(.init(x: 1, y: 1, width: 1, height: 1)) == corner)
    for (x, y, w, h) in [(1, 1, 2, 1), (1, 1, 1, 2), (-1, 0, 2, 2), (0, -1, 2, 2),
                         (0, 0, 0, 1), (0, 0, 1, 0), (Int.max, 0, 1, 1), (0, 1, 1, Int.max)] {
        try rejects { _ = try readView(.init(x: x, y: y, width: w, height: h)) }
    }
    try rejects { _ = try VPhoneAGXMesh(program: sample, vertices: vertices, target: target) }
    try rejects { _ = try draw(Array(uv.dropLast()), .nearest) }
    var invalid = uv
    invalid[1].y = .infinity
    try rejects { _ = try draw(invalid, .linear) }
    let color = try VPhoneAGXRenderProgram(vertex: colorVertex, fragment: colorFragment)
    let colors: [SIMD4<Float>] = [[1, 0, 0, 1], [0, 1, 0, 1], [0, 0, 1, 1]]
    let triangle = Array(vertices.prefix(3))
    let gradient = try VPhoneAGXMesh(program: color, vertices: triangle, target: target, input: .colors(colors)).reference()
    try check(gradient.prefix(4) == Data([32, 32, 191, 255]))
    try check(gradient.u32(12) == 0)
    let reversed = try VPhoneAGXMesh(program: color, vertices: triangle.reversed(), target: target, input: .colors(colors.reversed()))
    try check(reversed.reference() == gradient)
    try rejects { _ = try VPhoneAGXMesh(program: color, vertices: triangle, target: target, input: .colors([])) }
    try rejects { _ = try VPhoneAGXMesh(program: color, vertices: triangle, target: target, input: .read(texture)) }
}

// metal-tt 27B47, applegpu_g14p. Main programs of the additional
// pipelines in Shaders/Triangle.metal. No device captures.
let colorVertex = Data(base64Encoded: "BTGgDgDI8gAFAaQOAMjyADgAERiAgBEcgYARIIKAESSDgBEAhIARBIWAEQiGgJEMh4CIAA==")!
let colorFragment = Data(base64Encoded: "IYEAAABAEABIAMIASAwAAAkBAATw/AADiAA=")!
let readFragment = Data(base64Encoded: "cgEQRHIFEQRIAMIAcQFAAABiLwA4AEgMAAAJAQAE8PyAA4gA")!
let uvVertex = Data(base64Encoded: "BQGgDgDI8gAFIaQOAMQyADgAEQCAgBEEgYARCIKAEQyDgBEQhICRFIWAiAA=")!
let textureFragment = Data(base64Encoded: "SADCACEBQIAxgUAAAGIPACAAAAA4AEgMAAAJAQAE8PwAA4gA")!

func testAGXLayerDecoder() throws {
    let programs: [(Data, Data, VPhoneAGXRenderProgram.Operation, [Int])] = [
        (colorVertex, colorFragment, .interpolate, [0, 1, 2, 3]),
        (uvVertex, textureFragment, .sample, [0, 1]),
        (clipCode, readFragment, .read, []),
    ]
    for (vertex, fragment, op, expected) in programs {
        let program = try VPhoneAGXRenderProgram(vertex: vertex, fragment: fragment)
        try check(program.operation == op && program.varyings == expected)
        try check(program.lanes == [0, 1, 2, 3])
        for end in 0 ..< vertex.count {
            try rejects { _ = try VPhoneAGXRenderProgram(vertex: vertex.prefix(end), fragment: fragment) }
        }
        for end in 0 ..< fragment.count {
            try rejects { _ = try VPhoneAGXRenderProgram(vertex: vertex, fragment: fragment.prefix(end)) }
        }
        for (other, _, _, _) in programs where other != vertex {
            try rejects { _ = try VPhoneAGXRenderProgram(vertex: other, fragment: fragment) }
        }
        for index in fragment.indices {
            var invalid = fragment
            invalid[index] ^= 0x40
            try rejects("Fragment \(op) accepted mutation at \(index)") {
                _ = try VPhoneAGXRenderProgram(vertex: vertex, fragment: invalid)
            }
        }
    }
    var second = uvVertex
    second[10] = 0xA0 // duplicate u0 instead of the second pointer at u4
    try rejects { _ = try VPhoneAGXRenderProgram(vertex: second, fragment: textureFragment) }
    second = uvVertex
    second[35] = 0x18 // undeclared varying source
    try rejects { _ = try VPhoneAGXRenderProgram(vertex: second, fragment: textureFragment) }
    var permuted = uvVertex
    permuted[35] = 0x14
    permuted[39] = 0x10
    try check(try VPhoneAGXRenderProgram(vertex: permuted, fragment: textureFragment).varyings == [1, 0])
}
