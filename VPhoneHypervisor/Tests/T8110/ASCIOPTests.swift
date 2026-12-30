func testASCIOP(_ board: VPhoneD16Board) throws {
    try testDCPSMCOutbox(board)
    try testASCDisplay(board)
    try testGFXASCIOP(board)
    try testH26GFXASCIOP(board)
    try testGFXFIFO(board)
    let pair: UInt32 = (0xA9 << 24) | (27 << 10) | (8 << 5) | 19
    let write: UInt64 = 0x9200_0046
    guard let store = VPhoneASCPair(word: pair, syndrome: write),
          let load = VPhoneASCPair(word: pair | 1 << 22, syndrome: write - 64) else {
        throw TestFailure("Missing paired ASC operation")
    }
    try check(store.store && !load.store && store.base == 8 && store.first == 19 && store.second == 27)
    try check(VPhoneASCPair(word: pair, syndrome: write - 64) == nil)
    for bad in [pair | (1 << 15), pair | 1 << 23, pair ^ (1 << 31), pair | 31, pair | (31 << 5),
                (pair & ~31) | 27, (pair & ~31) | 8] {
        try check(VPhoneASCPair(word: bad, syndrome: write) == nil)
    }
    try check(VPhoneASCPair(word: pair, syndrome: write | (1 << 24)) == nil)
    let sharedBase: UInt32 = (0xA9 << 24) | (1 << 22) | (9 << 10) | (8 << 5) | 8
    try check(VPhoneASCPair(word: sharedBase, syndrome: write - 64)?.first == 8)
    try check(VPhoneASCPair(word: sharedBase | 1 << 23, syndrome: write - 64) == nil)
    try check(VPhoneASCPair(word: sharedBase | 1, syndrome: write - 64) == nil)
    try rejects { _ = try VPhoneASCIOP(board.devices["disp0"]) }
    var io = try VPhoneASCIOP(board.devices["dcp"])
    let base = io.window.base
    try check(base == 0x231c00000)
    for offset: UInt64 in [0x40, 0x400, 0x80C] {
        try check(io.access(ipa: base + offset, write: nil) == 0)
        try check(io.access(ipa: base + offset, write: .max) == nil)
    }
    try check(io.access(ipa: base + 0x40, write: 0x10401) == 0x10401)
    try check(io.access(ipa: base + 0x400, write: 0x400) == 0x400)
    try check(io.access(ipa: base + 0x80C, write: 0x60000001) == 0x60000001)
    try check(io.access(ipa: base + 0x40, write: 2) == nil)
    try check(io.access(ipa: base + 0x40, write: nil) == 0x10401)
    for address in [0, base - 1, base + 0x41, base + 0x48, base + io.window.size, UInt64.max] {
        try check(io.access(ipa: address, write: nil) == nil)
    }
    try check(io.log.count == 7)
    for i in 0 ..< 6 {
        let bit: UInt32 = 1 << i
        let addr = base + 0xA00 + UInt64(4 * i)
        try check(io.access(ipa: addr, write: .max) != nil)
        try check(io.access(ipa: addr + 0x80, write: ~bit) != nil)
        try check(io.masks[i] == bit)
    }
    try check(io.access(ipa: base + 0xA00, write: nil) == nil)
    try check(io.access(ipa: base + 0xA02, write: 1) == nil)
    try check(io.access(ipa: base + 0xA18, write: 1) == nil)
    try check(io.access(ipa: base + 0x1010, write: 3) == 3 && io.ipi == 3)
    try check(io.access(ipa: base + 0x1018, write: 2) == 2 && io.ipi == 1)
    try check(io.access(ipa: base + 0x1010, write: 4) == nil && io.ipi == 1)
    try check(io.access(ipa: base + 0x1018, write: nil) == nil)
    var readable = try VPhoneASCIOP(board.devices["dcp"], profile: .ipi)
    try check(readable.access(ipa: base + 0x1018, write: nil) == 0)
    try check(readable.access(ipa: base + 0x1010, write: 3) == 3)
    for _ in 0 ..< 2 { try check(readable.access(ipa: base + 0x1018, write: nil) == 3) }
    try check(readable.access(ipa: base + 0x1018, write: 2) == 2)
    try check(readable.access(ipa: base + 0x1018, write: nil) == 1)
    try check(readable.access(ipa: base + 0x1018, write: 4) == nil)
    try check(readable.access(ipa: base + 0x1010, write: nil) == nil)
    try check(readable.access(ipa: base + 0x101C, write: nil) == nil)
    try check(readable.ipi == 1 && readable.log.count == 6)
    try check(readable.log.last?.write == false && readable.log.last?.value == 1)
    let last = readable.pending(ipa: base + 0x4100, width: 4, store: 0x1_FFFF_0000)
    try check(last?.width == 4 && last?.offset == 0x4100 && last?.store == 0xFFFF_0000)
    try check(readable.pending(ipa: base + 0x4100, width: 8, store: .max)?.store == .max)
    try check(readable.pending(ipa: base + 0x4100, width: 4, store: nil)?.store == nil)
    try check(readable.pending(ipa: base - 4, width: 4, store: 1) == nil)
    try check(readable.pending(ipa: base + 4, width: 8, store: 1) == nil)
    try check(readable.pending(ipa: base, width: 2, store: 1) == nil)
    try check(readable.pending(ipa: base + readable.window.size, width: 4, store: 1) == nil)
    try check(readable.log.count == 6)
    try check(readable.access(ipa: base + 0x4100, write: 0x11) == nil)
    var mailbox = try VPhoneASCIOP(board.devices["dcp"], profile: .mailbox)
    try check(mailbox.access(ipa: base + 0x4100, write: 0x11) == 0x11)
    try check(mailbox.access(ipa: base + 0x4100, write: 0x12) == nil)
    try check(mailbox.access(ipa: base + 0x4100, write: nil) == 0x11)
    try check(mailbox.access(ipa: base + 0x4100, write: 0x1100) == 0x1100)
    try check(mailbox.access(ipa: base + 0x8100, write: 0x11) == nil)
    try check(mailbox.access(ipa: base + 0xA14, write: 0xFF) == 0xFF)
    try check(mailbox.access(ipa: base + 0xA94, write: nil) == 0xFF)
    try check(mailbox.access(ipa: base + 0xA94, write: 0x0C) == 0x0C)
    try check(mailbox.access(ipa: base + 0xA94, write: nil) == 0xF3)
    try check(mailbox.access(ipa: base + 0xA14, write: nil) == 0xF3)
    try check(mailbox.access(ipa: base + 0xA90, write: nil) == 0)
    try check(mailbox.access(ipa: base + 0x4108, write: 0x10) == nil)
    var fifo = try VPhoneASCIOP(board.devices["dcp"], profile: .fifo)
    try check(fifo.access(ipa: base + 0x4100, write: 0x11) == 0x11)
    try check(fifo.access(ipa: base + 0x4100, write: 0x1100) == 0x1100)
    try check(fifo.access(ipa: base + 0x4108, write: 0x10) == 0x10 && fifo.fifoMask == 0x1101)
    try check(fifo.access(ipa: base + 0x4108, write: 0x1002) == nil && fifo.fifoMask == 0x1101)
    try check(fifo.access(ipa: base + 0x4108, write: nil) == nil)
    try check(fifo.access(ipa: base + 0x4100, write: nil) == 0x1101 && fifo.fifoMask == 0x1101)
    try check(fifo.log.last?.write == false && fifo.log.last?.value == 0x1101)
    try check(!fifo.receiveUnmasked)
    try check(!fifo.canReceive(on: .timer))
    try check(fifo.access(ipa: base + 0x80C, write: 1) == 1 && fifo.receiveUnmasked)
    var timerIRQ = fifo
    try check(timerIRQ.access(ipa: base + 0x4100, write: 0x10) == 0x10)
    try check(timerIRQ.canReceive(on: .timer) && !timerIRQ.canReceive(on: .nonempty))
    try check(timerIRQ.claimInbox(ipa: base + 0x818, line: .timer, pending: false) == nil)
    try check(timerIRQ.claimInbox(ipa: base + 0x818, line: .timer, pending: true) == 0x70000)
    var display = timerIRQ
    try check(display.access(ipa: base + 0xA00, write: 4) == 4 && !display.canReceive(on: .display))
    try check(display.access(ipa: base + 0xA80, write: 4) == 4 && display.canReceive(on: .display))
    try check(display.claimInbox(ipa: base + 0x818, line: .display, pending: true) == 0x10002)
    try check(!display.canReceive(on: .display) && !display.canReceive(on: .nonempty))
    try testDCPDisplayTransactions()
    var late = fifo
    try check(late.access(ipa: base + 0x4100, write: 0x50000) == 0x50000)
    try check(late.access(ipa: base + 0x4100, write: nil) == 0x51101)
    try check(late.canReceive(on: .nonempty) && late.receiveUnmasked)
    try check(late.access(ipa: base + 0x4100, write: 0x70000) == nil && late.fifoMask == 0x51101)
    try check(late.access(ipa: base + 0x4108, write: 0x10) == 0x10 && late.fifoMask == 0x51101)
    try check(late.access(ipa: base + 0x4120, write: nil) == nil)
    try check(late.access(ipa: base + 0x4120, write: 2) == nil)
    try check(late.access(ipa: base + 0x4120, write: 1) == 1)
    try check(!late.canReceive(on: .smc))
    var smc = late
    try check(smc.access(ipa: base + 0x4108, write: 0x40000) == 0x40000 && smc.canReceive(on: .smc))
    try check(smc.access(ipa: base + 0x4100, write: 0x10) == 0x10)
    try check(!smc.canReceive(on: .nonempty) && smc.canReceive(on: .smc))
    try check(smc.claimInbox(ipa: base + 0x818, line: .smc, pending: false) == nil)
    try check(smc.claimInbox(ipa: base + 0x818, line: .smc, pending: true) == 0x40004)
    let previous = smc.fifoMask
    try check(smc.access(ipa: base + 0x4100, write: 0x0500_0000) == 0x0500_0000)
    try check(smc.access(ipa: base + 0x4100, write: nil) == previous | 0x0500_0000)
    try check(smc.access(ipa: base + 0x4108, write: 0x0600_0000) == nil && smc.canReceive(on: .smc))
    try check(smc.access(ipa: base + 0x4108, write: 0x0400_0000) == 0x0400_0000)
    try check(smc.fifoMask == previous | 0x0100_0000 && !smc.canReceive(on: .nonempty))
    try check(smc.access(ipa: base + 0x4128, write: 1) == 1)
    try check(smc.access(ipa: base + 0x4128, write: 2) == nil && smc.canReceive(on: .smc))
    try check(smc.access(ipa: base + 0x4128, write: nil) == nil)
    try check(smc.access(ipa: base + 0x4128, write: 0) == 0 && smc.canReceive(on: .smc))
    try check(smc.access(ipa: base + 0x4120, write: 0) == 0 && !smc.canReceive(on: .smc))
    try check(late.access(ipa: base + 0x4120, write: 0) == 0 && late.fifoMask == 0x51101)
    try check(late.access(ipa: base + 0x4108, write: 0x40000) == 0x40000 && late.fifoMask == 0x11101)
    try check(!late.canReceive(on: .smc))
    try check(late.access(ipa: base + 0x4108, write: 0x20000) == nil && late.fifoMask == 0x11101)
    try check(late.receiveUnmasked && late.canReceive(on: .nonempty))
    try check(fifo.access(ipa: base + 0xA14, write: 0x60) == 0x60 && !fifo.receiveUnmasked)
    var direct = fifo
    try check(!direct.inboxIRQ(pending: false, line: .nonempty, edge: true))
    try check(direct.inboxIRQ(pending: true, line: .nonempty, edge: true))
    try check(direct.claimInbox(ipa: base + 0x818, line: .nonempty, pending: true) == 0x40000)
    try check(direct.masks == fifo.masks && direct.fifoMask == 0x1101)
    try check(!direct.inboxIRQ(pending: true, line: .nonempty, edge: true))
    try check(!direct.inboxIRQ(pending: false, line: .nonempty, edge: true))
    try check(direct.inboxIRQ(pending: true, line: .nonempty, edge: true))
    try check(direct.access(ipa: base + 0x4100, write: 0x10) == 0x10)
    try check(!direct.inboxIRQ(pending: true, line: .nonempty, edge: true))
    try check(direct.claimInbox(ipa: base + 0x818, line: .nonempty, pending: true) == nil)
    try check(fifo.access(ipa: base + 0xA94, write: 0x60) == 0x60 && fifo.receiveUnmasked)
    try check(fifo.access(ipa: base + 0x4100, write: 0x10) == 0x10 && !fifo.receiveUnmasked)
    let line = VPhoneASCIOP.InboxLine.second
    try check(fifo.claimInbox(ipa: base + 0x818, line: line, pending: true) == nil)
    try check(fifo.access(ipa: base + 0x4108, write: 0x10) == 0x10)
    try check(fifo.claimInbox(ipa: base + 0x818, line: line, pending: false) == nil)
    try check(fifo.claimInbox(ipa: base + 0x820, line: line, pending: true) == nil)
    try check(fifo.claimInbox(ipa: base + 0x818, line: line, pending: true) == 0x100A6)
    try check(fifo.claimInbox(ipa: base + 0x818, line: line, pending: true) == nil)
    try check(fifo.masks[5] == 64)
    try check(fifo.access(ipa: base + 0xA94, write: 0x40) == 0x40)
    try check(!fifo.inboxIRQ(pending: true, line: line, edge: true))
    try check(fifo.inboxIRQ(pending: true, line: line, edge: false))
    try check(!fifo.inboxIRQ(pending: false, line: line, edge: true))
    try check(fifo.inboxIRQ(pending: true, line: line, edge: true))
    try check(fifo.claimInbox(ipa: base + 0x818, line: .first, pending: true) == 0x100A5)
    try check(fifo.masks[5] == 32)
    for _ in 1 ..< 16 {
        _ = fifo.access(ipa: base + 0xA94, write: 32)
        try check(fifo.claimInbox(ipa: base + 0x818, line: .first, pending: true) == 0x100A5)
    }
    _ = fifo.access(ipa: base + 0xA94, write: 32)
    try check(fifo.claimInbox(ipa: base + 0x818, line: .first, pending: true) == nil && fifo.inboxLimit)
    // H13: GPU hardware completion IRQ 0x10000 (bank 0 bit 0, requires AIC enable +0x80C=1, masked via +0xA00, unmasked via +0xA80).
    var gpuIRQ = try VPhoneASCIOP(board.devices["gfx-asc"], profile: .fifo)
    let gfxBase = board.devices["gfx-asc"]!.base
    try check(!gpuIRQ.canReceive(on: .gpu))
    try check(gpuIRQ.access(ipa: gfxBase + 0x80C, write: 1) == 1)
    try check(gpuIRQ.access(ipa: gfxBase + 0xA00, write: 1) == 1)
    try check(!gpuIRQ.canReceive(on: .gpu) && !gpuIRQ.inboxIRQ(pending: true, line: .gpu, edge: false))
    try check(gpuIRQ.claimInbox(ipa: gfxBase + 0x818, line: .gpu, pending: true) == nil)
    try check(gpuIRQ.access(ipa: gfxBase + 0xA80, write: 1) == 1)
    try check(gpuIRQ.canReceive(on: .gpu) && gpuIRQ.inboxIRQ(pending: true, line: .gpu, edge: false))
    try check(!gpuIRQ.inboxIRQ(pending: false, line: .gpu, edge: false))
    try check(gpuIRQ.claimInbox(ipa: gfxBase + 0x818, line: .gpu, pending: true) == 0x10000)
    try check(gpuIRQ.masks[0] == 1 && !gpuIRQ.canReceive(on: .gpu))
    try check(gpuIRQ.claimInbox(ipa: gfxBase + 0x818, line: .gpu, pending: true) == nil)
    try check(gpuIRQ.access(ipa: gfxBase + 0xA80, write: 1) == 1 && gpuIRQ.canReceive(on: .gpu))
    for capacity: VPhoneASCIOP.LogCapacity in [.standard, .displayCommands] {
        var observed = try VPhoneASCIOP(board.devices["dcp"], profile: .fifo, capacity: capacity)
        try check(observed.access(ipa: base + 0x80C, write: 1) == 1)
        try check(observed.access(ipa: base + 0xA18, write: .max) == nil)
        for _ in 1 ..< capacity.rawValue {
            try check(observed.access(ipa: base + 0xA10, write: nil) == 0)
        }
        try check(observed.logFull && !observed.inboxLimit)
        try check(observed.access(ipa: base + 0xA10, write: .max) == nil && observed.masks[4] == 0)
        try check(observed.claimInbox(ipa: base + 0x818, line: .timer, pending: true) == nil)
        try check(observed.log.count == capacity.rawValue)
    }
    print("Verified DCP ASC register widths, fields and address range")
}

func testDCPDisplayTransactions() throws {
    try testDCPDisplayIRQ()
    try testPowerTable()
    print("Verified DCP display IRQ order, M3 register pairs and both window 1 uploads")
}

private func testDCPDisplayIRQ() throws {
    let mask: UInt32 = 0xC010_0C08
    try check(VPhoneDCPDisplayIRQ(.bit20, mask: nil) == nil)
    try check(VPhoneDCPDisplayIRQ(.bit20, mask: mask & ~(1 << 20)) == nil)
    var union: UInt32 = 0
    for input in VPhoneDCPDisplayIRQ.Input.allCases {
        guard var irq = VPhoneDCPDisplayIRQ(input, mask: mask) else { throw VPhoneT8110Error("Missing display IRQ input") }
        try check(irq.access(0, 0x45860, nil) == nil && irq.log.isEmpty)
        try check(!irq.claim(0x10005) && irq.pending)
        try check(irq.claim(0x10002) && !irq.pending && !irq.claim(0x10002))
        try check(irq.access(1, 0x45860, nil) == nil && irq.access(0, 0x45870, nil) == nil)
        try check(irq.access(0, 0x45860, 0) == nil && irq.log.isEmpty)
        let value = irq.access(0, 0x45860, nil)
        if input == .unanswered {
            try check(value == nil && irq.log.isEmpty)
            continue
        }
        try check(value == input.bits && irq.access(0, 0x45860, nil) == nil)
        for offset: UInt64 in [0x45870, 0x97F88, 0xFFF88, 0x121F88] {
            try check(irq.access(0, offset, nil) == 0)
        }
        try check(irq.access(1, 0x45860, mask) == nil && irq.log.count == 5)
        if input == .zero {
            try check(irq.access(1, 0x45860, 0) == nil && irq.access(0, 0x46384, nil) == nil)
            continue
        }
        try check(input.bits.nonzeroBitCount == 1 && union & input.bits == 0)
        union |= input.bits
        try check(irq.access(0, 0x46384, nil) == nil && irq.access(0, 0x45860, input.bits) == nil)
        try check(irq.access(1, 0x45860, input.bits) == input.bits && irq.access(1, 0x45860, input.bits) == nil)
        try check(irq.access(0, 0x46384, nil) == 0 && irq.access(0, 0x46384, nil) == nil)
        try check(irq.log.count == 7)
    }
    try check(union == mask)
    try check(VPhoneDCPDisplayIRQ(.bit11, mask: mask, step: .request) == nil)
    guard var irq = VPhoneDCPDisplayIRQ(.bit10, mask: mask, step: .request) else { throw TestFailure("Missing line 2 input") }
    try check(irq.claim(0x10002) && !irq.commandReady)
    for offset: UInt64 in [0x45860, 0x45870, 0x97F88, 0xFFF88, 0x121F88] {
        try check(irq.access(0, offset, nil) != nil)
    }
    try check(irq.access(1, 0x45860, 0x400) == 0x400 && irq.access(0, 0x46384, nil) == 0)
    try check(!irq.commandReady && irq.access(1, 0x45004, nil) == nil)
    try check(irq.access(0, 0x45004, 0) == nil && irq.access(0, 0x45004, nil) == 0)
    try check(irq.commandReady && irq.access(0, 0x45004, nil) == nil)
    try check(VPhoneDCPDisplayIRQ(powerOff: .read, mask: mask & ~0x400) == nil)
    guard var off = VPhoneDCPDisplayIRQ(powerOff: .read, mask: mask) else {
        throw TestFailure("Missing display power IRQ")
    }
    try check(off.claim(0x10002) && off.step == nil && off.offStep == .read)
    for entry in irq.log {
        try check(off.access(entry.window, entry.offset, entry.write ? entry.value : nil) == entry.value)
    }
    try check(!off.commandReady && off.log.count == 8)
    try check(off.access(1, 0x45004, nil) == nil && off.access(0, 0x45004, 0) == nil)
    try check(off.access(0, 0x45000, nil) == nil && off.access(0, 0x45008, nil) == nil)
    try check(off.log.count == 8 && off.access(0, 0x45004, nil) == 0)
    try check(!off.commandReady && off.log.count == 9 && off.access(0, 0x45004, nil) == nil)
    try check(off.access(0, 0x50004, 0x40000) == nil)
    for step in VPhoneDCPDisplayIRQ.OffStep.allCases {
        guard var trial = VPhoneDCPDisplayIRQ(powerOff: step, mask: mask) else {
            throw TestFailure("Missing power-off display control")
        }
        try check(trial.access(0, 0x45860, nil) == nil && !trial.claim(0x10005))
        try check(trial.claim(0x10002) && !trial.claim(0x10002))
        let reads = step == .zero ? 5 : (step == .bit10 ? 8 : 9)
        for entry in off.log.prefix(reads) {
            let value: UInt32 = step == .zero ? 0 : entry.value
            try check(trial.access(entry.window, entry.offset, entry.write ? value : nil) == value)
        }
        try check(!trial.commandReady && trial.access(0, 0x45004, nil) == nil)
        guard step == .controls || step == .status else {
            try check(trial.access(0, 0x50004, 0x40000) == nil)
            continue
        }
        try check(trial.access(0, 0x51004, 0x40000) == nil)
        let sequence: [(UInt64, UInt32)] = [
            (0x50004, 0x40000), (0x51004, 0x40000), (0x58004, 0x40000), (0x59004, 0x40000),
            (0x60008, 0), (0x6000C, 0), (0x60010, 0), (0x60004, 0),
            (0x60014, 0x3FFF_FC00), (0x60018, 0x3FFF_FC01),
            (0xA0004, 0), (0x110004, 8), (0x90004, 0), (0x90008, 0),
            (0xF4004, 0), (0x120004, 0), (0x4615C, 0), (0x4602C, 0),
        ]
        for (index, item) in sequence.enumerated() {
            let (offset, word) = item
            try check(trial.access(1, offset, word) == nil && trial.access(0, offset, nil) == nil)
            try check(trial.access(0, offset, word ^ 1) == nil && trial.access(0, offset + 4, word) == nil)
            try check(trial.log.count == index + 9 && trial.access(0, offset, word) == word)
            try check(!trial.commandReady && trial.access(0, offset, word) == nil)
        }
        try check(trial.log.count == 9 + sequence.count)
        try check(trial.access(0, 0x45004, 0) == nil && trial.access(1, 0x45004, nil) == nil)
        try check(!trial.offStatusRead)
        try check(trial.access(0, 0x489B8, nil, afterDSI: .mode) == nil)
        if step == .status { try check(trial.access(0, 0x45004, nil) == 0) }
        try check(trial.offStatusRead == (step == .status))
        try check(trial.access(0, 0x45004, nil) == nil && !trial.commandReady)
        if step == .status {
            try check(trial.access(0, 0x489B8, nil, afterDSI: .dsi) == nil)
            try check(trial.access(0, 0x4803C, nil, afterDSI: .mode) == nil)
            for address: UInt64 in [0x489B8, 0x4803C] {
                try check(trial.access(0, address, nil) == nil)
                try check(trial.access(1, address, nil, afterDSI: .mode) == nil)
                try check(trial.access(0, address, 0, afterDSI: .mode) == nil)
                try check(trial.access(0, address, nil, afterDSI: .mode) == 0)
                try check(trial.access(0, address, nil, afterDSI: .mode) == nil)
            }
            try check(trial.log.count == 30 && trial.offStatusRead && !trial.commandReady)
            try check(trial.access(1, 0x97F8C, 0, afterDSI: .mode) == nil)
            try check(trial.access(1, 0x187F8C, 0, afterDSI: .masks) == nil)
            for address: UInt64 in [0x97F8C, 0x187F8C, 0xFFF8C, 0x121F8C, 0x45864] {
                try check(trial.access(1, address, 1, afterDSI: .masks) == nil)
                try check(trial.access(0, address, 0, afterDSI: .masks) == nil)
                try check(trial.access(1, address, nil, afterDSI: .masks) == nil)
                try check(trial.access(1, address, 0, afterDSI: .masks) == 0)
                try check(trial.access(1, address, 0, afterDSI: .masks) == nil)
            }
            try check(trial.access(1, 0x45004, nil, afterDSI: .masks) == nil)
            try check(trial.access(0, 0x45004, nil, afterDSI: .bankZero) == nil)
            try check(trial.access(1, 0x45004, nil, afterDSI: .bankZero) == 0)
            try check(trial.access(1, 0x489B8, nil, afterDSI: .bankZero) == nil)
            try check(trial.access(1, 0x489B8, nil, afterDSI: .bankZero, stored: 0xAA55) == 0xAA55)
            try check(trial.access(1, 0x489B8, nil, afterDSI: .bankZero, stored: 0) == nil)
            try check(trial.access(1, 0x4803C, nil, afterDSI: .bankZero) == 0)
            try check(trial.access(1, 0x45004, nil, afterDSI: .bankZero) == 0)
            try check(trial.access(1, 0x4892C, 0x40, afterDSI: .bankZero) == nil)
            for input: VPhoneDCPDisplayIRQ.OffTail in [.bankEcho, .bankPrior, .bankControl] {
                var sample = trial
                try check(sample.access(1, 0x48930, nil, afterDSI: input) == nil)
                try check(sample.access(0, 0x4892C, 0x40, afterDSI: input) == nil)
                try check(sample.access(1, 0x4892C, 0x51, afterDSI: input) == nil)
                try check(sample.access(1, 0x4892C, 0x40, afterDSI: input) == 0x40)
                try check(sample.access(0, 0x48930, nil, afterDSI: input) == nil)
                try check(sample.access(1, 0x48930, 0, afterDSI: input) == nil)
                if input != .bankEcho {
                    try check(sample.access(1, 0x48930, nil, afterDSI: input) == nil)
                    try check(sample.access(1, 0x48930, nil, afterDSI: input, prior: 0x40) == nil)
                }
                let expected: UInt32 = input == .bankEcho ? 0x40 : 0x51
                try check(sample.access(1, 0x48930, nil, afterDSI: input, prior: 0x51) == expected)
                try check(sample.log.count == 41 && sample.log.last?.value == expected)
                try check(sample.access(1, 0x48930, nil, afterDSI: input, prior: 0x51) == nil)
                try check(sample.access(1, 0x48930, nil, afterDSI: .poll(1)) == nil)
                try check(sample.access(0, 0x48024, 0x2000_8000, afterDSI: input) == nil)
                try check(sample.access(1, 0x48024, 0x2000_C000, afterDSI: input) == nil)
                try check(sample.access(1, 0x48024, nil, afterDSI: input) == nil)
                let control: UInt32? = input == .bankControl ? 0x2000_8000 : nil
                try check(sample.access(1, 0x48024, 0x2000_8000, afterDSI: input) == control)
                try check(sample.access(1, 0x48024, 0x2000_8000, afterDSI: input) == nil)
                try check(sample.access(0, 0x184010, 0, afterDSI: input) == nil)
                try check(sample.access(1, 0x184010, 0x7C6, afterDSI: input) == nil)
                try check(sample.access(1, 0x184010, nil, afterDSI: input) == nil)
                try check(sample.access(1, 0x184010, 0, afterDSI: input) == nil)
                if input == .bankControl { try testOffM3(sample) }
            }
            try check(trial.access(1, 0x4892C, 0x51, afterDSI: .bankIdle) == nil)
            try check(trial.access(1, 0x4892C, 0x40, afterDSI: .bankIdle) == 0x40)
            try check(!trial.offBankRead && trial.access(1, 0x48930, nil, afterDSI: .poll(1)) == nil)
            try check(trial.access(1, 0x48930, nil, afterDSI: .bankIdle) == 0 && trial.offBankRead)
            try check(trial.access(1, 0x48930, nil, afterDSI: .bankIdle) == nil)
            for tick in 1 ... 8 {
                try check(trial.access(1, 0x48930, nil, afterDSI: .poll(tick - 1)) == nil)
                try check(trial.access(1, 0x48930, nil, afterDSI: .poll(tick + 1)) == nil)
                try check(trial.access(0, 0x48930, nil, afterDSI: .poll(tick)) == nil)
                try check(trial.access(1, 0x48930, 0, afterDSI: .poll(tick)) == nil)
                try check(trial.access(1, 0x48930, nil, afterDSI: .poll(tick)) == 0)
            }
        }
    }
}

private func testPowerTable() throws {
    let base: UInt64 = 0x111000
    let count = 3459
    let variants = VPhoneDCPPowerTable.Input.allCases.flatMap { [($0, false), ($0, true)] }
    for (input, tail) in variants {
        var table = VPhoneDCPPowerTable(input, tailZero: tail)
        try check(table.read(0x115E6C) == nil && !table.tailComplete)
        try check(table.read(base) == nil && !table.store(base + 4, 1))
        for upload in 0 ..< 2 {
            for i in 0 ..< count {
                let offset = base + UInt64(i * 4)
                let value = UInt32(i + upload * 16384)
                if i == 1 { try check(!table.store(base, 0)) }
                try check(table.read(base) == nil)
                try check(table.store(offset, value))
            }
            try check(table.uploads.count == upload + 1)
            try check(table.uploads[upload].first == UInt32(upload * 16384))
            try check(table.uploads[upload].last == UInt32(count - 1 + upload * 16384))
        }
        try check(table.differences == count && !table.store(base, 1))
        try check(table.read(0x115E6C) == nil)
        try check(table.read(base + 4) == nil && table.read(base + 2) == nil && table.reads == 0)
        for i in 0 ..< count {
            let offset = base + UInt64(i * 4)
            let expected = input == .zero ? 0 : UInt32(i + (input == .last ? 16384 : 0))
            try check(table.read(offset) == expected && table.read(offset) == nil && table.reads == i + 1)
        }
        try check(table.read(base) == nil && table.read(0x11460C) == nil)
        if tail {
            let crc = table.crc32
            try check(table.read(0x115E68) == nil && table.read(0x115E70) == nil)
            for i in 0 ..< 228 {
                let offset = UInt64(0x115E6C + i * 4)
                try check(!table.tailComplete && table.read(offset + 2) == nil)
                try check(table.read(offset) == 0 && table.read(offset) == nil)
                try check(table.tailReads == i + 1 && table.reads == count && table.crc32 == crc)
                try check(table.accessCount == count + i + 1)
            }
            try check(table.tailComplete && table.read(0x1161FC) == nil && table.read(0x115E6C) == nil)
        } else {
            try check(table.read(0x115E6C) == nil && table.tailReads == nil && !table.tailComplete)
            try check(table.accessCount == count)
        }
        try check(table.uploads[0].crc32 != table.uploads[1].crc32)
        try check(table.matchesReadback(at: 1, first: 1, last: 16385) == (input == .last && tail))
        try check(!table.matchesReadback(at: 1, first: 2, last: 16385))
        try check(!table.matchesReadback(at: 1, first: 1, last: 16386))
        if input == .zero {
            try check(table.firstValue == 0 && table.lastValue == 0)
            try check(table.crc32 != table.uploads[0].crc32 && table.crc32 != table.uploads[1].crc32)
        } else {
            let source = table.uploads[input == .first ? 0 : 1]
            try check(table.crc32 == source.crc32 && table.firstValue == source.first && table.lastValue == source.last)
        }
    }
}

private func testOffM3(_ original: VPhoneDCPDisplayIRQ) throws {
    var sample = original
    let words: [(UInt64, UInt32)] = [(0x184010, 0), (0x184014, 0), (0x1D4008, 2), (0x1D4048, 0), (0x1D405C, 0x2_0001)]
    for (offset, value) in words {
        try check(sample.access(0, offset, value, afterDSI: .bankWrites) == nil)
        try check(sample.access(1, offset, nil, afterDSI: .bankWrites) == nil)
        try check(sample.access(1, offset, value ^ 1, afterDSI: .bankWrites) == nil)
        try check(sample.access(1, offset, value, afterDSI: .bankWrites) == value)
        try check(sample.access(1, offset, value, afterDSI: .bankWrites) == nil)
        try check(sample.access(1, 0x48930, nil, afterDSI: .poll(sample.log.count - 40)) == nil)
    }
    try check(sample.log.count == 47 && sample.access(0, 0x1D405C, nil, afterDSI: .bankWrites) == nil)
    for input: VPhoneDCPDisplayIRQ.OffTail in [.m3Zero, .m3Echo, .m3Cycle] {
        var copy = sample
        try check(copy.access(0, 0x1D4050, nil, afterDSI: input) == nil)
        try check(copy.access(1, 0x1D405C, nil, afterDSI: input) == nil)
        let expected: UInt32 = input == .m3Zero ? 0 : 0x2_0001
        try check(copy.access(0, 0x1D405C, nil, afterDSI: input) == expected)
        try check(copy.access(0, 0x1D405C, nil, afterDSI: input) == nil)
        if input != .m3Cycle {
            try check(copy.access(1, 0x1D405C, 0x2_0000, afterDSI: input) == nil)
            continue
        }
        try check(copy.access(1, 0x1D4050, 0x2_0001, afterDSI: input) == nil)
        try check(copy.access(1, 0x1D405C, 0x2_0000, afterDSI: input) == 0x2_0000)
        try check(copy.access(0, 0x1D4050, nil, afterDSI: input) == nil)
        try check(copy.access(1, 0x1D4050, 0x2_0001, afterDSI: input) == 0x2_0001)
        try check(copy.access(0, 0x1D405C, nil, afterDSI: input) == nil)
        try check(copy.access(0, 0x1D4050, nil, afterDSI: input) == 0x2_0001)
        try check(copy.access(1, 0x1D4050, 0x2_0000, afterDSI: input) == 0x2_0000)
        try check(copy.log.count == 52 && copy.access(1, 0x111000, nil, afterDSI: input) == nil)
        try check(copy.completedM3)
    }
    try check(original.log.count == 42)
}

private func testDCPSMCOutbox(_ board: VPhoneD16Board) throws {
    guard let smc = board.devices["smc"] else { throw TestFailure("Missing D16AP SMC") }
    let base = smc.base
    try check(base == 0x2_3E40_0000 && smc.size == 0x6C000)
    try rejects { _ = try VPhoneDCPSMC(nil) }
    try rejects { _ = try VPhoneDCPSMC(board.devices["uart0"]) }
    var outbox = try VPhoneDCPSMC(smc)
    try check(outbox.status(ipa: base + 0xC110) == 0x20001)
    try check(outbox.status(ipa: base + 0x8110) == nil && outbox.status(ipa: base + 0xC114) == nil)
    try check(outbox.status(ipa: 0) == nil && outbox.status(ipa: .max) == nil)
    try check(!outbox.send(.init(offset: 0xC800, first: 1, second: 256)))
    try check(!outbox.send(.init(offset: 0xC800, first: nil, second: nil)))
    try check(!outbox.send(.init(offset: 0x4820, first: 1, second: 2)))
    try check(outbox.requests.isEmpty)
    for i in 0 ..< 16 {
        try check(outbox.send(.init(offset: 0xC800, first: UInt64(i), second: 2)))
    }
    try check(!outbox.send(.init(offset: 0xC800, first: 16, second: 2)))
    try check(outbox.status(ipa: base + 0xC110)! & 0x30000 == 0x10000)
    try check(outbox.requests.count == 16 && outbox.requests.last == .init(endpoint: 2, data: 15))
}

private func testGFXASCIOP(_ board: VPhoneD16Board) throws {
    guard let gfx = board.devices["gfx-asc"] else { throw TestFailure("Missing D16AP gfx-asc") }
    let base = gfx.base
    try check(gfx.compatible == "iop,ascwrap-v4" && base == 0x2_0640_0000 && gfx.size == 0x6C000)

    // The two ASC instances have independent windows and register state.
    var control = try VPhoneASCIOP(gfx, profile: .control)
    var dcp = try VPhoneASCIOP(board.devices["dcp"], profile: .control)
    try check(dcp.access(ipa: base + 0x40, write: 0x400) == nil)
    try check(control.access(ipa: dcp.window.base + 0x40, write: 0x400) == nil)
    try check(control.access(ipa: base + 0x42, write: 0) == nil && control.log.isEmpty)
    try check(control.access(ipa: base + 0x40, write: nil) == 0)
    try check(control.access(ipa: base + 0x40, write: 0x400) == 0x400)
    try check(control.access(ipa: base + 0x40, write: 0x401) == 0x401)
    try check(control.access(ipa: base + 0x40, write: 0x000F_0401) == 0x000F_0401)
    try check(control.access(ipa: base + 0x40, write: 0x0010_0401) == nil)
    try check(control.access(ipa: base + 0x40, write: 2) == nil)
    try check(control.access(ipa: base + 0x40, write: nil) == 0x000F_0401)
    try check(dcp.access(ipa: dcp.window.base + 0x40, write: nil) == 0)
    try check(control.access(ipa: base + 0x400, write: 0x400) == 0x400)
    try check(control.access(ipa: base + 0x400, write: 0x800) == nil)
    try check(control.access(ipa: base + 0x80C, write: 0x6000_0001) == 0x6000_0001)
    try check(control.access(ipa: base + 0x80C, write: 0x8000_0000) == nil)
    for i in 0 ..< 6 {
        try check(control.access(ipa: base + 0xA00 + UInt64(4 * i), write: .max) == .max)
        try check(control.access(ipa: base + 0xA80 + UInt64(4 * i), write: 0) == 0)
        try check(control.masks[i] == .max)
    }
    try check(control.access(ipa: base + 0x1000, write: 0xA) == 0xA)
    try check(control.access(ipa: base + 0x1004, write: 0xA) == 0xA)
    try check(control.access(ipa: base + 0x1018, write: 2) == 2)
    try check(control.access(ipa: base + 0x1018, write: nil) == nil)
    try check(control.pending(ipa: base + 0x1018, width: 4, store: nil)?.offset == 0x1018)

    // IPI profile: non-destructive read of +0x1018, while +0x4100 mailbox mask remains pending.
    var ipi = try VPhoneASCIOP(gfx, profile: .ipi)
    try check(ipi.access(ipa: base + 0x40, write: nil) == 0)
    try check(ipi.access(ipa: base + 0x1018, write: nil) == 0)
    try check(ipi.access(ipa: base + 0x1018, write: 2) == 2)
    try check(ipi.access(ipa: base + 0x4100, write: 0x11) == nil)
    let pendingInbox = ipi.pending(ipa: base + 0x4100, width: 4, store: 0x11)
    try check(pendingInbox?.offset == 0x4100 && pendingInbox?.width == 4 && pendingInbox?.store == 0x11)

    // Mailbox profile: INBOX (+0x4100 = 0x11), OUTBOX (+0x4100 = 0x1100), and +0xA94 bits 5..8 clear.
    var mailbox = try VPhoneASCIOP(gfx, profile: .mailbox)
    for offset in stride(from: UInt64(0xA00), through: 0xA14, by: 4) {
        try check(mailbox.access(ipa: base + offset, write: .max) == .max)
        try check(mailbox.access(ipa: base + offset + 0x80, write: 0) == 0)
    }
    try check(mailbox.access(ipa: base + 0x4100, write: 0x11) == 0x11)
    try check(mailbox.access(ipa: base + 0x4100, write: 0x1100) == 0x1100)
    try check(mailbox.access(ipa: base + 0x4100, write: 0x1112) == nil)
    var expectedMask = UInt32.max
    for bit: UInt32 in [5, 6, 7, 8] {
        try check(mailbox.access(ipa: base + 0xA94, write: nil) == expectedMask)
        let clear: UInt32 = 1 << bit
        try check(mailbox.access(ipa: base + 0xA94, write: clear) == clear)
        expectedMask &= ~clear
    }
    try check(mailbox.masks == [.max, .max, .max, .max, .max, 0xFFFF_FE1F])
    try check(mailbox.access(ipa: base + 0x4100, write: nil) == 0x1100)
    try check(mailbox.access(ipa: base + 0x4108, write: 0x11) == nil)
    try check(mailbox.access(ipa: base + 0x8830, write: 0) == nil)
    // CpAd + 0x120008 (0x206120008) is below gfx-asc wrapper base and must never be claimed as pendingIO.
    try check(mailbox.pending(ipa: 0x2_0612_0008, width: 8, store: nil) == nil)
    for inputs: VPhoneGFXPlatform.Inputs in [.wrapper, .cpu] {
        let partial = try VPhoneGFXPlatform(gfx, inputs: inputs)
        try rejects { _ = try VPhoneGFXCPUIO(partial) }
    }
    var cpu = try VPhoneGFXCPUIO(VPhoneGFXPlatform(gfx, inputs: .both))
    let tuning = VPhoneIcestormTuning(aon: 0)
    try check(cpu.read(ipa: base + 0x40, width: 8, tuning: tuning) == nil)
    try check(cpu.read(ipa: 0x2_0612_0008, width: 8, tuning: tuning) == 0)
    try check(cpu.read(ipa: 0x2_0605_1838, width: 8, tuning: tuning) == tuning.ehid10)
}

private func testH26GFXASCIOP(_ board: VPhoneD16Board) throws {
    guard let gfx = board.devices["gfx-asc"] else { throw TestFailure("Missing D16AP gfx-asc") }
    let base = gfx.base
    try check(gfx.compatible == "iop,ascwrap-v4" && base == 0x2_0640_0000 && gfx.size == 0x6C000)

    // Control profile: observed GFX _RTK_dev_asc_config (0x000F_0401 vs DCP 0x000A_0401)
    // and _RTK_dev_wrapper_icu writes; IPI status read remains rejected under .control.
    var control = try VPhoneASCIOP(gfx, profile: .control)
    try check(control.access(ipa: base + 0x40, write: nil) == 0)
    try check(control.access(ipa: base + 0x40, write: 0x400) == 0x400)
    try check(control.access(ipa: base + 0x40, write: 0x401) == 0x401)
    try check(control.access(ipa: base + 0x40, write: 0x000F_0401) == 0x000F_0401)
    try check(control.access(ipa: base + 0x40, write: 0x0010_0401) == nil)
    try check(control.access(ipa: base + 0x40, write: 2) == nil)
    try check(control.access(ipa: base + 0x400, write: 0x400) == 0x400)
    try check(control.access(ipa: base + 0x400, write: 0x800) == nil)
    try check(control.access(ipa: base + 0x80C, write: 0x6000_0001) == 0x6000_0001)
    try check(control.access(ipa: base + 0x80C, write: 0x8000_0000) == nil)
    for i in 0 ..< 6 {
        try check(control.access(ipa: base + 0xA00 + UInt64(4 * i), write: .max) == .max)
        try check(control.access(ipa: base + 0xA80 + UInt64(4 * i), write: 0) == 0)
        try check(control.masks[i] == .max)
    }
    try check(control.access(ipa: base + 0x1000, write: 0xA) == 0xA)
    try check(control.access(ipa: base + 0x1004, write: 0xA) == 0xA)
    try check(control.access(ipa: base + 0x1018, write: 2) == 2)
    try check(control.access(ipa: base + 0x1018, write: nil) == nil)
    try check(control.pending(ipa: base + 0x1018, width: 4, store: nil)?.offset == 0x1018)

    // IPI profile: non-destructive read of +0x1018, while +0x4100 mailbox mask remains pending.
    var ipi = try VPhoneASCIOP(gfx, profile: .ipi)
    try check(ipi.access(ipa: base + 0x1018, write: nil) == 0)
    try check(ipi.access(ipa: base + 0x1018, write: 2) == 2)
    try check(ipi.access(ipa: base + 0x4100, write: 0x11) == nil)
    let pendingInbox = ipi.pending(ipa: base + 0x4100, width: 4, store: 0x11)
    try check(pendingInbox?.offset == 0x4100 && pendingInbox?.width == 4 && pendingInbox?.store == 0x11)

    // Mailbox profile: INBOX (+0x4100 = 0x11), OUTBOX (+0x4100 = 0x1100), and +0xA94 bits 5..8 clear.
    var mailbox = try VPhoneASCIOP(gfx, profile: .mailbox)
    try check(mailbox.access(ipa: base + 0xA14, write: .max) == .max)
    try check(mailbox.access(ipa: base + 0x4100, write: 0x11) == 0x11)
    try check(mailbox.access(ipa: base + 0x4100, write: 0x1100) == 0x1100)
    try check(mailbox.access(ipa: base + 0x4100, write: 0x1112) == nil)
    var expectedMask = UInt32.max
    for bit: UInt32 in [5, 6, 7, 8] {
        try check(mailbox.access(ipa: base + 0xA94, write: nil) == expectedMask)
        let clear: UInt32 = 1 << bit
        try check(mailbox.access(ipa: base + 0xA94, write: clear) == clear)
        expectedMask &= ~clear
    }
    try check(mailbox.masks[5] == 0xFFFF_FE1F)
    // CpAd + 0x120008 (0x206120008) is below gfx-asc wrapper base and must never be claimed as pendingIO.
    try check(mailbox.pending(ipa: 0x2_0612_0008, width: 8, store: nil) == nil)

    // FIFO profile on gfx-asc + CpAd CPU-core aperture check against real D16AP DeviceTree.
    var fifo = try VPhoneASCIOP(gfx, profile: .fifo)
    try check(fifo.access(ipa: base + 0x80C, write: 0x6000_0001) == 0x6000_0001)
    try check(fifo.access(ipa: base + 0x4100, write: 0x11) == 0x11)
    try check(fifo.access(ipa: base + 0x4100, write: 0x1100) == 0x1100)
    try check(fifo.access(ipa: base + 0x4108, write: 0x10) == 0x10 && fifo.fifoMask == 0x1101)
    try check(fifo.canReceive(on: .nonempty))
    var cpuIO = try VPhoneH26GFXCPUIO(device: gfx)
    try check(cpuIO.base == 0x2_0600_0000)
    try check(cpuIO.access(ipa: 0x2_0612_0008, write: nil, tuning: VPhoneIcestormTuning(aon: 0)) == 0)
    try check(cpuIO.access(ipa: 0x2_0605_1838, write: nil, tuning: VPhoneIcestormTuning(aon: 0)) == 0x3000528002788)
}
