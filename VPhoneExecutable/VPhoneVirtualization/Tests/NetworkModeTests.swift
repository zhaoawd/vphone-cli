import Foundation
import VPhoneCoreKit

// Compile the app delegate's network extension with a guest and a NIC that
// need no VM. Plans, forwarding rules and config.plist use VPhoneCoreKit.
typealias Manifest = VPhoneVirtualMachineManifest

@MainActor
final class VPhoneHostLinkClient {
    static let shared = VPhoneHostLinkClient()
    var ports: [UInt16] = []
    func start(port: UInt16) { ports.append(port) }
}

@MainActor
final class VPhoneVirtualMachine {
    enum NetworkControlError: Error { case networkSwitchInProgress }

    struct Backend {
        var hostLinkPort: UInt16?
    }

    var hypervisorBackend = Backend()
    let configURL: URL
    let isDFU = false
    var isPaused = false
    let isSwitchingNetworkMode = false
    var currentNetworkConfig: Manifest.NetworkConfig
    var networkMode: Manifest.NetworkConfig.NetworkMode { currentNetworkConfig.mode }
    var networkPlan: VPhoneNetworkPlan?
    var tunnelNetwork: VPhoneUserspaceNetwork?
    var backendChanges = 0
    var duringSwitch: (() throws -> Void)?

    init(_ url: URL, mode: Manifest.NetworkConfig.NetworkMode) throws {
        configURL = url
        currentNetworkConfig = .init(mode: mode, macAddress: "02:aa:bb:0c:dd:ee")
        networkPlan = try VPhoneNetworking.plan(currentNetworkConfig)
        try Manifest.newVM().updating(networkConfig: currentNetworkConfig).write(to: url)
    }

    func applyNetworkConfiguration(_ config: Manifest.NetworkConfig) async throws -> VPhoneNetworkPlan {
        let plan = try VPhoneNetworking.plan(config)
        backendChanges += 1
        currentNetworkConfig = config
        networkPlan = plan
        let interveningEdit = duringSwitch
        duringSwitch = nil
        try interveningEdit?()
        return plan
    }
}

@MainActor
final class VPhoneGuestControl {
    var guestIPv4Setting: VPhoneGuestIPv4Setting?
    var guestLocalHostName: String?
    var guestStaticNames: (() -> [VPhoneNetworking.StaticName])?
    var onGuestIPAddressChange: ((String?) -> Void)?
    var isConnected = false
    var isGuestPaused = false
    let guestCapabilities = ["network_ipv4", "network_hostname", "network_static_names"]

    var delivered: [String] = []
    var afterIPv4: (() -> Void)?

    func applyGuestIPv4(_ setting: VPhoneGuestIPv4Setting) async {
        guard !isGuestPaused else { return }
        delivered.append("ipv4")
        afterIPv4?()
    }

    func applyGuestLocalHostName(_ name: String?) async {
        if !isGuestPaused { delivered.append("hostname") }
    }

    func applyGuestStaticNames(_ names: [VPhoneNetworking.StaticName]) async {
        if !isGuestPaused { delivered.append("static_names") }
    }
}

@MainActor
final class VPhoneVirtualMachineAppDelegate {
    var vm: VPhoneVirtualMachine?
    var control: VPhoneGuestControl? = VPhoneGuestControl()
    var isRestartingVirtualMachine = false
    var portForwarder: VPhonePortForwarder?
    var networkPolicyTask: Task<Void, Never>?
    var hasPendingNetworkPolicy = false
    var menuController: VPhoneVirtualMachineAppDelegate?
    var windowController: VPhoneVirtualMachineAppDelegate?
    func updateNetworkMenu() {}
    func refreshSubtitle() {}
}

@main
@MainActor
struct NetworkModeTests {
    static func check(_ condition: Bool, _ message: String) {
        guard condition else {
            print("FAILED: \(message)")
            exit(1)
        }
        print("ok: \(message)")
    }

    static func main() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("config.plist")
        try await sameMode(url)
        try await hostLinkOnSwitch(url)
        try await concurrentEdit(url)
        try await busyManifest(url)
        try await pauseDuringPolicy(url)
    }

    static func hostLinkOnSwitch(_ url: URL) async throws {
        let app = VPhoneVirtualMachineAppDelegate()
        let vm = try VPhoneVirtualMachine(url, mode: .off)
        app.vm = vm
        let config = vm.currentNetworkConfig.with(hostLinkPort: 3241)
        try Manifest.load(from: url).updating(networkConfig: config).write(to: url)
        _ = try await app.switchNetworkMode(to: .nat)
        check(VPhoneHostLinkClient.shared.ports.isEmpty, "no client starts without a bound port")
        _ = try await app.switchNetworkMode(to: .off)
        vm.duringSwitch = { vm.hypervisorBackend.hostLinkPort = 3241 }
        _ = try await app.switchNetworkMode(to: .tunnel)
        let saved = try Manifest.load(from: url).networkConfig
        check(saved.hostLinkPort == 3241 && saved.mode == .tunnel, "mode changes keep the host link configuration")
        check(VPhoneHostLinkClient.shared.ports == [3241], "switching from none starts the client on the bound port")
    }

    static func sameMode(_ url: URL) async throws {
        let app = VPhoneVirtualMachineAppDelegate()
        let vm = try VPhoneVirtualMachine(url, mode: .off)
        app.vm = vm
        // vm config has scheduled a different mode for the next launch.
        let edit = VPhoneNetworkEdit(mode: .tunnel, localHostName: "phone", intercept: "socks5://127.0.0.1:1080")
        let pending = try VPhoneNetworking.merge(into: vm.currentNetworkConfig, edit: edit)
        try Manifest.load(from: url).updating(networkConfig: pending).write(to: url)
        let result = try await app.switchNetworkMode(to: .off)
        let saved = try Manifest.load(from: url).networkConfig
        check(saved.mode == .off && vm.networkMode == .off, "the current mode is also saved for the next launch")
        check(result.proxyingDisabled && saved.intercept == nil, "leaving saved tunnel mode reports proxy removal")
        check(saved.localHostName == "phone" && vm.backendChanges == 0, "other edits survive without bouncing the NIC")
        let repeated = try await app.switchNetworkMode(to: .off)
        check(!repeated.proxyingDisabled && vm.backendChanges == 0, "repeating a saved mode is a no-op")
    }

    static func concurrentEdit(_ url: URL) async throws {
        let app = VPhoneVirtualMachineAppDelegate()
        let vm = try VPhoneVirtualMachine(url, mode: .off)
        app.vm = vm
        let folder = url.deletingLastPathComponent()
        let library = VPhoneLibrary(root: folder.deletingLastPathComponent())
        let forward = try VPhoneNetworking.parsePortForward("29972:8080")
        vm.duringSwitch = {
            _ = try VPhoneBundleOperations.updateConfig(
                bundleNamed: folder.lastPathComponent, in: library, cpuCount: nil, memoryMB: nil,
                networkEdit: VPhoneNetworkEdit(addForwards: [forward]),
            )
        }
        do {
            _ = try await app.switchNetworkMode(to: .nat)
            check(false, "a conflicting network edit should abort the switch")
        } catch is VPhoneNetworkSwitchError {}
        let saved = try Manifest.load(from: url).networkConfig
        check(saved.mode == .off && saved.portForwards == [forward], "a forward saved during the switch survives")
        check(vm.networkMode == .off && vm.backendChanges == 2, "the previous backend is restored on conflict")

        try Manifest.load(from: url).updating(networkConfig: vm.currentNetworkConfig).write(to: url)
        vm.duringSwitch = { try Manifest.load(from: url).updating(cpuCount: 4).write(to: url) }
        _ = try await app.switchNetworkMode(to: .tunnel)
        let latest = try Manifest.load(from: url)
        check(latest.cpuCount == 4 && latest.networkConfig.mode == .tunnel, "unrelated edits survive a successful switch")
    }

    static func busyManifest(_ url: URL) async throws {
        let app = VPhoneVirtualMachineAppDelegate()
        let vm = try VPhoneVirtualMachine(url, mode: .off)
        app.vm = vm
        let folder = url.deletingLastPathComponent()
        let library = VPhoneLibrary(root: folder.deletingLastPathComponent())
        let writer = try FileHandle(forReadingFrom: url)
        defer { try? writer.close() }
        check(flock(writer.fileDescriptor, LOCK_EX | LOCK_NB) == 0, "another writer is saving config.plist")
        do {
            _ = try await app.switchNetworkMode(to: .nat)
            check(false, "a mode switch must not race a manifest writer")
        } catch let error as POSIXError where error.code == .EAGAIN {}
        do {
            _ = try VPhoneBundleOperations.updateConfig(
                bundleNamed: folder.lastPathComponent, in: library, cpuCount: nil, memoryMB: nil, networkMode: .tunnel,
            )
            check(false, "vm config must honor the same lock")
        } catch let error as POSIXError where error.code == .EAGAIN {}
        let saved = try Manifest.load(from: url)
        check(saved.networkConfig.mode == .off && vm.networkMode == .off, "a busy manifest leaves both modes unchanged")
    }

    static func pauseDuringPolicy(_ url: URL) async throws {
        let app = VPhoneVirtualMachineAppDelegate()
        let vm = try VPhoneVirtualMachine(url, mode: .off)
        let guest = VPhoneGuestControl()
        app.vm = vm
        app.control = guest
        guest.isConnected = true
        func pause(_ value: Bool) {
            vm.isPaused = value
            guest.isGuestPaused = value
            app.networkPauseDidChange(vm)
        }
        guest.afterIPv4 = { pause(true) }
        _ = try await app.switchNetworkMode(to: .nat)
        await app.networkPolicyTask?.value
        check(guest.delivered == ["ipv4"], "a pause interrupts the guest policy after IPv4")
        guest.afterIPv4 = nil
        pause(false)
        await app.networkPolicyTask?.value
        let complete = ["ipv4", "hostname", "static_names"]
        check(guest.delivered == ["ipv4"] + complete, "resume reapplies the full interrupted policy")

        guest.delivered.removeAll()
        pause(true)
        pause(false)
        await app.networkPolicyTask?.value
        check(guest.delivered.isEmpty, "completed policies are not replayed on ordinary resume")
        pause(true)
        _ = try await app.switchNetworkMode(to: .tunnel)
        _ = try await app.switchNetworkMode(to: .off)
        check(guest.delivered.isEmpty, "switching while paused sends no policy")
        pause(false)
        await app.networkPolicyTask?.value
        check(guest.delivered == complete, "multiple paused switches send only one policy on resume")
    }
}
