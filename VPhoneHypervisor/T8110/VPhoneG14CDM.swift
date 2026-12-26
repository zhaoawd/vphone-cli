import Foundation

/// Direct, one-dimensional CDM launches using the public Mesa Asahi
/// definitions. The caller specifies the layout and shader heap explicitly.
/// The work queue, firmware context and notification protocol are separate.
struct VPhoneG14CDM: Codable {
    enum Layout: String, Codable {
        case g14 = "mesa-g14"
        case g14x = "mesa-g14x"
    }

    struct Launch: Encodable {
        let pipeline: UInt64
        let localSize: Int
        let dispatch: VPhoneAGXDispatch
    }

    var layout: Layout
    var address: UInt64
    var length: Int
    var shaderBase: UInt64

    func decode(_ read: VPhoneG14Queue.Reader) throws -> [Launch] {
        let limit: UInt64 = 1 << 40
        func fetch(_ va: UInt64, _ count: Int) throws -> Data {
            guard va < limit, count > 0, UInt64(count) <= limit - va else {
                throw VPhoneT8110Error("Invalid CDM reference")
            }
            let data = try read(va, count)
            guard data.count == count else { throw VPhoneT8110Error("Short CDM reference") }
            return data
        }
        guard shaderBase < limit, shaderBase.isMultiple(of: 1 << 32), address.isMultiple(of: 4),
              (8 ... 4096).contains(length), length.isMultiple(of: 4) else {
            throw VPhoneT8110Error("Invalid CDM capture geometry")
        }
        let data = try fetch(address, length)
        var launches: [Launch] = []
        var cursor = 0
        while length - cursor >= 8 {
            let first = data.u32(cursor)
            if first == 2 << 29 {
                guard length == cursor + 8, data.u32(cursor + 4) == 0, !launches.isEmpty else {
                    throw VPhoneT8110Error("Invalid CDM stream termination")
                }
                return launches
            }
            // Direct. One block of 64 uniform halfwords. No sampler, texture or preshader.
            let size = layout == .g14x ? 40 : 32
            guard launches.count < 32, length - cursor >= size, first == 2,
                  data.u32(cursor + 4) & 63 == 0 else {
                throw VPhoneT8110Error("Unsupported CDM block at +\(cursor)")
            }
            if layout == .g14x, data.u64(cursor + 8) != 1 << 62 {
                throw VPhoneT8110Error("Invalid G14X launch extension")
            }
            let pipeline = shaderBase + UInt64(data.u32(cursor + 4))
            let dimensions = cursor + size - 24
            let threads = Int(data.u32(dimensions)), local = Int(data.u32(dimensions + 12))
            guard (1 ... (1 << 20)).contains(threads), (1 ... 1024).contains(local),
                  [4, 8, 16, 20].allSatisfy({ data.u32(dimensions + $0) == 1 }) else {
                throw VPhoneT8110Error("Unsupported CDM grid")
            }
            let dispatch = try decodeUSC(pipeline, threads: threads, fetch: fetch)
            launches.append(Launch(pipeline: pipeline, localSize: local, dispatch: dispatch))
            cursor += size
        }
        throw VPhoneT8110Error("Missing CDM stream termination")
    }

    private func decodeUSC(_ pipeline: UInt64, threads: Int, fetch: VPhoneG14Queue.Reader) throws -> VPhoneAGXDispatch {
        // One uniform record at u0. Bindings contain either one output
        // pointer or input and output pointers. Additional records are
        // unsupported rather than being skipped to find a familiar tag.
        let bytes = try fetch(pipeline, 24)
        let uniform = bytes.u64(0)
        let halfwords = Int((uniform >> 20) & 63)
        let buffer = (uniform >> 26) << 2
        let registers = bytes.u32(18)
        guard uniform & 0xF_FFFF == 0x1D, halfwords == 4 || halfwords == 8,
              bytes.u32(8) == 0x904D, bytes.u32(12) & 0xFFFF == 0x0C0D,
              registers & 0xFFFF_E0FF == 0x0100_008D, registers & 0x1F00 != 0,
              bytes.u32(20) >> 16 == 0x88 else {
            throw VPhoneT8110Error("Unsupported USC layout at 0x\(String(pipeline, radix: 16))")
        }
        let code = shaderBase + UInt64(bytes.u32(14))
        guard code.isMultiple(of: 2) else { throw VPhoneT8110Error("Unaligned USC program") }
        let program = try VPhoneAGXComputeProgram { offset, count in
            try fetch(code + UInt64(offset), count)
        }
        let input = program.inputWidth != 0
        guard halfwords == (input ? 8 : 4) else { throw VPhoneT8110Error("USC uniform binding mismatch") }
        let fields = try fetch(buffer, halfwords * 2)
        return VPhoneAGXDispatch(programAddress: code, byteCount: program.byteCount,
                                 inputAddress: input ? fields.u64(0) : nil, outputAddress: fields.u64(input ? 8 : 0),
                                 threads: threads)
    }
}
