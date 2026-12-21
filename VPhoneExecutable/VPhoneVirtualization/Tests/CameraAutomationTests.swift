import AppKit
import Foundation
import Synchronization

// Only guest RPC and VSOCK connectivity are supplied by the fixture. The source
// selection, IDs, stop policies and receipt validation run in the host code.
@MainActor final class VPhoneGuestControl {
    var isConnected = true
    var guestCapabilities = ["vcam_receipt_v3", "vcam_dual_receipt_v3"]
    let camera: VPhoneCameraServer
    var copied = true
    var replaceDuringRead = false
    init(camera: VPhoneCameraServer) { self.camera = camera }

    func rpcAfterQueuedInput(_ method: String, params: [String: Any]) async throws -> [String: Any] {
        precondition(method == "camera.receipt" && params.isEmpty)
        let reply: [String: Any] = [
            "generation": camera.currentGeneration, "presentation_id": camera.presentationID,
            "vphoned_published_frame_index": 3, "vphoned_published_at_ns": 11,
            "libvcam_observed_frame_index": copied ? 2 : 0, "libvcam_observed_at_ns": copied ? 10 : 0,
        ]
        if replaceDuringRead {
            replaceDuringRead = false
            _ = camera.presentNeutral(generation: camera.currentGeneration, fps: 8)
        }
        return reply
    }
}

private final class PausedFrameProducer: VPhoneFrameProducer {
    let entered = Atomic(false)
    let resume = DispatchSemaphore(value: 0)

    func nextFrame() -> VPhoneCameraFrame? {
        entered.store(true, ordering: .releasing)
        precondition(resume.wait(timeout: .now() + 5) == .success)
        return VPhoneCameraFrame(width: 1, height: 1, bytesPerRow: 4, timestampNS: 1,
                                 pixels: Data(repeating: 255, count: 4))
    }
}

@main @MainActor enum CameraAutomationTests {
    static func stopDuringFrameProduction() async throws {
        var sockets: [Int32] = [-1, -1]
        precondition(socketpair(AF_UNIX, SOCK_STREAM, 0, &sockets) == 0)
        defer { close(sockets[0]); close(sockets[1]) }
        let camera = VPhoneCameraServer()
        camera.connectTestTransport()
        let producer = PausedFrameProducer()
        precondition(camera.presentTestProducer(producer, fd: sockets[0]))
        let deadline = ContinuousClock.now + .seconds(4)
        while !producer.entered.load(ordering: .acquiring) {
            precondition(ContinuousClock.now < deadline)
            try await Task.sleep(for: .milliseconds(5))
        }
        precondition(camera.stop(generation: "blocked"))
        producer.resume.signal()
        await camera.drainTestProducerQueue()
        var byte: UInt8 = 0
        precondition(recv(sockets[1], &byte, 1, MSG_DONTWAIT) == -1 && errno == EAGAIN,
                     "a stopped producer sent its decoded frame")
        camera.disconnect()
    }

    static func stopDuringSocketWrite() async throws {
        var sockets: [Int32] = [-1, -1]
        precondition(socketpair(AF_UNIX, SOCK_STREAM, 0, &sockets) == 0)
        defer { close(sockets[0]); close(sockets[1]) }
        var capacity: Int32 = 8192
        for (fd, option) in [(sockets[0], SO_SNDBUF), (sockets[1], SO_RCVBUF)] {
            precondition(setsockopt(fd, SOL_SOCKET, option, &capacity, socklen_t(MemoryLayout.size(ofValue: capacity))) == 0)
        }
        let camera = VPhoneCameraServer()
        camera.connectTestTransport()
        let producer = VPhoneNeutralFrameProducer(width: 1280, height: 720)
        precondition(camera.presentTestProducer(producer, fd: sockets[0]))
        let deadline = ContinuousClock.now + .seconds(4)
        var length: UInt32 = 0
        while recv(sockets[1], &length, 4, MSG_PEEK | MSG_DONTWAIT) != 4 {
            precondition(ContinuousClock.now < deadline, "frame prefix never arrived")
            try await Task.sleep(for: .milliseconds(5))
        }
        // The peer has consumed nothing and the frame exceeds both socket buffers.
        let frameSize = 4 + Int(UInt32(littleEndian: length))
        precondition(frameSize > 2 * Int(capacity))
        precondition(camera.stop(generation: "blocked"))
        var buffer = [UInt8](repeating: 0, count: 65536)
        var received = 0
        while true {
            let n = recv(sockets[1], &buffer, buffer.count, MSG_DONTWAIT)
            if n == 0 { break }
            if n > 0 {
                received += n
                precondition(received < frameSize, "stopped presentation completed a partial frame")
            } else {
                precondition(errno == EAGAIN && ContinuousClock.now < deadline, "partial stream stayed open")
                try await Task.sleep(for: .milliseconds(1))
            }
        }
        precondition(received >= 4)
        while camera.isConnected {
            precondition(ContinuousClock.now < deadline, "interrupted socket remained eligible for new frames")
            try await Task.sleep(for: .milliseconds(1))
        }
        await camera.drainTestProducerQueue()
        camera.disconnect()
    }

    static func main() async throws {
        let source = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
        let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 2, pixelsHigh: 2, bitsPerSample: 8,
                                      samplesPerPixel: 3, hasAlpha: false, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        try bitmap.representation(using: .png, properties: [:])!.write(to: source)
        defer { try? FileManager.default.removeItem(at: source) }

        let camera = VPhoneCameraServer()
        camera.connectTestTransport()
        let control = VPhoneGuestControl(camera: camera)
        let automation = VPhoneCameraAutomation(camera: camera, control: control)
        let present: [String: Any] = ["path": source.path, "role": "qr", "generation": "session", "fps": 8]
        let first = await automation.handle("camera_present", present)
        let id = first["presentation_id"] as! String
        let receipt = first["transport_receipt"] as! [String: Any]
        precondition(first["ok"] as? Bool == true && first["role"] as? String == "qr" && first["protocol_version"] as? Int == 3)
        precondition(receipt["semantics"] as? String == "presentation_frame_copied" && receipt["presentation_id"] as? String == id)
        let owner: [String: Any] = ["generation": "session", "presentation_id": id]
        let status = await automation.handle("camera_status", owner)
        precondition(status["ok"] as? Bool == true && status["transport_receipt"] != nil)
        let stale = await automation.handle("camera_stop", ["generation": "other"])
        precondition(stale["ok"] as? Bool == false && camera.presentationID == id)
        let stopped = await automation.handle("camera_stop", owner)
        precondition(stopped["ok"] as? Bool == true && stopped["streaming"] as? Bool == false && stopped["role"] as? String == "qr")

        control.copied = false
        let missing = await automation.handle("camera_present", present)
        precondition(missing["ok"] as? Bool == false && missing["transport_receipt"] == nil)
        control.copied = true
        let neutral = await automation.handle("camera_stop", ["generation": "session", "policy": "neutral"])
        precondition(neutral["ok"] as? Bool == true && neutral["role"] as? String == "neutral")
        precondition(neutral["generation"] as? String != "session" && neutral["transport_receipt"] != nil)

        // Keep the confirmed presentation alive while the guest loses dual-camera support.
        let generation = neutral["generation"] as! String
        let presentationID = neutral["presentation_id"] as! String
        control.guestCapabilities = ["vcam_receipt_v3"]
        let legacyStatus = await automation.handle("camera_status", ["generation": generation, "presentation_id": presentationID])
        precondition(legacyStatus["ok"] as? Bool == true && legacyStatus["matches_requested"] as? Bool == true)
        precondition(legacyStatus["transport_receipt"] == nil, "legacy Back-only receipt accepted")
        let notOwner = "generation or presentation does not own camera source"
        for (requestedGeneration, requestedID, expectedError) in [
            ("session", presentationID, notOwner),
            (generation, id, notOwner),
            (generation, presentationID, "neutral stop requires dual-camera copy receipts"),
        ] {
            let rejected = await automation.handle("camera_stop", [
                "generation": requestedGeneration, "presentation_id": requestedID, "policy": "neutral",
            ])
            precondition(rejected["ok"] as? Bool == false && rejected["error"] as? String == expectedError)
            precondition(camera.isStreaming && camera.currentGeneration == generation && camera.presentationID == presentationID)
        }
        let legacyPresent = await automation.handle("camera_present", present)
        precondition(legacyPresent["ok"] as? Bool == false && camera.presentationID == presentationID)
        control.guestCapabilities.append("vcam_dual_receipt_v3")

        control.replaceDuringRead = true
        let replaced = await automation.handle("camera_present", present)
        precondition(replaced["ok"] as? Bool == false && replaced["transport_receipt"] == nil)

        // Lease watchdog: invalid TTLs rejected without disturbing active stream.
        for badTTL: Any in [true, "1000", 50, 0, 3_600_001, 150.5] {
            var badPresent = present
            badPresent["lease_ttl_ms"] = badTTL
            let rejected = await automation.handle("camera_present", badPresent)
            precondition(rejected["ok"] as? Bool == false && (rejected["error"] as? String)?.contains("lease_ttl_ms") == true)
        }

        // Lease watchdog: QR presentation expires -> scrubs to neutral -> stops streaming & clears mayRetainQR.
        var leasedPresent = present
        leasedPresent["generation"] = "leased"
        leasedPresent["lease_ttl_ms"] = 120
        let leased = await automation.handle("camera_present", leasedPresent)
        precondition(leased["ok"] as? Bool == true && leased["lease_active"] as? Bool == true && leased["lease_ttl_ms"] as? Int == 120)
        // Renew lease once via camera_status before expiry.
        let leasedID = leased["presentation_id"] as! String
        let renewed = await automation.handle("camera_status", ["generation": "leased", "presentation_id": leasedID, "lease_ttl_ms": 150])
        precondition(renewed["ok"] as? Bool == true && renewed["lease_active"] as? Bool == true && renewed["lease_ttl_ms"] as? Int == 150)
        // Wait for lease expiration + neutral copy confirmation + stopStreaming.
        let leaseDeadline = ContinuousClock.now + .seconds(3)
        while camera.isStreaming || camera.hostStatus(generation: "leased")["lease_expired"] as? Bool != true {
            precondition(ContinuousClock.now < leaseDeadline, "camera lease did not expire and scrub to neutral")
            try await Task.sleep(for: .milliseconds(20))
        }
        let afterExpiry = camera.hostStatus(generation: "leased")
        precondition(afterExpiry["streaming"] as? Bool == false, "expired lease kept streaming active")
        precondition(afterExpiry["role"] as? String == "neutral", "expired QR lease failed to scrub to neutral")
        precondition(afterExpiry["lease_active"] as? Bool == false && afterExpiry["lease_expired"] as? Bool == true)

        camera.disconnect()
        try await stopDuringFrameProduction()
        try await stopDuringSocketWrite()
        print("Camera presentation, dual-camera receipts, lease watchdog, legacy guests, and cancellation during decode and socket writes passed")
    }
}
