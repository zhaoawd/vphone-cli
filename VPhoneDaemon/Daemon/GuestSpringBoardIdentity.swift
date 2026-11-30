import Foundation
import VphonedNative

struct GuestSpringBoardIdentity: Equatable, Sendable {
    let pid: Int32
    let seconds: Int64
    let microseconds: Int32

    var record: [String: Any] {
        ["pid": Int(pid), "started_seconds": Int(seconds), "started_microseconds": Int(microseconds)]
    }

    static func current() throws -> Self {
        var pid: Int32 = 0
        var seconds: Int64 = 0
        var microseconds: Int32 = 0
        let error = vp_springboard_identity(&pid, &seconds, &microseconds)
        guard error == 0 else { throw POSIXError(POSIXErrorCode(rawValue: error) ?? .EIO) }
        return Self(pid: pid, seconds: seconds, microseconds: microseconds)
    }
}
