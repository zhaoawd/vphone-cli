import Foundation
import VPhonePatchKit

extension FirmwarePatchSetCatalog {
    /// Selection migration only. Receipts keep the retired directory identifier
    /// until installation has checked and transferred each file's backup.
    public static func migratedOverrides(
        blocked: Set<String>, allowed: Set<String>,
    ) -> (blocked: Set<String>, allowed: Set<String>) {
        let legacy = FirmwareGuestSystemPatchSet.arm64eX1AccessibilityBundles
        let replacements = Set(FirmwareGuestSystemPatchSet.arm64eX1AccessibilityImages.map(\.identifier))
            .union([FirmwareGuestSystemPatchSet.arm64eX1AccessibilityRemaining])
        func expand(_ current: Set<String>) -> Set<String> {
            return current.contains(legacy) ? current.subtracting([legacy]).union(replacements) : current
        }
        let currentBlocked = Set(currentExcludedIdentifiers(Array(blocked)))
        let currentAllowed = Set(currentIdentifiers(Array(allowed)))
        // Explicit individual choices override a legacy group. An explicit
        // block still wins when both lists name the same current identifier.
        let explicitAllowed = currentAllowed.intersection(replacements).subtracting(currentBlocked)
        return (
            blocked: expand(currentBlocked).subtracting(explicitAllowed),
            allowed: expand(currentAllowed).subtracting(currentBlocked.intersection(replacements)),
        )
    }

    public static func currentSelection(
        _ selection: VPhonePatchSelection,
        blocked: Set<String> = [], allowed: Set<String> = [],
    ) -> VPhonePatchSelection {
        let migrated: VPhonePatchSelection
        switch selection {
        case .all: migrated = .all
        case let .allow(ids): migrated = .allow(migratedOverrides(blocked: [], allowed: ids).allowed)
        case let .block(ids): migrated = .block(migratedOverrides(blocked: ids, allowed: []).blocked)
        @unknown default: return selection
        }
        let overrides = migratedOverrides(blocked: blocked, allowed: allowed)
        return migrated.allowing(overrides.allowed).blocking(overrides.blocked)
    }

    public static func resolve(
        preset: VPhonePatchPreset, patchSets: [VPhonePatchSetManifest],
        iOSBase: VPhoneVersion?, cloudOS: VPhoneVersion?,
        blocked: Set<String> = [], allowed: Set<String> = [],
        patchKitVersion: VPhoneVersion = .currentPatchKit,
        presets: [VPhonePatchPreset] = Self.builtInPresets,
    ) throws -> VPhonePatchPlan {
        var current = preset
        current.selection = currentSelection(preset.selection)
        let overrides = migratedOverrides(blocked: blocked, allowed: allowed)
        return try VPhonePatchPlan.resolve(
            preset: current, patchSets: patchSets, iOSBase: iOSBase, cloudOS: cloudOS,
            blocked: overrides.blocked, allowed: overrides.allowed,
            patchKitVersion: patchKitVersion, presets: presets,
        )
    }
}
