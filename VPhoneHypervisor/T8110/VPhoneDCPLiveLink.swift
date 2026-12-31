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
        var pairModes: Modes?
        // The stream counts submitted frames. D16AP skips a swap ID
        // across power-off, so keep the observed ID after that point.
        var swapID: UInt32?
        var redraw: Redraw?

        fileprivate func matchesStream(resume: Bool, redraws: Bool) -> Bool {
            guard (1 ... 1024).contains(id), !resume || !redraws else { return false }
            let afterWake = id >= 3 && redraws
            let extra = afterWake ? 7 : id >= 3 && resume ? 3 : 0
            return sequence == 5 + 3 * id + extra &&
                endResult == 0 && writes == (id == 1 ? 35 : 34) && first == second &&
                (pairModes != nil) == (id == 3 && resume) && (redraw != nil) == (id == 3 && afterWake) &&
                swapID == (afterWake ? UInt32(id + 1) : nil)
        }

        func follows(_ prior: Reply?, resumeTiming: VPhoneDCPAFK.Timing? = nil,
                     redrawTiming: VPhoneDCPAFK.Timing? = nil) -> Bool {
            // A cursor alone cannot distinguish a previous reply from
            // another stream. Check both sides of each transition.
            let resume = resumeTiming != nil, redraws = redrawTiming != nil
            guard matchesStream(resume: resume, redraws: redraws), (prior?.id ?? 0) == id - 1,
                  prior?.matchesStream(resume: resume, redraws: redraws) != false else { return false }
            if let pairModes {
                guard let prior, let resumeTiming, pairModes.follows(prior, timing: resumeTiming) else { return false }
            }
            if let redraw {
                guard let prior, let redrawTiming, redraw.follows(prior, timing: redrawTiming) else { return false }
            }
            // The first SWAP_BEGIN follows SET_MODE at TX 640 and RX 704.
            let tx = redraw?.txCursor ?? pairModes?.txCursor ?? prior?.txCursor ?? 640
            let rx = redraw?.rxCursor ?? pairModes?.rxCursor ?? prior?.rxCursor ?? 704
            let sent = redraw?.txWraps ?? pairModes?.txWraps ?? prior?.txWraps ?? 0
            let received = redraw?.rxWraps ?? pairModes?.rxWraps ?? prior?.rxWraps ?? 0
            return advances(txCursor, txWraps, from: tx, wraps: sent, blocks: [2, 5, 2]) &&
                advances(rxCursor, rxWraps, from: rx, wraps: received, blocks: [2, 1, 1])
        }
    }

    struct Modes: Codable, Equatable {
        enum Previous {
            case initial
            case pair(Modes)
            case redraw(second: Reply, third: Reply)
        }

        struct RedrawHeader: Codable, Equatable {
            var header, word4, word36, word52: UInt32
        }

        var sequence, txCursor, rxCursor, txWraps, rxWraps: Int
        var hpd: VPhoneDCPAFK.HPD
        var timing: VPhoneDCPAFK.Timing
        var color: VPhoneDCPAFK.Color
        var redrawHeader: RedrawHeader?

        func follows(_ reply: Reply, timing expected: VPhoneDCPAFK.Timing, matching previous: Previous = .initial) -> Bool {
            // GET_HPD, timing and color each occupy two blocks in both rings.
            guard sequence > 3, sequence - 3 == reply.sequence,
                  hpd == .init(result: 0, connected: true, timingCount: 1, colorCount: 1),
                  timing.matchesDisplay(expected), color.valid == 1, color.bpp == 32,
                  advances(txCursor, txWraps, from: reply.txCursor, wraps: reply.txWraps, blocks: [2, 2, 2]),
                  advances(rxCursor, rxWraps, from: reply.rxCursor, wraps: reply.rxWraps, blocks: [2, 2, 2]) else { return false }
            switch previous {
            case .initial:
                return reply.matchesStream(resume: false, redraws: false) && redrawHeader == nil && timing == expected
            case let .pair(pair):
                return reply.id >= 3 && reply.matchesStream(resume: true, redraws: false) &&
                    (reply.id != 3 || reply.pairModes == pair) && redrawHeader == nil && pair.redrawHeader == nil &&
                    timing == expected && pair.hpd == hpd && pair.timing == timing && pair.color == color
            case let .redraw(second, third):
                // Bind the last query to the power cycle between frames two
                // and three. The opaque mode words can change across queries.
                guard third.id == 3, third.follows(second, redrawTiming: expected), let wake = third.redraw?.wake.modes,
                      reply.id >= 3, reply.matchesStream(resume: false, redraws: true),
                      reply.id != 3 || reply == third, let raw = redrawHeader,
                      wake.hpd == hpd, timing.matchesDisplay(wake.timing), color.matchesDisplay(wake.color),
                      raw.word36 == 0, raw.word52 == (reply.id == 4 ? 0x10001 : 1) else { return false }
                let echo = VPhoneDCPAFK.commandHeader(UInt16(reply.sequence + 1))
                return (raw.header == echo && raw.word4 == 0) ||
                    (raw.header == (0x6000_0000 | echo) && raw.word4 == 0xF812_FDC7)
            }
        }
    }

    struct PowerOff: Codable, Equatable {
        var sequence, txCursor, rxCursor, txWraps, rxWraps: Int
        var offResult: UInt32
        var sleepTicks: Int
        var hpd: VPhoneDCPAFK.HPD

        static func capture(_ afk: VPhoneDCPAFK, sleepTicks: Int?) throws -> Self {
            guard afk.phase == .queried, afk.wakeResult == nil, afk.hpd?.connected == true,
                  afk.offFields == .init(word4: 0, word36: .max),
                  let status = afk.offResult, let hpd = afk.finalHPD, let rx = afk.readCursor, let sleepTicks else {
                throw VPhoneT8110Error("Missing DCP shutdown checkpoint")
            }
            return Self(sequence: Int(afk.sequence), txCursor: afk.writeCursor, rxCursor: rx,
                        txWraps: afk.txWraps.count, rxWraps: afk.rxWraps.count,
                        offResult: status, sleepTicks: sleepTicks, hpd: hpd)
        }

        func follows(_ reply: Reply) -> Bool {
            // One 64-byte status and one 128-byte HPD response follow
            // the two 128-byte requests. Each entry wraps separately.
            (2 ... 1024).contains(reply.id) && reply.sequence == 5 + 3 * reply.id && reply.endResult == 0 &&
                reply.pairModes == nil && reply.redraw == nil && reply.swapID == nil &&
                sequence == reply.sequence + 2 && offResult == 0 && (1 ... 2).contains(sleepTicks) &&
                hpd == .init(result: 0, connected: false, timingCount: 0, colorCount: 0) &&
                advances(txCursor, txWraps, from: reply.txCursor, wraps: reply.txWraps, blocks: [2, 2]) &&
                advances(rxCursor, rxWraps, from: reply.rxCursor, wraps: reply.rxWraps, blocks: [1, 2])
        }
    }

    struct Wake: Codable, Equatable {
        var result, hpdHeader: UInt32
        var initialColor: VPhoneDCPAFK.Color
        var modes: Modes

        static func capture(_ afk: VPhoneDCPAFK) throws -> Self {
            guard afk.phase == .colorReply, let status = afk.wakeResult,
                  let initialColor = afk.color, let header = afk.wakeHPDHeader,
                  let hpd = afk.wakeHPD, let timing = afk.wakeTiming, let color = afk.wakeColor, let rx = afk.readCursor else {
                throw VPhoneT8110Error("Missing DCP wake status or mode lists after live swaps")
            }
            return Self(result: status, hpdHeader: header, initialColor: initialColor,
                        modes: .init(sequence: Int(afk.sequence), txCursor: afk.writeCursor, rxCursor: rx,
                                     txWraps: afk.txWraps.count, rxWraps: afk.rxWraps.count,
                                     hpd: hpd, timing: timing, color: color))
        }

        func follows(_ reply: Reply, off: PowerOff, timing expected: VPhoneDCPAFK.Timing) -> Bool {
            guard off.follows(reply), result == 0, modes.sequence == off.sequence + 4,
                  modes.redrawHeader == nil else { return false }
            let echo = VPhoneDCPAFK.commandHeader(UInt16(off.sequence + 2))
            return (hpdHeader == echo || hpdHeader == (0x4100_0000 | echo)) &&
                modes.hpd == .init(result: 0, connected: true, timingCount: 1, colorCount: 1) &&
                modes.timing.matchesDisplay(expected) && modes.color.matchesDisplay(initialColor) &&
                advances(modes.txCursor, modes.txWraps, from: off.txCursor, wraps: off.txWraps, blocks: [2, 2, 2, 2]) &&
                advances(modes.rxCursor, modes.rxWraps, from: off.rxCursor, wraps: off.rxWraps, blocks: [1, 2, 2, 2])
        }
    }

    struct Redraw: Codable, Equatable {
        var powerOff: PowerOff
        var wake: Wake
        var sequence, txCursor, rxCursor, txWraps, rxWraps: Int
        var header, word4, word36, result: UInt32

        static func capture(_ afk: VPhoneDCPAFK, powerOff: PowerOff, wake: Wake) throws -> Self {
            guard afk.phase == .modeReply, afk.series.rawValue == 2, afk.redrawSeries != nil,
                  let header = afk.wakeModeHeader, let fields = afk.wakeModeFields,
                  let result = afk.wakeModeResult, let rx = afk.readCursor else {
                throw VPhoneT8110Error("Missing DCP mode acknowledgement before live redraw")
            }
            return Self(powerOff: powerOff, wake: wake, sequence: Int(afk.sequence),
                        txCursor: afk.writeCursor, rxCursor: rx, txWraps: afk.txWraps.count, rxWraps: afk.rxWraps.count,
                        header: header, word4: fields.word4, word36: fields.word36, result: result)
        }

        func follows(_ reply: Reply, timing: VPhoneDCPAFK.Timing) -> Bool {
            guard reply.id == 2, wake.follows(reply, off: powerOff, timing: timing),
                  sequence == wake.modes.sequence + 1, result == 0, word36 == 0 else { return false }
            let echo = VPhoneDCPAFK.commandHeader(UInt16(sequence))
            return ((header == echo && word4 == 0) || (header == (0x6000_0000 | echo) && word4 == 0xF812_FDC7)) &&
                advances(txCursor, txWraps, from: wake.modes.txCursor, wraps: wake.modes.txWraps, blocks: [2]) &&
                advances(rxCursor, rxWraps, from: wake.modes.rxCursor, wraps: wake.modes.rxWraps, blocks: [1])
        }
    }

    // Only the D16AP iBoot diagnostic uses this socket. Each ring has
    // half of the AFK allocation, including three header blocks.
    static let ringCapacity = VPhoneDCPAFK.bufferSize / 2 - 3 * VPhoneDCPAFK.blockSize

    private static func advances(_ cursor: Int, _ count: Int, from start: Int, wraps: Int, blocks: [Int]) -> Bool {
        let size = VPhoneDCPAFK.blockSize
        guard (0 ..< ringCapacity).contains(start), start.isMultiple(of: size),
              wraps >= 0, count >= wraps else { return false }
        var position = start / size, added = 0
        let capacity = ringCapacity / size
        for length in blocks {
            position += length
            if position >= capacity {
                // An exact end leaves zero. A split entry restarts in full.
                position = position == capacity ? 0 : length
                added += 1
            }
        }
        return cursor == position * size && count - wraps == added
    }

    private let handle: FileHandle
    private let series: VPhoneDCPAFK.Series

    static func pair(series: VPhoneDCPAFK.Series = .cycle) throws -> (Self, FileHandle) {
        var pair: [Int32] = [-1, -1]
        guard socketpair(AF_UNIX, SOCK_STREAM, 0, &pair) == 0 else { throw VPhoneT8110Error("DCP socketpair failed") }
        // Each padded D16AP frame carries 10,183,680 bytes in both
        // directions. Request fewer partial transfers on this pair only.
        // Keep larger defaults and accept hosts with lower buffer limits.
        for fd in pair {
            for option in [SO_SNDBUF, SO_RCVBUF] {
                var current: Int32 = 0
                var length = socklen_t(MemoryLayout<Int32>.size)
                var target: Int32 = 512 * 1024
                if getsockopt(fd, SOL_SOCKET, option, &current, &length) == 0, current < target {
                    _ = setsockopt(fd, SOL_SOCKET, option, &target, socklen_t(MemoryLayout<Int32>.size))
                }
            }
        }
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

    func receiveReply(_ id: Int, _ surface: VPhoneFrameSurface, _ pixels: Data, after previous: Reply?,
                      resumeTiming: VPhoneDCPAFK.Timing? = nil, redrawTiming: VPhoneDCPAFK.Timing? = nil) throws -> Reply {
        let reply = try record(Reply.self)
        guard (1 ... series.rawValue).contains(id), reply.id == id,
              reply.follows(previous, resumeTiming: resumeTiming, redrawTiming: redrawTiming),
              reply.first == surface.address, surface.isBGRA, pixels.count == (try surface.byteCount()),
              try read(pixels.count) == pixels else {
            throw VPhoneT8110Error("Unexpected DCP completion or pixels for swap \(id)")
        }
        return reply
    }

    func sendModes(_ modes: Modes) throws { try sendRecord(modes) }

    func sendPowerOff(_ result: PowerOff) throws { try sendRecord(result) }

    func sendWake(_ result: Wake) throws { try sendRecord(result) }

    func receiveWake(after reply: Reply, off: PowerOff, timing: VPhoneDCPAFK.Timing) throws -> Wake {
        let result = try record(Wake.self)
        guard reply.id == series.rawValue, result.follows(reply, off: off, timing: timing) else {
            throw VPhoneT8110Error("Inconsistent DCP wake status or modes after shutdown")
        }
        return result
    }

    func receivePowerOff(after reply: Reply) throws -> PowerOff {
        let result = try record(PowerOff.self)
        guard reply.id == series.rawValue, result.follows(reply) else {
            throw VPhoneT8110Error("Inconsistent DCP power-off status or link after final swap")
        }
        return result
    }

    func receiveModes(after reply: Reply, timing: VPhoneDCPAFK.Timing, matching previous: Modes.Previous = .initial) throws -> Modes {
        let modes = try record(Modes.self)
        guard reply.id == series.rawValue, modes.follows(reply, timing: timing, matching: previous) else {
            throw VPhoneT8110Error("Inconsistent DCP modes after final swap")
        }
        return modes
    }

    private func send(_ record: some Encodable, _ pixels: Data) throws {
        guard (1 ... VPhoneDeviceRAM.transferLimit).contains(pixels.count) else {
            throw VPhoneT8110Error("Invalid DCP record extent")
        }
        try sendRecord(record)
        try write(pixels)
    }

    private func sendRecord(_ record: some Encodable) throws {
        let data = try JSONEncoder().encode(record)
        guard data.count <= 2048 else { throw VPhoneT8110Error("Invalid DCP record length") }
        var header = Data(count: 4)
        header.putLE(UInt32(data.count), at: 0)
        header.append(data)
        try write(header)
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
