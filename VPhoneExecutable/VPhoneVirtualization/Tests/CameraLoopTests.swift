import AVFoundation
import VPhoneCoreKit

extension VPhoneCameraLiveTests {
    /// A one-second H.264 loop. Alternating dark and light halves distinguish
    /// a decoder restart from repeatedly publishing the last frame.
    static func writeLoop(to url: URL) async throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 160, AVVideoHeightKey: 90,
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: nil)
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? Failure("Cannot start H.264 writer") }
        writer.startSession(atSourceTime: .zero)
        for index in 0 ..< 15 {
            let deadline = ContinuousClock.now + .seconds(3)
            while !input.isReadyForMoreMediaData {
                guard ContinuousClock.now < deadline else { throw Failure("H.264 writer timed out") }
                try await Task.sleep(for: .milliseconds(5))
            }
            var buffer: CVPixelBuffer?
            guard CVPixelBufferCreate(nil, 160, 90, kCVPixelFormatType_32BGRA, nil, &buffer) == kCVReturnSuccess,
                  let buffer, CVPixelBufferLockBaseAddress(buffer, []) == kCVReturnSuccess else {
                throw Failure("Cannot allocate a test frame")
            }
            let shade: UInt32 = index < 7 ? 0xFF202020 : 0xFFDCDCDC
            let count = CVPixelBufferGetBytesPerRow(buffer) * CVPixelBufferGetHeight(buffer) / 4
            CVPixelBufferGetBaseAddress(buffer)!.initializeMemory(as: UInt32.self, repeating: shade, count: count)
            CVPixelBufferUnlockBaseAddress(buffer, [])
            guard adaptor.append(buffer, withPresentationTime: CMTime(value: Int64(index), timescale: 15)) else {
                throw writer.error ?? Failure("Cannot append test frame")
            }
        }
        input.markAsFinished()
        writer.endSession(atSourceTime: CMTime(value: 1, timescale: 1))
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? Failure("Cannot write test movie") }
    }

    /// The published frame and receipt can change between RPCs. Only count
    /// paired observations from one frame. Frozen snapshots never retry.
    func verifyLoop(generation: String, id: UUID) throws -> UInt64 {
        let start = ContinuousClock.now
        var first: Frame?
        var light: Bool?
        var changes = 0
        let path = VPHONE_VCAM_DIRECTORY + "/vphone-vcam-frame.shm"
        repeat {
            Thread.sleep(forTimeInterval: 0.08)
            guard let frames = try? snapshot(generation: generation, id: id),
                  frames[0].frame == frames[1].frame else { continue }
            let header = try read(path, as: vphone_vcam_shm_header_t.self)
            guard header.seq == frames[0].sequence else { continue }
            let center = Int(VPHONE_VCAM_SHM_HEADER_SIZE) + Int(header.height / 2) * Int(header.bytes_per_row) + Int(header.width / 2) * 4
            let file = try VPhoneControlSocket.rpc("files.read", params: [
                "path": path, "offset": center, "limit": 4, "binary": true,
            ], socketPath: socket, timeout: 5)
            let after = try read(path, as: vphone_vcam_shm_header_t.self)
            guard after.seq == header.seq else { continue }
            guard let encoded = file["content"] as? String, let bytes = Data(base64Encoded: encoded),
                  bytes.count == 4, bytes[0] < 80 || bytes[0] > 170 else { throw Failure("Unexpected clip pixel") }
            let nowLight = bytes[0] > 170
            if let light, nowLight != light { changes += 1 }
            light = nowLight
            if first == nil { first = frames[0] }
            if let first, changes >= 3, frames[0].frame >= first.frame + 15,
               ContinuousClock.now > start + .seconds(1) {
                print("Video copied by both cameras: \(first.frame) → \(frames[0].frame), \(changes) brightness changes")
                return frames[0].frame
            }
        } while ContinuousClock.now < start + .seconds(8)
        throw Failure("No verified loop in eight seconds (\(changes) brightness changes)")
    }
}
