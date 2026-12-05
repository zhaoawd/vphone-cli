import CoreFoundation
import Foundation
import IcliKit
#if canImport(VphonedNative)
import VphonedNative
#endif

// MARK: - Verified foreground

/// The process that owns the interface an accessibility operation targets.
/// `==` compares the process, not how it was identified.
struct ForegroundApp: Equatable {
    let bundle: String
    let pid: Int
    let verified: Bool
    let source: String

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.bundle == rhs.bundle && lhs.pid == rhs.pid && lhs.verified == rhs.verified
    }
}

extension GuestAPI {
    static let springboardBundle = "com.apple.springboard"
    static let pineboardBundle = "com.apple.PineBoard"
    private static let springboardExecutable = "/System/Library/CoreServices/SpringBoard.app/SpringBoard"

    static func isShellBoard(_ bundle: String) -> Bool {
        bundle == springboardBundle || bundle == pineboardBundle
    }

    /// The foreground process for accessibility work. A verified result is
    /// used as reported (respecting Duo's already-verified `front["pid"]`).
    /// An unverified one is accepted only for SpringBoard/PineBoard's own UI
    /// (Home Screen, Lock Screen), when `frontmostApp()` reports it without a
    /// verified source; every other unverified result fails.
    static func verifiedForeground() throws -> ForegroundApp {
        let front = frontmostApp()
        let source = front["source"] as? String ?? ""
        guard let bundle = front["bundle_id"] as? String, !bundle.isEmpty else {
            throw IcliError.unavailable("Cannot verify the foreground application for accessibility input")
        }
        let verified = foregroundBoolean(front["verified"])
        let shellBoard = verified == false && isShellBoard(bundle)
            && (source == "unavailable" || source == "springboard_query")
        guard verified == true || shellBoard else {
            throw IcliError.unavailable("Cannot verify the foreground application for accessibility input")
        }
        let pid: Int
        if verified == true, let directPID = foregroundPID(front["pid"]) {
            pid = directPID
        } else if bundle == springboardBundle {
            pid = try springboardPID()
        } else if bundle == pineboardBundle {
            pid = try pineboardPID()
        } else {
            pid = try appPID(bundle)
        }
        return ForegroundApp(bundle: bundle, pid: pid, verified: verified == true, source: source)
    }

    private static let uniqueProcess = "Cannot verify a unique foreground process for accessibility input"

    /// `runningApps()` never lists SpringBoard, so its pid comes from the
    /// process list: the one row whose executable is SpringBoard's.
    private static func springboardPID() throws -> Int {
        let rows = (try? listProcesses(filter: "SpringBoard"))?["processes"] as? [[String: Any]] ?? []
        let matches = rows.filter { $0["executable"] as? String == springboardExecutable }
        guard matches.count == 1, let pid = foregroundPID(matches[0]["pid"]) else {
            throw IcliError.unavailable(uniqueProcess)
        }
        return pid
    }

    /// PineBoard is not listed by `runningApps()`; resolve it via native
    /// `vp_springboard_pid()` when linked (or the process list in host tests).
    private static func pineboardPID() throws -> Int {
        #if canImport(VphonedNative)
        let nativePID = Int(vp_springboard_pid())
        if nativePID > 1 { return nativePID }
        #endif
        let rows = (try? listProcesses(filter: "PineBoard"))?["processes"] as? [[String: Any]] ?? []
        let matches = rows.filter { ($0["executable"] as? String)?.hasSuffix("/PineBoard") == true }
        guard matches.count == 1, let pid = foregroundPID(matches[0]["pid"]) else {
            throw IcliError.unavailable(uniqueProcess)
        }
        return pid
    }

    private static func appPID(_ bundle: String) throws -> Int {
        guard let apps = try runningApps()["apps"] as? [[String: Any]] else {
            throw IcliError.unavailable("Cannot verify the foreground application for accessibility input")
        }
        let matches = apps.filter { $0["bundle_id"] as? String == bundle }
        guard matches.count == 1, let pid = foregroundPID(matches[0]["pid"]) else {
            throw IcliError.unavailable(uniqueProcess)
        }
        return pid
    }

    private static func foregroundPID(_ value: Any?) -> Int? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
              let pid = Int(exactly: number.doubleValue), pid > 1, pid <= Int(Int32.max)
        else { return nil }
        return pid
    }

    private static func foregroundBoolean(_ value: Any?) -> Bool? {
        guard let value = value as? NSNumber, CFGetTypeID(value) == CFBooleanGetTypeID() else { return nil }
        return value.boolValue
    }
}
