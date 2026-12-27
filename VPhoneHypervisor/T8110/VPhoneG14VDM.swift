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

    // At most one full PPP update and vertex state per draw, then a padded terminator.
    // Seek only the next record header so a short stream can end at a page boundary.
    private static let drawLimit = 8
    private static let byteLimit = drawLimit * (8 + 20 + 24) + 32
    private static func acceptsLength(_ count: Int) -> Bool {
        (68 ... byteLimit).contains(count) && count.isMultiple(of: 4)
    }
    var validLength: Bool {
        Self.acceptsLength(length)
    }

    struct State: Equatable {
        let offset: Int
        let restart: Bool
        var shader: Int { offset + (restart ? 8 : 4) }
        var end: Int { shader + 12 }

        init(offset: Int, header: UInt32) throws {
            guard header & ~1 == 0x4000_000E else { throw VPhoneT8110Error("Expected full VDM vertex state") }
            self.offset = offset
            restart = header & 1 != 0
        }
    }

    struct Draw {
        let ppp: Int
        let state: State
        let offset: Int
        let header: UInt32
        let primitive: VPhoneAGXMesh.Primitive
        let indexed: Bool
        var indirect: Bool { header & (1 << 26) != 0 }
        var restarts: Bool { header & (1 << 16) != 0 }
        var end: Int { offset + (indexed ? 24 : 16) - (indirect ? 4 : 0) }

        struct Arguments {
            let count: Int
            let first: Int
            let baseVertex: Int
        }

        func arguments(_ command: Data, read: (UInt64, Int, UInt64) throws -> Data) throws -> Arguments {
            let start = offset + (indexed ? 8 : 4)
            let data: Data
            if indirect {
                // The VDM record holds high then low address words instead
                // of count, instances and start. The argument buffer uses
                // the Metal draw or indexed draw layout in the same UAT.
                let address = UInt64(command.u32(start)) << 32 | UInt64(command.u32(start + 4))
                guard address != 0 else { throw VPhoneT8110Error("Missing indirect draw buffer") }
                let size = indexed ? 20 : 16
                data = try read(address, size, 4)
                guard data.u32(size - 4) == 0 else { throw VPhoneT8110Error("Unsupported base instance") }
            } else {
                data = command.dropFirst(start).prefix(12)
            }
            guard data.u32(4) == 1 else { throw VPhoneT8110Error("Unsupported draw instance count") }
            let first = indexed && !indirect ? 0 : Int(data.u32(8))
            let base = indexed ? Int(Int32(bitPattern: data.u32(indirect ? 12 : 8))) : 0
            return Arguments(count: Int(data.u32(0)), first: first, baseVertex: base)
        }
    }

    static func scan(_ word: (Int) throws -> UInt32) throws -> (length: Int, draws: [Draw]) {
        var ppp = 0
        var state = try State(offset: 8, header: word(8))
        var offset = state.end
        var draws = [Draw]()
        while true {
            let header = try word(offset)
            if header == 6 << 29 {
                guard draws.last?.state == state else { throw VPhoneT8110Error("Missing draw after vertex state") }
                return (offset + 32, draws)
            }
            guard draws.count < drawLimit else { throw VPhoneT8110Error("Too many VDM draws") }
            let update = header >> 8 == 12 || header >> 8 == 14
            if update || header >> 29 == 2 {
                guard draws.last?.state == state else { throw VPhoneT8110Error("Unexpected VDM vertex state") }
                if update {
                    ppp = offset
                    state = try State(offset: offset + 8, header: word(offset + 8))
                } else {
                    state = try State(offset: offset, header: header)
                }
                offset = state.end
                continue
            }
            guard let primitive = VPhoneAGXMesh.Primitive(rawValue: header >> 8 & 0xFF) else {
                throw VPhoneT8110Error("Unsupported VDM primitive")
            }
            let flags: UInt32 = header & (1 << 26) == 0 ? 0x61C0_0000 : 0x6400_0000
            let indexed = header & 0xFFFF_00FF != flags
            let draw = Draw(ppp: ppp, state: state, offset: offset, header: header, primitive: primitive, indexed: indexed)
            guard !indexed || (header & 0xFFF0_0000 == flags | 0x0030_0000 && (header >> 17) & 7 <= 2),
                  !draw.restarts || (state.restart && primitive == .triangleStrip) else {
                throw VPhoneT8110Error("Unsupported VDM draw mode")
            }
            draws.append(draw)
            offset = draw.end
        }
    }

    // Follow Mesa Asahi VDM_STREAM_LINK at record boundaries. Logical trace
    // offsets exclude both links and the return-only VDM_BARRIER. Keep all
    // control words in the same UAT reader's validation set as the draws.
    static func command(at root: UInt64, length expected: Int? = nil, read: VPhoneG14Queue.Reader) throws -> Data {
        let limit: UInt64 = 1 << 40
        guard root < limit, root.isMultiple(of: 8), expected.map(acceptsLength) ?? true else {
            throw VPhoneT8110Error("Invalid VDM stream extent")
        }
        var start = root, cursor = root
        var prior = [Range<UInt64>]()
        var links = 0
        var caller: (address: UInt64, offset: Int)?
        var bytes = Data(capacity: expected ?? byteLimit)
        func take(_ size: Int) throws -> Data {
            guard size > 0, UInt64(size) <= limit - cursor else { throw VPhoneT8110Error("VDM address overflow") }
            let end = cursor + UInt64(size)
            guard !prior.contains(where: { $0.overlaps(cursor ..< end) }) else {
                throw VPhoneT8110Error("Overlapping VDM stream fragments")
            }
            let data = try read(cursor, size)
            guard data.count == size else { throw VPhoneT8110Error("Short VDM stream read") }
            cursor = end
            return data
        }
        func header(_ offset: Int) throws -> UInt32 {
            guard offset >= bytes.count, offset <= (expected ?? byteLimit) - 32 else {
                throw VPhoneT8110Error("Truncated VDM record")
            }
            if offset > bytes.count { bytes.append(try take(offset - bytes.count)) }
            while true {
                let data = try take(4)
                let word = data.u32(0)
                let target: UInt64
                switch word >> 29 {
                case 4:
                    guard word & 0x0FFF_FF00 == 0, links < 8 else {
                        throw VPhoneT8110Error("Unsupported or excessive VDM links")
                    }
                    links += 1
                    let low = try take(4).u32(0)
                    target = UInt64(word & 0xFF) << 32 | UInt64(low)
                    guard target != 0, target.isMultiple(of: 8) else { throw VPhoneT8110Error("Invalid VDM link target") }
                    if word & (1 << 28) != 0 {
                        guard caller == nil else { throw VPhoneT8110Error("Nested VDM call") }
                        caller = (cursor, bytes.count)
                    }
                case 1:
                    guard word == (1 << 29 | 1 << 27), let saved = caller, bytes.count > saved.offset else {
                        throw VPhoneT8110Error("Unsupported VDM barrier or unmatched return")
                    }
                    target = saved.address
                    caller = nil
                default:
                    guard word >> 29 != 6 || caller == nil else {
                        throw VPhoneT8110Error("VDM substream terminated before return")
                    }
                    bytes.append(data)
                    return word
                }
                prior.append(start ..< cursor)
                start = target
                cursor = target
            }
        }
        _ = try header(0)
        let count = try scan(header).length
        guard expected == nil || count == expected else { throw VPhoneT8110Error("Unexpected VDM length") }
        bytes.append(try take(count - bytes.count))
        return bytes
    }

    func records(in command: Data) throws -> [Draw] {
        guard validLength, command.count == length else { throw VPhoneT8110Error("Invalid VDM length") }
        let stream = try Self.scan { offset in
            guard offset <= length - 32 else { throw VPhoneT8110Error("Truncated VDM stream") }
            return command.u32(offset)
        }
        guard stream.length == length, command.suffix(28).allSatisfy({ $0 == 0 }) else {
            throw VPhoneT8110Error("Invalid VDM extent or termination")
        }
        var outputs: UInt32?
        for draw in stream.draws where draw.offset == draw.state.end {
            let shader = draw.state.shader
            if draw.state.offset == draw.ppp + 8 { outputs = command.u32(shader + 8) }
            guard command.u32(shader) == 2, command.u32(shader + 4) & 63 == 0,
                  command.u32(shader + 8) == outputs else {
                throw VPhoneT8110Error("Unsupported VDM vertex state or output change")
            }
        }
        return stream.draws
    }

    private func indexRuns(_ command: Data, draw: Draw, arguments: Draw.Arguments,
                           read: (UInt64, Int, UInt64) throws -> Data) throws -> [[Int]] {
        let buffer = UInt64(draw.header & 255) << 32 | UInt64(command.u32(draw.offset + 4))
        let width = 1 << Int(draw.header >> 17 & 7)
        let count = arguments.count
        let extent = UInt64(command.u32(draw.end - 4)) * 4
        guard buffer != 0, extent <= VPhoneDeviceRAM.transferLimit, extent <= (1 << 40) - buffer,
              arguments.first + count <= Int(extent) / width else {
            throw VPhoneT8110Error("Invalid VDM index buffer extent")
        }
        let marker = draw.restarts ? Int(command.u32(draw.state.offset + 4)) : nil
        if let marker, marker >= 1 << (8 * width) { throw VPhoneT8110Error("Restart index exceeds index width") }
        let bytes = try read(buffer + UInt64(arguments.first * width), count * width, UInt64(width))
        var runs = [[Int]](), slots = [Int]()
        for i in 0 ..< count {
            let raw: Int
            switch width {
            case 1: raw = Int(bytes[bytes.startIndex + i])
            case 2: raw = Int(bytes.u16(2 * i))
            default: raw = Int(bytes.u32(4 * i))
            }
            if raw == marker {
                if slots.count >= 3 { runs.append(slots) }
                slots.removeAll(keepingCapacity: true)
                continue
            }
            let adjusted = raw + arguments.baseVertex
            guard (0 ..< 192).contains(adjusted) else { throw VPhoneT8110Error("Index outside supported vertex range") }
            slots.append(adjusted)
        }
        if slots.count >= 3 { runs.append(slots) }
        guard !runs.isEmpty else { throw VPhoneT8110Error("No complete primitive in indexed draw") }
        return runs
    }

    private struct Group {
        let state: State
        let runs: [Range<Int>]
    }

    private func draw(_ command: Data, draws: [Draw], triangleBudget: inout Int,
                      read: (UInt64, Int, UInt64) throws -> Data) throws
        -> (groups: [Group], indices: [UInt16]?, primitive: VPhoneAGXMesh.Primitive) {
        var groups = [Group](), indices = [UInt16]()
        let expand = draws.count > 1 || draws[0].restarts
        var vertexCount = 0
        var slots = [Int]()
        for (i, draw) in draws.enumerated() {
            let arguments = try draw.arguments(command, read: read)
            let count = arguments.count
            guard let triangles = draw.primitive.triangleCount(count) else {
                throw VPhoneT8110Error("Invalid triangle count")
            }
            let segments: [[Int]]
            if draw.indexed {
                segments = try indexRuns(command, draw: draw, arguments: arguments, read: read)
            } else {
                let first = arguments.first
                guard first <= 192 - count else { throw VPhoneT8110Error("Draw outside supported vertex range") }
                let range = first ..< first + count
                if !expand {
                    guard triangles <= triangleBudget else { throw VPhoneT8110Error("VDM batch exceeds triangle capacity") }
                    triangleBudget -= triangles
                    return ([Group(state: draw.state, runs: [range])], nil, draw.primitive)
                }
                segments = [Array(range)]
            }
            for elements in segments {
                guard let triangles = draw.primitive.triangleCount(elements.count), triangles <= triangleBudget else {
                    throw VPhoneT8110Error("VDM batch exceeds triangle capacity")
                }
                triangleBudget -= triangles
                if !expand { slots = elements; continue }
                // Each new strip starts with even winding, including after a
                // restart marker in the middle of one indexed draw.
                for triangle in 0 ..< triangles {
                    let (a, b, c) = draw.primitive.corners(triangle)
                    slots += [elements[a], elements[b], elements[c]]
                }
            }
            if i + 1 < draws.count, draws[i + 1].state == draw.state { continue }
            // A slot is shared only until the next vertex binding. Pack
            // each group independently without fetching unmapped gaps.
            var runs = [Range<Int>]()
            var remap = [UInt16](repeating: 0, count: 192)
            for slot in Set(slots).sorted() {
                remap[slot] = UInt16(vertexCount)
                vertexCount += 1
                if let previous = runs.last, previous.upperBound == slot {
                    runs[runs.count - 1] = previous.lowerBound ..< slot + 1
                } else {
                    runs.append(slot ..< slot + 1)
                }
            }
            groups.append(Group(state: draw.state, runs: runs))
            indices += slots.map { remap[$0] }
            slots.removeAll(keepingCapacity: true)
        }
        return (groups, indices, expand ? .triangles : draws[0].primitive)
    }

    func decode(target: VPhoneFrameSurface, resource: VPhoneG14Queue.Reader? = nil,
                read: VPhoneG14Queue.Reader) throws -> VPhoneAGXRenderPass {
        _ = try target.byteCount()
        guard target.isBGRA, address.isMultiple(of: 8), validLength,
              address < 1 << 40,
              shaderBase.isMultiple(of: 1 << 32), shaderBase < 1 << 40 else {
            throw VPhoneT8110Error("Invalid VDM geometry or shader heap")
        }
        let command = try Self.command(at: address, length: length, read: read)
        let draws = try records(in: command)
        // Only an uninterrupted single strip can use 192 indices directly.
        var budget = draws.count == 1 && !draws[0].restarts ? 192 - 2 : 192 / 3
        var meshes = [VPhoneAGXMesh]()
        var remaining = draws[...]
        while let first = remaining.first {
            let group = remaining.prefix { $0.ppp == first.ppp }
            meshes.append(try decodeMesh(target: target, command: command, draws: Array(group),
                                         triangleBudget: &budget, resource: resource, read: read))
            remaining = remaining.dropFirst(group.count)
        }
        return try VPhoneAGXRenderPass(meshes)
    }

    private func decodeMesh(target: VPhoneFrameSurface, command: Data, draws: [Draw], triangleBudget: inout Int,
                            resource: VPhoneG14Queue.Reader?, read: VPhoneG14Queue.Reader) throws -> VPhoneAGXMesh {
        func fetch(_ va: UInt64, _ count: Int, alignment: UInt64 = 4) throws -> Data {
            guard va.isMultiple(of: alignment), va < 1 << 40, count > 0, UInt64(count) <= (1 << 40) - va else {
                throw VPhoneT8110Error("Invalid G14 geometry reference")
            }
            let data = try read(va, count)
            guard data.count == count else { throw VPhoneT8110Error("Short geometry read") }
            return data
        }
        let (groups, indices, primitive) = try draw(command, draws: draws, triangleBudget: &triangleBudget, read: fetch)
        let ppp = draws[0].ppp
        let header = command.u32(ppp)
        let channels: Int
        switch command.u32(draws[0].state.shader + 8) {
        case 0x0404: channels = 0
        case 0x0606: channels = 2
        case 0x0808: channels = 4
        default: throw VPhoneT8110Error("Unsupported vertex output count")
        }
        let varying = channels != 0
        let ppBytes = varying ? 56 : 48
        guard header >> 8 == ppBytes / 4 else { throw VPhoneT8110Error("Unsupported VDM PPP size") }
        let pp = try fetch(UInt64(header & 255) << 32 | UInt64(command.u32(ppp + 4)), ppBytes)
        let flags: UInt32 = (1 << 23 | 1 << 11) | (varying ? 1 << 17 | 1 << 18 : 0)
        let fsWord = ppBytes - 16
        guard pp.u32(0) == flags, pp.u32(4) == 0, pp.u32(fsWord + 4) & 63 == 0, pp.u32(fsWord + 12) == 0 else {
            throw VPhoneT8110Error("Unsupported PPP fields")
        }
        // PPP stores the center and signed half extents. Keep differences
        // in Double so that subtracting a rounded Float cannot hide a
        // fractional origin on the supported integral grid.
        func field(_ offset: Int) -> Double { Double(Float(bitPattern: pp.u32(offset))) }
        let sx = field(12), sy = field(20)
        guard field(24) == 0, field(28) == 1, sx > 0, sy < 0,
              let width = Int(exactly: 2 * sx), let height = Int(exactly: -2 * sy),
              let x = Int(exactly: field(8) - sx), let y = Int(exactly: field(16) + sy) else {
            throw VPhoneT8110Error("Unsupported PPP viewport transform")
        }
        let viewport = VPhoneAGXMesh.Viewport(x: x, y: y, width: width, height: height)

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
        var vertexEntry: UInt32?
        var tables = [Data]()
        for group in groups {
            let vs = try fetch(shaderBase + UInt64(command.u32(group.state.shader + 4)), 24)
            let uniform = vs.u64(0)
            guard uniform & 0x3FF_FFFF == (varying ? 0x80_001D : 0x40_001D),
                  vs.u32(8) == 0x904D, vs.u16(12) == 0x0C0D,
                  vs.u32(18) == 0x0100_028D, vs.u16(22) == 0x88,
                  vertexEntry == nil || vertexEntry == vs.u32(14) else {
                throw VPhoneT8110Error("Unsupported vertex USC configuration or program change")
            }
            vertexEntry = vs.u32(14)
            tables.append(try fetch((uniform >> 26) << 2, varying ? 16 : 8))
        }
        guard let vertexEntry else { throw VPhoneT8110Error("Missing vertex program") }
        let prefix = hasSampler ? 16 : (hasTexture ? 8 : 0)
        let fs = try fetch(shaderBase + UInt64(pp.u32(fsWord + 4)), prefix + 20)
        guard fs.u32(prefix) == 0x0010_BC4D, fs.u16(prefix + 4) == 0x080D, fs.u32(prefix + 10) == 0x0100_228D,
              fs.u32(prefix + 14) == 0x0002_F358, fs.u16(prefix + 18) == 0x88 else {
            throw VPhoneT8110Error("Unsupported render USC configuration")
        }
        let vertex = try fetch(shaderBase + UInt64(vertexEntry), varying ? 36 + 4 * channels : 28)
        let entry = UInt64(fs.u32(prefix + 6))
        guard entry.isMultiple(of: 4) else { throw VPhoneT8110Error("Unaligned fragment entry") }
        let program = try VPhoneAGXRenderProgram(vertex: vertex) { offset, size in
            guard entry + UInt64(offset + size) <= 1 << 32 else { throw VPhoneT8110Error("Fragment crosses shader heap") }
            return try fetch(shaderBase + entry + UInt64(offset), size, alignment: 2)
        }
        func vertices<T: SIMD>(_ pointer: Int, _ type: T.Type) throws -> [T] where T.Scalar == Float {
            let stride = MemoryLayout<T>.stride
            var values = [T]()
            for (group, pointers) in zip(groups, tables) {
                let buffer = pointers.u64(pointer)
                guard buffer < 1 << 40, buffer.isMultiple(of: UInt64(stride)) else {
                    throw VPhoneT8110Error("Invalid vertex input address")
                }
                for run in group.runs {
                    let start = buffer + UInt64(run.lowerBound * stride)
                    let data = try fetch(start, run.count * stride)
                    data.withUnsafeBytes { raw in
                        for i in 0 ..< run.count {
                            values.append(raw.loadUnaligned(fromByteOffset: stride * i, as: T.self))
                        }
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
                let sampler = try VPhoneG14Texture.sampler(fetch(state, 8).u64(0))
                input = .sample(try vertices(8, SIMD2<Float>.self), image, sampler)
            } else { input = .read(image) }
        } else if varying { input = .colors(try vertices(8, SIMD4<Float>.self)) }
        else { input = .none }
        return try VPhoneAGXMesh(program: program, vertices: positions, target: target, input: input,
                                 indices: indices, primitive: primitive, viewport: viewport)
    }
}
