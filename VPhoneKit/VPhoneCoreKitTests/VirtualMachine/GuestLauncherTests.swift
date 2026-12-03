import Foundation
import Testing
@testable import VPhoneCoreKit

struct GuestLauncherTests {
    private let binary = URL(fileURLWithPath: "/usr/bin/true")

    private func status(for expression: String) throws -> VPhoneGuestLaunchError.SavedRequirementStatus {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let data = try PropertyListSerialization.data(
            fromPropertyList: ["Entitlements": expression], format: .xml, options: 0
        )
        try data.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        return VPhoneGuestLaunchPlanner.savedRequirementStatus(for: binary, preferencesURL: url)
    }

    @Test func missingPreferences() {
        let missing = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        #expect(VPhoneGuestLaunchPlanner.savedRequirementStatus(for: binary, preferencesURL: missing) == .unavailable)
    }

    @Test func matchingCDHash() throws {
        let hash = try #require(VPhoneGuestLaunchPlanner.codeDirectoryHash(of: binary))
        #expect(try status(for: "cdhash H\"\(hash)\"") == .matches)
    }

    @Test func matchingRequirement() throws {
        #expect(try status(for: "anchor apple") == .matches)
    }

    @Test func nonMatchingRequirement() throws {
        let hash = try #require(VPhoneGuestLaunchPlanner.codeDirectoryHash(of: binary))
        #expect(try status(for: "cdhash H\"\(hash)\" and identifier \"invalid.test.identifier\"") == .doesNotMatch)
    }

    @Test func malformedRequirement() throws {
        #expect(try status(for: "(") == .unavailable)
    }

    @Test func blockedLaunchDescription() {
        let message = VPhoneGuestLaunchError.blockedByAMFI(
            guest: binary, cdHash: "abcdef", savedRequirement: .matches
        ).description
        #expect(message.hasPrefix("AMFI blocked vphone-vm"))
        #expect(message.contains("matches the saved Entitlements requirement"))
        #expect(message.contains("cause of the launch refusal is unknown"))
        #expect(!message.localizedCaseInsensitiveContains("amfid restarted"))
    }
}
