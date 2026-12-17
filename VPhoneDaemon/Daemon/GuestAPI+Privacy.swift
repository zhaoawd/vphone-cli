import Foundation
import VphonedNative

// MARK: - Privacy / TCC Authorization

extension GuestAPI {
    static func executePrivacy(_ m: PrivacyMethod, _ params: [String: Any]) throws -> [String: Any] {
        switch m {
        case .privacyGrant:
            let bundleID = try string(params, "bundle_id")
            let service = try string(params, "service")
            let status = optionalString(params, "status") ?? "allow"
            return try privacyResult(vp_tcc_grant(bundleID, service, status) as? [String: Any])
        case .privacyReset:
            let bundleID = try string(params, "bundle_id")
            let service = optionalString(params, "service")
            return try privacyResult(vp_tcc_reset(bundleID, service) as? [String: Any])
        case .privacyList:
            let bundleID = optionalString(params, "bundle_id")
            let service = optionalString(params, "service")
            return try privacyResult(vp_tcc_list(bundleID, service) as? [String: Any])
        }
    }

    private static func privacyResult(_ native: [String: Any]?) throws -> [String: Any] {
        guard let native else { throw GuestAPIError.operationFailed("Native privacy call returned nothing") }
        guard let code = native["error"] as? String else { return native }
        let message = native["message"] as? String ?? code
        switch code {
        case "invalid_request": throw GuestAPIError.invalidRequest(message)
        case "unavailable": throw GuestAPIError.unavailable(message)
        case "not_found": throw GuestAPIError.notFound(message)
        default: throw GuestAPIError.operationFailed(message)
        }
    }
}
