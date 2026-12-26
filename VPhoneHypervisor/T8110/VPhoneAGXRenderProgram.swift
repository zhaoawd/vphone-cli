import Foundation

/// Translate the position-only vertex and constant fragment subset emitted
/// by metal-tt for the lab pipeline. Unsupported instructions stop decoding.
struct VPhoneAGXRenderProgram: Equatable {
    let vertex, fragment: Data
    let lanes: [Int]
    let color: SIMD4<Float>

    init(_ archive: VPhoneMetalArchive) throws {
        let entries = archive.programs.filter { $0.subtype == 0x172 }
        guard entries.count == 2, let vs = entries.first(where: { $0.stage == "vertex" }),
              let fs = entries.first(where: { $0.stage == "fragment" })
        else { throw VPhoneT8110Error("Expected a single G14P render pipeline") }
        try self.init(vertex: vs.code, fragment: fs.code)
    }

    init(vertex: Data, fragment: Data) throws {
        self.vertex = vertex
        self.fragment = fragment
        lanes = try Self.position(vertex)
        color = try Self.constant(fragment)
    }

    private static func position(_ code: Data) throws -> [Int] {
        // Load four consecutive float registers from u0 indexed by r5
        // (vertex ID in this pipeline). Wait for the load before exporting.
        guard code.count == 28, let load = VPhoneAGXTransfer(code.u64(0)), !load.store,
              load.base == 0, load.index == 5, load.lanes == 4, code.u16(8) == 0x38,
              code.u16(26) == 0x88 else { throw VPhoneT8110Error("Unsupported G14P vertex fetch") }
        var lanes = [Int](repeating: -1, count: 4)
        for i in 0 ..< 4 {
            let op = code.u32(10 + 4 * i)
            let source = Int((op >> 10) & 63) - load.register
            let index = Int((op >> 16) & 63)
            // st_var / st_var_final with low register and immediate UVS index.
            guard op & 0x3FF == (i == 3 ? 0x91 : 0x11), op >> 22 == 0x202, index < 4,
                  lanes[index] == -1, (0 ..< 4).contains(source) else {
                throw VPhoneT8110Error("Invalid vertex position output")
            }
            lanes[index] = source
        }
        return lanes
    }

    private static func constant(_ code: Data) throws -> SIMD4<Float> {
        guard code.count == 44 else { throw VPhoneT8110Error("Unsupported G14P fragment length") }
        var color = SIMD4<Float>(repeating: 0)
        var mask = 0
        var offset = 0
        for i in 0 ..< 4 {
            let op = code.u16(offset)
            let register = Int((op >> 10) & 31)
            let value = Float(bitPattern: code.u32(offset + 2))
            // mov_imm. The first instruction kills helper invocations. This
            // shader has no derivatives, implicit LOD, discard or side effects.
            guard op & 0x3FF == 0x162, register < 4, mask & (1 << register) == 0,
                  (op >> 15 != 0) == (i == 0), i != 0 || code.u16(offset + 6) == 0x4000,
                  value.isFinite, (0 ... 1).contains(value) else {
                throw VPhoneT8110Error("Invalid fragment color definition")
            }
            mask |= 1 << register
            color[register] = value
            offset += i == 0 ? 8 : 6
        }
        // wait_pix groups used by the single-sample BGRA8 pipeline.
        for (group, flags) in [(512, 3), (12, 0)] {
            let wait = code.u32(offset)
            guard wait & 0xFF == 0x48, (wait >> 8) & 0x3FFF == group, wait >> 22 == flags else {
                throw VPhoneT8110Error("Unsupported pixel dependency")
            }
            offset += 4
        }
        let tile = code.u64(offset)
        guard tile & 0xFFFF == 0x109, (tile >> 16) & 255 == 0, (tile >> 24) & 15 == 4,
              (tile >> 28) & 255 == 0, (tile >> 36) & 15 == 15, tile >> 40 == 0x0380FC,
              code.u16(offset + 8) == 0x88 else { throw VPhoneT8110Error("Unsupported st_tile or missing stop") }
        return color
    }
}

extension Data {
    func u16(_ offset: Int) -> UInt16 {
        withUnsafeBytes { UInt16(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: UInt16.self)) }
    }
}
