import Darwin
import Foundation

/// Private socket pair between two local diagnostics. Each peer derives
/// the buffer size and address independently. Only the small record has
/// a length on the wire. Pixel I/O always uses the local surface extent.
struct VPhoneDCPLiveLink {
    private struct Request: Codable, Equatable {
        let id: Int
        let address: UInt64
        let width, height, stride: Int

        init(_ id: Int, _ surface: VPhoneFrameSurface) {
            self.id = id
            address = surface.address
            width = surface.width
            height = surface.height
            stride = surface.stride
        }
    }

    struct Reply: Codable, Equatable {
        let id, sequence, writes: Int
        let first, second: UInt64
        let endResult: UInt32
        let txWraps, rxWraps: Int
        let txCursor, rxCursor: Int

        // One boot swap advances both rings by less than their capacities.
        // A smaller offset therefore requires exactly one additional wrap.
        func follows(_ prior: Reply?) -> Bool {
            guard id > 0, (prior?.id ?? 0) == id - 1 else { return false }
            func advanced(_ cursor: Int, _ wraps: Int, from old: Int, count: Int) -> Bool {
                (0 ..< VPhoneDCPAFK.bufferSize).contains(cursor) && cursor.isMultiple(of: VPhoneDCPAFK.blockSize) &&
                    cursor != old && (0 ..< id).contains(wraps) && wraps - (cursor < old ? 1 : 0) == count
            }
            return advanced(txCursor, txWraps, from: prior?.txCursor ?? 0, count: prior?.txWraps ?? 0) &&
                advanced(rxCursor, rxWraps, from: prior?.rxCursor ?? 0, count: prior?.rxWraps ?? 0)
        }
    }

    private let handle: FileHandle
    private let series: VPhoneDCPAFK.Series

    static func pair(series: VPhoneDCPAFK.Series = .cycle) throws -> (Self, FileHandle) {
        var pair: [Int32] = [-1, -1]
        guard socketpair(AF_UNIX, SOCK_STREAM, 0, &pair) == 0 else { throw VPhoneT8110Error("DCP socketpair failed") }
        let local = FileHandle(fileDescriptor: pair[0], closeOnDealloc: true)
        let remote = FileHandle(fileDescriptor: pair[1], closeOnDealloc: true)
        return (try Self(local, series: series), remote)
    }

    init(_ handle: FileHandle, series: VPhoneDCPAFK.Series = .cycle) throws {
        let fd = handle.fileDescriptor
        var peer = sockaddr()
        var size = socklen_t(MemoryLayout.size(ofValue: peer))
        guard getpeername(fd, &peer, &size) == 0, peer.sa_family == AF_UNIX,
              fcntl(fd, F_SETNOSIGPIPE, 1) == 0, fcntl(fd, F_SETFD, FD_CLOEXEC) == 0 else {
            throw VPhoneT8110Error("Expected a private DCP socket")
        }
        self.handle = handle
        self.series = series
    }

    func close() throws { try handle.close() }

    func sendFrame(_ id: Int, _ surface: VPhoneFrameSurface, _ pixels: Data) throws {
        guard (1 ... series.rawValue).contains(id), surface.isBGRA,
              pixels.count == (try surface.byteCount()) else { throw VPhoneT8110Error("Invalid DCP frame") }
        try send(Request(id, surface), pixels)
    }

    func receiveFrame(_ id: Int, _ surface: VPhoneFrameSurface) throws -> Data {
        guard (1 ... series.rawValue).contains(id), surface.isBGRA,
              try record(Request.self) == Request(id, surface) else {
            throw VPhoneT8110Error("DCP frame order or surface mismatch")
        }
        return try read(surface.byteCount())
    }

    func sendReply(_ reply: Reply, _ pixels: Data) throws {
        try send(reply, pixels)
    }

    func receiveReply(_ id: Int, _ surface: VPhoneFrameSurface, _ pixels: Data, after previous: Reply?) throws -> Reply {
        let reply = try record(Reply.self)
        guard (1 ... series.rawValue).contains(id), reply.id == id, reply.sequence == 5 + 3 * id,
              reply.follows(previous),
              reply.endResult == 0, reply.writes == (id == 1 ? 35 : 34), reply.first == surface.address,
              reply.second == surface.address, surface.isBGRA, pixels.count == (try surface.byteCount()),
              try read(pixels.count) == pixels else {
            throw VPhoneT8110Error("Unexpected DCP completion or pixels for swap \(id)")
        }
        return reply
    }

    private func send(_ record: some Encodable, _ pixels: Data) throws {
        let data = try JSONEncoder().encode(record)
        guard data.count <= 2048, (1 ... VPhoneDeviceRAM.transferLimit).contains(pixels.count) else {
            throw VPhoneT8110Error("Invalid DCP record extent")
        }
        var header = Data(count: 4)
        header.putLE(UInt32(data.count), at: 0)
        header.append(data)
        try write(header)
        try write(pixels)
    }

    private func record<T: Decodable>(_ type: T.Type) throws -> T {
        let length = try Int(read(4).u32(0))
        guard (1 ... 2048).contains(length) else { throw VPhoneT8110Error("Invalid DCP record length") }
        return try JSONDecoder().decode(type, from: read(length))
    }

    private func read(_ count: Int) throws -> Data {
        var data = Data(count: count)
        try data.withUnsafeMutableBytes { bytes in
            try transfer(count, event: Int16(POLLIN)) { fd, offset in
                Darwin.recv(fd, bytes.baseAddress! + offset, count - offset, MSG_DONTWAIT)
            }
        }
        return data
    }

    private func write(_ data: Data) throws {
        try data.withUnsafeBytes { bytes in
            try transfer(data.count, event: Int16(POLLOUT)) { fd, offset in
                Darwin.send(fd, bytes.baseAddress! + offset, bytes.count - offset, MSG_DONTWAIT)
            }
        }
    }

    /// The vCPU watchdog cannot cancel a blocked host read or write.
    private func transfer(_ count: Int, event: Int16, operation: (Int32, Int) -> Int) throws {
        let deadline = DispatchTime.now() + .seconds(5)
        var descriptor = pollfd(fd: handle.fileDescriptor, events: event, revents: 0)
        var offset = 0
        while offset < count {
            guard DispatchTime.now() < deadline else { throw VPhoneT8110Error("DCP frame transfer timeout") }
            let ready = poll(&descriptor, 1, 100)
            if ready == 0 || (ready < 0 && errno == EINTR) { continue }
            guard ready > 0, descriptor.revents & event != 0 else { throw VPhoneT8110Error("DCP peer disconnected") }
            let amount = operation(descriptor.fd, offset)
            if amount < 0 && (errno == EINTR || errno == EAGAIN) { continue }
            guard amount > 0 else { throw VPhoneT8110Error("Incomplete DCP frame transfer") }
            offset += amount
        }
    }
}
