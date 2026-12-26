import Foundation

/// Straight-line float32 operations shared by the G14P compute and fragment
/// decoders. The register map is local to a single instruction stream.
/// Expressions only refer to earlier, fully defined values.
struct VPhoneAGXALU {
    enum Expression: Equatable {
        case input(Int)
        case constant(Float)
        case add(Int, Int)
        case multiply(Int, Int)
        case multiplyAdd(Int, Int, Int)
        case saturate(Int)
    }

    private(set) var expressions: [Expression] = []
    private var values: [Int: Int] = [:]
    var reserved: Int?
    var offset = 0
    var word: UInt64 = 0

    static func size(_ prefix: UInt16) -> Int? {
        let extended = prefix & 0x8000 != 0
        switch prefix & 0x7F {
        case 0x62, 0x7E: return extended ? nil : 6
        case 0x1A, 0x2A, 0x5A, 0x6A: return extended ? 6 : 4
        case 0x3A, 0x7A: return extended ? 8 : 6
        default: return nil
        }
    }

    private func fault(_ reason: String) -> VPhoneT8110Error {
        VPhoneT8110Error("AGX +0x\(String(offset, radix: 16)): \(reason)")
    }

    private func bits(_ start: Int, _ width: Int) -> Int {
        Int((word >> start) & ((1 << width) - 1))
    }

    private mutating func emit(_ expression: Expression) -> Int {
        let i = expressions.count
        expressions.append(expression)
        return i
    }

    private mutating func assign(_ register: Int, _ value: Int) throws {
        guard (0 ..< 128).contains(register), register != reserved else { throw fault("Invalid destination") }
        values[register] = value
    }

    func destination(_ high: Int) throws -> Int {
        guard bits(8, 2) == 1 else { throw fault("Expected an aligned float32 destination") }
        return bits(10, 5) | (bits(high, 2) << 5)
    }

    private mutating func source(_ start: Int, _ high: Int) throws -> Int {
        let index = bits(start, 6) | (bits(high, 2) << 6)
        switch bits(start + 6, 4) {
        case 0:
            let exponent = (index >> 4) & 7
            let mantissa = index & 15
            let magnitude = exponent == 0 ? Float(mantissa) / 64 :
                Float(16 + mantissa) / Float(1 << (7 - exponent))
            return emit(.constant(index & 128 == 0 ? magnitude : -magnitude))
        case 9, 10, 11:
            guard index % 2 == 0, let value = values[index / 2] else { throw fault("Undefined float32 source") }
            return value
        default: throw fault("Unsupported source type")
        }
    }

    mutating func input(_ component: Int, at register: Int) throws {
        let index = emit(.input(component))
        try assign(register, index)
    }

    func output(at register: Int) throws -> Int {
        guard let value = values[register] else { throw fault("Undefined store source") }
        return value
    }

    mutating func execute() throws -> String {
        let opcode = Int(word & 0x7F)
        let extended = bits(15, 1) != 0
        switch opcode {
        case 0x62:
            let value = Float(bitPattern: UInt32(word >> 16))
            guard !extended, value.isFinite else { throw fault("Unsupported immediate") }
            let dst = try destination(60)
            let index = emit(.constant(value))
            try assign(dst, index)
            return "mov_imm"
        case 0x1A, 0x2A, 0x3A, 0x5A, 0x6A, 0x7A:
            // In our paired Xcode archives explicit saturate changes bit
            // six. Apply it before this definition feeds a later operand.
            let fused = opcode & 0x3F == 0x3A
            let multiply = opcode & 0x3F == 0x1A
            let clamp = opcode & 0x40 != 0
            guard bits(26, 2) == 0, bits(38, 2) == 0, bits(fused ? 62 : 46, 2) == 0 else {
                throw fault("Unsupported arithmetic modifiers")
            }
            let dst = try destination(fused ? 60 : 44)
            let a = try source(16, fused ? 58 : 42)
            let b = try source(28, fused ? 56 : 40)
            let value: Int
            if fused {
                guard bits(50, 4) == 0 else { throw fault("Unsupported multiply-add flags") }
                let c = try source(40, 54)
                value = emit(.multiplyAdd(a, b, c))
            } else {
                value = emit(multiply ? .multiply(a, b) : .add(a, b))
            }
            let result = clamp ? emit(.saturate(value)) : value
            try assign(dst, result)
            let name = fused ? "fmadd" : (multiply ? "fmul" : "fadd")
            return clamp ? name + ".sat" : name
        case 0x7E:
            guard !extended, bits(26, 2) == 2, bits(28, 10) == 0, bits(38, 2) == 2,
                  bits(40, 2) == 0, bits(46, 2) == 0 else { throw fault("Unsupported bit operation") }
            let dst = try destination(44)
            let index = try source(16, 42)
            try assign(dst, index)
            return "mov"
        default: throw fault("Unsupported floating-point operation")
        }
    }
}

extension Array where Element == VPhoneAGXALU.Expression {
    /// The caller allocates the scratch array once per dispatch or raster.
    func evaluate(into values: inout [Float], input: (Int) -> Float) {
        for (i, expression) in enumerated() {
            switch expression {
            case let .input(lane): values[i] = input(lane)
            case let .constant(value): values[i] = value
            case let .add(a, b): values[i] = values[a] + values[b]
            case let .multiply(a, b): values[i] = values[a] * values[b]
            case let .multiplyAdd(a, b, c): values[i] = values[c].addingProduct(values[a], values[b])
            case let .saturate(a): values[i] = Swift.min(1, Swift.max(0, values[a]))
            }
        }
    }

    func metalLines(input: (Int) -> String) -> [String] {
        enumerated().map { i, operation in
            let expression: String
            switch operation {
            case let .input(lane): expression = input(lane)
            case let .constant(value): expression = "as_type<float>(\(value.bitPattern)u)"
            case let .add(a, b): expression = "v\(a) + v\(b)"
            case let .multiply(a, b): expression = "v\(a) * v\(b)"
            case let .multiplyAdd(a, b, c): expression = "fma(v\(a), v\(b), v\(c))"
            case let .saturate(a): expression = "saturate(v\(a))"
            }
            return "    float v\(i) = \(expression);"
        }
    }
}
