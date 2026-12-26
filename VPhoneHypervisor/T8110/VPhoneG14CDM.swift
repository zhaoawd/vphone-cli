import Foundation

/// One-dimensional CDM launches using the public Mesa Asahi
/// definitions. The caller specifies the layout and shader heap explicitly.
/// The work queue, firmware context and notification protocol are separate.
struct VPhoneG14CDM: Codable {
    enum Layout: String, Codable {
        case g14 = "mesa-g14"
        case g14x = "mesa-g14x"
    }

    enum Mode: UInt32, Encodable {
        case direct, indirectGlobal, indirectLocal

        var sizeBytes: Int {
            switch self {
            case .direct: 24
            case .indirectGlobal: 20
            case .indirectLocal: 8
            }
        }
    }

    struct Launch: Encodable {
        let address: UInt64
        let callSite: UInt64?
        var barrierAfter = false
        let pipeline: UInt64
        let mode: Mode
        let indirectAddress: UInt64?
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
        // The queue extent describes only the root. Calls may fetch
        // disjoint UAT records, but never beyond the aggregate budget.
        let root = try fetch(address, length)
        let extent = address ..< address + UInt64(length)
        var cursor = address
        var remaining = 4096
        var call: (site: UInt64, target: UInt64, launch: Int)?
        var bodies = [Range<UInt64>]()
        func take(_ count: Int) throws -> Data {
            guard count > 0, count <= remaining, cursor < limit, UInt64(count) <= limit - cursor else {
                throw VPhoneT8110Error("CDM stream outside capture budget")
            }
            let range = cursor ..< cursor + UInt64(count)
            let result: Data
            if let call {
                guard !extent.overlaps(range),
                      !bodies.contains(where: { $0.lowerBound != call.target && $0.overlaps(range) }) else {
                    throw VPhoneT8110Error("Overlapping CDM subroutine")
                }
                result = try fetch(cursor, count)
            } else {
                guard cursor >= address, range.upperBound <= extent.upperBound else {
                    throw VPhoneT8110Error("Truncated CDM root stream")
                }
                result = root.dropFirst(Int(cursor - address)).prefix(count)
            }
            cursor = range.upperBound
            remaining -= count
            return result
        }
        var launches: [Launch] = []
        while true {
            let pc = cursor
            let first = try take(4).u32(0)
            if first == 2 << 29 {
                guard call == nil, try take(4).u32(0) == 0, cursor == extent.upperBound, !launches.isEmpty else {
                    throw VPhoneT8110Error("Invalid CDM stream termination")
                }
                return launches
            }
            if first == 4 << 29 {
                guard let frame = call, launches.count > frame.launch, try take(4).u32(0) == 0 else {
                    throw VPhoneT8110Error("Invalid CDM return")
                }
                bodies.append(frame.target ..< cursor)
                cursor = frame.site + 8
                call = nil
                continue
            }
            if first & ~0xFF == (1 << 29 | 1 << 28) {
                let target = UInt64(first & 0xFF) << 32 | UInt64(try take(4).u32(0))
                guard call == nil, bodies.count < 8, target != 0, target.isMultiple(of: 4),
                      cursor + 8 <= extent.upperBound else { throw VPhoneT8110Error("Invalid CDM call") }
                call = (pc, target, launches.count)
                cursor = target
                continue
            }
            // Only the G14/G14X mask emitted by agx_cdm_barrier.
            // Dispatch execution and its UAT writeback are synchronous.
            if first == (3 << 29 | 0xF_FFFF) {
                guard launches.count > (call?.launch ?? 0), !launches[launches.count - 1].barrierAfter else {
                    throw VPhoneT8110Error("Unexpected CDM barrier")
                }
                launches[launches.count - 1].barrierAfter = true
                continue
            }
            // One block of 64 uniform halfwords. No sampler, texture or preshader.
            guard launches.count < 32, first & ~(3 << 27) == 2, let mode = Mode(rawValue: first >> 27) else {
                throw VPhoneT8110Error("Unsupported CDM block at 0x\(String(pc, radix: 16))")
            }
            let dimensions = layout == .g14x ? 12 : 4
            let data = try take(dimensions + mode.sizeBytes)
            guard data.u32(0) & 63 == 0 else { throw VPhoneT8110Error("Misaligned CDM pipeline") }
            if layout == .g14x, data.u64(4) != 1 << 62 {
                throw VPhoneT8110Error("Invalid G14X launch extension")
            }
            let pipeline = shaderBase + UInt64(data.u32(0))
            let grid: Data
            var indirect: UInt64?
            if mode == .direct {
                grid = data.dropFirst(dimensions).prefix(24)
            } else {
                let pointer = UInt64(data.u32(dimensions)) << 32 | UInt64(data.u32(dimensions + 4))
                guard pointer != 0, pointer.isMultiple(of: 4) else { throw VPhoneT8110Error("Invalid indirect CDM grid") }
                indirect = pointer
                // Indirect global keeps the local dimensions inline. Indirect
                // local fetches both triplets from the submitting UAT context.
                if mode == .indirectGlobal {
                    grid = try fetch(pointer, 12) + data.dropFirst(dimensions + 8).prefix(12)
                } else {
                    grid = try fetch(pointer, 24)
                }
            }
            let threads = Int(grid.u32(0)), local = Int(grid.u32(12))
            guard (1 ... (1 << 20)).contains(threads), (1 ... 1024).contains(local),
                  [4, 8, 16, 20].allSatisfy({ grid.u32($0) == 1 }) else {
                throw VPhoneT8110Error("Unsupported CDM grid")
            }
            let dispatch = try decodeUSC(pipeline, threads: threads, fetch: fetch)
            launches.append(Launch(address: pc, callSite: call?.site, pipeline: pipeline, mode: mode,
                                   indirectAddress: indirect, localSize: local, dispatch: dispatch))
        }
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
