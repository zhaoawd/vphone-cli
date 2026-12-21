import CryptoKit
import Darwin
import Foundation

/// Recognize the legacy wire spellings emitted by AutoPhone. Each spelling
/// selects a native guest operation. No part of the request is interpreted.
enum GuestAutoPhoneShell {
    enum Target: Equatable, Sendable {
        case app(String)
        case url(String)

        func open(using rpc: (CoreMethod, [String: Any]) throws -> [String: Any]) throws {
            switch self {
            case let .app(id):
                let receipt = try rpc(.appsLaunch, ["bundle_id": id])
                guard let pid = receipt["pid"] as? Int, pid > 0, receipt["frontmost_verified"] as? Bool == true else {
                    throw GuestAPIError.operationFailed("Guest could not confirm the requested app in the foreground")
                }
            case let .url(url):
                _ = try rpc(.appsOpenUrl, ["url": url, "approve": true])
            }
        }
    }

    private enum Operation: Sendable {
        case uid, boot, identity, time, prepareInbox, processCommands
        case preference(String), removeIPA(String), open(Target)
    }

    private struct Result: Sendable {
        var stdout = ""
        var stderr = ""
        var code = 0
        var timedOut = false

        static let timeout = Result(stderr: "AutoPhone operation exceeded its response deadline", code: 137, timedOut: true)

        func reply(requestID: String) -> [String: Any] {
            let out = GuestProcessSpawnPolicy.cutOutput(Data(stdout.utf8), cap: GuestProcessSpawnPolicy.outputLimit)
            let err = GuestProcessSpawnPolicy.cutOutput(Data(stderr.utf8), cap: GuestProcessSpawnPolicy.outputLimit)
            return ["stdout": String(decoding: out.data, as: UTF8.self),
                    "stderr": String(decoding: err.data, as: UTF8.self),
                    "exit_code": Int(code), "timed_out": Bool(timedOut),
                    "cancelled": false,
                    "stdout_truncated": Bool(out.truncated), "stderr_truncated": Bool(err.truncated),
                    "request_id": requestID]
        }
    }

    private static let pathPrefix = "export PATH=/var/jb/usr/bin:/var/jb/bin:$PATH; "
    private static let workers = DispatchSemaphore(value: 4)

    private final class Pending: @unchecked Sendable {
        private let lock = NSLock()
        private let finished = DispatchSemaphore(value: 0)
        private var result = Result.timeout

        func finish(_ value: Result) {
            lock.withLock { result = value }
            finished.signal()
        }

        func wait(until deadline: DispatchTime) -> Result {
            guard finished.wait(timeout: deadline) == .success else { return .timeout }
            return lock.withLock { result }
        }
    }

    static func executeIfMatched(
        command: String, timeoutMS: Int, requestID: String,
        mediaRoot: String = "/private/var/mobile/Media",
        preferencesRoot: String = "/var/mobile/Library/Preferences",
        bootSession: @escaping @Sendable () -> String?,
        processes: @escaping @Sendable () throws -> [[String: Any]],
        open: @escaping @Sendable (Target) throws -> Void
    ) throws -> [String: Any]? {
        guard let operation = parse(command) else { return nil }
        let deadline = DispatchTime.now() + .milliseconds(timeoutMS)
        guard workers.wait(timeout: .now()) == .success else {
            throw GuestAPIError.unavailable("AutoPhone operations are busy")
        }
        // An OS request already submitted to LaunchServices may finish after
        // the client deadline. Keep its slot until it returns. Never replay it.
        let pending = Pending()
        DispatchQueue.global(qos: .userInitiated).async {
            defer { workers.signal() }
            guard DispatchTime.now() < deadline else { pending.finish(.timeout); return }
            let reply: Result
            do {
                let output = try perform(operation, mediaRoot: mediaRoot, preferencesRoot: preferencesRoot,
                                         bootSession: bootSession, processes: processes, open: open)
                reply = Result(stdout: output)
            } catch {
                reply = Result(stderr: String(describing: error), code: 1)
            }
            pending.finish(DispatchTime.now() < deadline ? reply : .timeout)
        }
        return pending.wait(until: deadline).reply(requestID: requestID)
    }

    static func execute(
        _ params: [String: Any], mediaRoot: String = "/private/var/mobile/Media",
        preferencesRoot: String = "/var/mobile/Library/Preferences",
        bootSession: @escaping @Sendable () -> String?,
        processes: @escaping @Sendable () throws -> [[String: Any]],
        open: @escaping @Sendable (Target) throws -> Void
    ) throws -> [String: Any] {
        guard let command = params["cmd"] as? String, !command.isEmpty, command.utf8.count <= 128 * 1024,
              !command.utf8.contains(0) else { throw GuestAPIError.invalidRequest("Expected a bounded AutoPhone command") }
        let requestID: String
        if params["request_id"] == nil {
            requestID = UUID().uuidString
        } else if let raw = params["request_id"] as? String, UUID(uuidString: raw) != nil {
            requestID = raw
        } else {
            throw GuestAPIError.invalidRequest("request_id must be a UUID")
        }
        if let rawCwd = params["cwd"] {
            guard let cwd = rawCwd as? String, cwd.hasPrefix("/"), !cwd.utf8.contains(0) else {
                throw GuestAPIError.invalidRequest("cwd must be an absolute path without NUL")
            }
            throw GuestAPIError.unavailable("POSIX shell is unavailable; install a bootstrap before shell.exec")
        }
        let timeout = try GuestPaging.strictInt(params["timeout_ms"], name: "timeout_ms", range: 1...120_000) ?? 30_000
        guard let reply = try executeIfMatched(
            command: command, timeoutMS: timeout, requestID: requestID,
            mediaRoot: mediaRoot, preferencesRoot: preferencesRoot,
            bootSession: bootSession, processes: processes, open: open
        ) else {
            throw GuestAPIError.unavailable("This command is outside the AutoPhone device operations supported by this guest")
        }
        return reply
    }

    private static func parse(_ wire: String) -> Operation? {
        let text = (wire.hasPrefix(pathPrefix) ? String(wire.dropFirst(pathPrefix.count)) : wire)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let inbox = GuestAutoPhonePackageInbox.path
        switch text {
        case "id -u": return .uid
        case "ps -A -o pid=,comm=": return .processCommands
        case "sysctl -n kern.bootsessionuuid", "/var/jb/usr/sbin/sysctl -n kern.bootsessionuuid": return .boot
        case timeRequest: return .time
        case identityRequest: return .identity
        case "mkdir -p \(inbox) && chmod 777 \(inbox)": return .prepareInbox
        default: break
        }
        for file in ["com.apple.UIKit.plist", "com.apple.Accessibility.plist"] {
            if text == "[ -f \"/var/mobile/Library/Preferences/\(file)\" ] && echo present || echo absent" {
                return .preference(file)
            }
        }
        if let path = argument(after: "rm -f ", in: text), path.hasPrefix(inbox + "/") {
            let name = String(path.dropFirst(inbox.count + 1))
            if GuestAutoPhonePackageInbox.isStagedIPA(name) { return .removeIPA(name) }
        }
        let uiopen = text.hasPrefix("/var/jb/usr/bin/uiopen ") ? "/var/jb/usr/bin/uiopen " : "uiopen "
        if let id = argument(after: uiopen + "--bundleid ", in: text) {
            let parts = id.split(separator: ".", omittingEmptySubsequences: false)
            if parts.count >= 2, parts.allSatisfy({ !$0.isEmpty && $0.utf8.allSatisfy {
                (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == 45
            } }) { return .open(.app(id)) }
        }
        if let value = argument(after: uiopen + "--url ", in: text), supportsURL(value) {
            return .open(.url(value))
        }
        return nil
    }

    private static func supportsURL(_ value: String) -> Bool {
        guard let url = URLComponents(string: value), let scheme = url.scheme?.lowercased(),
              let host = url.host?.lowercased(), !host.isEmpty else { return false }
        if scheme == "http" || scheme == "https" { return true }
        // Map entry points used by AutoPhone's route and pickup probes.
        guard url.user == nil, url.password == nil, url.port == nil else { return false }
        switch (scheme, host, url.percentEncodedPath) {
        case ("baidumap", "map", "/direction"), ("baidumap", "map", "/navi"), ("baidumap", "map", "/cost_share"),
             ("amapuri", "webview", "/amaponline"), ("iosamap", "webview", "/amaponline"):
            return true
        default:
            return false
        }
    }

    /// Decode one literal argument as produced by Python shlex.quote.
    private static func argument(after prefix: String, in text: String) -> String? {
        guard text.hasPrefix(prefix) else { return nil }
        let word = String(text.dropFirst(prefix.count))
        guard !word.isEmpty, !word.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else { return nil }
        if word.first == "'", word.last == "'", word.count >= 2 {
            let parts = word.dropFirst().dropLast().components(separatedBy: "'\"'\"'")
            guard !parts.contains(where: { $0.contains("'") }) else { return nil }
            return parts.joined(separator: "'")
        }
        let safe = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_@%+=:,./-")
        return word.unicodeScalars.allSatisfy({ safe.contains($0) }) ? word : nil
    }

    private static func perform(
        _ op: Operation, mediaRoot: String, preferencesRoot: String,
        bootSession: () -> String?, processes: () throws -> [[String: Any]], open: (Target) throws -> Void
    ) throws -> String {
        switch op {
        case .processCommands:
            let rows = try processes()
            guard !rows.isEmpty else { throw POSIXError(.ENODATA) }
            var output = ""
            var length = 0
            for row in rows {
                guard let pid = row["pid"] as? Int, pid >= 0, let path = row["executable"] as? String,
                      let name = row["name"] as? String else { throw POSIXError(.EINVAL) }
                // p_comm may be truncated. Prefer the executable path when available.
                guard !path.isEmpty || name.utf8.count < Int(MAXCOMLEN) else { throw POSIXError(.ENODATA) }
                let command = path.isEmpty ? name : path
                guard !command.isEmpty, command.rangeOfCharacter(from: .controlCharacters) == nil
                else { throw POSIXError(.EINVAL) }
                let line = "\(pid) \(command)\n"
                length += line.utf8.count
                guard length <= GuestProcessSpawnPolicy.outputLimit else { throw POSIXError(.EOVERFLOW) }
                output += line
            }
            return output
        case .uid: return "\(geteuid())\n"
        case .boot:
            guard let id = bootSession(), UUID(uuidString: id) != nil else { throw POSIXError(.ENODATA) }
            return id + "\n"
        case .time:
            let now = time(nil)
            return "\(now)\n" + (try localTime(now, format: "%z\n%Z")) + "\n"
        case .identity:
            guard let executable = Bundle.main.executableURL, executable.lastPathComponent == "vphoned",
                  let boot = bootSession(), UUID(uuidString: boot) != nil else { throw POSIXError(.ENODATA) }
            var info = kinfo_proc()
            var size = MemoryLayout.size(ofValue: info)
            var mib = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
            guard sysctl(&mib, 4, &info, &size, nil, 0) == 0, size == MemoryLayout.size(ofValue: info)
            else { throw POSIXError(.ESRCH) }
            let start = try localTime(info.kp_proc.p_un.__p_starttime.tv_sec, format: "%a %b %e %T %Y")
            let binary = try Data(contentsOf: executable, options: .mappedIfSafe)
            let digest = SHA256.hash(data: binary).map { String(format: "%02x", $0) }.joined()
            return "\(getpid())\n\(start)\n\(executable.path)\n\(digest)\n\(boot)\n"
        case let .preference(file):
            var info = stat()
            if stat(preferencesRoot + "/" + file, &info) == 0 { return info.st_mode & S_IFMT == S_IFREG ? "present\n" : "absent\n" }
            if errno == ENOENT || errno == ENOTDIR { return "absent\n" }
            throw POSIXError(.init(rawValue: errno) ?? .EIO)
        case .prepareInbox: try GuestAutoPhonePackageInbox(mediaRoot: mediaRoot).prepare()
        case let .removeIPA(name): try GuestAutoPhonePackageInbox(mediaRoot: mediaRoot).removeIPA(named: name)
        case let .open(target): try open(target)
        }
        return ""
    }

    private static func localTime(_ epoch: time_t, format: String) throws -> String {
        var epoch = epoch
        var local = tm()
        var text = [CChar](repeating: 0, count: 128)
        guard localtime_r(&epoch, &local) != nil else { throw POSIXError(.EINVAL) }
        let count = strftime(&text, text.count, format, &local)
        guard count > 0 else { throw POSIXError(.EINVAL) }
        return String(decoding: text.prefix(count).map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    // Wire constants from autophone/execution/world_identity.py and
    // autophone/device/runtime_observation.py. Only the exact requests match.
    static let timeRequest = #"""
    set -eu
    guest_epoch=$(date +%s)
    guest_offset=$(date +%z)
    guest_timezone=$(date +%Z)
    printf '%s\n%s\n%s\n' "$guest_epoch" "$guest_offset" "$guest_timezone"
    """#

    static let identityRequest = #"""
    set -eu
    export PATH=/var/jb/usr/sbin:/var/jb/sbin:/var/jb/usr/bin:/var/jb/bin:/iosbinpack64/usr/sbin:/iosbinpack64/sbin:/iosbinpack64/usr/bin:/iosbinpack64/bin:/usr/sbin:/usr/bin:/sbin:/bin
    runtime_pid=$PPID
    runtime_start=$(ps -p "$runtime_pid" -o lstart=)
    runtime_path=$(ps -p "$runtime_pid" -o comm=)
    [ -n "$runtime_start" ] && [ -f "$runtime_path" ]
    case "$runtime_path" in /*/vphoned) ;; *) exit 65 ;; esac
    if command -v sha256sum >/dev/null 2>&1; then
      runtime_hash=$(sha256sum "$runtime_path")
    elif command -v shasum >/dev/null 2>&1; then
      runtime_hash=$(shasum -a 256 "$runtime_path")
    else
      echo 'SHA-256 utility unavailable' >&2
      exit 69
    fi
    runtime_hash=${runtime_hash%% *}
    printf '%s\n' "$runtime_pid" "$runtime_start" "$runtime_path" "$runtime_hash"
    # kern.boottime 由“当前时间 − 运行时长”推算，guest 校时后微秒位会变；本次启动的身份取
    # kern.bootsessionuuid，同一次启动内恒定，重启才变。读不到就失败，不回退到 boottime。
    boot_session=$(sysctl -n kern.bootsessionuuid)
    [ -n "$boot_session" ] || exit 70
    printf '%s\n' "$boot_session"
    """#
}
