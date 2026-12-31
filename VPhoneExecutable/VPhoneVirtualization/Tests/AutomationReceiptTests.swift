import Foundation

// The screenshot fixture compiles the production socket, parser, input and
// RPC dispatch paths. Only the guest, display and input devices are doubles.
extension AutomationScreenshotTests {
    static func testReceipts(dir: URL) async throws {
        let server = FixtureServer(frame: frame(width: 120, height: 240), directory: dir)
        let control = server.control!
        func send(_ request: [String: Any]) async throws -> [String: Any] {
            let data = await server.handle(request)
            precondition(data.last == 0x0A)
            return try JSONSerialization.jsonObject(with: data) as! [String: Any]
        }
        @discardableResult
        func check(_ request: [String: Any], _ dispatch: String, _ preview: String) async throws -> [String: Any] {
            let id = UUID().uuidString
            var command = request
            command["request_id"] = id
            command["delay"] = 0
            let reply = try await send(command)
            precondition(reply["request_id"] as? String == id)
            precondition(reply["ok"] as? Bool == (dispatch == "dispatched"))
            precondition((reply["image"] != nil) == (preview == "captured"))
            let receipt = reply["receipt"] as! [String: Any]
            precondition(receipt["dispatch"] as? String == dispatch && receipt["preview"] as? String == preview)
            precondition(receipt["clock"] as? String == "host_system_uptime")
            let start = receipt["started_at_ms"] as! Double
            precondition(start >= 0 && start <= receipt["finished_at_ms"] as! Double)
            return reply
        }

        let legacy = try await send(["t": "key", "name": "home", "screen": false])
        precondition(Set(legacy.keys) == ["ok"] && legacy["ok"] as? Bool == true)
        let legacyRPC = try await send(["t": "rpc", "method": "test.echo"])
        precondition(Set(legacyRPC.keys) == ["ok", "result"])
        let legacyFailure = try await send(["t": "rpc", "method": "test.echo", "params": ["mode": "fail"]])
        precondition(Set(legacyFailure.keys) == ["ok", "error", "guest_error"])
        let caps = try await send(["t": "capabilities"])
        precondition(caps["automation"] == nil && caps["request_id"] == nil)
        let probe = try await send(["t": "capabilities", "request_id": "probe"])
        let features = probe["automation"] as! [String: Bool]
        precondition(features["input_receipt"] == true && features["screenshot_capture"] == true)
        precondition(probe["request_id"] as? String == "probe" && probe["receipt"] == nil)
        let unknown = try await send(["t": "unsupported", "request_id": "unknown-command"])
        precondition(unknown["request_id"] as? String == "unknown-command" && unknown["ok"] as? Bool == false)

        let badIDs: [Any] = [NSNull(), true, 1, "", "   ", "a\nb", String(repeating: "é", count: 65)]
        for value in badIDs {
            let reply = try await send(["t": "type", "text": "x", "request_id": value, "screen": false])
            precondition(reply["ok"] as? Bool == false && reply["request_id"] == nil && reply["receipt"] == nil)
        }
        precondition(control.clipboardWrites == 0)
        let boundary = String(repeating: "é", count: 64)
        let exact = try await send(["t": "type", "text": "x", "request_id": boundary, "screen": false])
        precondition(exact["request_id"] as? String == boundary && control.clipboardWrites == 1)
        try await check(["t": "type", "text": "deny"], "failed", "not_attempted")

        let tap: [String: Any] = ["t": "tap", "x": 20, "y": 30]
        try await check(["t": "tap", "x": 20], "rejected", "not_attempted")
        server.virtualMachine?.isPaused = true
        try await check(tap, "rejected", "not_attempted")
        server.virtualMachine?.isPaused = false
        precondition(control.touches.isEmpty)
        try await check(tap, "dispatched", "captured")
        precondition(control.touches.count == 2)
        let observed = try await check([
            "t": "rpc", "method": "test.echo", "params": ["observation": true], "screen": true,
        ], "dispatched", "captured")
        precondition(observed["result"] as? [String: Bool] == ["observation": true])
        server.virtualMachine?.hypervisorBackend.frame = nil
        try await check(tap, "dispatched", "unavailable")
        precondition(control.touches.count == 4, "a failed preview must not repeat the tap")
        try await check(["t": "swipe", "x1": 1, "x2": 3, "y1": 2, "y2": 4, "ms": 5, "screen": false],
                        "dispatched", "not_requested")
        try await check(["t": "hostkey", "keys": "return"], "rejected", "not_attempted")
        server.windowedView = FixtureView()
        try await check(["t": "hostkey", "keys": "invalid"], "rejected", "not_attempted")
        try await check(["t": "key", "name": "home", "screen": false], "dispatched", "not_requested")

        let echo = try await check(["t": "rpc", "method": "test.echo", "params": ["request_id": "guest", "receipt": "guest"]],
                                   "dispatched", "not_requested")
        precondition(echo["result"] as? [String: String] == ["request_id": "guest", "receipt": "guest"])
        try await check(["t": "rpc", "params": [:], "screen": true], "rejected", "not_attempted")
        try await check(["t": "rpc", "method": "test.echo", "screen": true], "dispatched", "unavailable")
        let failure = try await check(["t": "rpc", "method": "test.echo", "params": ["mode": "fail"]],
                                      "failed", "not_requested")
        precondition(failure["error"] as? String == "denied" && (failure["guest_error"] as? [String: String])?["code"] == "fixture")
        let count = control.testCalls
        try await check(["t": "rpc", "method": "test.echo", "params": ["mode": "timeout"], "screen": true],
                        "unknown", "not_attempted")
        precondition(control.testCalls == count + 1)
        control.isConnected = false
        try await check(["t": "rpc", "method": "test.echo"], "rejected", "not_requested")
        control.isConnected = true

        // Each client has independent request state while the first waits.
        let guestID = UUID().uuidString
        let invalid = try await Task.detached {
            try server.exchange("{\"t\":\"rpc\",\"request_id\":false,\"method\":\"shell.exec\",\"params\":{\"request_id\":\"\(guestID)\"}}\n")
        }.value
        let refused = try JSONSerialization.jsonObject(with: invalid) as! [String: Any]
        precondition(refused["ok"] as? Bool == false && refused["result"] == nil && control.cancelledRequestIDs.isEmpty)
        let delayed = Task.detached {
            try server.exchange("{\"t\":\"rpc\",\"request_id\":\"host\",\"method\":\"shell.exec\",\"params\":{\"cmd\":\"delayed reply\",\"request_id\":\"\(guestID)\"}}\n")
        }
        try await check(["t": "key", "name": "home", "screen": false], "dispatched", "not_requested")
        let data = try await delayed.value
        let shell = try JSONSerialization.jsonObject(with: data) as! [String: Any]
        precondition(shell["request_id"] as? String == "host" && (shell["result"] as? [String: String])?["request_id"] == guestID)
        await server.stopAndDrain()
        print("Automation request correlation and receipt tests passed")
    }
}
