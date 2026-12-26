import CoreGraphics
import Foundation
import IOSurface
import ImageIO
import Metal
import UniformTypeIdentifiers

extension T8110Lab {
    struct ReferenceReport: Encodable {
        let device = "CPU"
        let origin: VPhoneFrameTrace.Origin
        let width, height, stride, pages: Int
        let scalarCompute: [VPhoneAGXDispatch.Report]
        let completion: VPhoneG14Completion.Report?
    }

    static func reference(_ board: VPhoneD16Board, trace: VPhoneFrameTrace, png: URL) throws -> ReferenceReport {
        let memory = try VPhoneFrameMemory(trace, board: board)
        try memory.configureDisplay()
        let compute = try memory.runCompute { code, input, threads in
            (try VPhoneAGXComputeProgram(code: code).evaluate(input, threads: threads), false)
        }
        let work = try memory.prepare()
        let layout = work.input.target
        let frame = try memory.publish(work, bytes: work.input.reference())
        try savePNG(frame, layout, to: png)
        return ReferenceReport(origin: trace.origin, width: layout.width, height: layout.height,
                               stride: layout.stride, pages: work.destination.ranges.count, scalarCompute: compute,
                               completion: memory.completion)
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
    }

    static func replay(_ board: VPhoneD16Board, trace: VPhoneFrameTrace, png: URL) throws -> ReplayReport {
        let memory = try VPhoneFrameMemory(trace, board: board)
        let renderer = try VPhoneAGXRenderer()
        let engine = VPhoneAGXComputeEngine(renderer: renderer)
        let compute: VPhoneAGXDispatch.Run = { code, input, threads in
            let result = try engine.execute(code, input: input, threads: threads)
            return (result.values, result.cacheHit)
        }
        let guest = try VPhoneD16Diagnostic.run(board, frame: memory, compute: compute)
        let translated = try guest.submittedCompute ?? memory.runCompute(compute)
        let work = try memory.prepare()
        let frame = try renderer.render(work.input)
        let layout = work.input.target
        let expected = work.input.reference()
        let referenceError = try compare(frame.bytes, expected, layout)
        guard referenceError <= 1 else {
            throw VPhoneT8110Error("Metal and CPU reference differ by \(referenceError) channel levels")
        }
        let display = try memory.publish(work, bytes: frame.bytes)
        let texture = try renderer.upload(layout, display)
        guard let job = renderer.output.enqueue(texture, on: renderer.queue), let surface = job.copyCompletedSurface() else {
            throw VPhoneT8110Error("Failed to export the display surface")
        }
        let exported = try read(surface, layout)
        let exportError = try compare(exported, frame.bytes, layout)
        guard exportError == 0 else { throw VPhoneT8110Error("IOSurface differs from the render target") }
        try savePNG(exported, layout, to: png)
        return ReplayReport(guest: guest, origin: trace.origin, device: renderer.device.name, width: layout.width,
                            height: layout.height, stride: IOSurfaceGetBytesPerRow(surface), pages: work.destination.ranges.count,
                            computePasses: frame.computePasses, draws: frame.draws,
                            privateDraws: frame.privateDraws, pipelineHits: frame.pipelineHits, translatedCompute: translated,
                            completion: memory.completion, maxReferenceError: referenceError,
                            maxExportError: exportError, gpuMilliseconds: frame.gpuSeconds * 1000)
    }

    private static func compare(_ data: Data, _ expected: Data, _ shape: VPhoneFrameSurface) throws -> Int {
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

    private static func read(_ surface: IOSurface, _ shape: VPhoneFrameSurface) throws -> Data {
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
