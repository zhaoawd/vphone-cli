import Foundation

struct VPhoneFrameBuffer {
    let target: VPhoneFrameSurface
    let displayAddress: UInt64
}

extension VPhoneFrameTrace {
    // The diagnostic uses one 32 MiB UAT leaf and one disp0 leaf.
    // Use their free upper halves for a second shuffled render target.
    mutating func addBackBuffer() throws -> VPhoneFrameBuffer {
        let page = UInt64(VPhoneDeviceRAM.pageSize), delta: UInt64 = 16 << 20
        guard origin == .synthetic, ramSize == delta, ramBase == 0x8_0000_0000,
              context == 2, contexts == ramBase, target.address == 0x20_0000,
              displayAddress == 0x1_0000 || displayAddress == 0x9_0001_0000,
              let index = regions.firstIndex(where: { $0.address == contexts }),
              regions[index].data.count == 6 * page else {
            throw VPhoneT8110Error("Expected diagnostic page tables for double buffering")
        }
        var surface = target
        surface.address += delta
        let io = displayAddress + delta
        let first = Int(surface.address / page), leaf = Int(io / page & 2047)
        let count = (try surface.byteCount() + Int(page) - 1) / Int(page)
        guard first + ((count + 1) & ~1) <= 2048, leaf + count <= 2048 else {
            throw VPhoneT8110Error("Second frame exceeds the diagnostic page tables")
        }
        var tables = regions[index].data
        for number in 0 ..< count {
            let ua = 3 * Int(page) + (first + number) * 8, da = 5 * Int(page) + (leaf + number) * 8
            guard tables.u64(ua) == 0, tables.u64(da) == 0 else {
                throw VPhoneT8110Error("Second frame would replace an existing mapping")
            }
            let address = ramBase + surface.address + UInt64(number ^ 1) * page
            tables.putLE(address | 0x00E0_0000_0000_0403, at: ua)
            tables.putLE(address >> 4 | 0x000F_FF00_0000_0005, at: da)
        }
        regions[index] = .init(address: contexts, data: tables)
        ramSize += Int(delta)
        return VPhoneFrameBuffer(target: surface, displayAddress: io)
    }

    /// Original, deterministic calibration pattern. UAT and DART map
    /// neighboring scanout pages in swapped pairs to exercise both walks.
    static func diagnostic(_ board: VPhoneD16Board, shader: Data? = nil, useCDM: Bool = false,
                           timing: VPhoneDCPAFK.Timing? = nil, vertices: VPhoneG14VertexDispatch? = nil,
                           indirectCDM: Bool = false, chainedCDM: Bool = false) throws -> Self {
        guard !useCDM || shader != nil else { throw VPhoneT8110Error("CDM diagnostic needs a shader") }
        guard vertices == nil || useCDM else { throw VPhoneT8110Error("Generated positions require CDM") }
        guard useCDM || (!indirectCDM && !chainedCDM) else { throw VPhoneT8110Error("CDM options require a CDM stream") }
        let base: UInt64 = 0x8_0000_0000
        let page: UInt64 = 0x4000
        let display: UInt64
        var target: VPhoneFrameSurface
        if let timing {
            guard timing.valid == 1, timing.fpsRaw > 0 else { throw VPhoneT8110Error("Invalid boot display timing") }
            // Keep this synthetic IOVA outside the isolated DCP image
            // and its service buffers. Both mappers must admit the layer.
            display = 0x9_0001_0000
            let layer = try VPhoneDCPBootLayer(address: display, width: timing.width, height: timing.height,
                                               dcp: board.dartMappers["mapper-dcp"], display: board.dartMappers["mapper-disp0"])
            target = layer.surface
            target.address = 0x20_0000
        } else {
            display = 0x1_0000
            target = VPhoneFrameSurface(address: 0x20_0000, width: board.width, height: board.height,
                                        stride: (board.width * 4 + 63) & ~63)
        }
        let grid = VPhoneFrameSurface(address: 0x4000, width: 375, height: 812, stride: 1536)
        let disc = VPhoneFrameSurface(address: 0x18_0000, width: 128, height: 128, stride: 512)
        var tables = Data(count: Int(6 * page))
        func entry(_ table: Int, _ index: Int, _ value: UInt64) {
            let offset = table * Int(page) + 8 * index
            tables.withUnsafeMutableBytes { $0.storeBytes(of: value.littleEndian, toByteOffset: offset, as: UInt64.self) }
        }
        entry(0, 4, base + page | 1)
        entry(1, 0, base + page * 2 | 3)
        entry(2, 0, base + page * 3 | 3)
        entry(4, Int(display >> 25), ((base + page * 5) >> 4) | 1)
        let gpuFlags: UInt64 = 0x00E0_0000_0000_0403
        let dartFlags: UInt64 = 0x000F_FF00_0000_0005
        let count = (try target.byteCount() + Int(page) - 1) / Int(page)
        // Account for the partner of an odd final page before the
        // diagnostic compute data at +0xd00000.
        let leaf = Int(display / page & 2047)
        guard (count + 1) & ~1 <= Int((0xD0_0000 - target.address) / page), leaf + count <= 2048 else {
            throw VPhoneT8110Error("Frame exceeds diagnostic page tables or render storage")
        }
        for number in 0 ..< count {
            let physical = base + 0x20_0000 + UInt64(number ^ 1) * page
            entry(3, Int(target.address / page) + number, physical | gpuFlags)
            entry(5, leaf + number, (physical >> 4) | dartFlags)
        }
        var regions: [VPhoneCaptureRegion] = []
        for surface in [grid, disc] {
            let physical = base + surface.address + 6 * page
            let bytes = try surface.byteCount()
            for i in 0 ..< ((bytes + Int(page) - 1) / Int(page)) {
                entry(3, Int(surface.address / page) + i, (physical + UInt64(i) * page) | gpuFlags | 0x40)
            }
            let pixels = try pattern(surface, circular: surface.address == disc.address)
            regions.append(.init(address: physical, data: pixels))
        }
        var layers = [
            VPhoneRenderLayer(source: grid, x: 0, y: 0, width: target.width, height: target.height, opacity: 255, operation: .copy),
            VPhoneRenderLayer(source: disc, x: 114, y: 487, width: 896, height: 896, opacity: 255, operation: .copy),
            VPhoneRenderLayer(source: disc, x: -112, y: 1368, width: 704, height: 704, opacity: 201, operation: .swapRedBlue),
            VPhoneRenderLayer(source: disc, x: 676, y: 1670, width: 320, height: 320, opacity: 228, operation: .copy),
        ]
        var dispatches: [VPhoneAGXDispatch]?
        var commandStream: VPhoneG14CDM?
        if let shader {
            let program = try VPhoneAGXComputeProgram(code: shader)
            guard program.inputWidth == 4, program.outputWidth == 4 else {
                throw VPhoneT8110Error("The calibration image requires a float4 to float4 program")
            }
            let input: UInt64 = 0xD0_0000, output: UInt64 = 0xD4_0000, code: UInt64 = 0x1B_0000
            let intermediate: UInt64 = 0xE8_0000
            let side = 128
            var gradient = [Float]()
            for y in 0 ..< side {
                for x in 0 ..< side {
                    gradient += [Float(x) / 128, Float(y) / 128, Float(x ^ y) / 128, 1]
                }
            }
            let bytes = gradient.withUnsafeBytes { Data($0) }
            regions.append(.init(address: base + input, data: bytes))
            regions.append(.init(address: base + code, data: shader))
            entry(3, Int(code / page), (base + code) | gpuFlags | 0x40)
            for i in 0 ..< bytes.count / Int(page) {
                let offset = UInt64(i) * page
                entry(3, Int(input / page) + i, (base + input + offset) | gpuFlags | 0x40)
                entry(3, Int(output / page) + i, (base + output + offset) | gpuFlags)
                if chainedCDM { entry(3, Int(intermediate / page) + i, (base + intermediate + offset) | gpuFlags) }
            }
            layers[3].source = .init(address: output, width: side, height: side, stride: side * 16, format: .rgba32Float)
            if useCDM {
                let packet = code + page
                // Split a command or grid over two read-only UAT pages in
                // reverse physical order, separate from the USC.
                func splitControl(_ words: [UInt32], at va: UInt64, split: Int) -> UInt64 {
                    let pointer = va + page - UInt64(split)
                    let bytes = words.withUnsafeBytes { Data($0) }
                    entry(3, Int(va / page), (base + va + page) | gpuFlags | 0x40)
                    entry(3, Int(va / page) + 1, (base + va) | gpuFlags | 0x40)
                    regions.append(.init(address: base + pointer + page, data: bytes.prefix(split)))
                    regions.append(.init(address: base + va, data: Data(bytes.dropFirst(split))))
                    return pointer
                }
                func launch(_ controls: UInt64, input: UInt64, output: UInt64, threads: Int, local: Int,
                            mode: VPhoneG14CDM.Mode, bindingPage: UInt64? = nil) -> [UInt32] {
                    let bindings = bindingPage ?? (controls + 64)
                    if let bindingPage {
                        entry(3, Int(bindingPage / page), (base + bindingPage) | gpuFlags | 0x40)
                    }
                    let uniforms = [input, output]
                    let global: [UInt32] = [UInt32(threads), 1, 1], group: [UInt32] = [UInt32(local), 1, 1]
                    var words: [UInt32] = [2 | mode.rawValue << 27, UInt32(controls)]
                    if mode == .direct {
                        words += global + group
                    } else {
                        let fixedLocal = mode == .indirectGlobal
                        let pointer = fixedLocal ? splitControl(global, at: 0x1C_4000, split: 8) :
                            splitControl(global + group, at: 0x1D_0000, split: 12)
                        words += [UInt32(pointer >> 32), UInt32(truncatingIfNeeded: pointer)]
                        if fixedLocal { words += group }
                    }
                    var pipeline = Data(count: 24)
                    pipeline.putLE((bindings << 24) | (8 << 20) | 0x1D, at: 0)
                    pipeline.putLE(UInt32(0x904D), at: 8)
                    pipeline.putLE(UInt16(0x0C0D), at: 12)
                    pipeline.putLE(UInt32(code), at: 14)
                    pipeline.putLE(UInt32(0x0100_108D), at: 18)
                    pipeline.putLE(UInt16(0x88), at: 22)
                    regions.append(.init(address: base + controls, data: pipeline))
                    regions.append(.init(address: base + bindings, data: uniforms.withUnsafeBytes { Data($0) }))
                    return words
                }
                // Keep the one-launch control at its original offsets.
                let controls = packet + (vertices == nil && !chainedCDM ? 64 : 128)
                var commands = launch(controls, input: input, output: chainedCDM ? intermediate : output,
                                      threads: side * side, local: 64, mode: indirectCDM ? .indirectGlobal : .direct)
                if chainedCDM {
                    let subroutine = launch(controls + 256, input: intermediate, output: output,
                                            threads: side * side, local: 64, mode: .direct) + [4 << 29, 0]
                    let address = splitControl(subroutine, at: 0x1E_4000, split: 12)
                    commands += [3 << 29 | 0xF_FFFF, 1 << 29 | 1 << 28 | UInt32(address >> 32), UInt32(truncatingIfNeeded: address)]
                }
                if let vertices {
                    let source = try vertices.source(for: program)
                    regions.append(.init(address: base + vertices.input, data: source))
                    entry(3, Int(vertices.input / page), (base + vertices.input) | gpuFlags | 0x40)
                    entry(3, Int(vertices.output / page), (base + vertices.output) | gpuFlags)
                    commands += launch(controls + 128, input: vertices.input, output: vertices.output,
                                       threads: vertices.threads, local: vertices.perFrame ? 3 : 4,
                                       mode: indirectCDM ? .indirectLocal : .direct, bindingPage: vertices.computeBinding)
                }
                commands += [2 << 29, 0]
                entry(3, Int(packet / page), (base + packet) | gpuFlags | 0x40)
                let stream = commands.withUnsafeBytes { Data($0) }
                regions.append(.init(address: base + packet, data: stream))
                commandStream = .init(layout: .g14, address: packet, length: stream.count, shaderBase: 0)
            } else {
                dispatches = [.init(programAddress: code, byteCount: shader.count, inputAddress: input,
                                    outputAddress: output, threads: side * side)]
            }
        }
        regions.append(.init(address: base, data: tables))
        return Self(version: 1, origin: .synthetic, ramBase: base, ramSize: 16 << 20, regions: regions,
                    contexts: base, context: 2, target: target, layers: layers, displayBank: 0,
                    displayTTBR: UInt32((base + 4 * page) >> 12) | 1, displayAddress: display, dispatches: dispatches,
                    commandStream: commandStream)
    }

    private static func pattern(_ surface: VPhoneFrameSurface, circular: Bool) throws -> Data {
        var data = try Data(count: surface.byteCount())
        data.withUnsafeMutableBytes { raw in
            let pixels = raw.bindMemory(to: UInt8.self)
            for y in 0 ..< surface.height {
                for x in 0 ..< surface.width {
                    let offset = y * surface.stride + 4 * x
                    var b = 50 + y / 13, g = 26 + x / 11, r = 12 + y / 36, a = 255
                    if circular {
                        let dx = 2 * x - 127, dy = 2 * y - 127
                        let radius = dx * dx + dy * dy
                        if radius > 126 * 126 { continue }
                        a = radius < 106 * 106 ? 237 : 144
                        r = 244
                        g = 212 - y
                        b = 60 + x / 2
                        if radius > 112 * 112 && radius < 121 * 121 { continue }
                        if abs(dx) == 1 || abs(dy) == 1 { r = 255; g = 251; b = 220 }
                    } else if y > 42 && y <= 94 {
                        let i = x * 8 / surface.width
                        r = i & 1 == 0 ? 226 : 32
                        g = i & 2 == 0 ? 230 : 40
                        b = i & 4 == 0 ? 235 : 54
                    } else if y > 738 && y < 785 {
                        r = x * 255 / (surface.width - 1); g = r; b = r
                    } else if x % 25 == 0 || y % 25 == 0 {
                        r += 15; g += 24; b += 21
                    }
                    pixels[offset] = UInt8(b * a / 255)
                    pixels[offset + 1] = UInt8(g * a / 255)
                    pixels[offset + 2] = UInt8(r * a / 255)
                    pixels[offset + 3] = UInt8(a)
                }
            }
        }
        return data
    }
}
