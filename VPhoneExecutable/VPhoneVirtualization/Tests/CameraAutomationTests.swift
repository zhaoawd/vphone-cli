import AppKit
import Foundation

// Only guest RPC and VSOCK connectivity are supplied by the fixture. The source
// selection, IDs, stop policies and receipt validation run in the host code.
@MainActor final class VPhoneGuestControl {
    var isConnected = true
    var guestCapabilities = ["vcam_receipt_v3"]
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

@main @MainActor enum CameraAutomationTests {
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

        control.replaceDuringRead = true
        let replaced = await automation.handle("camera_present", present)
        precondition(replaced["ok"] as? Bool == false && replaced["transport_receipt"] == nil)
        camera.disconnect()
        print("Camera present, status, retained frame, neutral overwrite, stale owner and replacement checks passed")
    }
}
