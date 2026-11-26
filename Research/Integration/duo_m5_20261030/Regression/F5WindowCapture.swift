import CoreImage
import Foundation
import ScreenCaptureKit

struct CaptureError: Error {
    let detail: String
    init(_ detail: String) { self.detail = detail }
}

// Write only frames of the selected VM window. Display time is the host
// mach_absolute_time supplied by WindowServer, distinct from callback time.
final class WindowFrames: NSObject, SCStreamOutput {
    let directory: URL
    let index: FileHandle
    let context = CIContext()
    let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    var timebase = mach_timebase_info_data_t()
    var count = 0
    var error: Error?

    init(directory: URL) throws {
        self.directory = directory
        let file = directory.appendingPathComponent("frames.tsv")
        try Data("display_ns\treceived_ns\tstatus\tfile\n".utf8).write(to: file)
        index = try FileHandle(forWritingTo: file)
        try index.seekToEnd()
        super.init()
        mach_timebase_info(&timebase)
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        guard error == nil, type == .screen, sample.isValid,
              let info = (CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false)
                as? [[SCStreamFrameInfo: Any]])?.first,
              let status = info[.status] as? Int,
              let tick = info[.displayTime] as? UInt64 else { return }
        let received = DispatchTime.now().uptimeNanoseconds
        let display = UInt64(Double(tick) * Double(timebase.numer) / Double(timebase.denom))
        do {
            var filename = ""
            if status == SCFrameStatus.complete.rawValue, let pixels = sample.imageBuffer {
                filename = "window-\(count).jpg"
                try context.writeJPEGRepresentation(of: CIImage(cvPixelBuffer: pixels),
                    to: directory.appendingPathComponent(filename), colorSpace: colorSpace)
                count += 1
            }
            try index.write(contentsOf: Data("\(display)\t\(received)\t\(status)\t\(filename)\n".utf8))
        } catch { self.error = error }
    }
}

@main
struct CaptureWindow {
    static func main() async throws {
        guard CommandLine.arguments.count == 5, let pid = Int32(CommandLine.arguments[1]), pid > 1,
              CGPreflightScreenCaptureAccess() else {
            throw CaptureError("Expected <verified VM pid> <new output directory> <stop file> <VM name> and screen capture access")
        }
        let directory = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
        let stop = CommandLine.arguments[3]
        guard !FileManager.default.fileExists(atPath: directory.path), !FileManager.default.fileExists(atPath: stop) else {
            throw CaptureError("Expected a fresh capture destination and stop file path")
        }
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        let titles = ["VPhone", CommandLine.arguments[4]]
        let windows = content.windows.filter {
            $0.owningApplication?.processID == pid && $0.windowLayer == 0 && titles.contains($0.title ?? "")
        }
        guard windows.count == 1, let window = windows.first, window.frame.width > 0, window.frame.height > 0 else {
            throw CaptureError("Expected one on-screen VPhone window for the verified VM process")
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        let writer = try WindowFrames(directory: directory)
        let config = SCStreamConfiguration()
        config.width = Int(window.frame.width.rounded())
        config.height = Int(window.frame.height.rounded())
        config.minimumFrameInterval = CMTime(value: 1, timescale: 60)
        config.showsCursor = false
        config.capturesAudio = false
        config.ignoreShadowsSingleWindow = true
        config.pixelFormat = kCVPixelFormatType_32BGRA
        let stream = SCStream(filter: SCContentFilter(desktopIndependentWindow: window), configuration: config, delegate: nil)
        let queue = DispatchQueue(label: "F5WindowCapture.frames")
        try stream.addStreamOutput(writer, type: .screen, sampleHandlerQueue: queue)
        try await stream.startCapture()
        let deadline = ContinuousClock.now + .seconds(110)
        while !FileManager.default.fileExists(atPath: stop), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(200))
        }
        try await stream.stopCapture()
        try queue.sync {
            try writer.index.close()
            if let error = writer.error { throw error }
            guard writer.count > 0, FileManager.default.fileExists(atPath: stop) else {
                throw CaptureError("Window capture incomplete")
            }
        }
    }
}
