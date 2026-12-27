import Foundation

func testTiledMetal() throws {
    try testMetalChannelViews()
    let renderer = try VPhoneAGXRenderer()
    let engine = VPhoneAGXDrawEngine(renderer)
    let read = try VPhoneAGXRenderProgram(vertex: clipCode, fragment: readFragment)
    let vertices: [SIMD4<Float>] = [[-1, 1, 0, 1], [1, 1, 0, 1], [-1, -1, 0, 1],
                                    [1, -1, 0, 1], [-1, -1, 0, 1], [1, 1, 0, 1]]
    for (width, height) in [(1, 1), (5, 3), (129, 65), (36, 101), (256, 128)] {
        let target = VPhoneFrameSurface(address: 0x4000, width: width, height: height, stride: width * 4)
        var linear = Data(count: try target.byteCount())
        for y in 0 ..< height {
            for x in 0 ..< width {
                let offset = (y * width + x) * 4
                linear[offset] = UInt8((x + 7 * y) & 255)
                linear[offset + 1] = UInt8(y & 255)
                linear[offset + 2] = UInt8((x * 3) & 255)
                linear[offset + 3] = UInt8((y * 13 + 19 * x) & 255)
            }
        }
        for full in [false, true] {
            let tile = try VPhoneAGXTile(width: width, height: height, fullyTwiddled: full)
            // Independent encoder: visit quadrants in Z order without using
            // the bit expansion or Metal address functions.
            var storage = Data()
            func quadrant(_ x: Int, _ y: Int, _ widthOfTile: Int) {
                if widthOfTile == 1 {
                    if x < width, y < height {
                        let index = (y * width + x) * 4
                        storage.append(linear[index ..< index + 4])
                    } else {
                        storage.append(contentsOf: [255, 1, 255, 255])
                    }
                    return
                }
                let half = widthOfTile / 2
                quadrant(x, y, half)
                quadrant(x + half, y, half)
                quadrant(x, y + half, half)
                quadrant(x + half, y + half, half)
            }
            let rows = tile.storageBytes / (tile.columns * tile.side * tile.side * 4)
            for row in 0 ..< rows {
                for column in 0 ..< tile.columns { quadrant(column * tile.side, row * tile.side, tile.side) }
            }
            let image = try VPhoneAGXTexture(target, storage, tile: tile)
            let mesh = try VPhoneAGXMesh(program: read, vertices: vertices, target: target, input: .read(image))
            try check(mesh.reference() == linear)
            let result = try engine.draw(mesh)
            try check(result.bytes == linear, "Tiled Metal mismatch for \(width)x\(height), full \(full)")
            let opaque = try VPhoneAGXTexture(target, storage, tile: tile, swizzle: .rgb1)
            let readView = try VPhoneAGXMesh(program: read, vertices: vertices, target: target, input: .read(opaque))
            var expected = linear
            for i in stride(from: 0, to: expected.count, by: 4) {
                expected.swapAt(i, i + 2)
                expected[i + 3] = 255
            }
            try check(try readView.reference() == expected && engine.draw(readView).bytes == expected)
        }
    }
    print("10 tiled BGRA8 controls and 10 RGB1 Metal reads matched independent linear pixels")
}

/// A different channel selection is a view of the same storage. Keep
/// the backing in the cache while reversing the draw order on the next pass.
private func testMetalChannelViews() throws {
    let renderer = try VPhoneAGXRenderer()
    let program = try VPhoneAGXRenderProgram(vertex: uvVertex, fragment: textureFragment)
    let target = VPhoneFrameSurface(address: 0x8000, width: 16, height: 4, stride: 64)
    let layer = VPhoneRenderLayer(source: target, x: 0, y: 0, width: 16, height: 4, opacity: 255, operation: .copy)
    let codes: [UInt64] = [0x60A, 0x688, 0x80A, 0x888]
    let colors: [UInt32] = [0x4169_220B, 0x410B_2269, 0xFF69_220B, 0xFF0B_2269]
    for layout: VPhoneG14Texture.Layout in [.linear, .gpu, .twiddled] {
        for reverse in [false, true] {
            var draws = [VPhoneAGXMesh]()
            for column in 0 ..< 4 {
                let index = reverse ? 3 - column : column
                var bytes = Data(count: 16)
                let shape = UInt64(127) << 28 | UInt64(127) << 42
                bytes.putLE(shape | codes[index] << 16 | 0x0A02 | layout.rawValue << 4, at: 0)
                let pitch: UInt64 = layout == .linear ? 32 : 0
                bytes.putLE(0x1000 | pitch << 46, at: 8)
                let descriptor = try VPhoneG14Texture(bytes)
                let texels = [UInt32](repeating: 0x4169_220B, count: descriptor.storageBytes / 4)
                let storage = texels.withUnsafeBytes { Data($0) }
                let image = try descriptor.bind(storage)
                let x = Float(column) * 0.5 - 1
                let vertices: [SIMD4<Float>] = [[x, 1, 0, 1], [x + 0.5, 1, 0, 1], [x, -1, 0, 1], [x + 0.5, -1, 0, 1]]
                let coords = [SIMD2<Float>](repeating: [0.5, 0.5], count: 4)
                let mesh = try VPhoneAGXMesh(program: program, vertices: vertices, target: target,
                                             input: .sample(coords, image, reverse ? .linear : .nearest), primitive: .triangleStrip)
                draws.append(mesh)
            }
            let pass = try VPhoneAGXRenderPass(draws)
            let expected = pass.reference()
            for x in 0 ..< 16 {
                try check(expected.u32(x * 4) == colors[reverse ? 3 - x / 4 : x / 4])
            }
            let input = try VPhoneRenderInput(target: target, layers: [layer], pixels: [nil], geometry: [0: pass])
            let frame = try renderer.render(input)
            try check(frame.bytes == input.reference() && frame.privateDraws == 4)
            try check(frame.textureHits == (reverse ? 4 : 3) && frame.textureUploads == (reverse ? 0 : 1))
        }
    }
    print("Verified four G14 channel views of a single Metal upload for each of three texture layouts")
}

func testG14Tiles() throws {
    typealias Layout = VPhoneG14Texture.Layout
    func make(_ w: Int, _ h: Int, _ layout: Layout) throws -> VPhoneG14Texture {
        var raw = Data(count: 16)
        let shape = UInt64(w - 1) << 28 | UInt64(h - 1) << 42
        raw.putLE(shape | 0x060A_0A02 | layout.rawValue << 4, at: 0)
        raw.putLE(UInt64(0x4000), at: 8)
        return try VPhoneG14Texture(raw)
    }
    let small = try make(5, 3, .gpu)
    try check(small.storageBytes == 8 * 4 * 4)
    let data = (0 ..< 32).flatMap { [UInt8($0), 0, 0, 255] as [UInt8] }
    let pixels = try small.bind(Data(data))
    // Independent manual ordering for two neighboring 4x4 tiles.
    let order = [[0, 1, 4, 5, 16], [2, 3, 6, 7, 18], [8, 9, 12, 13, 24]]
    for y in order.indices {
        for x in order[y].indices { try check(pixels.texel(x, y).x == Float(order[y][x])) }
    }
    try rejects { _ = try small.bind(Data(data.dropLast())) }
    try rejects { _ = try small.bind(Data(data + [0])) }
    try rejects { _ = try make(4097, 64, .twiddled) }
    let cases: [(Int, Int, Layout, Int, Int, Int)] = [
        (1, 1, .twiddled, 1, 1, 1), (1, 65, .gpu, 1, 1, 128),
        (13, 77, .twiddled, 16, 16, 128), (101, 36, .gpu, 64, 128, 64),
        (129, 65, .gpu, 64, 192, 128), (129, 65, .twiddled, 128, 256, 128),
        (1125, 2436, .gpu, 64, 1152, 2496), (1125, 2436, .twiddled, 2048, 2048, 4096),
    ]
    for (width, height, layout, side, w, h) in cases {
        let descriptor = try make(width, height, layout)
        guard let tile = descriptor.tile else { throw TestFailure("Expected a tiled texture") }
        try check(tile.side == side && tile.columns == w / side && descriptor.storageBytes == w * h * 4)
        // Also exercise skinny, non-square, non-power-of-two and partial tiles.
        if width > 1024 { continue }
        var used = Set<Int>()
        for y in 0 ..< height {
            for x in 0 ..< width {
                let offset = tile.offset(x, y)
                try check(offset.isMultiple(of: 4) && offset >= 0 && offset < descriptor.storageBytes)
                try check(used.insert(offset).inserted)
            }
        }
    }
    let tiled = try make(256, 128, .gpu)
    let full = try make(256, 128, .twiddled)
    try check(tiled.tile?.offset(0, 64) == 65536)
    try check(full.tile?.offset(0, 64) == 32768)
    try check(tiled.tile?.offset(128, 0) == 32768)
    try check(full.tile?.offset(128, 0) == 65536)
    print("Verified G14 tiled and fully twiddled BGRA8 addressing")
}
