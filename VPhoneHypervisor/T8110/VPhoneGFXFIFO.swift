/// GFX ASC FIFO. The DCP peer is never serviced here.
/// Both halves of each transfer are staged by the ASC model.
struct VPhoneGFXFIFO {
    enum Action { case receive, reply }
    enum MapStep { case counter, status, send, reply, vector }
    struct Wait: Encodable {
        let pc: String
        let irqMasked, fiqMasked, level: Bool
    }
    private(set) var trace: VPhoneASCFIFOTrace
    private(set) var wait: Wait?

    // Sample one guest WFI with the exact management reply still in
    // the inbox. Neither input consumes the reply or clears a mask.
    mutating func beginWait(pc: UInt64, syndrome: UInt64, status: UInt64, svcs: Int?,
                            io: VPhoneASCIOP, level: Bool) -> Bool {
        let irqMasked = status & 0x80 != 0, fiqMasked = status & 0x40 != 0
        guard wait == nil, pc.isMultiple(of: 4), syndrome == 0x07E0_0000, irqMasked, fiqMasked,
              svcs == 4, io.gfxInboxEnabled, trace.log.count == 5, trace.requestIRQ,
              trace.messagesForIOP == 1, trace.readingByIOP == nil, trace.receivedByIOP.isEmpty,
              trace.receivedByAP == [.init(endpoint: 0, data: 0x0010_0000_000C_000C)],
              trace.sentByAP == [.init(endpoint: 0, data: 0x0020_0000_000C_000C)] else { return false }
        wait = Wait(pc: "0x" + String(pc, radix: 16), irqMasked: irqMasked, fiqMasked: fiqMasked, level: level)
        return true
    }

    init() throws { trace = try VPhoneASCFIFOTrace() }

    static func inbox(word: UInt32, syndrome: UInt64, far: UInt64, x8: UInt64) -> VPhoneASCFIFOTrace.Pair? {
        // The first destination is also the address register. Validate
        // its original value before either half of the load is returned.
        guard far == VPhoneGFXPlatform.Region.wrapper.virtualBase + 0x4810, x8 == far,
              let pair = VPhoneASCPair(word: word, syndrome: syndrome),
              !pair.store, pair.first == 8, pair.second == 10, pair.base == 8 else { return nil }
        return .init(offset: 0x4810, first: nil, second: nil)
    }

    mutating func inboxStatus(_ request: VPhoneASCIOP.Pending, io: VPhoneASCIOP) -> UInt64? {
        guard wait?.level == true, io.gfxInboxEnabled, io.gfxEvent == .nonempty,
              trace.log.count == 5, trace.requestIRQ, trace.messagesForIOP == 1,
              request.offset == 0x4110, request.width == 4, request.store == nil else { return nil }
        return trace.access(request)
    }

    mutating func receive(_ pair: VPhoneASCFIFOTrace.Pair, io: VPhoneASCIOP) -> (UInt64, UInt64)? {
        guard wait?.level == true, io.gfxInboxEnabled, io.gfxEvent == .nonempty,
              trace.log.count == 6, trace.log.last?.offset == 0x4110, trace.requestIRQ,
              trace.messagesForIOP == 1, trace.readingByIOP == nil, trace.receivedByIOP.isEmpty,
              pair.offset == 0x4810, pair.first == nil, pair.second == nil else { return nil }
        var staged = trace
        guard let words = staged.transfer(pair), staged.receivedByIOP == staged.sentByAP,
              staged.messagesForIOP == 0, staged.readingByIOP == nil, !staged.requestIRQ else { return nil }
        trace = staged
        return words
    }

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

    // The third counter follows HELLO_ACK delivery. The fourth
    // belongs to the vector control with the first map reply queued.
    func mapCounter(after count: Int, step: MapStep?) -> Bool {
        guard let step, trace.receivedByIOP.count == 1, trace.readingByIOP == nil else { return false }
        switch count {
        case 2: return trace.log.count == 8 && trace.messagesForIOP == 0
        case 3:
            return step == .vector && trace.log.count == 11 && trace.map.pages.count == 1 &&
                !trace.map.complete && trace.messagesForIOP == 1 && trace.requestIRQ
        default: return false
        }
    }

    mutating func outboxStatus(_ request: VPhoneASCIOP.Pending, io: VPhoneASCIOP) -> UInt64? {
        // The IOP clears bit 4 a second time after reading the inbox.
        // The mask alone cannot distinguish the two writes.
        guard io.gfxInboxEnabled, io.gfxEvent == .nonempty,
              let claim = io.log.dropLast().last, claim.offset == 0x818, !claim.write,
              let clear = io.log.last, clear.offset == 0x4108, clear.write, clear.value == 0x10,
              trace.log.count == 8, trace.receivedByIOP.count == 1, trace.messagesForIOP == 0,
              request.offset == 0x4114, request.width == 4, request.store == nil else { return nil }
        return trace.access(request)
    }

    mutating func sendMap(_ pair: VPhoneASCFIFOTrace.Pair) -> Bool {
        guard trace.log.count == 9, trace.log.last?.offset == 0x4114,
              pair.offset == 0x4820, pair.first != nil, pair.second == 0 else { return false }
        return trace.transfer(pair) != nil
    }

    mutating func replyToMap() throws -> Bool {
        guard trace.log.count == 11, trace.map.pages.isEmpty, trace.messagesForIOP == 0,
              trace.receivedByAP.count == 1, trace.sentByAP == trace.receivedByIOP else { return false }
        // An unsupported advertisement remains available for inspection.
        var staged = trace
        try staged.replyToMap()
        guard staged.map.pages.count == 1, staged.receivedByAP.count == 2,
              staged.sentByAP.count == 2, staged.messagesForIOP == 1 else { return false }
        trace = staged
        return true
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
