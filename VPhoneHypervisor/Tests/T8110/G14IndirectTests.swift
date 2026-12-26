import Foundation
import Metal

func testG14Indirect(_ board: VPhoneD16Board) throws {
    let program = try VPhoneAGXRenderProgram(vertex: clipCode, fragment: amberCode)
    let trace = try VPhoneFrameTrace.diagnostic(board).withGeometry(program)
    guard let stream = trace.geometry?.first,
          let page = trace.regions.first(where: { $0.address == trace.ramBase + stream.address })?.data else {
        throw TestFailure("Missing VDM source")
    }
    let target = trace.layers[stream.layer].source
    let pointer: UInt64 = 0x4C_4000_3FFC
    let buffer: UInt64 = 0x93_FFFF_FC00
    // Check the fixture against the SDK's argument structures. The VDM
    // decoder reads little-endian words without importing Metal.
    for shape: VPhoneG14Geometry in [.indirect, .indirect16, .indirectRestart] {
        let sample = try VPhoneFrameTrace.diagnostic(board).withGeometry(program, shape: shape)
        guard let source = sample.regions.first(where: { $0.address == sample.ramBase + stream.address })?.data else {
            throw TestFailure("Missing indirect argument fixture")
        }
        let expected: Data
        if shape == .indirect {
            let args = MTLDrawPrimitivesIndirectArguments(vertexCount: 18, instanceCount: 1, vertexStart: 2, baseInstance: 0)
            expected = withUnsafeBytes(of: args) { Data($0) }
        } else {
            let args = MTLDrawIndexedPrimitivesIndirectArguments(indexCount: shape == .indirect16 ? 18 : 14,
                                                                 instanceCount: 1, indexStart: 3,
                                                                 baseVertex: -7, baseInstance: 0)
            expected = withUnsafeBytes(of: args) { Data($0) }
        }
        try check(source.dropFirst(0xB80).prefix(expected.count) == expected)
    }
    func decode(_ words: [UInt32], arguments: [UInt32], width: Int = 0) throws -> VPhoneAGXMesh {
        var source = stream
        source.length = 24 + words.count * 4 + 32
        var data = page
        data.resetBytes(in: 24 ..< source.length)
        for (i, word) in (words + [6 << 29]).enumerated() { data.putLE(word, at: 24 + i * 4) }
        let pass = try source.decode(target: target) { va, size in
            if va == pointer {
                try check(size == arguments.count * 4)
                return arguments.withUnsafeBytes { Data($0) }
            }
            if width > 0, va == buffer + UInt64(5 * width) {
                try check(size == 6 * width)
                var result = Data(count: size)
                for (i, value) in [10, 11, 12, 12, 11, 10].enumerated() { result[i * width] = UInt8(value) }
                return result
            }
            guard va >= source.address, va - source.address < data.count else {
                throw VPhoneT8110Error("Unmapped indirect read")
            }
            return data.dropFirst(Int(va - source.address)).prefix(size)
        }
        return pass.meshes[0]
    }

    let direct: [UInt32] = [0x6400_0600, 0x4C, 0x4000_3FFC]
    let first = try decode(direct, arguments: [3, 1, 3, 0])
    try check(first.indices == nil && first.vertices.count == 3)
    for args: [UInt32] in [[0, 1, 0, 0], [3, 0, 0, 0], [3, 1, 190, 0], [3, 1, 0, 1]] {
        try rejects { _ = try decode(direct, arguments: args) }
    }
    for invalid: [UInt32] in [[0x6400_0600, 0, 0], [0x6400_0600, 0x14C, 0x4000_3FFC],
                              [0x6400_0600, 0xFF, 0xFFFF_FFFC], [0x6400_0600, 0x4C, 0x4000_3FFD],
                              [0x65C0_0600, 0x4C, 0x4000_3FFC], [0x6400_0601, 0x4C, 0x4000_3FFC]] {
        try rejects { _ = try decode(invalid, arguments: [3, 1, 3, 0]) }
    }
    for code in 0 ... 2 {
        let width = 1 << code
        let words: [UInt32] = [0x6430_0693 | UInt32(code << 17), 0xFFFF_FC00, 0x4C, 0x4000_3FFC,
                               UInt32((11 * width + 3) / 4)]
        let args: [UInt32] = [6, 1, 5, UInt32(bitPattern: -7), 0]
        let result = try decode(words, arguments: args, width: width)
        try check(result.indices == [0, 1, 2, 2, 1, 0] && result.vertices == first.vertices)
        var short = words
        short[4] -= 1
        try rejects { _ = try decode(short, arguments: args, width: width) }
        for (field, value): (Int, UInt32) in [(0, .max), (1, 2), (2, .max), (3, 0x8000_0000), (4, 1)] {
            var bad = args
            bad[field] = value
            try rejects { _ = try decode(words, arguments: bad, width: width) }
        }
    }
    print("Verified indirect vertex starts, index offsets and signed bases at distinct 40-bit addresses")
}
