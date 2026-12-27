/// Passive GFX ASC FIFO. The peer used by DCP is never serviced here.
/// Both halves of the one permitted send are staged by the ASC model.
struct VPhoneGFXFIFO {
    private(set) var trace: VPhoneASCFIFOTrace

    init() throws { trace = try VPhoneASCFIFOTrace() }

    static func outbox(word: UInt32, syndrome: UInt64, far: UInt64,
                       read: (UInt32) throws -> UInt64) rethrows -> VPhoneASCFIFOTrace.Pair? {
        guard far == VPhoneGFXPlatform.Region.wrapper.virtualBase + 0x4820,
              let pair = VPhoneASCPair(word: word, syndrome: syndrome),
              pair.store, pair.first == 23, pair.second == 20, pair.base == 8, try read(pair.base) == far
        else { return nil }
        return try .init(offset: 0x4820, first: read(pair.first), second: read(pair.second))
    }

    mutating func access(_ request: VPhoneASCIOP.Pending) -> UInt64? {
        guard request.width == 4 else { return nil }
        switch (trace.log.count, request.offset, request.store) {
        case (0, 0x4110, 1), (1, 0x4110, nil), (2, 0x4114, nil):
            return trace.access(request)
        default: return nil
        }
    }

    mutating func send(_ pair: VPhoneASCFIFOTrace.Pair) -> Bool {
        guard trace.log.count == 3, pair.offset == 0x4820, pair.first != nil, pair.second == 0 else { return false }
        return trace.transfer(pair) != nil
    }
}
