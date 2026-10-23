import Darwin
import Foundation

// MARK: - Snapshot

/// One saved disk snapshot of a machine, in `<machine>/Snapshots/<name>/`.
public struct VPhoneMachineSnapshot: Equatable, Sendable {
    public let name: String
    public let created: Date
    public let note: String?
    /// The state files copied into the snapshot, by their names in the
    /// machine folder.
    public let files: [String]
    /// State files the machine did not have when the snapshot was taken.
    /// Revert removes them, so the restored set describes the same moment.
    public let absentFiles: [String]

    fileprivate struct Metadata: Codable {
        let created: Date
        let note: String?
        let files: [String]
        let absentFiles: [String]

        enum CodingKeys: String, CodingKey {
            case created = "Created"
            case note = "Note"
            case files = "Files"
            case absentFiles = "AbsentFiles"
        }
    }

    fileprivate init(_ metadata: Metadata, name: String) {
        self.name = name
        created = metadata.created
        note = metadata.note
        files = metadata.files
        absentFiles = metadata.absentFiles
    }
}

// MARK: - Snapshots

/// Machine disk snapshots: APFS clones of the files that describe the guest,
/// taken and put back only while the machine is stopped.
public enum VPhoneMachineSnapshots {
    public static let directoryName = "Snapshots"
    public static let metadataFileName = "Snapshot.plist"
    public static let revertJournalFileName = "SnapshotRevertJournal.plist"
    public static let optionalStateFileNames = ["PatchReceipt.plist", "restore-info.json"]

    struct RevertJournal: Codable, Equatable {
        let snapshotName: String
        let files: [String]
        let absentFiles: [String]
        let existedBeforeRevert: [String]
        // Missing fields describe legacy journals, which need conservative qualification.
        var version: Int? = nil
        var phase: RevertPhase? = nil
        var originals: [String: FileIdentity]? = nil
        var candidates: [String: FileIdentity]? = nil
    }

    enum RevertPhase: String, Codable { case reverting, committed, rolledBack }

    struct FileIdentity: Codable, Equatable {
        let device: Int32
        let inode: UInt64
        let size: Int64
        let modifiedSeconds: Int
        let modifiedNanoseconds: Int

        static func read(_ url: URL) throws -> Self? {
            var info = stat()
            guard lstat(url.path, &info) == 0 else {
                if errno == ENOENT { return nil }
                throw VPhoneMachineSnapshotError.failed(path: url.path, reason: currentErrorText())
            }
            guard info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1 else {
                throw VPhoneMachineSnapshotError.failed(path: url.path, reason: "Expected a private regular state file")
            }
            return Self(device: info.st_dev, inode: info.st_ino, size: info.st_size,
                        modifiedSeconds: info.st_mtimespec.tv_sec, modifiedNanoseconds: info.st_mtimespec.tv_nsec)
        }
    }

    public static func directory(of bundle: VPhoneBundle) -> URL {
        bundle.url.appendingPathComponent(directoryName, isDirectory: true)
    }

    // MARK: Names

    public static func requireValidName(_ name: String) throws {
        guard !name.isEmpty,
              !name.contains("/"),
              !name.hasPrefix("."),
              VPhoneVirtualMachineManifest.isPlainFileName(name)
        else {
            throw VPhoneMachineSnapshotError.invalidName(name)
        }
    }

    public static func folder(named name: String, of bundle: VPhoneBundle) throws -> URL {
        try requireValidName(name)
        let folder = directory(of: bundle).appendingPathComponent(name, isDirectory: true)
        guard isDirectory(folder) else {
            throw VPhoneMachineSnapshotError.notFound(machine: bundle.name, name: name)
        }
        return folder
    }

    // MARK: List

    public static func list(of bundle: VPhoneBundle) throws -> [VPhoneMachineSnapshot] {
        let root = directory(of: bundle)
        let fm = FileManager.default
        guard fm.fileExists(atPath: root.path) else { return [] }
        let names = try fm.contentsOfDirectory(atPath: root.path)
        return names
            .filter { !$0.hasPrefix(".") }
            .compactMap { try? readMetadata(named: $0, in: root) }
            .sorted { ($0.created, $0.name) < ($1.created, $1.name) }
    }

    public static func snapshot(named name: String, of bundle: VPhoneBundle) throws -> VPhoneMachineSnapshot {
        _ = try folder(named: name, of: bundle)
        return try readMetadata(named: name, in: directory(of: bundle))
    }

    // MARK: Create

    @discardableResult
    public static func create(
        _ name: String,
        note: String? = nil,
        of bundle: VPhoneBundle,
        now: Date = Date()
    ) throws -> VPhoneMachineSnapshot {
        try create(name, note: note, of: bundle, now: now, afterClone: nil)
    }

    @discardableResult
    static func create(
        _ name: String,
        note: String? = nil,
        of bundle: VPhoneBundle,
        now: Date = Date(),
        afterClone: (() throws -> Void)?
    ) throws -> VPhoneMachineSnapshot {
        try requireValidName(name)
        let root = directory(of: bundle)
        let destination = root.appendingPathComponent(name, isDirectory: true)
        if FileManager.default.fileExists(atPath: destination.path) {
            throw VPhoneMachineSnapshotError.alreadyExists(machine: bundle.name, name: name)
        }
        defer { VPhoneVMLock.removeRecord(directory: bundle.url, operation: VPhoneVMOperation.snapshot) }
        return try VPhoneBundleGuard.withBundleLock(
            directory: bundle.url, operation: VPhoneVMOperation.snapshot
        ) { _ in
            try VPhoneBundleActivity.requireStopped(bundle)
            try recoverLocked(of: bundle)
            if FileManager.default.fileExists(atPath: destination.path) {
                throw VPhoneMachineSnapshotError.alreadyExists(machine: bundle.name, name: name)
            }
            try VPhoneBundleActivity.requireStopped(bundle)
            try requireValidStateNames(bundle)
            let stateBefore = try VPhoneBundleActivity.stateSignature(of: bundle)

            var files: [String] = []
            var absent: [String] = []
            for file in VPhoneBundleActivity.stateFileNames(of: bundle) {
                guard isRegularFile(bundle.url.appendingPathComponent(file)) else {
                    throw VPhoneMachineSnapshotError.missingStateFile(machine: bundle.name, file: file)
                }
                files.append(file)
            }
            for file in optionalStateFileNames {
                if isRegularFile(bundle.url.appendingPathComponent(file)) {
                    files.append(file)
                } else {
                    absent.append(file)
                }
            }

            let fm = FileManager.default
            try fm.createDirectory(at: root, withIntermediateDirectories: true)
            let staging = root.appendingPathComponent(".creating-\(UUID().uuidString)", isDirectory: true)
            try fm.createDirectory(at: staging, withIntermediateDirectories: false)
            do {
                for file in files {
                    try cloneFile(
                        bundle.url.appendingPathComponent(file),
                        to: staging.appendingPathComponent(file)
                    )
                }
                let metadata = VPhoneMachineSnapshot.Metadata(
                    created: now,
                    note: note.flatMap { $0.isEmpty ? nil : $0 },
                    files: files,
                    absentFiles: absent
                )
                let encoder = PropertyListEncoder()
                encoder.outputFormat = .xml
                try encoder.encode(metadata).write(to: staging.appendingPathComponent(metadataFileName))
                try afterClone?()
                try VPhoneBundleActivity.requireStopped(bundle)
                guard try VPhoneBundleActivity.stateSignature(of: bundle) == stateBefore else {
                    throw VPhoneBundleActivityError.stateChanged(name: bundle.name)
                }
                guard renamex_np(staging.path, destination.path, UInt32(RENAME_EXCL)) == 0 else {
                    if errno == EEXIST {
                        throw VPhoneMachineSnapshotError.alreadyExists(machine: bundle.name, name: name)
                    }
                    throw VPhoneMachineSnapshotError.failed(path: destination.path, reason: currentErrorText())
                }
                return VPhoneMachineSnapshot(metadata, name: name)
            } catch {
                try? fm.removeItem(at: staging)
                removeIfEmpty(root)
                throw error
            }
        }
    }

    // MARK: Revert

    @discardableResult
    public static func revert(to name: String, of bundle: VPhoneBundle) throws -> VPhoneMachineSnapshot {
        try revert(to: name, of: bundle, afterStageClone: nil, afterMoveAside: nil)
    }

    @discardableResult
    static func revert(
        to name: String,
        of bundle: VPhoneBundle,
        afterStageClone: (() throws -> Void)? = nil,
        afterMoveAside: ((String) throws -> Void)? = nil,
        afterCommit: ((URL) throws -> Void)? = nil,
        beforeCleanup: ((URL) throws -> Void)? = nil
    ) throws -> VPhoneMachineSnapshot {
        defer { VPhoneVMLock.removeRecord(directory: bundle.url, operation: VPhoneVMOperation.snapshot) }
        return try VPhoneBundleGuard.withBundleLock(
            directory: bundle.url, operation: VPhoneVMOperation.snapshot
        ) { _ in
            try VPhoneBundleActivity.requireStopped(bundle)
            try recoverLocked(of: bundle)
            let snapshot = try Self.snapshot(named: name, of: bundle)
            let source = directory(of: bundle).appendingPathComponent(name, isDirectory: true)
            try requireValidFileLists(of: snapshot, bundle: bundle)
            try VPhoneBundleActivity.requireStopped(bundle)
            let stateBefore = try VPhoneBundleActivity.stateSignature(of: bundle)

            let fm = FileManager.default
            let staging = bundle.url.appendingPathComponent(".snapshot-revert-\(UUID().uuidString)", isDirectory: true)
            try fm.createDirectory(at: staging, withIntermediateDirectories: false)
            var transactionStarted = false
            defer {
                // A journal is a recovery barrier, including when synchronization fails.
                if !transactionStarted, !exists(staging.appendingPathComponent(revertJournalFileName)) {
                    try? fm.removeItem(at: staging)
                }
            }

            for file in snapshot.files {
                let from = source.appendingPathComponent(file)
                guard isRegularFile(from) else {
                    throw VPhoneMachineSnapshotError.damaged(
                        name: name,
                        reason: "\(file) is missing from the snapshot"
                    )
                }
                try cloneFile(from, to: staging.appendingPathComponent(file))
            }
            try afterStageClone?()
            try VPhoneBundleActivity.requireStopped(bundle)
            guard try VPhoneBundleActivity.stateSignature(of: bundle) == stateBefore else {
                throw VPhoneBundleActivityError.stateChanged(name: bundle.name)
            }
            transactionStarted = true
            try replaceLiveFiles(with: snapshot, staged: staging, in: bundle, afterMoveAside: afterMoveAside)
            try afterCommit?(staging)
            VPhoneMachineBinding.reconcileAfterSnapshotRevert(machine: bundle.url, snapshot: name)
            try finishCleanup(staging, bundle: bundle, beforeCleanup: beforeCleanup)
            return snapshot
        }
    }

    /// Recovers any interrupted `.snapshot-revert-*` transaction in `bundle`,
    /// restoring the pre-revert live file set before removing the staging folder.
    public static func recover(of bundle: VPhoneBundle) throws {
        defer { VPhoneVMLock.removeRecord(directory: bundle.url, operation: VPhoneVMOperation.snapshot) }
        try VPhoneBundleGuard.withBundleLock(
            directory: bundle.url, operation: VPhoneVMOperation.snapshot
        ) { _ in
            try VPhoneBundleActivity.requireStopped(bundle)
            try recoverLocked(of: bundle)
        }
    }

    private static func recoverLocked(of bundle: VPhoneBundle) throws {
        let fm = FileManager.default
        for entry in try fm.contentsOfDirectory(atPath: bundle.url.path).sorted()
            where entry.hasPrefix(".snapshot-revert-") {
            let staging = bundle.url.appendingPathComponent(entry, isDirectory: true)
            guard isDirectory(staging) else {
                throw VPhoneMachineSnapshotError.failed(path: staging.path, reason: "Invalid snapshot transaction directory")
            }
            if !exists(staging.appendingPathComponent(revertJournalFileName)) {
                // No journal means either no live writes began, or durable cleanup began.
                try fm.removeItem(at: staging)
                continue
            }
            try recoverTransaction(staging, bundle: bundle)
        }
    }

    private static func recoverTransaction(_ staging: URL, bundle: VPhoneBundle) throws {
        let journalURL = staging.appendingPathComponent(revertJournalFileName)
        let fd = open(journalURL.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw VPhoneMachineSnapshotError.failed(path: journalURL.path, reason: currentErrorText()) }
        let input = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? input.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1,
              info.st_size > 0, info.st_size <= 1 << 20 else {
            throw VPhoneMachineSnapshotError.failed(path: journalURL.path, reason: "Invalid snapshot journal file")
        }
        let journalBefore = try VPhoneTransferSource.file(journalURL)
        let named = try FileIdentity.read(journalURL)
        guard named?.device == info.st_dev, named?.inode == info.st_ino else {
            throw VPhoneMachineSnapshotError.failed(path: journalURL.path, reason: "Snapshot journal was replaced before read")
        }
        let data = try input.read(upToCount: (1 << 20) + 1) ?? Data()
        guard data.count == info.st_size, try VPhoneTransferSource.file(journalURL) == journalBefore else {
            throw VPhoneMachineSnapshotError.failed(path: journalURL.path, reason: "Snapshot journal changed during read")
        }
        var journal: RevertJournal
        do { journal = try PropertyListDecoder().decode(RevertJournal.self, from: data) }
        catch {
            throw VPhoneMachineSnapshotError.revertIncomplete(machine: bundle.name,
                reason: "unreadable \(revertJournalFileName)", files: VPhoneBundleActivity.stateFileNames(of: bundle))
        }
        try validateJournal(journal, bundle: bundle)
        if journal.version == nil {
            // Legacy journals lack a commit marker. Never guess that a live file
            // with no backup and no staged candidate is the original.
            var originals: [String: FileIdentity] = [:], candidates: [String: FileIdentity] = [:]
            for file in journal.files + journal.absentFiles {
                let live = try FileIdentity.read(bundle.url.appendingPathComponent(file))
                let aside = try FileIdentity.read(staging.appendingPathComponent("old-" + file))
                let candidate = try FileIdentity.read(staging.appendingPathComponent(file))
                if journal.existedBeforeRevert.contains(file) {
                    guard let original = aside ?? (candidate != nil || journal.absentFiles.contains(file) ? live : nil) else {
                        throw VPhoneMachineSnapshotError.revertIncomplete(machine: bundle.name,
                            reason: "Legacy journal has an ambiguous missing backup", files: [file])
                    }
                    originals[file] = original
                }
                if journal.files.contains(file) {
                    guard let candidate = candidate ?? (aside != nil ? live : nil) else {
                        throw VPhoneMachineSnapshotError.revertIncomplete(machine: bundle.name,
                            reason: "Legacy journal has no identifiable candidate", files: [file])
                    }
                    candidates[file] = candidate
                }
            }
            journal.version = 1; journal.phase = .reverting
            journal.originals = originals; journal.candidates = candidates
            try validateRecoveryFiles(journal, staging: staging, bundle: bundle)
            // Persist identities before any recovery rename, so recovery itself is resumable.
            try saveJournal(journal, in: staging)
        }
        try validateRecoveryFiles(journal, staging: staging, bundle: bundle)
        if journal.phase == .reverting {
            for file in (journal.files + journal.absentFiles).reversed() {
                let live = bundle.url.appendingPathComponent(file)
                let aside = staging.appendingPathComponent("old-" + file)
                if let original = journal.originals?[file] {
                    if try FileIdentity.read(live) != original {
                        guard rename(aside.path, live.path) == 0 else {
                            throw VPhoneMachineSnapshotError.failed(path: live.path, reason: currentErrorText())
                        }
                    }
                } else if exists(live), unlink(live.path) != 0 {
                    throw VPhoneMachineSnapshotError.failed(path: live.path, reason: currentErrorText())
                }
                try syncDirectory(bundle.url)
                try syncDirectory(staging)
            }
            journal.phase = .rolledBack
            try saveJournal(journal, in: staging)
        } else if journal.phase == .committed {
            VPhoneMachineBinding.reconcileAfterSnapshotRevert(machine: bundle.url, snapshot: journal.snapshotName)
        }
        try finishCleanup(staging, bundle: bundle)
    }

    private static func validateJournal(_ journal: RevertJournal, bundle: VPhoneBundle) throws {
        try requireValidName(journal.snapshotName)
        try requireValidLists(files: journal.files, absent: journal.absentFiles, bundle: bundle, name: journal.snapshotName)
        let existed = Set(journal.existedBeforeRevert)
        guard existed.count == journal.existedBeforeRevert.count,
              existed.isSubset(of: Set(journal.files + journal.absentFiles)),
              (journal.version == nil && journal.phase == nil && journal.originals == nil && journal.candidates == nil)
                || (journal.version == 1 && journal.phase != nil && journal.originals != nil && journal.candidates != nil
                    && Set(journal.originals!.keys) == existed && Set(journal.candidates!.keys) == Set(journal.files)) else {
            throw VPhoneMachineSnapshotError.damaged(name: journal.snapshotName, reason: "Invalid snapshot recovery journal")
        }
    }

    /// Check the entire set before recovery modifies its first member.
    private static func validateRecoveryFiles(_ journal: RevertJournal, staging: URL, bundle: VPhoneBundle) throws {
        for file in journal.files + journal.absentFiles {
            let live = try FileIdentity.read(bundle.url.appendingPathComponent(file))
            let aside = try FileIdentity.read(staging.appendingPathComponent("old-" + file))
            let original = journal.originals?[file], candidate = journal.candidates?[file]
            let valid: Bool
            switch journal.phase {
            case .committed: valid = live == candidate
            case .rolledBack: valid = live == original
            case .reverting:
                if let original {
                    valid = (aside == original && (live == nil || live == candidate)) || (aside == nil && live == original)
                } else {
                    valid = aside == nil && (live == nil || live == candidate)
                }
            case nil: valid = false
            }
            guard valid else {
                throw VPhoneMachineSnapshotError.revertIncomplete(machine: bundle.name,
                    reason: "State file does not match the snapshot journal", files: [file])
            }
        }
    }

    private static func replaceLiveFiles(
        with snapshot: VPhoneMachineSnapshot,
        staged staging: URL,
        in bundle: VPhoneBundle,
        afterMoveAside: ((String) throws -> Void)?
    ) throws {
        let allFiles = snapshot.files + snapshot.absentFiles
        var originals: [String: FileIdentity] = [:], candidates: [String: FileIdentity] = [:]
        for file in allFiles {
            let live = bundle.url.appendingPathComponent(file)
            originals[file] = try FileIdentity.read(live)
            if originals[file] != nil { try syncFile(live) }
        }
        for file in snapshot.files {
            let candidate = staging.appendingPathComponent(file)
            candidates[file] = try FileIdentity.read(candidate)
            try syncFile(candidate)
        }
        var journal = RevertJournal(snapshotName: snapshot.name, files: snapshot.files,
            absentFiles: snapshot.absentFiles, existedBeforeRevert: allFiles.filter { originals[$0] != nil },
            version: 1, phase: .reverting, originals: originals, candidates: candidates)
        try validateJournal(journal, bundle: bundle)
        try saveJournal(journal, in: staging)
        try syncDirectory(bundle.url)
        do {
            for file in allFiles {
                let live = bundle.url.appendingPathComponent(file)
                if originals[file] != nil {
                    guard rename(live.path, staging.appendingPathComponent("old-" + file).path) == 0 else {
                        throw VPhoneMachineSnapshotError.failed(path: live.path, reason: currentErrorText())
                    }
                    try syncDirectory(bundle.url); try syncDirectory(staging)
                }
                if candidates[file] != nil {
                    guard rename(staging.appendingPathComponent(file).path, live.path) == 0 else {
                        throw VPhoneMachineSnapshotError.failed(path: live.path, reason: currentErrorText())
                    }
                }
                try syncDirectory(bundle.url); try syncDirectory(staging)
                try afterMoveAside?(file)
            }
            journal.phase = .committed
            try validateRecoveryFiles(journal, staging: staging, bundle: bundle)
            try saveJournal(journal, in: staging)
        } catch {
            do { try recoverTransaction(staging, bundle: bundle) }
            catch let recoveryError {
                throw VPhoneMachineSnapshotError.revertIncomplete(machine: bundle.name,
                    reason: "\(recoveryError)", files: allFiles)
            }
            throw error
        }
    }

    private static func saveJournal(_ journal: RevertJournal, in staging: URL) throws {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .xml
        let path = staging.appendingPathComponent(revertJournalFileName)
        try encoder.encode(journal).write(to: path, options: .atomic)
        try syncFile(path)
        try syncDirectory(staging)
    }

    private static func finishCleanup(_ staging: URL, bundle: VPhoneBundle,
                                      beforeCleanup: ((URL) throws -> Void)? = nil) throws {
        try syncDirectory(bundle.url)
        // Remove the recovery barrier durably BEFORE deleting any retained file.
        // A partial recursive deletion can then never be mistaken for a rollback.
        let journal = staging.appendingPathComponent(revertJournalFileName)
        guard unlink(journal.path) == 0 else {
            throw VPhoneMachineSnapshotError.failed(path: journal.path, reason: currentErrorText())
        }
        try syncDirectory(staging)
        try beforeCleanup?(staging)
        try FileManager.default.removeItem(at: staging)
        try syncDirectory(bundle.url)
    }

    private static func syncFile(_ url: URL) throws {
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { close(fd) }
        guard fsync(fd) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    }

    private static func syncDirectory(_ url: URL) throws {
        let fd = open(url.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { close(fd) }
        guard fsync(fd) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    }

    private static func exists(_ url: URL) -> Bool {
        var info = stat()
        return lstat(url.path, &info) == 0
    }

    // MARK: Delete

    public static func delete(_ name: String, of bundle: VPhoneBundle) throws {
        try FileManager.default.removeItem(at: folder(named: name, of: bundle))
        removeIfEmpty(directory(of: bundle))
    }

    // MARK: - Files

    private static func readMetadata(named name: String, in root: URL) throws -> VPhoneMachineSnapshot {
        let url = root.appendingPathComponent(name).appendingPathComponent(metadataFileName)
        do {
            let metadata = try PropertyListDecoder().decode(VPhoneMachineSnapshot.Metadata.self, from: Data(contentsOf: url))
            return VPhoneMachineSnapshot(metadata, name: name)
        } catch {
            throw VPhoneMachineSnapshotError.damaged(name: name, reason: "\(metadataFileName) is unreadable")
        }
    }

    private static func requireValidFileLists(of snapshot: VPhoneMachineSnapshot, bundle: VPhoneBundle) throws {
        try requireValidLists(files: snapshot.files, absent: snapshot.absentFiles, bundle: bundle, name: snapshot.name)
    }

    private static func requireValidStateNames(_ bundle: VPhoneBundle) throws {
        let names = VPhoneBundleActivity.stateFileNames(of: bundle) + optionalStateFileNames
        guard names.allSatisfy(VPhoneVirtualMachineManifest.isPlainFileName),
              names.allSatisfy({ VPhoneVirtualMachineManifest.isPlainFileName("old-" + $0) }),
              !names.contains(revertJournalFileName), Set(names).count == names.count,
              Set(names).isDisjoint(with: Set(names.map { "old-" + $0 })) else {
            throw VPhoneMachineSnapshotError.damaged(name: bundle.name, reason: "Invalid snapshot state filenames")
        }
    }

    private static func requireValidLists(files: [String], absent: [String], bundle: VPhoneBundle, name: String) throws {
        func damaged(_ reason: String) -> VPhoneMachineSnapshotError {
            .damaged(name: name, reason: reason)
        }
        try requireValidStateNames(bundle)
        let required = VPhoneBundleActivity.stateFileNames(of: bundle)
        let known = Set(required + optionalStateFileNames)
        let listed = files + absent
        if let unknown = listed.first(where: { !known.contains($0) }) {
            throw damaged("it names '\(unknown)', which is not a state file")
        }
        if let missing = required.first(where: { !files.contains($0) }) {
            throw damaged("it does not hold \(missing), which must be restored with the other state files")
        }
        if let both = files.first(where: { absent.contains($0) }) {
            throw damaged("it lists \(both) as both captured and absent")
        }
        if Set(listed).count != listed.count {
            throw damaged("it lists a state file more than once")
        }
    }

    private static func cloneFile(_ source: URL, to destination: URL) throws {
        guard clonefile(source.path, destination.path, UInt32(CLONE_NOFOLLOW)) == 0 else {
            let code = errno
            if code == ENOTSUP || code == EXDEV {
                throw VPhoneMachineSnapshotError.notCloneable(path: source.path)
            }
            throw VPhoneMachineSnapshotError.failed(path: source.path, reason: String(cString: strerror(code)))
        }
    }

    private static func isRegularFile(_ url: URL) -> Bool {
        VPhoneVirtualMachineManifest.fileKind(at: url) == .regularFile
    }

    private static func isDirectory(_ url: URL) -> Bool {
        var info = stat()
        return lstat(url.path, &info) == 0 && info.st_mode & S_IFMT == S_IFDIR
    }

    private static func removeIfEmpty(_ url: URL) {
        rmdir(url.path)
    }

    private static func currentErrorText() -> String {
        String(cString: strerror(errno))
    }
}

// MARK: - Error

public enum VPhoneMachineSnapshotError: Error, Equatable {
    case invalidName(String)
    case alreadyExists(machine: String, name: String)
    case notFound(machine: String, name: String)
    case missingStateFile(machine: String, file: String)
    case notCloneable(path: String)
    case damaged(name: String, reason: String)
    case failed(path: String, reason: String)
    case revertIncomplete(machine: String, reason: String, files: [String])
}

extension VPhoneMachineSnapshotError: CustomStringConvertible, LocalizedError {
    public var description: String {
        switch self {
        case let .invalidName(name):
            "Invalid snapshot name '\(name)'. Use a name that is not empty, has no '/', and does not start with '.'."
        case let .alreadyExists(machine, name):
            "VM '\(machine)' already has a snapshot named '\(name)'. Choose a different name."
        case let .notFound(machine, name):
            "VM '\(machine)' has no snapshot named '\(name)'. List them with vm snapshot list."
        case let .missingStateFile(machine, file):
            "VM '\(machine)' has no \(file) yet. Boot it once, then take the snapshot."
        case let .notCloneable(path):
            "Cannot clone \(path): snapshots need the VM on an APFS volume, and a full copy is not made."
        case let .damaged(name, reason):
            "Snapshot '\(name)' is damaged: \(reason). Delete it."
        case let .failed(path, reason):
            "Snapshot operation failed at \(path): \(reason)."
        case let .revertIncomplete(machine, reason, files):
            "Reverting VM '\(machine)' failed (\(reason)), and its previous "
                + "\(files.joined(separator: ", ")) could not be put back. Its state files may be "
                + "inconsistent: revert to a snapshot again before starting it."
        }
    }

    public var errorDescription: String? {
        description
    }
}
