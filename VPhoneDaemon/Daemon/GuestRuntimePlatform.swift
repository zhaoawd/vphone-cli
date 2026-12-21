import Foundation
import Darwin
import MachO

/// visionOS runs the iOS agent through its iPad compatibility environment.
/// Compile-time os(iOS) alone must not select iPhone startup policy there.
enum GuestRuntimePlatform {
    /// SystemVersion.plist's `ProductName`: "iPhone OS", "Apple TVOS", "xrOS", …
    /// Read without UIKit, so any thread may ask.
    static let productName: String =
        NSDictionary(contentsOfFile: "/System/Library/CoreServices/SystemVersion.plist")?["ProductName"] as? String ?? ""

    static let isVisionOS: Bool = {
        var size = 0
        var machine = ""
        if sysctlbyname("hw.machine", nil, &size, nil, 0) == 0, size > 0 {
            var bytes = [CChar](repeating: 0, count: size)
            if sysctlbyname("hw.machine", &bytes, &size, nil, 0) == 0 {
                machine = String(cString: bytes)
            }
        }
        return isVisionOS(productName: productName, machine: machine)
    }()

    static func isVisionOS(productName: String?, machine: String = "") -> Bool {
        productName == "xrOS" || productName == "visionOS" || machine.hasPrefix("RealityDevice")
    }

    /// True only on native iOS / iPadOS guests (not tvOS, HomePod, watchOS,
    /// or visionOS's iPad compatibility environment).
    static let isIOS: Bool = {
        #if !os(tvOS) && !os(watchOS)
        isIOS(productName: productName, isVisionOS: isVisionOS)
        #else
        false
        #endif
    }()

    static func isIOS(productName: String?, isVisionOS: Bool = false) -> Bool {
        !isVisionOS && productName == "iPhone OS"
    }

    // The watchOS daemon is the iOS build with a watchOS LC_BUILD_VERSION.
    static func supportsAutoPhone(executablePlatform: UInt32?, isVisionOS: Bool) -> Bool {
        executablePlatform == UInt32(PLATFORM_IOS) && !isVisionOS
    }

    static let autoPhoneCapabilities: [String] = {
        #if os(iOS)
            guard supportsAutoPhone(executablePlatform: GuestBootstrapPlatform.mainExecutablePlatform(), isVisionOS: isVisionOS)
            else { return [] }
            return ["autophone_shell_operations_v1", GuestInstallPreflight.capability]
        #else
            return []
        #endif
    }()
    static let visionOSCapabilities = [
        "hid", "apps", "url", "ipa_install", "bootstrap_install", "bootstrap_packages",
        "bootstrap_uninstall", "bootstrap_rootless_only", "files", "port_forward", "device_info", "processes", "services",
    ]
}
