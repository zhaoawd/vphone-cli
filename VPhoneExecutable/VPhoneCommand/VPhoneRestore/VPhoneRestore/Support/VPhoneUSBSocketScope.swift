import Darwin
import Foundation

@_silgen_name("vphone_usb_socket_set_path")
private func c_vphone_usb_socket_set_path(_ path: UnsafePointer<CChar>?)

@_silgen_name("vphone_usb_socket_copy_path")
private func c_vphone_usb_socket_copy_path(_ outBuf: UnsafeMutablePointer<CChar>?, _ outCap: size_t) -> Bool

@_silgen_name("vphone_usb_socket_copy_override_path")
private func c_vphone_usb_socket_copy_override_path(_ outBuf: UnsafeMutablePointer<CChar>?, _ outCap: size_t) -> Bool

// MARK: - VPhoneUSBSocketScope

/// Routes DFU and Recovery through MobileRecoveryCore's VirtualUSB override
/// and Restore OS through libusbmuxd's Unix socket for the same VM.
public enum VPhoneUSBSocketScope {
    public static let environmentVariable = "VPHONE_USB_SOCKET"
    public static let socketFileName = "vphone-usb.sock"
    public static let usbmuxdEnvironmentVariable = "USBMUXD_SOCKET_ADDRESS"
    public static let usbmuxdSocketFileName = "vphone-usbmuxd.sock"

    private static let scopeLock = NSRecursiveLock()
    private static let socketPathBufferCapacity = 1024

    /// Canonical VirtualUSB DFU/Recovery socket path for a VM bundle.
    public static func socketURL(in vmDir: URL) -> URL {
        vmDir.appendingPathComponent(socketFileName, isDirectory: false)
    }

    /// Canonical Full-SIP `usbmuxd` socket path for a VM bundle.
    public static func usbmuxdSocketURL(in vmDir: URL) -> URL {
        vmDir.appendingPathComponent(usbmuxdSocketFileName, isDirectory: false)
    }

    /// Returns `<vmDir>/vphone-usb.sock` when a server is actively listening on
    /// that Unix domain socket, or `nil` when absent or stale (`ECONNREFUSED`).
    public static func liveSocketURL(in vmDir: URL) -> URL? {
        let url = socketURL(in: vmDir)
        guard isLiveUnixSocket(atPath: url.path) else { return nil }
        return url
    }

    /// Returns `<vmDir>/vphone-usbmuxd.sock` when a server is actively listening
    /// on that Unix domain socket, or `nil` when absent or stale (`ECONNREFUSED`).
    public static func liveUSBMuxdSocketURL(in vmDir: URL) -> URL? {
        let url = usbmuxdSocketURL(in: vmDir)
        guard isLiveUnixSocket(atPath: url.path) else { return nil }
        return url
    }

    /// A stale or inaccessible VM usbmuxd endpoint must not redirect a
    /// restore to the host's system usbmuxd.
    static func restoreSockets(in vmDir: URL, requireDirect: Bool = false) throws -> (usb: URL?, usbmuxd: URL?) {
        let usb = liveSocketURL(in: vmDir)
        let mux = usbmuxdSocketURL(in: vmDir)
        if requireDirect, usb != nil { throw VPhoneRestoreBackendError.socketUnavailable(mux) }
        var info = stat()
        guard lstat(mux.path, &info) == 0 else {
            guard !requireDirect, errno == ENOENT else { throw VPhoneRestoreBackendError.socketUnavailable(mux) }
            if usb == nil {
                let path = socketURL(in: vmDir)
                guard lstat(path.path, &info) != 0, errno == ENOENT else {
                    throw VPhoneRestoreBackendError.socketUnavailable(path)
                }
            }
            return (usb, nil)
        }
        guard (info.st_mode & S_IFMT) == S_IFSOCK, liveUSBMuxdSocketURL(in: vmDir) != nil else {
            throw VPhoneRestoreBackendError.socketUnavailable(mux)
        }
        return (usb, mux)
    }

    /// Formats a `libusbmuxd` Unix domain socket address (`UNIX:<path>`).
    /// `libusbmuxd`'s `connect_usbmuxd_socket` requires the `UNIX:` prefix so it
    /// connects to a Unix socket rather than parsing a TCP `host:port` endpoint.
    public static func usbmuxdSocketAddress(for url: URL) -> String {
        "UNIX:\(url.path)"
    }

    /// Executes `body` with the mutex-protected `MobileRecoveryCore` socket
    /// path override set to `socketURL.path` (when non-nil), restoring the
    /// prior override on exit without mutating global `environ`. Serialized
    /// across threads with a recursive lock so nested `VPhoneRestoreService` ->
    /// `VPhoneRestoreRunner` scopes remain safe.
    public static func withSocket<T>(_ socketURL: URL?, _ body: () throws -> T) throws -> T {
        try withSockets(usbSocketURL: socketURL, usbmuxdSocketURL: nil, body)
    }

    /// A PV=3 call with no overrides must wait until any temporary VM
    /// endpoints on another thread have been restored.
    public static func withSockets<T>(
        usbSocketURL: URL?,
        usbmuxdSocketURL: URL?,
        _ body: () throws -> T,
    ) throws -> T {
        scopeLock.lock()
        defer { scopeLock.unlock() }
        return try withEndpoint(usbSocketURL) { usb in
            let previousUSB = currentOverridePath()
            if let usb { setOverridePath(usb.path) }
            defer {
                if usb != nil { setOverridePath(previousUSB) }
            }

            return try withEndpoint(usbmuxdSocketURL) { mux in
                guard let mux, let usbmuxdSocketURL else { return try body() }
                let previousMux = getenv(usbmuxdEnvironmentVariable).map { String(cString: $0) }
                guard setenv(usbmuxdEnvironmentVariable, usbmuxdSocketAddress(for: mux), 1) == 0 else {
                    throw VPhoneRestoreBackendError.socketUnavailable(usbmuxdSocketURL)
                }
                defer {
                    if let previousMux {
                        setenv(usbmuxdEnvironmentVariable, previousMux, 1)
                    } else {
                        unsetenv(usbmuxdEnvironmentVariable)
                    }
                }
                return try body()
            }
        }
    }

    /// Keep each shortened path alive until the final reconnect.
    private static func withEndpoint<T>(_ url: URL?, _ body: (URL?) throws -> T) throws -> T {
        guard let url else { return try body(nil) }
        guard url.isFileURL, url.path.hasPrefix("/"), !url.path.utf8.contains(0) else {
            throw VPhoneRestoreBackendError.socketUnavailable(url)
        }
        return try withAddressablePath(url.path) { path in
            guard path.utf8CString.count <= maximumSunPathLength else {
                throw VPhoneRestoreBackendError.socketUnavailable(url)
            }
            return try body(URL(fileURLWithPath: path))
        }
    }

    /// Returns the socket path `MobileRecoveryCore` currently resolves (the
    /// scoped override if active, otherwise `VPHONE_USB_SOCKET` from the
    /// environment, or `nil` when neither is set).
    static func currentResolvedPath() -> String? {
        var buffer = [CChar](repeating: 0, count: socketPathBufferCapacity)
        let copied = buffer.withUnsafeMutableBufferPointer { ptr in
            c_vphone_usb_socket_copy_path(ptr.baseAddress, ptr.count)
        }
        guard copied else { return nil }
        return buffer.withUnsafeBufferPointer { ptr in
            String(cString: ptr.baseAddress!)
        }
    }

    private static func currentOverridePath() -> String? {
        var buffer = [CChar](repeating: 0, count: socketPathBufferCapacity)
        let copied = buffer.withUnsafeMutableBufferPointer { ptr in
            c_vphone_usb_socket_copy_override_path(ptr.baseAddress, ptr.count)
        }
        guard copied else { return nil }
        return buffer.withUnsafeBufferPointer { ptr in
            String(cString: ptr.baseAddress!)
        }
    }

    private static func setOverridePath(_ path: String?) {
        if let path {
            path.withCString { cString in
                c_vphone_usb_socket_set_path(cString)
            }
        } else {
            c_vphone_usb_socket_set_path(nil)
        }
    }

    // MARK: - Socket Probe

    private static let maximumSunPathLength = MemoryLayout.size(ofValue: sockaddr_un().sun_path)

    private static func isLiveUnixSocket(atPath path: String) -> Bool {
        withAddressablePath(path) { addressable in
            let bytes = addressable.utf8CString
            var address = sockaddr_un()
            guard bytes.count <= MemoryLayout.size(ofValue: address.sun_path) else { return false }
            address.sun_family = sa_family_t(AF_UNIX)
            withUnsafeMutableBytes(of: &address.sun_path) { buffer in
                for (index, byte) in bytes.enumerated() {
                    buffer[index] = UInt8(bitPattern: byte)
                }
            }
            let fd = socket(AF_UNIX, SOCK_STREAM, 0)
            guard fd >= 0 else { return false }
            defer { close(fd) }
            let connected = withUnsafePointer(to: &address) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
                }
            }
            return connected == 0
        }
    }

    private static func withAddressablePath<T>(_ path: String, _ body: (String) throws -> T) rethrows -> T {
        guard path.utf8CString.count > maximumSunPathLength else { return try body(path) }
        var template = Array("/tmp/vphone.XXXXXX".utf8CString)
        let folder = template.withUnsafeMutableBufferPointer { buffer in
            mkdtemp(buffer.baseAddress!).map { String(cString: $0) }
        }
        guard let folder else { return try body(path) }
        let link = folder + "/d"
        let target = (path as NSString).deletingLastPathComponent
        defer {
            unlink(link)
            rmdir(folder)
        }
        guard symlink(target, link) == 0 else { return try body(path) }
        return try body(link + "/" + (path as NSString).lastPathComponent)
    }
}
