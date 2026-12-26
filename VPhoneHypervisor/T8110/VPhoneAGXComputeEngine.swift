import Foundation
import Metal

/// One device, one translation policy. Cache keys are the entire program
/// bytes. The LRU holds neither a guest address nor any resource binding.
final class VPhoneAGXComputeEngine {
    struct Result {
        let values: [Float]
        let cacheHit: Bool
        let instructionCount: Int
    }

    private struct Entry {
        let code: Data
        let program: VPhoneAGXComputeProgram
        let pipeline: MTLComputePipelineState
    }

    private let renderer: VPhoneAGXRenderer
    private let capacity: Int
    private var entries: [Entry] = []
    var cachedPrograms: Int { entries.count }

    init(renderer: VPhoneAGXRenderer, capacity: Int = 64) {
        self.renderer = renderer
        self.capacity = min(max(capacity, 1), 256)
    }

    func execute(_ code: Data, input: [Float], threads: Int) throws -> Result {
        let entry: Entry
        let hit: Bool
        if let index = entries.firstIndex(where: { $0.code == code }) {
            entry = entries.remove(at: index)
            entries.append(entry)
            hit = true
        } else {
            let program = try VPhoneAGXComputeProgram(code: code)
            try program.validate(input, threads: threads)
            let options = MTLCompileOptions()
            options.mathMode = .safe
            let library = try renderer.device.makeLibrary(source: program.msl(), options: options)
            guard let function = library.makeFunction(name: "translated") else {
                throw VPhoneT8110Error("Missing translated compute entry point")
            }
            let pipeline = try renderer.device.makeComputePipelineState(function: function)
            entry = Entry(code: code, program: program, pipeline: pipeline)
            if entries.count == capacity { entries.removeFirst() }
            entries.append(entry)
            hit = false
        }
        try entry.program.validate(input, threads: threads)
        let values = try dispatch(entry.pipeline, input: input, threads: threads, outputWidth: entry.program.outputWidth)
        return Result(values: values, cacheHit: hit, instructionCount: entry.program.instructions.count)
    }

    /// Shared runner for our native MSL test oracle and translated pipelines.
    func dispatch(_ pipeline: MTLComputePipelineState, input: [Float], threads: Int, outputWidth: Int) throws -> [Float] {
        guard (1 ... (1 << 20)).contains(threads), [1, 4].contains(outputWidth),
              input.isEmpty || input.count == threads || input.count == threads * 4 else {
            throw VPhoneT8110Error("Invalid buffer dimensions")
        }
        let count = threads * outputWidth
        let device = renderer.device
        let source = input.isEmpty ? nil : input.withUnsafeBytes {
            device.makeBuffer(bytes: $0.baseAddress!, length: $0.count, options: .storageModeShared)
        }
        guard input.isEmpty || source != nil,
              let result = device.makeBuffer(length: count * MemoryLayout<Float>.stride, options: .storageModeShared),
              let command = renderer.queue.makeCommandBuffer(), let compute = command.makeComputeCommandEncoder() else {
            throw VPhoneT8110Error("Could not allocate Metal compute resources")
        }
        compute.setComputePipelineState(pipeline)
        if let source { compute.setBuffer(source, offset: 0, index: 0) }
        compute.setBuffer(result, offset: 0, index: source == nil ? 0 : 1)
        compute.dispatchThreads(MTLSize(width: threads, height: 1, depth: 1),
                                threadsPerThreadgroup: MTLSize(width: pipeline.threadExecutionWidth, height: 1, depth: 1))
        compute.endEncoding()
        command.commit()
        command.waitUntilCompleted()
        guard command.status == .completed else {
            throw VPhoneT8110Error("Compute dispatch failed: \(command.error?.localizedDescription ?? "unknown")")
        }
        let floats = result.contents().bindMemory(to: Float.self, capacity: count)
        return Array(UnsafeBufferPointer(start: floats, count: count))
    }
}

private extension VPhoneAGXComputeProgram {
    /// Values are emitted in definition order, preserving register reuse.
    /// All text substitutions are validated integer indices or literal bits.
    func msl() -> String {
        let input = inputWidth == 0 ? "" : "device const float *src [[buffer(0)]], "
        let binding = inputWidth == 0 ? 0 : 1
        var lines = [
            "#include <metal_stdlib>", "using namespace metal;",
            "kernel void translated(\(input)device float *dst [[buffer(\(binding))]], uint x [[thread_position_in_grid]]) {",
        ]
        for (i, operation) in expressions.enumerated() {
            let expr: String
            switch operation {
            case let .input(lane): expr = "src[x * \(inputWidth) + \(lane)]"
            case let .constant(value): expr = "as_type<float>(\(value.bitPattern)u)"
            case let .add(a, b): expr = "v\(a) + v\(b)"
            case let .multiply(a, b): expr = "v\(a) * v\(b)"
            case let .multiplyAdd(a, b, c): expr = "fma(v\(a), v\(b), v\(c))"
            }
            lines.append("    float v\(i) = \(expr);")
        }
        for (lane, value) in outputs.enumerated() {
            lines.append("    dst[x * \(outputWidth) + \(lane)] = v\(value);")
        }
        lines.append("}")
        return lines.joined(separator: "\n")
    }
}
