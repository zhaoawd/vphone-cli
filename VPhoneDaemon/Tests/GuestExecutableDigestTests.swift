import Foundation

@main
enum GuestExecutableDigestTests {
    static func main() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("agent")
        try Data("abc".utf8).write(to: file)
        let first = try GuestExecutableDigest.measure(file)
        precondition(first == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        try Data(repeating: 0, count: 131072).write(to: file, options: .atomic)
        let second = try GuestExecutableDigest.measure(file)
        precondition(second == "fa43239bcee7b97ca62f007cc68487560a39e19f74f3dde7486db3f98df8e471")
        try Data().write(to: file)
        do {
            _ = try GuestExecutableDigest.measure(file)
            preconditionFailure("Empty executable accepted")
        } catch CocoaError.fileReadCorruptFile {}
    }
}
