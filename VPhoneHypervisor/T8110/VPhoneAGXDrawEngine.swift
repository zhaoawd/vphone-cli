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
    private var samplers: [VPhoneAGXTexture.Filter: MTLSamplerState] = [:]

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

    func encode(_ mesh: VPhoneAGXMesh, to texture: MTLTexture, command: MTLCommandBuffer) throws -> Bool {
        let (pipeline, hit) = try lookup(mesh.program)
        try encode(mesh, pipeline: pipeline, to: texture, command: command)
        return hit
    }

    private func sampler(_ filter: VPhoneAGXTexture.Filter) throws -> MTLSamplerState {
        if let existing = samplers[filter] { return existing }
        let config = MTLSamplerDescriptor()
        config.minFilter = filter == .linear ? .linear : .nearest
        config.magFilter = config.minFilter
        config.mipFilter = .notMipmapped
        config.normalizedCoordinates = true
        config.sAddressMode = .clampToEdge
        config.tAddressMode = .clampToEdge
        guard let state = device.makeSamplerState(descriptor: config) else {
            throw VPhoneT8110Error("Cannot create texture sampler")
        }
        samplers[filter] = state
        return state
    }

    private func encode(_ mesh: VPhoneAGXMesh, pipeline: MTLRenderPipelineState,
                        to texture: MTLTexture, command: MTLCommandBuffer) throws {
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = texture
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        pass.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 0)
        guard let encoder = command.makeRenderCommandEncoder(descriptor: pass)
        else { throw VPhoneT8110Error("Unable to encode translated geometry") }
        defer { encoder.endEncoding() }
        encoder.setRenderPipelineState(pipeline)
        mesh.vertices.withUnsafeBytes {
            encoder.setVertexBytes($0.baseAddress!, length: $0.count, index: 0)
        }
        switch mesh.input {
        case .none: break
        case let .colors(colors):
            colors.withUnsafeBytes { encoder.setVertexBytes($0.baseAddress!, length: $0.count, index: 1) }
        case let .read(source):
            encoder.setFragmentTexture(try VPhoneAGXRenderer.upload(source, on: device), index: 0)
        case let .sample(coords, source, filter):
            coords.withUnsafeBytes { encoder.setVertexBytes($0.baseAddress!, length: $0.count, index: 1) }
            encoder.setFragmentTexture(try VPhoneAGXRenderer.upload(source, on: device), index: 0)
            encoder.setFragmentSamplerState(try sampler(filter), index: 0)
        }
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: mesh.vertices.count)
    }

    func draw(_ mesh: VPhoneAGXMesh) throws -> (bytes: Data, cacheHit: Bool) {
        let (pipeline, hit) = try lookup(mesh.program)
        return (try render(mesh, pipeline: pipeline), hit)
    }

    func render(_ mesh: VPhoneAGXMesh, pipeline: MTLRenderPipelineState) throws -> Data {
        let target = mesh.target
        let texture = try VPhoneAGXRenderer.texture(target, on: device, usage: .renderTarget)
        guard let command = queue.makeCommandBuffer() else { throw VPhoneT8110Error("No geometry command buffer") }
        try encode(mesh, pipeline: pipeline, to: texture, command: command)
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
            return \(result);
        }
        """
    }
}
