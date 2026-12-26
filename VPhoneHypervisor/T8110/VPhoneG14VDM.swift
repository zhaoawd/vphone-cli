import Foundation

/// Minimal triangle stream, following the Mesa Asahi VDM, PPP and
/// USC layouts. A private intermediate is bound by layer, not by assuming
/// a T8110 render-target descriptor or a compression mode.
struct VPhoneG14VDM: Codable {
    enum Layout: String, Codable { case g14 = "mesa-g14" }
    let layout: Layout
    var address: UInt64
    var length: Int
    let shaderBase: UInt64
    var layer: Int

    /// One PPP update, vertex state, one draw and the
    /// 32-byte terminate block. Only a complete indexed list supplies
    /// both the buffer pointer and its size in 32-bit words.
    static func streamLength(_ header: UInt32) throws -> Int {
        try format(header).length
    }

    private static func format(_ header: UInt32) throws -> (length: Int, primitive: VPhoneAGXMesh.Primitive) {
        guard let primitive = VPhoneAGXMesh.Primitive(rawValue: header >> 8 & 0xFF) else {
            throw VPhoneT8110Error("Unsupported VDM primitive")
        }
        if header & 0xFFFF_00FF == 0x61C0_0000 { return (72, primitive) }
        guard header & 0xFFF1_0000 == 0x61F0_0000, (header >> 17) & 7 <= 2 else {
            throw VPhoneT8110Error("Unsupported VDM draw mode")
        }
        return (80, primitive)
    }

    private func draw(_ command: Data, read: (UInt64, Int, UInt64) throws -> Data) throws
        -> (runs: [Range<Int>], indices: [UInt16]?, primitive: VPhoneAGXMesh.Primitive) {
        let header = command.u32(24)
        let (size, primitive) = try Self.format(header)
        guard command.count == size, command.u32(size - 32) == 6 << 29,
              command.suffix(28).allSatisfy({ $0 == 0 }) else {
            throw VPhoneT8110Error("Invalid VDM extent or termination")
        }
        let indexed = size == 80
        let count = Int(command.u32(indexed ? 32 : 28))
        guard primitive.triangleCount(count) != nil,
              command.u32(indexed ? 36 : 32) == 1 else {
            throw VPhoneT8110Error("Invalid triangle count or instancing")
        }
        if !indexed {
            let first = Int(command.u32(36))
            guard first <= 192 - count else { throw VPhoneT8110Error("Direct draw outside supported vertex range") }
            return ([first ..< first + count], nil, primitive)
        }
        let buffer = UInt64(header & 255) << 32 | UInt64(command.u32(28))
        let width = 1 << Int(header >> 17 & 7)
        let words = UInt64(command.u32(44))
        guard buffer != 0, words * 4 >= count * width, words * 4 <= VPhoneDeviceRAM.transferLimit,
              words * 4 <= (1 << 40) - buffer else {
            throw VPhoneT8110Error("Invalid VDM index buffer extent")
        }
        let bytes = try read(buffer, count * width, UInt64(width))
        let base = Int(Int32(bitPattern: command.u32(40)))
        var slots = [Int]()
        for i in 0 ..< count {
            let raw: Int
            switch width {
            case 1: raw = Int(bytes[bytes.startIndex + i])
            case 2: raw = Int(bytes.u16(2 * i))
            default: raw = Int(bytes.u32(4 * i))
            }
            let adjusted = raw + base
            guard (0 ..< 192).contains(adjusted) else { throw VPhoneT8110Error("Index outside supported vertex range") }
            slots.append(adjusted)
        }
        // The supported vertex programs fetch attributes by vertex ID.
        // Remap all attributes together, preserving primitive order and
        // sharing. An unused prefix or gap may be unmapped in the UAT.
        var runs = [Range<Int>]()
        var remap = [UInt16](repeating: 0, count: 192)
        for (index, slot) in Set(slots).sorted().enumerated() {
            remap[slot] = UInt16(index)
            if let previous = runs.last, previous.upperBound == slot {
                runs[runs.count - 1] = previous.lowerBound ..< slot + 1
            } else {
                runs.append(slot ..< slot + 1)
            }
        }
        return (runs, slots.map { remap[$0] }, primitive)
    }

    func decode(target: VPhoneFrameSurface, resource: VPhoneG14Queue.Reader? = nil,
                read: VPhoneG14Queue.Reader) throws -> VPhoneAGXMesh {
        func fetch(_ va: UInt64, _ count: Int, alignment: UInt64 = 4) throws -> Data {
            guard va.isMultiple(of: alignment), va < 1 << 40, count > 0, UInt64(count) <= (1 << 40) - va else {
                throw VPhoneT8110Error("Invalid G14 geometry reference")
            }
            let data = try read(va, count)
            guard data.count == count else { throw VPhoneT8110Error("Short geometry read") }
            return data
        }
        _ = try target.byteCount()
        guard target.isBGRA, address.isMultiple(of: 8), length == 72 || length == 80,
              shaderBase.isMultiple(of: 1 << 32), shaderBase < 1 << 40 else {
            throw VPhoneT8110Error("Invalid VDM geometry or shader heap")
        }
        let command = try fetch(address, length)
        let (runs, indices, primitive) = try draw(command, read: fetch)
        let header = command.u32(0)
        let channels: Int
        switch command.u32(20) {
        case 0x0404: channels = 0
        case 0x0606: channels = 2
        case 0x0808: channels = 4
        default: throw VPhoneT8110Error("Unsupported vertex output count")
        }
        let varying = channels != 0
        let ppBytes = varying ? 56 : 48
        guard header >> 8 == ppBytes / 4, command.u32(8) == 0x4000_000E, command.u32(12) == 2,
              command.u32(16) & 63 == 0 else {
            throw VPhoneT8110Error("Unsupported VDM block or draw mode")
        }
        let pp = try fetch(UInt64(header & 255) << 32 | UInt64(command.u32(4)), ppBytes)
        let flags: UInt32 = (1 << 23 | 1 << 11) | (varying ? 1 << 17 | 1 << 18 : 0)
        let fsWord = ppBytes - 16
        guard pp.u32(0) == flags, pp.u32(4) == 0, pp.u32(fsWord + 4) & 63 == 0, pp.u32(fsWord + 12) == 0 else {
            throw VPhoneT8110Error("Unsupported PPP fields")
        }
        let halfWidth = Float(target.width) / 2, halfHeight = Float(target.height) / 2
        let viewport: [Float] = [halfWidth, halfWidth, halfHeight, -halfHeight, 0, 1]
        for (i, value) in viewport.enumerated() where Float(bitPattern: pp.u32(8 + i * 4)) != value {
            throw VPhoneT8110Error("PPP viewport does not match the target")
        }

        let bindings = pp.u32(fsWord + 8)
        if varying {
            // One linear varying after fragcoord W. Z, perspective
            // interpolation, point coordinates and FP16 slots are absent.
            let cf = try fetch(shaderBase + UInt64(bindings), 8)
            guard pp.u32(32) == 1 << 16, pp.u32(36) == UInt32(channels) << 16,
                  cf.u32(0) == UInt32(channels << 8 | (channels + 1)),
                  cf.u32(4) == UInt32(1 << 8 | 3 << 2 | (channels - 1)) else {
                throw VPhoneT8110Error("Unsupported coefficient binding or output selection")
            }
        } else if bindings != 0 { throw VPhoneT8110Error("Unexpected coefficient binding") }
        let hasTexture, hasSampler: Bool
        switch (channels, pp.u32(fsWord)) {
        case (0, 0), (4, 0x1_0000): (hasTexture, hasSampler) = (false, false)
        case (0, 0x10): (hasTexture, hasSampler) = (true, false)
        case (2, 0x1_0210): (hasTexture, hasSampler) = (true, true)
        default: throw VPhoneT8110Error("Unsupported PPP fragment resources")
        }
        let vs = try fetch(shaderBase + UInt64(command.u32(16)), 24)
        let prefix = hasSampler ? 16 : (hasTexture ? 8 : 0)
        let fs = try fetch(shaderBase + UInt64(pp.u32(fsWord + 4)), prefix + 20)
        let uniform = vs.u64(0)
        guard uniform & 0x3FF_FFFF == (varying ? 0x80_001D : 0x40_001D),
              vs.u32(8) == 0x904D, vs.u16(12) == 0x0C0D,
              vs.u32(18) == 0x0100_028D, vs.u16(22) == 0x88,
              fs.u32(prefix) == 0x0010_BC4D, fs.u16(prefix + 4) == 0x080D, fs.u32(prefix + 10) == 0x0100_228D,
              fs.u32(prefix + 14) == 0x0002_F358, fs.u16(prefix + 18) == 0x88 else {
            throw VPhoneT8110Error("Unsupported render USC configuration")
        }
        let vertex = try fetch(shaderBase + UInt64(vs.u32(14)), varying ? 36 + 4 * channels : 28)
        let entry = UInt64(fs.u32(prefix + 6))
        guard entry.isMultiple(of: 4) else { throw VPhoneT8110Error("Unaligned fragment entry") }
        let program = try VPhoneAGXRenderProgram(vertex: vertex) { offset, size in
            guard entry + UInt64(offset + size) <= 1 << 32 else { throw VPhoneT8110Error("Fragment crosses shader heap") }
            return try fetch(shaderBase + entry + UInt64(offset), size, alignment: 2)
        }
        let pointers = try fetch((uniform >> 26) << 2, varying ? 16 : 8)
        func vertices<T: SIMD>(_ pointer: Int, _ type: T.Type) throws -> [T] where T.Scalar == Float {
            let buffer = pointers.u64(pointer)
            let stride = MemoryLayout<T>.stride
            guard buffer < 1 << 40, buffer.isMultiple(of: UInt64(stride)) else {
                throw VPhoneT8110Error("Invalid vertex input address")
            }
            var values = [T]()
            for run in runs {
                let start = buffer + UInt64(run.lowerBound * stride)
                let data = try fetch(start, run.count * stride)
                data.withUnsafeBytes { raw in
                    for i in 0 ..< run.count {
                        values.append(raw.loadUnaligned(fromByteOffset: stride * i, as: T.self))
                    }
                }
            }
            return values
        }
        let positions = try vertices(0, SIMD4<Float>.self)
        let input: VPhoneAGXMesh.Input
        if hasTexture {
            guard let resource else { throw VPhoneT8110Error("Missing texture resource reader") }
            let descriptor = try VPhoneG14Texture.reference(fs.u64(0), sampler: false)
            let texture = try VPhoneG14Texture(fetch(descriptor, 16))
            let image = try texture.bind(resource(texture.surface.address, texture.storageBytes))
            if hasSampler {
                let state = try VPhoneG14Texture.reference(fs.u64(8), sampler: true)
                let filter = try VPhoneG14Texture.filter(fetch(state, 8).u64(0))
                input = .sample(try vertices(8, SIMD2<Float>.self), image, filter)
            } else { input = .read(image) }
        } else if varying { input = .colors(try vertices(8, SIMD4<Float>.self)) }
        else { input = .none }
        return try VPhoneAGXMesh(program: program, vertices: positions, target: target, input: input,
                                 indices: indices, primitive: primitive)
    }
}
