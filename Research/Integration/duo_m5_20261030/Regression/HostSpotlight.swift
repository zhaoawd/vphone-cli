// Compile with xcrun swiftc HostSpotlight.swift -o <probe>.
// Run <probe> running <isolated-vm-pid> <vm-window-title>, then shut down
// that VM and run <probe> exited <same-pid>. Requires an unlocked desktop.
import AppKit
import ApplicationServices
import Carbon.HIToolbox

struct CheckError: Error, CustomStringConvertible {
    let description: String
    init(_ message: String) { description = message }
}

func wait(_ seconds: Double) {
    let end = Date(timeIntervalSinceNow: seconds)
    while Date() < end {
        if let event = NSApp.nextEvent(matching: .any, until: end, inMode: .default, dequeue: true) {
            NSApp.sendEvent(event)
        }
        NSApp.updateWindows()
    }
}

func frontPID() -> pid_t? {
    NSWorkspace.shared.frontmostApplication?.processIdentifier
}

func focusedTitle(_ pid: pid_t) -> String? {
    if pid == getpid() { return NSApp.keyWindow?.title }
    var window: CFTypeRef?
    guard AXUIElementCopyAttributeValue(AXUIElementCreateApplication(pid), kAXFocusedWindowAttribute as CFString, &window) == .success,
          let window, CFGetTypeID(window) == AXUIElementGetTypeID() else { return nil }
    var title: CFTypeRef?
    guard AXUIElementCopyAttributeValue(window as! AXUIElement, kAXTitleAttribute as CFString, &title) == .success else { return nil }
    return title as? String
}

func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
    return value
}

func hasSearchField(_ element: AXUIElement, depth: Int = 0) -> Bool {
    if attribute(element, kAXIdentifierAttribute) as? String == "SpotlightSearchField" { return true }
    guard depth < 10, let children = attribute(element, kAXChildrenAttribute) as? [AXUIElement] else { return false }
    return children.contains { hasSearchField($0, depth: depth + 1) }
}

func spotlightWindows() throws -> [Int] {
    guard let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
        throw CheckError("Window server unavailable")
    }
    return windows.compactMap { window in
        guard let owner = window[kCGWindowOwnerPID as String] as? pid_t,
              let identifier = NSRunningApplication(processIdentifier: owner)?.bundleIdentifier,
              identifier == "com.apple.Spotlight" || identifier == "com.apple.campo",
              let bounds = window[kCGWindowBounds as String] as? [String: Double],
              (bounds["Width"] ?? 0) > 100, (bounds["Height"] ?? 0) > 20,
              (window[kCGWindowAlpha as String] as? Double ?? 0) > 0 else { return nil }
        if identifier == "com.apple.campo" {
            // On macOS 27 the Siri process can also present Spotlight.
            let app = AXUIElementCreateApplication(owner)
            guard let panels = attribute(app, kAXWindowsAttribute) as? [AXUIElement],
                  panels.contains(where: { hasSearchField($0) }) else { return nil }
        }
        return window[kCGWindowNumber as String] as? Int
    }
}

func sendKey(_ code: Int, command: Bool) throws {
    let source = CGEventSource(stateID: .hidSystemState)
    var keys: [(Int, Bool, CGEventFlags)] = [(code, true, []), (code, false, [])]
    if command {
        keys = [(kVK_Command, true, .maskCommand), (code, true, .maskCommand),
                (code, false, .maskCommand), (kVK_Command, false, [])]
    }
    let events = try keys.map { key, down, flags in
        guard let event = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(key), keyDown: down) else {
            throw CheckError("Could not create keyboard event")
        }
        if key == kVK_Command { event.type = .flagsChanged }
        event.flags = flags
        return event
    }
    for event in events {
        event.post(tap: .cghidEventTap)
        wait(0.05)
    }
}

func check(_ label: String, app: NSRunningApplication, title: String, expectVisible: Bool) throws {
    let pid = app.processIdentifier
    func matchesFocus() -> Bool {
        guard frontPID() == pid, let actual = focusedTitle(pid) else { return false }
        return actual == title || (label == "vm-focused" && actual.hasPrefix(title + " – "))
    }
    let target = AXUIElementCreateApplication(pid)
    _ = app.activate(options: [.activateAllWindows])
    for attempt in 0..<50 {
        if matchesFocus() { break }
        if attempt.isMultiple(of: 10) {
            AXUIElementSetAttributeValue(target, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
            if pid == getpid() {
                NSApp.windows.first(where: { $0.title == title })?.makeKeyAndOrderFront(nil)
            } else if let main = attribute(target, kAXMainWindowAttribute) {
                AXUIElementPerformAction(main as! AXUIElement, kAXRaiseAction as CFString)
            }
        }
        wait(0.1)
    }
    wait(0.3)
    guard matchesFocus() else {
        throw CheckError("\(label): expected PID \(pid), window \(title) | front=\(frontPID() ?? -1) target_title=\(focusedTitle(pid) ?? "<none>")")
    }
    guard try spotlightWindows().isEmpty else { throw CheckError("\(label): Spotlight already visible") }
    print("\(label) focus_pid=\(pid) focus_title=\(focusedTitle(pid) ?? title) spotlight_before=[]")
    try sendKey(kVK_Space, command: true)
    var observed: [Int] = []
    var lostFocus = false
    for _ in 0..<40 {
        wait(0.075)
        observed = try spotlightWindows()
        if !observed.isEmpty { break }
        if frontPID() != pid { lostFocus = true }
    }
    print("\(label) spotlight_after=\(observed) front_after=\(NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "<none>")")
    if !observed.isEmpty {
        // Use the same global toggle to close the panel we just opened.
        try sendKey(kVK_Space, command: true)
        for _ in 0..<30 {
            wait(0.1)
            if try spotlightWindows().isEmpty { break }
        }
        guard try spotlightWindows().isEmpty else { throw CheckError("\(label): Spotlight still visible") }
    }
    guard expectVisible == !observed.isEmpty else { throw CheckError("\(label): unexpected Spotlight visibility") }
    if !expectVisible, lostFocus || !matchesFocus() {
        throw CheckError("\(label): lost VM focus during observation")
    }
}

do {
    let args = CommandLine.arguments
    guard args.count >= 3, let pid = pid_t(args[2]), pid > 1,
          (args[1] == "running" && args.count == 4) || (args[1] == "exited" && args.count == 3) else {
        throw CheckError("Expected running <vm-pid> <vm-window-title> or exited <same-pid>")
    }
    guard AXIsProcessTrusted(), CGPreflightPostEventAccess() else { throw CheckError("Accessibility or event posting unavailable") }
    guard let session = CGSessionCopyCurrentDictionary() as? [String: Any],
          session["CGSSessionScreenIsLocked"] as? Bool != true else { throw CheckError("Desktop unavailable") }
    let running = args[1] == "running"
    let application = NSApplication.shared
    application.setActivationPolicy(.regular)
    application.finishLaunching()
    wait(0.5)
    let window = NSWindow(contentRect: NSRect(x: 120, y: 120, width: 360, height: 100),
                          styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.title = "VPhone Spotlight Acceptance"
    defer { window.close() }
    if running {
        guard let vm = NSRunningApplication(processIdentifier: pid),
              vm.executableURL?.lastPathComponent == "vphone-vm" else { throw CheckError("VM PID unavailable") }
        try check("vm-focused", app: vm, title: args[3], expectVisible: false)
    } else {
        guard kill(pid, 0) == -1, errno == ESRCH else { throw CheckError("VM PID still exists") }
    }
    window.makeKeyAndOrderFront(nil)
    try check(running ? "host-focused" : "vm-exited", app: .current, title: window.title, expectVisible: true)
    if running, kill(pid, 0) != 0 { throw CheckError("VM exited before host control finished") }
} catch {
    fputs("\(error)\n", stderr)
    exit(1)
}
