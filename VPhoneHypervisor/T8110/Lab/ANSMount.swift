import Darwin
import Foundation

/// A single disposable APFS partition for diskutil's read-only range client.
/// The transport has no disk image. It gets bytes only from acknowledged
/// storage commands. Removing the private session file ends the exchange.
final class VPhoneANSMount {
    struct Report: Encodable {
        var requests = 0
        var bytes = 0
        var ioReads = 0
        var ioBlocks = 0
        var largestRequest = 0
        var root: Root?
    }

    struct FirstRead: Encodable {
        let offset, length: Int   // Client byte range relative to the partition.
        let block, count: Int     // First ANS command in 4 KiB partition blocks.
        let event: Int
    }

    struct Root: Encodable {
        let volumeUUID: UUID
        let firstRead: FirstRead
        let blocks: [UInt64]
        let firstResponses: [Int]
        let responseEvents: [Int]
        let inodeModes: [String: UInt16]
        let directory: [String: [String: UInt64]]
    }

    static let maxReads = 4096
    static let timeoutMS = 60_000
    private static let page = VPhoneNVMMU.page
    private let size: Int
    private let session: String
    private let rootName: String?
    private var firstRead: FirstRead?
    private var delivered = [UInt64: (response: Int, event: Int, data: Data)]()
    private let path = "/\(UUID().uuidString)/volume.img"
    private var listener: Int32 = -1
    private var client: Int32 = -1
    private var log: FileHandle?
    private var request = 0 ..< 0
    private var response = Data()
    private var checksum: UInt32?
    private(set) var extent: (block: Int, count: Int)?
    private(set) var report = Report()
    private(set) var finished = false

    init(bytes: Int, session: String, rootName: String? = nil) {
        size = bytes
        self.session = session
        self.rootName = rootName
    }

    deinit {
        if client >= 0 { close(client) }
        if listener >= 0 { close(listener) }
    }

    private func start() throws {
        listener = socket(AF_INET, SOCK_STREAM, 0)
        var address = sockaddr_in()
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        address.sin_len = UInt8(length)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        let bound = withUnsafeMutablePointer(to: &address) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { local in
                bind(listener, local, length) == 0 && getsockname(listener, local, &length) == 0
            }
        }
        guard listener >= 0, bound, listen(listener, 8) == 0 else {
            throw VPhoneT8110Error("Could not start the ANS loopback listener")
        }
        let descriptor = open(session, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw VPhoneT8110Error("Expected a new ANS mount session file") }
        log = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        let url = "http://127.0.0.1:\(UInt16(bigEndian: address.sin_port))\(path)\n"
        try log?.write(contentsOf: Data(url.utf8))
    }

    private func sendAll(_ data: Data) throws {
        try data.withUnsafeBytes { bytes in
            var cursor = 0
            while cursor < bytes.count {
                let count = send(client, bytes.baseAddress! + cursor, bytes.count - cursor, 0)
                if count < 0, errno == EINTR { continue }
                guard count > 0 else { throw VPhoneT8110Error("Incomplete ANS mount response") }
                cursor += count
            }
        }
    }

    private func reply(_ code: String, length: Int = 0, extra: String = "") throws {
        let header = "HTTP/1.1 \(code)\r\nConnection: close\r\nAccept-Ranges: bytes\r\n" +
            "Content-Type: application/octet-stream\r\nContent-Length: \(length)\r\n\(extra)\r\n"
        try sendAll(Data(header.utf8))
    }

    // Accept only a single explicit byte interval for this one URL.
    private func receive(_ deadline: DispatchTime) throws -> Range<Int>? {
        var yes: Int32 = 1
        var timeout = timeval(tv_sec: 4, tv_usec: 0)
        guard setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout<Int32>.size)) == 0,
              setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size)) == 0,
              setsockopt(client, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size)) == 0 else {
            throw VPhoneT8110Error("Could not configure the ANS mount client")
        }
        var buffer = [UInt8](repeating: 0, count: 2048)
        var data = Data()
        while data.range(of: Data("\r\n\r\n".utf8)) == nil {
            guard DispatchTime.now() < deadline else { throw VPhoneT8110Error("ANS mount request timed out") }
            let count = recv(client, &buffer, buffer.count, 0)
            if count < 0, errno == EINTR { continue }
            guard count > 0, data.count + count <= 16384 else { return nil }
            data.append(contentsOf: buffer.prefix(count))
        }
        let lines = String(decoding: data, as: UTF8.self).components(separatedBy: "\r\n")
        let words = lines[0].split(separator: " ")
        guard words.count == 3, words[1] == path else {
            try reply("404 Not Found")
            return nil
        }
        if words[0] == "HEAD" {
            try reply("200 OK", length: size)
            return nil
        }
        let ranges = lines.filter { $0.lowercased().hasPrefix("range:") }
        if words[0] == "GET", ranges.count == 1 {
            let value = ranges[0].lowercased().replacingOccurrences(of: " ", with: "")
            let prefix = "range:bytes="
            let parts = value.dropFirst(prefix.count).split(separator: "-", omittingEmptySubsequences: false)
            if value.hasPrefix(prefix), parts.count == 2, let first = Int(parts[0]), let last = Int(parts[1]),
               first >= 0, last >= first, last < size, last - first < 4 << 20 {
                return first ..< last + 1
            }
        }
        try reply("416 Range Not Satisfiable", extra: "Content-Range: bytes */\(size)\r\n")
        return nil
    }

    private func waitForRequest(_ deadline: DispatchTime) throws -> Bool {
        while FileManager.default.fileExists(atPath: session) {
            guard DispatchTime.now() < deadline else { throw VPhoneT8110Error("ANS mount session timed out") }
            var descriptor = pollfd(fd: listener, events: Int16(POLLIN), revents: 0)
            let ready = poll(&descriptor, 1, 100)
            if ready == 0 || (ready < 0 && errno == EINTR) { continue }
            guard ready > 0 else { throw VPhoneT8110Error("ANS mount listener failed") }
            client = accept(listener, nil, nil)
            if client < 0, errno == EINTR { continue }
            guard client >= 0 else { throw VPhoneT8110Error("ANS mount accept failed") }
            if let interval = try receive(deadline) {
                request = interval
                response.removeAll(keepingCapacity: true)
                return true
            }
            close(client)
            client = -1
        }
        guard report.requests > 0 else { throw VPhoneT8110Error("No ANS mount reads") }
        close(listener)
        listener = -1
        try log?.close()
        if let rootName {
            report.root = try readRoot(rootName)
            delivered.removeAll()
        }
        finished = true
        return false
    }

    // Retain only full blocks in successful HTTP responses. A short read
    // at a block boundary can cause two DMA pages without serving either.
    private func recordResponse(event: Int) {
        let first = (request.lowerBound + Self.page - 1) / Self.page
        let end = request.upperBound / Self.page
        guard first < end else { return }
        for block in first ..< end where delivered[UInt64(block)] == nil {
            let start = block * Self.page - request.lowerBound
            delivered[UInt64(block)] = (report.requests, event, response.subdata(in: start ..< start + Self.page))
        }
    }

    // This runs after the last response and before EL1 starts its linear
    // comparison. The reader has no reference image or preset block list.
    private func readRoot(_ name: String) throws -> Root {
        guard let firstRead else { throw VPhoneT8110Error("Missing first ANS mount read") }
        var blocks = [UInt64]()
        var responses = [Int]()
        var events = [Int]()
        var records = [VPhoneAPFSInodeTable.DirectoryRecord]()
        let (uuid, inodes) = try VPhoneAPFSInodeTable.readVolumeMetadata(
            blockCount: UInt64(size / Self.page), volume: .name(name), onDirectoryRecord: { records.append($0) }
        ) { [delivered] block in
            guard let page = delivered[block] else {
                throw VPhoneT8110Error("ANS mount missing complete metadata block \(block)")
            }
            guard blocks.count < 512 else { throw VPhoneT8110Error("ANS metadata request limit exceeded") }
            blocks.append(block)
            responses.append(page.response)
            events.append(page.event)
            return page.data
        }
        guard let root = inodes[2], root.mode & S_IFMT == S_IFDIR else {
            throw VPhoneT8110Error("Missing APFS root directory")
        }
        var directory = [String: [String: UInt64]]()
        for record in records {
            guard let child = inodes[record.fileID], child.mode >> 12 == record.type else {
                throw VPhoneT8110Error("APFS directory entry and inode type disagree at inode \(record.fileID)")
            }
            let parent = String(record.parentID)
            guard directory[parent, default: [:]].updateValue(record.fileID, forKey: record.name) == nil else {
                throw VPhoneT8110Error("Duplicate APFS directory entry under inode \(record.parentID)")
            }
        }
        return Root(volumeUUID: uuid, firstRead: firstRead, blocks: blocks,
                    firstResponses: responses, responseEvents: events,
                    inodeModes: Dictionary(uniqueKeysWithValues: inodes.map { (String($0.key), $0.value.mode) }),
                    directory: directory)
    }

    func capture(_ data: Data) throws {
        guard let extent, checksum == nil, data.count == extent.count * Self.page else {
            throw VPhoneT8110Error("Unexpected ANS mount DMA")
        }
        let base = extent.block * Self.page
        let first = request.lowerBound + response.count - base
        let end = min(request.upperBound - base, data.count)
        guard first >= 0, first < Self.page, first < end else { throw VPhoneT8110Error("Invalid ANS mount slice") }
        response.append(data[first ..< end])
        checksum = VPhoneANSMedia.crc(data)
    }

    // EL1 reaches this checkpoint only after checking its CQE, consuming
    // the storage interrupt and computing the CRC of the complete DMA span.
    func next(_ guestCRC: UInt64, event: Int, deadline: DispatchTime) throws -> (block: Int, count: Int)? {
        guard !finished else { throw VPhoneT8110Error("ANS mount already stopped") }
        if let current = extent {
            guard let checksum, guestCRC == checksum else { throw VPhoneT8110Error("ANS mount CRC mismatch") }
            if rootName != nil, report.ioReads == 1 {
                firstRead = FirstRead(offset: request.lowerBound, length: request.count,
                                      block: current.block, count: current.count, event: event)
            }
            self.checksum = nil
            extent = nil
            if response.count == request.count {
                let range = "Content-Range: bytes \(request.lowerBound)-\(request.upperBound - 1)/\(size)\r\n"
                let entry = "\(request.lowerBound) \(request.count) \(report.ioReads) \(report.ioBlocks)\n"
                try log?.write(contentsOf: Data(entry.utf8))
                try reply("206 Partial Content", length: response.count, extra: range)
                try sendAll(response)
                close(client)
                client = -1
                report.requests += 1
                // A range can span several commands. Its blocks become
                // available to the reader only after the last one.
                if rootName != nil { recordResponse(event: event) }
                report.bytes += response.count
                report.largestRequest = max(report.largestRequest, response.count)
            }
        } else {
            try start()
        }
        if client < 0, try !waitForRequest(deadline) { return nil }
        guard report.ioReads < Self.maxReads else { throw VPhoneT8110Error("ANS mount read limit exceeded") }
        let block = (request.lowerBound + response.count) / Self.page
        let end = (request.upperBound + Self.page - 1) / Self.page
        let count = min(end - block, VPhoneNVMMU.maxBlocks)
        extent = (block, count)
        report.ioReads += 1
        report.ioBlocks += count
        return extent
    }
}
