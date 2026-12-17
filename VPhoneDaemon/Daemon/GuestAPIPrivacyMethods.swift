import Foundation

enum PrivacyMethod: String, GuestMethod {
    case privacyGrant = "privacy.grant"
    case privacyReset = "privacy.reset"
    case privacyList = "privacy.list"

    var spec: MethodSpec {
        switch self {
        case .privacyGrant:
            MethodSpec(
                .required("bundle_id", .string, "Target application bundle identifier"),
                .required("service", .string, "Privacy alias (camera, microphone, photos, location, ...) or kTCCService* name"),
                .optional("status", .string, "Authorization state to set: allow, deny, or limited",
                          values: ["allow", "deny", "limited"], default: "allow"),
                summary: "Grant, deny, or set limited TCC or CoreLocation privacy authorization for an app.",
                result: [
                    .required("backend", .string),
                    .required("bundle_id", .string),
                    .required("service", .string),
                    .required("status", .string),
                    .required("tcc_service", .string),
                ],
            )
        case .privacyReset:
            MethodSpec(
                .required("bundle_id", .string, "Target application bundle identifier"),
                .optional("service", .string, "Privacy alias or kTCCService* name; resets all TCC entries for bundle_id when omitted"),
                summary: "Reset one or all TCC or CoreLocation privacy authorizations for an app.",
                result: [
                    .required("backend", .string),
                    .required("bundle_id", .string),
                    .required("removed", .integer),
                    .optional("service", .string),
                    .optional("tcc_service", .string),
                ],
            )
        case .privacyList:
            MethodSpec(
                .optional("bundle_id", .string, "Filter entries to one application bundle identifier"),
                .optional("service", .string, "Filter entries to one privacy alias or kTCCService* name"),
                summary: "List TCC privacy database authorizations, optionally filtered by bundle identifier or service.",
                result: [
                    .required("count", .integer),
                    .required("database", .string),
                    .required("entries", .array),
                ],
            )
        }
    }
}
