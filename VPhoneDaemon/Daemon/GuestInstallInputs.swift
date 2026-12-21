import Darwin
import Foundation

enum GuestInstallInputs {
    static func consume<T>(ipa: String, certificate: String, install: () throws -> T) throws -> T {
        guard !ipa.utf8.contains(0), !certificate.utf8.contains(0) else {
            throw GuestAPIError.invalidRequest("Installation paths must not contain NUL")
        }
        let installed = Result { try install() }
        var failures: [String] = []
        for path in [ipa, certificate] where !path.isEmpty {
            if unlink(path) != 0, errno != ENOENT {
                failures.append("\(path): \(String(cString: strerror(errno)))")
            }
        }
        if !failures.isEmpty {
            let cleanup = "Could not remove installation input: " + failures.joined(separator: ", ")
            if case let .failure(error) = installed {
                throw GuestAPIError.operationFailed("\(error.localizedDescription). \(cleanup)")
            }
            throw GuestAPIError.operationFailed(cleanup)
        }
        return try installed.get()
    }
}
