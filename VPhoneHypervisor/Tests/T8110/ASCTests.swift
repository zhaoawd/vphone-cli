import Foundation

func testD16Mailboxes(_ board: VPhoneD16Board) throws {
    let bus = try VPhoneD16Bus(board: board)
    let irq: UInt64 = 612
    let gfx = board.devices["gfx-asc"]!.base
    let dcp = board.devices["dcp"]!.base
    let ans = board.devices["ans"]!.base
    for role in VPhoneRTKit.Role.allCases { try bus.activate(role) }
    try bus.write(board.aic.base + 0x14, size: 4, value: 1)
    try bus.write(board.aic.base + VPhoneAIC2.maskClear + 4 * (irq / 32), size: 4, value: 1 << (irq % 32))
    try bus.write(gfx + 0x44, size: 4, value: 0x10)
    try bus.write(dcp + 0x44, size: 4, value: 0x10)
    try check(bus.irq)
    try check(try bus.read(board.aic.base + VPhoneAIC2.event, size: 4) == 0x10000 + irq)
    try check(try bus.read(ans + 0x48, size: 4) == 2)
    try check(try bus.read(gfx + 0x8830, size: 8) == 0x0010_0000_000C_000B)
    try check(try bus.read(gfx + 0x8838, size: 8) == 0)
    try bus.write(board.aic.base + VPhoneAIC2.maskClear + 4 * (irq / 32), size: 4, value: 1 << (irq % 32))
    try check(!bus.irq)
    try check(try bus.read(dcp + 0x8114, size: 4) & 0x20000 == 0)
    try check(try bus.read(gfx + 0x8114, size: 4) & 0x20000 != 0)
    try rejects { _ = try bus.read(gfx + 0x8830, size: 4) }
    try bus.write(gfx + 0x8800, size: 8, value: 0x0020_0000_000B_000B)
    try bus.write(gfx + 0x8808, size: 8, value: 0)
    try check(bus.irq)
    try check(try bus.coprocessor(.graphics).service.version == 11)
    try check(try bus.coprocessor(.display).service.version == nil)
    try check(try bus.coprocessor(.storage).service.version == nil)
    let lab = try VPhoneD16Bus(board: board)
    let gfxSession = try VPhoneRTKitDiagnostic(lab, .graphics)
    let displaySession = try VPhoneRTKitDiagnostic(lab, .display)
    let storageSession = try VPhoneRTKitDiagnostic(lab, .storage)
    try check(try gfxSession.start().endpoints == [32, 33])
    try check(try displaySession.start().endpoints == [32, 55])
    try check(try storageSession.start().endpoints.isEmpty)
    try gfxSession.send(0x0081_0080_0000_4000, endpoint: 32)
    try gfxSession.send(0x0083_0000_0000_0002, endpoint: 33)
    let controller = try lab.coprocessor(.graphics)
    try check(controller.pop() == .initialize(0x80_0000_4000))
    try check(controller.pop() == .doorbell(2))
    let epoch = controller.epoch
    try rejects { try controller.publishEvent(epoch: epoch) { throw VPhoneT8110Error("Failed writeback") } }
    try rejects { _ = try gfxSession.receive() }
    try controller.publishEvent(epoch: epoch) {}
    try check(try gfxSession.receive() == .init(endpoint: 32, data: 0x0042_0000_0000_0000))
    _ = try gfxSession.start()
    try rejects { try controller.publishEvent(epoch: epoch) { throw TestFailure("Accepted stale completion") } }
    try displaySession.send(0x1234, endpoint: 55)
    try check(try lab.coprocessor(.display).pop() == .display(.init(endpoint: 55, data: 0x1234)))
}

func testASCIOPMailbox(_ buffers: VPhoneDCPServiceMemory? = nil) throws {
    var trace = try VPhoneASCFIFOTrace()
    try check(trace.transfer(.init(offset: 0x4820, first: 55, second: 256)) == nil)
    try check(trace.transfer(.init(offset: 0x4810, first: nil, second: nil)) == nil)
    try check(trace.transfer(.init(offset: 0x4820, first: nil, second: 1)) == nil)
    try check(trace.log.isEmpty)
    try check(trace.transfer(.init(offset: 0x4820, first: 35, second: 0x37))?.0 == 35)
    try check(trace.log.count == 2)
    try check(trace.access(.init(offset: 0x8114, width: 8, store: nil)) == nil)
    let restore = VPhoneASCIOP.Pending(offset: 0x8114, width: 4, store: 0x100101)
    try check(trace.access(restore) == nil)
    try check(trace.access(.init(offset: 0x8114, width: 4, store: 1)) == nil)
    try check(trace.access(.init(offset: 0x8114, width: 4, store: nil)) == 0x100101)
    var stale = trace
    try check(stale.transfer(.init(offset: 0x4820, first: 9, second: 1)) != nil)
    try check(stale.access(restore) == nil)
    try check(trace.access(.init(offset: 0x8114, width: 4, store: 0x100100)) == nil)
    try check(trace.access(.init(offset: 0x8114, width: 8, store: 0x100101)) == nil)
    try check(trace.access(restore) == 0x100101 && trace.access(restore) == nil)
    for _ in 0 ..< 2 { try check(try trace.pendingMessages() == [.init(endpoint: 0x37, data: 35)]) }
    try trace.replyToHello()
    try check(trace.receivedByAP.isEmpty && trace.messagesForIOP == 0)
    for unsupported: UInt64 in [0x0010_0000_000B_000B, 0x0010_0000_000D_000D, 0x0010_0100_000C_000C] {
        var other = try VPhoneASCFIFOTrace()
        try check(other.transfer(.init(offset: 0x4820, first: unsupported, second: 0)) != nil)
        try other.replyToHello()
        try check(other.receivedByAP.isEmpty && other.messagesForIOP == 0)
        try check(try other.pendingMessages().first?.data == unsupported)
    }
    var live = try VPhoneASCFIFOTrace()
    try live.wake()
    try rejects { try live.wake() }
    let word: UInt64 = 0x0010_0000_000C_000C
    try check(live.transfer(.init(offset: 0x4820, first: word, second: 0)) != nil)
    var delayed = live
    try delayed.receiveHello()
    try delayed.receiveHello()
    try check(delayed.awaitingReply && delayed.messagesForIOP == 1 && delayed.sentByAP.count == 1)
    try check(try delayed.pendingMessages().isEmpty && delayed.receivedByAP.count == 1)
    try delayed.replyToHello()
    try delayed.replyToHello()
    try live.replyToHello()
    try live.replyToHello()
    try check(live.receivedByAP == [.init(endpoint: 0, data: word)])
    try check(try live.pendingMessages().isEmpty)
    try check(live.sentByAP.count == 2 && live.messagesForIOP == 2)
    try check(!delayed.awaitingReply && delayed.sentByAP == live.sentByAP && delayed.messagesForIOP == 2)
    let read = VPhoneASCFIFOTrace.Pair(offset: 0x4810, first: nil, second: nil)
    try check(delayed.access(.init(offset: 0x4818, width: 8, store: nil)) == nil)
    for _ in 0 ..< 2 {
        try check(delayed.access(.init(offset: 0x4810, width: 8, store: nil)) == delayed.sentByAP[0].data)
        try check(delayed.readingByIOP == delayed.sentByAP[0] && delayed.receivedByIOP.isEmpty)
    }
    try check(delayed.access(.init(offset: 0x4818, width: 4, store: nil)) == nil)
    try check(delayed.receivedByIOP.isEmpty && delayed.messagesForIOP == 2)
    try check(delayed.access(.init(offset: 0x4818, width: 8, store: nil)) == 0)
    try check(delayed.readingByIOP == nil && delayed.receivedByIOP == [delayed.sentByAP[0]])
    try check(delayed.transfer(read)?.0 == delayed.sentByAP[1].data)
    try check(delayed.receivedByIOP == delayed.sentByAP && delayed.messagesForIOP == 0)
    try check(live.transfer(read)?.0 == 0x0060_0000_0000_0220)
    try check(live.transfer(read)?.0 == 0x0020_0000_000C_000C)
    try check(live.messagesForIOP == 0 && live.transfer(read) == nil)
    try check(live.receivedByIOP == live.sentByAP && live.readingByIOP == nil)
    try check(live.transfer(.init(offset: 0x4820, first: 0x0080_0000_0000_051F, second: 0)) != nil)
    try live.replyToMap()
    try check(live.map.endpoints == [0, 1, 2, 3, 4, 8, 10] && !live.map.complete)
    try live.startSystemEndpoints()
    try check(live.messagesForIOP == 1)
    try check(live.transfer(read)?.0 == 0x0080_0000_0000_0001)
    for (word, endpoint): (UInt64, UInt64) in [
        (0x0080_0000_0000_051F, 0), (0x0088_0002_0000_0000, 0),
        (0x0088_0011_0000_0000, 0), (0x0088_0001_0000_0000, 1), (0x0070_0000_0000_0020, 0),
    ] {
        var bad = live
        try check(bad.transfer(.init(offset: 0x4820, first: word, second: endpoint)) != nil)
        try bad.replyToMap()
        try check(bad.map == live.map && bad.receivedByAP == live.receivedByAP && bad.messagesForIOP == 0)
        try check(try bad.pendingMessages() == [.init(endpoint: UInt8(endpoint), data: word)])
    }
    let iomfb = buffers?.iomfbBase != nil
    let boot = iomfb || buffers?.afkBase != nil
    let lastPage: UInt64 = 0x0088_0001_8000_0001 | (iomfb ? 1 << 23 : 0) | (boot ? 1 << 3 : 0)
    try check(live.transfer(.init(offset: 0x4820, first: lastPage, second: 0)) != nil)
    try live.replyToMap()
    try live.startSystemEndpoints()
    try check(live.messagesForIOP == 1)
    try check(live.transfer(read)?.0 == 0x0088_0001_0000_0000)
    let expected: [UInt8] = iomfb ? [32, 35, 55, 63] : (boot ? [32, 35, 63] : [32, 63])
    try check(live.map.complete && live.map.endpoints.filter { $0 >= 32 } == expected)
    let report = VPhoneASCFIFOTrace.Pair(offset: 0x4820, first: 0x0010_4000_0000_0000, second: 4)
    if let buffers {
        var early = live
        try check(early.transfer(report) != nil)
        try early.replyToBuffer(buffers)
        try check(try early.pendingMessages().count == 1 && early.messagesForIOP == 0)
    }
    try live.startSystemEndpoints()
    try check(live.messagesForIOP == 5)
    for ep: UInt64 in [1, 2, 3, 4, 8] {
        try check(live.transfer(read)?.0 == 0x0050_0000_0000_0002 | ep << 32)
    }
    try live.startSystemEndpoints()
    try check(live.messagesForIOP == 0 && live.receivedByIOP == live.sentByAP)
    if let buffers {
        for (word, ep): (UInt64, UInt64) in [
            (0x0011_0008_004F_B001, 1), (0x0011_0008_004E_2000, 1), (0x0011_0008_0050_3000, 1),
            (0x0011_0000_0000_0000, 1), (0x0010_4000_0000_0000, 8), (0x0010_4000_0000_0001, 4),
            (0x0010_3000_0000_0000, 4), (0x1010_4000_0000_0000, 4),
        ] {
            var bad = live
            try check(bad.transfer(.init(offset: 0x4820, first: word, second: ep)) != nil)
            try bad.replyToBuffer(buffers)
            try check(try bad.pendingMessages() == [.init(endpoint: UInt8(ep), data: word)])
            try check(bad.receivedByAP == live.receivedByAP && bad.messagesForIOP == 0)
        }
        for address: UInt64 in [0x8_004E_3000, 0x8_0050_2000] {
            var edge = live
            try check(edge.transfer(.init(offset: 0x4820, first: 0x0011_0000_0000_0000 | address, second: 1)) != nil)
            try edge.replyToBuffer(buffers)
            try check(try edge.pendingMessages().isEmpty && edge.messagesForIOP == 0)
        }
        let crash = VPhoneASCFIFOTrace.Pair(offset: 0x4820, first: 0x0011_0008_004F_B000, second: 1)
        try check(live.transfer(crash) != nil && live.transfer(report) != nil)
        try live.replyToBuffer(buffers)
        try check(live.receivedByAP.last?.endpoint == 1 && live.messagesForIOP == 0)
        try live.replyToBuffer(buffers)
        try check(live.receivedByAP.last?.endpoint == 4 && live.messagesForIOP == 1)
        let notice = VPhoneASCFIFOTrace.Pair(offset: 0x4820, first: 12 << 52, second: 4)
        var premature = live
        try check(premature.transfer(notice) != nil)
        try premature.acknowledgeIOReport()
        try check(try premature.pendingMessages().count == 1 && premature.messagesForIOP == 1)
        try check(live.transfer(read)?.0 == 0x0010_4008_0154_8000 && live.receivedByIOP.last?.endpoint == 4)
        try check(live.receivedByIOP == live.sentByAP)
        for duplicate in [crash, report] {
            var bad = live
            try check(bad.transfer(duplicate) != nil)
            try bad.replyToBuffer(buffers)
            try check(try bad.pendingMessages().count == 1 && bad.messagesForIOP == 0)
        }
        for (data, ep): (UInt64, UInt64) in [(12 << 52 | 1, 4), (12 << 52, 0), (11 << 52, 4), (8 << 52, 1)] {
            var bad = live
            try check(bad.transfer(.init(offset: 0x4820, first: data, second: ep)) != nil)
            try bad.acknowledgeIOReport()
            try check(try bad.pendingMessages() == [.init(endpoint: UInt8(ep), data: data)] && bad.messagesForIOP == 0)
        }
        for word: UInt64 in [12 << 52, 8 << 52] {
            try check(live.transfer(.init(offset: 0x4820, first: word, second: 4)) != nil)
            try live.replyToBuffer(buffers)
            try check(live.messagesForIOP == 0)
            try live.acknowledgeIOReport()
            try live.acknowledgeIOReport()
            try check(live.messagesForIOP == 1 && live.transfer(read)?.0 == word)
            try check(live.receivedByAP.last == live.receivedByIOP.last && live.receivedByIOP.last?.endpoint == 4)
        }
        try testDCPPower(live, buffers)
    }
    var box = VPhoneASCMailbox()
    try rejects { try box.writeIOP(0x4110, 4, 1) }
    try box.write(0x44, 4, 0x10)
    try box.writeIOP(0x4110, 4, 1)
    try box.writeIOP(0x4114, 4, 1)
    for address: UInt64 in [0x4120, 0x8110, 0x8114, 0x8808, 0x8830] {
        try rejects { _ = try box.readIOP(address, 4) }
        try rejects { try box.writeIOP(address, 4, 1) }
    }
    try rejects { _ = try box.readIOP(0x4810, 8) }
    try rejects { try box.writeIOP(0x4828, 8, 0) }
    try rejects { try box.writeIOP(0x4820, 4, 1) }
    try box.write(0x8800, 8, 0xCAFE)
    try box.writeIOP(0x4820, 8, 0xBEEF)
    try check(try box.readIOP(0x4110, 4) == 0x20001)
    try check(try box.read(0x8114, 4) == 0x20001)
    try rejects { try box.writeIOP(0x4828, 8, 256) }
    try box.write(0x8808, 8, 0x21)
    try box.writeIOP(0x4828, 8, 0x37)
    try check(box.irqLevels == [true, false, true, false])
    try rejects { _ = try box.readIOP(0x4818, 8) }
    for _ in 0 ..< 2 {
        try check(try box.readIOP(0x4810, 8) == 0xCAFE)
        try check(try box.read(0x8830, 8) == 0xBEEF)
    }
    try check(box.receive() == nil)
    try check(try box.readIOP(0x4818, 8) == 0x21)
    try check(try box.read(0x8838, 8) == 0x37)
    try check(box.irqLevels == [false, true, false, true])
    try box.writeIOP(0x4820, 8, 0x44)
    try box.write(0x44, 4, 0)
    try box.write(0x44, 4, 0x10)
    try rejects { try box.writeIOP(0x4828, 8, 1) }
}

private func testDCPPower(_ ready: VPhoneASCFIFOTrace, _ buffers: VPhoneDCPServiceMemory) throws {
    var peer = ready
    let iop: UInt64 = 7 << 52 | 0x20
    let ap: UInt64 = 11 << 52 | 0x20
    try check(peer.power == .waitingForIOP)
    try peer.startDisplayEndpoint(32)
    try check(peer.messagesForIOP == 0)
    for (word, ep): (UInt64, UInt64) in [(ap, 0), (iop, 4), (iop | 0x200, 0), (7 << 52, 0)] {
        var bad = peer
        try check(bad.transfer(.init(offset: 0x4820, first: word, second: ep)) != nil)
        try bad.advancePower()
        try check(try bad.pendingMessages().count == 1 && bad.messagesForIOP == 0 && bad.power == .waitingForIOP)
    }
    try check(peer.transfer(.init(offset: 0x4820, first: iop, second: 0)) != nil)
    try peer.advancePower()
    try peer.advancePower()
    try check(peer.messagesForIOP == 1 && peer.power == .waitingForAP)
    var logging = peer
    try check(logging.transfer(.init(offset: 0x4810, first: nil, second: nil))?.0 == ap)
    try testDCPSyslog(logging, buffers)
    try check(peer.transfer(.init(offset: 0x4820, first: ap, second: 0)) != nil)
    try peer.advancePower()
    try check(try peer.pendingMessages().count == 1 && peer.power == .waitingForAP)
    try check(peer.transfer(.init(offset: 0x4810, first: nil, second: nil))?.0 == ap)
    try peer.advancePower()
    try check(try peer.pendingMessages().isEmpty && peer.power == .online && peer.receivedByIOP == peer.sentByAP)
    var display = peer
    for endpoint: UInt8 in [0, 4, 63] { try display.startDisplayEndpoint(endpoint) }
    if buffers.iomfbBase == nil { try display.startDisplayEndpoint(55) }
    try check(display.messagesForIOP == 0)
    try display.startDisplayEndpoint(32)
    try check(display.messagesForIOP == 1)
    try check(display.transfer(.init(offset: 0x4810, first: nil, second: nil))?.0 == 0x0050_0020_0000_0002)
    try display.startDisplayEndpoint(32)
    try check(display.messagesForIOP == 0 && display.receivedByIOP.last?.endpoint == 0)
    if let base = buffers.iomfbBase { try testDCPSharedMemory(peer, buffers, base) }
    try testDCPAFK(peer, link: .boot, advertised: buffers.iomfbBase != nil || buffers.afkBase != nil)
    if let base = buffers.afkBase { try testAFKBuffer(peer, buffers, base) }
    try testDCPAFK(peer, link: .system, advertised: true)
    try check(peer.transfer(.init(offset: 0x4820, first: ap, second: 0)) != nil)
    try peer.advancePower()
    try check(try peer.pendingMessages().count == 1 && peer.power == .online && peer.messagesForIOP == 0)
}

private func testDCPAFK(_ online: VPhoneASCFIFOTrace, link: VPhoneDCPAFKLink, advertised: Bool) throws {
    var peer = online
    let endpoint = link.rawValue
    let read = VPhoneASCFIFOTrace.Pair(offset: 0x4810, first: nil, second: nil)
    try peer.beginAFK(link)
    try check(peer.messagesForIOP == 0)
    try peer.startDisplayEndpoint(endpoint)
    try peer.beginAFK(link)
    try check(peer.messagesForIOP == (advertised ? 1 : 0))
    if advertised {
        let start: UInt64 = link == .system ? 0x0050_0020_0000_0002 : 0x0050_0023_0000_0002
        try check(peer.transfer(read)?.0 == start && peer.receivedByIOP.last?.endpoint == 0)
        try peer.beginAFK(link == .system ? .boot : .system)
        try check(peer.messagesForIOP == 0)
        try peer.beginAFK(link)
        try peer.beginAFK(link)
        try check(peer.messagesForIOP == 1)
        try check(peer.transfer(read)?.0 == 0x0080_0000_0000_0000 && peer.receivedByIOP.last?.endpoint == endpoint)
        try peer.beginAFK(link)
        try check(peer.messagesForIOP == 0)
    }
}

private func testDCPSharedMemory(_ online: VPhoneASCFIFOTrace, _ buffers: VPhoneDCPServiceMemory, _ base: UInt64) throws {
    let read = VPhoneASCFIFOTrace.Pair(offset: 0x4810, first: nil, second: nil)
    let request = VPhoneASCFIFOTrace.Pair(offset: 0x4820, first: 0xD30100, second: 55)
    var peer = online
    try peer.startDisplayEndpoint(55)
    var early = peer
    try check(early.transfer(request) != nil)
    try early.offerDisplayMemory(buffers)
    try check(try early.pendingMessages().count == 1 && early.messagesForIOP == 1)
    try check(peer.transfer(read)?.0 == 0x0050_0037_0000_0002)
    for (word, ep): (UInt64, UInt64) in [(0xD30100, 32), (0xD30101, 55), (0x100, 55), (1, 55)] {
        var bad = peer
        try check(bad.transfer(.init(offset: 0x4820, first: word, second: ep)) != nil)
        try bad.offerDisplayMemory(buffers)
        try check(try bad.pendingMessages().count == 1 && bad.messagesForIOP == 0)
    }
    try check(peer.transfer(request) != nil)
    try peer.offerDisplayMemory(buffers)
    try check(peer.transfer(read)?.0 == base << 16 | 0x40 && peer.receivedByIOP.last?.endpoint == 55)
    try testDCPCommand(peer, buffers)
    try check(peer.transfer(request) != nil)
    try peer.offerDisplayMemory(buffers)
    try check(try peer.pendingMessages().count == 1 && peer.messagesForIOP == 0)
}

private func testDCPCommand(_ assigned: VPhoneASCFIFOTrace, _ buffers: VPhoneDCPServiceMemory) throws {
    let command = try VPhoneDCPCommand.start()
    let initialized: UInt64 = 0x0080_15A5_C96B_0101
    var shared = Data(count: VPhoneDCPIOMFB.sharedSize)
    for (word, endpoint): (UInt64, UInt64) in [(initialized, 32), (0xD30100, 55), (0x102, 55)] {
        var bad = assigned
        try check(bad.transfer(.init(offset: 0x4820, first: word, second: endpoint)) != nil)
        try shared.withUnsafeMutableBytes { try bad.sendDisplayCommand(command, buffers, $0) }
        try check(try bad.pendingMessages().count == 1 && bad.messagesForIOP == 0)
    }
    try check(shared.prefix(16).allSatisfy { $0 == 0 })
    var peer = assigned
    let notification = VPhoneASCFIFOTrace.Pair(offset: 0x4820, first: initialized, second: 55)
    try check(peer.transfer(notification) != nil)
    var short = Data(count: 15)
    try short.withUnsafeMutableBytes { try peer.sendDisplayCommand(command, buffers, $0) }
    try check(try peer.pendingMessages().count == 1 && short.allSatisfy { $0 == 0 })
    try shared.withUnsafeMutableBytes { try peer.sendDisplayCommand(command, buffers, $0) }
    let packet = try VPhoneDCPPacket(shared.prefix(16))
    try check(packet.tag == "A401" && packet.input.isEmpty && packet.outputBytes == 4)
    try check(shared.u32(12) == 0xA5A5_A5A5 && shared[16] == 0)
    let ack = VPhoneASCFIFOTrace.Pair(offset: 0x4820, first: 0x242, second: 55)
    var early = peer
    try check(early.transfer(ack) != nil)
    try early.receiveDisplayAck(command)
    try check(try early.pendingMessages().count == 1)
    try check(peer.transfer(.init(offset: 0x4810, first: nil, second: nil))?.0 == 0x10_0000_0202)
    try check(peer.receivedByIOP.last?.endpoint == 55)
    for (word, ep): (UInt64, UInt64) in [(0x242, 32), (0x342, 55), (0x202, 55), (0x10242, 55)] {
        var bad = peer
        try check(bad.transfer(.init(offset: 0x4820, first: word, second: ep)) != nil)
        try bad.receiveDisplayAck(command)
        try check(try bad.pendingMessages().count == 1)
    }
    var completed = peer
    try check(completed.transfer(ack) != nil)
    try completed.receiveDisplayAck(command)
    try check(try completed.pendingMessages().isEmpty && completed.receivedByAP.last?.data == 0x242)
    try check(completed.transfer(ack) != nil)
    try completed.receiveDisplayAck(command)
    try check(try completed.pendingMessages().count == 1)
    shared.putLE(UInt32(0), at: 12)
    try check(peer.transfer(notification) != nil)
    try shared.withUnsafeMutableBytes { try peer.sendDisplayCommand(command, buffers, $0) }
    try check(try peer.pendingMessages().count == 1 && peer.messagesForIOP == 0 && shared.u32(12) == 0)
}

private func testDCPSyslog(_ started: VPhoneASCFIFOTrace, _ buffers: VPhoneDCPServiceMemory) throws {
    var peer = started
    let request: UInt64 = 0x0010_3000_0000_0000
    let setup: UInt64 = 0x0080_0000_8000_003F
    func rejected(_ word: UInt64, _ ep: UInt64 = 2) throws {
        var bad = peer
        try check(bad.transfer(.init(offset: 0x4820, first: word, second: ep)) != nil)
        try bad.configureSyslog(buffers)
        try check(try bad.pendingMessages().count == 1 && bad.messagesForIOP == 0)
    }
    try rejected(request)
    try rejected(setup, 8)
    try rejected(setup | 0x100)
    try rejected(8 << 52 | 0xFF00_00FF)
    try rejected(8 << 52)
    try check(peer.transfer(.init(offset: 0x4820, first: setup, second: 2)) != nil)
    try peer.configureSyslog(buffers)
    try check(peer.syslog?.entryCount == 63 && peer.syslog?.messageSize == 128)
    try check(try peer.pendingMessages().isEmpty && peer.messagesForIOP == 0)
    try rejected(setup)
    try rejected(request | 0x1000)
    try rejected(1 << 52 | 4 << 44)
    try check(peer.transfer(.init(offset: 0x4820, first: request, second: 2)) != nil)
    try peer.configureSyslog(buffers)
    try check(peer.messagesForIOP == 1)
    let last: UInt64 = 5 << 52 | 62
    let send = VPhoneASCFIFOTrace.Pair(offset: 0x4820, first: last, second: 2)
    var early = peer
    var page = [UInt8](repeating: 0, count: VPhoneDCPSyslog.byteCount)
    let start = 62 * 160
    page.replaceSubrange(start + 8 ..< start + 12, with: "test".utf8)
    page.replaceSubrange(start + 32 ..< start + 39, with: "loaded\n".utf8)
    try check(early.transfer(send) != nil)
    try page.withUnsafeBytes { try early.collectSyslog($0) }
    try check(try early.pendingMessages().count == 1 && early.messagesForIOP == 1)
    try check(peer.transfer(.init(offset: 0x4810, first: nil, second: nil))?.0 == request | buffers.syslogBase!)
    try check(peer.receivedByIOP.last?.endpoint == 2)
    try rejected(request)
    for (word, ep): (UInt64, UInt64) in [(last + 1, 2), (last | 0x100, 2), (last, 1), (6 << 52, 2)] {
        var bad = peer
        try check(bad.transfer(.init(offset: 0x4820, first: word, second: ep)) != nil)
        try page.withUnsafeBytes { try bad.collectSyslog($0) }
        try check(try bad.pendingMessages().count == 1 && bad.messagesForIOP == 0 && bad.syslog?.records.isEmpty == true)
    }
    try check(peer.transfer(send) != nil)
    try page.prefix(start + 159).withUnsafeBytes { try peer.collectSyslog($0) }
    try check(try peer.pendingMessages().count == 1 && peer.messagesForIOP == 0)
    try page.withUnsafeBytes { try peer.collectSyslog($0) }
    page[start + 8] = 0
    try check(peer.syslog?.records.first?.index == 62 && peer.syslog?.records.first?.context == "test")
    try check(peer.syslog?.records.first?.message == "loaded")
    try check(peer.transfer(.init(offset: 0x4810, first: nil, second: nil))?.0 == last)
    try check(peer.receivedByIOP.last == peer.receivedByAP.last)
    // Service messages and logs may reuse the same FIFO slots. Limit
    // the trace separately and preserve the next message at the limit.
    let traceCount = 128
    let before = peer.syslog?.records.count ?? 0
    let remaining = traceCount - peer.sentByAP.count
    for _ in 0 ..< remaining {
        try check(peer.transfer(send) != nil)
        try page.withUnsafeBytes { try peer.collectSyslog($0) }
        try check(peer.transfer(.init(offset: 0x4810, first: nil, second: nil))?.0 == last)
    }
    try check(peer.sentByAP.count == traceCount && peer.messagesForIOP == 0)
    try check(peer.transfer(send) != nil)
    try rejects { try page.withUnsafeBytes { try peer.collectSyslog($0) } }
    try check(try peer.pendingMessages().count == 1 && peer.messagesForIOP == 0)
    try check(peer.syslog?.records.count == before + remaining)
}

func testASC() throws {
    try testASCIOPMailbox()
    try testGFXRTKitMailbox()
    try testRTKit()
    var asc = VPhoneASCMailbox()
    try check(try asc.read(0x48, 4) == 2)
    try check(asc.irqLevels == [false, false, false, false])
    try rejects { try asc.write(0x8800, 8, 1) }
    try asc.write(0x44, 4, 0x10)
    try check(try asc.read(0x48, 4) == 1)
    try check(asc.irqLevels == [false, true, false, true])
    try check(try asc.read(0x8110, 4) & (1 << 17) != 0)
    try rejects { try asc.write(0x8808, 8, 1) }
    try rejects { _ = try asc.read(0x8830, 8) }
    try rejects { try asc.write(0x8800, 4, 1) }
    try asc.write(0x8800, 8, 0x83_0000_0000_0007)
    try check(asc.receive() == nil)
    try asc.write(0x8808, 8, 0x21)
    try check(asc.irqLevels == [true, false, false, true])
    try check(asc.receive() == .init(endpoint: 0x21, data: 0x83_0000_0000_0007))
    try check(asc.receive() == nil)
    try asc.send(.init(endpoint: 0x20, data: 0x42_0000_0000_0000))
    try check(asc.irqLevels == [false, true, true, false])
    try rejects { _ = try asc.read(0x8838, 8) }
    try check(try asc.read(0x8830, 8) == 0x42_0000_0000_0000)
    try check(try asc.read(0x8830, 8) == 0x42_0000_0000_0000)
    try check(try asc.read(0x8838, 8) & 0xFF == 0x20)
    try rejects { _ = try asc.read(0x8838, 8) }
    try check(asc.irqLevels == [false, true, false, true])
    for i in 0 ..< 16 {
        try asc.send(.init(endpoint: 0, data: UInt64(i)))
    }
    try check(try asc.read(0x8114, 4) & (1 << 16) != 0)
    try rejects { try asc.send(.init(endpoint: 0, data: 17)) }
    try check(try asc.read(0x8114, 4) & (1 << 18) != 0)
    for i in 0 ..< 16 {
        try check(try asc.read(0x8830, 8) == UInt64(i))
        _ = try asc.read(0x8838, 8)
        try asc.send(.init(endpoint: 0, data: UInt64(i + 16)))
    }
    try check(try asc.read(0x8830, 8) == 16)
    try asc.write(0x44, 4, 0)
    try asc.write(0x44, 4, 16)
    try rejects { _ = try asc.read(0x8838, 8) }
    try check(try asc.read(0x8114, 4) == 0x20001)
    try asc.write(0x8114, 4, 0)
    try check(asc.irqLevels == [false, true, false, false])
    try rejects { try asc.send(.init(endpoint: 0x20, data: 11)) }
}

private func testRTKit() throws {
    var dcp = VPhoneRTKit(.display)
    try check(dcp.hello == 0x0010_0000_000C_000C)
    try rejects { _ = try dcp.manage(0x0020_0000_000B_000B) }
    try check(try dcp.manage(0x0020_0000_000C_000C) != nil)
    let gfx = VPhoneASC(.graphics)
    func send(_ message: UInt64, _ endpoint: UInt8 = 0) throws {
        try gfx.write(0x8800, 8, message)
        try gfx.write(0x8808, 8, UInt64(endpoint))
    }
    func expect(_ message: UInt64) throws {
        try check(try gfx.read(0x8830, 8) == message)
        try check(try gfx.read(0x8838, 8) == 0)
    }
    try gfx.write(0x44, 4, 16)
    try expect(0x0010_0000_000C_000B)
    try rejects { try send(0x0020_0000_000D_000D) }
    try rejects { try send(0x0050_0020_0000_0002) }
    try send(0x0060_0000_0000_0220)
    try expect(0x0070_0000_0000_0020)
    try send(0x0020_0000_000C_000C)
    try expect(0x0080_0000_0000_0001)
    try rejects { try send(0x0088_0001_0000_0000) }
    try send(0x0080_0000_0000_0001)
    try expect(0x0088_0001_0000_0003)
    try send(0x0088_0001_0000_0000)
    try send(0x00B0_0000_0000_0020)
    try expect(0x00B0_0000_0000_0020)
    try check(gfx.service.ready)
    try rejects { try send(0x0050_0037_0000_0002) }
    try rejects { try send(0x0083_0000_0000_0008, 0x21) }
    try send(0x0050_0020_0000_0002)
    try send(0x0050_0021_0000_0002)
    try rejects { try send(0x0083_0000_0000_0008, 0x21) }
    try send(0x0081_0008_5555_0000, 0x20)
    try send(0x0083_0000_0000_0008, 0x21)
    try check(gfx.pop() == .initialize(0x8_5555_0000))
    try check(gfx.pop() == .doorbell(8))
    try check(gfx.pop() == nil)
    // No implicit successful completion when the firmware has no handler.
    try check(try gfx.read(0x8114, 4) & (1 << 17) != 0)
    try rejects { try send(0x0083_0000_0001_0008, 0x21) }
    try send(0x0030_0000_0000_00AB)
    try expect(0x0040_0000_0000_00AB)
    try gfx.write(0x44, 4, 0)
    try check(!gfx.service.ready && gfx.service.started.isEmpty)
    try gfx.write(0x44, 4, 16)
    try expect(0x0010_0000_000C_000B)
    try rejects { try send(0x0081_0008_5555_0000, 0x20) }
}

private func testGFXRTKitMailbox() throws {
    let read = VPhoneASCFIFOTrace.Pair(offset: 0x4810, first: nil, second: nil)
    let builtIn: Range<UInt64> = 0x8_000F_0000 ..< 0x8_000F_8000
    var peer = try VPhoneASCFIFOTrace()
    try peer.wake()
    try check(peer.transfer(.init(offset: 0x4820, first: 0x0010_0000_000C_000C, second: 0)) != nil)
    try peer.replyToHello()
    try check(peer.transfer(read)?.0 == 0x0060_0000_0000_0220)
    try check(peer.transfer(read)?.0 == 0x0020_0000_000C_000C)

    // Advertise exact observed G14P endpoint map: [0, 1, 32, 33] (pages [3, 3]).
    try check(peer.transfer(.init(offset: 0x4820, first: 0x0080_0000_0000_0003, second: 0)) != nil)
    try peer.replyToMap()
    try check(peer.transfer(read)?.0 == 0x0080_0000_0000_0001)
    try check(peer.transfer(.init(offset: 0x4820, first: 0x0088_0001_0000_0003, second: 0)) != nil)
    try peer.replyToMap()
    try check(peer.transfer(read)?.0 == 0x0088_0001_0000_0000)
    try check(peer.map.complete && peer.map.pages == [3, 3] && peer.map.endpoints == [0, 1, 32, 33])

    // Reject crashlog announcement before STARTEP(1) is sent and consumed by IOP.
    let validCrash: UInt64 = 0x0010_8008_000F_0000
    var early = peer
    try check(early.transfer(.init(offset: 0x4820, first: validCrash, second: 1)) != nil)
    try early.acceptGFXCrashlog(builtIn: builtIn)
    try check(try early.pendingMessages().count == 1)

    // startSystemEndpoints() selects only [1] (crashlog) on G14P.
    try peer.startSystemEndpoints()
    try check(peer.requestedSystemEndpoints == [1] && peer.messagesForIOP == 1)
    var unconsumed = peer
    try check(unconsumed.transfer(.init(offset: 0x4820, first: validCrash, second: 1)) != nil)
    try unconsumed.acceptGFXCrashlog(builtIn: builtIn)
    try check(try unconsumed.pendingMessages().count == 1)
    try check(peer.transfer(read)?.0 == 0x0050_0001_0000_0002)

    // Reject malformed GFX crashlog announcements (wrong ep, type, size, alignment, or base).
    for (word, ep): (UInt64, UInt64) in [
        (validCrash, 0),
        (validCrash, 4),
        (0x0020_8008_000F_0000, 1),
        (0x0011_0008_000F_0000, 1),
        (0x0010_0008_000F_0000, 1),
        (0x0010_8008_000F_0001, 1),
        (0x0010_8008_000F_1000, 1),
        (0x0010_8008_000F_C000, 1),
        (0x0010_8000_0000_0000, 1),
    ] {
        var bad = peer
        try check(bad.transfer(.init(offset: 0x4820, first: word, second: ep)) != nil)
        try bad.acceptGFXCrashlog(builtIn: builtIn)
        try check(try bad.pendingMessages() == [.init(endpoint: UInt8(ep), data: word)] && bad.messagesForIOP == 0)
    }

    // Valid built-in _RTK_EXT_SHD_DTA crashlog announcement is accepted with zero AP reply, and rejects duplicates.
    try check(peer.transfer(.init(offset: 0x4820, first: validCrash, second: 1)) != nil)
    try peer.acceptGFXCrashlog(builtIn: builtIn)
    try check(try peer.pendingMessages().isEmpty && peer.messagesForIOP == 0)
    try check(peer.receivedByAP.last == .init(endpoint: 1, data: validCrash))
    var duplicate = peer
    try check(duplicate.transfer(.init(offset: 0x4820, first: validCrash, second: 1)) != nil)
    try duplicate.acceptGFXCrashlog(builtIn: builtIn)
    try check(try duplicate.pendingMessages().count == 1)

    // Reject startGraphicsEndpoint and sendGraphicsMessage before power == .online.
    try peer.startGraphicsEndpoint(0x20)
    try peer.sendGraphicsMessage(0x0081_0FA0_0000_0000, endpoint: 0x20)
    try check(peer.messagesForIOP == 0)

    // Complete power state machine -> .online.
    let iopOn: UInt64 = 7 << 52 | 0x20
    let apOn: UInt64 = 11 << 52 | 0x20
    try check(peer.transfer(.init(offset: 0x4820, first: iopOn, second: 0)) != nil)
    try peer.advancePower()
    try check(peer.power == .waitingForAP && peer.transfer(read)?.0 == apOn)
    try check(peer.transfer(.init(offset: 0x4820, first: apOn, second: 0)) != nil)
    try peer.advancePower()
    try check(peer.power == .online && peer.messagesForIOP == 0)

    // startGraphicsEndpoint admits only advertised graphics endpoints (0x20, 0x21) once each.
    for rejected: UInt8 in [0, 1, 4, 35, 55] {
        try peer.startGraphicsEndpoint(rejected)
        try check(peer.messagesForIOP == 0)
    }
    for ep: UInt8 in [0x20, 0x21] {
        var session = peer
        // sendGraphicsMessage must not fire before STARTEP(ep) is consumed.
        try session.sendGraphicsMessage(0x0081_0FA0_0000_0000, endpoint: ep)
        try check(session.messagesForIOP == 0)
        try session.startGraphicsEndpoint(ep)
        try check(session.messagesForIOP == 1)
        try session.startGraphicsEndpoint(ep)
        try check(session.messagesForIOP == 1)
        try session.sendGraphicsMessage(0x0081_0FA0_0000_0000, endpoint: ep)
        try check(session.messagesForIOP == 1)
        try check(session.transfer(read)?.0 == (0x0050_0000_0000_0002 | UInt64(ep) << 32))
        try session.startGraphicsEndpoint(ep)
        try check(session.messagesForIOP == 0)
        // Once STARTEP(ep) is consumed, sendGraphicsMessage admits exactly one payload on ep.
        for badEp: UInt8 in [0, 1, 4, 35, 55] {
            try session.sendGraphicsMessage(0x0081_0FA0_0000_0000, endpoint: badEp)
            try check(session.messagesForIOP == 0)
        }
        try session.sendGraphicsMessage(0x0081_0FA0_0000_0000, endpoint: ep)
        try check(session.messagesForIOP == 1)
        try session.sendGraphicsMessage(0x0081_0FA0_0000_0000, endpoint: ep)
        try check(session.messagesForIOP == 1)
        let received = session.transfer(read)
        try check(received?.0 == 0x0081_0FA0_0000_0000 && received?.1 == UInt64(ep))
        try session.sendGraphicsMessage(0x0081_0FA0_0000_0000, endpoint: ep)
        try check(session.messagesForIOP == 0)
    }

    // Quiesce handshake (`IOP_PWR_STATE(0x201)` -> `IOP_PWR_ACK(0x201)`) and sleep-drain IOP controls.
    var quiesce = peer
    try quiesce.acceptQuiesceAck() // no-op before requestQuiesce is sent/consumed
    try check(quiesce.power == .online)
    try quiesce.requestQuiesce()
    try check(quiesce.messagesForIOP == 1)
    try quiesce.requestQuiesce() // duplicate ignored while pending
    try check(quiesce.messagesForIOP == 1)
    try check(quiesce.transfer(read)?.0 == VPhoneASCFIFOTrace.quiesceRequest)
    try quiesce.requestQuiesce() // duplicate ignored after consumption
    try check(quiesce.messagesForIOP == 0)
    // Wrong power ACK stays pending and leaves power == .online.
    var badAck = quiesce
    try check(badAck.transfer(.init(offset: 0x4820, first: 7 << 52 | 0x20, second: 0)) != nil)
    try badAck.acceptQuiesceAck()
    try check(badAck.power == .online && (try badAck.pendingMessages().count == 1))
    // Matching IOP_PWR_ACK(0x201) transitions power to .quiesced.
    try check(quiesce.transfer(.init(offset: 0x4820, first: VPhoneASCFIFOTrace.quiesceAck, second: 0)) != nil)
    try quiesce.acceptQuiesceAck()
    try check(quiesce.power == .quiesced && (try quiesce.pendingMessages().isEmpty))
    try check(quiesce.receivedByAP.last == .init(endpoint: 0, data: VPhoneASCFIFOTrace.quiesceAck))
    try quiesce.requestQuiesce()
    try check(quiesce.messagesForIOP == 0)

    let ascDevice = VPhoneD16Device(compatible: "iop,ascwrap-v4",
                                    windows: [.init(index: 0, base: 0x2_0640_0000, size: 0x6C000)],
                                    interrupts: [], mappers: [], clockGates: [], powerGates: [])
    var defaultIOP = try VPhoneASCIOP(ascDevice, profile: .fifo)
    try check(defaultIOP.access(ipa: 0x2_0640_1014, write: 2) == nil)
    try check(defaultIOP.drainInbox(ipa: 0x2_0640_0818, pending: false) == nil)
    var sleepIOP = try VPhoneASCIOP(ascDevice, profile: .fifo, allowSleepDrain: true)
    try check(sleepIOP.access(ipa: 0x2_0640_1014, write: nil) == nil)
    try check(sleepIOP.access(ipa: 0x2_0640_1014, write: 4) == nil)
    try check(sleepIOP.access(ipa: 0x2_0640_1014, write: 2) == 2 && sleepIOP.ipiB == 2)
    try check(sleepIOP.drainInbox(ipa: 0x2_0640_0818, pending: true) == nil)
    try check(sleepIOP.drainInbox(ipa: 0x2_0640_081C, pending: false) == nil)
    try check(sleepIOP.drainInbox(ipa: 0x2_0640_0818, pending: false) == 0)

    // H10: Post-quiesce 0x8114 outbox status restore with hardware pointer advance
    // and full post-cold-reset RTKit wake re-handshake (HELLO -> EPMAP -> IOP_PWR_ACK -> STARTEP).
    var wakeRejectOnline = peer
    try rejects { try wakeRejectOnline.beginWakeHandshake() }

    // Save 0x8114 BEFORE IOP_PWR_ACK(0x201) advances outbox head/tail, then restore after quiesce.
    var wakePeer = peer
    try wakePeer.requestQuiesce()
    try check(wakePeer.transfer(read)?.0 == VPhoneASCFIFOTrace.quiesceRequest)
    let savedStatus = wakePeer.access(.init(offset: 0x8114, width: 4, store: nil))
    try check(savedStatus != nil)
    try check(wakePeer.transfer(.init(offset: 0x4820, first: VPhoneASCFIFOTrace.quiesceAck, second: 0)) != nil)
    try wakePeer.acceptQuiesceAck()
    try check(wakePeer.power == .quiesced)
    // Wrong word or overflow bit is rejected even while quiesced.
    try check(wakePeer.access(.init(offset: 0x8114, width: 4, store: (savedStatus ?? 0) ^ 1)) == nil)
    try check(wakePeer.access(.init(offset: 0x8114, width: 4, store: (savedStatus ?? 0) | 0x40000)) == nil)
    // Exact saved word restores enabled bit despite head/tail advancing during IOP_PWR_ACK(0x201).
    let restoredStatus = wakePeer.access(.init(offset: 0x8114, width: 4, store: savedStatus))
    try check(restoredStatus != nil && restoredStatus != savedStatus &&
              ((restoredStatus ?? 0) & ~0xFF00) == ((savedStatus ?? 0) & ~0xFF00))

    try wakePeer.beginWakeHandshake()
    try rejects { try wakePeer.beginWakeHandshake() }
    // Wrong message while awaiting HELLO stays pending.
    var wrongHello = wakePeer
    try check(wrongHello.transfer(.init(offset: 0x4820, first: VPhoneASCFIFOTrace.wakeAck, second: 0)) != nil)
    try wrongHello.advanceWakeHandshake(endpoints: [0x20, 0x21])
    try check(wrongHello.power == .quiesced && wrongHello.messagesForIOP == 0 && (try wrongHello.pendingMessages().count == 1))

    // Complete HELLO -> HELLO_REPLY -> EPMAP[0..1] -> EPMAP_ACK[0..1] -> IOP_PWR_ACK(0x20) -> serialized STARTEP(32, 33).
    try check(wakePeer.transfer(.init(offset: 0x4820, first: 1 << 52 | 12 << 16 | 12, second: 0)) != nil)
    try wakePeer.advanceWakeHandshake(endpoints: [0x20, 0x21])
    try check(wakePeer.power == .quiesced && wakePeer.transfer(read)?.0 == (2 << 52 | 12 << 16 | 12))
    try check(wakePeer.transfer(.init(offset: 0x4820, first: 8 << 52 | 0x3, second: 0)) != nil)
    try wakePeer.advanceWakeHandshake(endpoints: [0x20, 0x21])
    try check(wakePeer.transfer(read)?.0 == (8 << 52 | 1))
    try check(wakePeer.transfer(.init(offset: 0x4820, first: 8 << 52 | 1 << 51 | 1 << 32 | 0x3, second: 0)) != nil)
    try wakePeer.advanceWakeHandshake(endpoints: [0x20, 0x21])
    try check(wakePeer.transfer(read)?.0 == (8 << 52 | 1 << 51 | 1 << 32))
    // Wrong power ACK stays pending while awaiting IOP_PWR_ACK(0x20).
    var wrongWakeAck = wakePeer
    try check(wrongWakeAck.transfer(.init(offset: 0x4820, first: VPhoneASCFIFOTrace.quiesceAck, second: 0)) != nil)
    try wrongWakeAck.advanceWakeHandshake(endpoints: [0x20, 0x21])
    try check(wrongWakeAck.power == .quiesced && (try wrongWakeAck.pendingMessages().count == 1))
    // Matching IOP_PWR_ACK(0x20) queues STARTEP(0x20) first, then STARTEP(0x21) after consumption, then .online.
    try check(wakePeer.transfer(.init(offset: 0x4820, first: VPhoneASCFIFOTrace.wakeAck, second: 0)) != nil)
    try wakePeer.advanceWakeHandshake(endpoints: [0x20, 0x21, 0x23])
    try check(wakePeer.power == .quiesced && wakePeer.messagesForIOP == 1)
    try check(wakePeer.transfer(read)?.0 == (5 << 52 | 0x20 << 32 | 2))
    try wakePeer.advanceWakeHandshake(endpoints: [0x20, 0x21, 0x23])
    try check(wakePeer.power == .quiesced && wakePeer.messagesForIOP == 1)
    try check(wakePeer.transfer(read)?.0 == (5 << 52 | 0x21 << 32 | 2))
    try wakePeer.advanceWakeHandshake(endpoints: [0x20, 0x21, 0x23])
    try check(wakePeer.power == .online && wakePeer.messagesForIOP == 0 && (try wakePeer.pendingMessages().isEmpty))

    // H11: Firmware-initiated AGX host notification (ep 0x20: 0x0042_0000_0000_0000)
    // and multi-step ep 0x21 doorbell delivery while ep 0x20 remains one-shot.
    var earlyNotify = peer
    try check(earlyNotify.transfer(.init(offset: 0x4820, first: VPhoneASCFIFOTrace.agxHostNotification, second: 0x20)) != nil)
    try earlyNotify.acceptGraphicsNotification()
    try check(try earlyNotify.pendingMessages().count == 1)

    var h11Peer = peer
    try h11Peer.startGraphicsEndpoint(0x20)
    try check(h11Peer.transfer(read)?.0 == (5 << 52 | 0x20 << 32 | 2))
    try h11Peer.startGraphicsEndpoint(0x21)
    try check(h11Peer.transfer(read)?.0 == (5 << 52 | 0x21 << 32 | 2))
    for (word, ep): (UInt64, UInt64) in [
        (0x0041_0000_0000_0000, 0x20),
        (0x0042_0000_0000_0001, 0x20),
        (VPhoneASCFIFOTrace.agxHostNotification, 0x21),
        (VPhoneASCFIFOTrace.agxHostNotification, 0),
    ] {
        var bad = h11Peer
        try check(bad.transfer(.init(offset: 0x4820, first: word, second: ep)) != nil)
        try bad.acceptGraphicsNotification()
        try check(try bad.pendingMessages() == [.init(endpoint: UInt8(ep), data: word)] && bad.messagesForIOP == 0)
    }
    try check(h11Peer.transfer(.init(offset: 0x4820, first: VPhoneASCFIFOTrace.agxHostNotification, second: 0x20)) != nil)
    try h11Peer.acceptGraphicsNotification()
    try check(try h11Peer.pendingMessages().isEmpty && h11Peer.messagesForIOP == 0)
    try check(h11Peer.receivedByAP.last == .init(endpoint: 0x20, data: VPhoneASCFIFOTrace.agxHostNotification))

    // ep 0x20 stays one-shot even if allowMultiple is requested; ep 0x21 supports multi-step doorbells when opted in.
    try h11Peer.sendGraphicsMessage(0x0081_0FA0_0000_0000, endpoint: 0x20)
    try check(h11Peer.transfer(read)?.0 == 0x0081_0FA0_0000_0000)
    try h11Peer.sendGraphicsMessage(0x0081_0FA0_0000_0000, endpoint: 0x20, allowMultiple: true)
    try check(h11Peer.messagesForIOP == 0)
    try h11Peer.sendGraphicsMessage(0x0084_0000_0000_0000, endpoint: 0x21)
    try h11Peer.sendGraphicsMessage(0x0087_0000_0000_0000, endpoint: 0x21, allowMultiple: true)
    try check(h11Peer.messagesForIOP == 1)
    try check(h11Peer.transfer(read)?.0 == 0x0084_0000_0000_0000)
    try h11Peer.sendGraphicsMessage(0x0087_0000_0000_0000, endpoint: 0x21, allowMultiple: false)
    try check(h11Peer.messagesForIOP == 0)
    try h11Peer.sendGraphicsMessage(0x0087_0000_0000_0000, endpoint: 0x21, allowMultiple: true)
    try check(h11Peer.messagesForIOP == 1 && h11Peer.transfer(read)?.0 == 0x0087_0000_0000_0000)
}
