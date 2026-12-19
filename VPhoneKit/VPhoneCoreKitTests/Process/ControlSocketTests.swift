import Darwin
import Foundation
import Testing
@testable import VPhoneCoreKit

/// `ping` against a temp-path Unix server that answers, refuses, or stays silent.
struct ControlSocketTests {
    /// Binds a listener at a short temp path. `reply` is written to each
    /// connection after its request line is read; nil leaves the client
    /// waiting.
    private final class Server {
        let path: String
        private let fd: Int32
        private let held = DispatchQueue(label: "ControlSocketTests.server")

        init(reply: String?, byteInterval: TimeInterval = 0, at url: URL? = nil) throws {
            path = (url ?? FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString.prefix(8)).sock")).path
            try #require(path.utf8CString.count <= VPhoneUnixSocket.maximumPathLength)
            fd = socket(AF_UNIX, SOCK_STREAM, 0)
            try #require(fd >= 0)
            var address = sockaddr_un()
            address.sun_family = sa_family_t(AF_UNIX)
            withUnsafeMutableBytes(of: &address.sun_path) { buffer in
                for (index, byte) in path.utf8.enumerated() {
                    buffer[index] = byte
                }
            }
            let bound = withUnsafePointer(to: &address) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
                }
            }
            try #require(bound == 0)
            try #require(listen(fd, 4) == 0)
            let listener = fd
            held.async {
                let client = accept(listener, nil, nil)
                guard client >= 0 else { return }
                defer { close(client) }
                var byte: UInt8 = 0
                while Darwin.read(client, &byte, 1) == 1, byte != 0x0A {}
                guard let reply else {
                    // Keep the socket open until the client times out and disconnects.
                    _ = Darwin.read(client, &byte, 1)
                    return
                }
                _ = fcntl(client, F_SETNOSIGPIPE, 1)
                for var byte in (reply + "\n").utf8 {
                    guard Darwin.write(client, &byte, 1) == 1 else { return }
                    if byteInterval > 0 { Thread.sleep(forTimeInterval: byteInterval) }
                }
            }
        }

        deinit {
            shutdown(fd, SHUT_RDWR)
            close(fd)
            unlink(path)
        }
    }

    @Test func `an ok true reply is a ping`() throws {
        let server = try Server(reply: #"{"ok":true}"#)
        #expect(VPhoneControlSocket.ping(socketPath: server.path))
    }

    @Test func `an ok false reply is not a ping`() throws {
        let server = try Server(reply: #"{"ok":false}"#)
        #expect(!VPhoneControlSocket.ping(socketPath: server.path))
    }

    @Test func `no listener is not a ping`() {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString.prefix(8)).sock").path
        #expect(!VPhoneControlSocket.ping(socketPath: path))
    }

    @Test func `a silent server is not a ping and returns in under 3 seconds`() throws {
        let server = try Server(reply: nil)
        let start = Date()
        #expect(!VPhoneControlSocket.ping(socketPath: server.path))
        #expect(Date().timeIntervalSince(start) < 3)
    }

    @Test func `regular reply fragments cannot extend a one-second guest wait`() throws {
        let server = try Server(reply: String(repeating: " ", count: 40) + #"{"ok":true}"#, byteInterval: 0.08)
        let start = ContinuousClock.now
        let outcome = VPhoneGuestWait.run(
            budget: .seconds(1), pollInterval: 1,
            pingWithin: { VPhoneControlSocket.ping(socketPath: server.path, within: $0) },
            exited: { false }, panicked: { false }, cancelled: { false }, progress: { _ in },
        )
        #expect(outcome == .timedOut)
        #expect(start.duration(to: .now) < .seconds(2))
    }

    @Test func `a fragmented reply within the remaining budget succeeds`() throws {
        let server = try Server(reply: #"{"ok":true}"#, byteInterval: 0.005)
        #expect(VPhoneControlSocket.ping(socketPath: server.path, within: 1))
    }

    @Test func `ordinary RPC replies keep their per-read timeout`() throws {
        let server = try Server(reply: #"{"ok":true}"#, byteInterval: 0.12)
        let reply = VPhoneControlSocket.send(["t": "rpc"], socketPath: server.path, timeout: 1)
        #expect(reply?["ok"] as? Bool == true)
    }

    @Test func `both probes share the budget even when vsock returns one byte at a time`() throws {
        let root = URL(fileURLWithPath: "/tmp").appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let control = try Server(reply: #"{"ok":false}"#, byteInterval: 0.03,
                                 at: root.appendingPathComponent("vphone.sock"))
        let bridge = try Server(reply: "HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\n{}", byteInterval: 0.03,
                                at: root.appendingPathComponent(VPhoneHypervisorBootPlanner.vsockSocketFileName))
        defer { withExtendedLifetime((control, bridge)) {} }
        let start = ContinuousClock.now
        #expect(!VPhoneControlSocket.pingAny(in: root, within: 0.65))
        let elapsed = start.duration(to: .now)
        #expect(elapsed >= .milliseconds(600))
        #expect(elapsed < .milliseconds(950))
    }

    @Test func `vsock health rejects truncated or oversized bodies`() throws {
        for length in ["56", String(Int.max)] {
            let server = try Server(reply: "HTTP/1.1 200 OK\r\nContent-Length: \(length)\r\n\r\n{\"status\":\"ok\"}")
            #expect(!VPhoneControlSocket.pingVsock(socketPath: server.path))
        }
    }

    @Test func `vsock health ping and RPC speak HTTP over the Unix bridge`() throws {
        let root = URL(fileURLWithPath: "/tmp").appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let path = root.appendingPathComponent(VPhoneHypervisorBootPlanner.vsockSocketFileName).path
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        try #require(fd >= 0)
        defer {
            shutdown(fd, SHUT_RDWR)
            close(fd)
            unlink(path)
        }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &address.sun_path) { buffer in
            for (index, byte) in path.utf8.enumerated() {
                buffer[index] = byte
            }
        }
        let bound = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        try #require(bound == 0)
        try #require(listen(fd, 4) == 0)

        let queue = DispatchQueue(label: "ControlSocketTests.vsock")
        queue.async {
            for _ in 0 ..< 2 {
                let client = accept(fd, nil, nil)
                if client < 0 { return }
                var buf = [UInt8](repeating: 0, count: 4096)
                let n = Darwin.read(client, &buf, buf.count)
                let req = n > 0 ? String(decoding: buf.prefix(n), as: UTF8.self) : ""
                let body: String = req.hasPrefix("GET /v1/health")
                    ? #"{"status":"ok","name":"vphoned"}"#
                    : #"{"type":"response","result":{"pong":true}}"#
                let response = "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)"
                let bytes = Array(response.utf8)
                _ = Darwin.write(client, bytes, bytes.count)
                close(client)
            }
        }

        #expect(!VPhoneControlSocket.pingAny(in: root, within: 0))
        #expect(VPhoneControlSocket.pingAny(in: root, within: 2))
        let result = try VPhoneControlSocket.rpcVsock("health", params: [:], socketPath: path, timeout: 2)
        #expect(result["pong"] as? Bool == true)
    }
}
