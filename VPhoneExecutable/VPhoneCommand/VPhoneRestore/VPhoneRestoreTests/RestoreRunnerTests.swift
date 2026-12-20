import Darwin
import Foundation
import Testing
@testable import VPhoneRestore

/// The only tests here that really call `vphone_restore_run`.
///
/// Every case below is one the C bridge rejects in its own argument checks,
/// BEFORE `vphone_drive_idevicerestore` — so no USB is opened, nothing is sent
/// to Apple, and no device is needed. What they prove is the plumbing: that the
/// C strings survive the call, that the log callback reaches a Swift closure
/// through `void *context`, and that a result code becomes the right typed
/// error. None of them says a real restore works; that needs a phone in DFU.
///
/// `.serialized` for two reasons. The bridge allows one restore per process and
/// answers a second with `VPHONE_RESTORE_E_BUSY`, and it redirects the
/// process's `stdout` into itself while it runs — so anything else printing
/// during that window arrives at the log callback instead of on the terminal.
/// The window is a few milliseconds per case; it is still why these are not
/// spread through the other suites.
@Suite(.serialized)
struct RestoreRunnerTests {
    typealias Scope = VPhoneUSBSocketScope

    // MARK: - Fixtures

    /// Thread-safe, because the callbacks come off idevicerestore's worker
    /// threads and `@Sendable` is not a suggestion.
    private final class Collector: @unchecked Sendable {
        private let lock = NSLock()
        private var events: [VPhoneRestoreEvent] = []

        func record(_ event: VPhoneRestoreEvent) {
            lock.lock()
            defer { lock.unlock() }
            events.append(event)
        }

        var messages: [String] {
            lock.lock()
            defer { lock.unlock() }
            return events.compactMap { event in
                if case let .log(_, message) = event {
                    return message
                }
                return nil
            }
        }

        var errorMessages: [String] {
            lock.lock()
            defer { lock.unlock() }
            return events.compactMap { event in
                if case let .log(level, message) = event, level == .error {
                    return message
                }
                return nil
            }
        }
    }

    @discardableResult
    private func withTemporaryDirectory<R>(_ body: (URL) throws -> R) throws -> R {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("vphone-runner-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        return try body(root)
    }

    func withListener<T>(at url: URL, _ body: (Int32) throws -> T) throws -> T {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = url.path.utf8CString
        try #require(bytes.count <= MemoryLayout.size(ofValue: address.sun_path))
        withUnsafeMutableBytes(of: &address.sun_path) { buffer in
            for (index, byte) in bytes.enumerated() {
                buffer[index] = UInt8(bitPattern: byte)
            }
        }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        try #require(fd >= 0)
        defer { close(fd) }
        let result = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        try #require(result == 0)
        try #require(Darwin.listen(fd, 8) == 0)
        return try body(fd)
    }

    private func environment(_ name: String) -> String? {
        getenv(name).map { String(cString: $0) }
    }

    // MARK: - Direct RestoreRamDisk

    @Test func `direct restore requires a nonzero ECID before entering the C bridge`() {
        let vm = URL(fileURLWithPath: "/nonexistent/vphone")
        let options = VPhoneRestoreOptions(
            restoreDirectory: vm,
            usbmuxdSocketURL: Scope.usbmuxdSocketURL(in: vm),
        )
        #expect(throws: VPhoneRestoreBackendError.directRestoreRequiresECID) {
            try VPhoneRestoreRunner.run(options)
        }
    }

    @Test func `a vanished direct restore socket is rejected by the C bridge`() {
        let vm = URL(fileURLWithPath: "/nonexistent/vphone")
        let options = VPhoneRestoreOptions(
            restoreDirectory: vm,
            ecid: 1,
            usbmuxdSocketURL: Scope.usbmuxdSocketURL(in: vm),
        )
        let collector = Collector()
        #expect(throws: VPhoneRestoreBackendError.self) {
            try VPhoneRestoreRunner.run(options, onEvent: { collector.record($0) })
        }
        #expect(collector.errorMessages.contains { $0.contains("VM usbmuxd socket") })
    }

    @Test func `socket discovery handles mux only and dual endpoints and rejects stale mux`() throws {
        let vm = URL(fileURLWithPath: "/tmp/vp-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: vm, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: vm) }
        let usb = Scope.socketURL(in: vm)
        let mux = Scope.usbmuxdSocketURL(in: vm)
        let absent = try Scope.restoreSockets(in: vm)
        #expect(absent.usb == nil)
        #expect(absent.usbmuxd == nil)
        #expect(throws: VPhoneRestoreBackendError.socketUnavailable(mux)) {
            try Scope.restoreSockets(in: vm, requireDirect: true)
        }
        try withListener(at: mux) { _ in
            let direct = try Scope.restoreSockets(in: vm, requireDirect: true)
            #expect(direct.usb == nil)
            #expect(direct.usbmuxd == mux)
            #expect(throws: VPhoneRestoreBackendError.socketUnavailable(usb)) {
                try VPhoneRestoreService.recoveryProbe(ecid: 1, timeout: 0, vmDir: vm)
            }
            try withListener(at: usb) { _ in
                let dual = try Scope.restoreSockets(in: vm)
                #expect(dual.usb == usb)
                #expect(dual.usbmuxd == mux)
                #expect(throws: VPhoneRestoreBackendError.socketUnavailable(mux)) {
                    try Scope.restoreSockets(in: vm, requireDirect: true)
                }
            }
            let staleUSB = try Scope.restoreSockets(in: vm)
            #expect(staleUSB.usb == nil)
            #expect(staleUSB.usbmuxd == mux)
        }
        #expect(throws: VPhoneRestoreBackendError.socketUnavailable(mux)) {
            try Scope.restoreSockets(in: vm)
        }
        try FileManager.default.removeItem(at: mux)
        #expect(throws: VPhoneRestoreBackendError.socketUnavailable(usb)) {
            try Scope.restoreSockets(in: vm)
        }
    }

    @Test func `nested socket scopes restore the USB override and mux environment on failure`() throws {
        let vm = URL(fileURLWithPath: "/tmp/outer")
        let usb = Scope.socketURL(in: vm)
        let mux = Scope.usbmuxdSocketURL(in: vm)
        let previousUSB = environment(Scope.environmentVariable)
        let previousMux = environment(Scope.usbmuxdEnvironmentVariable)
        try Scope.withSockets(usbSocketURL: usb, usbmuxdSocketURL: mux) {
            let inner = URL(fileURLWithPath: "/tmp/inner")
            #expect(throws: VPhoneRestoreBackendError.recoveryDeviceUnreadable) {
                try Scope.withSockets(usbSocketURL: nil, usbmuxdSocketURL: inner) {
                    #expect(Scope.currentResolvedPath() == usb.path)
                    #expect(environment(Scope.usbmuxdEnvironmentVariable) == "UNIX:\(inner.path)")
                    throw VPhoneRestoreBackendError.recoveryDeviceUnreadable
                }
            }
            let tooLong = vm.appendingPathComponent(String(repeating: "x", count: 128))
            #expect(throws: VPhoneRestoreBackendError.socketUnavailable(tooLong)) {
                try Scope.withSockets(usbSocketURL: inner, usbmuxdSocketURL: tooLong) {
                    Issue.record("Entered a scope with an unusable socket path")
                }
            }
            #expect(Scope.currentResolvedPath() == usb.path)
            #expect(environment(Scope.environmentVariable) == previousUSB)
            #expect(environment(Scope.usbmuxdEnvironmentVariable) == "UNIX:\(mux.path)")
        }
        #expect(environment(Scope.environmentVariable) == previousUSB)
        #expect(environment(Scope.usbmuxdEnvironmentVariable) == previousMux)
    }

    @Test func `a long VM socket path remains addressable throughout the scope`() throws {
        try withTemporaryDirectory { root in
            let vm = root.appendingPathComponent(String(repeating: "a", count: 110), isDirectory: true)
            try FileManager.default.createDirectory(at: vm, withIntermediateDirectories: false)
            let usb = Scope.socketURL(in: vm)
            let mux = Scope.usbmuxdSocketURL(in: vm)
            let aliases = try Scope.withSockets(usbSocketURL: usb, usbmuxdSocketURL: mux) {
                let usbPath = try #require(Scope.currentResolvedPath())
                let shortUSB = URL(fileURLWithPath: usbPath)
                let address = try #require(environment(Scope.usbmuxdEnvironmentVariable))
                try #require(address.hasPrefix("UNIX:/"))
                let short = URL(fileURLWithPath: String(address.dropFirst("UNIX:".count)))
                try withListener(at: shortUSB) { _ in
                    try withListener(at: short) { _ in
                        let found = try Scope.restoreSockets(in: vm)
                        #expect(found.usb == usb)
                        #expect(found.usbmuxd == mux)
                    }
                }
                return [shortUSB, short]
            }
            for alias in aliases {
                #expect(!FileManager.default.fileExists(atPath: alias.deletingLastPathComponent().path))
            }
        }
    }

    // MARK: - Restore directory

    @Test func `an absent restore directory is rejected and reported`() throws {
        let absent = URL(fileURLWithPath: "/nonexistent/vphone/iPhone17,3_Restore")
        let collector = Collector()

        #expect(throws: VPhoneRestoreBackendError.restoreDirectoryUnusable(absent)) {
            try VPhoneRestoreRunner.run(
                VPhoneRestoreOptions(restoreDirectory: absent),
                onEvent: { collector.record($0) },
            )
        }

        // The log callback reached Swift, and the path it names is the one that
        // was passed — which is the whole `void *context` + strdup round trip.
        let errors = collector.errorMessages
        #expect(!errors.isEmpty)
        #expect(errors.contains { $0.contains("/nonexistent/vphone/iPhone17,3_Restore") })
    }

    @Test func `a file is not A restore directory`() throws {
        try withTemporaryDirectory { root in
            // This build has no libzip, so a .ipsw is refused here by name
            // rather than failing four layers down in src/ipsw.c.
            let archive = root.appendingPathComponent("iPhone17,3_Restore.ipsw")
            try Data("PK\u{03}\u{04}not really".utf8).write(to: archive)
            let collector = Collector()

            #expect(throws: VPhoneRestoreBackendError.restoreDirectoryUnusable(archive)) {
                try VPhoneRestoreRunner.run(
                    VPhoneRestoreOptions(restoreDirectory: archive),
                    onEvent: { collector.record($0) },
                )
            }
            #expect(collector.errorMessages.contains { $0.contains("not a directory") })
        }
    }

    // MARK: - Ticket

    @Test func `an offline ticket that is not A plist is rejected`() throws {
        try withTemporaryDirectory { root in
            // A real directory, so the run gets past the restore-dir checks and
            // into the offline-ticket loader — still without a device, because
            // the ticket is read before idevicerestore is started at all.
            let restoreDirectory = root.appendingPathComponent("iPhone17,3_Restore", isDirectory: true)
            try FileManager.default.createDirectory(at: restoreDirectory, withIntermediateDirectories: true)
            let ticket = root.appendingPathComponent("000000011A2B3C4D.shsh")
            try Data("this is not a property list".utf8).write(to: ticket)
            let collector = Collector()

            #expect(throws: VPhoneRestoreBackendError.ticketUnreadable(ticket)) {
                try VPhoneRestoreRunner.run(
                    VPhoneRestoreOptions(restoreDirectory: restoreDirectory, ticketPath: ticket),
                    onEvent: { collector.record($0) },
                )
            }
            #expect(collector.errorMessages.contains { $0.contains(ticket.path) })
        }
    }

    @Test func `a run without A callback is still safe`() throws {
        // The default handler discards, and the C side takes NULL for the
        // context it never uses. Nothing here may dereference it anyway.
        let absent = URL(fileURLWithPath: "/nonexistent/vphone/iPhone17,3_Restore")
        #expect(throws: VPhoneRestoreBackendError.restoreDirectoryUnusable(absent)) {
            try VPhoneRestoreRunner.run(VPhoneRestoreOptions(restoreDirectory: absent))
        }
    }

    // MARK: - The facade

    @Test func `fetching ASHSH stops at the missing restore tree`() throws {
        // `VPhoneRestoreService` finds the restore tree BEFORE it starts a run,
        // so an empty bundle never reaches idevicerestore at all.
        try withTemporaryDirectory { root in
            #expect(throws: VPhoneRestoreBackendError.noRestoreDirectory(root)) {
                try VPhoneRestoreService.fetchSHSH(vmDir: root, ecid: nil, udid: nil, out: nil)
            }
        }
    }

    @Test func `restoring stops at the missing restore tree`() throws {
        try withTemporaryDirectory { root in
            #expect(throws: VPhoneRestoreBackendError.noRestoreDirectory(root)) {
                try VPhoneRestoreService.restore(
                    vmDir: root,
                    ecid: nil,
                    udid: nil,
                    erase: true,
                    ticketPath: nil,
                )
            }
        }
    }

    @Test func `the cached SHSH notice is printed before the restore starts`() throws {
        try withTemporaryDirectory { root in
            // Python printed "[+] Using cached SHSH: …" the moment it loaded
            // the blob. Users grep for that line, so it has to survive — and it
            // has to come out even when the restore then fails.
            let restoreDirectory = root.appendingPathComponent("iPhone17,3_Restore", isDirectory: true)
            try FileManager.default.createDirectory(at: restoreDirectory, withIntermediateDirectories: true)
            let ticket = root.appendingPathComponent("000000011A2B3C4D.shsh")
            try Data("not a plist".utf8).write(to: ticket)
            let collector = Collector()

            #expect(throws: VPhoneRestoreBackendError.ticketUnreadable(ticket)) {
                try VPhoneRestoreService.restore(
                    vmDir: root,
                    ecid: 0x0000_0001_1A2B_3C4D,
                    udid: nil,
                    erase: true,
                    ticketPath: ticket,
                    onEvent: { collector.record($0) },
                )
            }
            #expect(collector.messages.contains("[+] Using cached SHSH: \(ticket.path)"))
        }
    }
}
