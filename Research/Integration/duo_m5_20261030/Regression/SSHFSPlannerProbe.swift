// Test support for the source-extracted Linux planImages regression.
// Real work acquisition, result slots, mapped reads and scope cleanup are appended by the driver.
import Foundation
import Glibc
import Synchronization

struct ProbeError: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}

final class Observation: @unchecked Sendable {
    private let condition = NSCondition()
    private let target: Int
    private(set) var readers = 0
    private var active = 0
    private var firstWave = false
    private(set) var peak = 0
    private(set) var mappedPeak = 0
    private(set) var visited: [Int] = []

    init(target: Int) { self.target = target }

    func registerReader() {
        condition.lock()
        defer { condition.unlock() }
        readers += 1
    }

    static func mappedJobs() throws -> [String] {
        let file = try FileHandle(forReadingFrom: URL(fileURLWithPath: "/proc/self/maps"))
        defer { try? file.close() }
        let bytes = try file.readToEnd() ?? Data()
        return String(decoding: bytes, as: UTF8.self).split(separator: "\n").compactMap {
            guard let path = $0.split(separator: " ").last, path.hasPrefix("/qa/mount/job-") else { return nil }
            return String(path)
        }
    }

    func observe(_ id: Int, url: URL) throws {
        condition.lock()
        defer { condition.unlock() }
        active += 1
        defer { active -= 1 }
        visited.append(id)
        peak = max(peak, active)
        let maps = try Self.mappedJobs()
        guard maps.contains(url.path) else { throw ProbeError("no live mapping for job \(id)") }
        mappedPeak = max(mappedPeak, maps.count)
        // Hold only the first wave until all expected workers have actually read their files.
        if active >= target {
            firstWave = true
            condition.broadcast()
        }
        let deadline = Date(timeIntervalSinceNow: Probe.affinityTrial ? 2 : 8)
        while !firstWave {
            if !condition.wait(until: deadline) {
                if !Probe.affinityTrial { throw ProbeError("first wave timed out at job \(id), peak=\(peak)") }
                // An affinity mask can reduce Dispatch parallelism even if Foundation
                // still reports all CPUs. Release this wave and record its actual peak.
                firstWave = true
                condition.broadcast()
            }
        }
    }

    func verify(count: Int) throws {
        let reachedExpectedPeak = Probe.affinityTrial ? (1...target).contains(peak) : peak == target
        guard readers == target, reachedExpectedPeak, mappedPeak == peak,
              visited.sorted() == Array(0..<count), try Self.mappedJobs().isEmpty else {
            throw ProbeError("readers=\(readers) peak=\(peak) mappedPeak=\(mappedPeak) visited=\(visited)")
        }
    }
}

enum CustomFirmwareArm64eX1 {
    struct SharedDecodability {}
    struct Decoder { init(shared: SharedDecodability) {} }
}

final class DyldSharedCacheChunkSet: @unchecked Sendable {
    let directory: URL
    let stateLock = NSLock()
    var mappedChunks: [URL: Data]?
    private var previous: URL?

    init(directory: URL, mappedReads: Bool) throws {
        guard mappedReads else { throw ProbeError("expected mappedReads") }
        self.directory = directory
        mappedChunks = [:]
        Probe.observation.registerReader()
    }

    static func read(url: URL, offset: UInt64, length: Int) throws -> Data {
        throw ProbeError("unexpected unbuffered read")
    }

    func readJob(_ id: Int) throws {
        if let previous, try Observation.mappedJobs().contains(previous.path) {
            throw ProbeError("reader retained \(previous.lastPathComponent) across jobs")
        }
        let url = directory.appendingPathComponent("job-\(id)")
        let bytes = try readBytes(url: url, offset: 0, length: 1)
        guard bytes == Data([UInt8(id + 1)]) else { throw ProbeError("incorrect byte in job \(id)") }
        previous = url
        try Probe.observation.observe(id, url: url)
    }
}

@main enum Probe {
    // Each scenario runs in its own process so the measurement starts with no mappings.
    static let count = Int(CommandLine.arguments[1])!
    static let expected = Int(CommandLine.arguments[2])!
    static let failure = Int(CommandLine.arguments[3])!
    static let affinityTrial = CommandLine.arguments.last == "affinity"
    static let observation = Observation(target: expected)
    struct Record { let fileOffset: Int; let patchedBytes: Data }
    struct Write: Sendable { let address: UInt64; let word: UInt32 }
    struct ImagePlan: Sendable { let writes: [Write]; let unvisitedCandidates: Int }

    static func planImage(at address: UInt64, in chunks: DyldSharedCacheChunkSet, identifier: String,
                          decoder: CustomFirmwareArm64eX1.Decoder) throws -> (records: [Record], unvisitedCandidates: Int) {
        let id = Int(address)
        try chunks.readJob(id)
        if id == failure { throw ProbeError("injected job \(id)") }
        return ([], id)
    }

    static func main() throws {
        if CommandLine.arguments.dropFirst().first == "cpus" {
            print(ProcessInfo.processInfo.activeProcessorCount)
            return
        }
        let jobs = (0..<count).reversed().map { (address: UInt64($0), path: "job-\($0)") }
        let results = try planImages(jobs, among: jobs, directory: URL(fileURLWithPath: "/qa/mount"), patchID: "read-only")
        guard results.count == count else { throw ProbeError("result count") }
        for (job, result) in zip(jobs, results) {
            let id = Int(job.address)
            switch result {
            case let .success(plan) where plan.unvisitedCandidates == id && id != failure: break
            case let .failure(error) where id == failure && String(describing: error) == "injected job \(id)": break
            default: throw ProbeError("unexpected result for job \(id): \(result)")
            }
        }
        try observation.verify(count: count)
        print("jobs=\(count) cpus=\(ProcessInfo.processInfo.activeProcessorCount) readers=\(observation.readers) peak=\(observation.peak) mappedPeak=\(observation.mappedPeak) retained=0 injected=\(failure) order=verified")
    }
}
