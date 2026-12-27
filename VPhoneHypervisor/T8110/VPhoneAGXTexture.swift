import Foundation

/// One immutable four-channel UNORM8 level. The sampler is bound by the
/// draw, separately from the fragment program and the source image.
struct VPhoneAGXTexture {
    enum Filter { case nearest, linear }

    enum AddressMode: UInt64 {
        case clampToEdge, `repeat`, mirrorRepeat

        func texel(_ index: Int, size: Int) -> Int {
            if (0 ..< size).contains(index) { return index }
            if self == .clampToEdge { return index < 0 ? 0 : size - 1 }
            let period = self == .repeat ? size : 2 * size
            let remainder = index % period
            let i = remainder < 0 ? remainder + period : remainder
            return i < size ? i : period - 1 - i
        }
    }

    struct Sampler: Hashable {
        let filter: Filter
        let s: AddressMode
        let t: AddressMode

        static let nearest = Sampler(filter: .nearest, s: .clampToEdge, t: .clampToEdge)
        static let linear = Sampler(filter: .linear, s: .clampToEdge, t: .clampToEdge)
    }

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

    func sample(_ uv: SIMD2<Float>, sampler: Sampler) -> SIMD4<Float> {
        let w = surface.width, h = surface.height
        let x = uv.x * Float(w), y = uv.y * Float(h)
        if sampler.filter == .nearest {
            return texel(sampler.s.texel(Int(floor(x)), size: w), sampler.t.texel(Int(floor(y)), size: h))
        }
        // Resolve both neighbors independently across a repeat boundary.
        let left = Int(floor(x - 0.5)), top = Int(floor(y - 0.5))
        let fx = x - 0.5 - Float(left), fy = y - 0.5 - Float(top)
        let x0 = sampler.s.texel(left, size: w), x1 = sampler.s.texel(left + 1, size: w)
        let y0 = sampler.t.texel(top, size: h), y1 = sampler.t.texel(top + 1, size: h)
        let upper = texel(x0, y0) * (1 - fx) + texel(x1, y0) * fx
        let lower = texel(x0, y1) * (1 - fx) + texel(x1, y1) * fx
        return upper * (1 - fy) + lower * fy
    }
}
