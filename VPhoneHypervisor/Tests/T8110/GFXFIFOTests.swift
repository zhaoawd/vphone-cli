func testGFXFIFO(_ board: VPhoneD16Board) throws {
    guard let device = board.devices["gfx-asc"] else { throw TestFailure("Missing GFX ASC") }
    let base = device.base
    var mask = try VPhoneASCIOP(device, profile: .gfxFIFO)
    try check(mask.access(ipa: base + 0x80C, write: 0x6000_0001) != nil)
    try check(mask.access(ipa: base + 0x4100, write: 0x11) == 0x11)
    try check(mask.access(ipa: base + 0x4100, write: 0x1100) == 0x1100)
    try check(mask.fifoMask == 0x1111)
    try check(mask.access(ipa: base + 0x4108, write: 0x10) == 0x10 && mask.fifoMask == 0x1101)
    for offset: UInt64 in [0x4100, 0x4108, 0x4110, 0x4114, 0x4120, 0x4128] {
        try check(mask.access(ipa: base + offset, write: 1) == nil)
        try check(mask.access(ipa: base + offset, write: nil) == nil)
    }
    try check(mask.access(ipa: base + 0x4100, write: 0x50000) == nil)
    try check(mask.fifoMask == 0x1101 && mask.log.count == 4)
    try check(!mask.canReceive(on: .nonempty) && !mask.canReceive(on: .smc))
    try rejects { _ = try VPhoneASCIOP(board.devices["dcp"], profile: .gfxFIFO) }
    // The same mask in the existing active profile permits a nonempty event.
    var active = try VPhoneASCIOP(device, profile: .fifo)
    for entry in mask.log {
        try check(active.access(ipa: base + entry.offset, write: entry.value) == entry.value)
    }
    try check(active.fifoMask == mask.fifoMask && active.canReceive(on: .nonempty))
    try check(mask.gfxInboxEnabled && !active.gfxInboxEnabled)
    var disabled = mask, remasked = mask
    try check(disabled.access(ipa: base + 0x80C, write: 0x6000_0000) != nil)
    try check(remasked.access(ipa: base + 0x4100, write: 0x11) != nil)
    try check(!disabled.gfxInboxEnabled && !remasked.gfxInboxEnabled)

    var fifo = try VPhoneGFXFIFO()
    let address = VPhoneGFXPlatform.Region.wrapper.virtualBase + 0x4820
    func decode(_ word: UInt32 = 0xA900_5117, esr: UInt64 = 0x9200_0046,
                far: UInt64? = nil, x8: UInt64? = nil) throws -> VPhoneASCFIFOTrace.Pair? {
        try VPhoneGFXFIFO.outbox(word: word, syndrome: esr, far: far ?? address) { field in
            switch field {
            case 8: x8 ?? address
            case 23: 0x0010_0000_000C_000C
            case 20: 0
            default: throw TestFailure("Unexpected GFX pair register")
            }
        }
    }
    for word: UInt32 in [0xA900_5116, 0xA900_5517, 0xA900_5137, 0xA900_D117, 0xA940_2508] {
        try check(decode(word) == nil)
    }
    try check(decode(esr: 0x9200_0006) == nil)
    try check(decode(0xA940_2508, esr: 0x9200_0006) == nil)
    try check(decode(far: address + 8, x8: address + 8) == nil)
    try check(decode(far: address - 16, x8: address - 16) == nil)
    try check(decode(x8: address + 16) == nil)
    guard let pair = try decode(), pair.offset == 0x4820, pair.first == 0x0010_0000_000C_000C, pair.second == 0
    else { throw TestFailure("Missing GFX outbox store") }
    try check(!fifo.send(pair))
    try check(fifo.access(.init(offset: 0x4110, width: 4, store: nil)) == nil)
    try check(fifo.access(.init(offset: 0x4110, width: 4, store: 0)) == nil)
    try check(fifo.access(.init(offset: 0x4110, width: 8, store: 1)) == nil)
    try check(fifo.access(.init(offset: 0x4110, width: 4, store: 1)) == 1)
    try check(fifo.access(.init(offset: 0x4114, width: 4, store: nil)) == nil)
    try check(fifo.access(.init(offset: 0x4110, width: 4, store: nil)) == 0x20001)
    try check(fifo.access(.init(offset: 0x4114, width: 4, store: nil)) == 0x20001)
    try check(fifo.access(.init(offset: 0x4820, width: 8, store: pair.first)) == nil)
    try check(!fifo.send(.init(offset: 0x4810, first: nil, second: nil)))
    try check(!fifo.send(.init(offset: 0x4820, first: pair.first, second: nil)))
    try check(!fifo.send(.init(offset: 0x4820, first: pair.first, second: 1)))
    try check(fifo.trace.log.count == 3 && fifo.trace.pendingMessages().isEmpty)
    var other = fifo
    let enabled = fifo
    try check(try !fifo.service(.receive))
    try check(try !fifo.service(.reply))
    try check(fifo.send(pair) && !fifo.send(pair))
    try check(fifo.trace.log.count == 5 && fifo.trace.pendingMessages() == [.init(endpoint: 0, data: pair.first!)])
    try check(fifo.trace.receivedByAP.isEmpty && fifo.trace.sentByAP.isEmpty && fifo.trace.receivedByIOP.isEmpty)
    try check(fifo.trace.messagesForIOP == 0 && !fifo.trace.requestIRQ)
    try check(other.send(.init(offset: 0x4820, first: 123, second: 0)))
    try check(other.trace.pendingMessages() == [.init(endpoint: 0, data: 123)])
    let hello = VPhoneASCMailbox.Message(endpoint: 0, data: 0x0010_0000_000C_000C)
    let ack = VPhoneASCMailbox.Message(endpoint: 0, data: 0x0020_0000_000C_000C)
    for action in [VPhoneGFXFIFO.Action.receive, .reply] {
        var peer = fifo
        try check(try peer.service(action))
        try check(try !peer.service(.reply))
        try check(try !peer.service(.receive))
        try check(try peer.trace.pendingMessages().isEmpty)
        try check(peer.trace.log.count == 5 && peer.trace.receivedByAP == [hello])
        try check(peer.trace.receivedByIOP.isEmpty && peer.trace.readingByIOP == nil)
        try check(peer.trace.sentByAP == (action == .reply ? [ack] : []))
        try check(peer.trace.awaitingReply == (action == .receive))
        try check(peer.trace.messagesForIOP == (action == .reply ? 1 : 0))
        try check(peer.trace.requestIRQ == (action == .reply))
        // Only the reply has a pending inbox. The held input re-enters
        // the same wait with the level low, without consuming the offer.
        for level in [false, true] {
            var trial = peer
            func attempt(_ io: VPhoneASCIOP, esr: UInt64 = 0x07E0_0000, status: UInt64 = 0x3C5,
                         svcs: Int = 4) -> Bool {
                trial.beginWait(pc: 0x1234, syndrome: esr, status: status, svcs: svcs, io: io, level: level)
            }
            try check(!attempt(active) && !attempt(disabled) && !attempt(remasked))
            try check(!attempt(mask, esr: 0x07E0_0001) && !attempt(mask, esr: 0x9200_0046))
            try check(!attempt(mask, status: 0x345) && !attempt(mask, status: 0x385))
            try check(!attempt(mask, svcs: 3) && !attempt(mask, svcs: 5))
            try check(!trial.beginWait(pc: 0x1235, syndrome: 0x07E0_0000, status: 0x3C5, svcs: 4, io: mask, level: level))
            try check(!trial.beginWait(pc: 0x1234, syndrome: 0x07E0_0000, status: 0x3C5, svcs: nil, io: mask, level: level))
            try check(trial.wait == nil && attempt(mask) == (action == .reply))
            try check(!attempt(mask))
            if action == .reply {
                try check(trial.wait?.pc == "0x1234" && trial.wait?.level == level)
                try check(trial.wait?.irqMasked == true && trial.wait?.fiqMasked == true)
            } else { try check(trial.wait == nil) }
            try check(trial.trace.messagesForIOP == peer.trace.messagesForIOP && trial.trace.receivedByIOP.isEmpty)
            try check(trial.trace.log.count == 5 && trial.trace.sentByAP == peer.trace.sentByAP)
            let claim = VPhoneASCIOP.Pending(offset: 0x818, width: 4, store: nil)
            if action == .reply && level {
                try testGFXClaim(trial, io: mask, claim: claim, ack: ack)
                try check(active.claimGFX(claim, event: .nonempty, fifo: trial) == nil)
                try check(disabled.claimGFX(claim, event: .nonempty, fifo: trial) == nil)
                try check(remasked.claimGFX(claim, event: .nonempty, fifo: trial) == nil)
            } else {
                try check(mask.claimGFX(claim, event: .nonempty, fifo: trial) == nil)
            }
            try check(mask.claimGFX(claim, event: .adjacent, fifo: peer) == nil)
            try check(mask.gfxEvent == nil && mask.log.count == 4)
        }
        for line in [VPhoneASCIOP.InboxLine.first, .second, .nonempty, .adjacent, .smc, .timer, .display] {
            try check(!mask.canReceive(on: line))
            try check(!mask.inboxIRQ(pending: peer.trace.requestIRQ, line: line, edge: false))
            try check(mask.claimInbox(ipa: base + 0x818, line: line, pending: true) == nil)
        }
        try check(!mask.inboxIRQ(pending: true, line: nil, edge: true) && mask.log.count == 4)
        try check(!peer.trace.map.complete && peer.trace.requestedSystemEndpoints == nil)
        try check(peer.access(.init(offset: 0x4810, width: 8, store: nil)) == nil)
        try check(!peer.send(pair))
        for payload: UInt64 in [123, 0x0010_0000_000C_000B, 0x0010_0000_000D_000C,
                                0x0010_0000_000B_000C, 0x0010_0001_000C_000C, ack.data] {
            var invalid = enabled
            try check(invalid.send(.init(offset: 0x4820, first: payload, second: 0)))
            try check(try !invalid.service(action))
            try check(try invalid.trace.pendingMessages() == [.init(endpoint: 0, data: payload)])
            try check(!invalid.trace.awaitingReply && invalid.trace.messagesForIOP == 0)
            try check(invalid.trace.sentByAP.isEmpty && invalid.trace.receivedByAP.isEmpty)
        }
    }
    try check(try fifo.trace.pendingMessages() == [hello])
    try check(fifo.trace.sentByAP.isEmpty && fifo.trace.receivedByAP.isEmpty)
}

private func testGFXClaim(_ source: VPhoneGFXFIFO, io original: VPhoneASCIOP, claim: VPhoneASCIOP.Pending,
                          ack: VPhoneASCMailbox.Message) throws {
    let address = VPhoneGFXPlatform.Region.wrapper.virtualBase + 0x4810
    func decode(_ word: UInt32 = 0xA940_2908, esr: UInt64 = 0x9200_0006,
                far: UInt64? = nil, x8: UInt64? = nil) -> VPhoneASCFIFOTrace.Pair? {
        VPhoneGFXFIFO.inbox(word: word, syndrome: esr, far: far ?? address, x8: x8 ?? address)
    }
    for word: UInt32 in [0xA900_2908, 0xA940_2909, 0xA940_2508, 0xA940_2928, 0xA940_A908, 0xA9C0_2908] {
        try check(decode(word) == nil)
    }
    try check(decode(esr: 0x9200_0046) == nil && decode(x8: address + 8) == nil)
    try check(decode(far: address + 16, x8: address + 16) == nil)
    guard let pair = decode(), pair.offset == 0x4810, pair.first == nil, pair.second == nil else {
        throw TestFailure("Missing GFX inbox load")
    }
    var io = original, adjacent = original, fifo = source
    let status = VPhoneASCIOP.Pending(offset: 0x4110, width: 4, store: nil)
    try check(fifo.inboxStatus(status, io: io) == nil && fifo.receive(pair, io: io) == nil)
    for invalid in [VPhoneASCIOP.Pending(offset: 0x818, width: 8, store: nil),
                    .init(offset: 0x818, width: 4, store: 0), .init(offset: 0x81C, width: 4, store: nil)] {
        try check(io.claimGFX(invalid, event: .nonempty, fifo: fifo) == nil)
    }
    try check(io.gfxEvent == nil && io.log.count == 4)
    try check(adjacent.claimGFX(claim, event: .adjacent, fifo: fifo) == 0x40001)
    try check(adjacent.claimGFX(claim, event: .nonempty, fifo: fifo) == nil)
    try check(fifo.inboxStatus(status, io: adjacent) == nil && fifo.receive(pair, io: adjacent) == nil)
    try check(io.claimGFX(claim, event: .nonempty, fifo: fifo) == 0x40000)
    try check(io.claimGFX(claim, event: .nonempty, fifo: fifo) == nil)
    try check(!io.canReceive(on: .nonempty) && io.log.count == 5 && io.fifoMask == 0x1101)
    try check(io.log.last?.offset == 0x818 && io.log.last?.write == false && io.log.last?.value == 0x40000)
    try check(fifo.receive(pair, io: io) == nil)
    for invalid in [claim, .init(offset: 0x4110, width: 8, store: nil), .init(offset: 0x4110, width: 4, store: 1),
                    .init(offset: 0x4114, width: 4, store: nil)] {
        try check(fifo.inboxStatus(invalid, io: io) == nil)
    }
    try check(fifo.trace.log.count == 5 && fifo.inboxStatus(status, io: io) == 0x10_0101)
    try check(fifo.inboxStatus(status, io: io) == nil && fifo.receive(pair, io: adjacent) == nil)
    for invalid in [VPhoneASCFIFOTrace.Pair(offset: 0x4818, first: nil, second: nil),
                    .init(offset: 0x4810, first: 0, second: nil), .init(offset: 0x4810, first: nil, second: 0)] {
        try check(fifo.receive(invalid, io: io) == nil)
    }
    try check(fifo.trace.log.count == 6 && fifo.trace.messagesForIOP == 1 && fifo.trace.requestIRQ)
    try check(!fifo.mapCounter(after: 2, step: .counter))
    try check(fifo.trace.readingByIOP == nil && fifo.trace.receivedByIOP.isEmpty)
    let result = fifo.receive(pair, io: io)
    try check(result?.0 == ack.data && result?.1 == 0 && fifo.receive(pair, io: io) == nil)
    try check(fifo.trace.receivedByIOP == [ack] && fifo.trace.readingByIOP == nil)
    try check(fifo.trace.log.count == 8 && fifo.trace.messagesForIOP == 0 && !fifo.trace.requestIRQ)
    try check(!fifo.trace.map.complete && fifo.trace.requestedSystemEndpoints == nil)
    try check(source.trace.log.count == 5 && source.trace.messagesForIOP == 1 && original.gfxEvent == nil)
    try testGFXMap(fifo, io: io)
}

private func testGFXMap(_ source: VPhoneGFXFIFO, io original: VPhoneASCIOP) throws {
    let status = VPhoneASCIOP.Pending(offset: 0x4114, width: 4, store: nil)
    let offer = VPhoneASCFIFOTrace.Pair(offset: 0x4820, first: 0x0080_0000_0000_0003, second: 0)
    var fifo = source, io = original
    try check(!fifo.mapCounter(after: 2, step: nil) && fifo.mapCounter(after: 2, step: .counter))
    try check(!fifo.mapCounter(after: 3, step: .vector) && !fifo.sendMap(offer))
    try check(fifo.outboxStatus(status, io: io) == nil)
    try check(io.access(ipa: io.window.base + 0x4108, write: 0x10) == 0x10)
    try check(io.fifoMask == 0x1101 && io.gfxEvent == .nonempty)
    var stale = io
    try check(stale.access(ipa: stale.window.base + 0x4100, write: 0x11) == 0x11)
    try check(fifo.outboxStatus(status, io: stale) == nil)
    for invalid in [VPhoneASCIOP.Pending(offset: 0x4110, width: 4, store: nil),
                    .init(offset: 0x4114, width: 8, store: nil), .init(offset: 0x4114, width: 4, store: 1)] {
        try check(fifo.outboxStatus(invalid, io: io) == nil)
    }
    try check(fifo.trace.log.count == 8 && fifo.outboxStatus(status, io: io) == 0x21101)
    try check(fifo.outboxStatus(status, io: io) == nil && !fifo.mapCounter(after: 2, step: .status))
    try check(try !fifo.replyToMap())
    for invalid in [VPhoneASCFIFOTrace.Pair(offset: 0x4810, first: offer.first, second: 0),
                    .init(offset: 0x4820, first: nil, second: 0), .init(offset: 0x4820, first: offer.first, second: 1)] {
        try check(!fifo.sendMap(invalid))
    }
    for data: UInt64 in [0, 0x0010_0000_000C_000C, 0x0080_0001_0000_0003, 0x0080_0008_0000_0003] {
        var wrong = fifo
        try check(wrong.sendMap(.init(offset: 0x4820, first: data, second: 0)))
        try check(try !wrong.replyToMap())
        try check(try wrong.trace.pendingMessages() == [.init(endpoint: 0, data: data)])
        try check(wrong.trace.map.pages.isEmpty && wrong.trace.messagesForIOP == 0)
        try check(wrong.trace.receivedByAP == source.trace.receivedByAP && wrong.trace.sentByAP == source.trace.sentByAP)
    }
    var alternate = fifo
    try check(alternate.sendMap(.init(offset: 0x4820, first: 0x0088_0000_0000_0005, second: 0)))
    try check(try alternate.replyToMap())
    try check(alternate.trace.map.complete && alternate.trace.map.endpoints == [0, 2])
    try check(alternate.trace.sentByAP.last == .init(endpoint: 0, data: 0x0088_0000_0000_0000))
    try check(fifo.sendMap(offer) && !fifo.sendMap(offer))
    let message = VPhoneASCMailbox.Message(endpoint: 0, data: 0x0080_0000_0000_0003)
    try check(try fifo.trace.pendingMessages() == [message])
    try check(fifo.trace.log.count == 11 && fifo.trace.messagesForIOP == 0 && fifo.trace.map.pages.isEmpty)
    try check(!fifo.mapCounter(after: 3, step: .vector))
    try check(try fifo.replyToMap() && !fifo.replyToMap())
    try check(try fifo.trace.pendingMessages().isEmpty)
    try check(fifo.trace.receivedByAP == source.trace.receivedByAP + [message])
    try check(fifo.trace.sentByAP == source.trace.sentByAP + [.init(endpoint: 0, data: 0x0080_0000_0000_0001)])
    try check(fifo.trace.requestIRQ && fifo.trace.messagesForIOP == 1 && fifo.trace.receivedByIOP == source.trace.receivedByIOP)
    try check(fifo.trace.map.pages == [3] && !fifo.trace.map.complete && fifo.trace.map.endpoints == [0, 1])
    try check(fifo.trace.requestedSystemEndpoints == nil && !fifo.mapCounter(after: 3, step: .reply))
    try check(fifo.mapCounter(after: 3, step: .vector) && !fifo.mapCounter(after: 4, step: .vector))
}
