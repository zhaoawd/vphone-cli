import Foundation

private struct TestError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

private final class Gate: @unchecked Sendable {
    private var continuation: CheckedContinuation<Void, Never>?
    private var isOpen = false

    @MainActor
    func wait() async {
        if isOpen { return }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            self.continuation = continuation
        }
    }

    @MainActor
    func open() {
        isOpen = true
        let pending = continuation
        continuation = nil
        pending?.resume()
    }
}

@main
@MainActor
struct LaunchAdmissionTests {
    static func main() async throws {
        try await testCleanPass()
        try await testAMFIRecovery()
        try await testAMFIRefusalPersistsBoundedOnce()
        try await testNonAMFIFailurePreservesDetail()
        try await testMidLineAMFISubstringDoesNotTriggerHelper()
        try await testHelperFailurePreservesDetail()
        try await testAcceptedSkipSemanticsPreserved()
        try await testConcurrentLaunchesShareSingleInFlightCheck()
        try await testCancellingOneWaiterDoesNotCancelPeerOrLaunch()
        try await testAlreadyCancelledCallerDoesNotProbe()
        try await testSubsequentWaveRunsFreshProbe()
        try await testLastCancellationDuringProbe()
        try await testCancelledFullCheckWaiterReturnsWhilePeerIsBlocked()
        print("Launch admission tests passed: 13/13 cases")
    }

    static func testLastCancellationDuringProbe() async throws {
        let admission = VPhoneLaunchpadLaunchAdmission()
        let entered = Gate()
        let release = Gate()
        let returned = Gate()
        let launch = Task { @MainActor in
            try await admission.ensureAdmitted(
                version: "2.18.0",
                isAccepted: false,
                probe: { _ in
                    entered.open()
                    await release.wait()
                    precondition(Task.isCancelled)
                    returned.open()
                    return .init(succeeded: false, lines: ["Error: AMFI blocked vphone-vm"])
                },
                requireHostReady: { preconditionFailure("Cancelled probe continued") },
                allowVirtualMachine: { preconditionFailure("Cancelled launch requested admission") },
                onComplete: { _ in preconditionFailure("Cancelled launch updated state") },
            )
        }
        await entered.wait()
        launch.cancel()
        do {
            _ = try await launch.value
            fatalError("Cancelled launch returned success")
        } catch is CancellationError {}
        precondition(!admission.isChecking("2.18.0"))
        release.open()
        await returned.wait()
    }

    static func testCancelledFullCheckWaiterReturnsWhilePeerIsBlocked() async throws {
        let checks = VPhoneLaunchpadSharedChecks<Void>()
        let entered = Gate()
        let release = Gate()
        let joining = Gate()
        let peer = Task { @MainActor in
            try await checks.run("2.18.0") {
                entered.open()
                await release.wait()
                precondition(!Task.isCancelled)
            }
        }
        await entered.wait()
        let launch = Task { @MainActor in
            joining.open()
            try await checks.run("2.18.0") { preconditionFailure("Duplicate full check") }
        }
        await joining.wait()
        launch.cancel()
        do {
            try await launch.value
            fatalError("Cancelled waiter returned success")
        } catch is CancellationError {}
        precondition(checks.isChecking("2.18.0"))
        release.open()
        try await peer.value
        precondition(!checks.isChecking("2.18.0"))
    }

    static func testCleanPass() async throws {
        let admission = VPhoneLaunchpadLaunchAdmission()
        var probeCalls: [Bool] = []
        var hostReadyCalls = 0
        var allowCalls = 0
        var completed: [VPhoneLaunchpadLaunchAdmission.Outcome] = []

        let outcome = try await admission.ensureAdmitted(
            version: "2.18.0",
            isAccepted: false,
            probe: { isConfirmation in
                probeCalls.append(isConfirmation)
                return .init(succeeded: true, lines: [])
            },
            requireHostReady: { hostReadyCalls += 1 },
            allowVirtualMachine: { allowCalls += 1 },
            onComplete: { completed.append($0) },
        )

        precondition(outcome == .passed(recoveredAMFI: false))
        precondition(probeCalls == [false])
        precondition(hostReadyCalls == 0)
        precondition(allowCalls == 0)
        precondition(completed == [.passed(recoveredAMFI: false)])
        precondition(!admission.isChecking("2.18.0"))
    }

    static func testAMFIRecovery() async throws {
        let admission = VPhoneLaunchpadLaunchAdmission()
        var probeCalls: [Bool] = []
        var hostReadyCalls = 0
        var allowCalls = 0
        var completed: [VPhoneLaunchpadLaunchAdmission.Outcome] = []

        let outcome = try await admission.ensureAdmitted(
            version: "2.18.0",
            isAccepted: false,
            probe: { isConfirmation in
                probeCalls.append(isConfirmation)
                if !isConfirmation {
                    return .init(succeeded: false, lines: [
                        "Error: AMFI blocked vphone-vm, so the VM could not start.",
                        "Binary: /Library/Application Support/vphone-launchpad/Bundles/2.18.0/VPhone.bundle/Contents/MacOS/vphone-vm",
                        "The VM signature matches the saved Entitlements requirement. The cause of the launch refusal is unknown.",
                    ])
                }
                return .init(succeeded: true, lines: [])
            },
            requireHostReady: { hostReadyCalls += 1 },
            allowVirtualMachine: { allowCalls += 1 },
            onComplete: { completed.append($0) },
        )

        precondition(outcome == .passed(recoveredAMFI: true))
        precondition(probeCalls == [false, true])
        precondition(hostReadyCalls == 1)
        precondition(allowCalls == 1)
        precondition(completed == [.passed(recoveredAMFI: true)])
    }

    static func testAMFIRefusalPersistsBoundedOnce() async throws {
        let admission = VPhoneLaunchpadLaunchAdmission()
        var probeCalls: [Bool] = []
        var allowCalls = 0

        let outcome = try await admission.ensureAdmitted(
            version: "2.18.0",
            isAccepted: false,
            probe: { isConfirmation in
                probeCalls.append(isConfirmation)
                return .init(succeeded: false, lines: [
                    "Error: AMFI blocked vphone-vm, so the VM could not start.",
                    "The VM signature matches the saved Entitlements requirement. The cause of the launch refusal is unknown.",
                ])
            },
            requireHostReady: {},
            allowVirtualMachine: { allowCalls += 1 },
        )

        guard case let .failed(detail) = outcome else {
            fatalError("Expected failure when confirmation probe still fails")
        }
        precondition(probeCalls == [false, true])
        precondition(allowCalls == 1)
        precondition(detail.contains("AMFI blocked vphone-vm"))
        precondition(detail.contains("matches the saved Entitlements requirement"))
    }

    static func testNonAMFIFailurePreservesDetail() async throws {
        let admission = VPhoneLaunchpadLaunchAdmission()
        var hostReadyCalls = 0
        var allowCalls = 0
        let nestedVM = "This Mac is running inside a VM, so vphone-vm cannot start a guest."

        let outcome = try await admission.ensureAdmitted(
            version: "2.18.0",
            isAccepted: false,
            probe: { _ in .init(succeeded: false, lines: ["Error: \(nestedVM)"]) },
            requireHostReady: { hostReadyCalls += 1 },
            allowVirtualMachine: { allowCalls += 1 },
        )

        precondition(outcome == .failed(detail: nestedVM))
        precondition(hostReadyCalls == 0)
        precondition(allowCalls == 0)
    }

    static func testMidLineAMFISubstringDoesNotTriggerHelper() async throws {
        let admission = VPhoneLaunchpadLaunchAdmission()
        var allowCalls = 0
        let line = "[guest] printed AMFI blocked vphone-vm in serial output"

        let outcome = try await admission.ensureAdmitted(
            version: "2.18.0",
            isAccepted: false,
            probe: { _ in .init(succeeded: false, lines: [line]) },
            requireHostReady: {},
            allowVirtualMachine: { allowCalls += 1 },
        )

        precondition(outcome == .failed(detail: line))
        precondition(allowCalls == 0)
    }

    static func testHelperFailurePreservesDetail() async throws {
        let admission = VPhoneLaunchpadLaunchAdmission()
        var probeCalls: [Bool] = []

        let outcome = try await admission.ensureAdmitted(
            version: "2.18.0",
            isAccepted: false,
            probe: { isConfirmation in
                probeCalls.append(isConfirmation)
                return .init(succeeded: false, lines: ["Error: AMFI blocked vphone-vm, so the VM could not start."])
            },
            requireHostReady: {},
            allowVirtualMachine: { throw TestError(message: "Administrator authorization was canceled.") },
        )

        precondition(outcome == .failed(detail: "Administrator authorization was canceled."))
        precondition(probeCalls == [false])
    }

    static func testAcceptedSkipSemanticsPreserved() async throws {
        let admission = VPhoneLaunchpadLaunchAdmission()
        var probeCalls = 0
        var allowCalls = 0
        var completeCalls = 0

        let outcome = try await admission.ensureAdmitted(
            version: "2.18.0",
            isAccepted: true,
            probe: { _ in
                probeCalls += 1
                return .init(succeeded: false, lines: ["Error: AMFI blocked vphone-vm"])
            },
            requireHostReady: {},
            allowVirtualMachine: { allowCalls += 1 },
            onComplete: { _ in completeCalls += 1 },
        )

        precondition(outcome == .passed(recoveredAMFI: false))
        precondition(probeCalls == 0)
        precondition(allowCalls == 0)
        precondition(completeCalls == 0)
    }

    static func testConcurrentLaunchesShareSingleInFlightCheck() async throws {
        let admission = VPhoneLaunchpadLaunchAdmission()
        let allowEntered = Gate()
        let allowRelease = Gate()
        var probeCalls: [Bool] = []
        var allowCalls = 0
        var completeCalls = 0

        let runOne: @MainActor () async throws -> VPhoneLaunchpadLaunchAdmission.Outcome = {
            try await admission.ensureAdmitted(
                version: "2.18.0",
                isAccepted: false,
                probe: { isConfirmation in
                    probeCalls.append(isConfirmation)
                    if !isConfirmation {
                        return .init(succeeded: false, lines: ["Error: AMFI blocked vphone-vm"])
                    }
                    return .init(succeeded: true, lines: [])
                },
                requireHostReady: {},
                allowVirtualMachine: {
                    allowCalls += 1
                    allowEntered.open()
                    await allowRelease.wait()
                },
                onComplete: { _ in completeCalls += 1 },
            )
        }

        let first = Task { @MainActor in try await runOne() }
        await allowEntered.wait()
        precondition(admission.isChecking("2.18.0"))
        let second = Task { @MainActor in try await runOne() }
        let third = Task { @MainActor in try await runOne() }
        await Task.yield()

        allowRelease.open()
        let outcomes = try await [first.value, second.value, third.value]
        precondition(outcomes == [
            .passed(recoveredAMFI: true),
            .passed(recoveredAMFI: true),
            .passed(recoveredAMFI: true),
        ])
        precondition(probeCalls == [false, true])
        precondition(allowCalls == 1)
        precondition(completeCalls == 1)
        precondition(!admission.isChecking("2.18.0"))
    }

    static func testCancellingOneWaiterDoesNotCancelPeerOrLaunch() async throws {
        let admission = VPhoneLaunchpadLaunchAdmission()
        let allowEntered = Gate()
        let allowRelease = Gate()
        var allowCalls = 0

        let runOne: @MainActor () async throws -> VPhoneLaunchpadLaunchAdmission.Outcome = {
            try await admission.ensureAdmitted(
                version: "2.18.0",
                isAccepted: false,
                probe: { isConfirmation in
                    if !isConfirmation {
                        return .init(succeeded: false, lines: ["Error: AMFI blocked vphone-vm"])
                    }
                    return .init(succeeded: true, lines: [])
                },
                requireHostReady: {},
                allowVirtualMachine: {
                    allowCalls += 1
                    allowEntered.open()
                    await allowRelease.wait()
                },
            )
        }

        let cancelledWaiter = Task { @MainActor in try await runOne() }
        await allowEntered.wait()
        let peerWaiter = Task { @MainActor in try await runOne() }
        await Task.yield()

        cancelledWaiter.cancel()
        do {
            _ = try await cancelledWaiter.value
            fatalError("Expected CancellationError for cancelled waiter")
        } catch is CancellationError {
            // Expected immediately while shared allowVirtualMachine is still blocked.
        }

        precondition(admission.isChecking("2.18.0"))
        allowRelease.open()
        let peerOutcome = try await peerWaiter.value
        precondition(peerOutcome == .passed(recoveredAMFI: true))
        precondition(allowCalls == 1)
    }

    static func testAlreadyCancelledCallerDoesNotProbe() async throws {
        let admission = VPhoneLaunchpadLaunchAdmission()
        var probeCalls = 0

        let task = Task { @MainActor in
            withUnsafeCurrentTask { $0?.cancel() }
            return try await admission.ensureAdmitted(
                version: "2.18.0",
                isAccepted: false,
                probe: { _ in
                    probeCalls += 1
                    return .init(succeeded: true, lines: [])
                },
                requireHostReady: {},
                allowVirtualMachine: {},
            )
        }

        do {
            _ = try await task.value
            fatalError("Expected CancellationError")
        } catch is CancellationError {
            precondition(probeCalls == 0)
        }
    }

    static func testSubsequentWaveRunsFreshProbe() async throws {
        let admission = VPhoneLaunchpadLaunchAdmission()
        var allowCalls = 0
        var blocked = false

        let runWave: @MainActor () async throws -> VPhoneLaunchpadLaunchAdmission.Outcome = {
            try await admission.ensureAdmitted(
                version: "2.18.0",
                isAccepted: false,
                probe: { isConfirmation in
                    if blocked, !isConfirmation {
                        return .init(succeeded: false, lines: ["Error: AMFI blocked vphone-vm"])
                    }
                    return .init(succeeded: true, lines: [])
                },
                requireHostReady: {},
                allowVirtualMachine: {
                    allowCalls += 1
                    blocked = false
                },
            )
        }

        let first = try await runWave()
        precondition(first == .passed(recoveredAMFI: false))
        precondition(allowCalls == 0)

        // Simulate amfid dropping admission later in the same Launchpad session.
        blocked = true
        let second = try await runWave()
        precondition(second == .passed(recoveredAMFI: true))
        precondition(allowCalls == 1)

        // Subsequent launch succeeds without calling the helper again.
        let third = try await runWave()
        precondition(third == .passed(recoveredAMFI: false))
        precondition(allowCalls == 1)
    }
}
