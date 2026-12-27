import CoreGraphics
import Foundation
import IOSurface
import ImageIO
import Metal
import UniformTypeIdentifiers

extension T8110Lab {
    struct BootDisplay: Encodable {
        let afk: VPhoneDCPAFK
        let progress: VPhoneDCPAFK.Progress
        let plane: VPhoneDCPPlane
        let previousPlane: VPhoneDCPPlane?
        let displayIRQ: VPhoneDCPDisplayIRQ?
        let checkedBytes: Int
        let submittedBuffers: [Int]
        let programmedBuffer: Int
        let submittedBytes: [Int]
        let replayedPlanes: [VPhoneDCPPlane]?
        let replayedBytes: Int?
        let displayTiming: VPhoneDCPBootCycle.HostTiming?
    }

    struct BootImage {
        let buffer: Int
        let pages: [Range<UInt64>]
        let pixels: Data
    }

    struct BootPlanes {
        let afk: VPhoneDCPAFK
        let progress: VPhoneDCPAFK.Progress
        let planes: [VPhoneDCPPlane]
        let displayIRQ: VPhoneDCPDisplayIRQ?
    }

    // The diagnostic guest has released its VM by this point. Reuse its
    // RAM in a separate DCP VM. A redraw replays immutable render inputs
    // at the layer requests, without publishing another guest completion.
    static func verifyBootDisplay(_ directory: URL, _ memory: VPhoneFrameMemory, _ images: [BootImage],
                                  displayIRQ: Bool = false, redraw: ((Int) throws -> Data)? = nil) throws -> BootDisplay {
        let pair = memory.buffers.count == 2
        guard memory.completion != nil, memory.graphicsCompletion?.count == 2,
              images.count == (redraw == nil ? memory.buffers.count : VPhoneDCPAFK.swapLimit),
              !displayIRQ || pair, redraw == nil || displayIRQ else {
            throw VPhoneT8110Error("Expected completed compute, TA and 3D work")
        }
        let buffers = images.suffix(memory.buffers.count)
        let frames = try VPhoneDCPBootFrame.bind(memory, buffers: buffers.map { ($0.buffer, $0.pages) })
        var cycle: VPhoneDCPBootCycle?
        var replay: VPhoneASCEntry.Redraw?
        if let redraw {
            let state = try VPhoneDCPBootCycle(memory, frames: frames, first: images[0].buffer)
            cycle = state
            replay = { index, active in
                guard images.indices.contains(index) else { throw VPhoneT8110Error("Extra DCP layer request") }
                let image = images[index]
                return try state.submit(index, buffer: image.buffer, pages: image.pages, expected: image.pixels,
                                        previous: active) { try redraw(index) }
            }
        }
        let mode: VPhoneASCEntry.Mode = cycle != nil ? .displayCycle :
            (displayIRQ ? .displayNew : (pair ? .secondNew : .swapStatus))
        let observation = try VPhoneASCEntry.run(VPhoneASCPreload.loadDCP(directory), mode: mode,
                                                 board: memory.bus.board, directory: directory, bootFrames: frames, redraw: replay)
        let result = try bootPlanes(observation, frames, displayIRQ: displayIRQ, cycle: cycle)
        let planes = result.planes
        if cycle != nil {
            for (i, image) in images.enumerated() {
                guard planes[i].firstAddress == memory.buffers[image.buffer].displayAddress,
                      planes[i].secondAddress == planes[i].firstAddress else {
                    throw VPhoneT8110Error("Unexpected DCP buffer at swap \(i + 1)")
                }
            }
            for image in buffers {
                guard try memory.scanout(expected: image.pages, buffer: image.buffer) == image.pixels else {
                    throw VPhoneT8110Error("Final disp0 bytes changed during DCP replay")
                }
            }
        } else {
            for i in frames.indices {
                let data = try i < planes.count ? frames[i].read(planes[i]) : frames[i].readSubmitted()
                guard data == images[i].pixels else { throw VPhoneT8110Error("DCP boot layer differs from rendered bytes") }
            }
        }
        let selected = planes.count - 1
        return BootDisplay(afk: result.afk, progress: result.progress, plane: planes[selected],
                           previousPlane: displayIRQ ? planes[selected - 1] : nil,
                           displayIRQ: result.displayIRQ, checkedBytes: images[selected].pixels.count,
                           submittedBuffers: images.map(\.buffer), programmedBuffer: images[selected].buffer,
                           submittedBytes: images.map { $0.pixels.count }, replayedPlanes: cycle == nil ? nil : planes,
                           replayedBytes: cycle.map { $0.checked * images[selected].pixels.count },
                           displayTiming: observation.displayTiming)
    }

    static func bootPlanes(_ observation: VPhoneFirmwareEntry.Observation, _ frames: [VPhoneDCPBootFrame],
                           displayIRQ: Bool, cycle: VPhoneDCPBootCycle?,
                           queries: VPhoneDCPLiveDisplay.Queries? = nil) throws -> BootPlanes {
        guard (1 ... 2).contains(frames.count) else { throw VPhoneT8110Error("Invalid DCP frame count") }
        let expected: VPhoneDCPAFK.Phase = switch queries {
        case .last, .resume, .wake, .redrawModes: .colorReply
        case .off: .queried
        case .redraw, nil: .endReply
        }
        let pair = frames.count == 2
        let count = cycle?.series.rawValue ?? frames.count
        guard observation.stop == "wait", observation.displayTiming?.withinBudget != false,
              observation.changedTextPages == 0, observation.logPaddingChanged == false,
              observation.toAP?.isEmpty == true, observation.pendingForIOP == 0,
              let afk = observation.afk, afk.phase == expected,
              afk.endResult == 0, afk.layerResult == 0,
              afk.layer == frames[(count - 1) % frames.count].layer,
              afk.previousSwap?.layer == (pair ? frames[(count - 2) % 2].layer : nil),
              let progress = observation.afkProgress, afk.drained(progress),
              let pipe = observation.pipe, let first = pipe.plane,
              (pipe.secondPlane != nil) == displayIRQ, (pipe.displayIRQ != nil) == displayIRQ,
              !displayIRQ || (pipe.secondTables?.complete == true && pipe.displayIRQ?.input == .bit10 &&
                              observation.dsi?.panel?.swapCommand == .sent && observation.performance?.returnNotification != nil) else {
            throw VPhoneT8110Error("Incomplete DCP frame submission \(observation.displayStop)")
        }
        // Compare each observed pair against its own frame in submission
        // order. The no-IRQ control only has the first pair of addresses.
        var planes = [first, pipe.secondPlane].compactMap { $0 } + pipe.updates.compactMap(\.plane)
        let initial = queries?.redraws == true ? 2 : count
        if queries?.redraws == true {
            let readsModes = queries == .redrawModes
            guard cycle != nil, count >= 3, afk.series.rawValue == initial, afk.redrawSeries?.rawValue == count,
                  Int(afk.sequence) == 12 + 3 * count + (readsModes ? 3 : 0),
                  (afk.redrawHPD != nil) == readsModes, (afk.redrawTiming != nil) == readsModes, (afk.redrawColor != nil) == readsModes,
                  afk.swapID == UInt32(count + 1), afk.wakeModeResult == 0,
                  let off = observation.beforeWake, off.offResult == 0, off.hpd == afk.finalHPD,
                  off.sleepTicks == observation.timerDelivery?.sleepTicks,
                  observation.dsi?.panel?.offCommand == .portZero, observation.smc?.sleepGP12?.notification == 0x80,
                  observation.performance?.offNotification == 1 << 61, observation.performance?.wakeNotification == 1 << 61,
                  pipe.wake?.modeComplete == true, let redraw = pipe.redraw, redraw.limit == count - initial,
                  redraw.tables?.complete == true, redraw.updates.count == redraw.limit - 1,
                  redraw.updates.allSatisfy({ $0.irq.commandReady && $0.tables?.complete == true }),
                  redraw.matches(afk.layer), observation.wakePerformance?.priorCount == redraw.limit - 1,
                  observation.wakePerformance?.returnNotification == 1 << 61,
                  count == 3 || observation.wakeDSI?.wakeSwapSent == true else {
                throw VPhoneT8110Error("Incomplete live DCP plane sequence after wake")
            }
            planes.append(redraw.plane)
            planes += redraw.updates.compactMap(\.plane)
        }
        if let cycle {
            guard let last = planes.last, planes.count == count, afk.priorCount + 1 == count,
                  pipe.updates.count == initial - 2,
                  pipe.updates.allSatisfy({ $0.irq.commandReady && $0.tables?.complete == true }),
                  observation.performance?.priorCount == initial - 1 else {
                throw VPhoneT8110Error("Incomplete DCP plane sequence")
            }
            try cycle.finish(last)
        }
        return BootPlanes(afk: afk, progress: progress, planes: planes, displayIRQ: pipe.displayIRQ)
    }

    struct ReferenceReport: Encodable {
        let device = "CPU"
        let origin: VPhoneFrameTrace.Origin
        let width, height, stride, pages: Int
        let scalarCompute: [VPhoneAGXDispatch.Report]
        let completion: VPhoneG14Completion.Report?
        let graphicsCompletion: [VPhoneG14Completion.Report]?
        let bootDisplay: BootDisplay?
    }

    static func reference(_ board: VPhoneD16Board, trace: VPhoneFrameTrace, png: URL, boot: URL?) throws -> ReferenceReport {
        let memory = try VPhoneFrameMemory(trace, board: board, reserveDisplayIPC: boot != nil)
        try memory.configureDisplay()
        let compute = try memory.runCompute { code, input, threads in
            (try VPhoneAGXComputeProgram(code: code).evaluate(input, threads: threads), false)
        }
        let work = try memory.prepare()
        let layout = work.input.target
        let frame = try memory.publish(work, bytes: work.input.reference())
        let bootDisplay = try boot.map {
            try verifyBootDisplay($0, memory, [BootImage(buffer: 0, pages: work.destination.ranges, pixels: frame)])
        }
        try savePNG(frame, layout, to: png)
        return ReferenceReport(origin: trace.origin, width: layout.width, height: layout.height,
                               stride: layout.stride, pages: work.destination.ranges.count, scalarCompute: compute,
                               completion: memory.completion, graphicsCompletion: memory.graphicsCompletion, bootDisplay: bootDisplay)
    }

    struct ReplayReport: Encodable {
        let guest: VPhoneD16Diagnostic.Result
        let origin: VPhoneFrameTrace.Origin
        let device: String
        let width, height, stride, pages: Int
        let computePasses, draws: Int
        let privateDraws, pipelineHits: Int
        let translatedCompute: [VPhoneAGXDispatch.Report]
        let completion: VPhoneG14Completion.Report?
        let maxReferenceError, maxExportError: Int
        let gpuMilliseconds: Double
        let bootDisplay: BootDisplay?
    }

    static func replay(_ board: VPhoneD16Board, trace: VPhoneFrameTrace, png: URL, present: Bool, boot: URL?) throws -> ReplayReport {
        let memory = try VPhoneFrameMemory(trace, board: board, reserveDisplayIPC: present || boot != nil)
        let renderer = try VPhoneAGXRenderer()
        let engine = VPhoneAGXComputeEngine(renderer: renderer)
        let compute: VPhoneAGXDispatch.Run = { code, input, threads in
            let result = try engine.execute(code, input: input, threads: threads)
            return (result.values, result.cacheHit)
        }
        let layout = trace.target
        var result: (frame: VPhoneAGXRenderer.Frame, error: Int, pages: [Range<UInt64>])?
        var output: (data: Data, stride: Int, error: Int)?
        func render() throws {
            let work = try memory.prepare()
            let frame = try renderer.render(work.input)
            let difference = try compare(frame.bytes, work.input.reference(), layout)
            guard difference <= 1 else {
                throw VPhoneT8110Error("Metal and CPU reference differ by \(difference) channel levels")
            }
            try memory.commit(work, bytes: frame.bytes)
            result = (frame, difference, work.destination.ranges)
        }
        func export(_ shape: VPhoneFrameSurface, _ display: Data) throws {
            guard let result else { throw VPhoneT8110Error("Scanout before render completion") }
            let renderedID = result.frame.surfaceID
            let surface = try renderer.export(result.frame, scanout: shape, address: trace.displayAddress, bytes: display)
            guard renderedID == IOSurfaceGetID(surface) else { throw VPhoneT8110Error("Unexpected scanout surface") }
            let bytes = try read(surface, layout)
            let difference = try compare(bytes, result.frame.bytes, layout)
            guard difference == 0 else { throw VPhoneT8110Error("IOSurface differs from the render target") }
            output = (bytes, IOSurfaceGetBytesPerRow(surface), difference)
        }
        let dcp = try present ? VPhoneDCPGuest(memory, render: render, sink: export) : nil
        let guest = try VPhoneD16Diagnostic.run(board, frame: memory, display: dcp, render: render, compute: compute)
        let translated = try guest.submittedCompute ?? memory.runCompute(compute)
        if !present {
            if result == nil { try render() }
            var surface = layout
            surface.address = trace.displayAddress
            guard let result else { throw VPhoneT8110Error("No completed render") }
            try export(surface, memory.scanout(expected: result.pages))
        }
        guard let result, let output else { throw VPhoneT8110Error("No display output") }
        let frame = result.frame
        let bootDisplay = try boot.map {
            try verifyBootDisplay($0, memory, [BootImage(buffer: 0, pages: result.pages, pixels: frame.bytes)])
        }
        try savePNG(output.data, layout, to: png)
        return ReplayReport(guest: guest, origin: trace.origin, device: renderer.device.name, width: layout.width,
                            height: layout.height, stride: output.stride, pages: result.pages.count,
                            computePasses: frame.computePasses, draws: frame.draws,
                            privateDraws: frame.privateDraws, pipelineHits: frame.pipelineHits, translatedCompute: translated,
                            completion: memory.completion, maxReferenceError: result.error,
                            maxExportError: output.error, gpuMilliseconds: frame.gpuSeconds * 1000, bootDisplay: bootDisplay)
    }

    static func compare(_ data: Data, _ expected: Data, _ shape: VPhoneFrameSurface) throws -> Int {
        guard try data.count == shape.byteCount(), data.count == expected.count else {
            throw VPhoneT8110Error("Inconsistent frame sizes")
        }
        return data.withUnsafeBytes { raw in
            expected.withUnsafeBytes { reference in
                let a = raw.bindMemory(to: UInt8.self), b = reference.bindMemory(to: UInt8.self)
                var maximum = 0
                for y in 0 ..< shape.height {
                    let start = y * shape.stride
                    for i in start ..< start + shape.width * 4 {
                        maximum = max(maximum, abs(Int(a[i]) - Int(b[i])))
                    }
                }
                return maximum
            }
        }
    }

    static func read(_ surface: IOSurface, _ shape: VPhoneFrameSurface) throws -> Data {
        let pitch = IOSurfaceGetBytesPerRow(surface)
        guard IOSurfaceGetWidth(surface) == shape.width, IOSurfaceGetHeight(surface) == shape.height,
              pitch >= shape.width * 4, IOSurfaceLock(surface, .readOnly, nil) == 0 else {
            throw VPhoneT8110Error("Unexpected IOSurface dimensions or lock failure")
        }
        defer { IOSurfaceUnlock(surface, .readOnly, nil) }
        let src = IOSurfaceGetBaseAddress(surface)
        var result = try Data(count: shape.byteCount())
        result.withUnsafeMutableBytes { bytes in
            for y in 0 ..< shape.height {
                (bytes.baseAddress! + y * shape.stride).copyMemory(from: src + y * pitch, byteCount: shape.width * 4)
            }
        }
        return result
    }

    private static func savePNG(_ data: Data, _ shape: VPhoneFrameSurface, to url: URL) throws {
        let buffer = NSMutableData()
        let bitmap = CGBitmapInfo.byteOrder32Little.union(CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue))
        guard let space = CGColorSpace(name: CGColorSpace.sRGB), let provider = CGDataProvider(data: data as CFData),
              let image = CGImage(width: shape.width, height: shape.height, bitsPerComponent: 8, bitsPerPixel: 32,
                                  bytesPerRow: shape.stride, space: space, bitmapInfo: bitmap, provider: provider,
                                  decode: nil, shouldInterpolate: false, intent: .defaultIntent),
              let destination = CGImageDestinationCreateWithData(buffer, UTType.png.identifier as CFString, 1, nil)
        else { throw VPhoneT8110Error("Could not create PNG") }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw VPhoneT8110Error("Could not encode PNG") }
        try (buffer as Data).write(to: url, options: .withoutOverwriting)
    }
}
