import CryptoKit
import Darwin
import Foundation
import os

@main enum AutoPhoneShellTests {
    static let prefix = "export PATH=/var/jb/usr/bin:/var/jb/bin:$PATH; "
    static let boot = "75168009-65D1-4C23-B90E-AC963DD926B4"

    static func exampleProcesses() -> [[String: Any]] {
        [["pid": 42, "name": "example-long-na", "executable": "/usr/bin/example-long-name"],
         ["pid": 1, "name": "launchd", "executable": ""]]
    }

    static func dispatch(_ method: String, _ params: [String: Any], root: URL,
                         processes: @escaping @Sendable () throws -> [[String: Any]] = exampleProcesses,
                         open: @escaping @Sendable (GuestAutoPhoneShell.Target) throws -> Void) throws -> [String: Any] {
        let area = GuestMethodArea.make(CoreMethod.self) { method, params in
            switch method {
            case .shellExec:
                return try GuestAutoPhoneShell.execute(params, mediaRoot: root.path, preferencesRoot: root.path,
                                                      bootSession: { boot }, processes: processes, open: open)
            case .shellCancel:
                guard let id = params["request_id"] as? String, UUID(uuidString: id) != nil else {
                    throw GuestAPIError.invalidRequest("request_id must be a UUID")
                }
                return ["cancelled": false]
            default:
                preconditionFailure("unexpected method \(method)")
            }
        }
        return try GuestMethodArea.dispatch([area], method: method, params: params)
    }

    static func checkProcessQueryTimeouts(root: URL) throws {
        let slots = 4
        let query: [String: Any] = ["cmd": "ps -A -o pid=,comm=", "timeout_ms": 250]
        // Fill the pool twice. Each native query stays blocked after its caller gets a timeout.
        for _ in 0..<2 {
            let started = DispatchSemaphore(value: 0)
            let release = DispatchSemaphore(value: 0)
            let finished = DispatchSemaphore(value: 0)
            for _ in 0..<slots {
                let admissionDeadline = DispatchTime.now() + .seconds(2)
                while true {
                    do {
                        let reply = try dispatch("shell.exec", query, root: root, processes: {
                            started.signal()
                            precondition(release.wait(timeout: .now() + .seconds(10)) == .success)
                            finished.signal()
                            return exampleProcesses()
                        }) { _ in preconditionFailure("unexpected launch") }
                        precondition(started.wait(timeout: .now()) == .success)
                        precondition(reply["timed_out"] as? Bool == true && reply["exit_code"] as? Int == 137)
                        precondition(reply["stdout"] as? String == "")
                        break
                    } catch let error as GuestAPIError where error.code == "unavailable" && DispatchTime.now() < admissionDeadline {
                        // A released query may still be formatting its reply and returning its slot.
                        Thread.sleep(forTimeInterval: 0.01)
                    }
                }
            }
            do {
                _ = try dispatch("shell.exec", query, root: root, processes: {
                    preconditionFailure("a fifth native query started before a slot was released")
                }) { _ in preconditionFailure("unexpected launch") }
                preconditionFailure("expected busy")
            } catch let error as GuestAPIError { precondition(error.code == "unavailable") }
            for _ in 0..<slots { release.signal() }
            for _ in 0..<slots { precondition(finished.wait(timeout: .now() + .seconds(2)) == .success) }
        }
    }

    static func main() throws {
        if !CommandLine.arguments.contains("--wire") { try InstallPreflightTests.run() }
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: root) }

        // A line-mode fixture for replaying the real AutoPhone and MCP encoders.
        // An optional JSON file after --wire supplies native process rows for client tests.
        if CommandLine.arguments.dropFirst().first == "--wire" {
            let processTable = CommandLine.arguments.dropFirst(2).first.map { URL(fileURLWithPath: $0) }
            while let line = readLine() {
                let reply: [String: Any]
                do {
                    guard let json = try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                          json["t"] as? String == "rpc", let method = json["method"] as? String,
                          let params = json["params"] as? [String: Any] else { throw POSIXError(.EINVAL) }
                    let result = try dispatch(method, params, root: root, processes: {
                        guard let processTable else { return exampleProcesses() }
                        let data = try Data(contentsOf: processTable)
                        guard let rows = try JSONSerialization.jsonObject(with: data) as? [[String: Any]]
                        else { throw POSIXError(.EINVAL) }
                        return rows
                    }) { _ in }
                    reply = ["ok": true, "result": result]
                } catch { reply = ["ok": false, "error": String(describing: error)] }
                try FileHandle.standardOutput.write(contentsOf: JSONSerialization.data(withJSONObject: reply) + [0x0a])
            }
            return
        }

        let targets = OSAllocatedUnfairLock(initialState: [GuestAutoPhoneShell.Target]())
        func call(_ cmd: String, extra: [String: Any] = [:]) throws -> [String: Any] {
            let params: [String: Any] = extra.merging(["cmd": prefix + cmd]) { _, b in b }
            let answer = try dispatch("shell.exec", params, root: root) { target in
                targets.withLock { $0.append(target) }
                try target.open { method, args in
                    switch target {
                    case let .app(id):
                        precondition(method == .appsLaunch && args["bundle_id"] as? String == id)
                        return ["frontmost_verified": true, "pid": 42]
                    case let .url(url):
                        precondition(method == .appsOpenUrl && args["url"] as? String == url && args["approve"] as? Bool == true)
                        return ["url": url]
                    }
                }
            }
            precondition(Set(answer.keys) == ["stdout", "stderr", "exit_code", "timed_out", "cancelled", "stdout_truncated", "stderr_truncated", "request_id"])
            precondition(answer["stdout"] is String && answer["stderr"] is String && answer["exit_code"] is Int)
            precondition(answer["cancelled"] as? Bool == false && UUID(uuidString: answer["request_id"] as? String ?? "") != nil)
            precondition(answer["stdout_truncated"] as? Bool == false && answer["stderr_truncated"] as? Bool == false)
            return answer
        }
        func out(_ cmd: String) throws -> String {
            let reply = try call(cmd)
            precondition(reply["exit_code"] as? Int == 0 && reply["timed_out"] as? Bool == false, cmd)
            return reply["stdout"] as! String
        }
        func rejected(_ method: String, _ params: [String: Any], code: String) {
            do {
                _ = try dispatch(method, params, root: root) { _ in preconditionFailure("unexpected application request") }
                preconditionFailure("expected refusal for \(method)")
            } catch let error as GuestAPIError { precondition(error.code == code, "\(error)") }
            catch { preconditionFailure("unexpected error \(error)") }
        }
        func expect(_ value: Bool, _ label: String) { precondition(value, label) }
        try expect(out("id -u") == "\(geteuid())\n", "doctor UID")
        let processQuery = "ps -A -o pid=,comm="
        try expect(out(processQuery) == "42 /usr/bin/example-long-name\n1 launchd\n", "Rig process query")
        let invalidInventories: [@Sendable () throws -> [[String: Any]]] = [
            { [] }, { [["pid": 3]] }, { [["pid": 1, "name": "ok\n12 other", "executable": ""]] },
            { [["pid": 1, "name": String(repeating: "x", count: Int(MAXCOMLEN)), "executable": ""]] },
            { [["pid": 1, "name": "p", "executable": "/" + String(repeating: "a", count: GuestProcessSpawnPolicy.outputLimit)]] },
        ]
        for inventory in invalidInventories {
            let result = try dispatch("shell.exec", ["cmd": processQuery], root: root, processes: inventory) { _ in
                preconditionFailure("unexpected launch")
            }
            expect(result["exit_code"] as? Int == 1 && result["stdout"] as? String == "", "incomplete inventory refused")
        }
        rejected("shell.exec", ["cmd": processQuery + "; id -u"], code: "unavailable")
        try expect(out("/var/jb/usr/sbin/sysctl -n kern.bootsessionuuid") == boot + "\n", "boot session")
        // Normalized SHA-256 of _GUEST_TIME_CONTEXT and GUEST_PROCESS in
        // autophone-internal@9c39f34f9. Their text is part of the wire protocol.
        for (command, expected) in [
            (GuestAutoPhoneShell.timeRequest, "685689c722e842009540d78d0ab5151e15105d5f5704c0bb168cd62e804e7b96"),
            (GuestAutoPhoneShell.identityRequest, "ec5d09ed017bf9f3d7b09d622cbeaf5fec5fc76308ef00f09187cda10b954fde"),
        ] {
            expect(SHA256.hash(data: Data(command.utf8)).map { String(format: "%02x", $0) }.joined() == expected,
                   "AutoPhone request changed")
        }
        let clock = try out(GuestAutoPhoneShell.timeRequest + "\n").split(separator: "\n")
        expect(clock.count == 3 && abs(Double(clock[0])! - Date().timeIntervalSince1970) < 10 &&
                   clock[1].range(of: #"^[+-][0-9]{4}$"#, options: .regularExpression) != nil, "guest time")
        let identity = try out(GuestAutoPhoneShell.identityRequest + "\n").split(separator: "\n").map(String.init)
        expect(identity.count == 5 && identity[0] == String(getpid()) && !identity[1].isEmpty &&
                   identity[2] == Bundle.main.executableURL?.path && identity[4] == boot, "daemon identity")
        let bytes = try Data(contentsOf: URL(fileURLWithPath: identity[2]))
        expect(identity[3] == SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined(), "daemon binary hash")

        for file in ["com.apple.UIKit.plist", "com.apple.Accessibility.plist"] {
            let query = "[ -f \"/var/mobile/Library/Preferences/\(file)\" ] && echo present || echo absent"
            try expect(out(query) == "absent\n", "missing preference")
            try Data().write(to: root.appendingPathComponent(file))
            try expect(out(query) == "present\n", "present preference")
        }
        _ = try out("uiopen --bundleid com.example.Rider")
        _ = try out("/var/jb/usr/bin/uiopen --bundleid com.example.Rider")
        let urls = ["https://example.test/view?k=a&v=b", "baidumap://map/direction?destination=31%2C118",
                    "baidumap://map/navi?location=31%2C118", "baidumap://map/cost_share?url=https%3A%2F%2Faispace.baidu.com",
                    "amapuri://webview/amaponline?url=https%3A%2F%2Fc3-activities.amap.com",
                    "iosamap://webview/amaponline?url=https%3A%2F%2Fc3-activities.amap.com"]
        for url in urls { _ = try out("uiopen --url '\(url)'") }
        expect(targets.withLock { $0 } == [.app("com.example.Rider"), .app("com.example.Rider")] + urls.map { .url($0) },
               "typed app, web and map requests")
        let attempts = OSAllocatedUnfairLock(initialState: 0)
        let unconfirmed = try dispatch("shell.exec", ["cmd": "uiopen --bundleid com.example.Rider"], root: root) { target in
            try target.open { _, _ in
                attempts.withLock { $0 += 1 }
                return ["frontmost_verified": false, "pid": 42]
            }
        }
        expect(unconfirmed["exit_code"] as? Int == 1 && !(unconfirmed["stderr"] as! String).isEmpty,
               "an unconfirmed foreground request fails")
        expect(attempts.withLock { $0 } == 1, "failed foreground verification must not repeat a launch")
        let largeError = try dispatch("shell.exec", ["cmd": "uiopen --bundleid com.example.Rider"], root: root) { _ in
            throw GuestAPIError.operationFailed(String(repeating: "界", count: 30_000))
        }
        let errorText = largeError["stderr"] as! String
        expect(largeError["stderr_truncated"] as? Bool == true && largeError["stdout_truncated"] as? Bool == false &&
               errorText.utf8.count <= 65_536 && !errorText.contains("\u{fffd}"), "UTF-8 stream limit")

        let inbox = GuestAutoPhonePackageInbox.path
        let prepare = "mkdir -p \(inbox) && chmod 777 \(inbox)"
        let name = "demo-1.0-0123456789abcdef0123456789abcdef.ipa"
        let clean = "rm -f \(inbox)/\(name)"
        _ = try out(clean)
        _ = try out(prepare)
        _ = try out(prepare)
        let directory = root.appendingPathComponent("autophone/incoming")
        let attr = try fm.attributesOfItem(atPath: directory.path)
        expect((attr[.posixPermissions] as? NSNumber)?.intValue == 0o777, "incoming permissions")
        let staged = directory.appendingPathComponent(name)
        try Data("IPA".utf8).write(to: staged)
        _ = try out(clean)
        _ = try out(clean)
        expect(!fm.fileExists(atPath: staged.path), "idempotent IPA cleanup")
        let moved = root.appendingPathComponent("original")
        try fm.moveItem(at: directory, to: moved)
        try fm.createSymbolicLink(at: directory, withDestinationURL: moved)
        try Data("preserve".utf8).write(to: moved.appendingPathComponent(name))
        try expect(call(prepare)["exit_code"] as? Int != 0, "symlinked inbox preparation")
        try expect(call(clean)["exit_code"] as? Int != 0, "symlinked inbox cleanup")
        try expect(Data(contentsOf: moved.appendingPathComponent(name)) == Data("preserve".utf8), "replacement directory")

        for command in ["id -u; echo extra", "uiopen --bundleid com.example.Rider && id",
                        "uiopen --url file:///fixture", "uiopen --url 'https://example.test/' extra",
                        "uiopen --url baidumap://map/unrecognized", "uiopen --url amapuri://other/amaponline",
                        "rm -f \(inbox)/../\(name)", "rm -f \(inbox)/unrelated.ipa", "rm -rf \(inbox)",
                        prepare + "; id", "id\u{0} -u"] {
            rejected("shell.exec", ["cmd": command], code: command.contains("\u{0}") ? "invalid_param" : "unavailable")
        }
        for bad: Any in [true, "100", 1.5, 0, 120001] {
            rejected("shell.exec", ["cmd": "id -u", "timeout_ms": bad], code: "invalid_param")
        }
        rejected("shell.exec", ["cmd": 1], code: "invalid_param")
        rejected("shell.exec", ["cmd": "id -u", "cwd": "relative"], code: "invalid_param")
        rejected("shell.exec", ["cmd": "id -u", "request_id": "not-a-uuid"], code: "invalid_param")
        rejected("shell.exec", ["cmd": "id -u", "cwd": "/"], code: "unavailable")
        let cancelReply = try dispatch("shell.cancel", ["request_id": UUID().uuidString], root: root) { _ in
            preconditionFailure("unexpected launch")
        }
        expect(cancelReply["cancelled"] as? Bool == false, "shell.cancel registered")
        rejected("shell.cancel", ["request_id": "not-a-uuid"], code: "invalid_param")
        rejected("agent.health", [:], code: "not_found")

        let release = DispatchSemaphore(value: 0)
        let done = DispatchSemaphore(value: 0)
        let started = DispatchSemaphore(value: 0)
        let timeout = try dispatch("shell.exec", ["cmd": "uiopen --bundleid com.example.Slow", "timeout_ms": 150], root: root) { _ in
            started.signal()
            _ = release.wait(timeout: .now() + 3)
            done.signal()
        }
        expect(started.wait(timeout: .now()) == .success, "timed operation started")
        expect(timeout["timed_out"] as? Bool == true && timeout["exit_code"] as? Int == 137, "deadline result")
        _ = try out("id -u")
        release.signal()
        expect(done.wait(timeout: .now() + 1) == .success, "operation completed once")
        try checkProcessQueryTimeouts(root: root)
        print("AutoPhone shell RPC wire, identity, clock, process inventory, preferences, app requests, package inbox, refusals and deadline checks passed")
    }
}
