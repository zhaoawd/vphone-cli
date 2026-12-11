import AppKit
import Foundation
import ImageIO
import Virtualization
import VPhoneCoreKit

// MARK: - Host Control Socket

/// Lightweight Unix domain socket server that accepts automation commands from
/// local processes (e.g. Claude Code via `nc -U`).  One JSON line in, one JSON
/// line out, then the connection closes.
///
/// Each connection is served on its own, so a slow request (a screenshot, a
/// long `rpc`) does not hold up other clients. Requests from different
/// clients may interleave; input events sent by one client stay in order.
///
/// The socket exists in both windowed and headless launches. With a window,
/// taps and swipes go through the VM view and the compact image is captured
/// from the display. Headless, taps and swipes go to vphoned's `input.touch`
/// and the image comes from the guest's `screen.screenshot`.
///
/// Every response includes an `"image"` field with a compact base64-encoded
/// color JPEG of the current screen (unless `"screen":false` is sent).
///
/// Supported commands:
///   {"t":"capabilities"}                        → guest connectivity and supported host commands
///   {"t":"screenshot","save":false}             → compact preview only
///   {"t":"screenshot"}                          → full-res save to Desktop (or explicit path)
///   {"t":"screenshot","path":"/tmp/shot.png"}   → save to explicit path (PNG/JPEG by extension)
///   {"t":"tap","x":645,"y":1398}                → tap at pixel coordinates
///   {"t":"swipe","x1":645,"y1":2600,"x2":645,"y2":1400,"ms":300}  → swipe
///   {"t":"key","name":"home"}                   → hardware key (home/power/volup/voldown)
///   {"t":"key","name":"cmd+v"}                  → any other name goes to vphoned `input.key`
///   {"t":"hostkey","keys":"ctrl+space"}         → the same key events a Mac keyboard gives the VM
///                                                 window, through `VPhoneApplication` and the virtual
///                                                 keyboard (windowed launches only)
///   {"t":"type","text":"Hello"}                 → set guest clipboard
///   {"t":"ping"}                                → vphoned request/response
///   {"t":"rpc","method":"input.type","params":{"text":"ls\n"}}
///                                               → any vphoned method; its result is in `"result"`.
///                                                 When vphoned refuses it, `"error"` is the message
///                                                 and `"guest_error"` vphoned's whole error object
///                                                 (`code`, `message`, `results`, `reason`, `errno` …)
///   {"t":"push","local":"/abs/host/file","path":"/abs/guest/file","mode":"755"}
///                                               → streams a host file into the guest through vphoned's
///                                                 `PUT /v1/files/content`, any size. A `path` ending in `/`
///                                                 takes the host file's name; `mode` defaults to the host
///                                                 file's permissions. `"result"` has `path`, `local`, `size`
///   {"t":"pull","path":"/abs/guest/file","local":"/abs/host/file"}
///                                               → streams a guest file to the host; `local` may be a
///                                                 directory. The file replaces `local` only once complete
///   {"t":"network"}                             → the NIC's state, in `"result"`
///   {"t":"network","link":"down"}               → unplug (`up` replugs); not saved
///   {"t":"balloon"}                             → VirtIO memory balloon telemetry in `"result"`
///   {"t":"balloon","target_mb":4096}            → set target guest RAM in MiB (pauses auto unless `"auto":true`)
///   {"t":"balloon","min_mb":4096,"auto":true}   → set elastic floor in MiB and enable closed-loop watermark control
///   {"t":"pause"}                               → stops the guest where it is (see `VPhoneVirtualMachine.pause()`);
///                                                 requests that need the guest fail until `{"t":"resume"}`.
///                                                 Both do nothing when the guest is already so, and send no
///                                                 screen image. `"result"` has `paused`, and `paused_seconds`
///                                                 while paused
///   {"t":"memory.dump","path":"/abs/new/folder"}
///                                               → saves the guest's memory cores (see `VPhoneMemoryDump`)
///                                                 into a new folder; the guest pauses while they are
///                                                 taken. `"result"` lists each core's `file`, `bytes` and
///                                                 `stored_bytes`, with `capture_seconds` and `write_seconds`
///   {"t":"memory.dump","path":"/abs/new/folder","physical":true}
///                                               → saves the guest's RAM by guest physical address as
///                                                 `physical.elf` (see `VPhonePhysicalMemoryDump`)
///   {"t":"process.dump","pid":123,"path":"/abs/new/folder","name":"SpringBoard"}
///                                               → saves one guest process's resident memory as a Mach-O
///                                                 core, read from the host through the guest kernel's page
///                                                 tables (see `VPhoneProcessMemoryDump`). `name`, optional,
///                                                 must match the process's `p_comm`. `"result"` has `file`,
///                                                 `name`, `segments`, `bytes`, `paused_seconds` and
///                                                 `threads` (the LC_THREADs in the core), with
///                                                 `threads_error` when none could be read, and
///                                                 `live_threads` (threads with the registers of the vCPU
///                                                 running them), with `live_registers_error` when the
///                                                 kernel debug stub could not be read
///                                               → with `physical`, and for `process.dump`, `"result"` also has
///                                                 `resume_error` when the dump was saved but the guest
///                                                 could not be resumed
///
/// All commands except "capabilities", "screenshot", "rpc", "push", "pull",
/// "network", "balloon", "memory.dump", "process.dump", "camera_*" and "location_source_*"
/// wait briefly then capture a compact screen image returned as
/// `"image":"<base64>"` in the response.
/// Pass `"screen":false` to skip the capture; "rpc" captures only when sent
/// `"screen":true`.
@MainActor
class VPhoneHostAutomationServer {
    private enum HostControlError: Error, CustomStringConvertible {
        case guestNotConnected
        case guestTouchUnavailable
        case inputGeometryUnavailable

        var description: String {
            switch self {
            case .guestNotConnected: "guest not connected"
            case .guestTouchUnavailable: "no VM window, and the guest does not support touch input"
            case .inputGeometryUnavailable: "the current input display geometry is unavailable"
            }
        }
    }

    private let socketPath: String
    private var listenFD: Int32 = -1
    private let acceptQueue = DispatchQueue(label: "vphone.hostcontrol.accept")
    private nonisolated static let clientQueue = DispatchQueue(
        label: "vphone.hostcontrol.client",
        attributes: .concurrent,
    )

    private weak var captureView: VPhoneVirtualMachineView?
    private(set) var boundSocket: VPhoneUnixSocket.BoundPath?
    private var screenRecorder = VPhoneScreenRecorder()
    private weak var control: VPhoneGuestControl?
    weak var cameraServer: VPhoneCameraServer?
    weak var locationProvider: VPhoneLocationProvider?
    private(set) var systemLocation: VPhoneSystemLocationAutomation?
    /// For the `network` command; nil until the VM exists.
    weak var virtualMachine: VPhoneVirtualMachine?

    /// Matches vphoned's JSON body limit, so an `rpc` line is never refused
    /// here that the guest would accept.
    private nonisolated static let maximumRequestLength = 1 << 20
    private nonisolated static let connections = DispatchSemaphore(value: 64)

    /// Screen pixel dimensions for coordinate mapping.
    private var foldableGuest = false
    private var screenWidth: Int = 1290
    private var screenHeight: Int = 2796

    /// Compact screenshot scale factor (1/3 = 430x932).
    private static let compactScale = 3

    init(socketPath: String) {
        self.socketPath = socketPath
    }

    /// `captureView` is nil for a headless launch.
    func start(
        captureView: VPhoneVirtualMachineView?,
        screenRecorder: VPhoneScreenRecorder,
        control: VPhoneGuestControl,
        screenWidth: Int,
        screenHeight: Int,
        foldableGuest: Bool,
    ) {
        self.captureView = captureView
        self.screenRecorder = screenRecorder
        self.control = control
        self.systemLocation = VPhoneSystemLocationAutomation(control: control,
            stateURL: URL(fileURLWithPath: socketPath).deletingLastPathComponent().appendingPathComponent("autophone-location-source.json"),
            ownershipCheck: { [weak self, weak control] in
                guard control?.syncsHostLocation != true, self?.locationProvider?.isReplaying != true else {
                    throw VPhoneSystemLocationError(code: "location_owner_conflict", message: "GUI location source is active")
                }
            })
        if control.isConnected { Task { [weak self] in await self?.systemLocation?.controller.reapplyAfterReconnect() } }
        self.screenWidth = screenWidth
        self.screenHeight = screenHeight
        self.foldableGuest = foldableGuest

        VPhoneUnixSocket.removeStale(at: socketPath)

        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else {
            print("[hostctl] failed to create socket: \(String(cString: strerror(errno)))")
            return
        }

        // A machine deep in the library (a template being built) has a path
        // longer than sun_path; it is bound through a short link to its folder.
        let bindResult: Int32? = VPhoneUnixSocket.withAddressablePath(socketPath) { path in
            var addr = sockaddr_un()
            addr.sun_family = sa_family_t(AF_UNIX)
            let pathBytes = path.utf8CString
            guard pathBytes.count <= MemoryLayout.size(ofValue: addr.sun_path) else { return nil }
            withUnsafeMutablePointer(to: &addr.sun_path) { ptr in
                ptr.withMemoryRebound(to: CChar.self, capacity: pathBytes.count) { dst in
                    for (i, byte) in pathBytes.enumerated() {
                        dst[i] = byte
                    }
                }
            }
            let addrLen = socklen_t(MemoryLayout<sockaddr_un>.size)
            return withUnsafePointer(to: &addr) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                    bind(fd, sockPtr, addrLen)
                }
            }
        }
        guard let bindResult else {
            print("[hostctl] socket path too long")
            close(fd)
            return
        }
        guard bindResult == 0 else {
            print("[hostctl] bind failed: \(String(cString: strerror(errno)))")
            close(fd)
            return
        }

        guard let entry = VPhoneUnixSocket.BoundPath(socketPath) else {
            close(fd)
            return
        }
        guard chmod(socketPath, 0o600) == 0 else {
            print("[hostctl] chmod failed: \(String(cString: strerror(errno)))")
            entry.unlinkIfUnchanged()
            close(fd)
            return
        }
        guard listen(fd, SOMAXCONN) == 0 else {
            print("[hostctl] listen failed: \(String(cString: strerror(errno)))")
            entry.unlinkIfUnchanged()
            close(fd)
            return
        }

        boundSocket = entry
        listenFD = fd
        print("[hostctl] listening on \(socketPath)")

        let capturedFD = fd
        acceptQueue.async { [weak self] in
            Self.acceptLoop(listenFD: capturedFD, controller: self)
        }
    }

    func stop() {
        boundSocket?.unlinkIfUnchanged()
        boundSocket = nil
        if listenFD >= 0 {
            // Wake the blocked accept before a VM restart creates a new socket.
            shutdown(listenFD, SHUT_RDWR)
            close(listenFD)
            listenFD = -1
        }
    }

    // MARK: - Commands

    private func respond(to line: String) async -> Data {
        guard let data = line.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = json["t"] as? String
        else {
            return Self.reply(ok: false, error: "invalid JSON")
        }

        // Whether to include a compact screenshot in the response (default: true)
        let wantScreen = json["screen"] as? Bool ?? true
        // Delay before screenshot (ms) — lets animations settle
        let screenDelay = json["delay"] as? Int ?? 500

        // A paused guest gets the input together at the resume, where a swipe
        // arrives as a tap. Requests through vphoned are refused by `control`.
        if ["tap", "swipe", "key", "hostkey"].contains(type), virtualMachine?.isPaused == true {
            return Self.reply(ok: false, error: VPhoneGuestControl.ControlError.guestPaused.description)
        }

        do {
            switch type {
            case "ping":
                try await connectedControl().sendPing()
                return Self.reply(ok: true)

            case "capabilities":
                return try capabilitiesReply()

            case "screenshot":
                return try await screenshotReply(json)

            case "display.geometry":
                var result: [String: Any] = [
                    "configured_pixels": [screenWidth, screenHeight], "windowed": windowedView != nil,
                ]
                if let frame = await captureScreenImage() { result["capture_pixels"] = [frame.width, frame.height] }
                if let view = windowedView { result["view"] = view.inputGeometryReport() }
                if let geometry = try? await automationInputGeometry() {
                    let upright = geometry.screenshotSize
                    result["screenshot_pixels"] = [Double(upright.width), Double(upright.height)]
                    result["input_orientation"] = geometry.orientation.rawValue
                }
                return Self.reply(ok: true, result: result)

            case "tap":
                guard let x = json["x"] as? Double, let y = json["y"] as? Double else {
                    return Self.reply(ok: false, error: "tap requires x and y (pixel coordinates)")
                }
                try await tap(x: x, y: y)

            case "swipe":
                guard let x1 = json["x1"] as? Double, let y1 = json["y1"] as? Double,
                      let x2 = json["x2"] as? Double, let y2 = json["y2"] as? Double
                else {
                    return Self.reply(ok: false, error: "swipe requires x1, y1, x2, y2")
                }
                try await swipe(x1: x1, y1: y1, x2: x2, y2: y2, durationMs: json["ms"] as? Int ?? 300)

            case "key":
                guard let name = json["name"] as? String else {
                    return Self.reply(
                        ok: false,
                        error: "key requires name (home/power/volup/voldown, or a keyboard key such as return or cmd+v)",
                    )
                }
                try await pressKey(name)

            case "hostkey":
                guard let keys = json["keys"] as? String else {
                    return Self.reply(ok: false, error: "hostkey requires keys, such as ctrl+space, fn, esc or vk:0x66")
                }
                guard let view = windowedView else {
                    return Self.reply(ok: false, error: "hostkey needs a VM window; this launch is headless")
                }
                try await VPhoneHostKeyEvents.press(keys, in: view)

            case "type":
                guard let text = json["text"] as? String else {
                    return Self.reply(ok: false, error: "type requires text")
                }
                try await connectedControl().clipboardSet(text: text)
                // Not a copy the user made, so leaving the window does not
                // put it on the Mac clipboard.
                captureView?.clipboardSync?.adoptGuestClipboard()

            case "camera_present", "camera_status", "camera_stop":
                guard let cameraServer, let control else { return Self.reply(ok: false, error: "camera unavailable") }
                let result = await VPhoneCameraAutomation(camera: cameraServer, control: control).handle(type, json)
                if result["ok"] as? Bool == true { return Self.reply(ok: true, result: result) }
                return try JSONSerialization.data(withJSONObject: result) + [0x0A]

            case "location_source_set", "location_stream_start", "location_stream_push", "location_source_control", "location_source_status", "location_source_stop":
                guard let systemLocation else { return Self.reply(ok: false, error: "location controller unavailable") }
                let value = await systemLocation.handle(type, json)
                if value["ok"] as? Bool == true { return Self.reply(ok: true, result: value) }
                return try JSONSerialization.data(withJSONObject: value) + [0x0A]

            case "rpc":
                guard let method = json["method"] as? String, !method.isEmpty else {
                    return Self.reply(ok: false, error: "rpc requires method (a vphoned method such as input.key)")
                }
                guard let params = (json["params"] ?? [String: Any]()) as? [String: Any] else {
                    return Self.reply(ok: false, error: "rpc params must be an object")
                }
                let result: [String: Any]
                do {
                    result = try await connectedControl().rpcAfterQueuedInput(method, params: params)
                } catch let failure as VPhoneGuestControl.GuestRPCFailure {
                    // `error` stays the message older clients read.
                    return Self.reply(ok: false, error: failure.message, guestError: failure.body)
                }
                let wantRPCScreen = json["screen"] as? Bool ?? false
                let image = wantRPCScreen ? await settledCompactScreenshot(delayMs: screenDelay) : nil
                return Self.reply(ok: true, image: image, result: result)

            case "push":
                guard let local = json["local"] as? String, local.hasPrefix("/"),
                      var path = json["path"] as? String, path.hasPrefix("/")
                else {
                    return Self.reply(ok: false, error: "push requires local (an absolute host path) and path (an absolute guest path)")
                }
                var status = stat()
                guard stat(local, &status) == 0, status.st_mode & S_IFMT == S_IFREG else {
                    return Self.reply(ok: false, error: "push: \(local) is not a readable regular file")
                }
                if path.hasSuffix("/") {
                    path += (local as NSString).lastPathComponent
                }
                // The host file's permissions unless the request names others,
                // so a pushed executable stays executable.
                let mode = json["mode"] as? String ?? String(status.st_mode & 0o777, radix: 8)
                let size = try await connectedControl().pushFile(
                    from: URL(fileURLWithPath: local), to: path, permissions: mode,
                )
                return Self.reply(ok: true, result: ["path": path, "local": local, "size": size])

            case "pull":
                guard let path = json["path"] as? String, path.hasPrefix("/"),
                      let local = json["local"] as? String, local.hasPrefix("/")
                else {
                    return Self.reply(ok: false, error: "pull requires path (an absolute guest path) and local (an absolute host path)")
                }
                var destination = URL(fileURLWithPath: local)
                var isDirectory: ObjCBool = false
                if FileManager.default.fileExists(atPath: local, isDirectory: &isDirectory), isDirectory.boolValue {
                    destination.appendPathComponent((path as NSString).lastPathComponent)
                }
                let size = try await connectedControl().pullFile(path, to: destination)
                return Self.reply(ok: true, result: ["path": path, "local": destination.path, "size": size])

            case "network":
                guard let virtualMachine else {
                    return Self.reply(ok: false, error: "the VM is not running")
                }
                if let link = json["link"] as? String {
                    guard link == "up" || link == "down" else {
                        return Self.reply(ok: false, error: "link must be up or down")
                    }
                    try virtualMachine.setNetworkLink(up: link == "up")
                }
                return Self.reply(ok: true, result: virtualMachine.networkStatus)

            case "balloon":
                guard let virtualMachine else {
                    return Self.reply(ok: false, error: "the VM is not running")
                }
                let targetMB = (json["target_mb"] as? NSNumber)?.intValue
                let minMB = (json["min_mb"] as? NSNumber)?.intValue
                let clearMin = (json["clear_min"] as? Bool) ?? false
                let auto = json["auto"] as? Bool
                let reclaimNow = (json["reclaim_now"] as? Bool) ?? false
                if targetMB != nil || minMB != nil || clearMin || auto != nil || reclaimNow {
                    let updated = try await virtualMachine.applyBalloonControl(
                        targetMB: targetMB,
                        minMB: minMB,
                        clearMin: clearMin,
                        auto: auto,
                        reclaimNow: reclaimNow,
                    )
                    return Self.reply(ok: true, result: updated)
                }
                return Self.reply(ok: true, result: virtualMachine.balloonStatus)

            case "pause", "resume":
                guard let virtualMachine else {
                    return Self.reply(ok: false, error: "the VM is not running")
                }
                if type == "pause" {
                    try await virtualMachine.pause()
                } else {
                    try await virtualMachine.resume()
                }
                return Self.reply(ok: true, result: virtualMachine.pauseStatus)

            case "memory.dump":
                guard let virtualMachine else {
                    return Self.reply(ok: false, error: "the VM is not running")
                }
                guard let path = json["path"] as? String, path.hasPrefix("/") else {
                    return Self.reply(
                        ok: false,
                        error: "memory.dump requires path (an absolute host path for a new folder)",
                    )
                }
                let machine = URL(fileURLWithPath: socketPath).deletingLastPathComponent().lastPathComponent
                if json["physical"] as? Bool == true {
                    let dump = try await VPhonePhysicalMemoryDump.save(
                        from: virtualMachine,
                        machineName: machine,
                        to: URL(fileURLWithPath: path).standardizedFileURL,
                    )
                    return Self.reply(ok: true, path: dump.folder.path, result: [
                        "file": dump.file.path,
                        "bytes": dump.bytes,
                        "stored_bytes": dump.storedBytes,
                        "paused_seconds": VPhoneMemoryDump.tenths(dump.pausedSeconds),
                    ].merging(dump.resumeFailure.map { ["resume_error": $0] } ?? [:]) { $1 })
                }
                let dump = try await VPhoneMemoryDump.save(
                    from: virtualMachine,
                    machineName: machine,
                    to: URL(fileURLWithPath: path).standardizedFileURL,
                )
                return Self.reply(ok: true, path: dump.folder.path, result: [
                    "cores": dump.cores.map { core in
                        [
                            "name": core.name,
                            "file": core.file.path,
                            "bytes": core.bytes,
                            "stored_bytes": core.storedBytes,
                        ] as [String: Any]
                    },
                    "capture_seconds": VPhoneMemoryDump.tenths(dump.captureSeconds),
                    "write_seconds": VPhoneMemoryDump.tenths(dump.writeSeconds),
                ])

            case "process.dump":
                guard let virtualMachine else {
                    return Self.reply(ok: false, error: "the VM is not running")
                }
                guard let pid = VPhoneProcessMemoryDump.parsePID(json["pid"]),
                      let path = json["path"] as? String, path.hasPrefix("/")
                else {
                    return Self.reply(
                        ok: false,
                        error: "process.dump requires pid (a positive 32-bit integer) and path (an absolute host path for a new folder)",
                    )
                }
                let machine = URL(fileURLWithPath: socketPath).deletingLastPathComponent().lastPathComponent
                let dump = try await VPhoneProcessMemoryDump.save(
                    from: virtualMachine,
                    machineName: machine,
                    pid: pid,
                    expectedName: .init(text: json["name"] as? String),
                    to: URL(fileURLWithPath: path).standardizedFileURL,
                )
                return Self.reply(ok: true, path: dump.folder.path, result: [
                    "file": dump.file.path,
                    "pid": Int(dump.pid),
                    "name": dump.name,
                    "segments": dump.segments,
                    "bytes": dump.bytes,
                    "unreadable_bytes": dump.unreadableBytes,
                    "paused_seconds": VPhoneMemoryDump.tenths(dump.pausedSeconds),
                    "kernel_uuid": dump.kernelUUID,
                    "symbol_map": dump.symbolMap,
                    "threads": dump.threads,
                    "live_threads": dump.liveThreads,
                ].merging(dump.resumeFailure.map { ["resume_error": $0] } ?? [:]) { $1 }
                    .merging(dump.threadsError.map { ["threads_error": $0] } ?? [:]) { $1 }
                    .merging(dump.liveError.map { ["live_registers_error": $0] } ?? [:]) { $1 })

            default:
                return Self.reply(ok: false, error: "unknown command: \(type)")
            }
        } catch {
            return Self.reply(ok: false, error: "\(error)")
        }

        let image = wantScreen ? await settledCompactScreenshot(delayMs: screenDelay) : nil
        return Self.reply(ok: true, image: image)
    }

    private func connectedControl() throws -> VPhoneGuestControl {
        guard let control, control.isConnected else { throw HostControlError.guestNotConnected }
        return control
    }

    /// The VM view, when this launch has a window to inject events into.
    private var windowedView: VPhoneVirtualMachineView? {
        guard let captureView, captureView.window != nil else { return nil }
        return captureView
    }

    private func pressKey(_ name: String) async throws {
        let control = try connectedControl()
        let hidKey: (page: UInt32, usage: UInt32)? = switch name {
        case "home": (0x0C, 0x40)
        case "power": (0x0C, 0x30)
        case "side": (0x0C, 0x95) // An Apple Watch's side button.
        case "volup": (0x0C, 0xE9)
        case "voldown": (0x0C, 0xEA)
        default: nil
        }
        if let hidKey {
            control.sendHIDPress(page: hidKey.page, usage: hidKey.usage)
        } else {
            // vphoned's `input.key` owns keyboard names and
            // modifier combinations such as "cmd+v".
            _ = try await control.callAfterQueuedInput("input.key", params: ["name": name])
        }
    }

    // MARK: - Touch

    private func tap(x: Double, y: Double) async throws {
        let geometry = try await automationInputGeometry()
        let panelPoint = geometry.panelPoint(fromScreenshot: CGPoint(x: x, y: y))
        if let view = windowedView {
            view.injectTap(pixelX: panelPoint.x, pixelY: panelPoint.y, screenWidth: Int(geometry.panel.width), screenHeight: Int(geometry.panel.height))
            return
        }
        let control = try touchControl()
        let point = normalizedPoint(pixelX: panelPoint.x, pixelY: panelPoint.y, panel: geometry.panel)
        control.sendTouch(phase: 0, x: point.x, y: point.y)
        try? await Task.sleep(for: .milliseconds(80))
        control.sendTouch(phase: 3, x: point.x, y: point.y)
    }

    /// Returns once the swipe has finished, in either mode.
    private func swipe(x1: Double, y1: Double, x2: Double, y2: Double, durationMs: Int) async throws {
        let geometry = try await automationInputGeometry()
        let first = geometry.panelPoint(fromScreenshot: CGPoint(x: x1, y: y1))
        let last = geometry.panelPoint(fromScreenshot: CGPoint(x: x2, y: y2))
        if let view = windowedView {
            view.injectSwipe(
                fromX: first.x,
                fromY: first.y,
                toX: last.x,
                toY: last.y,
                screenWidth: Int(geometry.panel.width),
                screenHeight: Int(geometry.panel.height),
                durationMs: durationMs,
            )
            try? await Task.sleep(for: .milliseconds(durationMs))
            return
        }
        let control = try touchControl()
        let start = normalizedPoint(pixelX: first.x, pixelY: first.y, panel: geometry.panel)
        let end = normalizedPoint(pixelX: last.x, pixelY: last.y, panel: geometry.panel)
        // Same step count and spacing as `injectSwipe`.
        let steps = max(10, durationMs / 16)
        let stepInterval = Double(durationMs) / Double(steps)

        control.sendTouch(phase: 0, x: start.x, y: start.y)
        for i in 1 ... steps {
            try? await Task.sleep(for: .milliseconds(stepInterval))
            let t = Double(i) / Double(steps)
            let x = start.x + (end.x - start.x) * t
            let y = start.y + (end.y - start.y) * t
            control.sendTouch(phase: i < steps ? 1 : 3, x: x, y: y)
        }
    }

    /// Headless touches go through vphoned's `input.touch`.
    private func touchControl() throws -> VPhoneGuestControl {
        let control = try connectedControl()
        guard control.guestCapabilities.contains("touch") else { throw HostControlError.guestTouchUnavailable }
        return control
    }

    private func automationInputGeometry() async throws -> VPhoneDisplayViewport {
        let view = windowedView
        let panel = view?.recordingGraphicsDisplay?.sizeInPixels ?? CGSize(width: screenWidth, height: screenHeight)
        guard panel.width > 0, panel.height > 0 else { throw HostControlError.inputGeometryUnavailable }
        if let control, control.isConnected,
           let result = try? await control.rpcAfterQueuedInput("display.orientation"),
           let degrees = (result["degrees"] as? NSNumber)?.intValue,
           let orientation = VPhoneDisplayOrientation(degrees: degrees) {
            return VPhoneDisplayViewport(panel: panel, active: panel, orientation: orientation)!
        }
        // A native VM view can still receive input while vphoned starts.
        if let view { return VPhoneDisplayViewport(panel: panel, active: panel, orientation: view.displayedOrientation)! }
        throw HostControlError.inputGeometryUnavailable
    }

    private func capabilitiesReply() throws -> Data {
        let connected = control?.isConnected == true
        let guest = Set(connected ? (control?.guestCapabilities ?? []) : [])
        let touch = connected && (windowedView != nil || guest.contains("touch"))
        let ownedLocation = guest.contains("location_owned")
        let cameraReady = guest.contains("vcam_dual_receipt_v3") && cameraServer?.isConnected == true
        let posixShellAvailable = connected && guest.contains("shell_exec")
        let shellAvailable = connected && (guest.contains("shell_exec") || guest.contains("autophone_shell_operations_v1"))
        let commands: [String: Bool] = [
            "capabilities": true, "ping": connected, "rpc": connected,
            "shell": shellAvailable,
            "ipa_install_preflight": connected && guest.contains("autophone_install_preflight_v1"),
            "screenshot": connected && guest.contains("screenshot"),
            "tap": touch, "swipe": touch, "key": connected && guest.contains("hid"),
            "type": connected && guest.contains("clipboard"),
            "app_list": guest.contains("apps"), "app_foreground": guest.contains("apps"),
            "app_launch": guest.contains("apps"), "app_terminate": guest.contains("apps"),
            "file_get": guest.contains("files"), "file_put": guest.contains("files"),
            "location_current": guest.contains("location"), "location_stop": guest.contains("location"),
            "location": ownedLocation,
            "location_source_set": ownedLocation, "location_stream_start": ownedLocation, "location_stream_push": ownedLocation,
            "location_source_control": ownedLocation, "location_source_status": ownedLocation, "location_source_stop": ownedLocation,
            "camera_present": cameraReady, "camera_status": cameraReady, "camera_stop": cameraReady,
        ]
        let response: [String: Any] = [
            "ok": true, "protocol": "upstream_v1", "guest_connected": connected,
            "commands": commands, "guest_capabilities": guest.sorted(), "headless": windowedView == nil,
            "screen": ["width": screenWidth, "height": screenHeight, "scale": Self.compactScale],
            "shell": ["single_stream_limit": 65536, "timeout_ms_max": 120000, "available": posixShellAvailable],
        ]
        return try JSONSerialization.data(withJSONObject: response) + [0x0a]
    }

    private func screenshotReply(_ json: [String: Any]) async throws -> Data {
        if foldableGuest {
            let control = try connectedControl()
            if let capture = try? await control.rpcAfterQueuedInput("display.capture_active"),
               let reply = try activePanelReply(capture, request: json) { return reply }
            // The guest JPEG follows interface rotation. Only accept it if its
            // dimensions match the same active monitor before and after capture.
            let before = try await control.rpcAfterQueuedInput("display.metrics")
            let jpeg = try await control.screenshotJPEG()
            let after = try await control.rpcAfterQueuedInput("display.metrics")
            guard NSDictionary(dictionary: before).isEqual(to: after),
                  before["available"] as? Bool == true, let id = before["display_id"] as? Int,
                  let bounds = before["bounds"] as? [String: Any], let scale = (before["point_scale"] as? NSNumber)?.doubleValue,
                  let width = (bounds["width"] as? NSNumber)?.doubleValue, let height = (bounds["height"] as? NSNumber)?.doubleValue,
                  let source = CGImageSourceCreateWithData(jpeg as CFData, nil),
                  let frame = CGImageSourceCreateImageAtIndex(source, 0, nil),
                  Double(frame.width) == width * scale, Double(frame.height) == height * scale
            else { return Self.reply(ok: false, error: "active display geometry changed or is unavailable") }
            return try jpegScreenshotReply(jpeg, request: json, screen: [
                "width": frame.width, "height": frame.height, "scale": Self.compactScale, "display_id": id,
            ])
        }
        if json["save"] as? Bool != false, let path = json["path"] as? String,
           path.lowercased().hasSuffix(".png"), let capture = await losslessScreenshot() {
            let frame = capture.frame
            let url = try screenRecorder.saveScreenshot(image: frame, to: URL(fileURLWithPath: path))
            var result: [String: Any] = ["lossless": true]
            if let id = capture.displayID {
                result["screen"] = ["width": frame.width, "height": frame.height, "scale": Self.compactScale, "display_id": id]
            }
            return Self.reply(ok: true, path: url.path, image: compactJPEG(frame), result: result)
        }
        return try await jpegScreenshotReply(automationScreenshot(), request: json)
    }

    /// A foldable guest presents both panels through a fixed-size host display.
    /// Bind the saved PNG and the preview to the guest's same upright native frame.
    private func activePanelReply(_ capture: [String: Any], request: [String: Any]) throws -> Data? {
        guard capture["available"] as? Bool == true, capture["format"] as? String == "png",
              capture["resized"] as? Bool == false, capture["rotation_applied"] as? Int == 0,
              let before = capture["source"] as? [String: Any], let after = capture["source_after"] as? [String: Any],
              NSDictionary(dictionary: before).isEqual(to: after), let id = before["display_id"] as? Int, id > 0,
              before["frontboard_interface_orientation"] as? Int == 1,
              before["currentOrientation"] as? String == "rot0",
              let bounds = before["bounds_pixels"] as? [String: Any],
              let width = bounds["width"] as? Int, let height = bounds["height"] as? Int,
              width == capture["width"] as? Int, height == capture["height"] as? Int,
              let encoded = capture["base64"] as? String, let png = Data(base64Encoded: encoded),
              let source = CGImageSourceCreateWithData(png as CFData, nil),
              CGImageSourceGetType(source) as String? == "public.png",
              CGImageSourceGetStatus(source) == .statusComplete,
              let frame = CGImageSourceCreateImageAtIndex(source, 0, nil),
              frame.width == width, frame.height == height, let preview = compactJPEG(frame)
        else { return nil }
        let screen = ["width": width, "height": height, "scale": Self.compactScale, "display_id": id]
        if request["save"] as? Bool == false {
            return Self.reply(ok: true, image: preview, result: ["screen": screen])
        }
        if let path = request["path"] as? String, path.lowercased().hasSuffix(".png") {
            try png.write(to: URL(fileURLWithPath: path), options: .atomic)
            return Self.reply(ok: true, path: path, image: preview, result: ["lossless": true, "screen": screen])
        }
        guard let jpeg = NSBitmapImageRep(cgImage: frame).representation(using: .jpeg, properties: [.compressionFactor: 1])
        else { throw CocoaError(.fileWriteUnknown) }
        return try jpegScreenshotReply(jpeg, request: request, screen: screen, preview: preview)
    }

    private func jpegScreenshotReply(
        _ image: Data, request json: [String: Any], screen: [String: Int]? = nil, preview: String? = nil
    ) throws -> Data {
        var outputPath: String?
        if json["save"] as? Bool != false {
            let url = if let path = json["path"] as? String {
                try screenRecorder.saveScreenshot(jpegData: image, to: URL(fileURLWithPath: path))
            } else {
                try screenRecorder.saveScreenshot(jpegData: image)
            }
            outputPath = url.path
        }
        // Always include compact image for screenshot command, from the same capture
        let compact = preview ?? CGImageSourceCreateWithData(image as CFData, nil)
            .flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }
            .flatMap(compactJPEG)
        return Self.reply(ok: true, path: outputPath, image: compact, result: screen.map { ["screen": $0] })
    }

    private var screenshotDisplay: VZGraphicsDisplay? {
        windowedView?.recordingGraphicsDisplay ?? virtualMachine?.virtualMachine.graphicsDevices.first?.displays.first
    }

    private var graphicsDisplays: [VZGraphicsDisplay] {
        virtualMachine?.virtualMachine.graphicsDevices.flatMap(\.displays) ?? []
    }

    /// VZ exposes a display object rather than a Guest display ID. A single
    /// display on each side lets us bind the native frame to one Guest source.
    private func standardDisplaySource(panel: CGSize) async -> NSDictionary? {
        func number(_ value: Any?) -> Double? {
            guard let n = value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(), n.doubleValue.isFinite
            else { return nil }
            return n.doubleValue
        }
        func boolean(_ value: Any?) -> Bool? {
            guard let flag = value as? NSNumber, CFGetTypeID(flag) == CFBooleanGetTypeID() else { return nil }
            return flag.boolValue
        }
        func displayID(_ value: Any?) -> UInt32? {
            guard let n = number(value), let id = UInt32(exactly: n), id > 0 else { return nil }
            return id
        }
        func fullPanel(_ value: Any?, scale: Double) -> Bool {
            guard let rect = value as? [String: Any], number(rect["x"]) == 0, number(rect["y"]) == 0,
                  let w = number(rect["width"]), let h = number(rect["height"]) else { return false }
            return w * scale == panel.width && h * scale == panel.height
        }

        guard let control, control.isConnected,
              let metrics = try? await control.rpcAfterQueuedInput("display.metrics"), boolean(metrics["available"]) == true,
              metrics["source"] as? String == "frontboard_default_main", let id = displayID(metrics["display_id"]),
              let scale = number(metrics["point_scale"]), scale > 0,
              fullPanel(metrics["bounds"], scale: scale), fullPanel(metrics["reference_bounds"], scale: scale),
              let modes = try? await control.rpcAfterQueuedInput("display.modes"), boolean(modes["available"]) == true,
              let displays = modes["displays"] as? [[String: Any]], !displays.isEmpty, displays.count < 16
        else { return nil }

        var seen = Set<UInt32>()
        var selected: [String: Any]?
        for display in displays {
            guard let candidate = displayID(display["displayId"]), seen.insert(candidate).inserted,
                  let type = number(display["displayType"]), let bounds = displayModeBounds(display["bounds"])
            else { return nil }
            // Only an explicitly empty wireless output is known to be dormant.
            if type == 2 && bounds == .zero { continue }
            guard selected == nil, candidate == id, type == 0,
                  bounds == CGRect(origin: .zero, size: panel), number(display["pointScale"]) == scale,
                  display["currentOrientation"] as? String == "rot0",
                  boolean(display["isExternal"]) == false,
                  boolean(display["isCloning"]) == false, boolean(display["isCloned"]) == false
            else { return nil }
            selected = display
        }
        guard let selected else { return nil }
        // The transport reports current mode dimensions when the display supplies
        // them. Compare these to the captured panel independently of refresh rate.
        let mode = selected["current_mode"] as? [String: Any]
        if let mode, mode["width"] != nil || mode["height"] != nil {
            guard number(mode["width"]) == panel.width, number(mode["height"]) == panel.height else { return nil }
        }
        let keys = ["displayId", "displayType", "uniqueId", "nativeSize", "nativeOrientation"]
        return ["display_id": Int(id), "scale": scale, "display": selected.filter { keys.contains($0.key) }]
    }

    /// display.modes serializes CGRect through NSValue.description. Foundation's
    /// permissive rect parser maps malformed strings to zero, which is ambiguous here.
    private func displayModeBounds(_ value: Any?) -> CGRect? {
        guard let text = value as? String else { return nil }
        let scanner = Scanner(string: text)
        scanner.locale = Locale(identifier: "en_US_POSIX")
        _ = scanner.scanString("NSRect:") ?? scanner.scanString("CGRect:")
        guard scanner.scanString("{") != nil, scanner.scanString("{") != nil,
              let x = scanner.scanDouble(), scanner.scanString(",") != nil, let y = scanner.scanDouble(),
              scanner.scanString("}") != nil, scanner.scanString(",") != nil, scanner.scanString("{") != nil,
              let w = scanner.scanDouble(), scanner.scanString(",") != nil, let h = scanner.scanDouble(),
              scanner.scanString("}") != nil, scanner.scanString("}") != nil, scanner.isAtEnd,
              x.isFinite, y.isFinite, w.isFinite, h.isFinite, w >= 0, h >= 0
        else { return nil }
        return CGRect(x: x, y: y, width: w, height: h)
    }

    /// Only an upright, full-panel display frame qualifies for the lossless reply.
    private func losslessScreenshot() async -> (frame: CGImage, displayID: Int?)? {
        guard let before = try? await automationInputGeometry(),
              before.active == before.panel, before.orientation == .portrait,
              (windowedView?.activePanelPixels ?? before.panel) == before.panel,
              let display = screenshotDisplay else { return nil }
        func soleDisplay() -> Bool {
            let displays = graphicsDisplays
            return displays.count == 1 && displays.first === display && display === screenshotDisplay
                && display.sizeInPixels == before.panel
        }
        let source = soleDisplay() ? await standardDisplaySource(panel: before.panel) : nil
        let boundBefore = source != nil && soleDisplay()
        guard let frame = await VPhoneGraphicsDisplayCapture.capture(display),
              frame.width == Int(before.panel.width), frame.height == Int(before.panel.height)
        else { return nil }
        let sourceAfter = boundBefore && soleDisplay() ? await standardDisplaySource(panel: before.panel) : nil
        guard let after = try? await automationInputGeometry(), after == before, display === screenshotDisplay,
              (windowedView?.activePanelPixels ?? after.panel) == after.panel
        else { return nil }
        let id = if let source, let sourceAfter, source.isEqual(sourceAfter), soleDisplay() {
            source["display_id"] as? Int
        } else { nil as Int? }
        return (frame, id)
    }

    private func automationScreenshot() async throws -> Data {
        let before = try await automationInputGeometry()
        let jpeg = try await connectedControl().screenshotJPEG()
        let after = try await automationInputGeometry()
        guard before == after else { throw HostControlError.inputGeometryUnavailable }
        guard before.active != before.panel else { return jpeg }
        guard let source = CGImageSourceCreateWithData(jpeg as CFData, nil),
              let full = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            throw HostControlError.inputGeometryUnavailable
        }
        let expected = before.orientation.displayedSize(panel: before.panel)
        guard full.width == Int(expected.width), full.height == Int(expected.height),
              let cropped = full.cropping(to: before.screenshotCrop),
              let result = NSBitmapImageRep(cgImage: cropped).representation(using: .jpeg, properties: [.compressionFactor: 1])
        else { throw HostControlError.inputGeometryUnavailable }
        return result
    }

    /// Fixed-panel pixels to the 0...1 range `input.touch` takes.
    private func normalizedPoint(pixelX: Double, pixelY: Double, panel: CGSize) -> (x: Double, y: Double) {
        (
            max(0, min(1, pixelX / Double(panel.width))),
            max(0, min(1, pixelY / Double(panel.height))),
        )
    }

    // MARK: - Compact Screenshot

    private func settledCompactScreenshot(delayMs: Int) async -> String? {
        try? await Task.sleep(for: .milliseconds(delayMs))
        return await captureCompactScreenshot()
    }

    /// Capture current screen as a small color JPEG, returned as base64.
    private func captureCompactScreenshot() async -> String? {
        guard let cgImage = await captureScreenImage() else { return nil }
        return compactJPEG(cgImage)
    }

    private func compactJPEG(_ cgImage: CGImage) -> String? {
        let dstW = cgImage.width / Self.compactScale
        let dstH = cgImage.height / Self.compactScale

        // Draw into an sRGB context; JPEG has no alpha, so none is kept
        guard let sRGB = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(
                  data: nil,
                  width: dstW,
                  height: dstH,
                  bitsPerComponent: 8,
                  bytesPerRow: 0,
                  space: sRGB,
                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue,
              )
        else { return nil }

        ctx.setShouldAntialias(true)
        ctx.interpolationQuality = .high
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: dstW, height: dstH))

        guard let scaledImage = ctx.makeImage() else { return nil }

        // Encode as low-quality JPEG
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, "public.jpeg" as CFString, 1, nil) else {
            return nil
        }
        let options: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: 0.35]
        CGImageDestinationAddImage(dest, scaledImage, options as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }

        return (data as Data).base64EncodedString()
    }

    /// The display capture with a window; the guest's own screenshot headless.
    private func captureScreenImage() async -> CGImage? {
        if let view = windowedView {
            return try? await screenRecorder.captureStillImage(from: view)
        }
        guard let control, control.isConnected,
              let jpeg = try? await control.screenshotJPEG(),
              let source = CGImageSourceCreateWithData(jpeg as CFData, nil)
        else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    // MARK: - Accept Loop

    private nonisolated static func acceptLoop(listenFD: Int32, controller: VPhoneHostAutomationServer?) {
        while true {
            let clientFD = accept(listenFD, nil, nil)
            guard clientFD >= 0 else {
                // A client that gives up before accept must not end the loop.
                if errno == EINTR || errno == ECONNABORTED {
                    continue
                }
                break
            }
            var peerUID: uid_t = 0
            var peerGID: gid_t = 0
            guard getpeereid(clientFD, &peerUID, &peerGID) == 0, peerUID == geteuid(),
                  fcntl(clientFD, F_SETNOSIGPIPE, 1) != -1,
                  connections.wait(timeout: .now()) == .success else {
                close(clientFD)
                continue
            }
            var timeout = timeval(tv_sec: 15, tv_usec: 0)
            guard setsockopt(clientFD, SOL_SOCKET, SO_RCVTIMEO, &timeout,
                             socklen_t(MemoryLayout<timeval>.size)) == 0,
                setsockopt(clientFD, SOL_SOCKET, SO_SNDTIMEO, &timeout,
                           socklen_t(MemoryLayout<timeval>.size)) == 0
            else {
                close(clientFD)
                connections.signal()
                continue
            }
            clientQueue.async {
                serveClient(clientFD, controller: controller, releaseConnection: { connections.signal() })
            }
        }
    }

    private final class ClientState: @unchecked Sendable {
        private let lock = NSLock()
        private var finished = false
        let descriptor: Int32
        init(_ descriptor: Int32) { self.descriptor = descriptor }
        func finish() { lock.lock(); finished = true; lock.unlock() }
        func disconnected() -> Bool? {
            lock.lock()
            defer { lock.unlock() }
            if finished { return nil }
            var byte: UInt8 = 0
            let count = recv(descriptor, &byte, 1, MSG_PEEK | MSG_DONTWAIT)
            if count == 0 || count > 0 { return true }
            return errno != EAGAIN && errno != EWOULDBLOCK && errno != EINTR
        }
    }

    /// Socket reads and writes block, so they stay on `clientQueue`; only the
    /// command itself runs on the main actor, where it awaits without
    /// holding a thread.
    private nonisolated static func serveClient(
        _ fd: Int32,
        controller: VPhoneHostAutomationServer?,
        releaseConnection: (@Sendable () -> Void)? = nil
    ) {
        guard let (line, typedAhead) = readCommand(from: fd) else {
            close(fd)
            releaseConnection?()
            return
        }
        // A shell has no reply: the connection becomes the terminal, so it
        // leaves the one-line protocol here and never comes back to it.
        if let request = shellRequest(in: line) {
            relayShell(fd, request: request, typedAhead: typedAhead, controller: controller)
            releaseConnection?()
            return
        }
        guard typedAhead.isEmpty else {
            write(reply(ok: false, error: "one request per connection"), to: fd)
            close(fd)
            releaseConnection?()
            return
        }
        var command = line
        var shellID: String?
        if let data = line.data(using: .utf8),
           var object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           object["t"] as? String == "rpc", object["method"] as? String == "shell.exec",
           object["params"] == nil || object["params"] is [String: Any] {
            var params = object["params"] as? [String: Any] ?? [:]
            if let existing = params["request_id"] as? String, UUID(uuidString: existing) != nil {
                shellID = existing
            } else if params["request_id"] == nil {
                let generated = UUID().uuidString
                shellID = generated
                params["request_id"] = generated
                object["params"] = params
                if let wire = try? JSONSerialization.data(withJSONObject: object), wire.count < maximumRequestLength {
                    command = String(decoding: wire, as: UTF8.self)
                } else {
                    write(reply(ok: false, error: "shell.exec request exceeds 1 MiB"), to: fd)
                    close(fd)
                    releaseConnection?()
                    return
                }
            }
        }
        let state = ClientState(fd)
        if let shellID {
            clientQueue.async {
                while let disconnected = state.disconnected() {
                    if disconnected {
                        Task { @MainActor in
                            _ = try? await controller?.control?.rpcAfterQueuedInput("shell.cancel", params: ["request_id": shellID])
                        }
                        break
                    }
                    usleep(25000)
                }
            }
        }
        let admittedCommand = command
        Task { @MainActor in
            let response = await controller?.respond(to: admittedCommand)
                ?? reply(ok: false, error: "host control stopped")
            clientQueue.async {
                state.finish()
                write(response, to: fd)
                close(fd)
                releaseConnection?()
            }
        }
    }

    // MARK: - Socket I/O

    /// The command line, and whatever arrived behind it. Only a shell has
    /// anything behind it: its client starts typing without waiting for a
    /// reply, and those keystrokes are already the session's input.
    private nonisolated static func readCommand(from fd: Int32) -> (line: String, rest: Data)? {
        var buffer = [UInt8](repeating: 0, count: 4096)
        var accumulated = Data()

        while accumulated.count < maximumRequestLength {
            let n = read(fd, &buffer, min(buffer.count, maximumRequestLength - accumulated.count))
            if n < 0, errno == EINTR { continue }
            guard n > 0 else { return nil }
            accumulated.append(contentsOf: buffer[..<n])
            if buffer[..<n].contains(0x0A) {
                break
            }
        }

        if let nlRange = accumulated.firstIndex(of: 0x0A) {
            guard let line = String(data: accumulated[..<nlRange], encoding: .utf8) else { return nil }
            return (line, Data(accumulated[accumulated.index(after: nlRange)...]))
        }
        return nil
    }

    // MARK: - Interactive Shell

    /// The parsed command when it is `{"t":"shell"}`, or nil for everything
    /// else, which the one-line protocol answers as it always has.
    private nonisolated static func shellRequest(in line: String) -> [String: Any]? {
        guard let data = line.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              json["t"] as? String == "shell"
        else { return nil }
        return json
    }

    /// `{"t":"shell"}` hands the connection to the guest's terminal: every
    /// byte after the command line is input, everything the session writes
    /// comes back, and one JSON line at the end says how it finished. So
    /// `nc -U .../vphone.sock` is a shell in the guest, and the terminal
    /// window opens the same route.
    ///
    /// `program` picks what runs (unset for vphoned's own JavaScript session,
    /// a bare name from the bootstrap, or an absolute path); `cols` and `rows`
    /// set the initial terminal size.
    private nonisolated static func relayShell(
        _ fd: Int32,
        request: [String: Any],
        typedAhead: Data,
        controller: VPhoneHostAutomationServer?,
    ) {
        // A terminal with nobody typing at it is the normal state, so the
        // read timeout the line protocol wants would end a healthy session.
        // The send timeout stays: a client that stops reading must not hold
        // the session's output thread for good.
        var none = timeval(tv_sec: 0, tv_usec: 0)
        _ = setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &none, socklen_t(MemoryLayout<timeval>.size))
        var send = timeval(tv_sec: 30, tv_usec: 0)
        _ = setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &send, socklen_t(MemoryLayout<timeval>.size))

        let relay = VPhoneHostShellRelay(descriptor: fd)
        let options = VPhoneGuestShellChannel.Options(
            program: request["program"] as? String,
            columns: (request["cols"] as? NSNumber)?.intValue ?? 80,
            rows: (request["rows"] as? NSNumber)?.intValue ?? 24,
        )
        Task { @MainActor in
            do {
                guard let controller else { throw HostControlError.guestNotConnected }
                let channel = try await VPhoneGuestShellChannel.open(
                    control: try controller.connectedControl(),
                    options: options,
                    onOutput: { relay.deliver($0) },
                    onEnd: { relay.end($0) },
                )
                relay.attach(channel, typedAhead: typedAhead)
            } catch {
                relay.refuse(String(describing: error))
            }
        }
    }

    /// One JSON line, ready to write.
    private nonisolated static func reply(
        ok: Bool,
        path: String? = nil,
        error: String? = nil,
        image: String? = nil,
        result: [String: Any]? = nil,
        guestError: [String: Any]? = nil,
    ) -> Data {
        var dict: [String: Any] = ["ok": ok]
        if let result {
            dict["result"] = result
        }
        if let guestError {
            dict["guest_error"] = guestError
        }
        if let path {
            dict["path"] = path
        }
        if let error {
            dict["error"] = error
        }
        if let image {
            dict["image"] = image
        }

        guard var data = try? JSONSerialization.data(withJSONObject: dict) else {
            return Data(#"{"ok":false,"error":"response is not JSON"}"#.utf8) + [0x0A]
        }
        data.append(0x0A)
        return data
    }

    private nonisolated static func write(_ data: Data, to fd: Int32) {
        data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            var offset = 0
            while offset < raw.count {
                let written = Darwin.write(fd, base.advanced(by: offset), raw.count - offset)
                if written < 0, errno == EINTR {
                    continue
                }
                if written <= 0 {
                    break
                }
                offset += written
            }
        }
    }
}
