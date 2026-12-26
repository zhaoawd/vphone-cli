import Foundation

/// AP side of the isolated DCP AFK boot-display link.
struct VPhoneDCPAFK: Encodable {
    static let blockSize = 64
    static let bufferSize = 32 << 10
    static let endpoint = VPhoneDCPAFKLink.boot.rawValue
    enum Phase: String, Encodable { case awaitingInit, awaitingBuffer, offered, starting, started, announced }
    enum Action { case received, send(UInt64) }

    private(set) var phase = Phase.awaitingInit
    private(set) var tag: UInt16?
    private(set) var tx: Ring?
    private(set) var rx: Ring?
    private(set) var service: Service?

    // Keep the request's tag for the ring descriptors. The GETBUF_ACK
    // carries only the address of the allocation reserved by this run.
    mutating func negotiate(_ message: VPhoneASCMailbox.Message, _ memory: VPhoneDCPServiceMemory,
                            rings: UnsafeRawBufferPointer?) -> Action? {
        guard message.endpoint == Self.endpoint, let base = memory.afkBase else { return nil }
        let word = message.data
        switch phase {
        case .awaitingInit:
            guard word == 0x00A0_0000_0000_0100 else { return nil }
            phase = .awaitingBuffer
            return .received
        case .awaitingBuffer:
            guard word >> 32 == 0x0089_0000,
                  Int(word >> 16 & 0xFFFF) * Self.blockSize == Self.bufferSize else { return nil }
            tag = UInt16(truncatingIfNeeded: word)
            phase = .offered
            return .send(0xA1 << 48 | base)
        case .offered:
            let kind = word >> 48
            guard let rings, UInt16(truncatingIfNeeded: word) == tag,
                  (kind == 0x8A && tx == nil) || (kind == 0x8B && rx == nil),
                  let ring = Ring(word, rings) else { return nil }
            if let previous = tx ?? rx {
                guard !ring.extent.overlaps(previous.extent), previous.empty(in: rings) else { return nil }
            }
            if kind == 0x8A { tx = ring } else { rx = ring }
            guard tx != nil, rx != nil else { return .received }
            phase = .starting
            return .send(0xA3 << 48)
        case .starting, .started, .announced:
            return nil
        }
    }

    mutating func discover(_ message: VPhoneASCMailbox.Message, _ rings: UnsafeMutableRawBufferPointer) -> Bool {
        guard message.endpoint == Self.endpoint, let rx else { return false }
        if phase == .starting, message.data == 0x0086_0000_0000_0000 {
            phase = .started
            return true
        }
        guard phase == .started, message.data == 0x0085_0000_0100_0000,
              let packet = rx.peek(UnsafeRawBufferPointer(rings)), let announcement = Service(packet) else { return false }
        rx.consume(packet, in: rings)
        service = announcement
        phase = .announced
        return true
    }

    /// Narrow decoder for the announcement observed on this endpoint.
    /// The two OSSerializeBinary entries have a fixed shape. Never use
    /// the advertised counts to allocate or deserialize host objects.
    struct Service: Encodable {
        let name: String
        let channel: UInt32
        let interfaceID: UInt64
        let hasDescriptorManager: Bool

        init?(_ packet: Ring.Packet) {
            let body = packet.body
            guard packet.type == 0, body.count == 116, body[0] == 0, body.u32(4) == 108,
                  let end = body[24 ..< 56].firstIndex(of: 0),
                  body[24 ..< end].elementsEqual("disp0-service".utf8),
                  body.u32(56) == 0xD3, body.u32(60) == 0x8100_0002,
                  body.u32(64) == 0x0900_000C, body[68 ..< 80].elementsEqual("interface-id".utf8),
                  body.u32(80) == 0x0400_0040,
                  body.u32(92) == 0x0900_000F, body[96 ..< 111].elementsEqual("ep-has-desc-mgr".utf8),
                  body.u32(112) & ~1 == 0x8B00_0000 else { return nil }
            name = String(decoding: body[24 ..< end], as: UTF8.self)
            channel = packet.channel
            interfaceID = body.u64(84)
            hasDescriptorManager = body.u32(112) & 1 != 0
        }
    }

    /// Descriptor units are always 64 bytes. The capacity at the start
    /// of each ring determines the spacing of its three header fields.
    struct Ring: Encodable {
        let offset, size, blockSize, capacity: Int
        var extent: Range<Int> { offset ..< offset + size }
        var dataOffset: Int { offset + 3 * blockSize }

        init?(_ word: UInt64, _ bytes: UnsafeRawBufferPointer) {
            offset = Int(word >> 32 & 0xFFFF) * VPhoneDCPAFK.blockSize
            size = Int(word >> 16 & 0xFFFF) * VPhoneDCPAFK.blockSize
            guard bytes.count == VPhoneDCPAFK.bufferSize, size >= 4 * VPhoneDCPAFK.blockSize,
                  offset <= bytes.count - size else { return nil }
            capacity = Self.read(bytes, offset)
            let header = size - capacity
            guard header == 3 * 64 || header == 3 * 128 else { return nil }
            blockSize = header / 3
            guard capacity >= blockSize, capacity.isMultiple(of: blockSize), empty(in: bytes) else { return nil }
        }

        private static func read(_ bytes: UnsafeRawBufferPointer, _ index: Int) -> Int {
            Int(UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: index, as: UInt32.self)))
        }

        func empty(in bytes: UnsafeRawBufferPointer) -> Bool {
            bytes.count == VPhoneDCPAFK.bufferSize && Self.read(bytes, offset) == capacity &&
                Self.read(bytes, offset + blockSize) == 0 && Self.read(bytes, offset + 2 * blockSize) == 0
        }

        struct Packet {
            let channel, type: UInt32
            let body: Data
            let next: Int
        }

        // The first service record is contiguous. A wrapped record
        // stays pending until this transport supports its framing.
        func peek(_ bytes: UnsafeRawBufferPointer) -> Packet? {
            guard bytes.count == VPhoneDCPAFK.bufferSize, Self.read(bytes, offset) == capacity else { return nil }
            let reader = Self.read(bytes, offset + blockSize)
            let writer = Self.read(bytes, offset + 2 * blockSize)
            guard reader < writer, writer < capacity,
                  reader.isMultiple(of: blockSize), writer.isMultiple(of: blockSize) else { return nil }
            let start = dataOffset + reader
            let size = Self.read(bytes, start + 4)
            guard Self.read(bytes, start) == 0x2050_4F49, size <= writer - reader - 16 else { return nil }
            let end = start + 16
            let stride = (size + 16 + blockSize - 1) / blockSize * blockSize
            return Packet(channel: UInt32(Self.read(bytes, start + 8)), type: UInt32(Self.read(bytes, start + 12)),
                          body: Data(bytes[end ..< end + size]), next: reader + stride)
        }

        fileprivate func consume(_ packet: Packet, in bytes: UnsafeMutableRawBufferPointer) {
            bytes.storeBytes(of: UInt32(packet.next).littleEndian, toByteOffset: offset + blockSize, as: UInt32.self)
        }
    }
}
