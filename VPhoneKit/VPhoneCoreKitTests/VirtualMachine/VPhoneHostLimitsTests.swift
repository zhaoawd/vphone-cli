import Foundation
import os
import Testing
@testable import VPhoneCoreKit

@Suite("Host VM limits & admission")
struct VPhoneHostLimitsTests {
    private let mib: UInt64 = 1024 * 1024

    @Test
    func `unconfigured hosts bypass admission without creating state`() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("vphone-limits-empty-\(UUID().uuidString)")
        let limits = VPhoneHostLimits.load(userDataRoot: root, environment: [:])

        #expect(!limits.isEnabled)
        let config = root.appendingPathComponent("machine/config.plist")
        let requested = 24 * 1024 * mib
        let preflight = try VPhoneHostAdmission.preflightCheck(
            configURL: config, requestedMemoryBytes: requested, userDataRoot: root, environment: [:],
        )
        let decision = try VPhoneHostAdmission.admit(
            pid: 5001, configURL: config, requestedMemoryBytes: requested, userDataRoot: root,
            limits: limits, discoverExternal: {
                Issue.record("Unexpected process scan")
                return []
            },
        )
        #expect(preflight == decision)
        #expect(decision.effectiveMemoryBytes == requested)
        #expect(decision.clampedFromBytes == nil)
        #expect(!FileManager.default.fileExists(atPath: root.path))
    }

    @Test
    func `loads limits.json and applies environment overrides`() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("vphone-limits-json-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let json = """
        {
          "maxConcurrentVMs": 3,
          "maxVMMemoryMB": 4096,
          "maxTotalMemoryMB": 12288,
          "clampMemoryToMax": false
        }
        """
        try json.write(to: root.appendingPathComponent("limits.json"), atomically: true, encoding: .utf8)

        let fromFile = VPhoneHostLimits.load(userDataRoot: root, environment: [:])
        #expect(fromFile.maxConcurrentVMs == 3)
        #expect(fromFile.maxVMMemoryMB == 4096)
        #expect(fromFile.maxTotalMemoryMB == 12288)
        #expect(fromFile.clampMemoryToMax == false)

        let overridden = VPhoneHostLimits.load(
            userDataRoot: root,
            environment: [
                "VPHONE_MAX_CONCURRENT_VMS": "1",
                "VPHONE_CLAMP_MEMORY": "1",
            ],
        )
        #expect(overridden.maxConcurrentVMs == 1)
        #expect(overridden.maxVMMemoryMB == 4096)
        #expect(overridden.clampMemoryToMax == true)
    }

    @Test
    func partialConfigurationEnablesOnlyTheSpecifiedCaps() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("limits.json")
        try Data("{}".utf8).write(to: file)
        #expect(!VPhoneHostLimits.load(userDataRoot: root, environment: [:]).isEnabled)

        try Data(#"{"maxConcurrentVMs":2}"#.utf8).write(to: file)
        let countOnly = VPhoneHostLimits.load(userDataRoot: root, environment: [:])
        #expect(countOnly == VPhoneHostLimits(maxConcurrentVMs: 2))
        let decision = try countOnly.evaluate(requestedMemoryBytes: 24000 * mib, configURL: file, runningVMs: [])
        #expect(decision.effectiveMemoryBytes == 24000 * mib)
        #expect(!VPhoneHostLimits.load(userDataRoot: root, environment: ["VPHONE_LIMITS_DISABLED": "1"]).isEnabled)

        try Data("{}".utf8).write(to: file)
        let memoryOnly = VPhoneHostLimits.load(userDataRoot: root, environment: ["VPHONE_MAX_VM_MEMORY_MB": "4096"])
        #expect(memoryOnly == VPhoneHostLimits(maxVMMemoryMB: 4096))
        let bypass = try VPhoneHostAdmission.preflightCheck(
            configURL: file, requestedMemoryBytes: 24000 * mib, userDataRoot: root,
            environment: ["VPHONE_MAX_VM_MEMORY_MB": "4096", "VPHONE_LIMITS_DISABLED": "1"],
        )
        #expect(bypass.effectiveMemoryBytes == 24000 * mib)
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path) == ["limits.json"])
    }

    @Test
    func hypervisorMemoryFloorCountsAgainstTheCap() throws {
        let config = URL(fileURLWithPath: "/fixture/config.plist")
        for cap: UInt64 in [1, 128, 256, 511] {
            let limits = VPhoneHostLimits(maxVMMemoryMB: cap)
            #expect(throws: VPhoneHostLimitsError.perVMMemoryLimitExceeded(
                requestedMB: 8192, maxMB: cap, configPath: config.path,
            )) {
                _ = try limits.evaluate(requestedMemoryBytes: 8192 * mib, configURL: config, runningVMs: [])
            }
        }
        let boundary = VPhoneHostLimits(maxVMMemoryMB: 512, maxTotalMemoryMB: 512)
        let decision = try boundary.evaluate(requestedMemoryBytes: 8192 * mib, configURL: config, runningVMs: [])
        #expect(decision.effectiveMemoryBytes == 512 * mib)
        #expect(decision.totalCommittedMemoryBytes == 512 * mib)
    }

    @Test
    func smallManifestRequestsUseTheHypervisorDefaultBeforeBudgeting() throws {
        let config = URL(fileURLWithPath: "/fixture/config.plist")
        let total = VPhoneHostLimits(maxTotalMemoryMB: 2047)
        #expect(throws: VPhoneHostLimitsError.totalMemoryBudgetExceeded(
            runningMB: 0, requestedMB: 2048, maxTotalMB: 2047, running: [],
        )) {
            _ = try total.evaluate(requestedMemoryBytes: 511 * mib, configURL: config, runningVMs: [])
        }
        let unlimited = VPhoneHostLimits()
        let fallback = try unlimited.evaluate(requestedMemoryBytes: 0, configURL: config, runningVMs: [])
        #expect(fallback.effectiveMemoryBytes == 2048 * mib)
        let rounded = try total.evaluate(requestedMemoryBytes: 512 * mib + 1, configURL: config, runningVMs: [])
        #expect(rounded.totalCommittedMemoryBytes == 512 * mib + 16384)
        #expect(throws: POSIXError(.EOVERFLOW)) {
            _ = try unlimited.evaluate(requestedMemoryBytes: .max, configURL: config, runningVMs: [])
        }
    }

    @Test
    func previouslyRegisteredSmallAllocationCountsAsTwoGiB() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let entry = VPhoneHostLimits.RunningVM(pid: 1001, configPath: "/existing/config.plist", effectiveMemoryBytes: 256 * mib)
        try JSONEncoder().encode(["entries": [entry]]).write(to: root.appendingPathComponent(VPhoneHostLimits.stateFileName))
        let decision = try VPhoneHostAdmission.admit(
            pid: 1002, configURL: root.appendingPathComponent("new.plist"),
            requestedMemoryBytes: 512 * mib, userDataRoot: root, limits: .init(maxTotalMemoryMB: 2560),
            discoverExternal: { [(entry.pid, entry.configPath)] },
        )
        #expect(decision.totalCommittedMemoryBytes == 2560 * mib)
    }

    @Test
    func concurrentAdmissionsShareOneSlot() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let live = OSAllocatedUnfairLock(initialState: [(pid: Int32, configPath: String)]())
        let successes = try await withThrowingTaskGroup(of: Bool.self) { group in
            for pid in Int32(1001)...1008 {
                group.addTask {
                    let config = root.appendingPathComponent(String(pid)).resolvingSymlinksInPath().standardizedFileURL
                    do {
                        _ = try VPhoneHostAdmission.admit(
                            pid: pid, configURL: config, requestedMemoryBytes: 100, userDataRoot: root,
                            limits: VPhoneHostLimits(maxConcurrentVMs: 1),
                            discoverExternal: {
                                live.withLock {
                                    $0.append((pid, config.path))
                                    return $0
                                }
                            },
                        )
                        return true
                    } catch VPhoneHostLimitsError.concurrencyLimitExceeded {
                        live.withLock { $0.removeAll { $0.pid == pid } }
                        return false
                    }
                }
            }
            var count = 0
            for try await admitted in group where admitted { count += 1 }
            return count
        }
        #expect(successes == 1)
    }

    @Test
    func unlimitedVMKeepsItsBootAllocationWhenTheManifestChanges() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let config = root.appendingPathComponent("existing.plist")
        let manifest = VPhoneVirtualMachineManifest(cpuCount: 2, memorySize: 8192 * mib, romImages: nil)
        let allocation = try #require(VPhoneHostAdmission.MemoryAllocation(bytes: manifest.memorySize))
        defer { withExtendedLifetime(allocation) {} }
        try manifest.updating(memorySize: 4096 * mib).write(to: config)
        let running = VPhoneHostLimits.RunningVM(pid: getpid(), configPath: config.path, effectiveMemoryBytes: 8192 * mib)
        #expect(throws: VPhoneHostLimitsError.totalMemoryBudgetExceeded(
            runningMB: 8192, requestedMB: 8192, maxTotalMB: 12288, running: [running],
        )) {
            _ = try VPhoneHostAdmission.admit(
                pid: 1002, configURL: root.appendingPathComponent("new.plist"),
                requestedMemoryBytes: 8192 * mib, userDataRoot: root,
                limits: VPhoneHostLimits(maxTotalMemoryMB: 12288),
                discoverExternal: { [(getpid(), config.path)] },
            )
        }
        try manifest.updating(memorySize: 12288 * mib).write(to: config)
        #expect(try VPhoneHostAdmission.runningMemory(pid: getpid(), configPath: config.path) == 8192 * mib)
    }

    @Test
    func legacyAllocationRequiresAnUnchangedManifest() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let config = root.appendingPathComponent("existing.plist")
        let manifest = VPhoneVirtualMachineManifest(cpuCount: 2, memorySize: 8192 * mib, romImages: nil)
        try manifest.write(to: config)
        let legacy = Process()
        legacy.executableURL = URL(fileURLWithPath: "/bin/sleep")
        legacy.arguments = ["60"]
        try legacy.run()
        defer { legacy.terminate(); legacy.waitUntilExit() }
        let pid = legacy.processIdentifier
        #expect(try VPhoneHostAdmission.runningMemory(pid: pid, configPath: config.path) == manifest.memorySize)
        try manifest.updating(memorySize: 4096 * mib).write(to: config)
        #expect(throws: VPhoneHostLimitsError.unknownRunningMemory(pid: pid, configPath: config.path)) {
            try VPhoneHostAdmission.runningMemory(pid: pid, configPath: config.path)
        }
    }

    @Test
    func `clamps 8 GiB request down to 6 GiB when clampMemoryToMax is true`() throws {
        let limits = VPhoneHostLimits(maxVMMemoryMB: 6144)
        let config = URL(fileURLWithPath: "/tmp/vm-a/config.plist")
        let decision = try limits.evaluate(
            requestedMemoryBytes: 8192 * mib,
            configURL: config,
            runningVMs: [],
        )
        #expect(decision.effectiveMemoryBytes == 6144 * mib)
        #expect(decision.clampedFromBytes == 8192 * mib)
        #expect(decision.totalCommittedMemoryBytes == 6144 * mib)
    }

    @Test
    func `rejects 8 GiB request when clampMemoryToMax is false`() {
        let limits = VPhoneHostLimits(maxVMMemoryMB: 6144, clampMemoryToMax: false)
        let config = URL(fileURLWithPath: "/tmp/vm-a/config.plist")
        #expect(throws: VPhoneHostLimitsError.perVMMemoryLimitExceeded(
            requestedMB: 8192,
            maxMB: 6144,
            configPath: config.path,
        )) {
            _ = try limits.evaluate(
                requestedMemoryBytes: 8192 * mib,
                configURL: config,
                runningVMs: [],
            )
        }
    }

    @Test
    func `rejects third concurrent VM when maxConcurrentVMs is 2`() {
        let limits = VPhoneHostLimits(maxConcurrentVMs: 2)
        let running = [
            VPhoneHostLimits.RunningVM(pid: 101, configPath: "/tmp/vm-1/config.plist", effectiveMemoryBytes: 6144 * mib),
            VPhoneHostLimits.RunningVM(pid: 102, configPath: "/tmp/vm-2/config.plist", effectiveMemoryBytes: 6144 * mib),
        ]
        #expect(throws: VPhoneHostLimitsError.concurrencyLimitExceeded(running: running, maxConcurrent: 2)) {
            _ = try limits.evaluate(
                requestedMemoryBytes: 6144 * mib,
                configURL: URL(fileURLWithPath: "/tmp/vm-3/config.plist"),
                runningVMs: running,
            )
        }
    }

    @Test
    func `rejects launch when total host VM memory budget would be exceeded`() {
        let limits = VPhoneHostLimits(maxConcurrentVMs: 4, maxVMMemoryMB: 8192, maxTotalMemoryMB: 14336)
        let running = [
            VPhoneHostLimits.RunningVM(pid: 201, configPath: "/tmp/vm-1/config.plist", effectiveMemoryBytes: 8192 * mib),
        ]
        #expect(throws: VPhoneHostLimitsError.totalMemoryBudgetExceeded(
            runningMB: 8192,
            requestedMB: 8192,
            maxTotalMB: 14336,
            running: running,
        )) {
            _ = try limits.evaluate(
                requestedMemoryBytes: 8192 * mib,
                configURL: URL(fileURLWithPath: "/tmp/vm-2/config.plist"),
                runningVMs: running,
            )
        }
    }

    @Test
    func `admission state tracks live PIDs, blocks 3rd, and prunes released or dead PIDs`() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("vphone-admit-state-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let limits = VPhoneHostLimits(maxConcurrentVMs: 2, maxVMMemoryMB: 6144)
        var live: [(pid: Int32, configPath: String)] = []
        let first = root.appendingPathComponent("vm1/config.plist").resolvingSymlinksInPath().standardizedFileURL
        let second = root.appendingPathComponent("vm2/config.plist").resolvingSymlinksInPath().standardizedFileURL

        let d1 = try VPhoneHostAdmission.admit(
            pid: 1001,
            configURL: first,
            requestedMemoryBytes: 8192 * mib,
            userDataRoot: root,
            limits: limits,
            discoverExternal: { live },
        )
        live.append((1001, first.path))
        #expect(d1.effectiveMemoryBytes == 6144 * mib)

        let d2 = try VPhoneHostAdmission.admit(
            pid: 1002,
            configURL: second,
            requestedMemoryBytes: 6144 * mib,
            userDataRoot: root,
            limits: limits,
            discoverExternal: { live },
        )
        live.append((1002, second.path))
        #expect(d2.runningVMs.count == 1)
        #expect(d2.totalCommittedMemoryBytes == 12288 * mib)

        #expect(throws: VPhoneHostLimitsError.self) {
            _ = try VPhoneHostAdmission.admit(
                pid: 1003,
                configURL: URL(fileURLWithPath: "/tmp/vm3/config.plist"),
                requestedMemoryBytes: 6144 * mib,
                userDataRoot: root,
                limits: limits,
                discoverExternal: { live },
            )
        }

        // Simulate pid 1001 crashing without calling release(): next admit must prune it and allow pid 1003.
        live.removeAll { $0.pid == 1001 }
        let d3 = try VPhoneHostAdmission.admit(
            pid: 1003,
            configURL: URL(fileURLWithPath: "/tmp/vm3/config.plist"),
            requestedMemoryBytes: 6144 * mib,
            userDataRoot: root,
            limits: limits,
            discoverExternal: { live },
        )
        #expect(d3.runningVMs.map(\.pid) == [1002])

        VPhoneHostAdmission.release(pid: 1002, userDataRoot: root)
        VPhoneHostAdmission.release(pid: 1003, userDataRoot: root)
        let state = try Data(contentsOf: root.appendingPathComponent(VPhoneHostLimits.stateFileName))
        let entries = try JSONDecoder().decode([String: [VPhoneHostLimits.RunningVM]].self, from: state)
        #expect(entries["entries"] == [])
    }
}
