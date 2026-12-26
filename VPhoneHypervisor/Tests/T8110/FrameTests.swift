import Foundation
import IOSurface
import Metal

private func testFormats(device: MTLDevice, queue: MTLCommandQueue, output: VPhoneMetalOutput) throws {
    let width = 1125, height = 2436
    let source = """
    #include <metal_stdlib>
    using namespace metal;
    vertex float4 triangle(uint n [[vertex_id]]) {
        float2 xy = n == 0 ? float2(-1,-1) : (n == 1 ? float2(3,-1) : float2(-1,3));
        return float4(xy,0,1);
    }
    fragment float4 bands(float4 position [[position]]) {
        uint2 p = uint2(position.xy);
        switch (((p.x / 89u) + 3u * (p.y / 53u)) % 4u) {
        case 0: return float4(0.2,0.25,0.8,1);
        case 1: return float4(0.75,1.25,-0.1,0.75);
        case 2: return float4(-0.1,0.5,0.25,0.25);
        default: return float4(1.1,0,0.75,0);
        }
    }
    """
    let library = try device.makeLibrary(source: source, options: nil)
    for format: MTLPixelFormat in [.bgra8Unorm, .bgr10_xr, .bgra10_xr, .rgba16Float] {
        let input = try texture(device, width, height, format)
        let pipeline = MTLRenderPipelineDescriptor()
        pipeline.vertexFunction = library.makeFunction(name: "triangle")
        pipeline.fragmentFunction = library.makeFunction(name: "bands")
        pipeline.colorAttachments[0].pixelFormat = format
        let state = try device.makeRenderPipelineState(descriptor: pipeline)
        let draw = MTLRenderPassDescriptor()
        draw.colorAttachments[0].texture = input
        draw.colorAttachments[0].loadAction = .clear
        draw.colorAttachments[0].storeAction = .store
        guard let cb = queue.makeCommandBuffer(), let render = cb.makeRenderCommandEncoder(descriptor: draw) else {
            throw TestFailure("Metal render setup failed")
        }
        render.setRenderPipelineState(state)
        render.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        render.endEncoding()
        cb.commit()
        // Submit without a CPU wait. Capture has to use the same ordered queue.
        guard let job = output.enqueue(input, on: queue), let surface = job.copyCompletedSurface() else {
            throw TestFailure("Conversion failed for \(format.rawValue)")
        }
        try check(cb.status == .completed)
        let pitch = IOSurfaceGetBytesPerRow(surface)
        try check(pitch == 4544)
        try check(IOSurfaceLock(surface, .readOnly, nil) == 0)
        defer { IOSurfaceUnlock(surface, .readOnly, nil) }
        let bytes = IOSurfaceGetBaseAddress(surface).assumingMemoryBound(to: UInt8.self)
        let alpha = format != .bgr10_xr
        let expected = [[204, 64, 51, 255], [0, 255, 191, alpha ? 191 : 255],
                        [64, 128, 0, alpha ? 64 : 255], [191, 0, 255, alpha ? 0 : 255]]
        var maximum = 0
        for y in 0 ..< height {
            for x in 0 ..< width {
                let band = ((x / 89) + 3 * (y / 53)) % 4
                for component in 0 ..< 4 {
                    let sample = Int(bytes[y * pitch + x * 4 + component])
                    maximum = max(maximum, abs(sample - expected[band][component]))
                }
            }
        }
        print("Metal \(format.rawValue) \(width)x\(height) stride \(pitch), largest component error \(maximum)")
        try check(maximum <= 1)
    }
}

private func texture(_ device: MTLDevice, _ width: Int, _ height: Int, _ format: MTLPixelFormat) throws -> MTLTexture {
    let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: width, height: height, mipmapped: false)
    descriptor.storageMode = .shared
    descriptor.usage = [.renderTarget, .shaderRead]
    guard let result = device.makeTexture(descriptor: descriptor) else { throw TestFailure("MTLTexture unavailable") }
    return result
}

func testFrames() throws {
    guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else {
        throw TestFailure("A Metal device is required for the frame tests")
    }
    let output = VPhoneMetalOutput()
    try check(output.copyAvailableSurface(width: 0, height: 1) == nil)
    try check(output.copyAvailableSurface(width: 4, height: 0) == nil)
    try check(output.copyAvailableSurface(width: .max, height: 1) == nil)
    try check(output.copyAvailableSurface(width: 1, height: .max) == nil)
    var frames: [IOSurface] = []
    for index in 0 ..< 6 {
        let width = index == 5 ? 81 : 79
        let source = try texture(device, width, 19, .bgra8Unorm)
        let data = [UInt8](repeating: UInt8(index + 1), count: width * 19 * 4)
        source.replace(region: MTLRegionMake2D(0, 0, width, 19), mipmapLevel: 0, withBytes: data, bytesPerRow: width * 4)
        guard let job = output.enqueue(source, on: queue), let frame = job.copyCompletedSurface() else {
            throw TestFailure("Could not export BGRA frame")
        }
        frames.append(frame)
    }
    try check(Set(frames.map { IOSurfaceGetID($0) }).count == frames.count)
    for (index, surface) in frames.enumerated() {
        let width = index == 5 ? 81 : 79
        try check(IOSurfaceGetBytesPerRow(surface) == (width * 4 + 63) & ~63)
        try check(IOSurfaceGetWidth(surface) == width && IOSurfaceGetHeight(surface) == 19)
        try check(IOSurfaceLock(surface, .readOnly, nil) == 0)
        defer { IOSurfaceUnlock(surface, .readOnly, nil) }
        let address = IOSurfaceGetBaseAddress(surface)
        try check(address.load(as: UInt8.self) == UInt8(index + 1))
        let last = 18 * IOSurfaceGetBytesPerRow(surface) + width * 4 - 1
        try check(address.load(fromByteOffset: last, as: UInt8.self) == UInt8(index + 1))
    }
    let unknown = try texture(device, 32, 32, .r8Unorm)
    try check(output.enqueue(unknown, on: queue) == nil)
    print("Metal frame lifetime and resize passed on \(device.name)")
    try testFormats(device: device, queue: queue, output: output)
}
