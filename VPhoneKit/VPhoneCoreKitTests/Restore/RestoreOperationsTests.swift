import Foundation
import Testing
@testable import VPhoneCoreKit

struct RestoreOperationsTests {
    private func bundle(in root: URL) throws -> VPhoneBundle {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let manifest = VPhoneVirtualMachineManifest(
            cpuCount: 2,
            memorySize: 1024 * 1024,
            romImages: .init(avpBooter: "a", avpSEPBooter: "b"),
        )
        return VPhoneBundle(url: root, manifest: manifest)
    }

    @Test func `resolve ECID prefers explicit`() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let b = try bundle(in: root)
        #expect(VPhoneRestoreOperations.resolveECID(explicit: "0xABCD", bundle: b) == "0xABCD")
    }

    @Test func `resolve ECID from prediction file`() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let b = try bundle(in: root)
        try "UDID=AAAA-1122334455667788\nECID=1122334455667788\n"
            .write(to: root.appendingPathComponent("udid-prediction.txt"), atomically: true, encoding: .utf8)
        #expect(VPhoneRestoreOperations.resolveECID(explicit: nil, bundle: b) == "1122334455667788")
    }

    @Test func `resolve ECID nil when missing`() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let b = try bundle(in: root)
        #expect(VPhoneRestoreOperations.resolveECID(explicit: nil, bundle: b) == nil)
    }

    @Test func `ramdisk restore requires one nonzero ECID consistent with the saved machine identity`() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let fresh = try bundle(in: root)
        let ecid: UInt64 = 0xFEDCBA9876543210
        #expect(throws: VPhoneRestoreError.ecidUnresolved) {
            try VPhoneRestoreOperations.restoreRamdiskECID(requested: nil, bundle: fresh)
        }
        #expect(throws: VPhoneRestoreError.ecidUnresolved) {
            try VPhoneRestoreOperations.restoreRamdiskECID(requested: 0, bundle: fresh)
        }
        #expect(try VPhoneRestoreOperations.restoreRamdiskECID(requested: ecid, bundle: fresh) == ecid)
        let id = try PropertyListSerialization.data(
            fromPropertyList: ["ECID": NSNumber(value: ecid)], format: .binary, options: 0,
        )
        let saved = VPhoneBundle(url: root, manifest: fresh.manifest.updating(machineIdentifier: id))
        #expect(try VPhoneRestoreOperations.restoreRamdiskECID(requested: nil, bundle: saved) == ecid)
        #expect(try VPhoneRestoreOperations.restoreRamdiskECID(requested: ecid, bundle: saved) == ecid)
        #expect(throws: VPhoneRestoreError.ecidMismatch) {
            try VPhoneRestoreOperations.restoreRamdiskECID(requested: 42, bundle: saved)
        }
        #expect(!FileManager.default.fileExists(atPath: fresh.configURL.path))
    }

    @Test func `a completed ramdisk restore saves the ECID once and refuses a changed identity`() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let fresh = try bundle(in: root)
        try fresh.manifest.write(to: fresh.configURL)
        let ecid: UInt64 = 0xFEDCBA9876543210
        try VPhoneRestoreOperations.saveRestoredECID(ecid, in: root)
        let saved = try VPhoneBundle.load(at: root)
        #expect(try VPhoneRestoreOperations.restoreRamdiskECID(requested: nil, bundle: saved) == ecid)
        #expect(saved.manifest.cpuCount == fresh.manifest.cpuCount)
        let snapshot = try Data(contentsOf: saved.configURL)
        try VPhoneRestoreOperations.saveRestoredECID(ecid, in: root)
        #expect(throws: VPhoneRestoreError.ecidMismatch) {
            try VPhoneRestoreOperations.saveRestoredECID(42, in: root)
        }
        #expect(try Data(contentsOf: saved.configURL) == snapshot)
    }

    @Test func `cached SHSH matches the ECID even when another ticket sorts first`() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let wanted = root.appendingPathComponent("FEDCBA9876543210.shsh")
        let other = root.appendingPathComponent("0000000000000001.shsh")
        let legacy = root.appendingPathComponent("auto.shsh")
        let legacyData = Data("legacy".utf8)
        let wantedData = Data("target".utf8)
        try legacyData.write(to: legacy)
        #expect(throws: VPhoneRestoreError.noMatchingSHSH(wanted.lastPathComponent)) {
            try VPhoneRestoreOperations.cachedSHSH(matching: wanted)
        }
        let fallback = try VPhoneRestoreOperations.cachedSHSH(matching: wanted, allowLegacyName: true)
        // Directory enumeration can return /private/var for a /var temporary directory.
        #expect(fallback.resolvingSymlinksInPath().path == legacy.resolvingSymlinksInPath().path)
        #expect(try Data(contentsOf: fallback) == legacyData)
        try Data("other".utf8).write(to: other)
        #expect(throws: VPhoneRestoreError.noMatchingSHSH(wanted.lastPathComponent)) {
            try VPhoneRestoreOperations.cachedSHSH(matching: wanted, allowLegacyName: true)
        }
        try FileManager.default.removeItem(at: legacy)
        #expect(throws: VPhoneRestoreError.noMatchingSHSH(wanted.lastPathComponent)) {
            try VPhoneRestoreOperations.cachedSHSH(matching: wanted, allowLegacyName: true)
        }
        try wantedData.write(to: wanted)
        for allowLegacyName in [false, true] {
            let selected = try VPhoneRestoreOperations.cachedSHSH(matching: wanted, allowLegacyName: allowLegacyName)
            #expect(selected.resolvingSymlinksInPath().path == wanted.resolvingSymlinksInPath().path)
            #expect(try Data(contentsOf: selected) == wantedData)
        }
    }

    @Test func `resolve UDID from prediction file`() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let b = try bundle(in: root)
        try "UDID=AAAABBBB-1122334455667788\nECID=1122334455667788\n"
            .write(to: root.appendingPathComponent("udid-prediction.txt"), atomically: true, encoding: .utf8)
        #expect(VPhoneRestoreOperations.resolveUDID(bundle: b) == "AAAABBBB-1122334455667788")
    }

    @Test func `resolve UDID nil when missing`() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let b = try bundle(in: root)
        #expect(VPhoneRestoreOperations.resolveUDID(bundle: b) == nil)
    }

    @Test func `is AEA encrypted detects magic`() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let enc = dir.appendingPathComponent("a.aea")
        try (Data([0x41, 0x45, 0x41, 0x31]) + Data([0, 1, 2])).write(to: enc)
        let plain = dir.appendingPathComponent("b.dmg")
        try Data([0, 0, 0, 0, 9]).write(to: plain)
        #expect(try VPhoneRestoreOperations.isAEAEncrypted(enc) == true)
        #expect(try VPhoneRestoreOperations.isAEAEncrypted(plain) == false)
    }
}
