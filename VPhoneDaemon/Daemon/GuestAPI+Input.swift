import CoreFoundation
import Foundation
import IcliKit
import VphonedNative

// MARK: - Buttons, Text, Gestures

extension GuestAPI {
    /// Text, gestures, keys, element taps and passcode entry share one turn so
    /// two callers never interleave keystrokes or passcode digits.
    static let inputTurn = GuestTurn()

    static func acquireInputTurn(timeout: TimeInterval = 30) throws {
        try inputTurn.acquire(
            timeout: timeout,
            busyMessage: "another input call is running; try again",
            goneMessage: "the client disconnected before input ran",
        )
    }

    static func releaseInputTurn() {
        inputTurn.release()
    }

    /// Gesture coordinates are screen points, as `device.screen` reports them.
    static func executeInput(_ m: InputMethod, _ params: [String: Any]) throws -> [String: Any] {
        try acquireInputTurn()
        defer { releaseInputTurn() }
        switch m {
        case .inputButton:
            return try pressButton(string(params, "name"))
        case .inputKey:
            return try pressKey(string(params, "name"))
        case .inputType:
            var stopped = false
            var result = try typeText(string(params, "text"), delayMS: number(params, "delay_ms", default: 30)) {
                if GuestRequestContext.isCancelled {
                    stopped = true
                    return true
                }
                return false
            }
            if stopped {
                throw GuestAPIError.operationFailed("input.type stopped because the client disconnected")
            }
            result["stopped"] = nil // icli's addition, for callers that can stop it
            return result
        case .inputPaste:
            return try pasteText(string(params, "text"))
        case .inputTap:
            let x = try requiredNumber(params, "x"), y = try requiredNumber(params, "y")
            return try withActivePointGeometry { try tap(x: x, y: y) }
        case .inputDoubleTap:
            let x = try requiredNumber(params, "x"), y = try requiredNumber(params, "y")
            let interval = number(params, "interval", default: 0.1)
            return try withActivePointGeometry { try doubleTap(x: x, y: y, interval: interval) }
        case .inputLongPress:
            let x = try requiredNumber(params, "x"), y = try requiredNumber(params, "y")
            let seconds = number(params, "seconds", default: 1)
            return try withActivePointGeometry { try longPress(x: x, y: y, seconds: seconds) }
        case .inputSwipe:
            guard let from = params["from"] as? [NSNumber], from.count == 2,
                  let to = params["to"] as? [NSNumber], to.count == 2
            else {
                throw GuestAPIError.invalidRequest("from and to must be [x, y] pairs")
            }
            let x1 = from[0].doubleValue, y1 = from[1].doubleValue
            let x2 = to[0].doubleValue, y2 = to[1].doubleValue
            let seconds = number(params, "seconds", default: 0.3)
            let steps = (params["steps"] as? NSNumber)?.intValue ?? 20
            return try withActivePointGeometry { try swipe(x1: x1, y1: y1, x2: x2, y2: y2, seconds: seconds, steps: steps) }
        case .inputDrag:
            guard let rows = params["points"] as? [[NSNumber]], rows.count >= 2,
                  rows.allSatisfy({ $0.count == 2 })
            else {
                throw GuestAPIError.invalidRequest("points must be at least two [x, y] pairs")
            }
            let points = rows.map { ($0[0].doubleValue, $0[1].doubleValue) }
            let seconds = number(params, "seconds", default: 0.5), hold = number(params, "hold", default: 0.5)
            let steps = (params["steps"] as? NSNumber)?.intValue ?? 20
            _ = try withActivePointGeometry { try drag(points: points, seconds: seconds, hold: hold, steps: steps) }
            // `points` is the name of this count before `count`; kept for older clients.
            return ["count": rows.count, "points": rows.count]
        case .inputTouchSequence:
            guard let events = params["events"] as? [[String: Any]] else {
                throw GuestAPIError.invalidRequest("events must be an array of {phase, x, y, delay_ms}")
            }
            let json = try String(decoding: JSONSerialization.data(withJSONObject: events), as: UTF8.self)
            let parsed = try TouchEvent.list(fromJSON: json)
            let normalized = bool(params, "normalized", default: true)
            if normalized { return try touchSequence(parsed, normalized: true) }
            return try withActivePointGeometry { try touchSequence(parsed, normalized: false) }
        }
    }

    // MARK: - Accessibility and OCR

    /// Serializes Vision text recognition (`ui.ocr` and `ui.describe`) so
    /// concurrent callers do not stack multiple Vision recognition sessions
    /// (~110 MiB each), while keeping `ui.ocr` off `interfaceLock`.
    /// Lock order when both are needed (`ui.describe`): `interfaceLock` -> `ocrLock`.
    static let ocrLock = NSLock()

    /// `observed` for `input.*` calls with `observe: true`. `executeInterface` takes `interfaceLock` itself.
    static func liveObservation(
        frontmost: () throws -> [String: Any] = { frontmostApp() },
        tree: () throws -> [String: Any] = { try executeInterface(.uiTree, ["visible_only": true, "max_elements": 500]) },
    ) throws -> [String: Any] {
        try GuestMethodArea.observation(frontmost: frontmost, tree: tree)
    }

    static func executeInterface(_ m: InterfaceMethod, _ params: [String: Any]) throws -> [String: Any] {
        switch m {
        case .uiOcr:
            try requireTextRecognition()
            return try ocrLock.withLock {
                try GuestTextRecognition.explained {
                    try recognizeScreen(
                        languages: params["languages"] as? [String] ?? ["en-US"],
                        minConfidence: Float(number(params, "min_confidence", default: 0.3)),
                    )
                }
            }
        case .uiWait, .uiWaitGone:
            // Checked here so the refusal names timeout_ms in milliseconds;
            // IcliKit's own check speaks in seconds. Each poll locks
            // `interfaceLock` only around its AX query, never while sleeping.
            let timeout = number(params, "timeout_ms", default: 10000)
            guard timeout.isFinite, (0 ... 60000).contains(timeout) else {
                throw GuestAPIError.invalidRequest("timeout_ms must be 0–60000")
            }
            return try waitForSemanticElement(selector(params), appear: m == .uiWait, timeout: timeout / 1000)
        case .uiTapElement:
            return try tapInterfaceElement(selector(params))
        case .uiTree, .accessibilityTree:
            return try interfaceLock.withLock {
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
            }
        case .uiElementAt:
            return try interfaceLock.withLock {
                try elementAt(x: requiredNumber(params, "x"), y: requiredNumber(params, "y"))
            }
        case .uiDescribe:
            return try interfaceLock.withLock {
                try requireTextRecognition()
                return try ocrLock.withLock {
                    try describeForeground()
                }
            }
        case .uiElementActivate, .uiElementFocus, .uiElementSetValue, .uiElementAttributes:
            return try interfaceLock.withLock {
                try executeElement(m, params)
            }
        case .uiSystemAlert:
            return try interfaceLock.withLock {
                let action = optionalString(params, "action") ?? "inspect"
                let button = optionalString(params, "button")
                let foregroundPID = (try? verifiedForeground().pid) ?? 0
                return try systemAlertResult(vp_ax_system_alert(Int32(foregroundPID), action, button) as? [String: Any])
            }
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

    // MARK: - Duo panel coordinates

    /// Keep the application frame used for clipping until the AX context tap.
    /// SpringBoard and PineBoard have no app frame. Their AX points are in Main's coordinates.
    private struct PanelGeometry {
        let panel: GuestElementTap.Display
        let foreground: ForegroundApp
        let frame: [String: Any]?
        let canvas: GuestElementTap.Display

        init(_ panel: GuestElementTap.Display) throws {
            self.panel = panel
            foreground = try GuestAPI.verifiedForeground()
            if GuestAPI.isShellBoard(foreground.bundle) {
                frame = nil
                canvas = panel
                return
            }
            let pid = foreground.pid
            var bounds = vp_element_tap_application_frame(Int32(pid))
            if bounds["error"] != nil {
                // The first AX query can enable the app's accessibility bundle.
                _ = try GuestAPI.foregroundElements(pid: pid, maxElements: 1, visibleOnly: false)
                bounds = vp_element_tap_application_frame(Int32(pid))
            }
            guard bounds["x"] as? Double == 0, bounds["y"] as? Double == 0,
                  let width = bounds["width"] as? Double, let height = bounds["height"] as? Double else {
                throw GuestAPIError.operationFailed("Full application coordinate space unavailable")
            }
            frame = bounds
            let sideways = panel.degrees == 90 || panel.degrees == 270
            canvas = try GuestElementTap.Display(name: "application", width: sideways ? height : width,
                                                 height: sideways ? width : height, degrees: panel.degrees)
        }

        func confirm() throws {
            guard try GuestAPI.verifiedForeground() == foreground, try GuestAPI.elementTapDisplay() == panel else {
                throw IcliError.failed("Foreground application or display changed during element query; retry")
            }
            if let frame, !NSDictionary(dictionary: frame).isEqual(to: vp_element_tap_application_frame(Int32(foreground.pid))) {
                throw GuestAPIError.operationFailed("Application frame changed during element query; retry")
            }
        }

        func elements(maxElements: Int, visibleOnly: Bool, clickableOnly: Bool = false, limit: Int? = nil,
                      source: GuestElementTap.Display? = nil) throws -> [String: Any] {
            // Main may be smaller than the active canvas. Shell trees retain icli's
            // visibility flags, while shell taps undo Main's rotation before clipping.
            let visibility: (([String: Any]) -> Bool)? = frame == nil && source == nil ? nil : {
                GuestElementTap.visible($0, display: canvas, source: source)
            }
            let result = try GuestAPI.foregroundElements(pid: foreground.pid, maxElements: maxElements,
                visibleOnly: visibleOnly, clickableOnly: clickableOnly, limit: limit, visibility: visibility)
            try confirm()
            return result
        }
    }

    static func uiElements(maxElements: Int, visibleOnly: Bool = true,
                           clickableOnly: Bool = false, limit: Int? = nil) throws -> [String: Any] {
        guard let panel = try elementTapDisplay() else {
            return try semanticElements(maxElements: maxElements, visibleOnly: visibleOnly,
                                        clickableOnly: clickableOnly, limit: limit)
        }
        return try PanelGeometry(panel).elements(maxElements: maxElements, visibleOnly: visibleOnly,
                                                 clickableOnly: clickableOnly, limit: limit)
    }

    static func elementAt(x: Double, y: Double) throws -> [String: Any] {
        if let before = try elementTapDisplay() {
            let foreground = try verifiedForeground()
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
        // Resolve under interfaceLock, then release it before waiting for input.
        let performTap = try interfaceLock.withLock { try prepareInterfaceTap(selector) }
        try acquireInputTurn()
        defer { releaseInputTurn() }
        let element: [String: Any] = try performTap()
        return ["tapped": true, "element": element]
    }

    private static func prepareInterfaceTap(_ selector: ElementSelector) throws -> () throws -> [String: Any] {
        guard let before = try elementTapDisplay() else { return try prepareSemanticTap(selector) }
        let snapshot = try PanelGeometry(before)
        let source: GuestElementTap.Display?
        let inputScreen: [String: Any]?
        if snapshot.frame == nil {
            let screen = screenInfo()
            inputScreen = screen
            guard let width = screen["width"] as? Double, let height = screen["height"] as? Double,
                  let degrees = (screen["orientation"] as? NSNumber)?.intValue, degrees == before.degrees else {
                throw GuestAPIError.operationFailed("Screen orientation changed before element query; retry")
            }
            let sideways = degrees == 90 || degrees == 270
            source = try GuestElementTap.Display(name: "main", width: sideways ? height : width,
                                                height: sideways ? width : height, degrees: degrees)
        } else {
            inputScreen = nil
            source = nil
        }
        let query = try snapshot.elements(maxElements: 2000, visibleOnly: true, source: source)
        guard let element = try semanticSelection(query, selector: selector) else { throw IcliError.failed("element not found") }
        guard let x = element["x"] as? Double, let y = element["y"] as? Double else {
            throw IcliError.failed("element has no tap point")
        }
        let upright = try GuestElementTap.convert(x: x, y: y, display: before, source: source)
        _ = try GuestElementTap.fixedPoint(x: upright.0, y: upright.1, display: snapshot.canvas)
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
        return {
            try snapshot.confirm()
            if let inputScreen, !NSDictionary(dictionary: screenInfo()).isEqual(to: inputScreen) {
                throw GuestAPIError.operationFailed("Screen geometry changed during element query; retry")
            }
            let sent = vp_element_tap_in_context(Int32(snapshot.foreground.pid), raw)
            guard sent["tapped"] as? Bool == true else {
                throw GuestAPIError.operationFailed(sent["error"] as? String ?? "AX context tap failed")
            }
            return element
        }
    }
}
