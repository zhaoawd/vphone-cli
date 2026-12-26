import CoreFoundation
import Foundation
import IcliKit
import VphonedNative

// MARK: - Buttons, Text, Gestures

extension GuestAPI {
    // MARK: - Accessibility and OCR

    /// `observed` for `input.*` calls with `observe: true`. `executeInterface` takes `interfaceLock` itself.
    static func liveObservation(
        frontmost: () throws -> [String: Any] = { frontmostApp() },
        tree: () throws -> [String: Any] = { try executeInterface(.uiTree, ["visible_only": true, "max_elements": 500]) },
    ) throws -> [String: Any] {
        try GuestMethodArea.observation(frontmost: frontmost, tree: tree)
    }

    static func executeInterface(_ m: InterfaceMethod, _ params: [String: Any]) throws -> [String: Any] {
        interfaceLock.lock()
        defer { interfaceLock.unlock() }
        switch m {
        case .uiTree, .accessibilityTree:
            if let value = params["nested"] {
                guard let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else {
                    throw GuestAPIError.invalidRequest("nested must be a boolean", hint: "true or false")
                }
            }
            if bool(params, "nested") {
                return try nestedHierarchy(params)
            }
            return try uiElements(
                maxElements: (params["max_elements"] as? NSNumber)?.intValue ?? 500,
                visibleOnly: bool(params, "visible_only", default: true),
                clickableOnly: bool(params, "clickable_only"),
                limit: (params["limit"] as? NSNumber)?.intValue,
            )
        case .uiElementAt:
            return try elementAt(x: requiredNumber(params, "x"), y: requiredNumber(params, "y"))
        case .uiTapElement:
            return try tapInterfaceElement(selector(params))
        case .uiWait, .uiWaitGone:
            // Checked here so the refusal names timeout_ms in milliseconds;
            // IcliKit's own check speaks in seconds.
            let timeout = number(params, "timeout_ms", default: 10000)
            guard timeout.isFinite, (0 ... 60000).contains(timeout) else {
                throw GuestAPIError.invalidRequest("timeout_ms must be 0–60000")
            }
            return try waitForInterfaceElement(selector(params), appear: m == .uiWait, timeout: timeout / 1000)
        case .uiOcr:
            try requireTextRecognition()
            return try GuestTextRecognition.explained {
                try recognizeScreen(
                    languages: params["languages"] as? [String] ?? ["en-US"],
                    minConfidence: Float(number(params, "min_confidence", default: 0.3)),
                )
            }
        case .uiDescribe:
            try requireTextRecognition()
            return try describeForeground()
        case .uiElementActivate, .uiElementFocus, .uiElementSetValue, .uiElementAttributes:
            return try executeElement(m, params)
        case .uiSystemAlert:
            let action = optionalString(params, "action") ?? "inspect"
            let button = optionalString(params, "button")
            let foregroundPID = (try? verifiedForeground().pid) ?? 0
            return try systemAlertResult(vp_ax_system_alert(Int32(foregroundPID), action, button) as? [String: Any])
        }
    }

    private static func systemAlertResult(_ native: [String: Any]?) throws -> [String: Any] {
        guard let native else { throw GuestAPIError.operationFailed("Native system alert call returned nothing") }
        guard let code = native["error"] as? String else { return native }
        let message = native["message"] as? String ?? code
        switch code {
        case "invalid_request": throw GuestAPIError.invalidRequest(message)
        case "not_found": throw GuestAPIError.notFound(message)
        case "unavailable": throw GuestAPIError.unavailable(message)
        default: throw GuestAPIError.operationFailed(message)
        }
    }

    /// IcliKit's OCR is Vision's, which watchOS does not ship: vphoned links
    /// it weakly, so its classes are nil on a watch.
    private static func requireTextRecognition() throws {
        guard NSClassFromString("VNRecognizeTextRequest") != nil else {
            throw GuestAPIError.unavailable("Text recognition needs Vision, which this guest does not have")
        }
    }

    private static func selector(_ params: [String: Any]) throws -> ElementSelector {
        try ElementSelector(
            text: optionalString(params, "text"),
            identifier: optionalString(params, "identifier"),
            role: optionalString(params, "role"),
            match: optionalString(params, "match") ?? "contains",
            index: (params["index"] as? NSNumber)?.intValue ?? 0,
        )
    }

    static func uiElements(
        maxElements: Int = 250,
        visibleOnly: Bool = true,
        clickableOnly: Bool = false,
        limit: Int? = nil
    ) throws -> [String: Any] {
        guard (1 ... 2000).contains(maxElements), limit == nil || (limit! > 0 && limit! <= 2000) else {
            throw IcliError.failed("element limits must be between 1 and 2000")
        }
        let foreground = try verifiedForeground()
        if let before = try elementTapDisplay() {
            let pid = foreground.pid
            if isShellBoard(foreground.bundle) {
                guard let ptr = vp_ax_elements_json(Int32(pid), Int32(maxElements)) else {
                    throw IcliError.failed("AX runtime unavailable")
                }
                var result = try decodeBridgeJSON(takeCString(ptr), "AX response")
                var elements = result["elements"] as? [[String: Any]] ?? []
                if visibleOnly {
                    elements = elements.filter { $0["visible"] as? Bool == true }
                }
                if clickableOnly {
                    elements = elements.filter { $0["clickable"] as? Bool == true }
                }
                if let limit {
                    elements = Array(elements.prefix(limit))
                }
                result["elements"] = elements
                result["count"] = elements.count
                return result
            }
            var frame = vp_element_tap_application_frame(Int32(pid))
            if frame["error"] != nil {
                // The first AX query prepares the requesting client and lets
                // the foreground app load its accessibility bundle. Measure
                // the window again before enumerating any actionable points.
                _ = try foregroundElements(pid: pid, maxElements: 1, visibleOnly: false)
                frame = vp_element_tap_application_frame(Int32(pid))
            }
            guard frame["x"] as? Double == 0, frame["y"] as? Double == 0,
                  let width = frame["width"] as? Double, let height = frame["height"] as? Double else {
                throw GuestAPIError.operationFailed("Full application coordinate space unavailable")
            }
            let sideways = before.degrees == 90 || before.degrees == 270
            let application = try GuestElementTap.Display(name: "application", width: sideways ? height : width,
                height: sideways ? width : height, degrees: before.degrees)
            // icli's visible flag uses the daemon's Main scanout, which can
            // be smaller than the foreground App's inner-panel canvas.
            var result = try foregroundElements(pid: pid, maxElements: maxElements, visibleOnly: false)
            let after = try verifiedForeground()
            guard after == foreground,
                  (result["pid"] as? NSNumber)?.intValue == pid,
                  try elementTapDisplay() == before,
                  NSDictionary(dictionary: frame).isEqual(to: vp_element_tap_application_frame(Int32(pid))) else {
                throw IcliError.failed("Foreground application or display changed during element query; retry")
            }
            var elements = (result["elements"] as? [[String: Any]] ?? []).map { element in
                var element = element
                element["visible"] = GuestElementTap.visible(element, display: application, source: nil)
                return element
            }
            if visibleOnly { elements = elements.filter { $0["visible"] as? Bool == true } }
            if clickableOnly { elements = elements.filter { $0["clickable"] as? Bool == true } }
            if let limit { elements = Array(elements.prefix(limit)) }
            result["elements"] = elements
            result["count"] = elements.count
            return result
        }
        return try semanticElements(
            maxElements: maxElements,
            visibleOnly: visibleOnly,
            clickableOnly: clickableOnly,
            limit: limit
        )
    }

    static func elementAt(x: Double, y: Double) throws -> [String: Any] {
        let foreground = try verifiedForeground()
        if let before = try elementTapDisplay() {
            let report = vp_element_tap_display()
            guard let identifier = report["display_id"] as? NSNumber,
                  CFGetTypeID(identifier) != CFBooleanGetTypeID(), identifier.doubleValue > 0,
                  identifier.doubleValue <= Double(UInt32.max), identifier.doubleValue.rounded() == identifier.doubleValue else {
                throw IcliError.failed("Active AX display identity unavailable")
            }
            let pid = foreground.pid
            let result = vp_ax_display_element_at(Int32(pid), identifier.uint32Value, x, y,
                                                 before.width, before.height, Int32(before.degrees),
                                                 isShellBoard(foreground.bundle))
            if result["fallback"] as? Bool == true {
                guard identifier.uint32Value == 1 else {
                    throw IcliError.unavailable("Display-scoped AX hit testing unavailable")
                }
                return try elementAtForeground(x: x, y: y)
            }
            if let error = result["error"] as? String { throw IcliError.failed(error) }
            guard before == (try elementTapDisplay()),
                  try verifiedForeground() == foreground,
                  (vp_element_tap_display()["display_id"] as? NSNumber)?.uint32Value == identifier.uint32Value else {
                throw IcliError.failed("Foreground application or display changed during hit testing; retry")
            }
            return result
        }
        return try elementAtForeground(x: x, y: y)
    }

    private static func elementTapDisplay() throws -> GuestElementTap.Display? {
        let report = vp_element_tap_display()
        guard report["dual_display"] as? Bool == true else { return nil }
        guard let name = report["name"] as? String,
              let width = report["width"] as? Double, let height = report["height"] as? Double,
              let degrees = interfaceRotationDegrees()
        else {
            throw GuestAPIError.operationFailed(report["error"] as? String ?? "Active display geometry unavailable")
        }
        return try GuestElementTap.Display(name: name, width: width, height: height, degrees: degrees)
    }

    private static func tapInterfaceElement(_ selector: ElementSelector) throws -> [String: Any] {
        guard let before = try elementTapDisplay() else { return try tapSemanticElement(selector) }
        let foreground = try verifiedForeground()
        let bundle = foreground.bundle
        // icli's visible filter uses Main's bounds too. Query unfiltered and
        // test each AX frame against the active panel before selecting a hit.
        let inputScreen = screenInfo()
        let source: GuestElementTap.Display?
        if isShellBoard(bundle) {
            guard let width = inputScreen["width"] as? Double, let height = inputScreen["height"] as? Double,
                  let degrees = (inputScreen["orientation"] as? NSNumber)?.intValue, degrees == before.degrees else {
                throw GuestAPIError.operationFailed("Screen orientation changed before element query; retry")
            }
            let sideways = degrees == 90 || degrees == 270
            source = try GuestElementTap.Display(name: "main", width: sideways ? height : width,
                                                height: sideways ? width : height, degrees: degrees)
        } else { source = nil }
        let query = try uiElements(maxElements: 2000, visibleOnly: false)
        guard query["truncated"] as? Bool != true else {
            throw IcliError.failed("AX query was truncated; narrow the screen before selecting an element")
        }
        let applicationFrame: [String: Any]?
        let application: GuestElementTap.Display?
        let queryPID = (query["pid"] as? NSNumber)?.int32Value ?? Int32(foreground.pid)
        if isShellBoard(bundle) {
            applicationFrame = nil
            application = nil
        } else {
            let frame = vp_element_tap_application_frame(queryPID)
            guard frame["x"] as? Double == 0, frame["y"] as? Double == 0,
                  let width = frame["width"] as? Double, let height = frame["height"] as? Double else {
                throw GuestAPIError.operationFailed("Full application coordinate space unavailable")
            }
            let sideways = before.degrees == 90 || before.degrees == 270
            applicationFrame = frame
            application = try GuestElementTap.Display(name: "application", width: sideways ? height : width,
                height: sideways ? width : height, degrees: before.degrees)
        }
        let hits = (query["elements"] as? [[String: Any]] ?? []).filter {
            matchesInterfaceElement($0, selector) && GuestElementTap.visible($0, display: application ?? before, source: source)
        }
        guard hits.indices.contains(selector.index) else { throw IcliError.failed("element not found") }
        var element = hits[selector.index]
        element["visible"] = true
        guard let x = element["x"] as? Double, let y = element["y"] as? Double else {
            throw IcliError.failed("element has no tap point")
        }
        let after = try verifiedForeground()
        guard after == foreground,
              try elementTapDisplay() == before else {
            throw GuestAPIError.operationFailed("Foreground application or display changed during element query; retry")
        }
        if source != nil {
            guard NSDictionary(dictionary: screenInfo()).isEqual(to: inputScreen) else {
                throw GuestAPIError.operationFailed("Screen geometry changed during element query; retry")
            }
        }
        if let applicationFrame,
           !NSDictionary(dictionary: applicationFrame).isEqual(to: vp_element_tap_application_frame(queryPID)) {
            throw GuestAPIError.operationFailed("Application coordinate space changed during element query; retry")
        }
        let upright = try GuestElementTap.convert(x: x, y: y, display: before, source: source)
        _ = try GuestElementTap.fixedPoint(x: upright.0, y: upright.1, display: application ?? before)
        var raw = element
        if let source {
            // Undo icli's Main-based turn. AXElement takes its original
            // window coordinates and applies the actual scene-host context.
            let point = try GuestElementTap.fixedPoint(x: x, y: y, display: source, validate: false)
            let frame = element["frame"] as! [String: Any]
            let a = try GuestElementTap.fixedPoint(x: frame["x"] as! Double, y: frame["y"] as! Double,
                display: source, validate: false)
            let b = try GuestElementTap.fixedPoint(x: (frame["x"] as! Double) + (frame["width"] as! Double),
                y: (frame["y"] as! Double) + (frame["height"] as! Double), display: source, validate: false)
            raw["x"] = point.0; raw["y"] = point.1
            raw["frame"] = ["x": min(a.0, b.0), "y": min(a.1, b.1),
                            "width": abs(a.0 - b.0), "height": abs(a.1 - b.1)]
        }
        let sent = vp_element_tap_in_context(queryPID, raw)
        guard sent["tapped"] as? Bool == true else {
            throw GuestAPIError.operationFailed(sent["error"] as? String ?? "AX context tap failed")
        }
        return ["tapped": true, "element": element]
    }

    private static func waitForInterfaceElement(
        _ selector: ElementSelector,
        appear: Bool,
        timeout: TimeInterval
    ) throws -> [String: Any] {
        let started = ProcessInfo.processInfo.systemUptime
        repeat {
            let result = try uiElements(maxElements: 2000, visibleOnly: true)
            guard result["truncated"] as? Bool != true else {
                throw IcliError.failed("AX query was truncated; narrow the screen before selecting an element")
            }
            let hits = (result["elements"] as? [[String: Any]] ?? []).filter { matchesInterfaceElement($0, selector) }
            let hit = hits.indices.contains(selector.index) ? hits[selector.index] : nil
            if (hit != nil) == appear {
                let element: [String: Any] = hit ?? [:]
                return [
                    "found": hit != nil,
                    "disappeared": hit == nil,
                    "waited_ms": Int((ProcessInfo.processInfo.systemUptime - started) * 1000),
                    "element": element,
                ]
            }
            let remaining = timeout - (ProcessInfo.processInfo.systemUptime - started)
            if remaining <= 0 { break }
            Thread.sleep(forTimeInterval: min(0.3, remaining))
        } while ProcessInfo.processInfo.systemUptime - started <= timeout
        throw IcliError.failed("element wait timed out")
    }

    /// Preserve ElementSelector.matches from pinned icli 0.10.0. That method
    /// is internal to IcliKit, and its public tap/wait paths filter on Main.
    private static func matchesInterfaceElement(_ element: [String: Any], _ selector: ElementSelector) -> Bool {
        if let role = selector.role {
            if role == "control" {
                if element["clickable"] as? Bool != true { return false }
            } else if role != "element", element["role"] as? String != role { return false }
        }
        if let identifier = selector.identifier {
            return element["identifier"] as? String == identifier || element["label"] as? String == identifier
        }
        guard let text = selector.text else { return false }
        return ["label", "identifier", "value"].contains {
            let value = element[$0] as? String ?? ""
            return selector.match == "exact" ? value.compare(text, options: .caseInsensitive) == .orderedSame
                : value.localizedCaseInsensitiveContains(text)
        }
    }
}
