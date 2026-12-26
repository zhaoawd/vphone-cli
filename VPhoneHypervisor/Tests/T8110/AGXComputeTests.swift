import Foundation
import Metal

func testAGXMetal(_ archives: [String]) throws {
    let renderer = try VPhoneAGXRenderer()
    let device = renderer.device
    let engine = VPhoneAGXComputeEngine(renderer: renderer, capacity: 2)
    let path = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Shaders/Arithmetic.metal")
    let source = try String(contentsOf: path, encoding: .utf8)
    let library = try device.makeLibrary(source: source, options: nil)
    let count = 257
    for path in archives {
        let url = URL(fileURLWithPath: path)
        let name = url.deletingPathExtension().lastPathComponent
        let archive = try VPhoneMetalArchive(Data(contentsOf: url))
        guard let code = archive.programs.first?.code, let function = library.makeFunction(name: name) else {
            throw TestFailure("Unknown shader fixture \(name)")
        }
        let pipeline = try device.makeComputePipelineState(function: function)
        let program = try VPhoneAGXComputeProgram(code: code)
        let input: [Float] = (0 ..< count * program.inputWidth).map { Float((13 * $0 + 3) % 31 - 15) / 16 }
        let scalar = try program.evaluate(input, threads: count)
        let native = try engine.dispatch(pipeline, input: input, threads: count, outputWidth: program.outputWidth)
        try check(native == scalar, "Original MSL differs from CPU for \(name)")
        let first = try engine.execute(code, input: input, threads: count)
        try check(first.values == native && !first.cacheHit, "Translation mismatch for \(name)")
        let cached = try engine.execute(code, input: input, threads: count)
        try check(cached.values == native && cached.cacheHit, "Cache mismatch for \(name)")
        try check(engine.cachedPrograms <= 2)
        print("\(name): \(count) invocations, native MSL == CPU == translated MSL")
    }
}

func testAGXDecoderErrors() throws {
    // Same register schedule with and without intermediate saturation.
    let sum = Data(base64Encoded: "chEQBAUBgA4AyPIAOAC6gcJCLMACADqBxsICwAIARQGEDgDAEgCIAA==")!
    let limit = Data(base64Encoded: "chEQBAUBgA4AyPIAOAD6gcJCLMACADqBxsICwAIARQGEDgDAEgCIAA==")!
    let input: [Float] = [1, 0.75, 0.5, 0.25, -2, 0.25, 0.5, 1, 0.125, 0.5, 0.25, 0, 0, 2, 2, 2]
    try check(try VPhoneAGXComputeProgram(code: sum).evaluate(input, threads: 4) == [1.59375, -1, 0.25, 5.75])
    try check(try VPhoneAGXComputeProgram(code: limit).evaluate(input, threads: 4) == [1.21875, 0.875, 0.25, 2.75])
    try rejects { _ = try VPhoneAGXComputeProgram(code: Data()) }
    try rejects { _ = try VPhoneAGXComputeProgram(code: Data([0x88, 0])) }
    try rejects { _ = try VPhoneAGXComputeProgram(code: Data([0x72, 0x01, 0x10])) }
    try rejects { _ = try VPhoneAGXComputeProgram(code: Data(repeating: 0, count: 8192)) }
}

func testAGXArithmetic(_ code: Data, name: String) throws {
    let program = try VPhoneAGXComputeProgram(code: code)
    let input: [Float] = [0.25, 0.5, 0.75, 1, 1, 0.75, 0.5, 0.25]
    let expected: [Float]
    switch name {
    case "vphone_solid": expected = [0.25, 0.5, 0.75, 1, 0.25, 0.5, 0.75, 1]
    case "vphone_scale": expected = [0.625, 0.125, 0.1875, 1, 0.5, 0.1875, 0.75, 0.25]
    case "vphone_sum": expected = [1.5, 1.59375]
    case "vphone_limit": expected = [1.5, 1.21875]
    case "vphone_clamp": expected = [0.125, 1, 1, 0.25, 0.75, 0.75, 0.25, 1]
    case "vphone_double": expected = [0.5, 1.0]
    default: throw TestFailure("Unknown archive fixture")
    }
    let data = Array(input.prefix(2 * program.inputWidth))
    try check(try program.evaluate(data, threads: 2) == expected, "Wrong \(name) result")
    try rejects { _ = try program.evaluate(data + [0], threads: 2) }
    try rejects { _ = try program.evaluate(data, threads: Int.max) }
    for i in 0 ..< code.count { try rejects { _ = try VPhoneAGXComputeProgram(code: code.prefix(i)) } }
    var unsupported = code
    unsupported[unsupported.startIndex + 2] = 0xFF
    try rejects { _ = try VPhoneAGXComputeProgram(code: unsupported) }
    try rejects { _ = try VPhoneAGXComputeProgram(code: code + Data([0x88, 0])) }
    print("\(name) scalar reference passed")
}
