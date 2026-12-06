import CoreFoundation
import Darwin
import Foundation
import VphonedNative

private final class GuestShellCancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    func cancel() { lock.lock(); value = true; lock.unlock() }
    func isCancelled() -> Bool { lock.lock(); defer { lock.unlock() }; return value }
}

/// Validated `shell.exec` wire parameters shared across both the native
/// AutoPhone operations and the general POSIX shell backend.
struct GuestShellExecRequest: Sendable {
    let command: String
    let cwd: String?
    let requestID: String
    let timeoutMS: Int

    static func parse(_ params: [String: Any]) throws -> Self {
        let identifier: String
        if params["request_id"] == nil {
            identifier = UUID().uuidString
        } else {
            identifier = try GuestAPI.string(params, "request_id")
            guard UUID(uuidString: identifier) != nil else {
                throw GuestAPIError.invalidRequest("request_id must be a UUID")
            }
        }
        let command = try GuestAPI.string(params, "cmd")
        guard params["cwd"] == nil || params["cwd"] is String else {
            throw GuestAPIError.invalidRequest("cwd must be a string")
        }
        let cwd = params["cwd"] as? String
        guard !command.utf8.contains(0), command.utf8.count <= 128 * 1024,
              cwd == nil || (cwd!.hasPrefix("/") && !cwd!.utf8.contains(0)) else {
            throw GuestAPIError.invalidRequest("cmd/cwd contains an invalid value")
        }
        if let value = params["timeout_ms"] {
            guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else {
                throw GuestAPIError.invalidRequest("timeout_ms must be an integer")
            }
        }
        let timeout = (params["timeout_ms"] as? NSNumber)?.doubleValue ?? 30000
        guard timeout.isFinite, timeout.rounded() == timeout, timeout >= 1, timeout <= 120000 else {
            throw GuestAPIError.invalidRequest("timeout_ms must be 1...120000")
        }
        return Self(command: command, cwd: cwd, requestID: identifier, timeoutMS: Int(timeout))
    }
}

/// One-shot POSIX commands, independent of the interactive terminal route.
final class GuestShellCommands: @unchecked Sendable {
    static let shared = GuestShellCommands()
    private let lock = NSLock()
    private var jobs: [String: GuestShellCancellation] = [:]
    private var cancelledBeforeStart: [String: Date] = [:]
    private var completed: [String: Date] = [:]

    private func trimHistory() {
        completed = completed.filter { $0.value.timeIntervalSinceNow > -180 }
        cancelledBeforeStart = cancelledBeforeStart.filter { $0.value.timeIntervalSinceNow > -180 }
        for history in [true, false] {
            let values = history ? completed : cancelledBeforeStart
            if values.count >= 128, let oldest = values.min(by: { $0.value < $1.value })?.key {
                if history { completed.removeValue(forKey: oldest) }
                else { cancelledBeforeStart.removeValue(forKey: oldest) }
            }
        }
    }

    static var program: String? {
        (try? GuestShellSessionHandler.resolveProgram("sh")) ?? nil
    }

    @discardableResult
    func cancel(_ identifier: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if let job = jobs[identifier] { job.cancel(); return true }
        trimHistory()
        if completed[identifier] != nil { return false }
        cancelledBeforeStart[identifier] = Date()
        return false
    }

    func cancelReply(_ params: [String: Any]) throws -> [String: Any] {
        let identifier = try GuestAPI.string(params, "request_id")
        guard UUID(uuidString: identifier) != nil else {
            throw GuestAPIError.invalidRequest("request_id must be a UUID")
        }
        return ["cancelled": cancel(identifier)]
    }

    private func beginJob(_ identifier: String) throws -> GuestShellCancellation {
        let job = GuestShellCancellation()
        lock.lock()
        trimHistory()
        guard jobs.count < 8, jobs[identifier] == nil, completed[identifier] == nil else {
            lock.unlock()
            throw GuestAPIError.operationFailed("shell.exec is busy or request_id is already active")
        }
        if cancelledBeforeStart.removeValue(forKey: identifier) != nil { job.cancel() }
        jobs[identifier] = job
        lock.unlock()
        return job
    }

    private func endJob(_ identifier: String, recordCompletion: Bool) {
        lock.lock()
        jobs.removeValue(forKey: identifier)
        if recordCompletion {
            trimHistory()
            completed[identifier] = Date()
        }
        lock.unlock()
    }

    /// Dual-backend entry point for `shell.exec`:
    /// 1. Validate all parameters uniformly up front.
    /// 2. When `cwd` is absent and `autoPhone` claims the command, run the
    ///    native Duo operation (preserving `uiopen` foreground checks and
    ///    bootstrap-free guests).
    /// 3. Otherwise execute through the POSIX shell when available.
    func dispatch(
        _ params: [String: Any],
        program: String? = GuestShellCommands.program,
        autoPhone: ((GuestShellExecRequest) throws -> [String: Any]?)? = nil
    ) throws -> [String: Any] {
        let request = try GuestShellExecRequest.parse(params)
        if request.cwd == nil, let autoPhone {
            if let nativeReply = try runNativeIfMatched(request, autoPhone: autoPhone) {
                return nativeReply
            }
        }
        return try execute(params, program: program)
    }

    private func runNativeIfMatched(
        _ request: GuestShellExecRequest,
        autoPhone: (GuestShellExecRequest) throws -> [String: Any]?
    ) throws -> [String: Any]? {
        let job = try beginJob(request.requestID)
        var recordCompletion = false
        defer { endJob(request.requestID, recordCompletion: recordCompletion) }
        if job.isCancelled() {
            recordCompletion = true
            return [
                "stdout": "",
                "stderr": "",
                "exit_code": 137,
                "timed_out": false,
                "cancelled": true,
                "stdout_truncated": false,
                "stderr_truncated": false,
                "request_id": request.requestID,
            ]
        }
        let reply = try autoPhone(request)
        if reply != nil {
            recordCompletion = true
        }
        return reply
    }

    func execute(_ params: [String: Any], program: String? = GuestShellCommands.program) throws -> [String: Any] {
        let request = try GuestShellExecRequest.parse(params)
        guard let program else {
            throw GuestAPIError.unavailable("POSIX shell is unavailable; install a bootstrap before shell.exec")
        }
        let job = try beginJob(request.requestID)
        defer { endJob(request.requestID, recordCompletion: true) }
        var result = vp_shell_result()
        let context = Unmanaged.passUnretained(job).toOpaque()
        let check: @convention(c) (UnsafeMutableRawPointer?) -> Bool = { pointer in
            guard let pointer else { return true }
            return Unmanaged<GuestShellCancellation>.fromOpaque(pointer).takeUnretainedValue().isCancelled()
        }
        let code = vp_shell_execute(program, request.command, request.cwd, Int32(request.timeoutMS), check, context, &result)
        guard code == 0 else { throw GuestAPIError.operationFailed("shell.exec: \(String(cString: strerror(code)))") }
        defer { vp_shell_result_free(&result) }
        let stdout = String(decoding: UnsafeBufferPointer(start: result.out_bytes, count: result.out_length), as: UTF8.self)
        let stderr = String(decoding: UnsafeBufferPointer(start: result.err_bytes, count: result.err_length), as: UTF8.self)
        let identifier: String = request.requestID
        return ["stdout": stdout, "stderr": stderr, "exit_code": Int(result.exit_code),
                "timed_out": Bool(result.timed_out), "cancelled": Bool(result.cancelled),
                "stdout_truncated": Bool(result.stdout_truncated), "stderr_truncated": Bool(result.stderr_truncated),
                "request_id": identifier]
    }
}
