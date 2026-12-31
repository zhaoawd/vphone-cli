import Foundation

/// Compare two completed StorageVolume.zsh --sequence recordings. The
/// original script remains responsible for acceptance, including the
/// independently checked storage, SMP and display controls.
@main
private struct VPhoneDCPSequenceComparison {
    struct Failure: Error, CustomStringConvertible {
        let description: String
        init(_ message: String) { description = message }
    }

    struct Load {
        let mean, busy: Double
        let start, end: UInt64
        let thermal: Int?

        init(_ samples: [VPhoneDCPRecord.Sample]) throws {
            guard let first = samples.first, let last = samples.last, samples.count >= 2 else {
                throw Failure("missing load samples")
            }
            start = first.uptimeNanoseconds
            end = last.uptimeNanoseconds
            var sum = 0.0
            for (a, b) in zip(samples, samples.dropFirst()) {
                guard b.uptimeNanoseconds > a.uptimeNanoseconds, min(a.load1, b.load1) >= 0 else {
                    throw Failure("invalid load samples")
                }
                sum += (a.load1 + b.load1) * 0.5 * Double(b.uptimeNanoseconds - a.uptimeNanoseconds)
            }
            mean = sum / Double(last.uptimeNanoseconds - first.uptimeNanoseconds)
            let active = Double(last.user &- first.user) + Double(last.system &- first.system) + Double(last.nice &- first.nice)
            let total = active + Double(last.idle &- first.idle)
            guard total > 0 else { throw Failure("no CPU ticks in samples") }
            busy = 100 * active / total
            thermal = samples.allSatisfy { $0.thermalState == first.thermalState } ? first.thermalState : nil
        }

        func matches(_ other: Self) -> Bool {
            thermal != nil && thermal == other.thermal && abs(mean - other.mean) <= 2 && abs(busy - other.busy) <= 5
        }
    }

    struct Entry {
        let arguments: [String]
        let load: Load
        let seconds, p50, p95, p99: Double
        let report: [String: Any]

        init(directory: URL, run: VPhoneDCPRecord, profile: String) throws {
            let flag = "--storage-volume-\(profile)="
            guard run.exitStatus == 0, run.arguments.count == 12, run.arguments[6] == "--display-redraw-modes",
                  let last = run.arguments.last,
                  profile == "timing" ? last == "--storage-timing" : last.hasPrefix(flag) && last.count > flag.count else {
                throw Failure("unexpected profile order or failed command in \(directory.path)")
            }
            arguments = run.arguments
            load = try Load(run.samples)
            let data = try Data(contentsOf: directory.appendingPathComponent("stdout"))
            guard var fields = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  fields["frames"] as? Int == 1024, fields["comparisons"] as? Int == 18,
                  let gpu = fields.removeValue(forKey: "gpuMilliseconds") as? [String: Any],
                  gpu["samples"] as? Int == 1024,
                  let warm = fields.removeValue(forKey: "warmFrameMilliseconds") as? [String: Any],
                  warm["samples"] as? Int == 1006,
                  let median = warm["p50"] as? Double, let upper = warm["p95"] as? Double, let tail = warm["p99"] as? Double,
                  let elapsed = fields.removeValue(forKey: "elapsedSeconds") as? Double, elapsed > 0,
                  median >= 0, median <= upper, upper <= tail else {
                throw Failure("invalid timing report in \(directory.path)")
            }
            report = fields
            seconds = elapsed
            p50 = median
            p95 = upper
            p99 = tail
        }
    }

    static let order = ["timing", "endpoint", "masked", "smp", "masked", "smp", "endpoint", "smp", "endpoint", "masked"]

    static func read(_ path: String) throws -> [Entry] {
        let root = URL(fileURLWithPath: path, isDirectory: true)
        let dirs = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey])
        var commands = [(URL, VPhoneDCPRecord)]()
        for dir in dirs where try dir.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true {
            let file = dir.appendingPathComponent("run.json")
            guard FileManager.default.fileExists(atPath: file.path) else { throw Failure("missing \(file.path)") }
            let data = try Data(contentsOf: file)
            let run = try JSONDecoder().decode(VPhoneDCPRecord.self, from: data)
            let args = run.arguments
            guard args.count > 4, args[0] == "dcp-frames-metal", args[4] == "1024" else { continue }
            commands.append((dir, run))
        }
        guard commands.count == order.count else { throw Failure("expected a timing control and nine volume runs in \(path)") }
        commands.sort { ($0.1.samples.first?.uptimeNanoseconds ?? 0) < ($1.1.samples.first?.uptimeNanoseconds ?? 0) }
        var entries = [Entry]()
        for (i, command) in commands.enumerated() {
            let (dir, run) = command
            guard run.executable == commands[0].1.executable else { throw Failure("mixed lab executables in \(path)") }
            entries.append(try Entry(directory: dir, run: run, profile: order[i]))
        }
        return entries
    }

    // If only the WFI exit counts differ, identify that observation and
    // still return a distinct nonzero status for the exact comparison.
    // Work on local copies so the recorded reports remain intact.
    private static func waitDifference(_ a: Entry, _ b: Entry) -> String? {
        func split(_ entry: Entry) -> (String, [String: Any])? {
            var fields = entry.report
            guard var guest = fields["guest"] as? [String: Any],
                  var cluster = guest["cluster"] as? [String: Any],
                  var cores = cluster["cores"] as? [[String: Any]], cores.count == 6 else { return nil }
            var waits = [String]()
            for i in cores.indices {
                guard cores[i]["id"] as? Int == i, cores[i]["received"] as? Int == 32,
                      let count = cores[i].removeValue(forKey: "waits") as? Int, count >= 0 else { return nil }
                waits.append(String(count))
            }
            cluster["cores"] = cores
            guest["cluster"] = cluster
            fields["guest"] = guest
            return (waits.joined(separator: ","), fields)
        }
        guard let (x, left) = split(a), let (y, right) = split(b),
              x != y, NSDictionary(dictionary: left).isEqual(to: right) else { return nil }
        return "\(x) \(y)"
    }

    static func main() {
        do {
            guard CommandLine.arguments.count == 3 else { throw Failure("usage: CompareDCPSequence first second") }
            let a = try read(CommandLine.arguments[1])
            let b = try read(CommandLine.arguments[2])
            var rows = ["slot profile matched loadA loadB busyA busyB secondsA secondsB p50A p50B p95A p95B p99A p99B thermalA thermalB sameReport"]
            var differences = [String]()
            for (i, profile) in order.enumerated() {
                let x = a[i], y = b[i]
                guard x.load.end < y.load.start, i == 0 || b[i - 1].load.end < x.load.start else {
                    throw Failure("unexpected pair order in slot \(i)")
                }
                guard x.arguments == y.arguments else {
                    throw Failure("different command in slot \(i) \(profile)")
                }
                let same = NSDictionary(dictionary: x.report).isEqual(to: y.report)
                if !same {
                    guard let waits = waitDifference(x, y) else {
                        throw Failure("different report in slot \(i) \(profile)")
                    }
                    differences.append("Different WFI counts in slot \(i) \(profile) \(waits)")
                }
                if i == 0 { continue } // The timing control has no volume profile.
                let match = x.load.matches(y.load)
                let values = [x.load.mean, y.load.mean, x.load.busy, y.load.busy, x.seconds, y.seconds,
                              x.p50, y.p50, x.p95, y.p95, x.p99, y.p99]
                let metrics = values.map { String(format: "%.6f", locale: Locale(identifier: "en_US_POSIX"), $0) }.joined(separator: " ")
                let thermal = [x.load, y.load].map { $0.thermal.map(String.init) ?? "changed" }
                rows.append("\(i) \(profile) \(match ? 1 : 0) \(metrics) \(thermal[0]) \(thermal[1]) \(same ? 1 : 0)")
            }
            for row in rows { print(row) }
            if !differences.isEmpty {
                for line in differences { FileHandle.standardError.write(Data((line + "\n").utf8)) }
                exit(2)
            }
        } catch {
            FileHandle.standardError.write(Data("DCP sequence comparison failed: \(error)\n".utf8))
            exit(1)
        }
    }
}
