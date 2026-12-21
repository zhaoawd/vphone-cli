import Darwin
import Foundation
import notify

/// Opt-in concurrency and memory caps for the current user, enforced before launching `vphone-hv`.
///
/// Configured via `~/.vphone/limits.json` (or `$VPHONE_ROOT/limits.json`) and
/// optionally overridden by environment variables. Each cap defaults to zero (unlimited).
/// - `VPHONE_MAX_CONCURRENT_VMS` (default: 0; 0 disables the count limit)
/// - `VPHONE_MAX_VM_MEMORY_MB` (default: 0; 0 disables the per-VM cap)
/// - `VPHONE_MAX_TOTAL_MEMORY_MB` (default: 0; 0 disables the total cap)
/// - `VPHONE_CLAMP_MEMORY` (default: 1; clamps requested RAM down to the per-VM cap)
/// - `VPHONE_LIMITS_DISABLED` (default: 0; set to 1 to bypass limits temporarily)
public struct VPhoneHostLimits: Codable, Equatable, Sendable {
    public var isEnabled: Bool {
        !disabled && (maxConcurrentVMs > 0 || maxVMMemoryMB > 0 || maxTotalMemoryMB > 0)
    }

    public static let limitsFileName = "limits.json"
    public static let lockFileName = ".vm-admission.lock"
    public static let stateFileName = ".vm-admission-state.json"
    /// Smallest explicit DRAM size accepted by vphone_hv_session.c.
    public static let minimumAllowedMemoryBytes: UInt64 = 512 * 1024 * 1024

    /// The session substitutes 2 GiB for smaller requests and rounds DRAM up
    /// to a 16 KiB guest page. Budget that size before considering a clamp.
    fileprivate static func sessionMemoryBytes(_ bytes: UInt64) throws -> UInt64 {
        guard bytes >= minimumAllowedMemoryBytes else { return 2048 * 1024 * 1024 }
        let mask: UInt64 = 16 * 1024 - 1
        guard bytes <= UInt64.max - mask else { throw POSIXError(.EOVERFLOW) }
        return (bytes + mask) & ~mask
    }

    public var maxConcurrentVMs: Int
    public var maxVMMemoryMB: UInt64
    public var maxTotalMemoryMB: UInt64
    public var clampMemoryToMax: Bool
    public var disabled: Bool

    public struct RunningVM: Codable, Equatable, Sendable {
        public var pid: Int32
        public var configPath: String
        public var effectiveMemoryBytes: UInt64

        public init(pid: Int32, configPath: String, effectiveMemoryBytes: UInt64) {
            self.pid = pid
            self.configPath = configPath
            self.effectiveMemoryBytes = effectiveMemoryBytes
        }

        public var machineName: String {
            URL(fileURLWithPath: configPath).deletingLastPathComponent().lastPathComponent
        }

        public var effectiveMemoryMB: UInt64 {
            effectiveMemoryBytes / (1024 * 1024)
        }
    }

    public struct AdmissionDecision: Equatable, Sendable {
        public let effectiveMemoryBytes: UInt64
        public let clampedFromBytes: UInt64?
        public let runningVMs: [RunningVM]
        public let totalCommittedMemoryBytes: UInt64

        public init(
            effectiveMemoryBytes: UInt64,
            clampedFromBytes: UInt64?,
            runningVMs: [RunningVM],
            totalCommittedMemoryBytes: UInt64,
        ) {
            self.effectiveMemoryBytes = effectiveMemoryBytes
            self.clampedFromBytes = clampedFromBytes
            self.runningVMs = runningVMs
            self.totalCommittedMemoryBytes = totalCommittedMemoryBytes
        }
    }

    public init(
        maxConcurrentVMs: Int = 0,
        maxVMMemoryMB: UInt64 = 0,
        maxTotalMemoryMB: UInt64 = 0,
        clampMemoryToMax: Bool = true,
        disabled: Bool = false,
    ) {
        self.maxConcurrentVMs = max(0, maxConcurrentVMs)
        self.maxVMMemoryMB = maxVMMemoryMB
        self.maxTotalMemoryMB = maxTotalMemoryMB
        self.clampMemoryToMax = clampMemoryToMax
        self.disabled = disabled
    }

    public var maxVMMemoryBytes: UInt64 {
        maxVMMemoryMB > UInt64.max / (1024 * 1024) ? .max : maxVMMemoryMB * (1024 * 1024)
    }

    public var maxTotalMemoryBytes: UInt64 {
        maxTotalMemoryMB > UInt64.max / (1024 * 1024) ? .max : maxTotalMemoryMB * (1024 * 1024)
    }

    private struct FilePayload: Decodable {
        var maxConcurrentVMs: Int?
        var maxVMMemoryMB: UInt64?
        var maxTotalMemoryMB: UInt64?
        var clampMemoryToMax: Bool?
        var disabled: Bool?
    }

    public static func load(
        userDataRoot: URL = VPhoneResources.userDataRoot(),
        environment: [String: String] = ProcessInfo.processInfo.environment,
    ) -> VPhoneHostLimits {
        var limits = VPhoneHostLimits()
        let fileURL = userDataRoot.appendingPathComponent(limitsFileName)
        if let data = try? Data(contentsOf: fileURL) {
            do {
                let decoded = try JSONDecoder().decode(FilePayload.self, from: data)
                if let v = decoded.maxConcurrentVMs { limits.maxConcurrentVMs = max(0, v) }
                if let v = decoded.maxVMMemoryMB { limits.maxVMMemoryMB = v }
                if let v = decoded.maxTotalMemoryMB { limits.maxTotalMemoryMB = v }
                if let v = decoded.clampMemoryToMax { limits.clampMemoryToMax = v }
                if let v = decoded.disabled { limits.disabled = v }
            } catch {
                fputs(
                    "[vphone-limits] Warning: failed to parse \(fileURL.path), using defaults: \(error.localizedDescription)\n",
                    stderr,
                )
            }
        }

        if let raw = environment["VPHONE_MAX_CONCURRENT_VMS"], let v = Int(raw.trimmingCharacters(in: .whitespaces)) {
            limits.maxConcurrentVMs = max(0, v)
        }
        if let raw = environment["VPHONE_MAX_VM_MEMORY_MB"], let v = UInt64(raw.trimmingCharacters(in: .whitespaces)) {
            limits.maxVMMemoryMB = v
        }
        if let raw = environment["VPHONE_MAX_TOTAL_MEMORY_MB"], let v = UInt64(raw.trimmingCharacters(in: .whitespaces)) {
            limits.maxTotalMemoryMB = v
        }
        if let raw = environment["VPHONE_CLAMP_MEMORY"], let v = parseBool(raw) {
            limits.clampMemoryToMax = v
        }
        if let raw = environment["VPHONE_LIMITS_DISABLED"], let v = parseBool(raw) {
            limits.disabled = v
        }
        return limits
    }

    /// Evaluates whether starting a VM with `requestedMemoryBytes` is permitted
    /// given currently running VMs on the host.
    public func evaluate(
        requestedMemoryBytes: UInt64,
        configURL: URL,
        runningVMs: [RunningVM],
    ) throws -> AdmissionDecision {
        var effectiveMemoryBytes = try Self.sessionMemoryBytes(requestedMemoryBytes)
        var clampedFromBytes: UInt64?

        if isEnabled, maxVMMemoryMB > 0, effectiveMemoryBytes > maxVMMemoryBytes {
            if clampMemoryToMax && maxVMMemoryBytes >= Self.minimumAllowedMemoryBytes {
                clampedFromBytes = effectiveMemoryBytes
                effectiveMemoryBytes = maxVMMemoryBytes
            } else {
                throw VPhoneHostLimitsError.perVMMemoryLimitExceeded(
                    requestedMB: effectiveMemoryBytes / (1024 * 1024),
                    maxMB: maxVMMemoryMB,
                    configPath: configURL.path,
                )
            }
        }

        if isEnabled, maxConcurrentVMs > 0, runningVMs.count >= maxConcurrentVMs {
            throw VPhoneHostLimitsError.concurrencyLimitExceeded(
                running: runningVMs,
                maxConcurrent: maxConcurrentVMs,
            )
        }

        let runningBytes = runningVMs.reduce(UInt64(0)) { total, vm in
            total + min(UInt64.max - total, vm.effectiveMemoryBytes)
        }
        let overflows = effectiveMemoryBytes > UInt64.max - runningBytes
        let projectedBytes = overflows ? UInt64.max : runningBytes + effectiveMemoryBytes
        if isEnabled, maxTotalMemoryMB > 0, overflows || projectedBytes > maxTotalMemoryBytes {
            throw VPhoneHostLimitsError.totalMemoryBudgetExceeded(
                runningMB: runningBytes / (1024 * 1024),
                requestedMB: effectiveMemoryBytes / (1024 * 1024),
                maxTotalMB: maxTotalMemoryMB,
                running: runningVMs,
            )
        }

        return AdmissionDecision(
            effectiveMemoryBytes: effectiveMemoryBytes,
            clampedFromBytes: clampedFromBytes,
            runningVMs: runningVMs,
            totalCommittedMemoryBytes: projectedBytes,
        )
    }

    private static func parseBool(_ raw: String) -> Bool? {
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "1", "true", "yes", "on": true
        case "0", "false", "no", "off": false
        default: nil
        }
    }
}

public enum VPhoneHostLimitsError: LocalizedError, Equatable, Sendable {
    case unknownRunningMemory(pid: Int32, configPath: String)
    case concurrencyLimitExceeded(running: [VPhoneHostLimits.RunningVM], maxConcurrent: Int)
    case perVMMemoryLimitExceeded(requestedMB: UInt64, maxMB: UInt64, configPath: String)
    case totalMemoryBudgetExceeded(
        runningMB: UInt64,
        requestedMB: UInt64,
        maxTotalMB: UInt64,
        running: [VPhoneHostLimits.RunningVM],
    )

    public var errorDescription: String? {
        switch self {
        case let .unknownRunningMemory(pid, configPath):
            return "VM launch refused: the memory allocated to \(configPath) (pid \(pid)) cannot be determined. Restart that VM to apply the total memory budget."
        case let .concurrencyLimitExceeded(running, maxConcurrent):
            let summary = Self.formatRunning(running)
            return "VM launch refused: \(running.count)/\(maxConcurrent) concurrent vphone-vm instances already running (\(summary)). Stop an existing VM or adjust the configured concurrency limit."
        case let .perVMMemoryLimitExceeded(requestedMB, maxMB, configPath):
            return "VM launch refused: \(configPath) requests \(requestedMB) MiB RAM, exceeding per-VM limit \(maxMB) MiB."
        case let .totalMemoryBudgetExceeded(runningMB, requestedMB, maxTotalMB, running):
            let summary = Self.formatRunning(running)
            return "VM launch refused: starting this VM (\(requestedMB) MiB) with running VMs (\(runningMB) MiB: \(summary)) would reach \(runningMB + requestedMB) MiB, exceeding host total budget \(maxTotalMB) MiB."
        }
    }

    private static func formatRunning(_ running: [VPhoneHostLimits.RunningVM]) -> String {
        if running.isEmpty { return "none" }
        return running.map { "\($0.machineName)[pid=\($0.pid), \($0.effectiveMemoryMB) MiB]" }.joined(separator: ", ")
    }
}

/// Serialized host admission controller backed by `~/.vphone/.vm-admission.lock`
/// and `~/.vphone/.vm-admission-state.json`.
public enum VPhoneHostAdmission {
    /// The VM retains this registration for its lifetime. notifyd releases it on
    /// process exit, including SIGKILL. Unlimited boots need no files or admission lock.
    public final class MemoryAllocation: Sendable {
        private let token: Int32

        public init?(bytes: UInt64) {
            guard let start = VPhoneHostAdmission.processStart(getpid()),
                  let token = Self.register(pid: getpid(), start: start) else { return nil }
            guard notify_set_state(token, bytes) == NOTIFY_STATUS_OK else {
                notify_cancel(token)
                return nil
            }
            self.token = token
        }

        deinit { notify_cancel(token) }

        private static func register(pid: Int32, start: timeval) -> Int32? {
            let key = "user.uid.\(getuid()).vphone.memory.\(pid).\(start.tv_sec).\(start.tv_usec)"
            var token: Int32 = NOTIFY_TOKEN_INVALID
            return notify_register_check(key, &token) == NOTIFY_STATUS_OK ? token : nil
        }

        fileprivate static func read(pid: Int32, start: timeval) -> UInt64? {
            guard let token = register(pid: pid, start: start) else { return nil }
            defer { notify_cancel(token) }
            var bytes: UInt64 = 0
            guard notify_get_state(token, &bytes) == NOTIFY_STATUS_OK, bytes > 0 else { return nil }
            return bytes
        }
    }

    private struct AdmissionState: Codable {
        var entries: [VPhoneHostLimits.RunningVM]
    }

    /// Preflight check used by `vphone-cli` before spawning `vphone-vm`.
    public static func preflightCheck(
        configURL: URL,
        requestedMemoryBytes: UInt64,
        userDataRoot: URL = VPhoneResources.userDataRoot(),
        environment: [String: String] = ProcessInfo.processInfo.environment,
    ) throws -> VPhoneHostLimits.AdmissionDecision {
        let limits = VPhoneHostLimits.load(userDataRoot: userDataRoot, environment: environment)
        if !limits.isEnabled {
            return try limits.evaluate(requestedMemoryBytes: requestedMemoryBytes, configURL: configURL, runningVMs: [])
        }
        return try withAdmissionLock(userDataRoot: userDataRoot, pendingPID: nil) {
            let snapshot = try collectRunningVMs(
                userDataRoot: userDataRoot,
                limits: limits,
                excludingPID: getpid(),
                discoverExternal: VPhoneGuestProcesses.allRunningVirtualMachines,
            )
            return try limits.evaluate(
                requestedMemoryBytes: requestedMemoryBytes,
                configURL: configURL,
                runningVMs: snapshot.running,
            )
        }
    }

    /// Authoritative locked admission used inside `vphone-vm` before starting the VM.
    /// Records the current PID into `.vm-admission-state.json` on success.
    public static func admit(
        configURL: URL,
        requestedMemoryBytes: UInt64,
        userDataRoot: URL = VPhoneResources.userDataRoot(),
        limits: VPhoneHostLimits,
    ) throws -> VPhoneHostLimits.AdmissionDecision {
        try admit(
            pid: getpid(),
            configURL: configURL,
            requestedMemoryBytes: requestedMemoryBytes,
            userDataRoot: userDataRoot,
            limits: limits,
            discoverExternal: VPhoneGuestProcesses.allRunningVirtualMachines,
        )
    }

    /// Removes `pid` from `.vm-admission-state.json` when a VM exits or fails startup.
    public static func release(
        pid: Int32 = getpid(),
        userDataRoot: URL = VPhoneResources.userDataRoot(),
    ) {
        _ = try? withAdmissionLock(userDataRoot: userDataRoot, pendingPID: nil) {
            var entries = try readStateEntries(userDataRoot: userDataRoot)
            let before = entries.count
            entries.removeAll { $0.pid == pid }
            if entries.count != before {
                try writeStateEntries(entries, userDataRoot: userDataRoot)
            }
        }
    }

    // MARK: - Admission state

    static func admit(
        pid: Int32,
        configURL: URL,
        requestedMemoryBytes: UInt64,
        userDataRoot: URL,
        limits: VPhoneHostLimits,
        discoverExternal: () -> [(pid: Int32, configPath: String)],
    ) throws -> VPhoneHostLimits.AdmissionDecision {
        guard limits.isEnabled else {
            return try limits.evaluate(requestedMemoryBytes: requestedMemoryBytes, configURL: configURL, runningVMs: [])
        }
        let standardizedConfig = configURL.resolvingSymlinksInPath().standardizedFileURL.path

        return try withAdmissionLock(userDataRoot: userDataRoot, pendingPID: pid) {
            let snapshot = try collectRunningVMs(
                userDataRoot: userDataRoot,
                limits: limits,
                excludingPID: pid,
                discoverExternal: discoverExternal,
            )
            let decision = try limits.evaluate(
                requestedMemoryBytes: requestedMemoryBytes,
                configURL: configURL,
                runningVMs: snapshot.running,
            )
            var nextEntries = snapshot.registered
            nextEntries.append(
                VPhoneHostLimits.RunningVM(
                    pid: pid,
                    configPath: standardizedConfig,
                    effectiveMemoryBytes: decision.effectiveMemoryBytes,
                ),
            )
            try writeStateEntries(nextEntries, userDataRoot: userDataRoot)
            return decision
        }
    }

    private static func collectRunningVMs(
        userDataRoot: URL,
        limits: VPhoneHostLimits,
        excludingPID: Int32,
        discoverExternal: () -> [(pid: Int32, configPath: String)],
    ) throws -> (running: [VPhoneHostLimits.RunningVM], registered: [VPhoneHostLimits.RunningVM]) {
        let entries = try readStateEntries(userDataRoot: userDataRoot)
        var registered: [VPhoneHostLimits.RunningVM] = []
        var running: [VPhoneHostLimits.RunningVM] = []
        for process in discoverExternal() where process.pid != excludingPID {
            if var entry = entries.first(where: { $0.pid == process.pid && $0.configPath == process.configPath }) {
                // A pre-upgrade process may have recorded its pre-session request.
                entry.effectiveMemoryBytes = try VPhoneHostLimits.sessionMemoryBytes(entry.effectiveMemoryBytes)
                registered.append(entry)
                running.append(entry)
            } else if !isPending(pid: process.pid, userDataRoot: userDataRoot) {
                let bytes = limits.maxTotalMemoryMB > 0
                    ? try runningMemory(pid: process.pid, configPath: process.configPath)
                    : 0
                running.append(.init(pid: process.pid, configPath: process.configPath, effectiveMemoryBytes: bytes))
            }
        }
        return (running, registered)
    }

    private static func processStart(_ pid: Int32) -> timeval? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        return timeval(tv_sec: Int(info.pbi_start_tvsec), tv_usec: Int32(info.pbi_start_tvusec))
    }

    static func runningMemory(pid: Int32, configPath: String) throws -> UInt64 {
        let unknown = VPhoneHostLimitsError.unknownRunningMemory(pid: pid, configPath: configPath)
        guard let start = processStart(pid) else { throw unknown }
        if let bytes = MemoryAllocation.read(pid: pid, start: start) {
            return try VPhoneHostLimits.sessionMemoryBytes(bytes)
        }

        // Older unlimited VMs did not publish an allocation. Their manifest is
        // usable only if it still predates the process. Inspect the same inode
        // that supplied the data, including its change time in case mtime was preserved.
        guard let handle = FileHandle(forReadingAtPath: configPath) else { throw unknown }
        defer { try? handle.close() }
        struct Memory: Decodable { let memorySize: UInt64 }
        guard let data = try? handle.readToEnd(),
              let memory = try? PropertyListDecoder().decode(Memory.self, from: data) else { throw unknown }
        var info = stat()
        guard fstat(handle.fileDescriptor, &info) == 0,
              [info.st_ctimespec, info.st_mtimespec].allSatisfy({
                  ($0.tv_sec, $0.tv_nsec) < (start.tv_sec, Int(start.tv_usec) * 1000)
              }) else { throw unknown }
        return try VPhoneHostLimits.sessionMemoryBytes(memory.memorySize)
    }

    // A contender holds this lock until its admission finishes. Process exit releases
    // it even after SIGKILL, so a stale marker cannot hide a reused PID.
    private static func pendingFileURL(userDataRoot: URL, pid: Int32) -> URL {
        userDataRoot.appendingPathComponent(".vm-pending.\(pid)")
    }

    private static func isPending(pid: Int32, userDataRoot: URL) -> Bool {
        let fd = Darwin.open(pendingFileURL(userDataRoot: userDataRoot, pid: pid).path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { return false }
        defer { Darwin.close(fd) }
        return flock(fd, LOCK_SH | LOCK_NB) != 0 && errno == EWOULDBLOCK
    }

    private static func withAdmissionLock<T>(
        userDataRoot: URL,
        pendingPID: Int32?,
        body: () throws -> T,
    ) throws -> T {
        try FileManager.default.createDirectory(at: userDataRoot, withIntermediateDirectories: true)

        let pendingURL = pendingPID.map { pendingFileURL(userDataRoot: userDataRoot, pid: $0) }
        var pendingFD: Int32 = -1
        if let pendingURL {
            pendingFD = Darwin.open(pendingURL.path, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o600)
            guard pendingFD >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        }
        defer {
            if let pendingURL {
                try? FileManager.default.removeItem(at: pendingURL)
                Darwin.close(pendingFD)
            }
        }
        if pendingFD >= 0 { try lockExclusive(pendingFD) }

        let lockURL = userDataRoot.appendingPathComponent(VPhoneHostLimits.lockFileName)
        let fd = Darwin.open(lockURL.path, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard fd >= 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        defer {
            _ = flock(fd, LOCK_UN)
            Darwin.close(fd)
        }

        try lockExclusive(fd)
        return try body()
    }

    private static func lockExclusive(_ fd: Int32) throws {
        while flock(fd, LOCK_EX) != 0 {
            if errno != EINTR { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        }
    }

    private static func readStateEntries(userDataRoot: URL) throws -> [VPhoneHostLimits.RunningVM] {
        let stateURL = userDataRoot.appendingPathComponent(VPhoneHostLimits.stateFileName)
        do {
            return try JSONDecoder().decode(AdmissionState.self, from: Data(contentsOf: stateURL)).entries
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return []
        }
    }

    private static func writeStateEntries(_ entries: [VPhoneHostLimits.RunningVM], userDataRoot: URL) throws {
        let stateURL = userDataRoot.appendingPathComponent(VPhoneHostLimits.stateFileName)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(AdmissionState(entries: entries))
        try data.write(to: stateURL, options: .atomic)
    }
}
