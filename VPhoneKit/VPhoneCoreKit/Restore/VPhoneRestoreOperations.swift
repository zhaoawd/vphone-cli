import Darwin
import Foundation

public enum VPhoneRestoreError: Error, Equatable {
    case ecidUnresolved
    case ecidMismatch
    case noSHSH
    case noMatchingSHSH(String)
    case aeaDecryptFailed(String)
    case aeaStillEncrypted(String)
}

/// Without this, ArgumentParser prints the case name — a restore run with no
/// cached blob said `Error: noSHSH`, beside sibling failures from
/// `VPhoneRestoreBackendError` that have read as sentences all along.
///
/// `noRestoreDir` used to sit in the enum above and is gone: its one thrower
/// was `--offline`'s local restore-tree glob, and that now goes through
/// `VPhoneRestoreLayout.findRestoreDirectory`, whose own
/// `noRestoreDirectory(_:)` names the bundle it looked in.
extension VPhoneRestoreError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .ecidUnresolved:
            "Pass a nonzero --ecid or use a VM with an ECID in config.plist or udid-prediction.txt."
        case .ecidMismatch:
            "The requested ECID does not match the machine identifier in config.plist."
        case .noSHSH:
            "No saved SHSH blob found for this VM. Run `restore --get-shsh` first, or run without --offline."
        case let .noMatchingSHSH(name):
            "Expected one saved ticket named \(name) for this ECID. Check the VM's .shsh files."
        case let .aeaDecryptFailed(name):
            "Unable to decrypt \(name). Download the firmware again and retry the restore."
        case let .aeaStillEncrypted(name):
            "\(name) is still encrypted after decryption. Download the firmware again and retry the restore."
        }
    }
}

public enum VPhoneRestoreOperations {
    // MARK: - ECID

    /// ECID from `--ecid`, else the `ECID=` line of the bundle's udid-prediction.txt.
    public static func resolveECID(explicit: String?, bundle: VPhoneBundle) -> String? {
        if let explicit, !explicit.isEmpty {
            return explicit
        }
        return predictedValue(forKey: "ECID=", bundle: bundle)
    }

    /// The standalone ramdisk boot neither generates nor saves a new machine identity.
    public static func restoreRamdiskECID(requested: UInt64?, bundle: VPhoneBundle) throws -> UInt64 {
        let identifier = bundle.manifest.machineIdentifier
        if identifier.isEmpty {
            guard let requested, requested != 0 else { throw VPhoneRestoreError.ecidUnresolved }
            return requested
        }
        guard let plist = try? PropertyListSerialization.propertyList(from: identifier, format: nil) as? [String: Any],
              let stored = plist["ECID"] as? UInt64, stored != 0
        else { throw VPhoneManifestError.parseFailed(path: bundle.configURL.path) }
        guard requested == nil || requested == stored else { throw VPhoneRestoreError.ecidMismatch }
        return stored
    }

    /// Preserve the restored identity before the first disk boot can generate a new ECID.
    public static func saveRestoredECID(_ ecid: UInt64, in vmDir: URL) throws {
        let current = try VPhoneBundle.load(at: vmDir)
        _ = try restoreRamdiskECID(requested: ecid, bundle: current)
        guard current.manifest.machineIdentifier.isEmpty else { return }
        let identifier = try PropertyListSerialization.data(
            fromPropertyList: ["ECID": NSNumber(value: ecid)], format: .binary, options: 0,
        )
        try current.manifest.updating(machineIdentifier: identifier).write(to: current.configURL)
        try VPhoneHostFilePermissions.makeAccessible(at: current.configURL)
    }

    /// Never choose between machines by directory order. Older DFU caches can
    /// contain a single blob whose name has no ECID, such as auto.shsh.
    public static func cachedSHSH(matching expected: URL, allowLegacyName: Bool = false) throws -> URL {
        let candidates = try FileManager.default.contentsOfDirectory(
            at: expected.deletingLastPathComponent(), includingPropertiesForKeys: nil,
        ).filter { $0.pathExtension.lowercased() == "shsh" }
        guard !candidates.isEmpty else { throw VPhoneRestoreError.noSHSH }
        let matches = candidates.filter {
            $0.lastPathComponent.caseInsensitiveCompare(expected.lastPathComponent) == .orderedSame
        }
        let selected: URL
        if matches.count == 1 {
            selected = matches[0]
        } else if allowLegacyName, candidates.count == 1,
                  VPhoneBootPatterns.normalizeECID(candidates[0].deletingPathExtension().lastPathComponent) == nil {
            selected = candidates[0]
        } else {
            throw VPhoneRestoreError.noMatchingSHSH(expected.lastPathComponent)
        }
        guard try VPhoneVirtualMachineManifest.requireRegularFileIfPresent(at: selected) else {
            throw VPhoneRestoreError.noSHSH
        }
        return selected
    }

    // MARK: - UDID

    /// UDID from the `UDID=` line of the bundle's udid-prediction.txt, or nil.
    public static func resolveUDID(bundle: VPhoneBundle) -> String? {
        predictedValue(forKey: "UDID=", bundle: bundle)
    }

    /// First `<key>value` line of the bundle's udid-prediction.txt, or nil.
    private static func predictedValue(forKey key: String, bundle: VPhoneBundle) -> String? {
        let pred = bundle.url.appendingPathComponent("udid-prediction.txt")
        guard let text = try? String(contentsOf: pred, encoding: .utf8) else { return nil }
        for line in text.split(whereSeparator: \.isNewline) where line.hasPrefix(key) {
            let value = line.dropFirst(key.count).trimmingCharacters(in: .whitespaces)
            return value.isEmpty ? nil : value
        }
        return nil
    }

    // MARK: - AEA

    /// True if the file begins with the AEA1 magic (`41 45 41 31`).
    public static func isAEAEncrypted(_ url: URL) throws -> Bool {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let head = handle.readData(ofLength: 4)
        return head == Data([0x41, 0x45, 0x41, 0x31])
    }

    /// Decrypt every AEA1-encrypted `*.dmg.aea` with macOS's aea tool, keeping
    /// the `.aea` filename expected by the offline restore manifest.
    public static func decryptAEAImages(inRestoreDir dir: URL) throws {
        let fm = FileManager.default
        let entries = (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        for aea in entries where aea.lastPathComponent.hasSuffix(".dmg.aea") {
            guard try isAEAEncrypted(aea) else { continue }
            let decrypted = dir.appendingPathComponent(".\(aea.lastPathComponent).decrypted-\(UUID().uuidString)")
            defer { try? fm.removeItem(at: decrypted) }
            let key = try vphoneRunBlocking { try await VPhoneAEA.symmetricKey(of: aea) }
            let code = try VPhoneProcessRunner.runStreaming(
                URL(fileURLWithPath: "/usr/bin/aea"),
                ["decrypt", "-i", aea.path, "-o", decrypted.path, "-key-value", key],
            )
            guard code == 0 else { throw VPhoneRestoreError.aeaDecryptFailed(aea.lastPathComponent) }
            guard fm.fileExists(atPath: decrypted.path) else {
                throw VPhoneRestoreError.aeaDecryptFailed(aea.lastPathComponent)
            }
            guard try !isAEAEncrypted(decrypted) else {
                throw VPhoneRestoreError.aeaStillEncrypted(aea.lastPathComponent)
            }
            guard rename(decrypted.path, aea.path) == 0 else {
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
            }
        }
    }
}
