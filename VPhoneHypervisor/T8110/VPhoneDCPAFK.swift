/// AP side of the isolated DCP AFK boot-display link.
struct VPhoneDCPAFK: Encodable {
    static let blockSize = 64
    static let bufferSize = 32 << 10
    static let endpoint = VPhoneDCPAFKLink.boot.rawValue
    enum Phase: String, Encodable { case awaitingInit, awaitingBuffer, offered, starting }
    enum Action { case received, send(UInt64) }

    private(set) var phase = Phase.awaitingInit
    private(set) var tag: UInt16?
    private(set) var tx: Ring?
    private(set) var rx: Ring?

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
        case .starting:
            return nil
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
    }
}
