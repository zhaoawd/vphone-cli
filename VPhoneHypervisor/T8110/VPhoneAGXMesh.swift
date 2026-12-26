import Foundation

/// Non-indexed triangles in the clip volume, integer screen coordinates
/// and one sample per pixel. The scalar oracle applies the top-left rule.
struct VPhoneAGXMesh {
    let program: VPhoneAGXRenderProgram
    let vertices: [SIMD4<Float>]
    let target: VPhoneFrameSurface
    private let screen: [SIMD2<Int>]

    init(program: VPhoneAGXRenderProgram, vertices: [SIMD4<Float>], target: VPhoneFrameSurface) throws {
        _ = try target.byteCount()
        guard target.isBGRA, (3 ... 192).contains(vertices.count), vertices.count.isMultiple(of: 3),
              target.width * target.height * (vertices.count / 3) <= (16 << 20) else {
            throw VPhoneT8110Error("Triangle or raster budget exceeded")
        }
        self.program = program
        self.vertices = vertices
        self.target = target
        let lanes = program.lanes
        screen = try vertices.map { v in
            let x = v[lanes[0]], y = v[lanes[1]], z = v[lanes[2]], w = v[lanes[3]]
            guard x >= -1, x <= 1, y >= -1, y <= 1, z >= 0, z <= 1, w == 1,
                  let px = Int(exactly: (1 + x) * Float(target.width) * 0.5),
                  let py = Int(exactly: (1 - y) * Float(target.height) * 0.5) else {
                throw VPhoneT8110Error("Expected finite in-volume positions on the integral viewport grid")
            }
            return SIMD2(px * 2, py * 2)
        }
    }

    func reference() -> Data {
        let c = program.color
        let pixel = [c.z, c.y, c.x, c.w].map { UInt8(($0 * 255).rounded(.toNearestOrEven)) }
        var result = Data(count: target.height * target.stride)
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
            for i in stride(from: 0, to: screen.count, by: 3) {
                let a = screen[i]
                var b = screen[i + 1], c = screen[i + 2]
                let area = edge(a, b, c)
                if area == 0 { continue }
                if area < 0 { swap(&b, &c) }
                for y in min(a.y, b.y, c.y) / 2 ..< max(a.y, b.y, c.y) / 2 {
                    for x in min(a.x, b.x, c.x) / 2 ..< max(a.x, b.x, c.x) / 2 {
                        let p = Point(2 * x + 1, 2 * y + 1)
                        if inside(a, b, p), inside(b, c, p), inside(c, a, p) {
                            let start = y * target.stride + x * 4
                            for channel in 0 ..< 4 { out[start + channel] = pixel[channel] }
                        }
                    }
                }
            }
        }
        return result
    }
}
