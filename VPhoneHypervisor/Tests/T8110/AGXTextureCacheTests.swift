import Foundation
import Metal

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
