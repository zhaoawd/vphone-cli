/// AP side of the isolated DCP AFK boot-display link.
struct VPhoneDCPAFK: Encodable {
    static let blockSize = 64
    static let bufferSize = 32 << 10
    static let endpoint = VPhoneDCPAFKLink.boot.rawValue
    enum Phase: String, Encodable { case awaitingInit, awaitingBuffer, offered }
    enum Action { case received, send(UInt64) }

    private(set) var phase = Phase.awaitingInit
    private(set) var tag: UInt16?

    // Keep the request's tag for the ring descriptors. The GETBUF_ACK
    // carries only the address of the allocation reserved by this run.
    mutating func negotiate(_ message: VPhoneASCMailbox.Message, _ memory: VPhoneDCPServiceMemory) -> Action? {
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
            return nil
        }
    }
}
