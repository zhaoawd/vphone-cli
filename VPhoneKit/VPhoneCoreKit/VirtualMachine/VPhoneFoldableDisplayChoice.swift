import Foundation

// MARK: - Foldable Display Choice

/// A foldable VM's static display, written by `vm config --display
/// outer|inner` as `display-choice` beside config.plist. Without it a
/// foldable guest boots the fold: the cover's panel, onto which the fold
/// display shows the inner display while open. With it the VM boots
/// config.plist's screen as the guest's only display.
public enum VPhoneFoldableDisplayChoice: String, Sendable {
    case outer
    case inner

    public static let fileName = "display-choice"

    /// The choice recorded in `vmDirectory`, or nil for the fold.
    public static func read(in vmDirectory: URL) -> VPhoneFoldableDisplayChoice? {
        let url = vmDirectory.appendingPathComponent(fileName)
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        return VPhoneFoldableDisplayChoice(rawValue: text.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// Record `choice` in `vmDirectory`; nil removes it, so the VM boots the fold.
    public static func write(_ choice: VPhoneFoldableDisplayChoice?, in vmDirectory: URL) throws {
        let url = vmDirectory.appendingPathComponent(fileName)
        guard let choice else {
            if FileManager.default.fileExists(atPath: url.path) {
                try FileManager.default.removeItem(at: url)
            }
            return
        }
        try Data((choice.rawValue + "\n").utf8).write(to: url, options: .atomic)
        try VPhoneHostFilePermissions.makeAccessible(at: url)
    }
}
