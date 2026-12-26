import Foundation
import IOSurface
import Metal

/// Metal backend for validated host operations. Input files supply data,
/// never MSL source. Unknown operations fail during trace decoding.
final class VPhoneAGXRenderer {
    // Copies of Frame share one handoff. Once the consumer owns the
    // writable surface, another export cannot rely on its old pixels.
    fileprivate final class Scanout {
        let owner: VPhoneMetalOutput
        var surface: IOSurface?

        init(_ surface: IOSurface, owner: VPhoneMetalOutput) {
            self.owner = owner
            self.surface = surface
        }
    }

    struct Frame {
        let bytes: Data
        fileprivate let scanout: Scanout
        var surfaceID: IOSurfaceID? { scanout.surface.map(IOSurfaceGetID) }
        fileprivate let layout: VPhoneFrameSurface
        let draws: Int
        let computePasses: Int
        let privateDraws, pipelineHits: Int
        let textureHits, textureUploads: Int
        let privateAllocations, privateReuses: Int
        let gpuSeconds: Double
    }

    let device: MTLDevice
    let queue: MTLCommandQueue
    private let output = VPhoneMetalOutput()
    private let pipeline: MTLRenderPipelineState
    private let swap: MTLComputePipelineState
    private lazy var geometry = VPhoneAGXDrawEngine(self)
    private var textures = VPhoneAGXTextureCache()
    private let privateTextureBudget: Int
    private var intermediates: [MTLTexture] = []

    func resetTextures() {
        textures = VPhoneAGXTextureCache()
        intermediates.removeAll()
    }

    init(privateTextureBudget: Int = VPhoneDeviceRAM.transferLimit) throws {
        guard (0 ... VPhoneDeviceRAM.transferLimit).contains(privateTextureBudget) else {
            throw VPhoneT8110Error("Invalid private texture budget")
        }
        self.privateTextureBudget = privateTextureBudget
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else {
            throw VPhoneT8110Error("Metal is unavailable")
        }
        self.device = device
        self.queue = queue
        let library = try device.makeLibrary(source: Self.source, options: nil)
        guard let transform = library.makeFunction(name: "swap_rb") else { throw VPhoneT8110Error("Missing compute kernel") }
        swap = try device.makeComputePipelineState(function: transform)
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = library.makeFunction(name: "cover")
        descriptor.fragmentFunction = library.makeFunction(name: "layer")
        let attachment = descriptor.colorAttachments[0]!
        attachment.pixelFormat = .bgra8Unorm
        attachment.isBlendingEnabled = true
        attachment.sourceRGBBlendFactor = .one
        attachment.sourceAlphaBlendFactor = .one
        attachment.destinationRGBBlendFactor = .oneMinusSourceAlpha
        attachment.destinationAlphaBlendFactor = .oneMinusSourceAlpha
        pipeline = try device.makeRenderPipelineState(descriptor: descriptor)
    }

    private static func descriptor(_ layout: VPhoneFrameSurface, _ usage: MTLTextureUsage,
                                   _ storage: MTLStorageMode) throws -> MTLTextureDescriptor {
        guard layout.isBGRA else { throw VPhoneT8110Error("Expected a BGRA8 texture") }
        _ = try layout.byteCount()
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: layout.width,
                                                                  height: layout.height, mipmapped: false)
        descriptor.storageMode = storage
        descriptor.usage = usage
        return descriptor
    }

    static func texture(_ layout: VPhoneFrameSurface, on device: MTLDevice,
                        usage: MTLTextureUsage, storage: MTLStorageMode = .shared) throws -> MTLTexture {
        let descriptor = try descriptor(layout, usage, storage)
        guard let texture = device.makeTexture(descriptor: descriptor) else { throw VPhoneT8110Error("Metal texture allocation failed") }
        return texture
    }

    /// DART and UAT can use different addresses. Bind the display to
    /// the expected DART address and require a full scanout match before
    /// releasing the completed render surface to a consumer.
    func export(_ frame: Frame, scanout: VPhoneFrameSurface, address: UInt64, bytes: Data) throws -> IOSurface {
        guard frame.scanout.owner === output, scanout.address == address, scanout.isBGRA,
              scanout.width == frame.layout.width, scanout.height == frame.layout.height,
              scanout.stride == frame.layout.stride, bytes == frame.bytes else {
            throw VPhoneT8110Error("Scanout differs from the completed render target")
        }
        guard let surface = frame.scanout.surface else { throw VPhoneT8110Error("Frame already exported") }
        frame.scanout.surface = nil
        return surface
    }

    static func upload(_ source: VPhoneAGXTexture, on device: MTLDevice) throws -> MTLTexture {
        guard source.tile == nil else { throw VPhoneT8110Error("Expected a linear upload") }
        let image = source.surface, data = source.pixels
        let result = try Self.texture(image, on: device, usage: .shaderRead)
        let region = MTLRegionMake2D(0, 0, image.width, image.height)
        data.withUnsafeBytes { result.replace(region: region, mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: image.stride) }
        return result
    }

    func render(_ input: VPhoneRenderInput) throws -> Frame {
        let layout = input.target
        guard let command = queue.makeCommandBuffer() else { throw VPhoneT8110Error("No command buffer") }
        command.label = "AGX normalized frame"
        let descriptor = try Self.descriptor(layout, .renderTarget, .shared)
        guard let surface = output.copyAvailableSurface(width: UInt(layout.width), height: UInt(layout.height)),
              let target = device.makeTexture(descriptor: descriptor, iosurface: surface, plane: 0) else {
            throw VPhoneT8110Error("Cannot create an IOSurface-backed render target")
        }
        var sources: [MTLTexture] = []
        var pending = textures
        // Each layer owns its target through the final composite. Only a
        // cleared draw attachment or a full compute overwrite can use this
        // storage. Keep uploaded images and exported surfaces separate.
        var available = intermediates
        intermediates.removeAll()
        var next: [MTLTexture] = []
        var remaining = privateTextureBudget, reuses = 0, allocations = 0
        func intermediate(_ layout: VPhoneFrameSurface, _ usage: MTLTextureUsage) throws -> MTLTexture {
            let result: MTLTexture
            if let index = available.firstIndex(where: {
                $0.width == layout.width && $0.height == layout.height && $0.usage == usage
            }) {
                result = available.remove(at: index)
                reuses += 1
            } else {
                result = try Self.texture(layout, on: device, usage: usage, storage: .private)
                allocations += 1
            }
            let size = result.allocatedSize
            if size > 0 && size <= remaining {
                next.append(result)
                remaining -= size
            }
            return result
        }
        var passes = 0, draws = 0, hits = 0, privateDraws = 0
        for (i, layer) in input.layers.enumerated() {
            let source: MTLTexture
            switch input.sources[i] {
            case let .geometry(pass):
                let texture = try intermediate(pass.target, [.renderTarget, .shaderRead])
                hits += try geometry.encode(pass, to: texture, command: command, textures: &pending)
                privateDraws += pass.meshes.count
                sources.append(texture)
                continue
            case let .image(image):
                source = try pending.resolve(image) { try Self.upload(image, on: device) }
            }
            switch layer.operation {
            case .copy: sources.append(source)
            case .swapRedBlue:
                let result = try intermediate(layer.source, [.shaderRead, .shaderWrite])
                guard let encoder = command.makeComputeCommandEncoder() else { throw VPhoneT8110Error("No compute encoder") }
                encoder.setComputePipelineState(swap)
                encoder.setTexture(source, index: 0)
                encoder.setTexture(result, index: 1)
                encoder.dispatchThreads(MTLSize(width: source.width, height: source.height, depth: 1),
                                        threadsPerThreadgroup: MTLSize(width: 16, height: 16, depth: 1))
                encoder.endEncoding()
                passes += 1
                sources.append(result)
            }
        }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 1)
        pass.colorAttachments[0].storeAction = .store
        guard let render = command.makeRenderCommandEncoder(descriptor: pass) else { throw VPhoneT8110Error("No render encoder") }
        render.setRenderPipelineState(pipeline)
        for (layer, source) in zip(input.layers, sources) {
            let x = max(0, layer.x), y = max(0, layer.y)
            let width = min(layout.width, layer.x + layer.width) - x
            let height = min(layout.height, layer.y + layer.height) - y
            if width <= 0 || height <= 0 { continue }
            render.setScissorRect(MTLScissorRect(x: x, y: y, width: width, height: height))
            var rectangle = SIMD4(Int32(layer.x), Int32(layer.y), Int32(layer.width), Int32(layer.height))
            var opacity = Float(layer.opacity) / 255
            render.setFragmentBytes(&rectangle, length: MemoryLayout.size(ofValue: rectangle), index: 0)
            render.setFragmentBytes(&opacity, length: MemoryLayout.size(ofValue: opacity), index: 1)
            render.setFragmentTexture(source, index: 0)
            render.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            draws += 1
        }
        render.endEncoding()
        command.commit()
        command.waitUntilCompleted()
        guard command.status == .completed else {
            throw VPhoneT8110Error("Metal command failed: \(command.error?.localizedDescription ?? "unknown")")
        }
        var bytes = try Data(count: layout.byteCount())
        let region = MTLRegionMake2D(0, 0, layout.width, layout.height)
        bytes.withUnsafeMutableBytes { target.getBytes($0.baseAddress!, bytesPerRow: layout.stride, from: region, mipmapLevel: 0) }
        let textureHits = pending.hits - textures.hits, uploads = pending.uploads - textures.uploads
        textures = pending
        intermediates = next
        return Frame(bytes: bytes, scanout: Scanout(surface, owner: output), layout: layout,
                     draws: draws, computePasses: passes,
                     privateDraws: privateDraws, pipelineHits: hits, textureHits: textureHits, textureUploads: uploads,
                     privateAllocations: allocations, privateReuses: reuses,
                     gpuSeconds: command.gpuEndTime - command.gpuStartTime)
    }

    private static let source = """
    #include <metal_stdlib>
    using namespace metal;
    kernel void swap_rb(texture2d<float,access::read> src [[texture(0)]],
                        texture2d<float,access::write> dst [[texture(1)]],
                        uint2 p [[thread_position_in_grid]]) {
        dst.write(src.read(p).bgra, p);
    }
    vertex float4 cover(uint i [[vertex_id]]) {
        return float4(i == 1 ? 3 : -1, i == 2 ? 3 : -1, 0, 1);
    }
    fragment float4 layer(float4 position [[position]], constant int4 &rect [[buffer(0)]],
                          constant float &opacity [[buffer(1)]], texture2d<float,access::read> texture [[texture(0)]]) {
        uint2 local = uint2(int2(position.xy) - rect.xy);
        uint2 extent = uint2(texture.get_width(), texture.get_height());
        uint2 pixel = (2 * local + 1) * extent / (2 * uint2(rect.zw));
        return texture.read(pixel) * opacity;
    }
    """
}
