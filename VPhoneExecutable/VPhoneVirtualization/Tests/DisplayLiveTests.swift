import Foundation
import ImageIO
import Vision
import VPhoneCoreKit

/// Exercise the running host, including its default input previews. Run only on
/// an isolated Duo with English Settings at its root, General or Accessibility,
/// or pass --setup-languages for the initial language picker.
@main
struct VPhoneDisplayLiveTests {
    typealias JSON = [String: Any]

    struct Failure: Error, CustomStringConvertible {
        let description: String
        init(_ message: String) { description = message }
    }

    enum Panel {
        case outer, inner
        var id: Int { self == .outer ? 1 : 7 }
        var degrees: Int { self == .outer ? 0 : 90 }
        var width: Int { self == .outer ? 466 : 951 }
        var height: Int { self == .outer ? 678 : 669 }
        var pixels: [Int] { [width * 3, height * 3] }

        func matches(_ metrics: JSON, _ orientation: JSON) -> Bool {
            guard let bounds = metrics["bounds"] as? JSON, let reference = metrics["reference_bounds"] as? JSON else { return false }
            return metrics["source"] as? String == "frontboard_default_main" && metrics["available"] as? Bool == true
                && metrics["display_id"] as? Int == id && metrics["point_scale"] as? Int == 3
                && bounds["width"] as? Int == width && bounds["height"] as? Int == height
                && reference["width"] as? Int == min(width, height) && reference["height"] as? Int == max(width, height)
                && orientation["degrees"] as? Int == degrees
        }
    }

    let socket: String
    let output: URL
    let setupLanguages: Bool
    let settings = "com.apple.Preferences"

    func request(_ message: JSON) throws -> JSON {
        guard let reply = VPhoneControlSocket.send(message, socketPath: socket, timeout: 35, maximumReply: 4 << 20),
              reply["ok"] as? Bool == true else {
            throw Failure("Host request failed: \(message)")
        }
        return reply
    }

    func rpc(_ method: String, _ params: JSON = [:]) throws -> JSON {
        try VPhoneControlSocket.rpc(method, params: params, socketPath: socket, timeout: 35)
    }

    func record(_ json: JSON, _ name: String) throws {
        let data = try JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted, .sortedKeys])
        try data.write(to: output.appendingPathComponent(name + ".json"), options: .withoutOverwriting)
    }

    func requireDisplay(_ panel: Panel) throws {
        if !setupLanguages {
            let app = try rpc("apps.foreground")
            guard app["verified"] as? Bool == true, app["bundle_id"] as? String == settings else {
                throw Failure("Cannot verify Settings on the requested panel. Inspect the guest before retrying.")
            }
        }
        guard try panel.matches(rpc("display.metrics"), rpc("display.orientation")) else {
            throw Failure("Cannot verify the requested display and orientation")
        }
    }

    func posture(_ panel: Panel) throws {
        _ = try rpc("display.posture", ["hinge": panel == .outer ? "closed" : "open-flat", "orientation": "portrait"])
        let start = ContinuousClock.now
        var requestedRotation = false
        var stable = 0
        repeat {
            Thread.sleep(forTimeInterval: 0.4)
            let orientation = try rpc("display.orientation")
            let metrics = try rpc("display.metrics")
            if panel.matches(metrics, orientation) {
                stable += 1
                if stable == 3 { return }
            } else {
                stable = 0
                if panel == .inner, !requestedRotation, ContinuousClock.now > start + .seconds(3),
                   metrics["display_id"] as? Int == panel.id, orientation["degrees"] as? Int != panel.degrees {
                    _ = try rpc("display.rotation", ["orientation": "90"])
                    requestedRotation = true
                }
            }
        } while ContinuousClock.now < start + .seconds(15)
        throw Failure("Timed out waiting for display \(panel.id) at \(panel.degrees) degrees")
    }

    // MARK: - Decode both exported files and inline previews

    func decode(_ data: Data, type: String, pixels: [Int]) throws -> CGImage {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetType(source) as String? == type, CGImageSourceGetStatus(source) == .statusComplete,
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
              [image.width, image.height] == pixels else { throw Failure("Expected complete \(type) at \(pixels)") }
        return image
    }

    func preview(_ reply: JSON, _ panel: Panel, _ name: String) throws {
        // AutoPhone uses this descriptor to validate the attached JPEG,
        // including the replies to tap and swipe.
        guard let result = reply["result"] as? JSON, let screen = result["screen"] as? JSON,
              screen["display_id"] as? Int == panel.id, screen["point_scale"] as? Int == 3,
              screen["scale"] as? Int == 3, screen["width"] as? Int == panel.pixels[0],
              screen["height"] as? Int == panel.pixels[1] else {
            throw Failure("\(name) has no matching preview geometry for display \(panel.id)")
        }
        guard let encoded = reply["image"] as? String, let data = Data(base64Encoded: encoded) else {
            throw Failure("\(name) returned no preview")
        }
        try data.write(to: output.appendingPathComponent(name + ".jpg"), options: .withoutOverwriting)
        _ = try decode(data, type: "public.jpeg", pixels: [panel.width, panel.height])
    }

    func snapshot(_ panel: Panel, _ name: String) throws -> [Label] {
        try requireDisplay(panel)
        let file = output.appendingPathComponent(name + ".png")
        let reply = try request(["t": "screenshot", "save": true, "format": "png", "path": file.path])
        guard reply["path"] as? String == file.path, let result = reply["result"] as? JSON,
              result["lossless"] as? Bool == true else {
            throw Failure("\(name) expected a lossless PNG for panel \(panel.id) at \(panel.pixels)")
        }
        let image = try decode(Data(contentsOf: file), type: "public.png", pixels: panel.pixels)
        try preview(reply, panel, name)
        // capture_pixels samples a separate image (guest JPEG when headless).
        // Only screenshot_pixels describes the upright input coordinate space.
        guard let geometry = try request(["t": "display.geometry"])["result"] as? JSON,
              geometry["configured_pixels"] as? [Int] == Panel.outer.pixels,
              geometry["screenshot_pixels"] as? [Int] == panel.pixels,
              geometry["input_orientation"] as? Int == panel.degrees else {
            throw Failure("\(name) screenshot and input geometry disagree")
        }
        if geometry["windowed"] as? Bool == true {
            guard let view = geometry["view"] as? JSON,
                  let rect = view["display_rect"] as? [NSNumber], rect.count == 4,
                  rect[2].doubleValue > 0, rect[3].doubleValue > 0 else {
                throw Failure("\(name) window has an empty input area")
            }
        }
        let labels = try recognize(image)
        try record(["screenshot": result, "geometry": geometry, "metrics": try rpc("display.metrics"),
                    "orientation": try rpc("display.orientation"),
                    "labels": labels.map { ["text": $0.text, "x": $0.x, "y": $0.y] as JSON }], name)
        print("\(name) display \(panel.id), PNG \(panel.pixels), JPEG \(panel.width)×\(panel.height), capture_pixels \(geometry["capture_pixels"] ?? "unavailable")")
        return labels
    }

    // MARK: - Read-only Settings navigation

    /// Vision returns normalized bottom-left rectangles. Use the leading edge
    /// and midline in top-left Settings points, then send full screenshot pixels.
    struct Label {
        let text: String
        let x: Int
        let y: Int
    }

    func recognize(_ image: CGImage) throws -> [Label] {
        let request = VNRecognizeTextRequest()
        request.recognitionLanguages = ["en-US"]
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        try VNImageRequestHandler(cgImage: image).perform([request])
        return (request.results ?? []).compactMap { observation in
            guard let candidate = observation.topCandidates(1).first, candidate.confidence >= 0.8 else { return nil }
            let box = observation.boundingBox
            return Label(text: candidate.string, x: Int(box.minX * CGFloat(image.width / 3)),
                         y: Int((1 - box.midY) * CGFloat(image.height / 3)))
        }
    }

    struct Page {
        let title: String
        let rows: [String: Int]

        init(languages labels: [Label], on panel: Panel) throws {
            title = "Languages"
            let column = panel == .outer ? 44 : 300
            let languages: Set<String> = ["English", "Español", "Français", "Deutsch", "Русский", "Português", "Italiano"]
            let visible = labels.filter { abs($0.x - column) <= 12 && languages.contains($0.text) }
            rows = Dictionary(grouping: visible, by: \.text).compactMapValues { $0.count == 1 ? $0.first?.y : nil }
            guard rows.count >= 3 else { throw Failure("Cannot identify the Setup Assistant language picker") }
        }

        init(_ labels: [Label], _ panel: Panel) throws {
            let column = panel == .outer ? 0 : 320
            let titles = labels.filter { (column ... (column + 320)).contains($0.x) && $0.y < 235 }.map(\.text)
            // The title scrolls off both the cover screen and scrolled iOS 27.2
            // detail panes. Identify the page by its visible title, or by at
            // least three distinct rows aligned in the active column.
            let columnRows = Set(labels.filter { abs($0.x - column - 80) <= 12 }.map(\.text))
            let rootRows = Set(["Airplane Mode", "Bluetooth", "Battery", "Appearance", "Camera", "Control Center",
                                "Display & Brightness", "Home Screen & App Library", "Privacy & Security"])
            let generalRows = Set(["About", "Software Update", "iPhone Storage", "AppleCare & Warranty", "AirDrop",
                                   "AirPlay & Continuity", "Picture in Picture", "Screen Capture", "CarPlay",
                                   "AutoFill & Passwords", "Background App Refresh", "Date & Time", "Dictionary", "Fonts"])
            let accessibilityRows = Set(["VoiceOver", "Zoom", "Hover Text", "Display & Text Size", "Motion",
                                         "Read & Speak", "Live Recognition", "Audio Descriptions", "Touch",
                                         "Switch Control", "Voice Control", "AssistiveTouch", "Subtitles & Captioning"])
            let visibleRootRows = rootRows.intersection(columnRows)
            let visibleGeneralRows = generalRows.intersection(columnRows)
            let visibleAccessibilityRows = accessibilityRows.intersection(columnRows)
            if panel == .outer && (titles.contains("Settings") || visibleRootRows.count >= 3) {
                title = "Settings"
            } else if let detail = ["General", "Accessibility"].first(where: titles.contains) {
                title = detail
            } else if visibleGeneralRows.count >= 3 {
                title = "General"
            } else if visibleAccessibilityRows.count >= 3 {
                title = "Accessibility"
            } else {
                throw Failure("Unrecognized Settings page. Inspect the PNG and open English Settings > General before retrying.")
            }
            // Ignore headings, section descriptions, accessory controls and
            // the other pane. The row labels align at x=80 or x=400.
            let visible = labels.filter { abs($0.x - column - 80) <= 12 && (70 ... 654).contains($0.y) }
            rows = Dictionary(grouping: visible, by: \.text).compactMapValues { $0.count == 1 ? $0.first?.y : nil }
            guard rows.count >= 3 else { throw Failure("Cannot identify a scrollable \(title) list. Inspect the PNG.") }
        }
    }

    func input(_ message: JSON, _ panel: Panel, _ name: String) throws -> [Label] {
        try requireDisplay(panel)
        try record(message, name + "-request")
        // Exercise the default attachment. Never retry a completed touch when
        // a preview is missing or a postcondition cannot be verified.
        let reply = try request(message)
        try preview(reply, panel, name + "-attached")
        return try snapshot(panel, name)
    }

    func swipe(_ panel: Panel, _ before: Page, _ name: String) throws {
        // On repeated runs the selected pane can already be scrolled down.
        let first = ["Settings": "Airplane Mode", "General": "About", "Accessibility": "VoiceOver", "Languages": "English"]
        let upward = (before.rows[first[before.title] ?? ""] ?? 0) > 145
        let x = panel == .outer ? 180 : 550
        let start = upward ? 510 : 310
        let end = upward ? 310 : 510
        let labels = try input(["t": "swipe", "x1": x * 3, "y1": start * 3, "x2": x * 3,
                                "y2": end * 3, "ms": 800, "delay": 1200], panel, name)
        let after = setupLanguages ? try Page(languages: labels, on: panel) : try Page(labels, panel)
        var offsets: [String: Int] = [:]
        for (text, y) in before.rows {
            guard let newY = after.rows[text] else { continue }
            offsets[text] = newY - y
        }
        try record(["title": before.title, "after": after.title, "row_offsets_points": offsets], name + "-movement")
        let signed = offsets.values.map { upward ? -$0 : $0 }.filter { $0 >= 60 }
        guard before.title == after.title, signed.contains(where: { shift in signed.filter { abs($0 - shift) <= 12 }.count >= 2 }) else {
            throw Failure("\(name) did not move two matching rows together in the requested direction: \(offsets)")
        }
        print("\(name) \(before.title) row offsets in points \(offsets)")
    }

    func run() throws {
        let flags = try request(["t": "capabilities"])
        let info = try rpc("device.info")
        guard info["model"] as? String == "iPhone19,4", flags["guest_connected"] as? Bool == true,
              let features = flags["guest_capabilities"] as? [String], features.contains("display_capture_active"),
              let screen = flags["screen"] as? JSON, screen["width"] as? Int == 1398, screen["height"] as? Int == 2034 else {
            throw Failure("Expected a connected iPhone Duo with its standard dual-panel configuration")
        }
        try record(info.filter { ["model", "ios_version", "ios_build", "agent"].contains($0.key) }, "guest")
        _ = try rpc("screen.unlock", ["timeout_ms": 30000])
        try posture(.outer)
        if setupLanguages {
            // Scroll only. Do not select a language, a region or any agreement.
            do {
                for (panel, name) in [(Panel.outer, "outer"), (.inner, "inner"), (.outer, "closed")] {
                    if name != "outer" { try posture(panel) }
                    let before = try Page(languages: snapshot(panel, name), on: panel)
                    try swipe(panel, before, name + "-swipe")
                }
            } catch {
                do { try posture(.outer) } catch { print("Failed to restore the cover display: \(error)") }
                throw error
            }
            print("Duo Setup Assistant swipes passed. Evidence in \(output.path)")
            return
        }
        _ = try rpc("apps.launch", ["bundle_id": settings])
        Thread.sleep(forTimeInterval: 2)
        try swipe(.outer, Page(snapshot(.outer, "outer"), .outer), "outer-swipe")

        do {
            try posture(.inner)
            let labels = try snapshot(.inner, "inner")
            let before = try Page(labels, .inner)
            let sidebar = labels.filter { (55 ... 90).contains($0.x) && (80 ... 575).contains($0.y) }
            let general = sidebar.filter { $0.text == "General" }
            let accessibility = sidebar.filter { $0.text == "Accessibility" }
            guard general.count == 1, accessibility.count == 1, (45 ... 60).contains(accessibility[0].y - general[0].y) else {
                throw Failure("Cannot verify adjacent General and Accessibility rows. Inspect inner.png before retrying.")
            }
            let target = before.title == "General" ? accessibility[0] : general[0]
            let after = try input(["t": "tap", "x": 330, "y": target.y * 3, "delay": 1200], .inner, "inner-tap")
            let selected = try Page(after, .inner)
            guard selected.title == target.text else { throw Failure("Expected \(target.text), observed \(selected.title)") }
            print("inner-tap \(before.title) → \(selected.title)")
            try swipe(.inner, selected, "inner-swipe")
        } catch {
            do { try posture(.outer) } catch { print("Failed to restore the cover display: \(error)") }
            throw error
        }
        try posture(.outer)
        _ = try snapshot(.outer, "closed")
        print("Duo live display tests passed. Evidence in \(output.path)")
    }

    static func main() {
        do {
            let args = CommandLine.arguments
            let setupLanguages = args.count == 4 && args[3] == "--setup-languages"
            guard args.count == 3 || setupLanguages, args[1].hasPrefix("/"), args[2].hasPrefix("/") else {
                throw Failure("Usage: display-live-tests /path/to/isolated/vphone.sock /path/to/new-evidence-directory [--setup-languages]")
            }
            let files = FileManager.default
            guard try files.attributesOfItem(atPath: args[1])[.type] as? FileAttributeType == .typeSocket else {
                throw Failure("Expected an existing VM control socket")
            }
            let output = URL(fileURLWithPath: args[2], isDirectory: true).standardizedFileURL
            try files.createDirectory(at: output, withIntermediateDirectories: true)
            guard try files.contentsOfDirectory(atPath: output.path).isEmpty else { throw Failure("Use an empty evidence directory") }
            try Self(socket: args[1], output: output, setupLanguages: setupLanguages).run()
        } catch {
            FileHandle.standardError.write(Data("Display live test failed: \(error)\n".utf8))
            exit(1)
        }
    }
}
