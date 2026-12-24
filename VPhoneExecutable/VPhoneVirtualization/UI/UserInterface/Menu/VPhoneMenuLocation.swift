import AppKit

private struct LocationPreset {
    let title: String
    let latitude: Double
    let longitude: Double
    let altitude: Double
}

private let locationPresets: [LocationPreset] = [
    LocationPreset(
        title: "Apple Park (Cupertino)",
        latitude: 37.334606,
        longitude: -122.009102,
        altitude: 14,
    ),
    LocationPreset(
        title: "SF Ferry Building",
        latitude: 37.795490,
        longitude: -122.393738,
        altitude: 5,
    ),
    LocationPreset(
        title: "Times Square (NYC)",
        latitude: 40.758000,
        longitude: -73.985500,
        altitude: 12,
    ),
    LocationPreset(
        title: "Shibuya Crossing (Tokyo)",
        latitude: 35.659500,
        longitude: 139.700500,
        altitude: 38,
    ),
]

private let locationReplayName = "Apple Park Loop"
private let locationReplayPoints: [VPhoneLocationProvider.ReplayPoint] = [
    .init(latitude: 37.334606, longitude: -122.009102, altitude: 14, speed: 6.5, course: 240),
    .init(latitude: 37.333660, longitude: -122.011700, altitude: 14, speed: 7.0, course: 255),
    .init(latitude: 37.332500, longitude: -122.014200, altitude: 14, speed: 7.2, course: 300),
    .init(latitude: 37.333300, longitude: -122.016000, altitude: 14, speed: 6.6, course: 20),
    .init(latitude: 37.335100, longitude: -122.016300, altitude: 14, speed: 6.4, course: 55),
    .init(latitude: 37.337000, longitude: -122.014100, altitude: 14, speed: 6.8, course: 95),
    .init(latitude: 37.337600, longitude: -122.011200, altitude: 14, speed: 6.9, course: 130),
    .init(latitude: 37.336500, longitude: -122.008900, altitude: 14, speed: 6.3, course: 175),
]

// MARK: - Location Menu

extension VPhoneMenuController {
    func buildLocationSubmenu() -> NSMenuItem {
        let toggle = makeItem("Sync with Host", action: #selector(toggleLocationSync), symbol: "arrow.triangle.2.circlepath")
        toggle.state = control.syncsHostLocation ? .on : .off
        toggle.isEnabled = false
        locationMenuItem = toggle

        let presets = makeSubmenu("Preset", symbol: "mappin.and.ellipse", [
            locationPresets.enumerated().map { index, preset in
                let item = makeItem(preset.title, action: #selector(setLocationPreset(_:)))
                item.tag = index
                return item
            },
        ])
        presets.isEnabled = false
        locationPresetMenuItem = presets

        let custom = makeItem("Custom…", action: #selector(showCustomLocation), symbol: "mappin")
        custom.isEnabled = false
        locationCustomMenuItem = custom

        let replay = makeItem("Start Route Replay", action: #selector(toggleLocationReplay), symbol: "play")
        replay.isEnabled = false
        locationReplayItem = replay

        return makeSubmenu("Location", symbol: "location", [[toggle], [presets, custom], [replay]])
    }

    /// Enable or disable the location toggle based on guest capability.
    /// Preserves the user's checkmark state across connect/disconnect cycles.
    func updateLocationCapability(available: Bool) {
        locationMenuItem?.isEnabled = available
        locationPresetMenuItem?.isEnabled = available
        locationCustomMenuItem?.isEnabled = available
        if !available { locationWindowController?.close() }
        refreshLocationReplayState(available: available)
    }

    /// Saved to this machine's config.plist, so the next start syncs, or does
    /// not, the same way. A preset or a replay pauses sync for this run only.
    @objc func toggleLocationSync() {
        guard let item = locationMenuItem, item.isEnabled else { return }
        let enabled = item.state != .on
        selectLocationSource { [self] provider in
            if enabled {
                guard provider.startForwarding() else {
                    throw NSError(domain: "VPhoneLocationProvider", code: 1,
                        userInfo: [NSLocalizedDescriptionKey: "Host location forwarding could not start."])
                }
            }
            do {
                try onHostLocationSyncChange?(enabled)
            } catch {
                provider.stopForwarding()
                throw error
            }
            control.syncsHostLocation = enabled
            item.state = enabled ? .on : .off
            print("[location] sync toggled \(enabled ? "on" : "off") by user")
        }
    }

    @objc func setLocationPreset(_ sender: NSMenuItem) {
        guard locationMenuItem?.isEnabled == true else { return }
        guard sender.tag >= 0, sender.tag < locationPresets.count else { return }
        let preset = locationPresets[sender.tag]
        selectLocationSource { [self] provider in
            try await provider.sendPreset(
                name: preset.title, latitude: preset.latitude,
                longitude: preset.longitude, altitude: preset.altitude)
            disableHostSyncForManualLocation()
        }
    }

    @objc func showCustomLocation() {
        guard locationCustomMenuItem?.isEnabled == true else { return }
        if locationWindowController == nil {
            locationWindowController = VPhoneLocationWindowController { [weak self] latitude, longitude in
                guard let self, locationCustomMenuItem?.isEnabled == true else { return }
                selectLocationSource { [self] provider in
                    try await provider.sendPreset(name: "Custom Location", latitude: latitude, longitude: longitude)
                    disableHostSyncForManualLocation()
                }
            }
        }
        locationWindowController?.showWindow(nil)
        locationWindowController?.window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    @objc func toggleLocationReplay() {
        guard locationMenuItem?.isEnabled == true, let locationProvider else { return }
        let stop = locationProvider.isReplaying
        selectLocationSource { [self] provider in
            if stop { return } // performGUISelection already stopped and cleared the old source.
            guard provider.startReplay(name: locationReplayName, points: locationReplayPoints,
                                       intervalSeconds: 1.5, loop: true) else {
                throw NSError(domain: "VPhoneLocationProvider", code: 2,
                    userInfo: [NSLocalizedDescriptionKey: "Location replay could not start."])
            }
            disableHostSyncForManualLocation()
        }
    }

    private func selectLocationSource(
        _ selection: @escaping @MainActor (VPhoneLocationProvider) async throws -> Void
    ) {
        guard let provider = locationProvider else { return }
        locationMenuItem?.isEnabled = false
        locationCustomMenuItem?.isEnabled = false
        locationPresetMenuItem?.isEnabled = false
        locationReplayItem?.isEnabled = false
        Task { @MainActor [self] in
            defer {
                updateLocationCapability(available: control.isConnected && control.guestCapabilities.contains("location"))
            }
            do {
                try await provider.performGUISelection { try await selection(provider) }
            } catch {
                VPhoneAlert.present(title: "Unable to Change Location Source",
                    message: error.localizedDescription, style: .warning)
            }
        }
    }

    private func disableHostSyncForManualLocation() {
        guard let hostSyncItem = locationMenuItem else { return }
        if hostSyncItem.state == .on {
            locationProvider?.stopForwarding()
            control.syncsHostLocation = false
            hostSyncItem.state = .off
            print("[location] host sync disabled for manual simulation")
        }
    }

    private func refreshLocationReplayState(available: Bool) {
        let replaying = locationProvider?.isReplaying ?? false
        locationReplayItem?.title = VPhoneLocalization.text(replaying ? "Stop Route Replay" : "Start Route Replay")
        locationReplayItem?.image = menuSymbol(replaying ? "stop" : "play")
        locationReplayItem?.isEnabled = available
    }
}
