import Foundation

/// Ordered shader and resource bindings for one unblended intermediate.
/// The clear applies once even when the next mesh uses a different pipeline.
struct VPhoneAGXRenderPass {
    let meshes: [VPhoneAGXMesh]
    let target: VPhoneFrameSurface
    let triangleCount: Int

    init(_ meshes: [VPhoneAGXMesh]) throws {
        guard let first = meshes.first, meshes.count <= 8,
              meshes.allSatisfy({ $0.target == first.target }) else {
            throw VPhoneT8110Error("Invalid geometry count or mismatched render target")
        }
        let triangles = meshes.reduce(0) { $0 + $1.triangleCount }
        guard first.target.width * first.target.height * triangles <= 16 << 20 else {
            throw VPhoneT8110Error("Geometry pass exceeds raster budget")
        }
        self.meshes = meshes
        target = first.target
        triangleCount = triangles
    }

    func reference() -> Data {
        var result = Data(count: target.height * target.stride)
        for mesh in meshes { mesh.rasterize(into: &result) }
        return result
    }
}

/// Triangle lists and strips in the clip volume, integer screen coordinates
/// and one sample per pixel. The scalar oracle applies the top-left rule.
struct VPhoneAGXMesh {
    enum Primitive: UInt32 {
        case triangles = 6
        case triangleStrip = 9

        // Count degenerate connectors against the same raster budget.
        func triangleCount(_ count: Int) -> Int? {
            guard (3 ... 192).contains(count) else { return nil }
            switch self {
            case .triangles: return count.isMultiple(of: 3) ? count / 3 : nil
            case .triangleStrip: return count - 2
            }
        }

        func corners(_ triangle: Int) -> (Int, Int, Int) {
            switch self {
            case .triangles:
                let start = triangle * 3
                return (start, start + 1, start + 2)
            case .triangleStrip:
                let odd = triangle & 1
                return (triangle + odd, triangle + 1 - odd, triangle + 2)
            }
        }
    }

    enum Input {
        case none
        case colors([SIMD4<Float>])
        case read(VPhoneAGXTexture)
        case sample([SIMD2<Float>], VPhoneAGXTexture, VPhoneAGXTexture.Sampler)
    }

    struct Viewport {
        let x, y, width, height: Int
    }

    let program: VPhoneAGXRenderProgram
    let viewport: Viewport
    let vertices: [SIMD4<Float>]
    let indices: [UInt16]?
    let primitive: Primitive
    let triangleCount: Int
    let target: VPhoneFrameSurface
    let input: Input
    private let screen: [SIMD2<Int>]

    init(program: VPhoneAGXRenderProgram, vertices: [SIMD4<Float>], target: VPhoneFrameSurface,
         input: Input = .none, indices: [UInt16]? = nil, primitive: Primitive = .triangles,
         viewport: Viewport? = nil) throws {
        _ = try target.byteCount()
        let view = viewport ?? Viewport(x: 0, y: 0, width: target.width, height: target.height)
        guard view.x >= 0, view.y >= 0, view.width > 0, view.height > 0,
              view.x <= target.width - view.width, view.y <= target.height - view.height else {
            throw VPhoneT8110Error("Viewport exceeds the render target")
        }
        self.viewport = view
        let count = indices?.count ?? vertices.count
        guard target.isBGRA, (1 ... 192).contains(vertices.count), let triangles = primitive.triangleCount(count),
              target.width * target.height * triangles <= (16 << 20) else {
            throw VPhoneT8110Error("Triangle or raster budget exceeded")
        }
        if let indices, indices.contains(where: { Int($0) >= vertices.count }) {
            throw VPhoneT8110Error("Triangle index exceeds vertex range")
        }
        switch (program.operation, input) {
        case (.constant, .none): break
        case let (.interpolate, .colors(colors)) where colors.count == vertices.count:
            guard colors.allSatisfy({ c in (0 ..< 4).allSatisfy { (0 ... 1).contains(c[$0]) } }) else {
                throw VPhoneT8110Error("Expected normalized vertex colors")
            }
        case let (.read, .read(texture)):
            // read() uses absolute fragment coordinates, including the
            // origin. The validated viewport bounds every covered pixel.
            guard texture.surface.width >= view.x + view.width, texture.surface.height >= view.y + view.height else {
                throw VPhoneT8110Error("Texel fetch exceeds the source")
            }
        case let (.sample, .sample(coords, _, _)) where coords.count == vertices.count:
            guard coords.allSatisfy({ abs($0.x) <= 4096 && abs($0.y) <= 4096 }) else {
                throw VPhoneT8110Error("Expected finite, bounded texture coordinates")
            }
        default: throw VPhoneT8110Error("Geometry inputs do not match the shader interface")
        }
        self.input = input
        self.program = program
        self.vertices = vertices
        self.indices = indices
        self.primitive = primitive
        triangleCount = triangles
        self.target = target
        let lanes = program.lanes
        screen = try vertices.map { v in
            let x = v[lanes[0]], y = v[lanes[1]], z = v[lanes[2]], w = v[lanes[3]]
            guard x >= -1, x <= 1, y >= -1, y <= 1, z >= 0, z <= 1, w == 1,
                  let px = Int(exactly: (1 + x) * Float(view.width) * 0.5),
                  let py = Int(exactly: (1 - y) * Float(view.height) * 0.5) else {
                throw VPhoneT8110Error("Expected finite in-volume positions on the integral viewport grid")
            }
            return SIMD2((view.x + px) * 2, (view.y + py) * 2)
        }
    }

    func reference() -> Data {
        var result = Data(count: target.height * target.stride)
        rasterize(into: &result)
        return result
    }

    fileprivate func rasterize(into result: inout Data) {
        func bgra(_ c: SIMD4<Float>) -> SIMD4<Float> { SIMD4(c.z, c.y, c.x, c.w) * 255 }
        let constant: SIMD4<Float>
        if case let .constant(c) = program.operation { constant = bgra(c) }
        else { constant = .zero }
        let varyings = program.varyings
        var scratch = [Float](repeating: 0, count: program.color?.expressions.count ?? 0)
        typealias Point = SIMD2<Int>
        func edge(_ a: Point, _ b: Point, _ p: Point) -> Int {
            (b.x - a.x) * (p.y - a.y) - (b.y - a.y) * (p.x - a.x)
        }
        func inside(_ a: Point, _ b: Point, _ p: Point) -> Bool {
            let e = edge(a, b, p)
            return e > 0 || (e == 0 && (b.y < a.y || (a.y == b.y && b.x > a.x)))
        }
        result.withUnsafeMutableBytes { raw in
            let out = raw.bindMemory(to: UInt8.self)
            func vertex(_ index: Int) -> Int { indices.map { Int($0[index]) } ?? index }
            for triangle in 0 ..< triangleCount {
                let (ia, ib, ic) = primitive.corners(triangle)
                let i = vertex(ia), second = vertex(ib), third = vertex(ic)
                let a = screen[i]
                let area = edge(a, screen[second], screen[third])
                if area == 0 { continue }
                let j = area > 0 ? second : third, k = area > 0 ? third : second
                let b = screen[j], c = screen[k]
                let denominator = Float(abs(area))
                func shade(_ p: Point) -> SIMD4<Float> {
                    switch input {
                    case .none: return constant
                    case let .read(texture): return texture.texel(p.x / 2, p.y / 2)
                    case let .colors(colors):
                        let values = (colors[i] * Float(edge(b, c, p)) + colors[j] * Float(edge(c, a, p))
                                      + colors[k] * Float(edge(a, b, p))) / denominator
                        return bgra(SIMD4(values[varyings[0]], values[varyings[1]], values[varyings[2]], values[varyings[3]]))
                    case let .sample(coords, texture, sampler):
                        let uv = (coords[i] * Float(edge(b, c, p)) + coords[j] * Float(edge(c, a, p))
                                  + coords[k] * Float(edge(a, b, p))) / denominator
                        return texture.sample(SIMD2(uv[varyings[0]], uv[varyings[1]]), sampler: sampler)
                    }
                }
                for y in min(a.y, b.y, c.y) / 2 ..< max(a.y, b.y, c.y) / 2 {
                    for x in min(a.x, b.x, c.x) / 2 ..< max(a.x, b.x, c.x) / 2 {
                        let p = Point(2 * x + 1, 2 * y + 1)
                        if inside(a, b, p), inside(b, c, p), inside(c, a, p) {
                            let start = y * target.stride + x * 4
                            var pixel = shade(p)
                            if let color = program.color {
                                let rgba = SIMD4(pixel.z, pixel.y, pixel.x, pixel.w) / 255
                                pixel = bgra(color.evaluate(rgba, scratch: &scratch))
                            }
                            for channel in 0 ..< 4 {
                                out[start + channel] = UInt8(clamping: Int(pixel[channel].rounded(.toNearestOrEven)))
                            }
                        }
                    }
                }
            }
        }
    }
}
