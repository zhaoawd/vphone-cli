import Foundation
import IcliKit
import VphonedNative

extension GuestAPI {
    /// `executeInterface` holds `interfaceLock` around this: AX enable/restore is process-wide.
    /// Only an explicit observation needs a second foreground check.
    static func executeElement(_ m: InterfaceMethod, _ params: [String: Any]) throws -> [String: Any] {
        let operation: GuestElementRequest.Operation = switch m {
        case .uiElementActivate: .activate
        case .uiElementFocus: .focus
        case .uiElementSetValue: .setValue
        default: .attributes
        }
        let request = try GuestElementRequest.build(operation, params)
        let observe = request.operation["observation"] as? Bool == true
        let start = observe ? ProcessInfo.processInfo.systemUptime : 0
        let before = try verifiedForeground()
        if observe && !before.verified {
            throw GuestAPIError.unavailable("Cannot verify the foreground application for observation")
        }
        let native = vp_ax_element(Int32(before.pid), request.selector, request.operation)
        var result = try GuestElementRequest.result(native as? [String: Any])
        guard observe else { return result }

        let after = try verifiedForeground()
        guard after.verified, before == after, result["pid"] as? Int == before.pid else {
            throw GuestAPIError.unavailable("Foreground application changed or could not be verified during observation")
        }
        guard var evidence = result["observation"] as? [String: Any] else {
            throw GuestAPIError.unavailable("Native AX value observation unavailable")
        }
        evidence["foreground_before"] = before.json
        evidence["foreground_after"] = after.json
        evidence["clock"] = "guest_system_uptime"
        evidence["started_at_ms"] = Int(start * 1000)
        evidence["finished_at_ms"] = Int(ProcessInfo.processInfo.systemUptime * 1000)
        // Assistive focus and the AX value do not establish the editor's state.
        evidence["keyboard_focus"] = "unknown"
        evidence["text_empty"] = "unknown"
        evidence["placeholder"] = "unknown"
        evidence["selection_utf16"] = "unknown"
        evidence["input_state_reason"] = "device_validation_pending"
        result["observation"] = evidence
        return result
    }
}
