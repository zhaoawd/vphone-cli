import CoreFoundation
import Foundation
import IcliKit
#if canImport(VphonedNative)
import VphonedNative
#endif

// MARK: - Verified foreground

/// The process that owns the interface an accessibility operation targets.
/// `==` compares the process, not how it was identified: icli verifies
/// SpringBoard on most calls, and on others cannot.
struct ForegroundApp: Equatable {
    let bundle: String
    let pid: Int
    let verified: Bool
    let source: String

    var json: [String: Any] {
        ["bundle_id": bundle, "pid": pid, "verified": verified, "source": source]
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.bundle == rhs.bundle && lhs.pid == rhs.pid
    }
}

extension GuestAPI {
    static let springboardBundle = "com.apple.springboard"
    static let pineboardBundle = "com.apple.PineBoard"
    private static let springboardExecutable = "/System/Library/CoreServices/SpringBoard.app/SpringBoard"

    static func isShellBoard(_ bundle: String) -> Bool {
        bundle == springboardBundle || bundle == pineboardBundle
    }

    static func isUnverifiedShell(_ front: [String: Any]) -> Bool {
        guard foregroundBoolean(front["verified"]) == false,
              let bundle = front["bundle_id"] as? String, isShellBoard(bundle),
              let source = front["source"] as? String else { return false }
        return source == "unavailable" || source == "springboard_query"
    }

    /// apps.foreground can report an unknown PID. The system shell is absent
    /// from the running application list, but Duo may already have verified it.
    static func reportedForegroundPID(_ front: [String: Any], lookup: (String) throws -> Int?) rethrows -> Int {
        if foregroundBoolean(front["verified"]) == true, let pid = foregroundPID(front["pid"]) { return pid }
        guard let bundle = front["bundle_id"] as? String, !bundle.isEmpty, !isShellBoard(bundle) else { return 0 }
        return try lookup(bundle) ?? 0
    }

    /// An unverified shell may still own the Home or Lock Screen. Only a verified
    /// result can supply its PID directly, including when several apps share a bundle ID.
    static func verifiedForeground() throws -> ForegroundApp {
        let front = frontmostApp()
        let verified = foregroundBoolean(front["verified"]) == true
        guard let bundle = front["bundle_id"] as? String, !bundle.isEmpty,
              verified || isUnverifiedShell(front) else {
            throw IcliError.unavailable("Cannot verify the foreground application for accessibility input")
        }
        let directPID = verified ? foregroundPID(front["pid"]) : nil
        let pid = try directPID ?? resolveForegroundPID(bundle)
        return ForegroundApp(bundle: bundle, pid: pid, verified: verified, source: front["source"] as? String ?? "")
    }

    private static func resolveForegroundPID(_ bundle: String) throws -> Int {
        let matches: [[String: Any]]
        if isShellBoard(bundle) {
            // The system shell is absent from the running application list.
            #if canImport(VphonedNative)
            if bundle == pineboardBundle {
                let nativePID = Int(vp_springboard_pid())
                if nativePID > 1 { return nativePID }
            }
            #endif
            let springBoard = bundle == springboardBundle
            let rows = (try? listProcesses(filter: springBoard ? "SpringBoard" : "PineBoard"))?["processes"] as? [[String: Any]] ?? []
            matches = rows.filter {
                guard let path = $0["executable"] as? String else { return false }
                return springBoard ? path == springboardExecutable : path.hasSuffix("/PineBoard")
            }
        } else {
            matches = try GuestAppLookup.running().filter { $0["bundle_id"] as? String == bundle }
        }
        guard matches.count == 1, let pid = foregroundPID(matches[0]["pid"]) else {
            throw IcliError.unavailable("Cannot verify a unique foreground process for accessibility input")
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
