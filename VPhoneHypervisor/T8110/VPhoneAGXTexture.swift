import Foundation

/// One immutable four-channel UNORM8 level. The sampler is bound by the
/// draw, separately from the fragment program and the source image.
struct VPhoneAGXTexture {
    enum Filter { case nearest, linear }
    enum Swizzle {
        case bgra, rgba, bgr1, rgb1

        var redFirst: Bool { self == .rgba || self == .rgb1 }
        var opaque: Bool { self == .bgr1 || self == .rgb1 }
    }

    let surface: VPhoneFrameSurface
    let pixels: Data
    let tile: VPhoneAGXTile?
    let swizzle: Swizzle

    init(_ surface: VPhoneFrameSurface, _ pixels: Data, tile: VPhoneAGXTile? = nil, swizzle: Swizzle = .bgra) throws {
        let linearBytes = try surface.byteCount()
        guard surface.isBGRA, (tile?.storageBytes ?? linearBytes) == pixels.count,
              tile == nil || (tile?.width == surface.width && tile?.height == surface.height &&
                              surface.stride == 4 * surface.width) else {
            throw VPhoneT8110Error("Invalid AGX texture layout")
        }
        self.surface = surface
        self.pixels = pixels
        self.tile = tile
        self.swizzle = swizzle
    }

    /// The scalar rasterizer works in BGRA byte order until quantization.
    func texel(_ x: Int, _ y: Int) -> SIMD4<Float> {
        let offset = pixels.startIndex + (tile?.offset(x, y) ?? (y * surface.stride + x * 4))
        let blue = swizzle.redFirst ? 2 : 0
        return SIMD4(Float(pixels[offset + blue]), Float(pixels[offset + 1]), Float(pixels[offset + 2 - blue]),
                     swizzle.opaque ? 255 : Float(pixels[offset + 3]))
    }

    func sample(_ uv: SIMD2<Float>, filter: Filter) -> SIMD4<Float> {
        let w = surface.width, h = surface.height
        let x = min(max(uv.x, 0), 1) * Float(w), y = min(max(uv.y, 0), 1) * Float(h)
        if filter == .nearest { return texel(min(Int(x), w - 1), min(Int(y), h - 1)) }
        let left = Int(floor(x - 0.5)), top = Int(floor(y - 0.5))
        let fx = x - 0.5 - Float(left), fy = y - 0.5 - Float(top)
        let x0 = max(0, left), x1 = min(w - 1, left + 1)
        let y0 = max(0, top), y1 = min(h - 1, top + 1)
        let upper = texel(x0, y0) * (1 - fx) + texel(x1, y0) * fx
        let lower = texel(x0, y1) * (1 - fx) + texel(x1, y1) * fx
        return upper * (1 - fy) + lower * fy
    }
}
