import Foundation

/// Only straight-line, per-invocation arithmetic with a single contiguous
/// output. No guest address or caller-provided string reaches the Metal compiler.
struct VPhoneAGXComputeProgram {
    enum Expression {
        case input(Int)
        case constant(Float)
        case add(Int, Int)
        case multiply(Int, Int)
        case multiplyAdd(Int, Int, Int)
    }

    struct Instruction: Encodable {
        let offset: Int
        let size: Int
        let mnemonic: String
    }

    let inputWidth: Int
    let expressions: [Expression]
    let outputs: [Int]
    let instructions: [Instruction]
    var byteCount: Int { instructions.reduce(0) { $0 + $1.size } }
    var outputWidth: Int { outputs.count }

    init(code: Data) throws {
        guard (2 ... 4096).contains(code.count), code.count.isMultiple(of: 2) else {
            throw VPhoneT8110Error("Invalid AGX program length")
        }
        try self.init { offset, count in
            code.dropFirst(offset).prefix(count)
        }
        guard byteCount == code.count else { throw VPhoneT8110Error("Trailing instructions") }
    }

    /// USC supplies a start pointer and no length. Read only the bytes
    /// required for the next instruction, stopping at a validated stop.
    init(fetch: (Int, Int) throws -> Data) throws {
        var decoder = Decoder()
        try decoder.decode(fetch)
        inputWidth = decoder.inputWidth
        expressions = decoder.expressions
        outputs = decoder.outputs
        instructions = decoder.instructions
    }

    func validate(_ input: [Float], threads: Int) throws {
        guard (1 ... (1 << 20)).contains(threads), input.count == threads * inputWidth,
              expressions.count * threads <= (64 << 20), input.allSatisfy(\.isFinite) else {
            throw VPhoneT8110Error("Invalid compute dispatch size or input")
        }
    }

    func evaluate(_ input: [Float], threads: Int) throws -> [Float] {
        try validate(input, threads: threads)
        var values = [Float](repeating: 0, count: expressions.count)
        var result: [Float] = []
        result.reserveCapacity(threads * outputWidth)
        for thread in 0 ..< threads {
            for (i, expression) in expressions.enumerated() {
                switch expression {
                case let .input(component): values[i] = input[thread * inputWidth + component]
                case let .constant(v): values[i] = v
                case let .add(a, b): values[i] = values[a] + values[b]
                case let .multiply(a, b): values[i] = values[a] * values[b]
                case let .multiplyAdd(a, b, c): values[i] = values[c].addingProduct(values[a], values[b])
                }
            }
            for index in outputs { result.append(values[index]) }
        }
        return result
    }
}

private extension VPhoneAGXComputeProgram {
    struct Decoder {
        var inputWidth = 0
        var expressions: [Expression] = []
        var outputs: [Int] = []
        var instructions: [Instruction] = []
        private var values: [Int: Int] = [:]
        private var gridX: Int?
        private var waiting = false
        private var offset = 0
        private var word: UInt64 = 0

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
            guard (0 ..< 128).contains(register), register != gridX else { throw fault("Invalid destination") }
            values[register] = value
        }

        private func destination(_ high: Int) throws -> Int {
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

        private mutating func memory(store: Bool) throws {
            let register = bits(10, 6) | (bits(40, 2) << 6)
            let base = bits(16, 4) | (bits(36, 4) << 4)
            let index = bits(20, 4) | (bits(32, 4) << 4)
            let mask = bits(52, 4)
            let lanes = mask.nonzeroBitCount
            guard bits(7, 3) == 2, bits(24, 8) == 14, bits(44, 4) == 12, bits(48, 4) == 2,
                  bits(56, 8) == 0, register % 2 == 0, index % 2 == 0, index / 2 == gridX,
                  (mask == 1 && bits(42, 2) == 0) || (mask == 15 && bits(42, 2) == 2) else {
                throw fault("Unsupported device transfer, index or stride")
            }
            if store {
                guard base == (inputWidth > 0 ? 4 : 0) else { throw fault("Unexpected output binding") }
                for lane in 0 ..< lanes {
                    guard let value = values[register / 2 + lane] else { throw fault("Undefined store source") }
                    outputs.append(value)
                }
            } else {
                guard inputWidth == 0, base == 0 else { throw fault("Unexpected input binding") }
                inputWidth = lanes
                for lane in 0 ..< lanes {
                    let value = emit(.input(lane))
                    try assign(register / 2 + lane, value)
                }
                waiting = true
            }
        }

        mutating func decode(_ fetch: (Int, Int) throws -> Data) throws {
            while offset < 4096 {
                guard instructions.count < 256 else { throw fault("Instruction limit exceeded") }
                let first = try fetch(offset, 2)
                guard first.count == 2 else { throw fault("Truncated instruction") }
                let prefix = first.withUnsafeBytes { Int(UInt16(littleEndian: $0.loadUnaligned(as: UInt16.self))) }
                let opcode = prefix & 0x7F
                let extended = prefix & 0x8000 != 0
                let length: Int
                switch opcode {
                case 0x72: length = 4
                case 0x05, 0x45: length = 8
                case 0x38, 0x08: length = 2
                case 0x62, 0x7E: length = 6
                case 0x1A, 0x2A: length = extended ? 6 : 4
                case 0x3A: length = extended ? 8 : 6
                default: throw fault("Unsupported opcode 0x\(String(opcode, radix: 16))")
                }
                word = UInt64(prefix)
                if length > 2 {
                    let tail = try fetch(offset + 2, length - 2)
                    guard tail.count == length - 2 else { throw fault("Truncated instruction") }
                    for (i, byte) in tail.enumerated() { word |= UInt64(byte) << (16 + 8 * i) }
                }
                guard gridX != nil || opcode == 0x72, !waiting || opcode == 0x38,
                      outputs.isEmpty || opcode == 0x08 else { throw fault("Unexpected instruction order") }
                let name = try instruction(opcode, extended)
                instructions.append(Instruction(offset: offset, size: length, mnemonic: name))
                offset += length
                if opcode == 0x08 { return }
            }
            throw fault("Missing stop")
        }

        private mutating func instruction(_ opcode: Int, _ extended: Bool) throws -> String {
            switch opcode {
            case 0x72:
                guard !extended, gridX == nil, bits(16, 16) == 0x0410 else { throw fault("Unsupported special register") }
                gridX = try destination(28)
                return "get_sr"
            case 0x05, 0x45:
                try memory(store: opcode == 0x45)
                return opcode == 0x45 ? "device_store" : "device_load"
            case 0x38:
                guard word == 0x38, waiting else { throw fault("Unexpected wait group") }
                waiting = false
                return "wait"
            case 0x62:
                let value = Float(bitPattern: UInt32(word >> 16))
                guard !extended, value.isFinite else { throw fault("Unsupported immediate") }
                let dst = try destination(60)
                let index = emit(.constant(value))
                try assign(dst, index)
                return "mov_imm"
            case 0x1A, 0x2A, 0x3A:
                let fused = opcode == 0x3A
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
                    value = emit(opcode == 0x1A ? .multiply(a, b) : .add(a, b))
                }
                try assign(dst, value)
                return fused ? "fmadd" : (opcode == 0x1A ? "fmul" : "fadd")
            case 0x7E:
                guard !extended, bits(26, 2) == 2, bits(28, 10) == 0, bits(38, 2) == 2,
                      bits(40, 2) == 0, bits(46, 2) == 0 else { throw fault("Unsupported bit operation") }
                let dst = try destination(44)
                let index = try source(16, 42)
                try assign(dst, index)
                return "mov"
            case 0x08:
                guard word == 0x88, !outputs.isEmpty else { throw fault("Invalid stop or missing output") }
                return "stop"
            default: throw fault("Unsupported operation")
            }
        }
    }
}
