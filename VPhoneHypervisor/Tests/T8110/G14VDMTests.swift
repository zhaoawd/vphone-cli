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
