typealias VPhoneHostAutomationServer = FixtureServer

extension FixtureServer {
    nonisolated static let maximumRequestLength = 1 << 20
    nonisolated static let clientQueue = DispatchQueue(label: "socket-fixture", attributes: .concurrent)

    // Substitute only the terminal and the RPC response. The server reads,
    // dispatches, writes and closes the socket using its production methods.
    nonisolated static func relayShell(
        _ fd: Int32, request: [String: Any], typedAhead: Data, controller: FixtureServer?
    ) {
        write(typedAhead, to: fd)
        close(fd)
    }

    func handleExtendedCommand(type: String, json: [String: Any]) async throws -> [String: Any] {
        dispatchedSocketRequests += 1
        guard type == "large-reply" else {
            return Self.makeReply(ok: false, error: "unknown fixture request")
        }
        return Self.makeReply(ok: true, result: ["content": String(repeating: "x", count: 1 << 20)])
    }

    enum ClientAction { case readReply, expireInput, endInput, disconnectDuringReply, disconnectImmediately }

    nonisolated func exchange(_ input: String, _ action: ClientAction = .readReply) throws -> Data {
        var fds: [Int32] = [-1, -1]
        guard socketpair(AF_UNIX, SOCK_STREAM, 0, &fds) == 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        let client = FileHandle(fileDescriptor: fds[0], closeOnDealloc: true)
        let serverFD = fds[1]
        precondition(fcntl(serverFD, F_SETNOSIGPIPE, 1) != -1)
        if action == .expireInput {
            var timeout = timeval(tv_sec: 0, tv_usec: 250_000)
            precondition(setsockopt(serverFD, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout.size(ofValue: timeout))) == 0)
        }
        if action == .disconnectDuringReply {
            var size: Int32 = 4096
            precondition(setsockopt(serverFD, SOL_SOCKET, SO_SNDBUF, &size, socklen_t(MemoryLayout.size(ofValue: size))) == 0)
        }
        Self.clientQueue.async { Self.serveClient(serverFD, controller: self) }
        try client.write(contentsOf: Data(input.utf8))
        if action == .endInput { precondition(shutdown(client.fileDescriptor, SHUT_WR) == 0) }
        if action == .disconnectImmediately {
            usleep(40_000)
            try client.close()
            return Data()
        }
        if action == .disconnectDuringReply {
            let prefix = try client.read(upToCount: 32) ?? Data()
            try client.close()
            return prefix
        }
        return try client.readToEnd() ?? Data()
    }
}

@main @MainActor enum AutomationScreenshotTests {
    static func frame(width: Int, height: Int, texturedRows: Int = 0) -> CGImage {
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8,
            bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue,
        )!
        context.setFillColor(red: 0, green: 0, blue: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
        context.fill(CGRect(x: 1, y: 0, width: 1, height: height))
        // A deterministic noisy strip keeps the full-size panel PNG above 1 MiB.
        let words = context.data!.assumingMemoryBound(to: UInt32.self)
        var value: UInt32 = 0x1a2b3c4d
        for row in 0..<min(height, texturedRows) {
            for x in 0..<width {
                value ^= value << 13
                value ^= value >> 17
                value ^= value << 5
                words[row * (context.bytesPerRow / 4) + x] = value
            }
        }
        return context.makeImage()!
    }

    static func jpegData(for image: CGImage) -> Data {
        NSBitmapImageRep(cgImage: image).representation(using: .jpeg, properties: [.compressionFactor: 0.5])!
    }

    static func pixels(_ image: CGImage) -> Data {
        let context = CGContext(
            data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
            bytesPerRow: image.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue,
        )!
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return Data(bytes: context.data!, count: image.width * image.height * 4)
    }

    static func decodeImage(_ data: Data) -> (image: CGImage, type: String) {
        let source = CGImageSourceCreateWithData(data as CFData, nil)!
        let type = CGImageSourceGetType(source)! as String
        return (CGImageSourceCreateImageAtIndex(source, 0, nil)!, type)
    }

    static func decodeFile(_ path: String) -> (image: CGImage, type: String) {
        let data = try! Data(contentsOf: URL(fileURLWithPath: path))
        return decodeImage(data)
    }

    static func decodePreview(_ reply: [String: Any]) -> (width: Int, height: Int, type: String) {
        let encoded = reply["image"] as! String
        let decoded = decodeImage(Data(base64Encoded: encoded)!)
        return (decoded.image.width, decoded.image.height, decoded.type)
    }

    static func verifyCoordinateContract(
        reply: [String: Any],
        expectedWidth: Int,
        expectedHeight: Int,
        expectedDisplayID: Int?,
        expectedPointScale: Int?,
        savedPath: String?,
        expectedFileType: String?,
    ) {
        precondition(reply["ok"] as? Bool == true)
        let result = reply["result"] as! [String: Any]
        if reply["request_id"] == nil { precondition(result["capture"] == nil) }
        let screen = result["screen"] as! [String: Any]
        let width = screen["width"] as! Int
        let height = screen["height"] as! Int
        let scale = screen["scale"] as! Int
        precondition(width == expectedWidth && height == expectedHeight)
        precondition(scale == FixtureServer.compactScale)
        precondition(screen["display_id"] as? Int == expectedDisplayID)
        precondition(screen["point_scale"] as? Int == expectedPointScale)

        let preview = decodePreview(reply)
        precondition(preview.type == "public.jpeg")
        precondition(preview.width == width / scale && preview.height == height / scale)

        if let savedPath {
            precondition(reply["path"] as? String == savedPath)
            let saved = decodeFile(savedPath)
            precondition(saved.image.width == width && saved.image.height == height)
            if let expectedFileType {
                precondition(saved.type == expectedFileType)
            }
        } else {
            precondition(reply["path"] == nil)
        }
    }

    @discardableResult
    static func verifyEvidence(
        _ reply: [String: Any], source: String, verified: Bool, lossless: Bool,
        orientation: Int = 0, fallback: String? = nil,
    ) -> [String: Any] {
        precondition(reply["request_id"] as? String == "shot")
        let result = reply["result"] as! [String: Any]
        let screen = result["screen"] as! [String: Any]
        let capture = result["capture"] as! [String: Any]
        precondition(UUID(uuidString: capture["capture_id"] as! String) != nil)
        precondition(capture["clock"] as? String == "host_system_uptime")
        let start = capture["started_at_ms"] as! Double
        let end = capture["finished_at_ms"] as! Double
        precondition(start >= 0 && start <= end && end <= ProcessInfo.processInfo.systemUptime * 1000)
        precondition(capture["source"] as? String == source && capture["source_verified"] as? Bool == verified)
        precondition(capture["orientation_degrees"] as? Int == orientation)
        precondition(capture["display_id"] as? Int == screen["display_id"] as? Int)
        precondition(capture["point_scale"] as? Double == screen["point_scale"] as? Double)
        precondition(capture["lossless"] as? Bool == lossless)
        precondition(capture["fallback_reason"] as? String == fallback)
        precondition(capture["base64"] == nil && capture["frame_id"] == nil)
        if source != "display.capture_active" { precondition(capture["guest_render"] == nil) }
        return capture
    }

    static func makeMetrics(
        displayID: Int,
        pointScale: Int,
        panelWidth: Int,
        panelHeight: Int,
        displayedWidth: Int,
        displayedHeight: Int,
    ) -> [String: Any] {
        let reference: [String: Any] = [
            "x": 0, "y": 0,
            "width": panelWidth / pointScale, "height": panelHeight / pointScale,
        ]
        let bounds: [String: Any] = [
            "x": 0, "y": 0,
            "width": displayedWidth / pointScale, "height": displayedHeight / pointScale,
        ]
        return [
            "available": true,
            "source": "frontboard_default_main",
            "display_id": displayID,
            "point_scale": pointScale,
            "bounds": bounds,
            "reference_bounds": reference,
        ]
    }

    static func makeActiveMode(
        displayID: Int,
        pointScale: Int,
        panelWidth: Int,
        panelHeight: Int,
        orientation: String = "rot0",
    ) -> [String: Any] {
        [
            "displayId": displayID,
            "displayType": 0,
            "pointScale": pointScale,
            "isExternal": false,
            "isCloning": false,
            "isCloned": false,
            "currentOrientation": orientation,
            "bounds": "NSRect: {{0, 0}, {\(panelWidth), \(panelHeight)}}",
            "current_mode": ["width": panelWidth, "height": panelHeight],
        ]
    }

    static func main() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: dir) }

        let innerFixture = CommandLine.arguments.contains("--duo-inner")
        let original = frame(width: innerFixture ? 2007 : 1290, height: innerFixture ? 2853 : 2796)
        let server = FixtureServer(frame: original, directory: dir)
        if CommandLine.arguments.contains("--guest-rpc-stdio") {
            server.foldableGuest = true
            server.control?.relayGuestRPC = true
            let cover = CGSize(width: 1398, height: 2034)
            server.screenWidth = Int(cover.width)
            server.screenHeight = Int(cover.height)
        }
        if CommandLine.arguments.contains("--rotated") {
            server.control?.orientation = .landscapeLeft
            server.control?.jpegData = jpegData(for: frame(width: original.height, height: original.width))
        }
        if CommandLine.arguments.contains("--wire"), let line = readLine() {
            let request = try JSONSerialization.jsonObject(with: Data(line.utf8)) as! [String: Any]
            let reply = await server.handle(request)
            FileHandle.standardOutput.write(reply)
            return
        }
        func response(_ request: [String: Any]) async throws -> [String: Any] {
            let data = await server.handle(request)
            precondition(data.last == 0x0A)
            return try JSONSerialization.jsonObject(with: data) as! [String: Any]
        }
        try await testReceipts(dir: dir)
        let explicitID = UUID().uuidString
        try await Task.detached {
            let unfinished = #"{"t":"large-reply"}"#
            let expired = try server.exchange(unfinished, .expireInput)
            precondition(expired.isEmpty, "read timeout must discard an unfinished request")
            let disconnected = try server.exchange(unfinished, .endInput)
            precondition(disconnected.isEmpty, "EOF before the newline must discard the request")
            let discardedCount = await server.dispatchedSocketRequests
            precondition(discardedCount == 0, "an incomplete frame must not dispatch an operation")
            let complete = try server.exchange(unfinished + "\n", .endInput)
            precondition(complete.count > 1 << 20, "a complete request survives a write-side half-close")
            let prefix = try server.exchange(unfinished + "\n", .disconnectDuringReply)
            precondition(!prefix.isEmpty && prefix.first == 0x7B, "disconnect after receiving the start of the reply")
            let large = try server.exchange("{\"t\":\"large-reply\"}\n")
            precondition(large.count > 1 << 20 && large.last == 0x0A)
            let reply = try JSONSerialization.jsonObject(with: large) as! [String: Any]
            precondition((reply["result"] as? [String: String])?["content"] == String(repeating: "x", count: 1 << 20))
            let multiple = try server.exchange("{\"t\":\"large-reply\"}\n{}\n")
            let refusal = try JSONSerialization.jsonObject(with: multiple) as! [String: Any]
            precondition(refusal["ok"] as? Bool == false && refusal["error"] as? String == "one request per connection")
            let terminal = try server.exchange("{\"t\":\"shell\"}\nfixture input\n")
            precondition(terminal == Data("fixture input\n".utf8))
            // Host injects a UUID request_id for shell.exec and forwards shell.cancel on disconnect.
            let injectedReply = try server.exchange("{\"t\":\"rpc\",\"method\":\"shell.exec\",\"params\":{\"cmd\":\"id -u\"}}\n")
            let injectedJSON = try JSONSerialization.jsonObject(with: injectedReply) as! [String: Any]
            let injectedID = (injectedJSON["result"] as? [String: String])?["request_id"] ?? ""
            precondition(UUID(uuidString: injectedID) != nil, "host must inject a UUID request_id")
            let halfID = UUID().uuidString
            let halfReply = try server.exchange("{\"t\":\"rpc\",\"method\":\"shell.exec\",\"params\":{\"cmd\":\"delayed reply\",\"request_id\":\"\(halfID)\"}}\n", .endInput)
            let halfJSON = try JSONSerialization.jsonObject(with: halfReply) as! [String: Any]
            precondition((halfJSON["result"] as? [String: String])?["request_id"] == halfID)
            _ = try server.exchange("{\"t\":\"rpc\",\"method\":\"shell.exec\",\"params\":{\"cmd\":\"sleep 30\",\"request_id\":\"\(explicitID)\"}}\n", .disconnectImmediately)
            try await Task.sleep(nanoseconds: 150_000_000)
        }.value
        precondition(server.control?.cancelledRequestIDs == [explicitID],
                     "only a full disconnect during shell.exec must forward shell.cancel")
        await server.stopAndDrain()
        precondition(server.control?.finishedShellRequest == true, "a restart must drain the disconnected shell.exec before releasing the VM")
        let afterStop = try await Task.detached {
            try server.exchange("{\"t\":\"large-reply\"}\n")
        }.value
        let stopped = try JSONSerialization.jsonObject(with: afterStop) as! [String: Any]
        precondition(stopped["ok"] as? Bool == false && stopped["error"] as? String == "host control stopped")
        precondition(server.dispatchedSocketRequests == 3, "each complete ordinary request dispatched exactly once")
        let caps = try await response(["t": "capabilities"])
        let commands = caps["commands"] as! [String: Bool]
        let shellInfo = caps["shell"] as! [String: Any]
        precondition(caps["protocol"] as? String == "upstream_v1" && commands["screenshot"] == true)
        precondition(commands["location_current"] == true && commands["location_stop"] == true && commands["camera_present"] == false)
        precondition(commands["shell"] == false && shellInfo["available"] as? Bool == false)
        precondition(shellInfo["single_stream_limit"] as? Int == 65536 && shellInfo["timeout_ms_max"] as? Int == 120000)
        precondition(commands["ipa_install_preflight"] == false)
        server.control?.guestCapabilities += ["location_owned", "vcam_receipt_v3", "autophone_shell_operations_v1"]
        server.cameraServer = FixtureControl()
        let legacyCaps = try await response(["t": "capabilities"])
        let legacyCommands = legacyCaps["commands"] as! [String: Bool]
        for name in ["camera_present", "camera_status", "camera_stop"] {
            precondition(legacyCommands[name] == false)
        }
        server.control?.guestCapabilities.append("vcam_dual_receipt_v3")
        let mediaCaps = try await response(["t": "capabilities"])
        let mediaCommands = mediaCaps["commands"] as! [String: Bool]
        precondition(mediaCommands["shell"] == true)
        precondition((mediaCaps["shell"] as? [String: Any])?["available"] as? Bool == false,
                     "specialized AutoPhone operations alone must not advertise full POSIX shell availability")
        precondition(mediaCommands["ipa_install_preflight"] == false)
        server.control?.guestCapabilities.append("shell_exec")
        let posixCaps = try await response(["t": "capabilities"])
        precondition((posixCaps["commands"] as? [String: Bool])?["shell"] == true)
        precondition((posixCaps["shell"] as? [String: Any])?["available"] as? Bool == true)
        server.control?.guestCapabilities.append("autophone_install_preflight_v1")
        let installCaps = try await response(["t": "capabilities"])
        precondition((installCaps["commands"] as? [String: Bool])?["ipa_install_preflight"] == true)
        for name in ["location", "location_source_set", "location_stream_start", "location_stream_push",
                     "location_source_control", "location_source_status", "location_source_stop",
                     "camera_present", "camera_status", "camera_stop"] {
            precondition(mediaCommands[name] == true)
        }
        server.cameraServer?.isConnected = false
        let noCamera = try await response(["t": "capabilities"])
        precondition((noCamera["commands"] as! [String: Bool])["camera_present"] == false)
        server.control?.isConnected = false
        let offline = try await response(["t": "capabilities"])
        precondition((offline["commands"] as? [String: Bool])?["shell"] == false)
        precondition((offline["shell"] as? [String: Any])?["available"] as? Bool == false)
        precondition((offline["commands"] as? [String: Bool])?["ipa_install_preflight"] == false)
        precondition((offline["commands"] as! [String: Bool])["screenshot"] == false)
        precondition((offline["guest_capabilities"] as! [String]).isEmpty)
        server.control?.isConnected = true

        try await testRotatedDuo(dir: dir)
        try await testNativePanels(dir: dir)
        try await testStandardDisplay(dir: dir)
    }

    static func testRotatedDuo(dir: URL) async throws {
        let cover = CGSize(width: 1398, height: 2034)
        let duo = FixtureServer(frame: frame(width: Int(cover.width), height: Int(cover.height)), directory: dir)
        duo.foldableGuest = true
        let panel = frame(width: 2007, height: 2853, texturedRows: 8)
        let panelPNG = NSBitmapImageRep(cgImage: panel).representation(using: .png, properties: [:])!
        let reference = ["width": 669, "height": 951, "x": 0, "y": 0]
        let bounds = ["width": 951, "height": 669, "x": 0, "y": 0]
        let inner: [String: Any] = [
            "display_id": 7, "frontboard_interface_orientation": 4, "currentOrientation": "rot90",
            "point_scale": 3, "frontboard_reference_bounds_points": reference, "frontboard_bounds_points": bounds,
            "bounds_pixels": ["width": 2007, "height": 2853, "x": 0, "y": 0],
        ]
        let nativeCapture: [String: Any] = [
            "available": true, "format": "png", "resized": false, "rotation_applied": 0,
            "render_started_uptime": 23.25, "render_finished_uptime": 23.5, "source_attempts": 1,
            "source": inner, "source_after": inner, "width": 2007, "height": 2853,
            "base64": panelPNG.base64EncodedString(),
        ]
        let activeMetrics: [String: Any] = [
            "available": true, "source": "frontboard_default_main", "display_id": 7,
            "point_scale": 3, "reference_bounds": reference, "bounds": bounds,
        ]
        let guest = duo.control!
        guest.orientation = .landscapeLeft
        guest.metrics = activeMetrics
        guest.capture = nativeCapture
        func send(_ json: [String: Any]) async throws -> [String: Any] {
            let data = await duo.handle(json)
            return try JSONSerialization.jsonObject(with: data) as! [String: Any]
        }
        let target = dir.appendingPathComponent("duo.png")
        let shot: [String: Any] = ["t": "screenshot", "path": target.path]
        let landscapeShot = try await send(shot)
        guard landscapeShot["ok"] as? Bool == true,
              let capture = landscapeShot["result"] as? [String: Any],
              let descriptor = capture["screen"] as? [String: Any],
              descriptor["width"] as? Int == 2853, descriptor["height"] as? Int == 2007 else {
            throw NSError(domain: "Duo expected an upright 2853x2007 screenshot, got \(landscapeShot["error"] ?? "invalid size")", code: 1)
        }
        verifyCoordinateContract(reply: landscapeShot, expectedWidth: 2853, expectedHeight: 2007, expectedDisplayID: 7,
                                 expectedPointScale: 3, savedPath: target.path, expectedFileType: "public.png")
        precondition(capture["lossless"] as? Bool == true)
        let raw = pixels(panel)
        let saved = pixels(decodeFile(target.path).image)
        for x in [0, 1, 117, 1903, 2006] {
            for y in [0, 4, 6, 2852] {
                let from = (y * 2007 + x) * 4, to = (x * 2853 + 2852 - y) * 4
                precondition(raw[from ..< from + 4] == saved[to ..< to + 4], "Wrong rotation or changed pixels")
            }
        }
        let previewOnly = try await send(["t": "screenshot", "save": false, "request_id": "shot"])
        let previewEvidence = verifyEvidence(
            previewOnly, source: "display.capture_active", verified: true, lossless: false, orientation: 90,
        )
        precondition(previewEvidence["source_attempts"] as? Int == 1)
        let guestRender = previewEvidence["guest_render"] as! [String: Any]
        precondition(guestRender["clock"] as? String == "guest_system_uptime")
        precondition(guestRender["started_at_ms"] as? Double == 23250 && guestRender["finished_at_ms"] as? Double == 23500)
        let savedJPEG = try await send(["t": "screenshot", "format": "jpeg", "request_id": "shot"])
        verifyEvidence(savedJPEG, source: "display.capture_active", verified: true, lossless: false, orientation: 90)
        precondition((savedJPEG["result"] as! [String: Any])["lossless"] == nil)
        verifyCoordinateContract(reply: previewOnly, expectedWidth: 2853, expectedHeight: 2007, expectedDisplayID: 7,
                                 expectedPointScale: 3, savedPath: nil, expectedFileType: nil)
        let view = FixtureView()
        view.displayPixelSize = cover
        view.activePanelPixels = cover
        duo.windowedView = view
        let geometry = try await send(["t": "display.geometry"])
        let report = geometry["result"] as! [String: Any]
        precondition(report["configured_pixels"] as? [Int] == [1398, 2034])
        precondition(report["screenshot_pixels"] as? [Int] == [2853, 2007] && report["input_orientation"] as? Int == 90)
        let tap: [String: Any] = ["t": "tap", "x": 1800.0, "y": 1200.0, "delay": 0]
        let swipe: [String: Any] = ["t": "swipe", "x1": 1800.0, "y1": 1200.0, "x2": 2100.0, "y2": 300.0, "ms": 0, "delay": 0]
        let tapped = try await send(tap)
        precondition(tapped["ok"] as? Bool == true && view.tapPoint == CGPoint(x: 1200, y: 1053))
        precondition(tapped["image"] as? String == previewOnly["image"] as? String, "Wrong Duo tap preview")
        let swiped = try await send(swipe)
        precondition(swiped["ok"] as? Bool == true && view.swipePoints == [CGPoint(x: 1200, y: 1053), CGPoint(x: 300, y: 753)])
        precondition(swiped["image"] as? String == previewOnly["image"] as? String, "Wrong Duo swipe preview")
        for response in [tapped, swiped] {
            precondition(response["result"] != nil, "Duo input preview missing result.screen")
            verifyCoordinateContract(reply: response, expectedWidth: 2853, expectedHeight: 2007, expectedDisplayID: 7,
                                     expectedPointScale: 3, savedPath: nil, expectedFileType: nil)
        }
        precondition(view.inputPanelSize == CGSize(width: 2007, height: 2853))
        let filesBefore = try FileManager.default.contentsOfDirectory(atPath: dir.path).sorted()
        var captureCount = 0
        guest.onCapture = { captureCount += 1 }
        let silent = try await send(tap.merging(["screen": false]) { _, new in new })
        precondition(silent["ok"] as? Bool == true && silent["image"] == nil && captureCount == 0)
        precondition(silent["result"] == nil)
        guest.capture = [:]
        view.tapPoint = nil
        let missingPreview = try await send(tap)
        precondition(missingPreview["ok"] as? Bool == true && missingPreview["image"] == nil && captureCount == 1)
        precondition(missingPreview["result"] == nil)
        precondition(view.tapPoint == CGPoint(x: 1200, y: 1053))
        guest.capture = nativeCapture
        guest.onCapture = nil
        let filesAfter = try FileManager.default.contentsOfDirectory(atPath: dir.path).sorted()
        precondition(filesBefore == filesAfter)

        duo.windowedView = nil
        let headless = try await send(tap)
        precondition(headless["ok"] as? Bool == true && guest.touches == Array(repeating: CGPoint(x: 1200.0 / 2007, y: 1053.0 / 2853), count: 2))

        precondition(headless["image"] as? String == previewOnly["image"] as? String)
        verifyCoordinateContract(reply: headless, expectedWidth: 2853, expectedHeight: 2007, expectedDisplayID: 7,
                                 expectedPointScale: 3, savedPath: nil, expectedFileType: nil)
        for (orientation, frontboard) in [(VPhoneDisplayOrientation.landscapeRight, 3), (.upsideDown, 2)] {
            guest.orientation = orientation
            let rotatedBounds = orientation.isSideways ? bounds : reference
            guest.metrics["bounds"] = rotatedBounds
            var source = inner
            source["frontboard_interface_orientation"] = frontboard
            source["currentOrientation"] = "rot\(orientation.rawValue)"
            source["frontboard_bounds_points"] = rotatedBounds
            guest.capture = nativeCapture.merging(["source": source, "source_after": source]) { _, new in new }
            let rotated = try await send(shot)
            let width = orientation.isSideways ? 2853 : 2007
            let height = orientation.isSideways ? 2007 : 2853
            verifyCoordinateContract(reply: rotated, expectedWidth: width, expectedHeight: height, expectedDisplayID: 7,
                                     expectedPointScale: 3, savedPath: target.path, expectedFileType: "public.png")
            let stored = pixels(decodeFile(target.path).image)
            let x = 117, y = 4, from = (y * 2007 + x) * 4
            let to = (orientation.isSideways ? (2006 - x) * 2853 + y : (2852 - y) * 2007 + 2006 - x) * 4
            precondition(raw[from ..< from + 4] == stored[to ..< to + 4], "Wrong rotation for \(orientation)")
            duo.windowedView = view
            let touched = try await send(tap)
            let expected = orientation.isSideways ? CGPoint(x: 807, y: 1800) : CGPoint(x: 207, y: 1653)
            precondition(touched["ok"] as? Bool == true && view.tapPoint == expected)
            duo.windowedView = nil
        }
        guest.orientation = .landscapeLeft
        guest.metrics = activeMetrics

        guest.jpegData = jpegData(for: frame(width: 2853, height: 2007))
        let sentinel = Data("keep this file".utf8)
        try sentinel.write(to: target)
        func expectFailure(_ replacement: [String: Any]) async throws {
            guest.capture = replacement["available"] as? Bool == false
                ? replacement : nativeCapture.merging(replacement) { _, value in value }
            let refused = try await send(shot)
            precondition(refused["ok"] as? Bool == false && refused["path"] == nil)
            let bytes = try Data(contentsOf: target)
            precondition(bytes == sentinel, "Rejected screenshot replaced an existing file")
        }
        guest.onScreenshotJPEG = { preconditionFailure("Malformed native reply fell back to JPEG") }
        for invalid: [String: Any] in [
            [:], ["reason": "missing available"], ["available": "false"], ["available": 0],
            ["available": false, "source_attempts": "invalid"], ["available": false, "state": 1],
            ["available": false, "format": "png"], ["available": true, "format": "jpg"],
        ] {
            guest.capture = invalid
            let refused = try await send(shot)
            precondition(refused["ok"] as? Bool == false && refused["path"] == nil)
            let bytes = try Data(contentsOf: target)
            precondition(bytes == sentinel)
        }
        guest.onScreenshotJPEG = nil
        guest.orientation = .portrait
        try await expectFailure([:])
        let transitionalTap = try await send(tap)
        precondition(transitionalTap["ok"] as? Bool == false)
        guest.orientation = .landscapeLeft
        try await expectFailure(["source_after": inner.merging(["display_id": 1]) { _, n in n }])
        try await expectFailure(["available": false, "state": "source_changed"])
        try await expectFailure(["source_attempts": 2])
        guest.onCapture = { guest.metrics["display_id"] = 1 }
        try await expectFailure([:])
        guest.metrics = activeMetrics
        guest.onCapture = { guest.orientation = .landscapeRight }
        try await expectFailure([:])
        guest.orientation = .landscapeLeft
        guest.onCapture = nil
        for changes: [String: Any] in [["frontboard_interface_orientation": 3], ["currentOrientation": "rot0"],
                                       ["frontboard_bounds_points": reference], ["point_scale": 2], ["display_id": 1]] {
            let conflict = inner.merging(changes) { _, n in n }
            try await expectFailure(["source": conflict, "source_after": conflict])
        }
        guest.onScreenshotJPEG = { guest.orientation = .landscapeRight }
        try await expectFailure(["available": false])
        guest.orientation = .landscapeLeft
        guest.onScreenshotJPEG = { guest.metrics["display_id"] = 1 }
        try await expectFailure(["available": false])
        guest.metrics = activeMetrics
        guest.onScreenshotJPEG = nil
        guest.capture = ["available": false, "source_attempts": 1]
        let fallback = try await send(["t": "screenshot", "path": target.path, "request_id": "shot"])
        let fallbackEvidence = verifyEvidence(
            fallback, source: "guest_screenshot_jpeg", verified: false, lossless: false,
            orientation: 90, fallback: "native_capture_unavailable",
        )
        precondition(fallbackEvidence["source_attempts"] as? Int == 1)
        verifyCoordinateContract(reply: fallback, expectedWidth: 2853, expectedHeight: 2007, expectedDisplayID: 7,
                                 expectedPointScale: 3, savedPath: target.path, expectedFileType: "public.png")
        precondition((fallback["result"] as? [String: Any])?["lossless"] == nil)
        guest.guestCapabilities.removeAll { $0 == "display_capture_active" }
        guest.onCapture = { preconditionFailure("Guest does not support native capture") }
        let legacy = try await send(["t": "screenshot", "save": false, "request_id": "shot"])
        let legacyEvidence = verifyEvidence(
            legacy, source: "guest_screenshot_jpeg", verified: false, lossless: false,
            orientation: 90, fallback: "native_capture_unsupported",
        )
        precondition(legacyEvidence["source_attempts"] == nil)
        verifyCoordinateContract(reply: legacy, expectedWidth: 2853, expectedHeight: 2007, expectedDisplayID: 7,
                                 expectedPointScale: 3, savedPath: nil, expectedFileType: nil)
        print("Duo landscape PNG, JPEG fallback, dual-panel geometry, tap, swipe and capture changes passed")
    }

    static func testNativePanels(dir: URL) async throws {
        let server = FixtureServer(frame: frame(width: 1398, height: 2034), directory: dir)
        func response(_ request: [String: Any]) async throws -> [String: Any] {
            let data = await server.handle(request)
            precondition(data.last == 0x0A)
            return try JSONSerialization.jsonObject(with: data) as! [String: Any]
        }
        let png = dir.appendingPathComponent("portrait.PNG")
        let request: [String: Any] = ["t": "screenshot", "save": true, "path": png.path, "request_id": "shot"]
        server.foldableGuest = true
        for (displayID, width, height) in [(1, 1398, 2034), (7, 2007, 2853)] {
            let native = frame(width: width, height: height, texturedRows: 512)
            let nativeData = NSBitmapImageRep(cgImage: native).representation(using: .png, properties: [:])!
            precondition(nativeData.count > 1 << 20, "test each native panel with a PNG larger than 1 MiB")
            let points = ["width": width / 3, "height": height / 3, "x": 0, "y": 0]
            server.control?.metrics = makeMetrics(displayID: displayID, pointScale: 3, panelWidth: width, panelHeight: height,
                                                  displayedWidth: width, displayedHeight: height)
            let source: [String: Any] = ["display_id": displayID, "frontboard_interface_orientation": 1, "currentOrientation": "rot0",
                                         "point_scale": 3, "frontboard_bounds_points": points, "frontboard_reference_bounds_points": points,
                                         "bounds_pixels": ["width": native.width, "height": native.height, "x": 0, "y": 0]]
            let capture: [String: Any] = ["available": true, "format": "png", "rotation_applied": 0, "resized": false,
                                          "source": source, "source_after": source, "width": native.width, "height": native.height,
                                          "base64": nativeData.base64EncodedString()]
            // Invalid optional guest timings cannot masquerade as a measured interval.
            server.control?.capture = capture
            if displayID == 1 {
                server.control?.capture["render_started_uptime"] = true
                server.control?.capture["render_finished_uptime"] = 2
            } else {
                server.control?.capture["render_started_uptime"] = 2
                server.control?.capture["render_finished_uptime"] = 1
            }
            let panelReply = try await response(request)
            let evidence = verifyEvidence(panelReply, source: "display.capture_active", verified: true, lossless: true)
            precondition(evidence["guest_render"] == nil && evidence["source_attempts"] == nil)
            let panel = panelReply["result"] as! [String: Any]
            precondition(panel["lossless"] as? Bool == true)
            let storedBytes = try Data(contentsOf: png)
            precondition(storedBytes == nativeData)
            let screen = panel["screen"] as! [String: Int]
            precondition(screen == ["width": width, "height": height, "scale": 3, "point_scale": 3, "display_id": displayID])
            let previewOnly = try await response(["t": "screenshot", "save": false])
            precondition((previewOnly["result"] as! [String: Any])["capture"] == nil)
            let panelPreview = Data(base64Encoded: previewOnly["image"] as! String)!
            let decoded = NSBitmapImageRep(data: panelPreview)!
            precondition(decoded.pixelsWide == width / 3 && decoded.pixelsHigh == height / 3 && previewOnly["path"] == nil)
            print("Panel fixture \(displayID): \(width)×\(height), \(storedBytes.count) PNG bytes matched")
            for invalid: [String: Any] in [["source_after": ["display_id": displayID + 1]], ["width": width + 1],
                                           ["base64": server.control!.jpegData.base64EncodedString()], ["available": false]] {
                server.control?.capture = capture.merging(invalid) { _, replacement in replacement }
                let refused = try await response(request)
                precondition(refused["ok"] as? Bool == false && refused["path"] == nil)
                precondition(refused["request_id"] as? String == "shot" && refused["result"] == nil)
            }
        }
    }

    static func testStandardDisplay(dir: URL) async throws {
        let original = frame(width: 1290, height: 2796)
        let server = FixtureServer(frame: original, directory: dir)
        let control = server.control!

        func response(_ request: [String: Any]) async -> [String: Any] {
            let data = await server.handle(request)
            precondition(data.last == 0x0A)
            return try! JSONSerialization.jsonObject(with: data) as! [String: Any]
        }

        let dormant: [String: Any] = ["displayId": 9, "displayType": 2, "bounds": "CGRect: {{0, 0}, {0, 0}}"]
        func inventory(_ displays: [[String: Any]]) -> [String: Any] { ["available": true, "displays": displays] }

        let metrics = makeMetrics(
            displayID: 23, pointScale: 3,
            panelWidth: 1290, panelHeight: 2796,
            displayedWidth: 1290, displayedHeight: 2796,
        )
        let active = makeActiveMode(displayID: 23, pointScale: 3, panelWidth: 1290, panelHeight: 2796)
        let modes = inventory([dormant, active])
        control.metrics = metrics
        control.modes = modes

        // 1. Default screenshot preserves JPEG save to default path + returns result.screen.
        let defaultReply = await response(["t": "screenshot"])
        verifyCoordinateContract(
            reply: defaultReply,
            expectedWidth: 1290, expectedHeight: 2796,
            expectedDisplayID: 23, expectedPointScale: 3,
            savedPath: dir.appendingPathComponent("default.jpg").path,
            expectedFileType: "public.jpeg",
        )
        precondition((defaultReply["result"] as! [String: Any])["lossless"] == nil)

        // 2. save:false skips writing to disk while returning preview and result.screen.
        let skippedPath = dir.appendingPathComponent("skipped.png").path
        let noSaveReply = await response(["t": "screenshot", "save": false, "path": skippedPath, "request_id": "shot"])
        verifyEvidence(noSaveReply, source: "guest_screenshot_jpeg", verified: true, lossless: false)
        verifyCoordinateContract(
            reply: noSaveReply,
            expectedWidth: 1290, expectedHeight: 2796,
            expectedDisplayID: 23, expectedPointScale: 3,
            savedPath: nil, expectedFileType: nil,
        )
        precondition(!FileManager.default.fileExists(atPath: skippedPath))
        let invalidID = await response(["t": "screenshot", "request_id": NSNull(), "path": skippedPath])
        precondition(invalidID["ok"] as? Bool == false && invalidID["result"] == nil)
        precondition(!FileManager.default.fileExists(atPath: skippedPath))

        // 3. Lossless PNG via explicit .png path preserves exact framebuffer pixels.
        let pngURL = dir.appendingPathComponent("lossless.png")
        let pngRequest: [String: Any] = ["t": "screenshot", "path": pngURL.path, "request_id": "shot"]
        var acquiredAtMS = 0.0
        server.virtualMachine?.hypervisorBackend.onCapture = { acquiredAtMS = ProcessInfo.processInfo.systemUptime * 1000 }
        let losslessReply = await response(pngRequest)
        server.virtualMachine?.hypervisorBackend.onCapture = nil
        let evidence = verifyEvidence(losslessReply, source: "hv_framebuffer", verified: true, lossless: true)
        let startedAtMS = evidence["started_at_ms"] as! Double
        let finishedAtMS = evidence["finished_at_ms"] as! Double
        precondition(startedAtMS <= acquiredAtMS && acquiredAtMS <= finishedAtMS)
        verifyCoordinateContract(
            reply: losslessReply,
            expectedWidth: 1290, expectedHeight: 2796,
            expectedDisplayID: 23, expectedPointScale: 3,
            savedPath: pngURL.path, expectedFileType: "public.png",
        )
        precondition((losslessReply["result"] as! [String: Any])["lossless"] as? Bool == true)
        precondition(pixels(decodeFile(pngURL.path).image) == pixels(original))

        // 4. Lossless PNG via format:"png" without path saves default.png.
        let formatPNGReply = await response(["t": "screenshot", "format": "png", "request_id": "shot"])
        let nextEvidence = verifyEvidence(formatPNGReply, source: "hv_framebuffer", verified: true, lossless: true)
        precondition(evidence["capture_id"] as! String != nextEvidence["capture_id"] as! String)
        let defaultPNG = dir.appendingPathComponent("default.png").path
        verifyCoordinateContract(
            reply: formatPNGReply,
            expectedWidth: 1290, expectedHeight: 2796,
            expectedDisplayID: 23, expectedPointScale: 3,
            savedPath: defaultPNG, expectedFileType: "public.png",
        )
        precondition((formatPNGReply["result"] as! [String: Any])["lossless"] as? Bool == true)
        precondition(pixels(decodeFile(defaultPNG).image) == pixels(original))

        // 5. Landscape (90° and 270°) JPEG & PNG fallback report upright landscape geometry and bound display_id.
        let panelSize = CGSize(width: original.width, height: original.height)
        let landscapeImage = frame(width: 2796, height: 1290)
        let landscapeJPEG = jpegData(for: landscapeImage)
        let landscapeMetrics = makeMetrics(
            displayID: 23, pointScale: 3,
            panelWidth: 1290, panelHeight: 2796,
            displayedWidth: 2796, displayedHeight: 1290,
        )
        for (orientation, caOrientation) in [
            (VPhoneDisplayOrientation.landscapeLeft, "rot90"),
            (VPhoneDisplayOrientation.landscapeRight, "rot270"),
        ] {
            control.orientation = orientation
            control.jpegData = landscapeJPEG
            control.metrics = landscapeMetrics
            control.modes = inventory([dormant, makeActiveMode(
                displayID: 23, pointScale: 3, panelWidth: 1290, panelHeight: 2796, orientation: caOrientation,
            )])

            let landscapeNoSave = await response(["t": "screenshot", "save": false])
            verifyCoordinateContract(
                reply: landscapeNoSave,
                expectedWidth: 2796, expectedHeight: 1290,
                expectedDisplayID: 23, expectedPointScale: 3,
                savedPath: nil, expectedFileType: nil,
            )

            let landscapePNG = dir.appendingPathComponent("landscape-\(orientation.rawValue).png").path
            let landscapePNGReply = await response(["t": "screenshot", "path": landscapePNG, "request_id": "shot"])
            verifyEvidence(
                landscapePNGReply, source: "guest_screenshot_jpeg", verified: true, lossless: false,
                orientation: orientation.rawValue, fallback: "non_portrait",
            )
            verifyCoordinateContract(
                reply: landscapePNGReply,
                expectedWidth: 2796, expectedHeight: 1290,
                expectedDisplayID: 23, expectedPointScale: 3,
                savedPath: landscapePNG, expectedFileType: "public.png",
            )
            // Landscape cannot use the raw portrait display capture, so lossless is omitted.
            precondition((landscapePNGReply["result"] as! [String: Any])["lossless"] == nil)
        }

        // Restore portrait 3x state.
        control.orientation = .portrait
        control.jpegData = jpegData(for: original)
        control.metrics = metrics
        control.modes = modes

        // 6. Distinct guest point_scale (2x SE 3: 750x1334) vs host preview compactScale (3):
        //    preview must be 250x444 (width/3, height/3), never conflated with point_scale=2.
        let se3Image = frame(width: 750, height: 1334)
        let se3Server = FixtureServer(frame: se3Image, directory: dir)
        se3Server.control!.metrics = makeMetrics(
            displayID: 1, pointScale: 2,
            panelWidth: 750, panelHeight: 1334,
            displayedWidth: 750, displayedHeight: 1334,
        )
        se3Server.control!.modes = inventory([makeActiveMode(
            displayID: 1, pointScale: 2, panelWidth: 750, panelHeight: 1334,
        )])
        let se3PNG = dir.appendingPathComponent("se3.png").path
        let se3Data = await se3Server.handle(["t": "screenshot", "path": se3PNG])
        let se3Reply = try JSONSerialization.jsonObject(with: se3Data) as! [String: Any]
        verifyCoordinateContract(
            reply: se3Reply,
            expectedWidth: 750, expectedHeight: 1334,
            expectedDisplayID: 1, expectedPointScale: 2,
            savedPath: se3PNG, expectedFileType: "public.png",
        )
        let se3Screen = (se3Reply["result"] as! [String: Any])["screen"] as! [String: Any]
        precondition(se3Screen["scale"] as! Int == 3)
        precondition(se3Screen["point_scale"] as! Int == 2)
        // Guest point space is 375x667, distinct from compact preview 250x444.
        precondition(750 / (se3Screen["point_scale"] as! Int) == 375)
        precondition(1334 / (se3Screen["point_scale"] as! Int) == 667)

        // 7. Unbound display metadata: screenshot still succeeds with width/height/scale,
        //    and omits display_id and point_scale.
        func requireUnboundPNG() async {
            let reply = await response(pngRequest)
            verifyEvidence(reply, source: "hv_framebuffer", verified: false, lossless: true)
            verifyCoordinateContract(
                reply: reply,
                expectedWidth: 1290, expectedHeight: 2796,
                expectedDisplayID: nil, expectedPointScale: nil,
                savedPath: pngURL.path, expectedFileType: "public.png",
            )
            precondition((reply["result"] as! [String: Any])["lossless"] as? Bool == true)
        }

        for change: [String: Any] in [
            ["display_id": 7], ["display_id": true], ["display_id": NSNull()],
            ["point_scale": 2], ["source": "unknown"], ["reference_bounds": ["width": 430]],
        ] {
            control.metrics = metrics.merging(change) { _, new in new }
            await requireUnboundPNG()
        }
        control.metrics = metrics

        for rows in [
            [dormant, active, active],
            [active, active.merging(["displayId": 7]) { _, n in n }],
            [active, dormant.merging(["displayType": 0]) { _, n in n }],
            [active, dormant.merging(["bounds": "unreadable"]) { _, n in n }],
            [active, dormant.merging(["bounds": "{{0, 0}, {0, 0}} trailing"]) { _, n in n }],
            [active.merging(["displayType": 3]) { _, n in n }],
            [active.merging(["displayType": 0.5]) { _, n in n }],
            [active.merging(["isExternal": true]) { _, n in n }],
            [active.merging(["isCloned": "unknown"]) { _, n in n }],
            [active.filter { $0.key != "isCloning" }],
            [active.merging(["current_mode": ["width": 430, "height": 932]]) { _, n in n }],
            [active.merging(["currentOrientation": "rot180"]) { _, n in n }],
            [active.merging(["currentOrientation": "rot90"]) { _, n in n }],
            [active.merging(["bounds": "{{0, 0}, {430, 932}}"]) { _, n in n }],
            Array(repeating: dormant, count: 15) + [active],
        ] {
            control.modes = inventory(rows)
            await requireUnboundPNG()
        }
        control.modes = modes

        // A host display of another size than the panel, or no host frame, falls back to the guest's JPEG.
        let display = server.virtualMachine!.hypervisorBackend
        for (size, image) in [((2796, 1290), original), ((1290, 2796), nil)] as [((Int, Int), CGImage?)] {
            display.displaySize = size
            display.frame = image
            display.onCapture = image == nil ? nil : { preconditionFailure("a host display of another size was captured") }
            var usedGuest = false
            control.onScreenshotJPEG = { usedGuest = true }
            let fallback = await response(pngRequest)
            verifyEvidence(
                fallback, source: "guest_screenshot_jpeg", verified: true, lossless: false,
                fallback: image == nil ? "framebuffer_unavailable" : "framebuffer_size_mismatch",
            )
            precondition(usedGuest && fallback["ok"] as? Bool == true)
            precondition((fallback["result"] as! [String: Any])["lossless"] == nil)
            precondition(decodeFile(pngURL.path).type == "public.png")
        }
        display.onCapture = nil
        control.onScreenshotJPEG = nil
        display.displaySize = (1290, 2796)
        display.frame = original

        // 8. Mid-capture display or orientation changes MUST fail closed on both PNG and JPEG paths.
        func requireRejected(_ request: [String: Any]) async {
            let reply = await response(request)
            precondition(reply["ok"] as? Bool == false)
            precondition((reply["error"] as? String)?.contains("geometry") == true)
        }

        // 8a. PNG path: the host frame changes size mid-capture.
        display.onCapture = { display.frame = landscapeImage }
        await requireRejected(pngRequest)
        display.frame = original

        // 8b. The host frame must still match the panel without guest metadata.
        control.metrics = [:]
        await requireRejected(pngRequest)
        control.metrics = metrics
        display.frame = original

        // 8c. PNG path: orientation rotates mid-capture.
        display.onCapture = {
            control.orientation = .landscapeLeft
        }
        await requireRejected(pngRequest)
        control.orientation = .portrait

        // 8d. PNG path: guest display_id changes mid-capture.
        display.onCapture = {
            control.metrics["display_id"] = 7
            control.modes = inventory([active.merging(["displayId": 7]) { _, n in n }])
        }
        await requireRejected(pngRequest)
        control.metrics = metrics
        control.modes = modes

        // 8e. PNG path: guest uniqueId changes mid-capture.
        display.onCapture = {
            control.modes = inventory([active.merging(["uniqueId": "replaced-panel"]) { _, n in n }])
        }
        await requireRejected(pngRequest)
        control.modes = modes
        display.onCapture = nil

        // 8f. JPEG path: orientation rotates mid-capture.
        control.onScreenshotJPEG = {
            control.orientation = .landscapeLeft
        }
        await requireRejected(["t": "screenshot", "save": false])
        control.orientation = .portrait

        // 8g. JPEG path: guest display_id changes mid-capture.
        control.onScreenshotJPEG = {
            control.metrics["display_id"] = 7
            control.modes = inventory([active.merging(["displayId": 7]) { _, n in n }])
        }
        await requireRejected(["t": "screenshot", "save": false])
        control.metrics = metrics
        control.modes = modes

        // 8h. JPEG path: guest currentOrientation changes mid-capture.
        control.onScreenshotJPEG = {
            control.modes = inventory([dormant, active.merging(["currentOrientation": "rot90"]) { _, n in n }])
        }
        await requireRejected(["t": "screenshot", "save": false])
        control.modes = modes

        // 8i. JPEG path: guest returns frame whose pixel dimensions disagree with verified viewport.
        control.onScreenshotJPEG = nil
        control.jpegData = landscapeJPEG
        await requireRejected(["t": "screenshot", "save": false])
        control.jpegData = jpegData(for: original)

        // 9. Cropped active viewport reports cropped geometry and omits display_id.
        let croppedSize = CGSize(width: 900, height: 1800)
        let view = FixtureView()
        server.windowedView = view
        view.activePanelPixels = croppedSize
        let croppedReply = await response(["t": "screenshot", "save": false])
        verifyCoordinateContract(
            reply: croppedReply,
            expectedWidth: 900, expectedHeight: 1800,
            expectedDisplayID: nil, expectedPointScale: nil,
            savedPath: nil, expectedFileType: nil,
        )

        let extensionless = dir.appendingPathComponent("cropped").path
        let croppedPNG = await response(["t": "screenshot", "format": "png", "path": extensionless, "request_id": "shot"])
        verifyEvidence(croppedPNG, source: "guest_screenshot_jpeg", verified: false, lossless: false, fallback: "active_crop")
        verifyCoordinateContract(
            reply: croppedPNG,
            expectedWidth: 900, expectedHeight: 1800,
            expectedDisplayID: nil, expectedPointScale: nil,
            savedPath: extensionless, expectedFileType: "public.png",
        )
        precondition((croppedPNG["result"] as! [String: Any])["lossless"] == nil)
        control.onScreenshotJPEG = { view.activePanelPixels = panelSize }
        await requireRejected(["t": "screenshot", "save": false])
        control.onScreenshotJPEG = nil
        display.onCapture = { view.activePanelPixels = croppedSize }
        await requireRejected(pngRequest)
        display.onCapture = nil

        // Tap and swipe use cropped screenshot pixels. The view receives
        // their fixed-panel positions and the full panel size for HID scaling.
        view.activePanelPixels = croppedSize
        control.jpegData = landscapeJPEG
        for (orientation, start, end) in [
            (VPhoneDisplayOrientation.landscapeLeft, CGPoint(x: 200, y: 1700), CGPoint(x: 600, y: 400)),
            (VPhoneDisplayOrientation.landscapeRight, CGPoint(x: 700, y: 100), CGPoint(x: 300, y: 1400)),
        ] {
            control.orientation = orientation
            let shot = await response(["t": "screenshot", "save": false])
            verifyCoordinateContract(
                reply: shot, expectedWidth: 1800, expectedHeight: 900,
                expectedDisplayID: nil, expectedPointScale: nil, savedPath: nil, expectedFileType: nil,
            )
            let geometry = await response(["t": "display.geometry"])
            let report = geometry["result"] as! [String: Any]
            precondition(report["screenshot_pixels"] as? [Int] == [1800, 900], "Geometry must match the cropped screenshot")
            precondition(report["input_orientation"] as? Int == orientation.rawValue)

            let tap = await response(["t": "tap", "x": 100.0, "y": 200.0])
            precondition(tap["ok"] as? Bool == true && view.tapPoint == start && view.inputPanelSize == panelSize)
            view.inputPanelSize = nil
            let swipe = await response(["t": "swipe", "x1": 100.0, "y1": 200.0, "x2": 1400.0, "y2": 600.0, "ms": 0])
            precondition(swipe["ok"] as? Bool == true && view.swipePoints == [start, end] && view.inputPanelSize == panelSize)
        }
        server.windowedView = nil

        // 10. Input validation and disconnected guest errors.
        for invalid: [String: Any] in [
            ["t": "screenshot", "save": "false"],
            ["t": "screenshot", "path": ""],
            ["t": "screenshot", "format": "webp"],
            ["t": "screenshot", "path": "/tmp/a.jpg", "format": "png"],
            ["t": "screenshot", "path": "/tmp/a.png", "format": "jpeg"],
        ] {
            let reply = await response(invalid)
            precondition(reply["ok"] as? Bool == false)
        }

        control.isConnected = false
        let offlineReply = await response(pngRequest)
        precondition(offlineReply["ok"] as? Bool == false)
        precondition(offlineReply["request_id"] as? String == "shot" && offlineReply["result"] == nil)
        precondition((offlineReply["error"] as? String)?.contains("guest not connected") == true)

        print("Automation screenshot display-binding tests passed")
    }
}
