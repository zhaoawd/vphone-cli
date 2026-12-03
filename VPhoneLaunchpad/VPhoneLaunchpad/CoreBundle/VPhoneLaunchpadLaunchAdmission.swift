import Foundation

/// Coordinates live AMFI admission checks at VM launch entry points.
///
/// Concurrent launches bound to the same bundle version share one in-flight
/// probe and, when AMFI refuses `vphone-vm`, one root-helper re-admission and
/// follow-up confirmation probe. Non-AMFI failures preserve their original
/// details without calling the helper, and accepted (`Skip`) versions keep
/// their existing bypass semantics.
@MainActor
final class VPhoneLaunchpadLaunchAdmission {
    struct ProbeResult: Sendable, Equatable {
        let succeeded: Bool
        let lines: [String]

        var isAMFIBlocked: Bool {
            lines.contains(where: Self.isAMFIBlockedLine)
        }

        var failureDetail: String {
            let joined = lines.joined(separator: "\n")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !joined.isEmpty else {
                return String(localized: "Preflight failed")
            }
            return joined.replacingOccurrences(of: "Error: ", with: "")
        }

        static func isAMFIBlockedLine(_ line: String) -> Bool {
            line.hasPrefix("Error: AMFI blocked vphone-vm")
                || line.hasPrefix("error: AMFI blocked vphone-vm")
                || line.hasPrefix("AMFI blocked vphone-vm")
        }
    }

    enum Outcome: Sendable, Equatable {
        case passed(recoveredAMFI: Bool)
        case failed(detail: String)
    }

    private let checks = VPhoneLaunchpadSharedChecks<Outcome>()

    func isChecking(_ version: String) -> Bool {
        checks.isChecking(version)
    }

    /// Verifies that `version` is currently admitted to launch `vphone-vm`,
    /// sharing any in-flight check for the same version.
    ///
    /// Cancelling the caller's task wakes that caller immediately with
    /// `CancellationError` while allowing other concurrent waiters on the same
    /// version to finish.
    func ensureAdmitted(
        version: String,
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

        return try await checks.run(version) {
            let outcome = await Self.evaluate(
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
        probe: @MainActor (_ isConfirmation: Bool) async throws -> ProbeResult,
        requireHostReady: @MainActor () async throws -> Void,
        allowVirtualMachine: @MainActor () async throws -> Void,
    ) async -> Outcome {
        do {
            let initial = try await probe(false)
            if initial.succeeded {
                return .passed(recoveredAMFI: false)
            }
            guard initial.isAMFIBlocked else {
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
                    self.entries[version] = nil
                    entry.task?.cancel()
                }
                waiter.resume(throwing: CancellationError())
            }
        }
        try Task.checkCancellation()
        return value
    }
}
