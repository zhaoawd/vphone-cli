// Read the animation drawn by f5-motion.zsh in existing native PNGs and MOV samples.
// The number identifies page content. Several compositor commits may contain the same tick.
import AVFoundation
import CoreImage
import Foundation
import ImageIO
import Vision

struct TrialReport: Decodable {
    let name: String
    let repeatedMovieLuma: [Repetition]
}

struct Repetition: Decodable {
    struct Sample: Decodable { let file: String }
    let start, end: Double
    let containedGuestRequests, containedOutgoingRequests: [Sample]
}

struct Reading: Encodable {
    let source: String
    let pts: Double?
    let tick: Int?
}

struct TickReceipt: Encodable {
    let pts: Double
    let tick: Int
}

struct Alignment: Decodable { let movieZeroAfterSamplerOriginMs: Double }
struct Clock: Decodable { let epoch_ms_at_monotonic_zero: Double }

struct Interval: Encodable {
    let trial: String
    let start, end: Double
    let samples: [Reading]
    let pageReceipts: [TickReceipt]
}

struct Report: Decodable { let trials: [TrialReport] }
struct Timing: Decodable {
    struct Frame: Decodable { let pts: Double }
    let samples: [Frame]
}

struct ReplayError: Error { let detail: String
    init(_ detail: String) { self.detail = detail }
}

func nativeImage(_ url: URL) throws -> CGImage {
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
          let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
        throw ReplayError("Unreadable PNG: " + url.path)
    }
    return image
}

func pageTick(_ image: CGImage, known: Set<Int>, windowReference: Bool = false) throws -> Int? {
    // The fixture paints a 100-unit green bar on a 400-unit canvas, shifted
    // horizontally by (tick % 17) * 17. Check it independently of the digits.
    let side = 128
    // WindowServer's color-managed JPEG measured (139,207,174).
    // The guest PNG and MOV use the original canvas fill (112,212,173).
    let color = windowReference ? (139, 207, 174) : (112, 212, 173)
    var rgba = [UInt8](repeating: 0, count: side * side * 4)
    let bar = try rgba.withUnsafeMutableBytes { bytes -> (left: Int, width: Int)? in
        guard let ctx = CGContext(data: bytes.baseAddress, width: side, height: side,
                                  bitsPerComponent: 8, bytesPerRow: side * 4,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue |
                                      CGBitmapInfo.byteOrder32Big.rawValue) else {
            throw ReplayError("Cannot sample animation colors")
        }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
        let pixels = bytes.bindMemory(to: UInt8.self)
        var rows = [(left: Int, width: Int)]()
        for y in 35..<90 {
            var first: Int?, last = 0, count = 0
            for x in 0..<side {
                let i = 4 * (y * side + x)
                if abs(Int(pixels[i]) - color.0) < 23 && abs(Int(pixels[i+1]) - color.1) < 23 &&
                    abs(Int(pixels[i+2]) - color.2) < 23 {
                    first = first ?? x
                    last = x
                    count += 1
                }
            }
            if let first, (23...34).contains(count), last - first + 1 == count { rows.append((first, count)) }
        }
        guard rows.count >= 8, let first = rows.first,
              rows.allSatisfy({ abs($0.left - first.left) <= 2 && abs($0.width - first.width) <= 2 }) else { return nil }
        return rows[rows.count / 2]
    }
    guard let bar else { return nil }
    let request = VNRecognizeTextRequest()
    request.usesLanguageCorrection = false
    request.recognitionLevel = .accurate
    request.regionOfInterest = CGRect(x: 0.04, y: 0.04, width: 0.64, height: 0.43)
    try VNImageRequestHandler(cgImage: image).perform([request])
    // Resampling can exclude a partially covered pixel at either edge of the bar.
    let values = (request.results ?? []).compactMap { observation -> Int? in
        guard let candidate = observation.topCandidates(1).first, candidate.confidence >= 0.8,
              let value = Int(candidate.string), String(value) == candidate.string, known.contains(value),
              Double(bar.left) >= Double(value % 17) * 0.17 * Double(bar.width - 1) - 1,
              Double(bar.left) <= Double(value % 17) * 0.17 * Double(bar.width + 2) + 1.5 else { return nil }
        return value
    }
    return values.count == 1 ? values[0] : nil
}

@main
struct AnimationReplay {
    static func main() async throws {
        guard CommandLine.arguments.count >= 2 else { throw ReplayError("Expected <round-1> [--include-closes] [--report file] [--window-references] [reference.png ...]") }
        let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        var referencePaths = CommandLine.arguments.dropFirst(2)
        let includeCloses = referencePaths.first == "--include-closes"
        if includeCloses { referencePaths = referencePaths.dropFirst() }
        var reportURL = root.appendingPathComponent("source-report.json")
        if referencePaths.first == "--report" {
            referencePaths = referencePaths.dropFirst()
            guard let reportPath = referencePaths.first else { throw ReplayError("Missing interval report path") }
            reportURL = URL(fileURLWithPath: reportPath)
            referencePaths = referencePaths.dropFirst()
        }
        let windowReferences = referencePaths.first == "--window-references"
        if windowReferences { referencePaths = referencePaths.dropFirst() }
        func decode<T: Decodable>(_ type: T.Type, _ path: String) throws -> T {
            try JSONDecoder().decode(type, from: Data(contentsOf: root.appendingPathComponent(path)))
        }
        let ticks = try String(contentsOf: root.appendingPathComponent("motion/ticks.tsv"), encoding: .utf8)
        let alignment = try decode(Alignment.self, "movie-alignment.json")
        let clock = try decode(Clock.self, "motion/samples/clock.json")
        let movieZeroEpochMs = clock.epoch_ms_at_monotonic_zero + alignment.movieZeroAfterSamplerOriginMs
        let receipts = try ticks.split(separator: "\n").map { line in
            let fields = line.split(separator: "\t")
            guard fields.count == 2, let ms = Int64(fields[0]), let tick = Int(fields[1]), tick >= 0 else {
                throw ReplayError("Invalid tick log")
            }
            return TickReceipt(pts: (Double(ms) - movieZeroEpochMs) / 1000, tick: tick)
        }
        let known = Set(receipts.map(\.tick))
        guard !known.isEmpty else { throw ReplayError("Empty tick log") }
        let trials = try JSONDecoder().decode(Report.self, from: Data(contentsOf: reportURL)).trials
        let frames = try decode(Timing.self, "movie-timing.json").samples
        func movieIndices(_ r: Repetition) throws -> ClosedRange<Int> {
            guard let first = frames.firstIndex(where: { abs($0.pts-r.start) <= 0.000001 }),
                  let last = frames.firstIndex(where: { abs($0.pts-r.end) <= 0.000001 }), first <= last else {
                throw ReplayError("Missing MOV interval boundary")
            }
            return first...min(last + 3, frames.count - 1)
        }
        let selected = trials.filter { $0.name.hasSuffix("-open") || (includeCloses && $0.name.hasSuffix("-closed")) }
        let wanted = try Set(selected.flatMap { try $0.repeatedMovieLuma.flatMap { try Array(movieIndices($0)) } })
        let asset = AVURLAsset(url: root.appendingPathComponent("recording.mov"))
        guard let track = try await asset.loadTracks(withMediaType: .video).first else {
            throw ReplayError("Missing MOV video track")
        }
        let reader = try AVAssetReader(asset: asset)
        let video = AVAssetReaderTrackOutput(track: track, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
        ])
        reader.add(video)
        guard reader.startReading() else { throw reader.error ?? ReplayError("Cannot decode MOV") }
        let context = CIContext()
        var movieTicks = [Int: Int]()
        var count = 0
        while let buffer = video.copyNextSampleBuffer() {
            let pts = CMSampleBufferGetPresentationTimeStamp(buffer).seconds
            guard count < frames.count, abs(pts - frames[count].pts) <= 0.000001 else {
                throw ReplayError("MOV PTS disagrees with archived sample at index \(count)")
            }
            if wanted.contains(count) {
                guard let buffer = CMSampleBufferGetImageBuffer(buffer) else { throw ReplayError("Missing MOV pixels") }
                let raw = CIImage(cvPixelBuffer: buffer)
                let factor = min(1, 640 / raw.extent.width)
                let small = raw.transformed(by: CGAffineTransform(scaleX: factor, y: factor))
                guard let image = context.createCGImage(small, from: small.extent) else { throw ReplayError("Cannot render sample") }
                movieTicks[count] = try pageTick(image, known: known)
            }
            count += 1
        }
        guard reader.status == .completed, count == frames.count else { throw reader.error ?? ReplayError("Incomplete MOV") }
        var result = [Interval]()
        for trial in selected {
            let folder = root.appendingPathComponent("motion/samples/" + trial.name)
            for repetition in trial.repeatedMovieLuma {
                var samples = [Reading]()
                for (group, label) in [(repetition.containedGuestRequests, "target"), (repetition.containedOutgoingRequests, "outgoing")] {
                    for sample in group {
                        let tick = try pageTick(nativeImage(folder.appendingPathComponent(sample.file)), known: known)
                        samples.append(Reading(source: label + "/" + sample.file, pts: nil, tick: tick))
                    }
                }
                for i in try movieIndices(repetition) {
                    let pts = frames[i].pts
                    samples.append(Reading(source: pts > repetition.end ? "movie_after" : "movie", pts: pts, tick: movieTicks[i]))
                }
                // The server logs Date.now() to whole milliseconds. Keep receipts away from either boundary.
                let inside = receipts.filter { $0.pts > repetition.start + 0.002 && $0.pts < repetition.end - 0.002 }
                result.append(Interval(trial: trial.name, start: repetition.start, end: repetition.end,
                                       samples: samples, pageReceipts: inside))
            }
        }
        struct Output: Encodable { let intervals: [Interval]; let references: [Reading] }
        let references = try referencePaths.map { path in
            let url = URL(fileURLWithPath: path)
            return Reading(source: url.lastPathComponent, pts: nil,
                           tick: try pageTick(nativeImage(url), known: known, windowReference: windowReferences))
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        print(String(decoding: try encoder.encode(Output(intervals: result, references: references)), as: UTF8.self))
    }
}
