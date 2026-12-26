import Foundation

/// G14P single-sample BGRA8 pipelines. The lab profile connects outputs
/// 4...7 to coefficient registers starting at zero, in order.
struct VPhoneAGXRenderProgram: Equatable {
    enum Operation: Equatable {
        case constant(SIMD4<Float>)
        case interpolate
        case read
        case sample
    }

    let vertex, fragment: Data
    let lanes, varyings: [Int]
    let operation: Operation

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
        operation = try Self.decodeFragment(fragment)
        let count: Int
        switch operation {
        case .constant, .read: count = 0
        case .interpolate: count = 4
        case .sample: count = 2
        }
        (lanes, varyings) = try Self.exports(vertex, attributes: count)
    }

    private static func exports(_ code: Data, attributes: Int) throws -> ([Int], [Int]) {
        let wait = attributes > 0 ? 16 : 8
        let slots = 4 + attributes
        guard code.count == wait + 2 + 4 * slots + 2,
              let pos = VPhoneAGXTransfer(code.u64(0)), !pos.store, pos.base == 0,
              pos.index == 5, pos.lanes == 4, code.u16(wait) == 0x38,
              code.u16(code.count - 2) == 0x88 else {
            throw VPhoneT8110Error("Unsupported G14P vertex fetch")
        }
        var attrStart = 0
        if attributes > 0 {
            guard let load = VPhoneAGXTransfer(code.u64(8)), !load.store, load.base == 4,
                  load.index == 5, load.lanes == attributes,
                  !(pos.register ..< pos.register + 4).contains(5),
                  !(pos.register ..< pos.register + 4).overlaps(load.register ..< load.register + attributes)
            else { throw VPhoneT8110Error("Invalid secondary G14P vertex fetch") }
            attrStart = load.register
        }
        var lanes = [Int](repeating: -1, count: slots)
        for i in 0 ..< slots {
            let op = code.u32(wait + 2 + 4 * i)
            let index = Int((op >> 16) & 63)
            let source = Int((op >> 10) & 63) - (index < 4 ? pos.register : attrStart)
            // st_var / st_var_final with a low register and immediate UVS index.
            guard op & 0x3FF == (i == slots - 1 ? 0x91 : 0x11), op >> 22 == 0x202,
                  index < slots, lanes[index] == -1, source >= 0, source < (index < 4 ? 4 : attributes)
            else { throw VPhoneT8110Error("Invalid G14P vertex export") }
            lanes[index] = source
        }
        return (Array(lanes.prefix(4)), Array(lanes.dropFirst(4)))
    }

    private static func decodeFragment(_ code: Data) throws -> Operation {
        let op: Operation
        let tileFlags: UInt64
        // Coefficients cf0...cf3, center interpolation, no perspective division.
        // The long ITER form ends helper execution for the color pipeline.
        switch code.count {
        case 44:
            op = .constant(try constant(code))
            guard code.u32(26) == 0x00C2_0048 else { throw VPhoneT8110Error("Missing constant pixel wait") }
            tileFlags = 0x0380FC
        case 26:
            guard code.u16(0) == 0x8121, code.u16(2) == 0, code.u32(4) == 0x0010_4000,
                  code.u32(8) == 0x00C2_0048 else { throw VPhoneT8110Error("Invalid four-channel ITER") }
            op = .interpolate
            tileFlags = 0x0300FC
        case 36:
            if code.u16(0) == 0x0172 {
                // get_sr pixel coordinates in r0:r1, texture_load level zero.
                guard code.u16(2) == 0x4410, code.u32(4) == 0x0411_0572, code.u32(8) == 0x00C2_0048,
                      code.u32(12) == 0x0040_0171, code.u32(16) == 0x002F_6200 else {
                    throw VPhoneT8110Error("Unsupported texel fetch")
                }
                op = .read
                tileFlags = 0x0380FC
            } else {
                // wait_pix, ITER.xy, texture_sample at t0/s0, no offsets.
                guard code.u32(0) == 0x00C2_0048, code.u32(4) == 0x8040_0121,
                      code.u32(8) == 0x0040_8131, code.u32(12) == 0x000F_6200,
                      code.u32(16) == 0x20 else { throw VPhoneT8110Error("Unsupported texture sample") }
                op = .sample
                tileFlags = 0x0300FC
            }
            guard code.u16(20) == 0x38 else { throw VPhoneT8110Error("Missing texture wait") }
        default: throw VPhoneT8110Error("Unsupported G14P fragment length")
        }
        let end = code.count
        let tile = code.u64(end - 10)
        guard code.u32(end - 14) == 0xC48, tile & 0xFFFF == 0x109, (tile >> 16) & 255 == 0,
              (tile >> 24) & 15 == 4, (tile >> 28) & 255 == 0, (tile >> 36) & 15 == 15,
              tile >> 40 == tileFlags, code.u16(end - 2) == 0x88 else {
            throw VPhoneT8110Error("Unsupported pixel dependency, st_tile or stop")
        }
        return op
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
        return color
    }
}

extension Data {
    func u16(_ offset: Int) -> UInt16 {
        withUnsafeBytes { UInt16(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: UInt16.self)) }
    }
}
