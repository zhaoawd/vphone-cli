import Foundation

func testG14VDM(_ board: VPhoneD16Board) throws {
    try testG14Viewports(board)
    try testVDMResources(board)
    try testG14Indirect(board)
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
    func singleLength(_ header: UInt32) throws -> Int {
        try VPhoneG14VDM.scan { $0 == 8 ? 0x4000_000E : ($0 == 24 ? header : 6 << 29) }.length
    }
    try check(try singleLength(0x61C0_0900) == 72)
    for width: UInt32 in 0 ... 2 {
        try check(try singleLength(0x61F0_0900 | width << 17) == 80)
    }
    for header: UInt32 in [0x61C0_0901, 0x61C1_0900, 0x61F1_0900, 0x61F6_0900, 0x61C0_0B00, 0x61F0_0E00] {
        try rejects { _ = try singleLength(header) }
    }
    try check(frame.input.pixels[index] == mesh.reference())
    try check(frame.input.pixels[index].contains(128))
    try check(frame.input.pixels[index].contains(0))
    try check(frame.input.layers[index].source.address == mesh.target.address)
    try rejects {
        _ = try VPhoneRenderInput(target: trace.target, layers: trace.layers, pixels: frame.input.pixels,
                                  geometry: frame.input.passes)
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
    func decodePass(_ data: Data, _ source: VPhoneG14VDM) throws -> VPhoneAGXRenderPass {
        try source.decode(target: mesh.target) { va, count in
            guard va >= stream.address && va - stream.address < data.count else { throw VPhoneT8110Error("Read outside page") }
            return data.dropFirst(Int(va - stream.address)).prefix(count)
        }
    }
    func decode(_ data: Data, _ source: VPhoneG14VDM) throws -> VPhoneAGXMesh {
        let pass = try decodePass(data, source)
        try check(pass.meshes.count == 1)
        return pass.meshes[0]
    }
    try check(try decode(page, stream).vertices == mesh.vertices)
    // Three direct draws share a single state block. The order of
    // the draws must survive sorting the attribute fetches.
    var batch = page
    var multiple = stream
    multiple.length = 104
    for (index, first) in [6, 0, 3].enumerated() {
        let offset = 24 + 16 * index
        batch.putLE(UInt32(0x61C0_0600), at: offset)
        batch.putLE(UInt32(3), at: offset + 4)
        batch.putLE(UInt32(1), at: offset + 8)
        batch.putLE(UInt32(first), at: offset + 12)
    }
    batch.putLE(UInt32(6 << 29), at: 72)
    try testVDMLinks(batch.prefix(multiple.length))
    let assembled = try decode(batch, multiple)
    try check(assembled.vertices == mesh.vertices && assembled.indices == [6, 7, 8, 0, 1, 2, 3, 4, 5])
    try check(assembled.reference() == mesh.reference())
    for (offset, value): (Int, UInt32) in [(24, 6 << 29), (40, 0), (44, 2), (48, 0),
                                           (52, 190), (56, 6 << 29), (72, 0), (100, 1)] {
        var invalid = batch
        invalid.putLE(value, at: offset)
        try rejects { _ = try decode(invalid, multiple) }
    }
    // Restart strip winding after a draw with an odd triangle count.
    var strips = batch
    strips.putLE(UInt32(0x61C0_0900), at: 24)
    strips.putLE(UInt32(0x61C0_0900), at: 40)
    strips.putLE(UInt32(4), at: 44)
    let restarted = try decode(strips, multiple)
    try check(restarted.indices == [6, 7, 8, 0, 1, 2, 2, 1, 3, 3, 4, 5])
    try rejects { _ = try VPhoneG14VDM.scan { $0 == 8 ? 0x4000_000E : ($0 < 168 ? 0x61C0_0600 : 6 << 29) } }
    var full = page
    multiple.length = 248
    for i in 0 ..< 8 {
        let offset = 24 + i * 24
        let words: [UInt32] = [0x61F0_0600, UInt32(stream.address + 0xB00), 24, 1, 0, 7]
        for (j, word) in words.enumerated() { full.putLE(word, at: offset + j * 4) }
    }
    for i in 0 ..< 27 { full[0xB00 + i] = UInt8(i % 3) }
    full.putLE(UInt32(6 << 29), at: 216)
    try check(try decode(full, multiple).indices?.count == 192)
    full.putLE(UInt32(27), at: 24 + 7 * 24 + 8)
    try rejects { _ = try decode(full, multiple) }
    // Each vertex-state block addresses the same program, but slot zero
    // can now refer to a different triangle. Keep PPP outside the stream.
    var rebound = page
    rebound.replaceSubrange(0x1000 ..< 0x1030, with: page[0x100 ..< 0x130])
    rebound.putLE(UInt32(stream.address + 0x1000), at: 4)
    rebound.replaceSubrange(0x240 ..< 0x258, with: page[0x200 ..< 0x218])
    rebound.putLE((stream.address + 0x440) << 24 | 0x40_001D, at: 0x240)
    rebound.putLE(stream.address + 0x830, at: 0x440)
    for i in 0 ..< 8 {
        let offset = 8 + 40 * i
        let usc = stream.address + (i.isMultiple(of: 2) ? 0x200 : 0x240)
        let state: [UInt32] = [0x4000_000E, 2, UInt32(usc), 0x0404]
        for (j, word) in state.enumerated() { rebound.putLE(word, at: offset + 4 * j) }
        rebound.replaceSubrange(offset + 16 ..< offset + 40, with: full[24 ..< 48])
    }
    rebound.replaceSubrange(328 ..< 360, with: page[40 ..< 72])
    rebound.replaceSubrange(0xB00 ..< 0xB18, with: full[0xB00 ..< 0xB18])
    multiple.length = 360
    let bound = try decode(rebound, multiple)
    try check(bound.indices?.count == 192 && bound.vertices.count == 24)
    // Eight full PPP + VS + indexed draw records. Keep the last draw at
    // 24 elements so all eight together just fit the 192-index budget.
    var updates = rebound
    for i in 0 ..< 8 {
        let offset = 48 * i
        updates.replaceSubrange(offset ..< offset + 8, with: rebound.prefix(8))
        updates.replaceSubrange(offset + 8 ..< offset + 48, with: rebound[8 + i * 40 ..< 48 + i * 40])
    }
    updates.putLE(UInt32(24), at: 368)
    updates.replaceSubrange(384 ..< 416, with: page[40 ..< 72])
    var longest = stream
    longest.length = 416
    let pass = try decodePass(updates, longest)
    try check(pass.meshes.count == 8 && pass.triangleCount == 64)
    try check(pass.meshes.allSatisfy { $0.indices?.count == 24 && $0.vertices.count == 3 })
    try check(pass.reference() == bound.reference())
    let records = try longest.records(in: updates.prefix(416))
    try check(records.map(\.ppp) == (0 ..< 8).map { $0 * 48 })
    for (offset, value): (Int, UInt32) in [(48, 13 << 8), (48, 14 << 8), (52, 0), (56, 6 << 29),
                                           (56, 0x61C0_0600), (56, 12 << 8), (72, 12 << 8), (72, 6 << 29),
                                           (368, 27), (384, 12 << 8), (412, 1)] {
        var invalid = updates
        invalid.putLE(value, at: offset)
        try rejects("invalid PPP draw at \(offset)") { _ = try decodePass(invalid, longest) }
    }
    for length in [72, 80, 88, 104, 408, 424] {
        var truncated = longest
        truncated.length = length
        try rejects { _ = try decodePass(updates, truncated) }
    }
    for i in 0 ..< 192 {
        try check(bound.vertices[Int(bound.indices![i])] == mesh.vertices[(i / 24 % 2) * 3 + i % 3])
    }
    for offset in [48, 52, 56, 60, 0x240, 0x248, 0x24E, 0x256, 0x440] {
        var invalid = rebound
        invalid[offset] ^= 1
        try rejects("invalid vertex binding at \(offset)") { _ = try decode(invalid, multiple) }
    }
    for records: [UInt32] in [[0x4000_000E], [0x61C0_0600, 0x4000_000E],
                              [0x61C0_0600, 0x4000_000E, 0x4000_000E, 0x61C0_0600]] {
        try rejects { _ = try VPhoneG14VDM.scan { $0 == 8 ? 0x4000_000E : (records + [6 << 29])[($0 - 24) / 16] } }
    }
    // The test reader implements a sparse position buffer. Any load
    // touching the gaps or fetching an unused prefix is an error.
    let externalVertices: UInt64 = 0x80_0000_0000
    let slots = [4, 5, 6, 30, 31, 32, 189, 190, 191]
    func sparse(_ data: Data, _ source: VPhoneG14VDM, _ mapping: [Int]) throws -> VPhoneAGXMesh {
        var buffer = data
        buffer.putLE(externalVertices, at: 0x400)
        var loaded = [Int]()
        let result = try source.decode(target: mesh.target) { va, size in
            if va >= externalVertices {
                let first = Int((va - externalVertices) / 16)
                guard va.isMultiple(of: 16), size.isMultiple(of: 16),
                      let start = mapping.firstIndex(of: first),
                      mapping.dropFirst(start).prefix(size / 16).elementsEqual(first ..< first + size / 16) else {
                    throw TestFailure("Unexpected read of unused vertex at slot \(first)")
                }
                loaded.append(contentsOf: first ..< first + size / 16)
                return page.dropFirst(0x800 + start * 16).prefix(size)
            }
            guard va >= source.address, va - source.address < buffer.count else { throw TestFailure("Bad sparse stream") }
            return buffer.dropFirst(Int(va - source.address)).prefix(size)
        }
        try check(loaded == mapping && result.meshes.count == 1 && result.meshes[0].vertices == mesh.vertices)
        return result.meshes[0]
    }
    var shifted = page
    shifted.putLE(UInt32(183), at: 36)
    let direct = try sparse(shifted, stream, Array(183 ..< 192))
    try check(direct.indices == nil && direct.reference() == mesh.reference())
    for first: UInt32 in [184, .max] {
        shifted.putLE(first, at: 36)
        try rejects { _ = try decode(shifted, stream) }
    }
    var indexed = stream
    indexed.length = 80
    // An explicit restart value precedes the three shader words. Compare
    // the raw index before subtracting the base. Neither short runs nor the
    // restart value should make the sparse reader fetch an unused slot.
    var restarting = stream
    restarting.length = 84
    for code in 0 ... 2 {
        var payload = page
        let width = 1 << code
        let marker = UInt32.max >> (32 - 8 * width)
        let raw: [UInt32] = [marker, 26, 27, marker, 5, 6, 7, marker, marker, 31, 32, 33, 190, 191, 192, marker, 28, marker]
        payload.replaceSubrange(16 ..< 28, with: page[12 ..< 24])
        payload.putLE(UInt32(0x4000_000F), at: 8)
        payload.putLE(marker, at: 12)
        let fields: [UInt32] = [0x61F1_0900 | UInt32(code << 17), UInt32(stream.address + 0xB00),
                                UInt32(raw.count), 1, .max, UInt32((width * raw.count + 3) / 4), 6 << 29]
        for (i, word) in fields.enumerated() { payload.putLE(word, at: 28 + 4 * i) }
        for (i, value) in raw.enumerated() {
            for j in 0 ..< width { payload[0xB00 + i * width + j] = UInt8(truncatingIfNeeded: value >> (8 * j)) }
        }
        let result = try sparse(payload, restarting, slots)
        try check(result.primitive == .triangles && result.triangleCount == 5)
        try check(result.indices == [0, 1, 2, 3, 4, 5, 5, 4, 6, 5, 6, 7, 7, 6, 8])
        if code == 0 {
            // Eight PPP groups, each with two six-vertex strips separated
            // by a nonstandard restart value that also fits a vertex slot.
            var full = payload
            full.replaceSubrange(0x1000 ..< 0x1030, with: page[0x100 ..< 0x130])
            full.putLE(UInt32(stream.address + 0x1000), at: 4)
            let elements: [UInt8] = [0, 1, 2, 3, 4, 5, 42, 0, 1, 2, 3, 4, 5]
            full.replaceSubrange(0xB00 ..< 0xB00 + elements.count, with: elements)
            full.putLE(UInt32(42), at: 12)
            full.putLE(UInt32(elements.count), at: 36)
            full.putLE(UInt32(0), at: 44)
            for i in 1 ..< 8 { full.replaceSubrange(52 * i ..< 52 * (i + 1), with: full.prefix(52)) }
            full.replaceSubrange(416 ..< 448, with: payload[52 ..< 84])
            var maximum = stream
            maximum.length = 448
            let pass = try decodePass(full, maximum)
            try check(pass.triangleCount == 64 && pass.meshes.count == 8)
            try check(pass.meshes.allSatisfy { $0.vertices.count == 6 && $0.indices?.count == 24 })
            full.putLE(UInt32(256), at: 12)
            try rejects { _ = try decodePass(full, maximum) }
            maximum.length = 452
            try check(!maximum.validLength)
        }
        for (offset, value): (Int, UInt32) in [(8, 0x4000_000E), (12, marker - 1), (16, 3), (20, 1),
            (24, 0xDEAD), (28, 0x61F1_0600), (36, 4), (40, 2), (48, 1), (52, 0), (80, 1)] {
            var invalid = payload
            invalid.putLE(value, at: offset)
            try rejects("invalid restart field at \(offset)") { _ = try decode(invalid, restarting) }
        }
        var tooMany = payload
        tooMany.putLE(UInt32(67), at: 36)
        tooMany.putLE(UInt32(67), at: 48)
        tooMany.replaceSubrange(0xB00 ..< 0xB00 + 67 * width, with: Data(repeating: 0, count: 67 * width))
        tooMany.putLE(UInt32(0), at: 44)
        try rejects { _ = try decode(tooMany, restarting) }
        tooMany.putLE(UInt32(66), at: 36)
        try check(try decode(tooMany, restarting).indices?.count == 192)
    }
    print("Verified U8/U16/U32 primitive restart, signed base, strip winding and sparse fetches")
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
        var split = payload
        for (i, value) in expected.enumerated() {
            split.putLE(UInt32(slots[Int(value)]) + 12, at: 0xB00 + i * width)
        }
        let compact = try sparse(split, indexed, slots)
        try check(compact.indices == expected && compact.reference() == result.reference())
        split.putLE(UInt64.max - 15, at: 0x400)
        try rejects { _ = try decode(split, indexed) }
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
        try check(other.meshes.count == 1 && other.meshes[0].indices == expected)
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
    print("Verified nonzero first vertex and sparse U8/U16/U32 position fetches")
    for offset in [1, 8, 12, 16, 24, 28, 32, 40, 68, 0x100, 0x108, 0x120, 0x200,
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
