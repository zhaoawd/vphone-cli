import CryptoKit
import Foundation

enum GuestExecutableDigest {
    /// The RPC always supplies Bundle.main.executableURL. Reopen it for every measurement.
    static func measure(_ executable: URL) throws -> String {
        let file = try FileHandle(forReadingFrom: executable)
        defer { try? file.close() }
        var hasher = SHA256()
        var nonempty = false
        while let block = try file.read(upToCount: 64 * 1024), !block.isEmpty {
            nonempty = true
            hasher.update(data: block)
        }
        guard nonempty else { throw CocoaError(.fileReadCorruptFile) }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
