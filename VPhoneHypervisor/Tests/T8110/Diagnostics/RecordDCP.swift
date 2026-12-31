import Darwin
import Foundation

/// Optional adapter for the lab argument of the existing shell controls.
/// Keep both streams even when a control exits early or removes its output.
@main
private struct VPhoneDCPRecorder: Encodable {
    struct Sample: Encodable {
        let uptimeNanoseconds: UInt64
        let user, system, idle, nice: UInt32
        let thermalState: Int
        let load1: Double

        static func capture() throws -> Sample {
            var info = host_cpu_load_info_data_t()
            var count = mach_msg_type_number_t(MemoryLayout.size(ofValue: info) / MemoryLayout<integer_t>.stride)
            let host = mach_host_self()
            defer { mach_port_deallocate(mach_task_self_, host) }
            let result = withUnsafeMutablePointer(to: &info) {
                $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                    host_statistics(host, HOST_CPU_LOAD_INFO, $0, &count)
                }
            }
            var load = 0.0
            guard result == KERN_SUCCESS, getloadavg(&load, 1) == 1 else { throw Failure.sample }
            let (user, system, idle, nice) = info.cpu_ticks
            return Sample(uptimeNanoseconds: DispatchTime.now().uptimeNanoseconds,
                          user: user, system: system, idle: idle, nice: nice,
                          thermalState: ProcessInfo.processInfo.thermalState.rawValue, load1: load)
        }
    }

    enum Failure: Error { case configuration, sample }

    let executable: String
    let arguments: [String]
    let samples: [Sample]
    let exitStatus: Int32

    static func main() {
        do {
            exit(try run())
        } catch {
            FileHandle.standardError.write(Data("DCP recorder failed: \(error)\n".utf8))
            exit(EX_SOFTWARE)
        }
    }

    private static func run() throws -> Int32 {
        let env = ProcessInfo.processInfo.environment
        guard let lab = env["T8110_RECORD_LAB"], lab.hasPrefix("/"),
              let root = env["T8110_RECORD_DIR"], root.hasPrefix("/") else { throw Failure.configuration }
        let directory = URL(fileURLWithPath: root, isDirectory: true)
            .appendingPathComponent("\(DispatchTime.now().uptimeNanoseconds)-\(getpid())", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        let output = directory.appendingPathComponent("stdout")
        let errors = directory.appendingPathComponent("stderr")
        try Data().write(to: output, options: .withoutOverwriting)
        try Data().write(to: errors, options: .withoutOverwriting)

        let process = Process()
        let arguments = Array(CommandLine.arguments.dropFirst())
        process.executableURL = URL(fileURLWithPath: lab)
        process.arguments = arguments
        process.standardOutput = try FileHandle(forWritingTo: output)
        process.standardError = try FileHandle(forWritingTo: errors)
        let stopped = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in stopped.signal() }
        var samples = [try Sample.capture()]
        try process.run()
        // Always reap the command, including if sampling becomes unavailable.
        while stopped.wait(timeout: .now() + .seconds(1)) == .timedOut {
            if let sample = try? Sample.capture() { samples.append(sample) }
        }
        samples.append(try Sample.capture())
        let status = process.terminationStatus + (process.terminationReason == .exit ? 0 : 128)
        let record = Self(executable: lab, arguments: arguments, samples: samples, exitStatus: status)
        try JSONEncoder().encode(record).write(to: directory.appendingPathComponent("run.json"))
        try FileHandle.standardOutput.write(contentsOf: Data(contentsOf: output))
        try FileHandle.standardError.write(contentsOf: Data(contentsOf: errors))
        return status
    }
}
