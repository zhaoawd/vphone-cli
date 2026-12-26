import Foundation

func testG14VDM(_ board: VPhoneD16Board) throws {
    try testVDMResources(board)
    let program = try VPhoneAGXRenderProgram(vertex: clipCode, fragment: amberCode)
    let basic = try VPhoneFrameTrace.diagnostic(board)
    let trace = try basic.withGeometry(program)
    let memory = try VPhoneFrameMemory(trace, board: board)
    try memory.configureDisplay()
    let frame = try memory.prepare()
    try check(frame.input.geometry.count == 1)
    let index = trace.layers.count - 1
    guard let mesh = frame.input.geometry[index], let stream = trace.geometry?.first else {
        throw TestFailure("Missing VDM layer")
    }
    try check(mesh.program == program && mesh.vertices.count == 9)
    try check(frame.input.pixels[index] == mesh.reference())
    try check(frame.input.pixels[index].contains(128))
    try check(frame.input.pixels[index].contains(0))
    try check(frame.input.layers[index].source.address == mesh.target.address)
    try rejects {
        _ = try VPhoneRenderInput(target: trace.target, layers: trace.layers, pixels: frame.input.pixels,
                                  geometry: frame.input.geometry)
    }
    var bad = trace
    bad.geometry = [stream, stream]
    try rejects { _ = try VPhoneFrameMemory(bad, board: board) }
    bad = trace
    bad.geometry?[0].layer = 100
    try rejects { _ = try VPhoneFrameMemory(bad, board: board) }
    bad = trace
    bad.layers[index].source.address = trace.target.address
    try rejects {
        let invalid = try VPhoneFrameMemory(bad, board: board)
        try invalid.configureDisplay()
        _ = try invalid.prepare()
    }
    let regions = trace.regions
    let memoryBase = trace.ramBase + stream.address
    guard let page = regions.first(where: { $0.address == memoryBase })?.data else {
        throw TestFailure("Missing VDM test commands")
    }
    func decode(_ data: Data, _ source: VPhoneG14VDM) throws -> VPhoneAGXMesh {
        try source.decode(target: mesh.target) { va, count in
            guard va >= stream.address && va - stream.address < data.count else { throw VPhoneT8110Error("Read outside page") }
            return data.dropFirst(Int(va - stream.address)).prefix(count)
        }
    }
    try check(try decode(page, stream).vertices == mesh.vertices)
    var indexed = stream
    indexed.length = 80
    let expected: [UInt16] = [0, 1, 2, 3, 4, 5, 6, 7, 8, 0, 2, 1]
    for code in 0 ... 2 {
        let width = 1 << code
        var payload = page
        payload.putLE(UInt32(0x61F0_0600) | UInt32(code << 17), at: 24)
        payload.putLE(UInt32(stream.address + 0xB00), at: 28)
        payload.putLE(UInt32(expected.count), at: 32)
        payload.putLE(UInt32(1), at: 36)
        payload.putLE(Int32(-12), at: 40)
        payload.putLE(UInt32(expected.count * width / 4), at: 44)
        payload.putLE(UInt32(6 << 29), at: 48)
        for (i, value) in expected.enumerated() {
            payload.putLE(UInt32(value) + 12, at: 0xB00 + i * width)
        }
        let result = try decode(payload, indexed)
        try check(result.indices == expected && result.vertices == mesh.vertices)
        try check(result.reference() == mesh.reference() && result.triangleCount == 4)
        var high = payload
        high[24] = 0x41
        high.putLE(UInt32(0x3FFC), at: 28)
        let external: UInt64 = 0x41_0000_3FFC
        let other = try indexed.decode(target: mesh.target) { va, size in
            if va == external {
                try check(size == expected.count * width)
                return payload.dropFirst(0xB00).prefix(size)
            }
            guard va >= stream.address, va - stream.address < high.count else { throw VPhoneT8110Error("Bad reference") }
            return high.dropFirst(Int(va - stream.address)).prefix(size)
        }
        try check(other.indices == expected)
        high[24] = 0xFF
        high.putLE(UInt32.max - 3, at: 28)
        try rejects { _ = try decode(high, indexed) }
        try rejects { _ = try decode(payload, stream) }
        for (offset, value): (Int, UInt32) in [(24, 0x61F6_0600), (24, 0x61F1_0600),
            (24, 0x61E0_0600), (24, 0x61F0_0601), (28, 0), (32, 4), (32, 195), (36, 2),
            (40, UInt32.max / 2), (40, 0x8000_0000), (44, 2), (44, .max), (48, 0), (76, 1),
            (0xB00, 11), (0xB00, .max)] {
            var bad = payload
            bad.putLE(value, at: offset)
            try rejects("invalid index field at \(offset)") { _ = try decode(bad, indexed) }
        }
        if width > 1 {
            payload[28] |= 1
            try rejects { _ = try decode(payload, indexed) }
        }
    }
    try rejects { _ = try decode(page, indexed) }
    for offset in [1, 8, 12, 16, 24, 28, 32, 36, 40, 68, 0x100, 0x108, 0x120, 0x200,
                   0x20C, 0x212, 0x216, 0x300, 0x30E, 0x400, 0x500, 0x600] {
        var corrupted = page
        corrupted[offset] ^= 1
        try rejects("corrupt VDM byte \(offset)") { _ = try decode(corrupted, stream) }
    }
    var malformed = stream
    malformed.length = Int.max
    try rejects { _ = try decode(page, malformed) }
    malformed = stream
    malformed.address = UInt64.max
    try rejects { _ = try decode(page, malformed) }
}
