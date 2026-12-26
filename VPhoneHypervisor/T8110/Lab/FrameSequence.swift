import Foundation
import IOSurface
import Metal

extension T8110Lab {
    struct Times: Encodable {
        let samples: Int
        let p50, p95, p99, maximum: Double

        init?(_ values: [Double]) {
            let sorted = values.sorted()
            guard let largest = sorted.last else { return nil }
            func percentile(_ percent: Int) -> Double { sorted[(sorted.count * percent + 99) / 100 - 1] }
            samples = sorted.count
            p50 = percentile(50)
            p95 = percentile(95)
            p99 = percentile(99)
            maximum = largest
        }
    }

    struct SequenceReport: Encodable {
        let origin = "synthetic"
        let device: String
        let frames, frameChanges, comparisons, maxReferenceError, pipelineHits, surfaceChecks: Int
        let warmFrameMilliseconds, gpuMilliseconds: Times?
        let elapsedSeconds: Double
        let guest: VPhoneD16Diagnostic.Result
    }

    /// Include DMA and display verification in the interval between swaps.
    /// Exclude the first draw and frames with extra scalar comparisons.
    static func runLoop(_ loop: VPhoneG14Loop, metal: Bool) throws -> SequenceReport {
        let memory = loop.memory
        let layout = memory.trace.target
        let renderer = try metal ? VPhoneAGXRenderer() : nil
        let engine = renderer.map { VPhoneAGXComputeEngine(renderer: $0) }
        var presented = 0, comparisons = 0, error = 0, hits = 0, surfaces = 0
        var previous: Data?
        var rows = [Data]()
        var pending: Data?
        var audited = false
        var warm = [Double](), gpu = [Double]()
        let start = DispatchTime.now().uptimeNanoseconds
        var last = start
        func render() throws {
            try autoreleasepool {
                guard pending == nil else { throw VPhoneT8110Error("Overlapping frame") }
                let submission = try memory.prepare()
                let bytes: Data
                audited = false
                if let renderer {
                    let result = try renderer.render(submission.input)
                    guard result.privateDraws == 1, result.pipelineHits == (presented > 0 ? 1 : 0) else {
                        throw VPhoneT8110Error("Inconsistent pipeline reuse")
                    }
                    hits += result.pipelineHits
                    gpu.append(result.gpuSeconds * 1000)
                    bytes = result.bytes
                    if presented < 2 || presented.isMultiple(of: 64) || presented + 1 == loop.count {
                        audited = true
                        comparisons += 1
                        let diff = try compare(bytes, submission.input.reference(), layout)
                        guard diff <= 1 else { throw VPhoneT8110Error("Unexpected frame \(presented + 1) error \(diff)") }
                        error = max(error, diff)
                    }
                } else { bytes = submission.input.reference() }
                try memory.commit(submission, bytes: bytes)
                pending = bytes
            }
        }
        func display(_ shape: VPhoneFrameSurface, _ bytes: Data) throws {
            try autoreleasepool {
                guard shape.address == memory.trace.displayAddress, shape.width == layout.width,
                      shape.height == layout.height, shape.stride == layout.stride, pending == bytes else {
                    throw VPhoneT8110Error("Inconsistent scanout at frame \(presented + 1)")
                }
                if let renderer {
                    let texture = try renderer.upload(shape, bytes)
                    guard let job = renderer.output.enqueue(texture, on: renderer.queue),
                          let surface = job.copyCompletedSurface(), try read(surface, layout) == bytes else {
                        throw VPhoneT8110Error("Mismatch at IOSurface export \(presented + 1)")
                    }
                    surfaces += 1
                }
                // This row crosses all three moving triangles. Verify each
                // transition as well as periodic return to the same pixels.
                let offset = 400 * shape.stride + 402 * 4
                let row = bytes.subdata(in: offset ..< offset + 320 * 4)
                guard row != previous, presented < 64 || rows[presented % 64] == row else {
                    throw VPhoneT8110Error("Stale or unexpected pixels at frame \(presented + 1)")
                }
                if presented < 64 { rows.append(row) }
                previous = row
                pending = nil
                let now = DispatchTime.now().uptimeNanoseconds
                if presented != 0, !audited { warm.append(Double(now - last) / 1e6) }
                last = now
                presented += 1
            }
        }
        let dcp = try VPhoneDCPGuest(memory, loop: loop, render: render, sink: display)
        let compute: VPhoneAGXDispatch.Run = { code, input, threads in
            if let engine {
                let result = try engine.execute(code, input: input, threads: threads)
                return (result.values, result.cacheHit)
            }
            return (try VPhoneAGXComputeProgram(code: code).evaluate(input, threads: threads), false)
        }
        let result = try VPhoneD16Diagnostic.run(memory.bus.board, frame: memory, display: dcp, compute: compute)
        guard presented == loop.count, pending == nil else { throw VPhoneT8110Error("Missing frame") }
        return SequenceReport(device: renderer?.device.name ?? "CPU", frames: presented, frameChanges: presented - 1,
                              comparisons: comparisons, maxReferenceError: error, pipelineHits: hits, surfaceChecks: surfaces,
                              warmFrameMilliseconds: Times(warm), gpuMilliseconds: Times(gpu),
                              elapsedSeconds: Double(DispatchTime.now().uptimeNanoseconds - start) / 1e9, guest: result)
    }
}
