// Test-only boundary double for compiling the real GuestAPI+Input on macOS.
// The legacy tap reproduces icli 0.10.0's primary-scanout normalization.
import Foundation

public enum IcliError: Error {
    case failed(String), unavailable(String)
    public var code: String { switch self { case .failed: "failed"; case .unavailable: "unavailable" } }
    public var message: String { switch self { case let .failed(s), let .unavailable(s): s } }
    public var payload: [String: Any] { ["error": code, "message": message] }
}
public struct InterfaceGeometry {
    public let width: Double
    public let height: Double
    public let referenceWidth: Double
    public let referenceHeight: Double
    public let scale: Double
    public let orientation: Int
    public init(width: Double, height: Double, referenceWidth: Double, referenceHeight: Double, scale: Double, orientation: Int) throws {
        self.width = width
        self.height = height
        self.referenceWidth = referenceWidth
        self.referenceHeight = referenceHeight
        self.scale = scale
        self.orientation = orientation
    }
}
public func withInterfaceGeometry<T>(_ geometry: InterfaceGeometry, _ body: () throws -> T) throws -> T {
    let previous = TestIcli.activeGeometry
    TestIcli.activeGeometry = geometry
    defer { TestIcli.activeGeometry = previous }
    return try body()
}
public enum TouchPhase { case down, up }
public struct TouchEvent {
    public let phase: TouchPhase
    public let x: Double, y: Double
    public init(phase: TouchPhase, x: Double, y: Double, delayMS: Double = 0) {
        self.phase = phase; self.x = x; self.y = y
    }
    public static func list(fromJSON: String) throws -> [TouchEvent] { fatalError("unused") }
}
public struct ElementSelector {
    public let text: String?, identifier: String?, role: String?, match: String
    public let index: Int
    public init(text: String?, identifier: String?, role: String?, match: String, index: Int) throws {
        self.text = text; self.identifier = identifier; self.role = role; self.match = match; self.index = index
    }
}
public enum TestIcli {
    nonisolated(unsafe) public static var primary = (466.0, 678.0)
    nonisolated(unsafe) public static var degrees = 0
    nonisolated(unsafe) public static var bundle = "com.autophone.tap-probe"
    nonisolated(unsafe) public static var elements: [[String: Any]] = []
    nonisolated(unsafe) public static var display: [String: Any] = [:]
    nonisolated(unsafe) public static var afterQuery: (() -> Void)?
    nonisolated(unsafe) public static var injected: [(Double, Double)] = []
    nonisolated(unsafe) public static var failInjection = false
    nonisolated(unsafe) public static var truncated = false
    nonisolated(unsafe) public static var appFrame: [String: Any]?
    nonisolated(unsafe) public static var afterFrameRead: (() -> Void)?
    nonisolated(unsafe) public static var springboardPID: Int = 555
    nonisolated(unsafe) public static var rawFrontmost: [String: Any]?
    nonisolated(unsafe) public static var isLocked: Bool = false
    nonisolated(unsafe) public static var isScreenOff: Bool = false
    nonisolated(unsafe) public static var activeGeometry: InterfaceGeometry?
}

public enum IcliLaunch {
    public static func frontmostApp() -> [String: Any] {
        TestIcli.rawFrontmost ?? ["verified": true, "bundle_id": TestIcli.bundle]
    }
}

public func lockState() -> [String: Any] {
    ["locked": TestIcli.isLocked, "screen_off": TestIcli.isScreenOff]
}

public enum GuestAppLookup {
    public static func running() throws -> [[String: Any]] {
        let bundle = TestIcli.rawFrontmost?["bundle_id"] as? String ?? TestIcli.bundle
        return [["bundle_id": bundle, "pid": bundle == "com.apple.springboard" ? TestIcli.springboardPID : 123]]
    }
}

public func listProcesses(filter: String?) throws -> [String: Any] {
    let rows: [[String: Any]] = [
        ["executable": "/System/Library/CoreServices/SpringBoard.app/SpringBoard", "pid": TestIcli.springboardPID],
    ]
    return ["processes": rows, "count": rows.count]
}

public func interfaceRotationDegrees() -> Int? { TestIcli.degrees }
public func screenInfo() -> [String: Any] {
    let sideways = [90, 270].contains(TestIcli.degrees)
    return ["width": sideways ? TestIcli.primary.1 : TestIcli.primary.0,
            "height": sideways ? TestIcli.primary.0 : TestIcli.primary.1, "orientation": TestIcli.degrees]
}
public func uiElements(maxElements: Int = 250, visibleOnly: Bool = true, clickableOnly: Bool = false,
                       limit: Int? = nil) throws -> [String: Any] {
    TestIcli.afterQuery?()
    var elements = TestIcli.elements.filter { element in
        guard visibleOnly else { return true }
        if let visible = element["visible"] as? Bool { return visible }
        guard let g = TestIcli.activeGeometry,
              let x = element["x"] as? Double, let y = element["y"] as? Double else { return false }
        return x >= 0 && y >= 0 && x < g.width && y < g.height
    }
    if clickableOnly { elements = elements.filter { $0["clickable"] as? Bool == true } }
    if let limit { elements = Array(elements.prefix(limit)) }
    return ["source": "ax", "pid": 123, "elements": elements, "count": elements.count,
            "truncated": TestIcli.truncated]
}
public func waitForElement(_ selector: ElementSelector, appear: Bool, timeout: Double) throws -> [String: Any] {
    // Selection itself belongs to icli; test one exact identifier here.
    let hits = TestIcli.elements.filter { $0["identifier"] as? String == selector.identifier }
    TestIcli.afterQuery?()
    guard hits.indices.contains(selector.index) else { throw IcliError.failed("element wait timed out") }
    return ["element": hits[selector.index]]
}
public func tapElement(_ selector: ElementSelector) throws -> [String: Any] {
    let result = try waitForElement(selector, appear: true, timeout: 0)
    let hit = result["element"] as! [String: Any]
    _ = try tap(x: hit["x"] as! Double, y: hit["y"] as! Double)
    return ["tapped": true, "element": hit]
}
public func tap(x: Double, y: Double) throws -> [String: Any] {
    let (w, h) = TestIcli.activeGeometry.map { ($0.referenceWidth, $0.referenceHeight) } ?? TestIcli.primary
    let degrees = TestIcli.activeGeometry?.orientation ?? TestIcli.degrees
    let point: (Double, Double)
    switch degrees {
    case 90: point = (y / w, 1 - x / h)
    case 180: point = (1 - x / w, 1 - y / h)
    case 270: point = (1 - y / w, x / h)
    default: point = (x / w, y / h)
    }
    TestIcli.injected.append(point)
    return ["x": x, "y": y]
}
public func touchSequence(_ events: [TouchEvent], normalized: Bool) throws -> [String: Any] {
    precondition(normalized && events.count == 2)
    precondition(events[0].phase == .down && events[1].phase == .up)
    precondition(events[0].x == events[1].x && events[0].y == events[1].y)
    if TestIcli.failInjection { throw IcliError.failed("hid unavailable") }
    TestIcli.injected.append((events[0].x, events[0].y))
    return [:]
}
public func takeCString(_ ptr: UnsafeMutablePointer<CChar>?) -> String? {
    guard let ptr else { return nil }
    defer { free(ptr) }
    return String(cString: ptr)
}
public func decodeBridgeJSON(_ raw: String?, _ what: String) throws -> [String: Any] {
    guard let raw, let data = raw.data(using: .utf8),
          let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    else { throw IcliError.failed("invalid json") }
    return json
}
public func pressButton(_ name: String) throws -> [String: Any] { fatalError("unused") }
public func pressKey(_ name: String) throws -> [String: Any] { fatalError("unused") }
public func typeText(_ text: String, delayMS: Double) throws -> [String: Any] { fatalError("unused") }
public func pasteText(_ text: String) throws -> [String: Any] { fatalError("unused") }
public func doubleTap(x: Double, y: Double, interval: Double) throws -> [String: Any] { fatalError("unused") }
public func longPress(x: Double, y: Double, seconds: Double) throws -> [String: Any] { fatalError("unused") }
public func swipe(x1: Double, y1: Double, x2: Double, y2: Double, seconds: Double, steps: Int) throws -> [String: Any] { fatalError("unused") }
public func drag(points: [(Double, Double)], seconds: Double, hold: Double, steps: Int) throws -> [String: Any] { fatalError("unused") }
public func elementAt(x: Double, y: Double) throws -> [String: Any] { fatalError("unused") }
public func recognizeScreen(languages: [String], minConfidence: Float) throws -> [String: Any] { fatalError("unused") }
public func describeScreen() throws -> [String: Any] { fatalError("unused") }

public enum PreferenceValue {
    case string(String)
    case int(Int64)
    case float(Double)
    case bool(Bool)
    case plist(Any)
}

public func writePreference(domain: String, key: String, value: PreferenceValue, notify: String? = nil) throws -> [String: Any] {
    return [:]
}

public func deletePreference(domain: String, key: String, notify: String? = nil) throws -> [String: Any] {
    return [:]
}
