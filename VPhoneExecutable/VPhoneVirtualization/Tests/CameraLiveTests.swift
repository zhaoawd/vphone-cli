import AppKit
import CoreImage.CIFilterBuiltins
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

    // CameraQRProbe updates the journal every 250 ms, even without a callback.
    // Use its clock and session so a paused or relaunched app cannot pass.
    struct Journal: Decodable {
        struct Event: Decodable, Equatable {
            let sessionID: String
            let type: String
            let stringValue: String
            let monotonicNs: UInt64

            enum CodingKeys: String, CodingKey {
                case sessionID = "session_id", type, stringValue = "string_value", monotonicNs = "monotonic_ns"
            }
        }
        let running: Bool
        let sessionID: String
        let monotonicNs: UInt64
        let events: [Event]

        enum CodingKeys: String, CodingKey {
            case sessionID = "session_id", monotonicNs = "monotonic_ns", running, events
        }
    }

    func journal(_ path: String) throws -> Journal {
        let file = try VPhoneControlSocket.rpc("files.read", params: ["path": path], socketPath: socket, timeout: 5)
        guard let json = file["content"] as? String, file["truncated"] as? Bool == false else {
            throw Failure("CameraQRProbe journal missing or truncated")
        }
        let value = try JSONDecoder().decode(Journal.self, from: Data(json.utf8))
        guard value.running else { throw Failure("Scanner is not running") }
        return value
    }

    func waitForCode(_ value: String, path: String) throws -> Journal {
        let deadline = ContinuousClock.now + .seconds(8)
        repeat {
            let result = try journal(path)
            if let event = result.events.last, event.sessionID == result.sessionID,
               event.type == "org.iso.QRCode", event.stringValue == value, event.monotonicNs <= result.monotonicNs {
                return result
            }
            Thread.sleep(forTimeInterval: 0.2)
        } while ContinuousClock.now < deadline
        throw Failure("CameraQRProbe did not report the test QR code")
    }

    func verify(source: URL, legacyHash: String?, qr: String?, directStop: Bool = false) throws {
        var journalPath: String?
        if qr != nil {
            let info = try VPhoneControlSocket.rpc("apps.info", params: ["bundle_id": "com.vphone.tests.duo-camera-qr"],
                                                  socketPath: socket, timeout: 5)
            guard let root = info["data_path"] as? String, root.hasPrefix("/") else {
                throw Failure("CameraQRProbe is not installed")
            }
            journalPath = root + "/Documents/journal.json"
        }
        let generation = UUID().uuidString
        let status = try request(["t": "camera_status", "generation": generation])
        guard status["streaming"] as? Bool == false, status["connected"] as? Bool == true else {
            throw Failure("Test requires a connected, idle camera")
        }
        var owner: String? = generation
        defer {
            if let owner { _ = try? request(["t": "camera_stop", "policy": "keep_last", "generation": owner]) }
        }
        let video = source.pathExtension == "mov"
        let presented = try request(["t": "camera_present", "role": qr == nil ? "test" : "qr", "fps": 15,
                                     "source": video ? "video" : "image",
                                     "generation": generation, "path": source.path])
        guard let initialID = presented["presentation_id"] as? String else { throw Failure("Missing initial ID") }
        if let legacyHash {
            try verifyLegacyStop(generation: generation, id: initialID, expectedHash: legacyHash)
            return
        }
        if video {
            guard presented["source"] as? String == "videoFile", let id = UUID(uuidString: initialID) else {
                throw Failure("A looping video presentation was not selected")
            }
            let last = try verifyLoop(generation: generation, id: id)
            if directStop {
                print("Stopping the video directly with keep_last")
                _ = try stopAndObserve(generation: generation, id: id, lastVideoFrame: last)
                owner = nil
                return
            }
            print("Replacing the video with a neutral frame before keep_last")
        }
        let before: Journal?
        if let qr, let journalPath {
            before = try waitForCode(qr, path: journalPath)
        } else {
            before = nil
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
        let copyTime = try stopAndObserve(generation: next, id: id)
        owner = nil
        if let before, let journalPath {
            let deadline = ContinuousClock.now + .seconds(2)
            guard before.monotonicNs <= copyTime else { throw Failure("Scanner and receipt clocks disagree") }
            repeat {
                let after = try journal(journalPath)
                guard after.sessionID == before.sessionID, after.events == before.events else {
                    throw Failure("Scanner session or callbacks changed after neutral stop")
                }
                if after.monotonicNs >= copyTime + 5_000_000_000 {
                    print("QR callback received, no further callbacks for \(after.monotonicNs - copyTime) ns after copy")
                    return
                }
                Thread.sleep(forTimeInterval: 0.2)
            } while ContinuousClock.now < deadline
            throw Failure("Scanner heartbeat did not advance for five seconds after neutral copy")
        }
    }

    func stopAndObserve(generation: String, id: UUID, lastVideoFrame: UInt64? = nil) throws -> UInt64 {
        let stopped = try request(["t": "camera_stop", "policy": "keep_last", "generation": generation,
                                   "presentation_id": id.uuidString])
        guard stopped["streaming"] as? Bool == false else { throw Failure("Camera still streaming") }
        let frames = try snapshot(generation: generation, id: id)
        let frozen = try VPhoneControlSocket.rpc("camera.receipt", params: [:], socketPath: socket, timeout: 5)
        guard let copyTime = frames.map(\.copiedAt).max(), frames[0].frame == frames[1].frame,
              frames[0].frame >= (lastVideoFrame ?? 0),
              frozen["presentation_id"] as? String == id.uuidString, frozen["generation"] as? String == generation,
              (frozen["libvcam_observed_frame_index"] as? NSNumber)?.uint64Value == frames[0].frame,
              (frozen["libvcam_observed_at_ns"] as? NSNumber)?.uint64Value == copyTime else {
            throw Failure("Frozen receipt differs from the two camera copies")
        }
        let start = ContinuousClock.now
        for _ in 0 ..< 5 {
            Thread.sleep(forTimeInterval: 1)
            guard try snapshot(generation: generation, id: id) == frames else { throw Failure("Frame changed after stop") }
        }
        print("Back \(frames[0]), Front \(frames[1]), unchanged for \(start.duration(to: .now))")
        return copyTime
    }

    static func main() async {
        do { try await run() } catch {
            FileHandle.standardError.write(Data("Camera regression failed: \(error)\n".utf8))
            exit(1)
        }
    }

    static func run() async throws {
        guard (2...3).contains(CommandLine.arguments.count) else {
            throw Failure("Pass an isolated VM's vphone.sock path and optionally --qr, --video or a legacy agent SHA-256")
        }
        let option = CommandLine.arguments.dropFirst(2).first
        if option == "--video" {
            let movie = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mov")
            defer { try? FileManager.default.removeItem(at: movie) }
            try await writeLoop(to: movie)
            let test = Self(socket: CommandLine.arguments[1])
            try test.verify(source: movie, legacyHash: nil, qr: nil)
            try test.verify(source: movie, legacyHash: nil, qr: nil, directStop: true)
            return
        }
        if let option, option != "--qr", !(option.utf8.count == 64 && option.allSatisfy(\.isHexDigit)) {
            throw Failure("Expected --video, --qr or a legacy agent SHA-256")
        }
        let qr = option == "--qr" ? UUID().uuidString : nil
        let image: CIImage
        if let qr {
            let generator = CIFilter.qrCodeGenerator()
            generator.message = Data(qr.utf8)
            guard let code = generator.outputImage else { throw Failure("Cannot generate QR code") }
            let padded = code.composited(over: CIImage(color: .white)).cropped(to: code.extent.insetBy(dx: -6, dy: -6))
            image = padded.transformed(by: CGAffineTransform(scaleX: 16, y: 16))
        } else {
            image = CIImage(color: .black).cropped(to: CGRect(x: 0, y: 0, width: 32, height: 32))
        }
        let source = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
        try CIContext().writePNGRepresentation(of: image, to: source, format: .RGBA8, colorSpace: CGColorSpaceCreateDeviceRGB())
        defer { try? FileManager.default.removeItem(at: source) }
        try Self(socket: CommandLine.arguments[1]).verify(source: source, legacyHash: qr == nil ? option : nil, qr: qr)
    }
}
