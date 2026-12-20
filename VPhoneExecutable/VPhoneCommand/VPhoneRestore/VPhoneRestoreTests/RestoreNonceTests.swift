import Darwin
import Foundation
import MobileRestoreCore
import Testing
@testable import VPhoneRestore

// Share the serialized suite with every test that scopes USBMUXD_SOCKET_ADDRESS.
extension RestoreRunnerTests {
    @Test func `direct restore reads a nonzero AP nonce only for the requested ECID`() throws {
        let bytes = Data(0 ..< 32)
        for source in NonceSource.allCases {
            #expect(try readApNonce(bytes, source: source) == bytes)
            #expect(try readApNonce(bytes, source: source, ecid: 42) == nil)
        }
    }

    @Test func `direct restore rejects missing zero and malformed AP nonce values`() throws {
        #expect(try readApNonce(nil) == nil)
        #expect(try readApNonce(Data(repeating: 0, count: 32)) == nil)
        for n in [20, 31, 33] {
            #expect(try readApNonce(Data(repeating: 1, count: n)) == nil)
        }
    }

    private static let restoreInfo = [
        "ECID": "FEDCBA9876543210",
        "SepNonce": "000102030405060708090A0b0C0d0E0f10111213",
    ]

    @Test func `direct restore decodes all twenty SEP nonce bytes in order`() throws {
        let nonce = try readNonce(from: Self.restoreInfo)
        #expect(nonce == Array(UInt8(0) ..< 20))
    }

    @Test func `direct restore rejects a missing or mismatched ECID`() throws {
        var info = Self.restoreInfo
        info["ECID"] = "FEDCBA9876543211"
        #expect(try readNonce(from: info) == nil)
        info["ECID"] = nil
        #expect(try readNonce(from: info) == nil)
    }

    @Test func `direct restore rejects a missing or malformed SEP nonce`() throws {
        var info = Self.restoreInfo
        let good = try #require(info["SepNonce"])
        info["SepNonce"] = nil
        #expect(try readNonce(from: info) == nil)
        for bad in ["", String(repeating: "0", count: 40), String(good.dropLast()), good + "00", "g" + String(good.dropFirst())] {
            info["SepNonce"] = bad
            #expect(try readNonce(from: info) == nil)
        }
    }

    @Test func `direct restore rejects invalid or truncated mux frames and unrelated tags`() throws {
        // 16 bytes of header, at most 1024 bytes of response. The actual
        // response is shorter than 1024 bytes, so 1040 tests premature EOF.
        let lengths: [UInt32] = [0, 15, 16, 1040, 1041, .max]
        for length in lengths {
            #expect(try readNonce(from: Self.restoreInfo, length: length) == nil)
        }
        #expect(try readNonce(from: Self.restoreInfo, tag: 2) == nil)
    }

    // MARK: - Local usbmuxd fixture

    private static let udid = "0000FE01-FEDCBA9876543210"

    private enum NonceSource: CaseIterable, Sendable {
        case queryType, hardwareInfo, queryValue
    }

    private func readApNonce(
        _ value: Data?,
        source: NonceSource = .queryValue,
        ecid: UInt64 = 0xFEDC_BA98_7654_3210
    ) throws -> Data? {
        let vm = URL(fileURLWithPath: "/tmp/vp-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: vm, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: vm) }
        let mux = Scope.usbmuxdSocketURL(in: vm)
        return try withListener(at: mux) { fd in
            try Scope.withSockets(usbSocketURL: nil, usbmuxdSocketURL: mux) {
                let worker = DispatchGroup()
                let served = DispatchSemaphore(value: 0)
                DispatchQueue.global().async(group: worker) {
                    if Self.serveRestored(fd, value: value, source: source, ecid: ecid) { served.signal() }
                }
                var bytes = [UInt8](repeating: 0, count: 32)
                let ok = vphone_restore_ap_nonce(Self.udid, 0xFEDC_BA98_7654_3210, &bytes)
                worker.wait()
                try #require(served.wait(timeout: .now()) == .success)
                return ok ? Data(bytes) : nil
            }
        }
    }

    // libimobiledevice first asks usbmuxd to list devices and connect.
    // The same stream then carries big-endian length-prefixed restored plists.
    private static func serveRestored(_ listener: Int32, value: Data?, source: NonceSource, ecid: UInt64) -> Bool {
        var connected = false
        for operation in ["ListDevices", "Connect"] {
            guard let fd = acceptClient(listener) else { return false }
            defer { close(fd) }
            var header = [UInt32](repeating: 0, count: 4)
            guard recv(fd, &header, 16, MSG_WAITALL) == 16, header[0] > 16,
                  let request = readPlist(fd, count: header[0] - 16),
                  request["MessageType"] as? String == operation else { return false }
            let properties: [String: Any] = [
                "DeviceID": 1, "SerialNumber": udid, "ProductID": 0x12AC, "ConnectionType": "USB",
            ]
            let reply: [String: Any] = operation == "ListDevices"
                ? ["DeviceList": [["DeviceID": 1, "MessageType": "Attached", "Properties": properties]]]
                : ["MessageType": "Result", "Number": 0]
            guard writePlist(fd, reply, muxTag: header[3]) else { return false }
            if operation == "ListDevices" { continue }
            for _ in 0 ..< 6 {
                var size: UInt32 = 0
                guard recv(fd, &size, 4, MSG_WAITALL) == 4,
                      let message = readPlist(fd, count: size.bigEndian) else { return false }
                switch message["Request"] as? String {
                case "QueryType":
                    var info: [String: Any] = ["Type": "com.apple.mobile.restored", "RestoreProtocolVersion": 15]
                    if source == .queryType { info["ApNonce"] = value }
                    guard writePlist(fd, info) else { return false }
                case "QueryValue":
                    switch message["QueryKey"] as? String {
                    case "HardwareInfo":
                        connected = true
                        var hardware: [String: Any] = ["UniqueChipID": ecid]
                        if source == .hardwareInfo { hardware["ApNonce"] = value }
                        guard writePlist(fd, ["HardwareInfo": hardware]) else { return false }
                    case "ApNonce":
                        guard source == .queryValue, ecid == 0xFEDC_BA98_7654_3210,
                              writePlist(fd, value.map { ["ApNonce": $0] } ?? [:]) else { return false }
                    default: return false
                    }
                case "Goodbye":
                    return connected && writePlist(fd, ["Result": "Success"])
                default: return false
                }
            }
        }
        return false
    }

    private static func readPlist(_ fd: Int32, count: UInt32) -> [String: Any]? {
        guard (1 ... 16384).contains(count) else { return nil }
        var data = Data(count: Int(count))
        guard data.withUnsafeMutableBytes({ recv(fd, $0.baseAddress, $0.count, MSG_WAITALL) }) == Int(count) else { return nil }
        return try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
    }

    private static func writePlist(_ fd: Int32, _ plist: [String: Any], muxTag: UInt32? = nil) -> Bool {
        guard let data = try? PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0) else { return false }
        let prefix: [UInt32] = muxTag.map { [UInt32(data.count + 16), 1, 8, $0] } ?? [UInt32(data.count).bigEndian]
        let frame = prefix.withUnsafeBytes { Data($0) } + data
        return frame.withUnsafeBytes { send(fd, $0.baseAddress, $0.count, 0) == $0.count }
    }

    private func readNonce(from info: [String: String], length: UInt32? = nil, tag: UInt32 = 1) throws -> [UInt8]? {
        let body = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
        let header: [UInt32] = [length ?? UInt32(16 + body.count), 1, 8, tag]
        let response = header.map(\.littleEndian).withUnsafeBytes { Data($0) } + body
        let vm = URL(fileURLWithPath: "/tmp/vp-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: vm, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: vm) }
        let mux = Scope.usbmuxdSocketURL(in: vm)
        return try withListener(at: mux) { fd in
            try Scope.withSockets(usbSocketURL: nil, usbmuxdSocketURL: mux) {
                let worker = DispatchGroup()
                let served = DispatchSemaphore(value: 0)
                DispatchQueue.global().async(group: worker) {
                    if Self.reply(to: fd, with: response) { served.signal() }
                }
                var bytes = [UInt8](repeating: 0xFF, count: 20)
                let success = vphone_restore_sep_nonce(0xFEDC_BA98_7654_3210, &bytes)
                worker.wait()
                // Even a negative test must reach the expected socket and
                // receive a reply to a well-formed ReadVPhoneRestoreInfo.
                try #require(served.wait(timeout: .now()) == .success)
                return success ? bytes : nil
            }
        }
    }

    private static func acceptClient(_ listener: Int32) -> Int32? {
        var pending = pollfd(fd: listener, events: Int16(POLLIN), revents: 0)
        guard poll(&pending, 1, 2000) == 1 else { return nil }
        let client = accept(listener, nil, nil)
        guard client >= 0 else { return nil }
        var enabled: Int32 = 1
        var timeout = timeval(tv_sec: 2, tv_usec: 0)
        guard setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &enabled, socklen_t(MemoryLayout<Int32>.size)) == 0,
              setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size)) == 0
        else {
            close(client)
            return nil
        }
        return client
    }

    private static func reply(to listener: Int32, with response: Data) -> Bool {
        guard let client = acceptClient(listener) else { return false }
        defer { close(client) }
        var header = [UInt32](repeating: 0, count: 4)
        guard recv(client, &header, 16, MSG_WAITALL) == 16,
              (17 ... 1040).contains(header[0]),
              header[1] == 1, header[2] == 8, header[3] == 1
        else { return false }
        var request = Data(count: Int(header[0]) - 16)
        let count = request.withUnsafeMutableBytes { recv(client, $0.baseAddress, $0.count, MSG_WAITALL) }
        guard count == request.count,
              let dict = try? PropertyListSerialization.propertyList(from: request, format: nil) as? [String: String],
              dict["MessageType"] == "ReadVPhoneRestoreInfo"
        else { return false }
        return response.withUnsafeBytes { send(client, $0.baseAddress, $0.count, 0) == $0.count }
    }
}
