import Foundation

/// Incremental reads follow USC's start pointer. Never scan for an 0x88
/// byte: the same value can occur in an operand. Each read is bounded by
/// the active instruction or a fixed group of required instructions.
struct VPhoneAGXFragment {
    let code: Data
    let operation: VPhoneAGXRenderProgram.Operation
    let color: VPhoneAGXColorProgram?

    init(fetch: (Int, Int) throws -> Data) throws {
        var data = Data()
        func take(_ count: Int) throws {
            guard count > 0, count <= 192 - data.count else { throw VPhoneT8110Error("Fragment size limit") }
            let bytes = try fetch(data.count, count)
            guard bytes.count == count else { throw VPhoneT8110Error("Short G14P fragment read") }
            data.append(bytes)
        }

        try take(2)
        let op: VPhoneAGXRenderProgram.Operation
        var firstLane = 0
        switch data.u16(0) {
        case 0x8121:
            // ITER.xyzw at center with no perspective division.
            try take(6)
            guard data.u16(2) == 0, data.u32(4) == 0x0010_4000 else { throw VPhoneT8110Error("Invalid four-channel ITER") }
            op = .interpolate
        case 0x0172:
            // get_sr for pixel coordinates followed by texture_load at level zero.
            try take(20)
            guard data.u16(2) == 0x4410, data.u32(4) == 0x0411_0572, data.u32(8) == 0x00C2_0048,
                  data.u32(12) == 0x0040_0171, data.u32(16) == 0x002F_6200, data.u16(20) == 0x38 else {
                throw VPhoneT8110Error("Unsupported texel fetch")
            }
            op = .read
        case 0x0048:
            // wait_pix, ITER.xy, texture_sample at t0/s0 and wait group zero.
            try take(20)
            guard data.u16(2) == 0xC2, data.u32(4) == 0x8040_0121,
                  data.u32(8) & 0xFFFF_83FF == 0x0040_8131, data.u32(12) == 0x000F_6200,
                  data.u32(16) == 0x20, data.u16(20) == 0x38 else { throw VPhoneT8110Error("Unsupported texture sample") }
            firstLane = Int((data.u16(8) >> 10) & 31)
            op = .sample
        case let prefix where prefix & 0x83FF == 0x8162:
            try take(24)
            op = .constant(try Self.constant(data))
        default: throw VPhoneT8110Error("Unsupported G14P fragment input")
        }

        var alu = VPhoneAGXALU()
        var count = 0
        while true {
            let offset = data.count
            try take(2)
            let prefix = data.u16(offset)
            if prefix == 0x0048 || prefix == 0x0C48 { break }
            // Bit seven is set on the capped multiplies emitted for
            // vphone_cap. Other high-bit fragment forms are unverified.
            guard op == .sample || op == .interpolate, count < 16,
                  prefix & 0x80 == 0 || prefix & 0xFF == 0xDA,
                  let size = VPhoneAGXALU.size(prefix) else {
                throw VPhoneT8110Error("Unsupported G14P fragment instruction")
            }
            if count == 0 {
                for lane in 0 ..< 4 { try alu.input(lane, at: firstLane + lane) }
            }
            try take(size - 2)
            alu.offset = offset
            alu.word = 0
            for i in 0 ..< size { alu.word |= UInt64(data[offset + i]) << (8 * i) }
            _ = try alu.execute()
            count += 1
        }
        guard count > 0 || firstLane == 0 else { throw VPhoneT8110Error("Uninitialized tile color") }
        if op != .sample && op != .read {
            try take(2)
            guard data.u32(data.count - 4) == 0x00C2_0048 else { throw VPhoneT8110Error("Missing pixel wait") }
            try take(2)
        }
        try take(12)
        let end = data.count
        let tile = data.u64(end - 10)
        let flags = tile >> 40
        let supported: Bool
        switch op {
        case .constant, .read: supported = flags == 0x0380FC
        case .interpolate, .sample: supported = flags == 0x0300FC || (count > 0 && flags == 0x0380FC)
        }
        guard data.u32(end - 14) == 0xC48, tile & 0xFFFF == 0x109, (tile >> 16) & 255 == 0,
              (tile >> 24) & 15 == 4, (tile >> 28) & 255 == 0, (tile >> 36) & 15 == 15,
              supported, data.u16(end - 2) == 0x88 else {
            throw VPhoneT8110Error("Unsupported pixel dependency, st_tile or stop")
        }
        operation = op
        code = data
        color = count > 0 ? try VPhoneAGXColorProgram(alu) : nil
    }

    private static func constant(_ code: Data) throws -> SIMD4<Float> {
        guard code.count == 26 else { throw VPhoneT8110Error("Unsupported G14P fragment length") }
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
