import Darwin
import Foundation
import Testing
@testable import VPhoneCoreKit

@Suite("Hypervisor guest families and VirtualUSB sockets")
struct HypervisorFamilyAndSocketTests {
    // MARK: - All 7 Guest Families on Hypervisor

    @Test func `all seven guest families resolve screen, PPI, balloon eligibility, backend, and sockets on hypervisor`() throws {
        // Guard against adding a new Family without updating this matrix.
        #expect(VPhoneGuestDevice.Family.allCases.count == 7)

        struct Case {
            let family: VPhoneGuestDevice.Family
            let device: VPhoneGuestDevice
            let expectedWidth: Int
            let expectedHeight: Int
            let expectedPPI: Int
            let expectedScale: Double
            let expectedBalloon: Bool
            let expectedVphoned: String
        }

        let matrix: [Case] = [
            Case(
                family: .iPhone, device: .iPhone17_3,
                expectedWidth: 1179, expectedHeight: 2556, expectedPPI: 460, expectedScale: 3.0,
                expectedBalloon: true, expectedVphoned: "vphoned",
            ),
            Case(
                family: .iPad, device: .iPad16_1,
                expectedWidth: 1488, expectedHeight: 2266, expectedPPI: 326, expectedScale: 2.0,
                expectedBalloon: true, expectedVphoned: "vphoned",
            ),
            Case(
                family: .appleTV, device: .appleTV5_3,
                expectedWidth: 1920, expectedHeight: 1080, expectedPPI: 72, expectedScale: 1.0,
                expectedBalloon: false, expectedVphoned: "vphoned-tvos",
            ),
            Case(
                family: .homePod, device: .audioAccessory5_1,
                expectedWidth: 320, expectedHeight: 320, expectedPPI: 72, expectedScale: 1.0,
                expectedBalloon: false, expectedVphoned: "vphoned-tvos",
            ),
            Case(
                family: .homeView, device: .homeAccessory17_1,
                expectedWidth: 1088, expectedHeight: 1088, expectedPPI: 264, expectedScale: 2.0,
                expectedBalloon: false, expectedVphoned: "vphoned-tvos",
            ),
            Case(
                family: .watch, device: .watch7_18,
                expectedWidth: 416, expectedHeight: 496, expectedPPI: 326, expectedScale: 2.0,
                expectedBalloon: false, expectedVphoned: "vphoned-watchos",
            ),
            Case(
                family: .vision, device: .realityDevice14_1,
                expectedWidth: 1280, expectedHeight: 720, expectedPPI: 72, expectedScale: 1.0,
                expectedBalloon: false, expectedVphoned: "vphoned-visionos",
            ),
        ]

        #expect(Set(matrix.map(\.family)) == Set(VPhoneGuestDevice.Family.allCases))

        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("vphone-hv-families-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        for entry in matrix {
            #expect(entry.device.family == entry.family)
            #expect(entry.family.supportsVirtioMemoryBalloon == entry.expectedBalloon)
            #expect(entry.device.supportsVirtioMemoryBalloon == entry.expectedBalloon)
            #expect(VPhoneResources.vphonedName(for: entry.family) == entry.expectedVphoned)

            let manifest = VPhoneVirtualMachineManifest
                .newVM(cpuCount: 4, memoryMB: 4096, backend: .hypervisor)
                .updating(guestDevice: entry.device)

            let vmDir = root.appendingPathComponent(entry.family.rawValue, isDirectory: true)
            try FileManager.default.createDirectory(at: vmDir, withIntermediateDirectories: true)
            let configURL = vmDir.appendingPathComponent("config.plist")
            try manifest.write(to: configURL)

            let loaded = try VPhoneVirtualMachineManifest.load(from: configURL)
            #expect(loaded.effectiveBackend == .hypervisor)
            #expect(loaded.guestDevice == entry.device)
            #expect(loaded.guestDevice.family == entry.family)
            #expect(loaded.guestDevice.supportsVirtioMemoryBalloon == entry.expectedBalloon)
            #expect(loaded.screenConfig.width == entry.expectedWidth)
            #expect(loaded.screenConfig.height == entry.expectedHeight)
            #expect(loaded.screenConfig.pixelsPerInch == entry.expectedPPI)
            #expect(loaded.screenConfig.scale == entry.expectedScale)

            #expect(VPhoneHypervisorBootPlanner.usbSocketURL(in: vmDir).path == vmDir.appendingPathComponent("vphone-usb.sock").path)
            #expect(VPhoneHypervisorBootPlanner.usbmuxdSocketURL(in: vmDir).path == vmDir.appendingPathComponent("vphone-usbmuxd.sock").path)
            #expect(VPhoneHypervisorBootPlanner.vsockSocketURL(in: vmDir).path == vmDir.appendingPathComponent("vphone-vsock.sock").path)
            #expect(VPhoneHypervisorBootPlanner.cameraSocketURL(in: vmDir).path == vmDir.appendingPathComponent("vphone-camera.sock").path)
        }
    }

    @Test func `non-iOS variants (Apple TV 4K and foldable iPhone Duo) preserve exact screen geometry on hypervisor`() throws {
        let tv4k = VPhoneVirtualMachineManifest.newVM(backend: .hypervisor).updating(guestDevice: .appleTV14_1)
        #expect(tv4k.effectiveBackend == .hypervisor)
        #expect(tv4k.screenConfig == .init(width: 3840, height: 2160, pixelsPerInch: 144, scale: 2.0))
        #expect(!tv4k.guestDevice.supportsVirtioMemoryBalloon)

        let duo = VPhoneVirtualMachineManifest.newVM(backend: .hypervisor).updating(guestDevice: .iPhone19_4)
        #expect(duo.effectiveBackend == .hypervisor)
        #expect(duo.screenConfig == .init(width: 1398, height: 2034, pixelsPerInch: 460, scale: 3.0))
        #expect(duo.guestDevice.supportsVirtioMemoryBalloon)
    }

    @Test func `stageVphoned stages matching daemon binary for all seven guest families on hypervisor`() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("vphone-stage-all-\(UUID().uuidString)", isDirectory: true)
        let guestResources = root.appendingPathComponent("guest-resources", isDirectory: true)
        try FileManager.default.createDirectory(at: guestResources, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let payloads: [String: Data] = [
            "vphoned": Data("ios".utf8),
            "vphoned-tvos": Data("tvos".utf8),
            "vphoned-watchos": Data("watchos".utf8),
            "vphoned-visionos": Data("visionos".utf8),
        ]
        for (name, bytes) in payloads {
            try bytes.write(to: guestResources.appendingPathComponent(name))
        }

        let resources = VPhoneResources(base: root)
        let layout = VPhoneLaunchLayout(resources: resources)
        let devices: [(VPhoneGuestDevice, String)] = [
            (.iPhone17_3, "vphoned"),
            (.iPad16_1, "vphoned"),
            (.appleTV5_3, "vphoned-tvos"),
            (.audioAccessory5_1, "vphoned-tvos"),
            (.homeAccessory17_1, "vphoned-tvos"),
            (.watch7_18, "vphoned-watchos"),
            (.realityDevice14_1, "vphoned-visionos"),
        ]

        for (device, expectedName) in devices {
            let vmDir = root.appendingPathComponent(device.productType, isDirectory: true)
            try FileManager.default.createDirectory(at: vmDir, withIntermediateDirectories: true)
            let manifest = VPhoneVirtualMachineManifest.newVM(backend: .hypervisor).updating(guestDevice: device)
            let bundle = VPhoneBundle(url: vmDir, manifest: manifest)
            #expect(try layout.stageVphoned(into: bundle) == true)
            let staged = try Data(contentsOf: vmDir.appendingPathComponent(".vphoned.signed"))
            #expect(staged == payloads[expectedName])
        }
    }

    // MARK: - Restore ramdisk

    @Test func `restore boots the ramdisk with the AP ticket hash and machine sockets, leaving SEP in ROM`() throws {
        let root = URL(fileURLWithPath: "/tmp/vp-restore-\(UUID().uuidString)", isDirectory: true)
        let fw = root.appendingPathComponent("hv-restore-fw", isDirectory: true)
        let fm = FileManager.default
        try fm.createDirectory(at: fw, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let manifest = VPhoneVirtualMachineManifest(
            cpuCount: 4, memorySize: 4096 * 1024 * 1024, diskImage: "My Disk.img",
            romImages: .init(avpBooter: "OpenAVB.bin", avpSEPBooter: "OpenSEP.bin"),
            sepStorage: "My SEPStorage", guestProductType: "iPhone19,4",
        )
        let bundle = VPhoneBundle(url: root, manifest: manifest)
        try manifest.write(to: bundle.configURL)
        let config = try Data(contentsOf: bundle.configURL)
        for name in [manifest.diskImage, "OpenSEP.bin"] {
            try Data([1]).write(to: root.appendingPathComponent(name))
        }
        for name in ["sptm", "txm", "kc", "dt", "trustcache", "sep-firmware"] {
            try Data([1]).write(to: fw.appendingPathComponent("\(name).im4p"))
        }
        func plan(ticket: Data) throws -> [String] {
            let shsh = try PropertyListSerialization.data(
                fromPropertyList: ["ApImg4Ticket": ticket], format: .binary, options: 0,
            )
            return try VPhoneHypervisorBootPlanner.restoreRamdiskArguments(
                for: bundle, ecid: 0xFEDCBA9876543210, shsh: shsh, resources: VPhoneResources(base: root),
            )
        }
        let ticket = Data("abc".utf8)
        #expect(throws: VPhoneHypervisorBootPlanner.Error.self) { try plan(ticket: ticket) }
        try Data([1]).write(to: fw.appendingPathComponent("ramdisk.im4p"))
        #expect(throws: VPhoneHypervisorBootPlanner.Error.self) { try plan(ticket: Data()) }
        let args = try plan(ticket: ticket)
        #expect(args == [
            "--config", bundle.configURL.path, "--fw-dir", fw.path,
            "--smp", "4", "--dram-mb", "4096",
            "--disk", root.path + "/My Disk.img", "--opensep", root.path + "/OpenSEP.bin",
            "--sep-storage", root.path + "/My SEPStorage", "--ecid", "0xFEDCBA9876543210",
            "--boot-manifest-hash", "cb00753f45a35e8bb5a03d699ac65007272c32ab0eded1631a8b605a43ff5bed8086072ba1e7cc2358baeca134c825a7",
            "--no-balloon", "--vsock-sock", root.path + "/vphone-vsock.sock",
            "--usbmuxd-sock", root.path + "/vphone-usbmuxd.sock", "--headless", "--wd", "0",
        ])
        #expect(try Data(contentsOf: bundle.configURL) == config)
        #expect(!fm.fileExists(atPath: root.path + "/hv-fw"))

        let restore = root.appendingPathComponent("iPhone19,4_Test_Restore", isDirectory: true)
        try fm.createDirectory(at: restore, withIntermediateDirectories: true)
        let build = try PropertyListSerialization.data(
            fromPropertyList: ["BuildIdentities": [["Ap,OSLongVersion": "23.4.2.1.1,0"]]], format: .binary, options: 0,
        )
        try build.write(to: restore.appendingPathComponent("BuildManifest.plist"))
        #expect(try plan(ticket: ticket) == args + ["--restore-os-version", "23.4.2.1.1,0"])

        let mux = VPhoneHypervisorBootPlanner.usbmuxdSocketURL(in: root)
        try Data([1]).write(to: mux)
        #expect(throws: VPhoneHypervisorBootPlanner.Error.self) { try plan(ticket: ticket) }
        #expect(try Data(contentsOf: mux) == Data([1]))
        try fm.removeItem(at: mux)
        try fm.createSymbolicLink(at: root.appendingPathComponent(manifest.sepStorage), withDestinationURL: bundle.configURL)
        #expect(throws: VPhoneManifestError.self) { try plan(ticket: ticket) }
    }

    // MARK: - VirtualUSB & usbmuxd Socket Derivation and Liveness

    @Test func `hypervisor boot planner derives canonical USB and usbmuxd socket paths and environment names`() {
        let vmDir = URL(fileURLWithPath: "/tmp/example-vm", isDirectory: true)
        #expect(VPhoneHypervisorBootPlanner.usbSocketEnvironmentVariable == "VPHONE_USB_SOCKET")
        #expect(VPhoneHypervisorBootPlanner.usbmuxdSocketEnvironmentVariable == "USBMUXD_SOCKET_ADDRESS")
        #expect(VPhoneHypervisorBootPlanner.usbSocketURL(in: vmDir).path == "/tmp/example-vm/vphone-usb.sock")
        #expect(VPhoneHypervisorBootPlanner.usbmuxdSocketURL(in: vmDir).path == "/tmp/example-vm/vphone-usbmuxd.sock")
        #expect(
            VPhoneHypervisorBootPlanner.usbmuxdSocketAddress(in: vmDir)
                == "UNIX:/tmp/example-vm/vphone-usbmuxd.sock",
        )
        #expect(
            VPhoneHypervisorBootPlanner.usbmuxdEnvironmentAssignment(in: vmDir)
                == "USBMUXD_SOCKET_ADDRESS=UNIX:/tmp/example-vm/vphone-usbmuxd.sock",
        )
    }

    @Test func `hypervisor boot command supports dfu mode without rejection`() throws {
        let vmDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("vphone-hv-dfu-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: vmDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: vmDir) }

        let configURL = vmDir.appendingPathComponent("config.plist")
        try VPhoneVirtualMachineManifest.newVM(backend: .hypervisor).write(to: configURL)

        var boot = VPhoneBootCommand(config: configURL, dfu: true, backend: .hypervisor)
        #expect(boot.noGraphics)
        #expect(boot.bootArguments == ["--config", configURL.path, "--dfu", "--backend", "hypervisor"])
        try boot.validate()
    }

    @Test func `live USB and usbmuxd socket probes distinguish listening sockets from missing or stale files`() throws {
        // Keep path short so sockaddr_un.sun_path accepts direct bind in the test.
        let vmDir = URL(fileURLWithPath: "/tmp/vp-sock-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: vmDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: vmDir) }

        #expect(VPhoneHypervisorBootPlanner.liveUSBSocketURL(in: vmDir) == nil)
        #expect(VPhoneHypervisorBootPlanner.liveUSBMuxdSocketURL(in: vmDir) == nil)

        let usbPath = VPhoneHypervisorBootPlanner.usbSocketURL(in: vmDir).path
        let muxPath = VPhoneHypervisorBootPlanner.usbmuxdSocketURL(in: vmDir).path

        let usbFD = try bindListeningUnixSocket(at: usbPath)
        let muxFD = try bindListeningUnixSocket(at: muxPath)

        #expect(VPhoneHypervisorBootPlanner.liveUSBSocketURL(in: vmDir)?.path == usbPath)
        #expect(VPhoneHypervisorBootPlanner.liveUSBMuxdSocketURL(in: vmDir)?.path == muxPath)

        // Closing the listeners leaves stale socket entries on disk; probes must ignore them.
        close(usbFD)
        close(muxFD)
        #expect(FileManager.default.fileExists(atPath: usbPath))
        #expect(FileManager.default.fileExists(atPath: muxPath))
        #expect(VPhoneHypervisorBootPlanner.liveUSBSocketURL(in: vmDir) == nil)
        #expect(VPhoneHypervisorBootPlanner.liveUSBMuxdSocketURL(in: vmDir) == nil)
    }

    @Test func `launch cleanup removes stale machine sockets and preserves live sockets and ordinary files`() throws {
        let dir = URL(fileURLWithPath: "/tmp/vp-exit-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: dir) }
        let paths = ["vphone.sock", "vphone-vsock.sock", "vphone-camera.sock", "vphone-usb.sock", "vphone-usbmuxd.sock"]
            .map { dir.appendingPathComponent($0) }
        for url in paths.dropLast(2) {
            close(try bindListeningUnixSocket(at: url.path))
        }
        let live = try bindListeningUnixSocket(at: paths[3].path)
        defer { close(live) }
        let file = Data("ordinary file".utf8)
        try file.write(to: paths[4])
        VPhoneLaunchLayout.removeStaleSockets(in: dir)
        for url in paths.dropLast(2) {
            #expect(!FileManager.default.fileExists(atPath: url.path))
        }
        #expect(VPhoneHypervisorBootPlanner.liveUSBSocketURL(in: dir) == paths[3])
        #expect(try Data(contentsOf: paths[4]) == file)
    }

    private func bindListeningUnixSocket(at path: String) throws -> Int32 {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        try #require(fd >= 0)
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = path.utf8CString
        try #require(bytes.count <= MemoryLayout.size(ofValue: addr.sun_path))
        withUnsafeMutableBytes(of: &addr.sun_path) { buf in
            for (i, b) in bytes.enumerated() {
                buf[i] = UInt8(bitPattern: b)
            }
        }
        let bound = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bound == 0, Darwin.listen(fd, 4) == 0 else {
            close(fd)
            Issue.record("Failed to bind/listen on \(path): errno=\(errno)")
            throw POSIXError(.EIO)
        }
        return fd
    }
}
