private typealias VPhoneHostAutomationServer = FixtureServer

extension FixtureServer {
    private nonisolated static let maximumRequestLength = 1 << 20
    private nonisolated static let clientQueue = DispatchQueue(label: "socket-fixture", attributes: .concurrent)

    // Substitute only the terminal and the RPC response. The server reads,
    // dispatches, writes and closes the socket using its production methods.
    private nonisolated static func relayShell(
        _ fd: Int32, request: [String: Any], typedAhead: Data, controller: FixtureServer?
    ) {
        write(typedAhead, to: fd)
        close(fd)
    }

    private func respond(to line: String) async -> Data {
        if let data = line.data(using: .utf8),
           let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           object["t"] as? String == "rpc", object["method"] as? String == "shell.exec" {
            let params = object["params"] as? [String: Any] ?? [:]
            let requestID = params["request_id"] as? String ?? ""
            if params["cmd"] as? String == "sleep 30" {
                try? await Task.sleep(nanoseconds: 250_000_000)
            }
            return Self.reply(ok: true, result: ["request_id": requestID])
        }
        dispatchedSocketRequests += 1
        guard line == #"{"t":"large-reply"}"# else {
            return Self.reply(ok: false, error: "unknown fixture request")
        }
        return Self.reply(ok: true, result: ["content": String(repeating: "x", count: 1 << 20)])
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
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.setFillColor(red: 0, green: 0, blue: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 1290, height: 2796))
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

    static func pixels(_ image: CGImage) -> Data {
        let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
                                bytesPerRow: image.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return Data(bytes: context.data!, count: image.width * image.height * 4)
    }

    static func main() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: dir) }
        let inner = CommandLine.arguments.contains("--duo-inner")
        let original = frame(width: inner ? 2007 : 1290, height: inner ? 2853 : 2796)
        let server = FixtureServer(frame: original, directory: dir)
        if CommandLine.arguments.contains("--guest-rpc-stdio") {
            server.foldableGuest = true
            server.control?.relayGuestRPC = true
            let cover = CGSize(width: 1398, height: 2034)
            server.viewport = VPhoneDisplayViewport(panel: cover, active: cover, orientation: .portrait)!
        }
        if CommandLine.arguments.contains("--rotated") {
            server.viewport = VPhoneDisplayViewport(panel: server.viewport.panel, active: server.viewport.active, orientation: .landscapeLeft)!
        }
        if CommandLine.arguments.contains("--wire"), let line = readLine() {
            let request = try JSONSerialization.jsonObject(with: Data(line.utf8)) as! [String: Any]
            let reply = try await server.handle(request)
            FileHandle.standardOutput.write(reply)
            return
        }
        func response(_ request: [String: Any]) async throws -> [String: Any] {
            let data = try await server.handle(request)
            precondition(data.last == 0x0a)
            return try JSONSerialization.jsonObject(with: data) as! [String: Any]
        }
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
            precondition(large.count > 1 << 20 && large.last == 0x0a)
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
            let explicitID = UUID().uuidString
            _ = try server.exchange("{\"t\":\"rpc\",\"method\":\"shell.exec\",\"params\":{\"cmd\":\"sleep 30\",\"request_id\":\"\(explicitID)\"}}\n", .disconnectImmediately)
            try await Task.sleep(nanoseconds: 150_000_000)
        }.value
        precondition(server.control?.cancelledRequestIDs.contains(where: { UUID(uuidString: $0) != nil }) == true,
                     "client disconnect during shell.exec must forward shell.cancel")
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

        let png = dir.appendingPathComponent("portrait.PNG")
        let request: [String: Any] = ["t": "screenshot", "save": true, "path": png.path]
        let saved = try await response(request)
        precondition(saved["path"] as? String == png.path && (saved["result"] as? [String: Bool])?["lossless"] == true)
        let stored = CGImageSourceCreateWithURL(png as CFURL, nil)!
        precondition(CGImageSourceGetType(stored) as String? == "public.png")
        precondition(pixels(CGImageSourceCreateImageAtIndex(stored, 0, nil)!) == pixels(original))
        let previewData = Data(base64Encoded: saved["image"] as! String)!
        let previewSource = CGImageSourceCreateWithData(previewData as CFData, nil)!
        let preview = CGImageSourceCreateImageAtIndex(previewSource, 0, nil)!
        precondition(CGImageSourceGetType(previewSource) as String? == "public.jpeg")
        precondition(preview.width == 430 && preview.height == 932)

        func result() async throws -> [String: Any] {
            let reply = try await response(request)
            precondition(reply["path"] as? String == png.path)
            return reply["result"] as? [String: Any] ?? [:]
        }
        func requireUnbound() async throws {
            let reply = try await result()
            precondition(reply["lossless"] as? Bool == true && reply["screen"] == nil)
        }
        let points = ["x": 0, "y": 0, "width": 430, "height": 932]
        let metrics: [String: Any] = ["available": true, "source": "frontboard_default_main", "display_id": 23,
                                      "point_scale": 3, "bounds": points, "reference_bounds": points]
        let active: [String: Any] = ["displayId": 23, "displayType": 0, "pointScale": 3,
                                     "isExternal": false, "isCloning": false, "isCloned": false,
                                     "currentOrientation": "rot0", "bounds": "NSRect: {{0, 0}, {1290, 2796}}",
                                     "current_mode": ["width": 1290, "height": 2796]]
        let dormant: [String: Any] = ["displayId": 9, "displayType": 2, "bounds": "CGRect: {{0, 0}, {0, 0}}"]
        func inventory(_ displays: [[String: Any]]) -> [String: Any] { ["available": true, "displays": displays] }
        let modes = inventory([dormant, active])
        let control = server.control!
        control.metrics = metrics
        control.modes = modes
        let bound = try await result()
        let expected = ["display_id": 23, "width": original.width, "height": original.height, "scale": 3]
        precondition(bound["lossless"] as? Bool == true && bound["screen"] as? [String: Int] == expected)

        for change: [String: Any] in [["display_id": 7], ["display_id": true], ["display_id": NSNull()],
                                      ["point_scale": 2], ["source": "unknown"], ["reference_bounds": ["width": 430]]] {
            control.metrics = metrics.merging(change) { _, new in new }
            try await requireUnbound()
        }
        control.metrics = metrics
        for rows in [[dormant, active, active], [active, active.merging(["displayId": 7]) { _, n in n }],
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
                     Array(repeating: dormant, count: 15) + [active]] {
            control.modes = inventory(rows)
            try await requireUnbound()
        }
        control.modes = modes
        let display = server.screenshotDisplay!
        let other = FixtureDisplay(original)
        server.graphicsDisplays = [other, display]
        try await requireUnbound()
        server.graphicsDisplays = [other]
        try await requireUnbound()
        server.graphicsDisplays = [display]
        display.onCapture = { server.graphicsDisplays = [display, other] }
        try await requireUnbound()
        server.graphicsDisplays = [display]
        display.onCapture = {
            control.metrics["display_id"] = 7
            control.modes = inventory([active.merging(["displayId": 7]) { _, n in n }])
        }
        try await requireUnbound()
        control.metrics = metrics
        control.modes = modes
        display.onCapture = {
            control.modes = inventory([active.merging(["uniqueId": "replaced-panel"]) { _, n in n }])
        }
        try await requireUnbound()
        control.modes = modes
        display.onCapture = {
            server.graphicsDisplays = [other]
            server.screenshotDisplay = other
        }
        let switched = try await result()
        precondition(switched["lossless"] == nil && switched["screen"] == nil)
        server.graphicsDisplays = [display]
        server.screenshotDisplay = display
        display.onCapture = nil

        let absent = dir.appendingPathComponent("absent.png")
        let unsaved = try await response(["t": "screenshot", "save": false, "path": absent.path])
        precondition(unsaved["image"] != nil && unsaved["path"] == nil && !FileManager.default.fileExists(atPath: absent.path))
        let defaultReply = try await response(["t": "screenshot"])
        precondition(defaultReply["path"] as? String == dir.appendingPathComponent("default.jpg").path)
        let portrait = server.viewport
        let landscape = VPhoneDisplayViewport(panel: portrait.panel, active: portrait.active, orientation: .landscapeLeft)!
        server.viewport = landscape
        let rotated = try await response(request)
        precondition(rotated["result"] == nil)
        let fallback = CGImageSourceCreateWithURL(png as CFURL, nil)!
        precondition(pixels(CGImageSourceCreateImageAtIndex(fallback, 0, nil)!) != pixels(original))
        server.viewport = portrait
        server.screenshotDisplay?.onCapture = { server.viewport = landscape }
        let changed = try await response(request)
        precondition(changed["result"] == nil)
        server.viewport = portrait
        server.screenshotDisplay?.onCapture = nil
        server.windowedView = FixtureView()
        server.windowedView?.activePanelPixels = CGSize(width: 600, height: 800)
        let cropped = try await response(request)
        precondition(cropped["result"] == nil)
        // A native panel is independent of the configured host display.
        server.foldableGuest = true
        for (displayID, width, height) in [(1, 1398, 2034), (7, 2007, 2853)] {
            let native = frame(width: width, height: height, texturedRows: 512)
            let nativeData = NSBitmapImageRep(cgImage: native).representation(using: .png, properties: [:])!
            precondition(nativeData.count > 1 << 20, "test each native panel with a PNG larger than 1 MiB")
            let source: [String: Any] = ["display_id": displayID, "frontboard_interface_orientation": 1, "currentOrientation": "rot0",
                                         "bounds_pixels": ["width": native.width, "height": native.height]]
            let capture: [String: Any] = ["available": true, "format": "png", "rotation_applied": 0, "resized": false,
                                          "source": source, "source_after": source, "width": native.width, "height": native.height,
                                          "base64": nativeData.base64EncodedString()]
            server.control?.capture = capture
            let panelReply = try await response(request)
            let panel = panelReply["result"] as! [String: Any]
            precondition(panel["lossless"] as? Bool == true)
            let storedBytes = try Data(contentsOf: png)
            precondition(storedBytes == nativeData)
            let screen = panel["screen"] as! [String: Int]
            precondition(screen == ["width": width, "height": height, "scale": 3, "display_id": displayID])
            let previewOnly = try await response(["t": "screenshot", "save": false])
            let panelPreview = Data(base64Encoded: previewOnly["image"] as! String)!
            let decoded = NSBitmapImageRep(data: panelPreview)!
            precondition(decoded.pixelsWide == width / 3 && decoded.pixelsHigh == height / 3 && previewOnly["path"] == nil)
            print("Panel fixture \(displayID): \(width)×\(height), \(storedBytes.count) PNG bytes matched")
            for invalid: [String: Any] in [["source_after": ["display_id": displayID + 1]], ["width": width + 1],
                                           ["base64": server.jpeg.base64EncodedString()], ["available": false]] {
                server.control?.capture = capture.merging(invalid) { _, replacement in replacement }
                let refused = try await response(request)
                precondition(refused["ok"] as? Bool == false && refused["path"] == nil)
            }
        }
        // A validated guest JPEG can still serve the preview after a native capture refusal.
        server.control?.jpeg = server.jpeg
        server.control?.metrics = ["available": true, "display_id": 1, "point_scale": 3,
                                   "bounds": ["width": 430, "height": 932]]
        let jpegFallback = try await response(request)
        let fallbackResult = jpegFallback["result"] as! [String: Any]
        precondition(fallbackResult["lossless"] == nil && fallbackResult["screen"] != nil)
        print("Capabilities, raw PNG pixels and display identity, topology changes, JPEG preview, save modes, rotation and cropped panel checks passed")
    }
}
