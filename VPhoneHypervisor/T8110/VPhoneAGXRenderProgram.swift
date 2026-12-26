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
    let color: VPhoneAGXColorProgram?

    init(_ archive: VPhoneMetalArchive) throws {
        let entries = archive.programs.filter { $0.subtype == 0x172 }
        guard entries.count == 2, let vs = entries.first(where: { $0.stage == "vertex" }),
              let fs = entries.first(where: { $0.stage == "fragment" })
        else { throw VPhoneT8110Error("Expected a single G14P render pipeline") }
        try self.init(vertex: vs.code, fragment: fs.code)
    }

    init(vertex: Data, fragment: Data) throws {
        try self.init(vertex: vertex) { start, count in
            fragment.dropFirst(start).prefix(count)
        }
        guard self.fragment.count == fragment.count else { throw VPhoneT8110Error("Trailing fragment data") }
    }

    init(vertex: Data, fetchFragment: (Int, Int) throws -> Data) throws {
        self.vertex = vertex
        let decoded = try VPhoneAGXFragment(fetch: fetchFragment)
        fragment = decoded.code
        operation = decoded.operation
        color = decoded.color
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
}

extension Data {
    func u16(_ offset: Int) -> UInt16 {
        withUnsafeBytes { UInt16(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: UInt16.self)) }
    }
}
