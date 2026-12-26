import Foundation

/// A decoded, one-dimensional compute operation. Only the shader bytes and
/// resources live in UAT here. No native Apple work-packet layout is implied.
struct VPhoneAGXDispatch: Codable {
    var programAddress: UInt64
    var byteCount: Int
    var inputAddress: UInt64?
    var outputAddress: UInt64
    var threads: Int

    struct Report: Encodable {
        let byteCount, threads, instructions, outputBytes: Int
        let cacheHit: Bool
    }

    typealias Run = (Data, [Float], Int) throws -> (values: [Float], cacheHit: Bool)

    func execute(_ gpu: VPhoneDMA, protecting scanout: VPhoneDMA.Mapping, commands: [VPhoneDMA.Mapping],
                 budget: inout Int, run: Run) throws -> Report {
        guard (1 ... (1 << 20)).contains(threads), (2 ... 4096).contains(byteCount),
              programAddress.isMultiple(of: 2) else { throw VPhoneT8110Error("Invalid dispatch range") }
        let shader = try gpu.capture(at: programAddress, count: byteCount)
        let code = shader.data
        var inputs = commands + [scanout, shader.mapping]
        let program = try VPhoneAGXComputeProgram(code: code)
        let cost = threads * program.expressions.count
        guard cost <= budget, outputAddress.isMultiple(of: UInt64(4 * program.outputWidth)) else {
            throw VPhoneT8110Error("Compute budget exceeded or misaligned output")
        }
        budget -= cost
        let input: [Float]
        if let address = inputAddress {
            guard program.inputWidth > 0, address.isMultiple(of: UInt64(4 * program.inputWidth)) else {
                throw VPhoneT8110Error("Unexpected or misaligned input")
            }
            let buffer = try gpu.capture(at: address, count: threads * 4 * program.inputWidth)
            inputs.append(buffer.mapping)
            input = buffer.data.withUnsafeBytes { raw in
                stride(from: 0, to: raw.count, by: 4).map { raw.loadUnaligned(fromByteOffset: $0, as: Float.self) }
            }
        } else {
            input = []
        }
        let length = threads * 4 * program.outputWidth
        let destination = try gpu.destination(at: outputAddress, count: length, protecting: inputs)
        let page = UInt64(VPhoneDeviceRAM.pageSize)
        let controls = Set(commands.flatMap(\.ranges).map { $0.lowerBound & ~(page - 1) })
        guard !destination.ranges.contains(where: { controls.contains($0.lowerBound & ~(page - 1)) }) else {
            throw VPhoneT8110Error("Dispatch output aliases command memory")
        }
        let reference = try program.evaluate(input, threads: threads)
        let output = try run(code, input, threads)
        guard output.values == reference, output.values.allSatisfy(\.isFinite) else {
            throw VPhoneT8110Error("Translated computation differs from scalar reference or is non-finite")
        }
        let bytes = output.values.withUnsafeBytes { Data($0) }
        for mapping in inputs { try mapping.validate() }
        try destination.commit(bytes)
        guard try gpu.capture(at: outputAddress, count: length).data == bytes else {
            throw VPhoneT8110Error("Compute output changed after UAT writeback")
        }
        return Report(byteCount: byteCount, threads: threads, instructions: program.instructions.count,
                      outputBytes: length, cacheHit: output.cacheHit)
    }
}
