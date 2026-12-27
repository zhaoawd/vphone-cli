import Foundation

/// Two application pages between the last diagnostic VDM page and
/// firmware graphics storage. Only the CDM destination is writable.
struct VPhoneG14VertexDispatch {
    let input: UInt64 = 0xDC_8000
    let output: UInt64 = 0xDC_C000
    let moving: Bool
    let perFrame: Bool
    var threads: Int { perFrame ? 9 : sourceCount }
    private var sourceCount: Int { moving ? 64 * 9 : 12 }
    var binding: UInt64? { moving ? 0x1C_0000 : nil }
    var computeBinding: UInt64? { perFrame ? 0x1F_0000 : nil }

    init(moving: Bool = false, perFrame: Bool = false) {
        self.moving = moving || perFrame
        self.perFrame = perFrame
    }

    func source(for program: VPhoneAGXComputeProgram) throws -> Data {
        // Preimages of the reference positions under vphone_scale.
        // Check the actual shader before adding it to the command stream.
        var values = [Float](), expected = [Float]()
        for slot in 0 ..< sourceCount {
            let x, y: Float
            if moving {
                let phase = slot / 9, vertex = slot % 9
                let delta = Float(16 - abs((phase + 16) % 64 - 32)) / 128
                x = Float(vertex / 3 - 1) * 0.625 + Float(vertex % 3 - 1) * 0.25 + delta
                y = vertex % 3 == 1 ? 0.75 : -0.75
            } else {
                x = Float(slot / 4 - 1) * 0.625 + (slot & 1 == 0 ? -0.25 : 0.25)
                y = slot & 2 == 0 ? 0.75 : -0.75
            }
            values += [0, y * 4, (x - 0.25) * 2, 1]
            expected += [x, y, 0, 1]
        }
        guard try program.evaluate(values, threads: sourceCount) == expected else {
            throw VPhoneT8110Error("Expected vphone_scale output for the diagnostic vertices")
        }
        return values.withUnsafeBytes { Data($0) }
    }
}

/// Placement changes only the synthetic stream, never the trace schema.
enum VPhoneG14VDMPlacement { case contiguous, linked, called }

/// The list and strip fixtures cover the same three disjoint quads.
/// Indexed draws share the vertex and varying tables.
enum VPhoneG14Geometry: String {
    case triangles, quads, u8, u16, u32, strip, strip8, strip16, strip32, restart8, restart16, restart32, multi, rebind
    case indirect, indirect16, indirectRestart

    var isIndirect: Bool { self == .indirect || self == .indirect16 || self == .indirectRestart }

    var indexCode: Int? {
        switch self {
        case .triangles, .quads, .strip, .indirect: nil
        case .u8, .strip8, .restart8, .multi, .rebind: 0
        case .u16, .strip16, .restart16, .indirect16: 1
        case .u32, .strip32, .restart32, .indirectRestart: 2
        }
    }

    var restartIndex: UInt32? {
        switch self {
        case .restart8: 0xFF
        case .restart16: 0xFFFF
        case .restart32, .indirectRestart: .max
        default: nil
        }
    }

    var primitive: VPhoneAGXMesh.Primitive {
        switch self {
        case .strip, .strip8, .strip16, .strip32, .restart8, .restart16, .restart32, .indirectRestart: .triangleStrip
        default: .triangles
        }
    }

    var elements: [Int] {
        if self == .triangles { return Array(0 ..< 9) }
        if self == .multi { return [4, 5, 6, 6, 5, 7] }
        if self == .rebind { return [0, 1, 2, 2, 1, 3] }
        if let restartIndex {
            let marker = Int(restartIndex)
            return [0, 1, 2, 3, marker, 4, 5, 6, 7, marker, 8, 9, 10, 11]
        }
        if primitive == .triangleStrip {
            // Repeat the last and next corners at the two boundaries.
            return [0, 1, 2, 3, 3, 4, 4, 5, 6, 7, 7, 8, 8, 9, 10, 11]
        }
        return [0, 1, 2, 2, 1, 3, 4, 5, 6, 6, 5, 7, 8, 9, 10, 10, 9, 11]
    }

    func writeVertices(into page: inout Data, operation: VPhoneAGXRenderProgram.Operation, positions: Bool) {
        guard self != .triangles else {
            writeTriangles(into: &page, operation: operation, positions: positions)
            return
        }
        let order = indexCode == nil ? elements : Array(0 ..< 12)
        let colors: [SIMD4<Float>] = [[1, 0.25, 0.125, 1], [0.125, 0.75, 1, 1],
                                      [0.5, 1, 0.25, 1], [0.875, 0.375, 1, 1]]
        for (index, vertex) in order.enumerated() {
            let slot = index + (self == .indirect ? 2 : 0)
            let i = vertex / 4, corner = vertex % 4
            let u = Float(corner & 1), v = Float(corner >> 1)
            if positions {
                let x = Float(i - 1) * 0.625
                let p = SIMD4<Float>(x - 0.25 + u * 0.5, 0.75 - v * 1.5, 0, 1)
                for c in 0 ..< 4 { page.putLE(p[c].bitPattern, at: 0xC00 + 16 * slot + 4 * c) }
            }
            if operation == .interpolate {
                let color = colors[(i + corner) % 4]
                for c in 0 ..< 4 { page.putLE(color[c].bitPattern, at: 0xE00 + 16 * slot + 4 * c) }
            } else if operation == .sample {
                page.putLE(u.bitPattern, at: 0xE00 + 8 * slot)
                page.putLE(v.bitPattern, at: 0xE04 + 8 * slot)
            }
        }
    }

    private func writeTriangles(into page: inout Data, operation: VPhoneAGXRenderProgram.Operation, positions: Bool) {
        for i in 0 ..< 3 {
            if positions {
                let x = Float(i - 1) * 0.625
                let coordinates: [Float] = [x - 0.25, -0.75, 0, 1, x, 0.75, 0, 1, x + 0.25, -0.75, 0, 1]
                for (j, v) in coordinates.enumerated() { page.putLE(v.bitPattern, at: 0x800 + i * 48 + j * 4) }
            }
            if operation == .interpolate {
                let colors: [Float] = [1, 0.25, 0.125, 1, 0.125, 0.75, 1, 1, 0.5, 1, 0.25, 1]
                for j in colors.indices { page.putLE(colors[(j + 4 * i) % 12].bitPattern, at: 0x900 + i * 48 + j * 4) }
            } else if operation == .sample {
                let uv: [Float] = [0, 1, 0.5, 0, 1, 1]
                for (j, v) in uv.enumerated() { page.putLE(v.bitPattern, at: 0x900 + i * 24 + j * 4) }
            }
        }
    }
}

extension VPhoneFrameTrace {
    private static func geometryBlock(_ program: VPhoneAGXRenderProgram, gpu: UInt64,
                                      textureLayout: VPhoneG14Texture.Layout, shape: VPhoneG14Geometry,
                                      vertices: VPhoneG14VertexDispatch? = nil, insetViewport: Bool = false)
        -> (page: Data, words: [UInt32], textured: Bool) {
        let count = UInt32(shape.elements.count)
        let primitive = shape.primitive.rawValue << 8
        var page = Data(count: 0x4000)
        func write<T: FixedWidthInteger>(_ offset: Int, _ value: T) {
            page.withUnsafeMutableBytes { $0.storeBytes(of: value.littleEndian, toByteOffset: offset, as: T.self) }
        }
        let channels = program.varyings.count
        let usesTexture = program.operation == .sample || program.operation == .read
        let varying = channels > 0
        let outputs = UInt32(4 + channels) * 0x101
        let ppFlags: UInt32 = varying ? 1 << 17 | 1 << 18 : 0
        var vdm: [UInt32] = [(varying ? 14 : 12) << 8, UInt32(gpu + 0x100)]
        func bindVertices(_ group: Int) {
            let state = 0x200 + 64 * group
            let pointers = 0x400 + 16 * group
            if let marker = shape.restartIndex { vdm += [2 << 29 | 15, marker] }
            else { vdm.append(2 << 29 | 14) }
            vdm += [2, UInt32(gpu) + UInt32(state), outputs]
            let halves: UInt64 = varying ? 8 : 4
            let table = vertices?.binding ?? (gpu + UInt64(pointers))
            write(state, table << 24 | halves << 20 | 0x1D)
            write(state + 8, UInt32(0x904D))
            write(state + 12, UInt16(0x0C0D))
            write(state + 14, UInt32(gpu + 0x500))
            write(state + 18, UInt32(0x0100_028D))
            write(state + 22, UInt16(0x88))
            let first = group * 4
            let positions = vertices?.output ?? (gpu + UInt64(shape == .triangles ? 0x800 : 0xC00))
            write(pointers, positions + UInt64(first * 16))
            if varying {
                let stride = channels * 4
                write(pointers + 8, gpu + UInt64(shape == .triangles ? 0x900 : 0xE00 + first * stride))
            }
        }
        bindVertices(0)
        // Two direct strips surround an indexed list. The rebind fixture
        // starts all three draws at slot zero in separate buffer ranges.
        let strip = UInt32(3 << 29 | 7 << 22) | VPhoneAGXMesh.Primitive.triangleStrip.rawValue << 8
        if shape == .multi || shape == .rebind { vdm += [strip, 4, 1, 0] }
        if shape == .rebind { bindVertices(1) }
        // Nonzero starts and a signed base make either a missing index
        // offset or an unsigned base observable in the rendered quads.
        let firstIndex = shape.isIndirect ? 3 : 0
        let bias = shape.isIndirect ? 7 : 0
        let arguments: [UInt32]
        if shape.isIndirect {
            let words: [UInt32] = shape.indexCode == nil ? [count, 1, 2, 0] :
                [count, 1, UInt32(firstIndex), UInt32(bitPattern: -Int32(bias)), 0]
            for (i, value) in words.enumerated() { write(0xB80 + 4 * i, value) }
            arguments = [0, UInt32(gpu + 0xB80)]
        } else {
            arguments = [count, 1, 0]
        }
        let flags: UInt32 = shape.isIndirect ? 1 << 26 : 7 << 22
        let draw: UInt32 = 3 << 29 | flags | primitive
        if let code = shape.indexCode {
            let width = 1 << code
            let restart: UInt32 = shape.restartIndex == nil ? 0 : 1 << 16
            let header: UInt32 = draw | 3 << 20 | UInt32(code << 17) | restart
            let size = ((count + UInt32(firstIndex)) * UInt32(width) + 3) / 4
            vdm += [header, UInt32(gpu + 0xB00)] + arguments + [size]
            for (i, vertex) in shape.elements.enumerated() {
                let value = UInt32(vertex) == shape.restartIndex ? vertex : vertex + bias
                let offset = 0xB00 + width * (i + firstIndex)
                for byte in 0 ..< width { page[offset + byte] = UInt8(truncatingIfNeeded: value >> (8 * byte)) }
            }
        } else {
            vdm += [draw] + arguments
        }
        if shape == .multi { vdm += [strip, 4, 1, 8] }
        if shape == .rebind {
            bindVertices(2)
            vdm += [strip, 4, 1, 0]
        }
        write(0x100, UInt32(1 << 23 | 1 << 11) | ppFlags)
        // The optional first viewport covers 192 x 96 at (24, 8).
        // Leave the overlay at full size to exercise the next PPP update.
        let viewport: [Float] = insetViewport ? [120, 96, 56, -48, 0, 1] : [128, 128, 64, -64, 0, 1]
        for (index, value) in viewport.enumerated() { write(0x108 + index * 4, value.bitPattern) }
        let fs = varying ? 0x128 : 0x120
        var resources: UInt32 = usesTexture ? 0x10 : 0
        if program.operation == .sample { resources |= 1 << 9 }
        if varying {
            write(0x120, UInt32(1 << 16))
            write(0x124, UInt32(channels << 16))
            resources |= 1 << 16
            write(fs + 8, UInt32(gpu + 0x700))
            write(0x700, UInt32(channels + 1) | UInt32(channels << 8))
            write(0x704, UInt32(1 << 8 | 3 << 2 | (channels - 1)))
        }
        write(fs, resources)
        write(fs + 4, UInt32(gpu + 0x300))
        var cursor = 0x300
        if usesTexture {
            write(cursor, (gpu + 0xA00) << 24 | (1 << 20) | 0xDD)
            cursor += 8
            if program.operation == .sample {
                write(cursor, (gpu + 0xA40) << 24 | (1 << 20) | 0x9D)
                cursor += 8
                write(0xA40, UInt64(1 << 23 | 1 << 25))
            }
            // B,G,R,A swizzle, UNORM8, level zero. Only the linear source
            // has an extra 64 bytes per row and a partial final page.
            let shape: UInt64 = 0x060A_0A02 | (255 << 28) | (127 << 42)
            write(0xA00, shape | textureLayout.rawValue << 4)
            let pitch: UInt64 = textureLayout == .linear ? 67 : 0
            write(0xA08, (UInt64(0xF0_0000) >> 2) | pitch << 46)
        }
        write(cursor, UInt32(0x0010_BC4D))
        write(cursor + 4, UInt16(0x080D))
        write(cursor + 6, UInt32(gpu + 0x600))
        write(cursor + 10, UInt32(0x0100_228D))
        write(cursor + 14, UInt32(0x0002_F358))
        write(cursor + 18, UInt16(0x88))
        page.replaceSubrange(0x500 ..< 0x500 + program.vertex.count, with: program.vertex)
        page.replaceSubrange(0x600 ..< 0x600 + program.fragment.count, with: program.fragment)
        shape.writeVertices(into: &page, operation: program.operation, positions: vertices == nil)
        return (page, vdm, usesTexture)
    }

    /// The encoder shares a page with the first program. A second full
    /// PPP binding uses its own page and draws triangles over the first mesh.
    /// The intermediate remains private to the compositor.
    func withGeometry(_ program: VPhoneAGXRenderProgram, textureLayout: VPhoneG14Texture.Layout = .linear,
                      shape: VPhoneG14Geometry = .triangles, overlay: VPhoneAGXRenderProgram? = nil,
                      vertices: VPhoneG14VertexDispatch? = nil, vdmPlacement: VPhoneG14VDMPlacement = .contiguous,
                      insetViewport: Bool = false) throws -> Self {
        guard origin == .synthetic, ramBase == 0x8_0000_0000, geometry == nil,
              let index = regions.firstIndex(where: { $0.address == contexts }),
              contexts == ramBase, regions[index].data.count == 6 * 0x4000, context == 2 else {
            throw VPhoneT8110Error("Expected an unmodified diagnostic template")
        }
        let gpu: UInt64 = 0xDC_0000
        let target = VPhoneFrameSurface(address: 0xE0_0000, width: 256, height: 128, stride: 1024)
        if let vertices {
            let pte = 3 * 0x4000 + Int(vertices.output / 0x4000) * 8
            let motion = vertices.moving && (overlay ?? program).operation == .sample
            let expected: VPhoneG14Geometry = vertices.moving && overlay == nil ? .triangles : .rebind
            guard shape == expected, !vertices.moving || motion,
                  regions[index].data.u64(pte) == (ramBase + vertices.output) | 0x00E0_0000_0000_0403 else {
                throw VPhoneT8110Error("Expected matching vertex bindings and a CDM destination")
            }
        }
        let generatedOverlay = vertices?.moving == true && overlay != nil
        var blocks = [Self.geometryBlock(program, gpu: gpu, textureLayout: textureLayout, shape: shape,
                                         vertices: generatedOverlay ? nil : vertices, insetViewport: insetViewport)]
        if let overlay {
            blocks.append(Self.geometryBlock(overlay, gpu: gpu + 0x4000, textureLayout: textureLayout, shape: .triangles,
                                             vertices: generatedOverlay ? vertices : nil))
        }
        let usesTexture = blocks.contains { $0.textured }
        guard usesTexture || textureLayout == .linear else { throw VPhoneT8110Error("Shader has no texture input") }
        let vdm = blocks.flatMap(\.words) + [6 << 29]
        guard vdm.count * 4 + 28 <= 0x100 else { throw VPhoneT8110Error("VDM stream overlaps PPP data") }
        for (i, word) in vdm.enumerated() { blocks[0].page.putLE(word, at: i * 4) }
        var result = self
        var tables = regions[index].data
        if vdmPlacement != .contiguous {
            // Split at record boundaries. Keep the first PPP and all shader,
            // vertex and texture addresses identical to the contiguous case.
            let stream = try VPhoneG14VDM.scan { vdm[$0 / 4] }
            guard let first = stream.draws.first, let last = stream.draws.last,
                  stream.length == vdm.count * 4 + 28 else { throw VPhoneT8110Error("Invalid diagnostic VDM extent") }
            let split = last.ppp == 0 ? first.offset : last.ppp
            let tail = last.offset > split ? last.offset : last.end
            let middleVA: UInt64 = 0xF8_0000, tailVA: UInt64 = 0xFA_0000
            func link(_ address: UInt64, call: Bool = false) -> Data {
                var bytes = Data(count: 8)
                bytes.putLE(UInt32(4 << 29) | (call ? 1 << 28 : 0) | UInt32(address >> 32), at: 0)
                bytes.putLE(UInt32(truncatingIfNeeded: address), at: 4)
                return bytes
            }
            var branch = link(middleVA, call: vdmPlacement == .called)
            let middle = blocks[0].page.subdata(in: split ..< tail) + link(tailVA)
            var end = blocks[0].page.subdata(in: tail ..< stream.length)
            if vdmPlacement == .called {
                // The same middle fragment jumps to a return-only barrier.
                // Resume in the caller with the original tail and terminator.
                branch.append(end)
                end = Data(count: 4)
                end.putLE(UInt32(1 << 29 | 1 << 27), at: 0)
            }
            for (va, physical, bytes) in [(middleVA, ramBase + 0xFC_8000, middle), (tailVA, ramBase + 0xFC_0000, end)] {
                let pte = 3 * 0x4000 + Int(va / 0x4000) * 8
                guard tables.u64(pte) == 0 else { throw VPhoneT8110Error("VDM continuation is already mapped") }
                tables.putLE(physical | 0x00E0_0000_0000_0443, at: pte)
                result.regions.append(.init(address: physical, data: bytes))
            }
            blocks[0].page.resetBytes(in: split ..< stream.length)
            blocks[0].page.replaceSubrange(split ..< split + branch.count, with: branch)
        }
        if let binding = vertices?.binding {
            // The synthetic AP updates one position pointer after display
            // completion. Keep both program pages outside its writable set.
            let pte = 3 * 0x4000 + Int(binding / 0x4000) * 8
            guard tables.u64(pte) == 0 else { throw VPhoneT8110Error("Occupied vertex binding page") }
            let last = blocks.count - 1
            let table = blocks[last].page.subdata(in: 0x400 ..< 0x410)
            blocks[last].page.resetBytes(in: 0x400 ..< 0x410)
            tables.putLE((ramBase + binding) | 0x00E0_0000_0000_0443, at: pte)
            result.regions.append(.init(address: ramBase + binding, data: table))
        }
        if usesTexture {
            let texture: UInt64 = 0xF0_0000
            let tile = textureLayout == .linear ? nil :
                try VPhoneAGXTile(width: 256, height: 128, fullyTwiddled: textureLayout == .twiddled)
            var data = Data(repeating: 0xDB, count: tile?.storageBytes ?? (1088 * 128))
            for y in 0 ..< 128 {
                for x in 0 ..< 256 {
                    let offset = tile?.offset(x, y) ?? (y * 1088 + x * 4)
                    data[offset] = UInt8(255 - x)
                    data[offset + 1] = UInt8(2 * y)
                    data[offset + 2] = UInt8((x / 32 + y / 16).isMultiple(of: 2) ? 255 : 56)
                    data[offset + 3] = 255
                }
            }
            let length = VPhoneDeviceRAM.pageSize
            let pages = (data.count + length - 1) / length
            for slot in 0 ..< pages {
                let start = slot * length, end = min(data.count, start + length)
                let swapped = slot ^ 1
                let physical = ramBase + texture + UInt64((swapped < pages ? swapped : slot) * length)
                let index = 3 * length + (Int(texture) / length + slot) * 8
                guard tables.u64(index) == 0 else { throw VPhoneT8110Error("Texture page is already mapped") }
                tables.putLE(physical | 0x00E0_0000_0000_0443, at: index)
                result.regions.append(.init(address: physical, data: Data(data[start ..< end])))
            }
        }
        for (i, block) in blocks.enumerated() {
            let va = gpu + UInt64(i) * 0x4000
            let pte = 3 * 0x4000 + Int(va / 0x4000) * 8
            guard tables.u64(pte) == 0 else { throw VPhoneT8110Error("Geometry page is already mapped") }
            tables.putLE((ramBase + va) | 0x00E0_0000_0000_0443, at: pte)
            result.regions.append(.init(address: ramBase + va, data: block.page))
        }
        result.regions[index] = .init(address: contexts, data: tables)
        result.geometry = [.init(layout: .g14, address: gpu, length: vdm.count * 4 + 28, shaderBase: 0, layer: layers.count)]
        result.layers.append(.init(source: target, x: 402, y: 300, width: 320, height: 160, opacity: 255, operation: .copy))
        return result
    }
}
