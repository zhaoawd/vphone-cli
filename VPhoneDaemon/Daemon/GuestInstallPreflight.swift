import Foundation

/// The independently deployed AutoPhone diagnostic produces two observations.
/// Consume both in the guest and return counts and process identities only.
enum GuestInstallPreflight {
    static let capability = "autophone_install_preflight_v1"
    static let maximumRegions = 100_000

    enum Failure: Error {
        case control, incomplete, changed, unavailable
    }

    struct Control: Decodable {
        let complete: Bool
        let regions: Int
        let tag255_control_seen: Bool
    }

    // Reject malformed or overlapping rows before counting their tags.
    private static let row = try! NSRegularExpression(pattern:
        #"^Tag: ([0-9]{1,10}) +0x[0-9a-f]+ ([0-9a-f]{16})-([0-9a-f]{16}) \[ [0-9]+K\][r-][w-][x-]/[r-][w-][x-] [0-9]+$"#)

    static func counts(_ data: Data) throws -> (Int, Int) {
        guard let text = String(data: data, encoding: .utf8), text.hasSuffix("\n") else { throw Failure.incomplete }
        var lines = text.dropLast().split(separator: "\n", omittingEmptySubsequences: false)
        guard let footer = lines.popLast(), (1...maximumRegions).contains(lines.count),
              footer == "# complete regions=\(lines.count) method=proc_pidinfo" else { throw Failure.incomplete }
        var tagged = 0
        var previousEnd: UInt64 = 0
        for line in lines {
            let s = String(line)
            guard let match = row.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)),
                  let tagRange = Range(match.range(at: 1), in: s), let tag = UInt32(s[tagRange]),
                  let a = Range(match.range(at: 2), in: s), let start = UInt64(s[a], radix: 16),
                  let b = Range(match.range(at: 3), in: s), let end = UInt64(s[b], radix: 16),
                  start >= previousEnd, start < end else { throw Failure.incomplete }
            previousEnd = end
            if tag == 255 { tagged += 1 }
        }
        return (lines.count, tagged)
    }

    static func inspect(identity: () throws -> GuestSpringBoardIdentity,
                        control: () throws -> Data, report: (Int32) throws -> Data) throws -> [String: Any] {
        let before = try identity()
        let bytes = try control()
        guard let check = try? JSONDecoder().decode(Control.self, from: bytes), check.complete,
              check.tag255_control_seen, (1...maximumRegions).contains(check.regions) else { throw Failure.control }
        let (total, tagged) = try counts(report(before.pid))
        let after = try identity()
        guard after == before else { throw Failure.changed }
        let initialIdentity: [String: Any] = before.record
        let finalIdentity: [String: Any] = after.record
        return ["verdict": tagged == 0 ? "clean" : "residue", "complete": true,
                "tag255_control_seen": true, "control_regions": Int(check.regions),
                "regions_total": Int(total), "tag255_count": Int(tagged),
                "springboard_before": initialIdentity, "springboard_after": finalIdentity]
    }
}
