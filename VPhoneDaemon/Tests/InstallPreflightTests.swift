import Foundation

enum InstallPreflightTests {
    static func run() throws {
        let control = Data(#"{"complete":true,"tag255_control_seen":true,"regions":8}"#.utf8)
        let first = "Tag: 1   0x0 0000000000000001-0000000000001001 [ 4K]r--/r-- 2\n"
        let second = "Tag: 255 0x0 0000000000001001-0000000000002001 [ 4K]rw-/rw- 1\n"
        let identity = GuestSpringBoardIdentity(pid: 23, seconds: 1700000000, microseconds: 19)
        func observe(_ rows: String, _ footer: String, positive: Data = control,
                     after: GuestSpringBoardIdentity? = nil) throws -> [String: Any] {
            var lookups = 0
            return try GuestInstallPreflight.inspect(identity: {
                lookups += 1
                return lookups == 1 ? identity : after ?? identity
            }, control: { positive }, report: { pid in
                precondition(pid == identity.pid)
                return Data((rows + footer).utf8)
            })
        }
        let one = "# complete regions=1 method=proc_pidinfo\n"
        let two = "# complete regions=2 method=proc_pidinfo\n"
        let clean = try observe(first, one)
        precondition(clean["verdict"] as? String == "clean" && clean["regions_total"] as? Int == 1)
        let residue = try observe(first + second, two)
        precondition(residue["verdict"] as? String == "residue" && residue["tag255_count"] as? Int == 1)
        precondition(Set(residue.keys) == ["springboard_before", "springboard_after", "complete", "control_regions",
                                            "regions_total", "tag255_count", "tag255_control_seen", "verdict"])
        func refuses(_ body: () throws -> [String: Any]) {
            do { _ = try body(); preconditionFailure("preflight accepted invalid evidence") } catch {}
        }
        for (rows, footer) in [(first, ""), (first, two), ("", one), (first + first, two),
                               (first + "invalid\n", two), (first, one + "extra\n")] {
            refuses { try observe(rows, footer) }
        }
        for bad in [#"{"complete":true,"tag255_control_seen":false,"regions":8}"#,
                    #"{"complete":false,"tag255_control_seen":true,"regions":8}"#,
                    #"{"complete":true,"tag255_control_seen":true,"regions":0}"#, "{}"] {
            refuses { try observe(first, one, positive: Data(bad.utf8)) }
        }
        refuses { try observe(first, one, after: .init(pid: 23, seconds: 1700000000, microseconds: 20)) }
        refuses { try observe(first, one, after: .init(pid: 24, seconds: 1700000000, microseconds: 19)) }
        try checkInstallCleanup()
        print("Install preflight: clean, residue, independent identity, positive control and incomplete reports passed")
    }

    private static func checkInstallCleanup() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let ipa = root.appendingPathComponent("test.ipa")
        let certificate = root.appendingPathComponent("test.p12")
        for succeeds in [true, false] {
            try Data([1]).write(to: ipa)
            try Data([2]).write(to: certificate)
            do {
                let result = try GuestInstallInputs.consume(ipa: ipa.path, certificate: certificate.path) {
                    if !succeeds { throw CocoaError(.fileReadCorruptFile) }
                    return 23
                }
                precondition(succeeds && result == 23)
            } catch let error as CocoaError {
                precondition(!succeeds && error.code == .fileReadCorruptFile)
            }
            precondition(!FileManager.default.fileExists(atPath: ipa.path))
            precondition(!FileManager.default.fileExists(atPath: certificate.path))
        }
        try Data([2]).write(to: certificate)
        do {
            _ = try GuestInstallInputs.consume(ipa: root.path, certificate: certificate.path) { 23 }
            preconditionFailure("unremoved installation input reported success")
        } catch GuestAPIError.operationFailed {}
        precondition(!FileManager.default.fileExists(atPath: certificate.path))
        try Data([1]).write(to: ipa)
        do {
            try GuestInstallInputs.consume(ipa: ipa.path + "\0suffix", certificate: "") { () -> Void in
                preconditionFailure("invalid path reached installer")
            }
            preconditionFailure("accepted NUL in installation path")
        } catch GuestAPIError.invalidRequest {}
        precondition(FileManager.default.fileExists(atPath: ipa.path))
        print("Install input cleanup passed for success, installer failure and unlink failure")
    }
}
