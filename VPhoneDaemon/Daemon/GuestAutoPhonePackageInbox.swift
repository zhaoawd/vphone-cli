import Darwin
import Foundation

/// The guest directory named by AutoPhone's package store. Hold each directory
/// open so a rename or symlink cannot redirect chmod or cleanup elsewhere.
struct GuestAutoPhonePackageInbox: Sendable {
    static let path = "/var/mobile/Media/autophone/incoming"
    let mediaRoot: String

    func prepare() throws {
        try withDirectory(create: true) { fd in
            guard fchmod(fd, 0o777) == 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        }
    }

    func removeIPA(named filename: String) throws {
        guard Self.isStagedIPA(filename) else { throw POSIXError(.EINVAL) }
        do {
            try withDirectory(create: false) { fd in
                guard unlinkat(fd, filename, 0) == 0 || errno == ENOENT else {
                    throw POSIXError(.init(rawValue: errno) ?? .EIO)
                }
            }
        } catch let error as POSIXError where error.code == .ENOENT {
            // rm -f also succeeds if the staging directory does not exist.
        }
    }

    static func isStagedIPA(_ name: String) -> Bool {
        guard name.utf8.count <= Int(NAME_MAX), !name.contains("/"), !name.utf8.contains(0),
              !name.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }),
              name.hasSuffix(".ipa"), let dash = name.dropLast(4).lastIndex(of: "-"), dash > name.startIndex
        else { return false }
        let token = name[name.index(after: dash)...].dropLast(4).utf8
        return token.count == 32 && token.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    private func withDirectory(create: Bool, _ body: (Int32) throws -> Void) throws {
        let flags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC
        var fd = open(mediaRoot, flags)
        guard fd >= 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        defer { close(fd) }
        for name in ["autophone", "incoming"] {
            if create, mkdirat(fd, name, 0o755) != 0, errno != EEXIST {
                throw POSIXError(.init(rawValue: errno) ?? .EIO)
            }
            let child = openat(fd, name, flags)
            guard child >= 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
            close(fd)
            fd = child
        }
        try body(fd)
    }
}
