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
    try check(launch.mode == .direct && launch.indirectAddress == nil)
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
    try testCDMGrids(original, address: stream, shaderBase: heap)
    try testCDMCalls(original, address: stream, shaderBase: heap)
}

private func testCDMCalls(_ original: [UInt64: Data], address: UInt64, shaderBase: UInt64) throws {
    let target: UInt64 = 0x9E_FFFF_FFFC
    let call: [UInt32] = [0x3000_009E, 0xFFFF_FFFC], barrier: [UInt32] = [0x600F_FFFF]
    let end: [UInt32] = [0x4000_0000, 0], ret: [UInt32] = [0x8000_0000, 0]
    for layout: VPhoneG14CDM.Layout in [.g14, .g14x] {
        let extra: [UInt32] = layout == .g14x ? [0, 0x4000_0000] : []
        func launch(_ count: UInt32) -> [UInt32] { [2, 0x1000] + extra + [count, 1, 1, 16, 1, 1] }
        func decode(_ root: [UInt32], _ leaf: [UInt32], trim: Int = 0) throws -> [VPhoneG14CDM.Launch] {
            var regions = original
            regions[address] = root.withUnsafeBytes { Data($0) }
            regions[target] = leaf.withUnsafeBytes { Data($0.dropLast(trim)) }
            let stream = VPhoneG14CDM(layout: layout, address: address, length: 4 * root.count, shaderBase: shaderBase)
            return try stream.decode { va, size in
                for (base, data) in regions where va >= base && va - base < data.count {
                    return data.dropFirst(Int(va - base)).prefix(size)
                }
                throw VPhoneT8110Error("Missing CDM stream fragment")
            }
        }
        let root = launch(1) + barrier + call + launch(4) + end
        let leaf = launch(2) + barrier + launch(3) + ret
        let work = try decode(root, leaf)
        try check(work.map { $0.dispatch.threads } == [1, 2, 3, 4])
        let site = address + UInt64((launch(1).count + 1) * 4)
        try check(work.map(\.callSite) == [nil, site, site, nil])
        try check(work.map(\.barrierAfter) == [true, true, false, false])
        try check(work[1].address == target && work[3].address == site + 8)
        for trim in 1 ... (leaf.count * 4) { try rejects { _ = try decode(root, leaf, trim: trim) } }
        for invalid: [UInt32] in [
            ret, call, call + ret, [0x2000_009E, 0xFFFF_FFFC] + end, [0x3000_0100, 0x4000] + end,
            [0x3000_0000, 0] + end, [0x3000_009E, 0xFFFF_FFFD] + end, [0x3000_0000, UInt32(address)] + end,
            [0x3000_00FF, 0xFFFF_FFFC] + end, barrier + root, launch(1) + barrier + barrier + end,
            launch(1) + [0x600F_FFFE] + end, launch(1) + [0x680F_FFFF] + end,
        ] { try rejects { _ = try decode(invalid, leaf) } }
        for sub in [ret, call + ret, launch(2) + end, launch(2) + [0x8000_0000, 1], launch(2) + call + ret] {
            try rejects { _ = try decode(root, sub) }
        }
        let interior = target + UInt64(4 * (launch(2).count + 1))
        let overlap: [UInt32] = [0x3000_0000 | UInt32(interior >> 32), UInt32(truncatingIfNeeded: interior)]
        try rejects { _ = try decode(call + overlap + end, leaf) }
        try rejects { _ = try decode(overlap + call + end, leaf) }
        let eight = Array(repeating: call, count: 8).flatMap { $0 }
        let four = Array(repeating: launch(4), count: 4).flatMap { $0 } + ret
        try check(try decode(eight + end, four).count == 32)
        try rejects { _ = try decode(eight + call + end, launch(1) + ret) }
        try rejects { _ = try decode(eight + launch(1) + end, four) }
    }
    print("Verified bounded G14 and G14X CDM calls, barriers and returns")
}

private func testCDMGrids(_ original: [UInt64: Data], address: UInt64, shaderBase: UInt64) throws {
    let pointer: UInt64 = 0xA7_FFFF_FFFC
    for layout: VPhoneG14CDM.Layout in [.g14, .g14x] {
        let extra: [UInt32] = layout == .g14x ? [0, 0x4000_0000] : []
        for local in [false, true] {
            let parameter: [UInt32] = local ? [131, 1, 1, 31, 1, 1] : [131, 1, 1]
            let launch: [UInt32] = [local ? 0x1000_0002 : 0x0800_0002, 0x1000] + extra
            let offset = launch.count
            let words = launch + [0xA7, 0xFFFF_FFFC] + (local ? [] : [31, 1, 1]) + [0x4000_0000, 0]
            func decode(_ stream: [UInt32], _ args: [UInt32], trim: Int = 0) throws -> [VPhoneG14CDM.Launch] {
                let source = VPhoneG14CDM(layout: layout, address: address, length: stream.count * 4, shaderBase: shaderBase)
                var regions = original
                // The reader can return a slice with a nonzero start index.
                regions.removeValue(forKey: address)
                regions[address - 4] = Data(count: 4) + stream.withUnsafeBytes { Data($0) }
                regions[pointer] = args.withUnsafeBytes { Data($0.dropLast(trim)) }
                return try source.decode { va, count in
                    for (base, data) in regions where va >= base && va - base < data.count {
                        return data.dropFirst(Int(va - base)).prefix(count)
                    }
                    throw VPhoneT8110Error("Unmapped CDM grid")
                }
            }
            let decoded = try decode(words, parameter)
            try check(decoded.count == 1 && decoded[0].pipeline == shaderBase + 0x1000)
            try check(decoded[0].mode == (local ? .indirectLocal : .indirectGlobal))
            try check(decoded[0].indirectAddress == pointer && decoded[0].dispatch.threads == 131 && decoded[0].localSize == 31)
            for trim in 1 ... parameter.count * 4 { try rejects { _ = try decode(words, parameter, trim: trim) } }
            for (index, value): (Int, UInt32) in [(0, 0x1800_0002), (0, launch[0] | 0x10), (offset, 0x1A7),
                                                 (offset + 1, 0xFFFF_FFFD), (1, 0x1004)] {
                var damaged = words
                damaged[index] = value
                try rejects { _ = try decode(damaged, parameter) }
            }
            for (index, value): (Int, UInt32) in [(0, 0), (0, 1 << 20 | 1), (1, 2), (2, 0),
                                                 (3, 0), (3, 1025), (4, 0), (5, 2)] {
                var grid = parameter, stream = words
                if index < parameter.count { grid[index] = value }
                else { stream[offset + 2 + index - 3] = value }
                try rejects { _ = try decode(stream, grid) }
            }
            for count in 2 ..< words.count {
                try rejects { _ = try decode(Array(words.prefix(count)), parameter) }
            }
            let direct: [UInt32] = [2, 0x1000] + extra + [32, 1, 1, 8, 1, 1]
            let multiple = try decode(direct + words, parameter)
            try check(multiple.map(\.localSize) == [8, 31] && multiple.map { $0.dispatch.threads } == [32, 131])
        }
    }
    print("Verified direct and indirect G14 and G14X grid sizes across a 32-bit address boundary")
}
