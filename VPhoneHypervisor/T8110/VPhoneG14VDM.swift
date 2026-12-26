import Foundation

/// Minimal direct triangle stream, following the Mesa Asahi VDM, PPP and
/// USC layouts. A private intermediate is bound by layer, not by assuming
/// a T8110 render-target descriptor or a compression mode.
struct VPhoneG14VDM: Codable {
    enum Layout: String, Codable { case g14 = "mesa-g14" }
    let layout: Layout
    var address: UInt64
    var length: Int
    let shaderBase: UInt64
    var layer: Int

    func decode(target: VPhoneFrameSurface, read: VPhoneG14Queue.Reader) throws -> VPhoneAGXMesh {
        func fetch(_ va: UInt64, _ count: Int) throws -> Data {
            guard va.isMultiple(of: 4), va < 1 << 40, count > 0, UInt64(count) <= (1 << 40) - va else {
                throw VPhoneT8110Error("Invalid G14 geometry reference")
            }
            let data = try read(va, count)
            guard data.count == count else { throw VPhoneT8110Error("Short geometry read") }
            return data
        }
        _ = try target.byteCount()
        guard target.isBGRA, address.isMultiple(of: 8), length == 72,
              shaderBase.isMultiple(of: 1 << 32), shaderBase < 1 << 40 else {
            throw VPhoneT8110Error("Invalid VDM geometry or shader heap")
        }
        let command = try fetch(address, length)
        // PPP update, vertex state, direct non-indexed triangle list and
        // a padded 32-byte terminate block. No trailing commands are ignored.
        let header = command.u32(0)
        guard header >> 8 == 12, command.u32(8) == 0x4000_000E, command.u32(12) == 2,
              command.u32(16) & 63 == 0, command.u32(20) == 0x0404,
              command.u32(24) == 0x61C0_0600, command.u32(32) == 1, command.u32(36) == 0,
              command.u32(40) == 6 << 29, command.suffix(28).allSatisfy({ $0 == 0 }) else {
            throw VPhoneT8110Error("Unsupported VDM block or draw mode")
        }
        let count = Int(command.u32(28))
        guard (3 ... 192).contains(count), count.isMultiple(of: 3) else { throw VPhoneT8110Error("Invalid triangle count") }
        let pp = try fetch(UInt64(header & 255) << 32 | UInt64(command.u32(4)), 48)
        guard pp.u32(0) == (1 << 23 | 1 << 11), pp.u32(4) == 0,
              pp.u32(32) == 0, pp.u32(36) & 63 == 0, pp.u64(40) == 0 else {
            throw VPhoneT8110Error("Unsupported PPP fields")
        }
        let halfWidth = Float(target.width) / 2, halfHeight = Float(target.height) / 2
        let viewport: [Float] = [halfWidth, halfWidth, halfHeight, -halfHeight, 0, 1]
        for (i, value) in viewport.enumerated() where Float(bitPattern: pp.u32(8 + i * 4)) != value {
            throw VPhoneT8110Error("PPP viewport does not match the target")
        }

        let vs = try fetch(shaderBase + UInt64(command.u32(16)), 24)
        let fs = try fetch(shaderBase + UInt64(pp.u32(36)), 20)
        let uniform = vs.u64(0)
        // Vertex input from one pointer at u0, fragment output to one
        // single-sample UNORM8 tile. Reject preshaders and scratch spills.
        guard uniform & 0x3FF_FFFF == 0x40_001D, vs.u32(8) == 0x904D, vs.u16(12) == 0x0C0D,
              vs.u32(18) == 0x0100_028D, vs.u16(22) == 0x88,
              fs.u32(0) == 0x0010_BC4D, fs.u16(4) == 0x080D, fs.u32(10) == 0x0100_228D,
              fs.u32(14) == 0x0002_F358, fs.u16(18) == 0x88 else {
            throw VPhoneT8110Error("Unsupported render USC configuration")
        }
        let vertex = try fetch(shaderBase + UInt64(vs.u32(14)), 28)
        let fragment = try fetch(shaderBase + UInt64(fs.u32(6)), 44)
        let program = try VPhoneAGXRenderProgram(vertex: vertex, fragment: fragment)
        let buffer = try fetch((uniform >> 26) << 2, 8).u64(0)
        guard buffer.isMultiple(of: 16) else { throw VPhoneT8110Error("Unaligned vertex input") }
        let data = try fetch(buffer, count * 16)
        let positions = data.withUnsafeBytes { raw in
            (0 ..< count).map { raw.loadUnaligned(fromByteOffset: 16 * $0, as: SIMD4<Float>.self) }
        }
        return try VPhoneAGXMesh(program: program, vertices: positions, target: target)
    }
}
