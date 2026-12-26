import Foundation
import VPhoneCoreKit

/// A network mode switch the machine cannot make, with the reason the menu
/// shows.
struct VPhoneNetworkSwitchError: LocalizedError, CustomStringConvertible {
    let errorDescription: String?

    init(_ message: String) {
        errorDescription = message
    }

    var description: String {
        errorDescription ?? "Unable to change network mode."
    }
}

/// Outcome of a runtime network mode switch.
struct VPhoneNetworkSwitchResult: Sendable {
    /// True when leaving tunnel mode cleared saved SOCKS5 interception fields.
    let proxyingDisabled: Bool
}

// MARK: - Network

@MainActor
extension VPhoneVirtualMachineAppDelegate {
    /// Hold the guest to its configured address and open its forwarded ports.
    func startNetworkServices(vm: VPhoneVirtualMachine, control: VPhoneGuestControl) {
        guard let plan = vm.networkPlan else { return }
        applyNetworkPlan(plan, to: control, network: vm.tunnelNetwork, applyToGuest: false)
    }

    /// Point vphoned's network policy and the host's forwarded ports at
    /// `plan`. `applyToGuest` hands a new policy to a connected guest at once,
    /// which is what a mode switch needs; at startup vphoned picks it up when
    /// it connects.
    func applyNetworkPlan(
        _ plan: VPhoneNetworkPlan,
        to control: VPhoneGuestControl,
        network: VPhoneUserspaceNetwork?,
        applyToGuest: Bool,
    ) {
        // Switching from none can give the switch its first host link port.
        if applyToGuest, let port = vm?.hypervisorBackend.hostLinkPort {
            VPhoneHostLinkClient.shared.start(port: port)
        }
        control.guestIPv4Setting = applyToGuest ? (plan.guestIPv4 ?? .dhcp) : plan.guestIPv4
        control.guestLocalHostName = plan.localHostName
        let staticNames = {
            VPhoneNetworking.macStaticNames(plan: plan, macName: VPhoneNetworking.macLocalHostName())
        }
        control.guestStaticNames = staticNames
        portForwarder?.stop()
        portForwarder = nil
        networkPolicyTask?.cancel()
        networkPolicyTask = nil
        hasPendingNetworkPolicy = false
        control.onGuestIPAddressChange = nil
        if applyToGuest, control.isConnected {
            if control.isGuestPaused {
                hasPendingNetworkPolicy = true
            } else {
                applyGuestNetworkPolicy(plan, to: control)
            }
        }
        guard !plan.portForwards.isEmpty else { return }

        let destination: VPhonePortForwarder.Destination = if let network {
            .tunnel(network)
        } else {
            .direct(plan.forwardingAddress)
        }
        let forwarder = VPhonePortForwarder(forwards: plan.portForwards, destination: destination)
        for failure in forwarder.start() {
            print("[network] port forward not opened: \(failure)")
        }
        print("[network] forwarding \(plan.portForwards.map(\.description).joined(separator: ", "))")
        // A DHCP guest's address is learned from vphoned, and can change. A
        // dropped connection to vphoned says nothing about the guest's address,
        // so the last one known is kept.
        if case .direct(nil) = destination {
            control.onGuestIPAddressChange = { [weak forwarder] ip in
                guard let address = ip.flatMap(VPhoneIPv4Address.init(dotted:)) else { return }
                forwarder?.updateGuestAddress(address)
            }
        }
        portForwarder = forwarder
    }

    func networkPauseDidChange(_ vm: VPhoneVirtualMachine) {
        if vm.isPaused {
            // A pause can interrupt any of the three RPCs. On resume, use
            // the latest plan, even if the old request has not returned yet.
            guard let task = networkPolicyTask else { return }
            task.cancel()
            networkPolicyTask = nil
            hasPendingNetworkPolicy = true
        } else if hasPendingNetworkPolicy, let control, let plan = vm.networkPlan {
            hasPendingNetworkPolicy = false
            applyGuestNetworkPolicy(plan, to: control)
        }
    }

    func applyGuestNetworkPolicy(_ plan: VPhoneNetworkPlan, to control: VPhoneGuestControl) {
        guard control.isConnected, !control.isGuestPaused else { return }
        let caps = control.guestCapabilities
        let names = VPhoneNetworking.macStaticNames(plan: plan, macName: VPhoneNetworking.macLocalHostName())
        // With no network the guest goes back to DHCP, which drops an
        // address vphoned held it to while it had one.
        networkPolicyTask = Task { @MainActor [weak self] in
            guard !Task.isCancelled else { return }
            if caps.contains("network_ipv4") {
                await control.applyGuestIPv4(plan.guestIPv4 ?? .dhcp)
            }
            guard !Task.isCancelled else { return }
            if caps.contains("network_hostname") {
                await control.applyGuestLocalHostName(plan.localHostName)
            }
            guard !Task.isCancelled else { return }
            if caps.contains("network_static_names") {
                await control.applyGuestStaticNames(names)
            }
            // A cancelled task may already have a replacement.
            if !Task.isCancelled { self?.networkPolicyTask = nil }
        }
    }

    /// Whether switching to `mode` would clear saved SOCKS5 interception
    /// settings from this machine's manifest.
    func willClearInterception(switchingTo mode: VPhoneVirtualMachineManifest.NetworkConfig.NetworkMode) -> Bool {
        guard mode != .tunnel, let vm else { return false }
        let config = (try? VPhoneVirtualMachineManifest.load(from: vm.configURL).networkConfig) ?? vm.currentNetworkConfig
        return config.intercept != nil || config.blockQUIC || config.udp || config.interceptDNS != nil
    }

    /// Switch the running guest's network from the Features → Network menu or
    /// `vphone.sock`.
    func switchNetworkMode(
        to mode: VPhoneVirtualMachineManifest.NetworkConfig.NetworkMode,
    ) async throws -> VPhoneNetworkSwitchResult {
        guard !isRestartingVirtualMachine, let vm else {
            throw VPhoneNetworkSwitchError("The VM is not running.")
        }
        guard !vm.isDFU else {
            throw VPhoneNetworkSwitchError("The network cannot be switched while the VM restores firmware in DFU mode.")
        }
        guard let control else {
            throw VPhoneNetworkSwitchError("The VM is not running.")
        }
        guard !vm.isSwitchingNetworkMode else {
            throw VPhoneVirtualMachine.NetworkControlError.networkSwitchInProgress
        }
        let manifest = try VPhoneVirtualMachineManifest.load(from: vm.configURL)
        // vm config may have changed only the next launch. Save the choice
        // without dropping live connections if the NIC already uses this mode.
        let switchBackend = vm.networkMode != mode
        guard switchBackend || manifest.networkConfig.mode != mode else {
            return VPhoneNetworkSwitchResult(proxyingDisabled: false)
        }
        let runningConfig = vm.currentNetworkConfig
        let edit = VPhoneNetworkEdit(mode: mode)
        let interceptResolution = try VPhoneNetworking.resolveInterceptEdit(
            current: manifest.networkConfig,
            edit: edit,
            newMode: mode,
        )
        let config = try VPhoneNetworking.merge(into: manifest.networkConfig, edit: edit)
        let plan = switchBackend ? try await vm.applyNetworkConfiguration(config) : nil
        guard !isRestartingVirtualMachine, self.vm === vm else {
            throw VPhoneNetworkSwitchError("The VM is not running.")
        }
        do {
            try VPhoneVirtualMachineManifest.edit(at: vm.configURL) { latest in
                // Preserve unrelated edits. If the backend's inputs changed
                // while it was starting, keep the other edit and roll back.
                guard latest.networkConfig == manifest.networkConfig || latest.networkConfig == config else {
                    throw VPhoneNetworkSwitchError("Network settings changed during the switch. Try again.")
                }
                return latest.updating(networkConfig: config)
            }
            try? VPhoneHostFilePermissions.makeAccessible(at: vm.configURL)
        } catch {
            guard switchBackend else { throw error }
            // Keep what the VM runs and what the next launch reads in step.
            do {
                let restoredPlan = try await vm.applyNetworkConfiguration(runningConfig)
                applyNetworkPlan(restoredPlan, to: control, network: vm.tunnelNetwork, applyToGuest: true)
            } catch {
                print("[network] could not put the previous network back: \(error)")
                // The VM still runs `plan` with `vm.tunnelNetwork`; rebuild
                // forwarders against the live network rather than the stopped one.
                if let livePlan = vm.networkPlan {
                    applyNetworkPlan(livePlan, to: control, network: vm.tunnelNetwork, applyToGuest: true)
                }
            }
            menuController?.updateNetworkMenu()
            windowController?.refreshSubtitle()
            throw error
        }
        if let plan {
            applyNetworkPlan(plan, to: control, network: vm.tunnelNetwork, applyToGuest: true)
        }
        menuController?.updateNetworkMenu()
        windowController?.refreshSubtitle()
        if interceptResolution.proxyingDisabled {
            print("[network] proxying disabled (requires tunnel mode)")
        }
        print("[network] mode is now \(mode.rawValue)")
        return VPhoneNetworkSwitchResult(proxyingDisabled: interceptResolution.proxyingDisabled)
    }
}
