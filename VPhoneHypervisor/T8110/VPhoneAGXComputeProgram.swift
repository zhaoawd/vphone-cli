import Foundation

/// Only straight-line, per-invocation arithmetic with a single contiguous
/// output. No guest address or caller-provided string reaches the Metal compiler.
struct VPhoneAGXComputeProgram {
    struct Instruction: Encodable {
        let offset: Int
        let size: Int
        let mnemonic: String
    }

    let inputWidth: Int
    let expressions: [VPhoneAGXALU.Expression]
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
        expressions = decoder.alu.expressions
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
            expressions.evaluate(into: &values) { input[thread * inputWidth + $0] }
            for index in outputs { result.append(values[index]) }
        }
        return result
    }
}

private extension VPhoneAGXComputeProgram {
    struct Decoder {
        var inputWidth = 0
        var alu = VPhoneAGXALU()
        var outputs: [Int] = []
        var instructions: [Instruction] = []
        private var waiting = false
        private var offset = 0
        private var word: UInt64 = 0

        private func fault(_ reason: String) -> VPhoneT8110Error {
            VPhoneT8110Error("AGX +0x\(String(offset, radix: 16)): \(reason)")
        }

        private mutating func memory() throws {
            guard let transfer = VPhoneAGXTransfer(word), transfer.index == alu.reserved, transfer.lanes != 2 else {
                throw fault("Unsupported device transfer, index or stride")
            }
            let (base, register, lanes) = (transfer.base, transfer.register, transfer.lanes)
            if transfer.store {
                guard base == (inputWidth > 0 ? 4 : 0) else { throw fault("Unexpected output binding") }
                for lane in 0 ..< lanes {
                    outputs.append(try alu.output(at: register + lane))
                }
            } else {
                guard inputWidth == 0, base == 0 else { throw fault("Unexpected input binding") }
                inputWidth = lanes
                for lane in 0 ..< lanes {
                    try alu.input(lane, at: register + lane)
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
                default:
                    guard let size = VPhoneAGXALU.size(UInt16(prefix)) else {
                        throw fault("Unsupported opcode 0x\(String(opcode, radix: 16))")
                    }
                    length = size
                }
                word = UInt64(prefix)
                if length > 2 {
                    let tail = try fetch(offset + 2, length - 2)
                    guard tail.count == length - 2 else { throw fault("Truncated instruction") }
                    for (i, byte) in tail.enumerated() { word |= UInt64(byte) << (16 + 8 * i) }
                }
                guard alu.reserved != nil || opcode == 0x72, !waiting || opcode == 0x38,
                      outputs.isEmpty || opcode == 0x08 else { throw fault("Unexpected instruction order") }
                alu.offset = offset
                alu.word = word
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
                guard !extended, alu.reserved == nil, word >> 16 == 0x0410 else { throw fault("Unsupported special register") }
                alu.reserved = try alu.destination(28)
                return "get_sr"
            case 0x05, 0x45:
                try memory()
                return opcode == 0x45 ? "device_store" : "device_load"
            case 0x38:
                guard word == 0x38, waiting else { throw fault("Unexpected wait group") }
                waiting = false
                return "wait"
            case 0x08:
                guard word == 0x88, !outputs.isEmpty else { throw fault("Invalid stop or missing output") }
                return "stop"
            default: return try alu.execute()
            }
        }
    }
}
