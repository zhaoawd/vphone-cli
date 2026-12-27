/// GFX ASC FIFO. The DCP peer is never serviced here.
/// Both halves of the one permitted send are staged by the ASC model.
struct VPhoneGFXFIFO {
    enum Action { case receive, reply }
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

    // One AP-side transaction after the guest store. Keep an unexpected
    // offer visible in the outbox. No IOP read or interrupt is generated.
    mutating func service(_ action: Action) throws -> Bool {
        guard trace.log.count == 5, trace.receivedByAP.isEmpty, trace.sentByAP.isEmpty,
              trace.messagesForIOP == 0, !trace.awaitingReply,
              try trace.pendingMessages() == [.init(endpoint: 0, data: 0x0010_0000_000C_000C)] else { return false }
        var staged = trace
        try staged.receiveHello()
        guard staged.awaitingReply else { return false }
        if action == .reply {
            try staged.replyToHello()
            guard !staged.awaitingReply, staged.messagesForIOP == 1 else { return false }
        }
        trace = staged
        return true
    }
}
