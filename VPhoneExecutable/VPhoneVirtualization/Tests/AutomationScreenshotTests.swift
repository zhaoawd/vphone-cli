@main @MainActor enum AutomationScreenshotTests {
    static func frame(width: Int, height: Int) -> CGImage {
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.setFillColor(red: 0, green: 0, blue: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 1290, height: 2796))
        context.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
        context.fill(CGRect(x: 1, y: 0, width: 1, height: height))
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
        let caps = try await response(["t": "capabilities"])
        let commands = caps["commands"] as! [String: Bool]
        precondition(caps["protocol"] as? String == "upstream_v1" && commands["screenshot"] == true)
        precondition(commands["location_current"] == true && commands["location_stop"] == true && commands["camera_present"] == false)
        precondition(commands["shell"] == false)
        precondition(commands["ipa_install_preflight"] == false)
        server.control?.guestCapabilities += ["location_owned", "vcam_receipt_v3", "autophone_shell_operations_v1"]
        server.cameraServer = FixtureControl()
        let mediaCaps = try await response(["t": "capabilities"])
        let mediaCommands = mediaCaps["commands"] as! [String: Bool]
        precondition(mediaCommands["shell"] == true)
        precondition(mediaCommands["ipa_install_preflight"] == false)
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
        let native = frame(width: 2007, height: 2853)
        let nativeData = NSBitmapImageRep(cgImage: native).representation(using: .png, properties: [:])!
        let source: [String: Any] = ["display_id": 7, "frontboard_interface_orientation": 1, "currentOrientation": "rot0",
                                     "bounds_pixels": ["width": native.width, "height": native.height]]
        let capture: [String: Any] = ["available": true, "format": "png", "rotation_applied": 0, "resized": false,
                                      "source": source, "source_after": source, "width": native.width, "height": native.height,
                                      "base64": nativeData.base64EncodedString()]
        server.foldableGuest = true
        server.control?.capture = capture
        let panelReply = try await response(request)
        let panel = panelReply["result"] as! [String: Any]
        precondition(panel["lossless"] as? Bool == true)
        let storedBytes = try Data(contentsOf: png)
        precondition(storedBytes == nativeData)
        let screen = panel["screen"] as! [String: Int]
        precondition(screen == ["width": 2007, "height": 2853, "scale": 3, "display_id": 7])
        let previewOnly = try await response(["t": "screenshot", "save": false])
        let panelPreview = Data(base64Encoded: previewOnly["image"] as! String)!
        let decoded = NSBitmapImageRep(data: panelPreview)!
        precondition(decoded.pixelsWide == 669 && decoded.pixelsHigh == 951 && previewOnly["path"] == nil)
        for invalid: [String: Any] in [["source_after": ["display_id": 1]], ["width": 1398],
                                       ["base64": server.jpeg.base64EncodedString()], ["available": false]] {
            server.control?.capture = capture.merging(invalid) { _, replacement in replacement }
            let refused = try await response(request)
            precondition(refused["ok"] as? Bool == false && refused["path"] == nil)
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
