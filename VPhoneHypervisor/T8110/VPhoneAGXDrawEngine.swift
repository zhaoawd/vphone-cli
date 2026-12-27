import Foundation
import Metal

/// Each entry is specific to one device, both complete shader programs,
/// BGRA8, one sample, no depth and no blending.
final class VPhoneAGXDrawEngine {
    private struct Entry {
        let program: VPhoneAGXRenderProgram
        let pipeline: MTLRenderPipelineState
    }
    private let device: MTLDevice
    private let queue: MTLCommandQueue
    private var entries: [Entry] = []
    private var samplers: [VPhoneAGXTexture.Sampler: MTLSamplerState] = [:]
    private var untile: MTLComputePipelineState?

    init(_ renderer: VPhoneAGXRenderer) {
        device = renderer.device
        queue = renderer.queue
    }

    private func lookup(_ program: VPhoneAGXRenderProgram) throws -> (MTLRenderPipelineState, Bool) {
        let entry: Entry
        let hit: Bool
        if let i = entries.firstIndex(where: { $0.program == program }) {
            entry = entries.remove(at: i)
            hit = true
        } else {
            let library = try device.makeLibrary(source: program.msl(), options: nil)
            let descriptor = MTLRenderPipelineDescriptor()
            descriptor.vertexFunction = library.makeFunction(name: "translated_vs")
            descriptor.fragmentFunction = library.makeFunction(name: "translated_fs")
            descriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
            let pipeline = try device.makeRenderPipelineState(descriptor: descriptor)
            entry = Entry(program: program, pipeline: pipeline)
            if entries.count == 64 { entries.removeFirst() }
            hit = false
        }
        entries.append(entry)
        return (entry.pipeline, hit)
    }

    func encode(_ pass: VPhoneAGXRenderPass, to texture: MTLTexture, command: MTLCommandBuffer,
                textures: inout VPhoneAGXTextureCache) throws -> Int {
        var hits = 0
        let draws = try pass.meshes.map { mesh in
            let (pipeline, hit) = try lookup(mesh.program)
            if hit { hits += 1 }
            return (mesh, pipeline)
        }
        try encode(draws, to: texture, command: command, textures: &textures)
        return hits
    }

    private func sampler(_ key: VPhoneAGXTexture.Sampler) throws -> MTLSamplerState {
        if let existing = samplers[key] { return existing }
        func addressMode(_ mode: VPhoneAGXTexture.AddressMode) -> MTLSamplerAddressMode {
            switch mode {
            case .clampToEdge: .clampToEdge
            case .repeat: .repeat
            case .mirrorRepeat: .mirrorRepeat
            }
        }
        let config = MTLSamplerDescriptor()
        config.minFilter = key.filter == .linear ? .linear : .nearest
        config.magFilter = config.minFilter
        config.mipFilter = .notMipmapped
        config.normalizedCoordinates = true
        config.sAddressMode = addressMode(key.s)
        config.tAddressMode = addressMode(key.t)
        guard let state = device.makeSamplerState(descriptor: config) else {
            throw VPhoneT8110Error("Cannot create texture sampler")
        }
        samplers[key] = state
        return state
    }

    /// Convert one padded, uncompressed level directly into private
    /// texture storage on the GPU. The render pass follows on the same
    /// command buffer. No intermediate linear image is read back.
    private func texture(_ source: VPhoneAGXTexture, command: MTLCommandBuffer) throws -> MTLTexture {
        guard let tile = source.tile else { return try VPhoneAGXRenderer.upload(source, on: device) }
        if untile == nil {
            let library = try device.makeLibrary(source: Self.tileSource, options: nil)
            guard let kernel = library.makeFunction(name: "untile") else {
                throw VPhoneT8110Error("Missing uncompressed texture kernel")
            }
            untile = try device.makeComputePipelineState(function: kernel)
        }
        let result = try VPhoneAGXRenderer.texture(source.surface, on: device, usage: [.shaderRead, .shaderWrite],
                                                  storage: .private)
        let data = source.pixels.withUnsafeBytes {
            device.makeBuffer(bytes: $0.baseAddress!, length: $0.count, options: .storageModeShared)
        }
        guard let pipeline = untile, let data, let encoder = command.makeComputeCommandEncoder() else {
            throw VPhoneT8110Error("Cannot encode tiled texture")
        }
        defer { encoder.endEncoding() }
        var geometry = SIMD2(UInt32(tile.side), UInt32(tile.columns))
        encoder.setComputePipelineState(pipeline)
        encoder.setBuffer(data, offset: 0, index: 0)
        encoder.setBytes(&geometry, length: MemoryLayout.size(ofValue: geometry), index: 1)
        encoder.setTexture(result, index: 0)
        encoder.dispatchThreads(MTLSize(width: tile.width, height: tile.height, depth: 1),
                                threadsPerThreadgroup: MTLSize(width: 16, height: 16, depth: 1))
        return result
    }

    private static let tileSource = """
    #include <metal_stdlib>
    using namespace metal;
    kernel void untile(device const uchar4 *src [[buffer(0)]], constant uint2 &geometry [[buffer(1)]],
                       texture2d<float, access::write> dst [[texture(0)]], uint2 p [[thread_position_in_grid]]) {
        uint side = geometry.x;
        uint block = (p.y / side) * geometry.y + p.x / side;
        uint morton = 0;
        for (uint bit = 1; bit < side; bit <<= 1) {
            morton |= ((p.x & bit) | ((p.y & bit) << 1)) * bit;
        }
        uchar4 bgra = src[block * side * side + morton];
        dst.write(float4(bgra.bgra) / 255.0f, p);
    }
    """

    // Linear uploads and the untile kernel both preserve the raw bytes
    // in BGRA storage. Apply the descriptor order on each shader read.
    private func view(_ order: VPhoneAGXTexture.Swizzle, of storage: MTLTexture) throws -> MTLTexture {
        guard order != .bgra else { return storage }
        let channels = MTLTextureSwizzleChannels(red: order.redFirst ? .blue : .red, green: .green,
                                                blue: order.redFirst ? .red : .blue, alpha: order.opaque ? .one : .alpha)
        guard let result = storage.makeTextureView(pixelFormat: storage.pixelFormat, textureType: .type2D,
                                                   levels: 0 ..< 1, slices: 0 ..< 1, swizzle: channels) else {
            throw VPhoneT8110Error("Cannot create G14 channel view")
        }
        return result
    }

    private func encode(_ draws: [(VPhoneAGXMesh, MTLRenderPipelineState)],
                        to texture: MTLTexture, command: MTLCommandBuffer, textures: inout VPhoneAGXTextureCache) throws {
        // Untiling can use a compute encoder. Resolve all inputs before
        // opening the render encoder and retain each snapshot until bound.
        let inputs: [MTLTexture?] = try draws.map { mesh, _ in
            switch mesh.input {
            case .none, .colors: return nil
            case let .read(image), let .sample(_, image, _):
                let storage = try textures.resolve(image) { try self.texture(image, command: command) }
                return try view(image.swizzle, of: storage)
            }
        }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = texture
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        pass.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 0)
        guard let encoder = command.makeRenderCommandEncoder(descriptor: pass)
        else { throw VPhoneT8110Error("Unable to encode translated geometry") }
        defer { encoder.endEncoding() }
        for ((mesh, pipeline), input) in zip(draws, inputs) {
            encoder.setRenderPipelineState(pipeline)
            encoder.setFragmentTexture(input, index: 0)
            try draw(mesh, using: encoder)
        }
    }

    private func draw(_ mesh: VPhoneAGXMesh, using encoder: MTLRenderCommandEncoder) throws {
        // The encoder keeps its last viewport even across pipeline changes.
        let view = mesh.viewport
        encoder.setViewport(MTLViewport(originX: Double(view.x), originY: Double(view.y),
                                        width: Double(view.width), height: Double(view.height),
                                        znear: 0, zfar: 1))
        mesh.vertices.withUnsafeBytes {
            encoder.setVertexBytes($0.baseAddress!, length: $0.count, index: 0)
        }
        switch mesh.input {
        case .none, .read: break
        case let .colors(colors):
            colors.withUnsafeBytes { encoder.setVertexBytes($0.baseAddress!, length: $0.count, index: 1) }
        case let .sample(coords, _, state):
            coords.withUnsafeBytes { encoder.setVertexBytes($0.baseAddress!, length: $0.count, index: 1) }
            encoder.setFragmentSamplerState(try sampler(state), index: 0)
        }
        let primitive: MTLPrimitiveType = mesh.primitive == .triangles ? .triangle : .triangleStrip
        if let indices = mesh.indices {
            let buffer = indices.withUnsafeBytes {
                device.makeBuffer(bytes: $0.baseAddress!, length: $0.count, options: .storageModeShared)
            }
            guard let buffer else { throw VPhoneT8110Error("Unable to allocate index buffer") }
            encoder.drawIndexedPrimitives(type: primitive, indexCount: indices.count, indexType: .uint16,
                                          indexBuffer: buffer, indexBufferOffset: 0)
        } else {
            encoder.drawPrimitives(type: primitive, vertexStart: 0, vertexCount: mesh.vertices.count)
        }
    }

    func draw(_ mesh: VPhoneAGXMesh) throws -> (bytes: Data, cacheHit: Bool) {
        let (pipeline, hit) = try lookup(mesh.program)
        return (try render(mesh, pipeline: pipeline), hit)
    }

    func render(_ mesh: VPhoneAGXMesh, pipeline: MTLRenderPipelineState) throws -> Data {
        let target = mesh.target
        let texture = try VPhoneAGXRenderer.texture(target, on: device, usage: .renderTarget)
        guard let command = queue.makeCommandBuffer() else { throw VPhoneT8110Error("No geometry command buffer") }
        var textures = VPhoneAGXTextureCache(budget: 0)
        try encode([(mesh, pipeline)], to: texture, command: command, textures: &textures)
        command.commit()
        command.waitUntilCompleted()
        guard command.status == .completed else {
            throw VPhoneT8110Error("Vertex or fragment stage failed: \(command.error?.localizedDescription ?? "unknown")")
        }
        var bytes = try Data(count: target.byteCount())
        bytes.withUnsafeMutableBytes {
            texture.getBytes($0.baseAddress!, bytesPerRow: target.stride,
                             from: MTLRegionMake2D(0, 0, target.width, target.height), mipmapLevel: 0)
        }
        return bytes
    }
}

private extension VPhoneAGXRenderProgram {
    func msl() -> String {
        let position = lanes.map { "v[i][\($0)]" }.joined(separator: ", ")
        let selection = varyings.map { "a[i][\($0)]" }.joined(separator: ", ")
        let vector = "float\(varyings.count)"
        let attribute = varyings.isEmpty ? "" : ", const device \(vector) *a [[buffer(1)]]"
        let field = varyings.isEmpty ? "" : "\(vector) attr [[center_no_perspective]];"
        let output = varyings.isEmpty ? "" : ", \(vector)(\(selection))"
        let inputs: String
        let result: String
        switch operation {
        case let .constant(color):
            inputs = ""
            let parts = (0 ..< 4).map { "as_type<float>(\(color[$0].bitPattern)u)" }
            result = "float4(\(parts.joined(separator: ", ")))"
        case .interpolate:
            inputs = ""
            result = "f.attr"
        case .read:
            inputs = ", texture2d<float, access::read> t [[texture(0)]]"
            result = "t.read(uint2(f.clip.xy))"
        case .sample:
            inputs = ", texture2d<float> t [[texture(0)]], sampler s [[sampler(0)]]"
            result = "t.sample(s, f.attr)"
        }
        return """
        #include <metal_stdlib>
        using namespace metal;
        struct Varying { float4 clip [[position]]; \(field) };
        vertex Varying translated_vs(const device float4 *v [[buffer(0)]], uint i [[vertex_id]]\(attribute)) {
            return {float4(\(position))\(output)};
        }
        fragment float4 translated_fs(Varying f [[stage_in]]\(inputs)) {
        \(color?.metal(result) ?? "    return \(result);")
        }
        """
    }
}
