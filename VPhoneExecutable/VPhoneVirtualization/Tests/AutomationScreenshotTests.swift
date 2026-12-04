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
        let original = frame(width: 1290, height: 2796)
        let server = FixtureServer(frame: original, directory: dir)
        func response(_ request: [String: Any]) async throws -> [String: Any] {
            let data = try await server.handle(request)
            precondition(data.last == 0x0a)
            return try JSONSerialization.jsonObject(with: data) as! [String: Any]
        }
        let control = server.control!
        let caps = try await response(["t": "capabilities"])
        let commands = caps["commands"] as! [String: Bool]
        precondition(caps["protocol"] as? String == "upstream_v1" && commands["screenshot"] == true)
        precondition(commands["location_current"] == true && commands["location_stop"] == true && commands["camera_present"] == false)
        precondition(commands["shell"] == false)
        control.guestCapabilities += ["location_owned", "vcam_receipt_v3", "shell_exec"]
        server.cameraServer = FixtureControl()
        let mediaCaps = try await response(["t": "capabilities"])
        let mediaCommands = mediaCaps["commands"] as! [String: Bool]
        precondition(mediaCommands["shell"] == true)
        for name in ["location", "location_source_set", "location_stream_start", "location_stream_push",
                     "location_source_control", "location_source_status", "location_source_stop",
                     "camera_present", "camera_status", "camera_stop"] {
            precondition(mediaCommands[name] == true)
        }
        server.cameraServer?.isConnected = false
        let noCamera = try await response(["t": "capabilities"])
        precondition((noCamera["commands"] as! [String: Bool])["camera_present"] == false)
        control.isConnected = false
        let offline = try await response(["t": "capabilities"])
        precondition((offline["commands"] as? [String: Bool])?["screenshot"] == false)
        precondition((offline["guest_capabilities"] as? [String]) == [])
        control.isConnected = true
        let absent = dir.appendingPathComponent("preview.png")
        let previewOnly = try await response(["t": "screenshot", "path": absent.path, "save": false])
        precondition(previewOnly["image"] != nil && previewOnly["path"] == nil)
        precondition(!FileManager.default.fileExists(atPath: absent.path))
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

        let defaultReply = try await response(["t": "screenshot"])
        precondition(defaultReply["path"] as? String == dir.appendingPathComponent("default.jpg").path)
        let portrait = server.viewport
        let landscape = VPhoneDisplayViewport(panel: portrait.panel, active: portrait.active, orientation: .landscapeLeft)!
        server.viewport = landscape
        let rotated = try await response(request)
        precondition(rotated["result"] == nil)
        let fallback = CGImageSourceCreateWithURL(png as CFURL, nil)!
        precondition(pixels(CGImageSourceCreateImageAtIndex(fallback, 0, nil)!) != pixels(original))
        print("Standard display screenshot tests passed")
    }
}
