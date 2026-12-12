import AppKit
import VPhoneCoreKit

/// Run on an idle test VM. Compare the public receipt with both guest memory
/// records after freezing the neutral presentation, then watch for late frames.
@main
struct VPhoneCameraLiveTests {
    typealias Reply = [String: Any]

    struct Failure: Error, CustomStringConvertible {
        let description: String
        init(_ message: String) { description = message }
    }

    let socket: String

    func request(_ message: Reply) throws -> Reply {
        var message = message
        message["screen"] = false
        guard let response = VPhoneControlSocket.send(message, socketPath: socket, timeout: 10) else {
            throw Failure("No reply for \(message["t"] ?? "?")")
        }
        guard response["ok"] as? Bool == true, let result = response["result"] as? Reply else {
            throw Failure("\(message["t"] ?? "?") failed: \(response["error"] ?? "invalid reply")")
        }
        return result
    }

    func read<T: BitwiseCopyable>(_ path: String, as type: T.Type) throws -> T {
        let size = MemoryLayout<T>.size
        let file = try VPhoneControlSocket.rpc("files.read", params: ["path": path, "binary": true, "limit": size],
                                              socketPath: socket, timeout: 5)
        guard let encoded = file["content"] as? String, let bytes = Data(base64Encoded: encoded), bytes.count == size else {
            throw Failure("Invalid header at \(path)")
        }
        return bytes.withUnsafeBytes { $0.loadUnaligned(as: type) }
    }

    struct Frame: Equatable {
        let sequence: UInt64
        let frame: UInt64
        let copiedAt: UInt64
    }

    func snapshot(generation: String, id: UUID) throws -> [Frame] {
        return try ["", "-front"].map { suffix in
            let published = VPHONE_VCAM_DIRECTORY + "/vphone-vcam-frame\(suffix).shm"
            let observed = VPHONE_VCAM_DIRECTORY + "/vphone-vcam-observe\(suffix).shm"
            let header = try read(published, as: vphone_vcam_shm_header_t.self)
            let copy = try read(observed, as: vphone_vcam_observe_header_t.self)
            let expected = Array(generation.utf8) + [0]
            guard header.seq > 0, header.seq.isMultiple(of: 2), copy.seq > 0, copy.seq.isMultiple(of: 2),
                  UUID(uuid: header.presentation_id) == id, UUID(uuid: copy.presentation_id) == id,
                  withUnsafeBytes(of: header.generation, { $0.starts(with: expected) }),
                  withUnsafeBytes(of: copy.observed_generation, { $0.starts(with: expected) }),
                  header.frame_index > 0, header.frame_index == copy.observed_frame_index,
                  copy.observed_at_ns > 0 else {
                throw Failure("Publication and copy did not agree at \(published)")
            }
            return Frame(sequence: header.seq, frame: header.frame_index, copiedAt: copy.observed_at_ns)
        }
    }

    // A cold start on a legacy guest cannot create the presentation we need
    // to test stop ownership. Keep the source alive while the test VM updates.
    func verifyLegacyStop(generation: String, id: String, expectedHash: String) throws {
        let owner = ["generation": generation, "presentation_id": id]
        print("Waiting for the test VM to report the legacy guest build")
        fflush(nil)
        let deadline = ContinuousClock.now + .seconds(90)
        while ContinuousClock.now < deadline {
            Thread.sleep(forTimeInterval: 0.5)
            guard let flags = VPhoneControlSocket.send(["t": "capabilities"], socketPath: socket),
                  flags["guest_connected"] as? Bool == true,
                  let capabilities = flags["guest_capabilities"] as? [String],
                  capabilities.contains("vcam_receipt_v3"), !capabilities.contains("vcam_dual_receipt_v3"),
                  let info = try? VPhoneControlSocket.rpc("device.info", params: [:], socketPath: socket, timeout: 5),
                  (info["agent"] as? Reply)?["binary_hash"] as? String == expectedHash else { continue }
            let status = try request(owner.merging(["t": "camera_status"]) { _, new in new })
            guard status["connected"] as? Bool == true else { continue }
            guard status["streaming"] as? Bool == true, status["matches_requested"] as? Bool == true,
                  status["presentation_id"] as? String == id, status["transport_receipt"] == nil else {
                throw Failure("Legacy guest lost ownership or supplied an accepted receipt")
            }
            let stop = owner.merging(["t": "camera_stop", "policy": "neutral"]) { _, new in new }
            let reply = VPhoneControlSocket.send(stop, socketPath: socket)
            let after = try request(owner.merging(["t": "camera_status"]) { _, new in new })
            guard reply?["ok"] as? Bool == false, let error = reply?["error"] as? String,
                  error == "neutral stop requires dual-camera copy receipts",
                  after["matches_requested"] as? Bool == true, after["streaming"] as? Bool == true,
                  after["presentation_id"] as? String == id else {
                throw Failure("Expected a dual-camera receipt refusal with ownership intact, got \(String(describing: reply))")
            }
            print("Legacy guest \(expectedHash) kept the active presentation and refused neutral stop: \(error)")
            return
        }
        throw Failure("Timed out waiting for the legacy guest")
    }

    func verify(source: URL, legacyHash: String?) throws {
        let generation = UUID().uuidString
        let status = try request(["t": "camera_status", "generation": generation])
        guard status["streaming"] as? Bool == false, status["connected"] as? Bool == true else {
            throw Failure("Test requires a connected, idle camera")
        }
        var owner: String? = generation
        defer {
            if let owner { _ = try? request(["t": "camera_stop", "policy": "keep_last", "generation": owner]) }
        }
        let presented = try request(["t": "camera_present", "role": "test", "fps": 15,
                                     "generation": generation, "path": source.path])
        guard let initialID = presented["presentation_id"] as? String else { throw Failure("Missing initial ID") }
        if let legacyHash {
            try verifyLegacyStop(generation: generation, id: initialID, expectedHash: legacyHash)
            return
        }
        let neutral = try request(["t": "camera_stop", "policy": "neutral", "generation": generation,
                                   "presentation_id": initialID])
        guard let next = neutral["generation"] as? String, next != generation else { throw Failure("No new generation") }
        owner = next
        guard let rawID = neutral["presentation_id"] as? String, let id = UUID(uuidString: rawID), rawID != initialID,
              let receipt = neutral["transport_receipt"] as? Reply,
              receipt["presentation_id"] as? String == rawID, receipt["generation"] as? String == next,
              receipt["semantics"] as? String == "presentation_frame_copied" else {
            throw Failure("Neutral frame has no matching transport receipt")
        }
        let stopped = try request(["t": "camera_stop", "policy": "keep_last", "generation": next,
                                   "presentation_id": rawID])
        guard stopped["streaming"] as? Bool == false else { throw Failure("Camera still streaming") }
        owner = nil
        let frames = try snapshot(generation: next, id: id)
        let frozen = try VPhoneControlSocket.rpc("camera.receipt", params: [:], socketPath: socket, timeout: 5)
        guard frozen["presentation_id"] as? String == rawID, frozen["generation"] as? String == next,
              (frozen["libvcam_observed_frame_index"] as? NSNumber)?.uint64Value == frames[0].frame,
              (frozen["libvcam_observed_at_ns"] as? NSNumber)?.uint64Value == frames.map(\.copiedAt).max() else {
            throw Failure("Frozen receipt differs from the two camera copies")
        }
        let start = ContinuousClock.now
        for _ in 0 ..< 5 {
            Thread.sleep(forTimeInterval: 1)
            guard try snapshot(generation: next, id: id) == frames else { throw Failure("Frame changed after stop") }
        }
        print("Back \(frames[0]), Front \(frames[1]), unchanged for \(start.duration(to: .now))")
    }

    static func main() {
        do { try run() } catch {
            FileHandle.standardError.write(Data("Camera regression failed: \(error)\n".utf8))
            exit(1)
        }
    }

    static func run() throws {
        guard (2...3).contains(CommandLine.arguments.count) else {
            throw Failure("Pass an isolated VM's vphone.sock path and optionally a legacy agent SHA-256")
        }
        let image = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 32, pixelsHigh: 32, bitsPerSample: 8,
                                     samplesPerPixel: 3, hasAlpha: false, isPlanar: false, colorSpaceName: .deviceRGB,
                                     bytesPerRow: 0, bitsPerPixel: 0)!
        memset(image.bitmapData!, 0, image.bytesPerRow * image.pixelsHigh)
        let source = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
        try image.representation(using: .png, properties: [:])!.write(to: source, options: .withoutOverwriting)
        defer { try? FileManager.default.removeItem(at: source) }
        try Self(socket: CommandLine.arguments[1]).verify(source: source, legacyHash: CommandLine.arguments.dropFirst(2).first)
    }
}
