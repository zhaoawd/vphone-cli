import Darwin
import Foundation

// Only platform routing is stubbed; the production Swift command controller
// and production C executor are compiled unchanged into this harness.
enum GuestAPIError: Error {
    case invalidRequest(String), operationFailed(String), unavailable(String)
}
enum GuestAPI {
    static func string(_ params: [String: Any], _ key: String) throws -> String {
        guard let value = params[key] as? String, !value.isEmpty else {
            throw GuestAPIError.invalidRequest(key)
        }
        return value
    }
}
enum GuestShellSessionHandler {
    static func resolveProgram(_: String) throws -> String? { "/bin/sh" }
}

@main
struct ShellCommandTests {
    static let expectedKeys: Set<String> = [
        "stdout", "stderr", "exit_code", "timed_out", "cancelled",
        "stdout_truncated", "stderr_truncated", "request_id",
    ]

    static func main() throws {
        let commands = GuestShellCommands.shared
        var count = 0
        for override: [String: Any] in [
            ["cwd": 123], ["cwd": "relative/path"], ["timeout_ms": "100"], ["timeout_ms": true],
            ["timeout_ms": 1.5], ["timeout_ms": 0], ["timeout_ms": 120001],
            ["cmd": "prefix\0suffix"], ["cwd": "/tmp\0suffix"], ["request_id": "not-a-uuid"],
        ] {
            var params: [String: Any] = ["request_id": UUID().uuidString, "cmd": "printf executed"]
            params.merge(override) { _, new in new }
            do {
                _ = try commands.execute(params)
                fatalError("invalid parameters reached execution: \(override)")
            } catch GuestAPIError.invalidRequest { count += 1 }
        }

        let identifier = UUID().uuidString
        let params: [String: Any] = ["request_id": identifier, "cmd": "printf '%s' \"$PPID\""]
        let result = try commands.execute(params)
        precondition(Set(result.keys) == expectedKeys)
        precondition(result["stdout"] as? String == String(getpid()))
        precondition(result["exit_code"] as? Int == 0)
        precondition(result["cancelled"] as? Bool == false)
        precondition(result["request_id"] as? String == identifier)
        count += 1
        do {
            _ = try commands.execute(params)
            fatalError("finished request was replayed")
        } catch GuestAPIError.operationFailed { count += 1 }

        // Working directory execution and ENOTDIR/ENOENT error mapping.
        let pwdResult = try commands.execute(["cmd": "pwd -P", "cwd": "/tmp"])
        precondition(Set(pwdResult.keys) == expectedKeys)
        precondition(pwdResult["exit_code"] as? Int == 0)
        precondition((pwdResult["stdout"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix("/tmp") == true)
        count += 1

        do {
            _ = try commands.execute(["cmd": "pwd", "cwd": "/dev/null"])
            fatalError("ENOTDIR cwd unexpectedly succeeded")
        } catch let GuestAPIError.operationFailed(message) {
            precondition(message.lowercased().contains("not a directory"), "unexpected message: \(message)")
            count += 1
        }

        // Timeout kills process group.
        let timedOut = try commands.execute(["cmd": "sleep 30", "timeout_ms": 150])
        precondition(Set(timedOut.keys) == expectedKeys)
        precondition(timedOut["timed_out"] as? Bool == true)
        precondition(timedOut["cancelled"] as? Bool == false)
        precondition(timedOut["exit_code"] as? Int == 137)
        count += 1

        // Live cancellation kills active POSIX command.
        final class ReplyBox: @unchecked Sendable {
            private let lock = NSLock()
            private var value: [String: Any]?
            func set(_ v: [String: Any]?) { lock.withLock { value = v } }
            func get() -> [String: Any]? { lock.withLock { value } }
        }
        let cancelID = UUID().uuidString
        let cancelGroup = DispatchGroup()
        let cancelReply = ReplyBox()
        cancelGroup.enter()
        DispatchQueue.global().async {
            defer { cancelGroup.leave() }
            cancelReply.set(try? commands.execute(["request_id": cancelID, "cmd": "sleep 30", "timeout_ms": 10000]))
        }
        usleep(100_000)
        let cancelAck = try commands.cancelReply(["request_id": cancelID])
        precondition(cancelAck["cancelled"] as? Bool == true)
        precondition(cancelGroup.wait(timeout: .now() + .seconds(5)) == .success)
        precondition(cancelReply.get()?["cancelled"] as? Bool == true)
        precondition(cancelReply.get()?["exit_code"] as? Int == 137)
        count += 1

        // Dual-backend routing:
        // 1) No `cwd` + native match -> native handler runs even when POSIX sh is available.
        var nativeHits = 0
        let nativeID = UUID().uuidString
        let nativeHit = try commands.dispatch(["cmd": "id -u", "request_id": nativeID], program: "/bin/sh") { request in
            guard request.command == "id -u" else { return nil }
            nativeHits += 1
            return [
                "stdout": "native-uid\n", "stderr": "", "exit_code": 0,
                "timed_out": false, "cancelled": false,
                "stdout_truncated": false, "stderr_truncated": false,
                "request_id": request.requestID,
            ]
        }
        precondition(nativeHits == 1 && nativeHit["stdout"] as? String == "native-uid\n" && Set(nativeHit.keys) == expectedKeys)
        count += 1

        // 2) With `cwd` on a whitelisted command -> bypasses native handler and runs POSIX sh.
        let cwdHit = try commands.dispatch(["cmd": "id -u", "cwd": "/tmp"], program: "/bin/sh") { _ in
            fatalError("native handler must not run when cwd is supplied")
        }
        precondition(cwdHit["exit_code"] as? Int == 0 && cwdHit["stdout"] as? String == "\(geteuid())\n" && Set(cwdHit.keys) == expectedKeys)
        count += 1

        // 3) Unmatched command without POSIX sh (`program == nil`) -> unavailable;
        //    whitelisted command without POSIX sh -> native handler succeeds;
        //    `cwd` without POSIX sh -> unavailable.
        let noShellNative = try commands.dispatch(["cmd": "id -u"], program: nil) { request in
            guard request.command == "id -u" else { return nil }
            return [
                "stdout": "no-shell-native\n", "stderr": "", "exit_code": 0,
                "timed_out": false, "cancelled": false,
                "stdout_truncated": false, "stderr_truncated": false,
                "request_id": request.requestID,
            ]
        }
        precondition(noShellNative["stdout"] as? String == "no-shell-native\n" && Set(noShellNative.keys) == expectedKeys)
        for blocked: [String: Any] in [["cmd": "echo arbitrary"], ["cmd": "id -u", "cwd": "/tmp"]] {
            do {
                _ = try commands.dispatch(blocked, program: nil) { request in
                    request.command == "id -u" ? [:] : nil
                }
                fatalError("expected unavailable without POSIX shell: \(blocked)")
            } catch GuestAPIError.unavailable { count += 1 }
        }

        // A completed request's HTTP close must not consume an early-cancel
        // entry and eventually prevent cancellation of a queued command.
        for _ in 0 ..< 140 {
            let id = UUID().uuidString
            _ = try commands.execute(["request_id": id, "cmd": "exit 0"])
            precondition(!commands.cancel(id))
        }
        let cancelled = UUID().uuidString
        precondition(!commands.cancel(cancelled))
        let stopped = try commands.execute(["request_id": cancelled, "cmd": "printf must-not-run"])
        precondition(stopped["cancelled"] as? Bool == true)
        precondition(stopped["stdout"] as? String == "")
        count += 1
        print("\(count) Swift shell controller tests passed")
    }
}
