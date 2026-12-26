import Foundation
import Metal

func testAGXIntermediates() throws {
    let renderer = try VPhoneAGXRenderer()
    let target = VPhoneFrameSurface(address: 0x8000, width: 32, height: 16, stride: 128)
    func input(_ width: Int, reverse: Bool = false) throws -> VPhoneRenderInput {
        var layers: [VPhoneRenderLayer] = []
        var pixels: [Data?] = []
        for i in 0 ..< 2 {
            let surface = VPhoneFrameSurface(address: UInt64(0x1000 + i * 0x1000), width: width, height: 3, stride: 32)
            layers.append(VPhoneRenderLayer(source: surface, x: i * 16, y: 0, width: 16, height: 16,
                                            opacity: 255, operation: .swapRedBlue))
            let pixel: [UInt8] = (i == 0) != reverse ? [32, 0, 192, 255] : [208, 64, 8, 255]
            pixels.append(Data(Array(repeating: pixel, count: 24).joined()))
        }
        return try VPhoneRenderInput(target: target, layers: layers, pixels: pixels)
    }
    func verify(_ renderer: VPhoneAGXRenderer, _ input: VPhoneRenderInput, reuses: Int) throws {
        let result = try renderer.render(input)
        try check(result.computePasses == 2 && result.bytes == input.reference())
        try check(result.privateReuses == reuses && result.privateAllocations == 2 - reuses)
    }
    try verify(renderer, input(3), reuses: 0)
    try verify(renderer, input(3, reverse: true), reuses: 2)
    try verify(renderer, input(4), reuses: 0)
    try verify(renderer, input(3), reuses: 0)
    let prototype = try VPhoneAGXRenderer.texture(input(3).layers[0].source, on: renderer.device,
                                                  usage: [.shaderRead, .shaderWrite], storage: .private)
    let limited = try VPhoneAGXRenderer(privateTextureBudget: prototype.allocatedSize)
    try verify(limited, input(3), reuses: 0)
    try verify(limited, input(3, reverse: true), reuses: 1)
    try verify(limited, input(3), reuses: 1)
}

func testAGXTextureCache(_ renderer: VPhoneAGXRenderer) throws {
    let surface = VPhoneFrameSurface(address: 0x4000, width: 4, height: 4, stride: 16)
    let data = Data(count: 64)
    let source = try VPhoneAGXTexture(surface, data)
    let texture = try VPhoneAGXRenderer.upload(source, on: renderer.device)
    let size = texture.allocatedSize + data.count
    var cache = VPhoneAGXTextureCache(budget: size * 2)
    func use(_ source: VPhoneAGXTexture) { _ = cache.resolve(source) { texture } }
    var other = surface
    other.address += 0x4000
    let second = try VPhoneAGXTexture(other, data)
    other.address += 0x4000
    let third = try VPhoneAGXTexture(other, data)
    use(source)
    use(second)
    use(source)
    use(third)
    use(source)
    try check(cache.hits == 2 && cache.cost == 2 * size)
    use(second)
    try check(cache.uploads == 4)
    let tile = try VPhoneAGXTile(width: 4, height: 4, fullyTwiddled: true)
    let tiled = try VPhoneAGXTexture(surface, data, tile: tile)
    use(tiled)
    use(tiled)
    try check(cache.uploads == 5 && cache.hits == 3)
    try rejects { _ = try cache.resolve(source) { throw VPhoneT8110Error("upload failed") } }
    use(tiled)
    try check(cache.uploads == 5 && cache.hits == 4)
    var alternate = surface
    alternate.height = 2
    alternate.stride = 32
    use(try VPhoneAGXTexture(alternate, data))
    try check(cache.uploads == 6 && cache.cost == 2 * size)
    cache = VPhoneAGXTextureCache(budget: size - 1)
    use(source)
    use(source)
    try check(cache.cost == 0 && cache.uploads == 2 && cache.hits == 0)
    print("Verified texture layout, LRU, byte budget and failed upload handling")
}
