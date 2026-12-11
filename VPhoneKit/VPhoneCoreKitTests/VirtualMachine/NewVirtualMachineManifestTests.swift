import Foundation
import Testing
@testable import VPhoneCoreKit

/// `VPhoneVirtualMachineManifest.newVM` replaces `scripts/vm_manifest.py`.
///
/// These assert the legacy values and the v2 schema marker, because the file
/// they write is what every later boot reads: a wrong type or a missing key
/// here surfaces as a VM that will not start, some distance from the cause.
///
/// The equivalence itself was checked by running both versions and comparing
/// the parsed plists key by key — identical for the default arguments and for
/// `--cpu 4 --memory 4096 --platform-fusing dev`. The v2 marker is deliberately
/// additional; the other values remain pinned to that comparison.
@Suite("Fresh VM manifest")
struct NewVirtualMachineManifestTests {
    @Test
    func `defaults match the Python's`() {
        let m = VPhoneVirtualMachineManifest.newVM()

        #expect(m.platformType == .vresearch101)
        #expect(m.cpuCount == 8)
        #expect(m.memorySize == 8192 * 1024 * 1024)
        #expect(m.diskImage == "Disk.img")
        #expect(m.nvramStorage == "nvram.bin")
        #expect(m.sepStorage == "SEPStorage")
        #expect(m.romImages?.avpBooter == "AVPBooter.vresearch1.bin")
        #expect(m.romImages?.avpSEPBooter == "AVPSEPBooter.vresearch1.bin")
        #expect(m.screenConfig.width == 1290)
        #expect(m.screenConfig.height == 2796)
        #expect(m.screenConfig.pixelsPerInch == 460)
        #expect(m.screenConfig.scale == 3.0)
        #expect(m.networkConfig.mode == .nat)
    }

    @Test
    func `machineIdentifier starts empty, for first boot to fill in`() {
        #expect(VPhoneVirtualMachineManifest.newVM().machineIdentifier.isEmpty)
    }

    @Test
    func `macAddress starts empty so the framework assigns one`() {
        // Not cosmetic: forcing a MAC here breaks guest networking.
        #expect(VPhoneVirtualMachineManifest.newVM().networkConfig.macAddress.isEmpty)
    }

    @Test
    func `memory is MB in, bytes out`() {
        #expect(VPhoneVirtualMachineManifest.newVM(memoryMB: 4096).memorySize == 4_294_967_296)
    }

    @Test
    func `platformFusing is absent unless asked for`() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("vphone-manifest-\(UUID().uuidString).plist")
        defer { try? FileManager.default.removeItem(at: url) }

        try VPhoneVirtualMachineManifest.newVM().write(to: url)
        let parsed = try PropertyListSerialization.propertyList(
            from: Data(contentsOf: url),
            format: nil,
        ) as? [String: Any]

        // Absent, not null: the host OS decides when the key is missing.
        #expect(parsed?["platformFusing"] == nil)
        #expect(parsed?["bridgeInterface"] == nil)
    }

    @Test
    func `platformFusing is written when asked for`() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("vphone-manifest-\(UUID().uuidString).plist")
        defer { try? FileManager.default.removeItem(at: url) }

        try VPhoneVirtualMachineManifest.newVM(platformFusing: .dev).write(to: url)
        let parsed = try PropertyListSerialization.propertyList(
            from: Data(contentsOf: url),
            format: nil,
        ) as? [String: Any]

        #expect(parsed?["platformFusing"] as? String == "dev")
    }

    @Test
    func `the exact v2 key set is written`() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("vphone-manifest-\(UUID().uuidString).plist")
        defer { try? FileManager.default.removeItem(at: url) }

        try VPhoneVirtualMachineManifest.newVM().write(to: url)
        let parsed = try #require(PropertyListSerialization.propertyList(
            from: Data(contentsOf: url),
            format: nil,
        ) as? [String: Any])

        #expect(parsed.keys.sorted() == [
            "cpuCount", "diskImage", "machineIdentifier", "memorySize",
            "networkConfig", "nvramStorage", "platformType", "romImages",
            "schemaVersion", "screenConfig", "sepStorage",
        ])
        #expect(parsed["schemaVersion"] as? Int == 2)
    }

    @Test
    func `manifest without v2 marker requires VM recreation`() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("vphone-manifest-\(UUID().uuidString).plist")
        defer { try? FileManager.default.removeItem(at: url) }

        try VPhoneVirtualMachineManifest.newVM().write(to: url)
        var parsed = try #require(PropertyListSerialization.propertyList(
            from: Data(contentsOf: url),
            format: nil,
        ) as? [String: Any])
        parsed.removeValue(forKey: "schemaVersion")
        let legacy = try PropertyListSerialization.data(fromPropertyList: parsed, format: .xml, options: 0)
        try legacy.write(to: url)

        do {
            _ = try VPhoneVirtualMachineManifest.load(from: url)
            Issue.record("A manifest without schemaVersion was accepted")
        } catch let error as VPhoneManifestError {
            if case let .unsupportedSchema(_, found) = error {
                #expect(found == nil)
                #expect(error.description.contains("Recreate this VM"))
            } else {
                Issue.record("Expected an unsupported schema error, got \(error)")
            }
        } catch {
            Issue.record("Expected a manifest error, got \(error)")
        }
    }

    @Test
    func `what is written can be read back`() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("vphone-manifest-\(UUID().uuidString).plist")
        defer { try? FileManager.default.removeItem(at: url) }

        let written = VPhoneVirtualMachineManifest.newVM(cpuCount: 4, memoryMB: 4096)
        try written.write(to: url)
        let read = try VPhoneVirtualMachineManifest.load(from: url)

        #expect(read.cpuCount == 4)
        #expect(read.memorySize == 4_294_967_296)
        #expect(read.romImages?.avpBooter == written.romImages?.avpBooter)
        #expect(read.networkConfig.mode == .nat)
    }

    @Test
    func `cpuCount stays an integer, not a string`() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("vphone-manifest-\(UUID().uuidString).plist")
        defer { try? FileManager.default.removeItem(at: url) }

        try VPhoneVirtualMachineManifest.newVM().write(to: url)
        let parsed = try #require(PropertyListSerialization.propertyList(
            from: Data(contentsOf: url),
            format: nil,
        ) as? [String: Any])

        // A number that becomes "8" parses fine and fails much later.
        #expect(parsed["cpuCount"] is NSNumber)
        #expect(parsed["cpuCount"] as? Int == 8)
        #expect(parsed["memorySize"] is NSNumber)
        #expect(parsed["machineIdentifier"] is Data)
    }
}

/// A foldable guest boots one of its two displays; `vm config --display`
/// writes the chosen one into the manifest.
@Suite("Foldable guest display")
struct FoldableGuestDisplayTests {
    @Test
    func `static display choice persists and fold restores an absent choice`() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(VPhoneFoldableDisplayChoice.read(in: root) == nil)
        for choice in [VPhoneFoldableDisplayChoice.outer, .inner] {
            try VPhoneFoldableDisplayChoice.write(choice, in: root)
            #expect(VPhoneFoldableDisplayChoice.read(in: root) == choice)
        }
        try VPhoneFoldableDisplayChoice.write(nil, in: root)
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("display-choice").path))
        #expect(VPhoneFoldableDisplayChoice.read(in: root) == nil)
        // Clearing the default twice is valid too.
        try VPhoneFoldableDisplayChoice.write(nil, in: root)
    }

    @Test
    func `screen edit persists without changing the guest or its other settings`() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let original = VPhoneVirtualMachineManifest.newVM().updating(guestDevice: .iPhone19_4)
            .updating(minimumMemorySize: 1536 * 1024 * 1024, hardwareKeyboardEnabled: false,
                      hardwareBluetooth: true, bluetoothCapture: true,
                      cameraSources: [.init(kind: .testPattern, front: true, back: true)])
        try original.write(to: root.appendingPathComponent("config.plist"))
        let bundle = try VPhoneBundle.load(at: root)
        let inner = try #require(original.guestDevice.innerScreen)
        _ = try VPhoneBundleOperations.setScreen(inner, in: bundle)
        let saved = try VPhoneBundle.load(at: root).manifest
        #expect(saved.screenConfig == inner)
        let restored = saved.updating(screenConfig: original.screenConfig)
        #expect(try PropertyListEncoder().encode(restored) == PropertyListEncoder().encode(original))
    }

    @Test
    func `iPhone Duo has an inner display and other phones none`() {
        let duo = VPhoneGuestDevice.iPhone19_4
        #expect(duo.screen == .init(width: 1398, height: 2034, pixelsPerInch: 460, scale: 3.0))
        #expect(duo.innerScreen == .init(width: 2007, height: 2853, pixelsPerInch: 460, scale: 3.0))
        #expect(VPhoneGuestDevice.iPhone17_3.innerScreen == nil)
        #expect(VPhoneGuestDevice.named("iPhone19,4")?.innerScreen == duo.innerScreen)
    }

    @Test
    func `changing the display keeps every other field`() throws {
        let original = VPhoneVirtualMachineManifest.newVM().updating(guestDevice: .iPhone19_4)
        let inner = try #require(VPhoneGuestDevice.iPhone19_4.innerScreen)
        let updated = original.updating(screenConfig: inner)
        #expect(updated.screenConfig == inner)
        let encoder = PropertyListEncoder()
        let restored = updated.updating(screenConfig: original.screenConfig)
        #expect(try encoder.encode(restored) == encoder.encode(original))
    }
}
