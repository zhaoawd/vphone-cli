import Foundation

/// Register inputs and tile outputs are float32 RGBA. Decode once per
/// program and keep scratch storage outside the per-pixel loop.
struct VPhoneAGXColorProgram: Equatable {
    let expressions: [VPhoneAGXALU.Expression]
    let outputs: [Int]

    init(_ alu: VPhoneAGXALU) throws {
        expressions = alu.expressions
        outputs = try (0 ..< 4).map { try alu.output(at: $0) }
        // Keep the scalar oracle finite even for repeated squaring. The
        // input is either an UNORM8 texel or an interpolated unit color.
        var bounds = [Float]()
        for expression in expressions {
            let bound: Float
            switch expression {
            case .input, .saturate: bound = 1
            case let .constant(value): bound = abs(value)
            case let .add(a, b): bound = bounds[a] + bounds[b]
            case let .multiply(a, b): bound = bounds[a] * bounds[b]
            case let .multiplyAdd(a, b, c): bound = bounds[c].addingProduct(bounds[a], bounds[b])
            }
            guard bound <= 65536 else { throw VPhoneT8110Error("Fragment arithmetic exceeds scalar range") }
            bounds.append(bound)
        }
    }

    func evaluate(_ rgba: SIMD4<Float>, scratch: inout [Float]) -> SIMD4<Float> {
        expressions.evaluate(into: &scratch) { rgba[$0] }
        var color = SIMD4<Float>.zero
        for i in 0 ..< 4 { color[i] = min(1, max(0, scratch[outputs[i]])) }
        return color
    }

    func metal(_ input: String) -> String {
        var lines = ["    float4 rgba = \(input);"]
        lines += expressions.metalLines { "rgba[\($0)]" }
        let lanes = outputs.map { "v\($0)" }.joined(separator: ", ")
        lines.append("    return float4(\(lanes));")
        return lines.joined(separator: "\n")
    }
}
