import Foundation

func testAGXCommands() throws {
    // Independent little-endian Mesa G14 packet fields. The shader is our own
    // vphone_scale. Uniforms are absolute, the USC and shader use a 4 GiB heap.
    let stream: UInt64 = 0x8000, heap: UInt64 = 0x2_0000_0000
    let usc = heap + 0x1000, shader = heap + 0x3000, bindings: UInt64 = 0x1_0000_4000
    let commands: [UInt32] = [2, 0x1000, 128, 1, 1, 32, 1, 1, 0x4000_0000, 0]
    let pointers: [UInt64] = [0x3100_0000, 0x3200_0000]
    var regions: [UInt64: Data] = [
        stream: commands.withUnsafeBytes { Data($0) },
        usc: Data([0x1D, 0, 0x80, 0, 0x40, 0, 0, 1, 0x4D, 0x90, 0, 0,
                   0x0D, 0x0C, 0, 0x30, 0, 0, 0x8D, 2, 0, 1, 0x88, 0]),
        shader: Data(base64Encoded: "chkQBAURwA4AyPIAOAA6AcgCAhAahcYCAQAaicSCAgB+DcoKgABFAcQOAMjyAIgA")!,
        bindings: pointers.withUnsafeBytes { Data($0) },
    ]
    func read(_ address: UInt64, _ count: Int) throws -> Data {
        for (start, data) in regions where address >= start && address - start < data.count {
            let offset = Int(address - start)
            return data.dropFirst(offset).prefix(count)
        }
        throw VPhoneT8110Error("Unmapped test data")
    }
    var source = VPhoneG14CDM(layout: .g14, address: stream, length: 40, shaderBase: heap)
    let launches = try source.decode(read)
    try check(launches.count == 1)
    let launch = launches[0]
    try check(launch.pipeline == usc && launch.localSize == 32)
    try check(launch.dispatch.programAddress == shader && launch.dispatch.byteCount == 48)
    try check(launch.dispatch.inputAddress == pointers[0] && launch.dispatch.outputAddress == pointers[1])
    try check(launch.dispatch.threads == 128)
    let original = regions
    for (start, data) in original {
        for i in 0 ..< data.count {
            regions[start] = data.prefix(i)
            try rejects { _ = try source.decode(read) }
        }
        regions = original
    }
    for (pointer, offset, value) in [(usc, 0, 0xDD), (usc, 2, 0), (usc, 13, 8), (usc, 20, 4),
                                    (usc, 22, 0x38), (stream, 3, 8), (stream, 4, 1), (stream, 12, 2),
                                    (stream, 20, 0), (stream, 35, 0x60), (shader, 46, 0)] {
        regions[pointer]![offset] = UInt8(value)
        try rejects { _ = try source.decode(read) }
        regions = original
    }
    var padded = commands
    padded.insert(contentsOf: [0, 0x4000_0000], at: 2)
    regions[stream] = padded.withUnsafeBytes { Data($0) }
    source.length = 48
    try rejects { _ = try source.decode(read) }
    source.layout = .g14x
    try check(try source.decode(read).count == 1)
    source.address = .max - 3
    try rejects { _ = try source.decode(read) }
    source.address = stream
    source.shaderBase = .max
    try rejects { _ = try source.decode(read) }
}
