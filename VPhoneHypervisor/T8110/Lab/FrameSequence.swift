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
        let bufferVisits: [Int]
        let distinctSurfaces: Int
        let textureHits, textureUploads: Int
        let privateDraws, privateAllocations, privateReuses: Int
        let warmFrameMilliseconds, gpuMilliseconds: Times?
        let elapsedSeconds: Double
        let guest: VPhoneD16Diagnostic.Result
        let bootTiming: VPhoneDCPAFK.Timing?
        let bootDisplay: BootDisplay?
        let liveDisplay: VPhoneDCPLiveDisplay.Report?
    }

    /// Include DMA and display verification in the interval between swaps.
    /// Exclude the first draw and frames with extra scalar comparisons.
    static func runLoop(_ loop: VPhoneG14Loop, metal: Bool, boot: URL?, storage: VPhoneANSGuest?,
                        displayIRQ: Bool,
                        displayCycle: Bool, liveSeries: VPhoneDCPAFK.Series?,
                        queries: VPhoneDCPLiveDisplay.Queries?) throws -> SequenceReport {
        guard (boot == nil) == (loop.timing == nil) else { throw VPhoneT8110Error("Missing boot timing or firmware") }
        guard queries == nil || liveSeries?.rawValue == loop.count, queries?.requiresThirdFrame != true || loop.count >= 3 else {
            throw VPhoneT8110Error("Invalid DCP mode query sequence")
        }
        if let liveSeries {
            guard boot != nil, displayIRQ, !displayCycle, loop.count >= liveSeries.rawValue,
                  loop.memory.buffers.count == 2 else { throw VPhoneT8110Error("Invalid live DCP sequence") }
        }
        var live: VPhoneDCPLiveDisplay?
        defer { live?.stop() }
        let memory = loop.memory
        let layout = memory.trace.target
        let renderer = try metal ? VPhoneAGXRenderer() : nil
        let engine = renderer.map { VPhoneAGXComputeEngine(renderer: $0) }
        var presented = 0, comparisons = 0, error = 0, hits = 0, surfaces = 0
        var surfaceIDs = Set<IOSurfaceID>()
        var textureHits = 0, uploads = 0
        var privateDraws = 0, privateAllocations = 0, privateReuses = 0
        var previous: Data?
        var finalFrames = [BootImage]()
        var replayInputs = [VPhoneRenderInput]()
        let retained = displayCycle ? VPhoneDCPAFK.swapLimit : memory.buffers.count
        var visits = [Int](repeating: 0, count: memory.buffers.count)
        var rows = [Data]()
        var pending: (bytes: Data, frame: VPhoneAGXRenderer.Frame?)?
        var audited = false
        var warm = [Double](), gpu = [Double]()
        let start = DispatchTime.now().uptimeNanoseconds
        var last = start
        func render() throws {
            try autoreleasepool {
                guard pending == nil else { throw VPhoneT8110Error("Overlapping frame") }
                let buffer = presented % memory.buffers.count
                let submission = try memory.prepare(buffer: buffer)
                let bytes: Data
                var completed: VPhoneAGXRenderer.Frame?
                audited = false
                if let renderer {
                    let result = try renderer.render(submission.input)
                    completed = result
                    guard result.privateDraws == loop.drawsPerFrame,
                          result.pipelineHits == (presented > 0 ? loop.drawsPerFrame : 0) else {
                        throw VPhoneT8110Error("Inconsistent pipeline reuse")
                    }
                    privateDraws += result.privateDraws
                    hits += result.pipelineHits
                    textureHits += result.textureHits
                    uploads += result.textureUploads
                    privateAllocations += result.privateAllocations
                    privateReuses += result.privateReuses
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
                if boot != nil, loop.count - presented <= retained {
                    finalFrames.append(BootImage(buffer: buffer, pages: submission.destination.ranges, pixels: bytes))
                    if displayCycle { replayInputs.append(submission.input) }
                }
                pending = (bytes, completed)
            }
        }
        func display(_ shape: VPhoneFrameSurface, _ bytes: Data) throws {
            try autoreleasepool {
                let buffer = presented % memory.buffers.count
                let io = memory.buffers[buffer].displayAddress
                guard shape.address == io else { throw VPhoneT8110Error("Guest submitted the wrong framebuffer") }
                if let renderer, let frame = pending?.frame {
                    let renderedID = frame.surfaceID
                    let surface = try renderer.export(frame, scanout: shape, address: io, bytes: bytes)
                    guard renderedID == IOSurfaceGetID(surface), try read(surface, layout) == bytes else {
                        throw VPhoneT8110Error("Mismatch at IOSurface export \(presented + 1)")
                    }
                    surfaceIDs.insert(IOSurfaceGetID(surface))
                    surfaces += 1
                } else {
                    guard renderer == nil, shape.isBGRA,
                          shape.width == layout.width, shape.height == layout.height, shape.stride == layout.stride,
                          pending?.bytes == bytes else {
                        throw VPhoneT8110Error("Inconsistent scanout at frame \(presented + 1)")
                    }
                }
                // This row crosses all three moving triangles. Verify each
                // transition as well as periodic return to the same pixels.
                let offset = 400 * shape.stride + 402 * 4
                let row = bytes.subdata(in: offset ..< offset + 320 * 4)
                guard row != previous, presented < 64 || rows[presented % 64] == row else {
                    throw VPhoneT8110Error("Stale or unexpected pixels at frame \(presented + 1)")
                }
                if let liveSeries, let boot, let timing = loop.timing, loop.count - presented <= liveSeries.rawValue {
                    if live == nil {
                        live = try VPhoneDCPLiveDisplay(boot, firstFrame: presented + 1, series: liveSeries,
                                                        queries: queries, timing: timing)
                    }
                    try live?.present(frame: presented + 1, surface: shape, pixels: bytes)
                }
                if presented < 64 { rows.append(row) }
                previous = row
                visits[buffer] += 1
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
                if loop.frameCompute != nil, threads == 9 {
                    guard result.cacheHit,
                          try result.values == VPhoneAGXComputeProgram(code: code).evaluate(input, threads: threads) else {
                        throw VPhoneT8110Error("Unexpected Metal vertex dispatch")
                    }
                }
                return (result.values, result.cacheHit)
            }
            return (try VPhoneAGXComputeProgram(code: code).evaluate(input, threads: threads), false)
        }
        let result = try VPhoneD16Diagnostic.run(memory.bus.board, frame: memory, storage: storage,
                                                display: dcp, compute: compute)
        guard presented == loop.count, pending == nil else { throw VPhoneT8110Error("Missing frame") }
        let elapsed = Double(DispatchTime.now().uptimeNanoseconds - start) / 1e9
        // Only the last image from each buffer can still be resident.
        // Check those before installing the separate DCP DART tables.
        var displayReport: BootDisplay?
        if boot != nil {
            for frame in finalFrames.suffix(memory.buffers.count) {
                guard try memory.scanout(expected: frame.pages, buffer: frame.buffer) == frame.pixels else {
                    throw VPhoneT8110Error("Changed final display frame")
                }
            }
        }
        if let liveSeries {
            guard live?.report.replies.count == liveSeries.rawValue,
                  (live?.report.finalModes != nil) == (queries?.readsModes == true),
                  (live?.report.powerOff != nil) == (queries?.endsWithPowerReport == true),
                  (live?.report.replies.contains { $0.redraw != nil } == true) == (queries?.redraws == true),
                  (live?.report.finalModes?.redrawHeader != nil) == (queries == .redrawModes),
                  (live?.report.wake != nil) == (queries == .wake) else {
                throw VPhoneT8110Error("Missing live DCP replies")
            }
        } else if let boot {
            var redraw: ((Int) throws -> Data)?
            if displayCycle {
                guard replayInputs.count == retained else { throw VPhoneT8110Error("Missing DCP replay inputs") }
                redraw = { index in
                    try autoreleasepool {
                        if let renderer { return try renderer.render(replayInputs[index]).bytes }
                        return replayInputs[index].reference()
                    }
                }
            }
            displayReport = try verifyBootDisplay(boot, memory, finalFrames, displayIRQ: displayIRQ, redraw: redraw)
            guard displayReport?.afk.timing == loop.timing else {
                throw VPhoneT8110Error("DCP timing changed between setup and final submission")
            }
        }
        return SequenceReport(device: renderer?.device.name ?? "CPU", frames: presented, frameChanges: presented - 1,
                              comparisons: comparisons, maxReferenceError: error, pipelineHits: hits, surfaceChecks: surfaces,
                              bufferVisits: visits, distinctSurfaces: surfaceIDs.count,
                              textureHits: textureHits, textureUploads: uploads,
                              privateDraws: privateDraws, privateAllocations: privateAllocations, privateReuses: privateReuses,
                              warmFrameMilliseconds: Times(warm), gpuMilliseconds: Times(gpu),
                              elapsedSeconds: elapsed, guest: result, bootTiming: loop.timing, bootDisplay: displayReport,
                              liveDisplay: live?.report)
    }
}
