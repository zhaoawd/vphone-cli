import Foundation

/// Coordinates live AMFI admission checks at VM launch entry points.
///
/// Concurrent launches of the same backend and bundle version share one in-flight
/// probe and, when AMFI refuses `vphone-vm`, one root-helper re-admission and
/// follow-up confirmation probe. Non-AMFI failures preserve their original
/// details without calling the helper. Launches respect the user's Skip choice.
@MainActor
final class VPhoneLaunchpadLaunchAdmission {
    struct ProbeResult: Sendable, Equatable {
        let succeeded: Bool
        let lines: [String]

        var isAMFIBlocked: Bool {
            // Warnings may precede the CLI diagnostic. Later lines can be
            // output from a failed child, including its own error messages.
            let diagnostic = lines.first { $0.hasPrefix("Error: ") || $0.hasPrefix("error: ") }
            let message = diagnostic.map { String($0.dropFirst("Error: ".count)) } ?? lines.first
            return message == "AMFI blocked vphone-vm"
                || message == "AMFI blocked vphone-vm, so the VM could not start."
        }

        var failureDetail: String {
            let joined = lines.joined(separator: "\n")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !joined.isEmpty else {
                return String(localized: "Preflight failed")
            }
            return joined.hasPrefix("Error: ") ? String(joined.dropFirst("Error: ".count)) : joined
        }
    }

    enum Outcome: Sendable, Equatable {
        case passed(recoveredAMFI: Bool)
        case failed(detail: String)
    }

    let fullChecks = VPhoneLaunchpadSharedChecks<Void>()
    private let pv3Checks = VPhoneLaunchpadSharedChecks<Outcome>()
    private let hypervisorChecks = VPhoneLaunchpadSharedChecks<Outcome>()
    private var generations: [String: UInt64] = [:]

    func generation(for version: String) -> UInt64 {
        generations[version, default: 0]
    }

    /// A failed VM exit invalidates both kinds of in-flight work. Callers
    /// already resumed, or still checking host policy, compare generations.
    func invalidate(_ version: String) {
        generations[version, default: 0] &+= 1
        fullChecks.invalidate(version)
        pv3Checks.invalidate(version)
        hypervisorChecks.invalidate(version)
    }

    func isChecking(_ version: String) -> Bool {
        pv3Checks.isChecking(version) || hypervisorChecks.isChecking(version)
    }

    /// Only PV=3 checks may request helper admission for `vphone-vm`.
    ///
    /// Cancelling the caller's task wakes that caller immediately with
    /// `CancellationError` while allowing other concurrent waiters on the same
    /// version to finish.
    func ensureAdmitted(
        version: String,
        usesPV3: Bool = true,
        isAccepted: Bool,
        probe: @escaping @MainActor (_ isConfirmation: Bool) async throws -> ProbeResult,
        requireHostReady: @escaping @MainActor () async throws -> Void,
        allowVirtualMachine: @escaping @MainActor () async throws -> Void,
        onComplete: @escaping @MainActor (Outcome) -> Void = { _ in },
    ) async throws -> Outcome {
        try Task.checkCancellation()
        if isAccepted {
            return .passed(recoveredAMFI: false)
        }

        let checks = usesPV3 ? pv3Checks : hypervisorChecks
        return try await checks.run(version) {
            let outcome = await Self.evaluate(
                usesPV3: usesPV3,
                probe: probe,
                requireHostReady: requireHostReady,
                allowVirtualMachine: allowVirtualMachine,
            )
            if !Task.isCancelled {
                onComplete(outcome)
            }
            return outcome
        }
    }

    private static func evaluate(
        usesPV3: Bool,
        probe: @MainActor (_ isConfirmation: Bool) async throws -> ProbeResult,
        requireHostReady: @MainActor () async throws -> Void,
        allowVirtualMachine: @MainActor () async throws -> Void,
    ) async -> Outcome {
        do {
            let initial = try await probe(false)
            if initial.succeeded {
                return .passed(recoveredAMFI: false)
            }
            guard usesPV3, initial.isAMFIBlocked else {
                return .failed(detail: initial.failureDetail)
            }
            try Task.checkCancellation()
            try await requireHostReady()
            try Task.checkCancellation()
            try await allowVirtualMachine()
            try Task.checkCancellation()
            let confirmed = try await probe(true)
            if confirmed.succeeded {
                return .passed(recoveredAMFI: true)
            }
            return .failed(detail: confirmed.failureDetail)
        } catch {
            return .failed(detail: error.localizedDescription)
        }
    }
}

/// Each caller owns one wait. The last cancellation withdraws the shared work.
@MainActor
final class VPhoneLaunchpadSharedChecks<Value: Sendable> {
    private final class Entry {
        var task: Task<Void, Never>?
        var waiters: [UUID: CheckedContinuation<Value, Error>] = [:]
    }

    private var entries: [String: Entry] = [:]

    func isChecking(_ version: String) -> Bool {
        entries[version] != nil
    }

    func invalidate(_ version: String) {
        guard let entry = entries.removeValue(forKey: version) else { return }
        entry.task?.cancel()
        for waiter in entry.waiters.values {
            waiter.resume(throwing: CancellationError())
        }
        entry.waiters.removeAll()
    }

    func run(_ version: String, operation: @escaping @MainActor () async -> Value) async throws -> Value {
        try Task.checkCancellation()
        let id = UUID()
        let value: Value = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                guard !Task.isCancelled else {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                if let entry = entries[version] {
                    entry.waiters[id] = continuation
                    return
                }
                let entry = Entry()
                entry.waiters[id] = continuation
                entries[version] = entry
                entry.task = Task {
                    guard !Task.isCancelled else { return }
                    let result = await operation()
                    guard entries[version] === entry else { return }
                    entries[version] = nil
                    for waiter in entry.waiters.values {
                        waiter.resume(returning: result)
                    }
                    entry.waiters.removeAll()
                }
            }
        } onCancel: {
            Task { @MainActor in
                guard let entry = self.entries[version],
                      let waiter = entry.waiters.removeValue(forKey: id)
                else { return }
                if entry.waiters.isEmpty {
                    self.invalidate(version)
                }
                waiter.resume(throwing: CancellationError())
            }
        }
        try Task.checkCancellation()
        return value
    }
}
