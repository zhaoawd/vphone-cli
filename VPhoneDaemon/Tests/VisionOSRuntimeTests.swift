import Foundation
import MachO

@main
struct VisionOSRuntimeTests {
    static func main() {
        for name in ["xrOS", "visionOS"] {
            precondition(GuestRuntimePlatform.isVisionOS(productName: name))
        }
        precondition(GuestRuntimePlatform.isVisionOS(productName: "iPhone OS", machine: "RealityDevice14,1"))
        precondition(!GuestRuntimePlatform.isVisionOS(productName: "iPhone OS", machine: "iPad16,1"))
        for name: String? in [nil, "iPhone OS", "iOS", "tvOS", "darwinOS", "visionOS Simulator"] {
            precondition(!GuestRuntimePlatform.isVisionOS(productName: name))
        }
        precondition(GuestRuntimePlatform.isIOS(productName: "iPhone OS"))
        precondition(GuestRuntimePlatform.isIOS(productName: "iPhone OS", isVisionOS: false))
        precondition(!GuestRuntimePlatform.isIOS(productName: "iPhone OS", isVisionOS: true))
        for name: String? in [nil, "", "Apple TVOS", "Watch OS", "AudioOS", "xrOS", "visionOS", "macOS"] {
            precondition(!GuestRuntimePlatform.isIOS(productName: name))
        }
        precondition(GuestRuntimePlatform.supportsAutoPhone(executablePlatform: UInt32(PLATFORM_IOS), isVisionOS: false))
        precondition(!GuestRuntimePlatform.supportsAutoPhone(executablePlatform: UInt32(PLATFORM_IOS), isVisionOS: true))
        for platform: UInt32? in [UInt32(PLATFORM_WATCHOS), UInt32(PLATFORM_TVOS), nil] {
            precondition(!GuestRuntimePlatform.supportsAutoPhone(executablePlatform: platform, isVisionOS: false))
        }
        let capabilities = Set(GuestRuntimePlatform.visionOSCapabilities)
        precondition(capabilities.isSuperset(of: ["apps", "url", "ipa_install", "bootstrap_install", "bootstrap_uninstall", "bootstrap_rootless_only"]))
        precondition(capabilities.isDisjoint(with: ["camera", "touch", "keychain", "location", "screen_unlock", "environment_update"]))
        print("visionOS runtime classification and AutoPhone platform checks passed")
    }
}
