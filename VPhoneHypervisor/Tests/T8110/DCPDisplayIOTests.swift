func testASCDisplay(_ board: VPhoneD16Board) throws {
    try testDCPWalk()
    try testDCPSwapTables()
    // LDR Xt, [Xn, #imm]! and STR Xt, [Xn, #imm]! in the A64 pre-index class.
    let read: UInt64 = 0x9200_0006, write = read | 64
    let fields: UInt32 = (0xF8 << 24) | (3 << 10) | (8 << 5)
    let load = fields | (1 << 22) | (8 << 12)
    let store = fields | (8 << 12) | 9
    let zeroStore = fields | (0x58 << 12) | 31
    guard let ldr = VPhoneARM64PreIndex(word: load, syndrome: read),
          let str = VPhoneARM64PreIndex(word: store, syndrome: write),
          let strZero = VPhoneARM64PreIndex(word: zeroStore, syndrome: write),
          let negative = VPhoneARM64PreIndex(word: fields | (504 << 12) | 2, syndrome: write)
    else { throw TestFailure("Missing pre-index store or load") }
    try check(ldr.base == 8 && ldr.data == 0 && !ldr.store && ldr.displacement == 8)
    try check(str.base == 8 && str.data == 9 && str.store && str.matches(base: 16, far: 24))
    try check(strZero.base == 8 && strZero.data == 31 && strZero.store && strZero.displacement == 0x58 &&
              strZero.matches(base: 0xFFFF_FFA0_0103_C000, far: 0xFFFF_FFA0_0103_C058))
    try check(!ldr.matches(base: 0x1001, far: 0x1009) && !ldr.matches(base: 8, far: 24))
    try check(!ldr.matches(base: UInt64.max - 7, far: 0))
    try check(negative.displacement == -8 && negative.matches(base: 24, far: 16))
    try check(!negative.matches(base: 0, far: UInt64.max - 7))
    for word in [load | 8, load | 31, load | (31 << 5), load ^ (1 << 30),
                 load | (1 << 21), load ^ (1 << 11), load ^ (1 << 10), store, zeroStore] {
        try check(VPhoneARM64PreIndex(word: word, syndrome: read) == nil)
    }
    try check(VPhoneARM64PreIndex(word: fields | (31 << 5) | 31, syndrome: write) == nil)
    try check(VPhoneARM64PreIndex(word: load, syndrome: read | (1 << 24)) == nil)
    try check(VPhoneARM64PreIndex(word: load, syndrome: read ^ 1) == nil)
    try rejects { _ = try VPhoneDCPDisplayIO(board.devices["dcp"], dcp: nil) }
    try rejects { _ = try VPhoneDCPDisplayIO(board.devices["disp0"], dcp: board.devices["disp0"]) }
    var display = try VPhoneDCPDisplayIO(board.devices["disp0"], dcp: board.devices["dcp"])
    let ipa = display.window.base + 0x120008
    try check(ipa == 0x231920008)
    try check(display.access(ipa: ipa, write: nil) == 0)
    try check(display.access(ipa: ipa, write: 11) == 11)
    try check(display.access(ipa: ipa - 8, write: 12) == nil)
    try check(display.access(ipa: ipa, write: 1 << 32) == nil)
    try check(display.access(ipa: ipa, write: nil) == 11 && display.log.count == 3)
    var tuning = VPhoneIcestormTuning()
    let ehid = display.window.base + 0x51838
    try check(display.access(ipa: ehid, write: nil) == nil)
    try check(display.access(ipa: ehid, write: 0, tuning: tuning) == nil)
    try check(display.access(ipa: ehid, write: nil, tuning: tuning) == 0x3000528002788)
    try check(tuning.write(VPhoneARM64SysRegister(esr: 0x6232_3C14)!, value: 37))
    try check(display.access(ipa: ehid, write: nil, tuning: tuning) == 37)
    let base = display.window.base
    try check(display.access(ipa: base + 0x140008, write: nil) == nil)
    var snapshot = try VPhoneDCPDisplayIO(board.devices["disp0"], dcp: board.devices["dcp"], emptySnapshot: true)
    for offset: UInt64 in [0x140008, 0x140010, 0x140018, 0x145018, 0x52038, 0x52058, 0x52068, 0x52138, 0x52158] {
        try check(snapshot.access(ipa: base + offset, write: nil) == 0)
        try check(snapshot.access(ipa: base + offset, write: 0) == nil)
        try check(snapshot.access(ipa: base + offset + 1, write: nil) == nil)
    }
    try check(snapshot.log.count == 9 && snapshot.access(ipa: base + 0x140020, write: nil) == nil)
    try check(snapshot.access(ipa: base - 8, write: nil) == nil)
    try check(snapshot.access(ipa: .max, write: nil) == nil)
    try rejects { _ = try VPhoneDCPDisplayBank(board.devices["dcp"]) }
    var bank = try VPhoneDCPDisplayBank(board.devices["disp0"])
    let port = bank.window.base + 0x74
    try check(port == 0x2_3134_4074)
    for (extended, restart, limit) in [(false, false, 64), (true, false, 128), (true, true, 192)] {
        var trace = try VPhoneDCPDisplayIO(board.devices["disp0"], dcp: board.devices["dcp"])
        trace.bank = try VPhoneDCPDisplayBank(board.devices["disp0"], extended: extended, restartDSI: restart)
        try check(trace.bank?.logLimit == limit)
        for i in 0 ..< limit {
            try check(trace.bank?.access(ipa: port, write: UInt32(i & 1)) == UInt32(i & 1))
            try check(trace.access(ipa: ipa, write: nil) == 0)
        }
        try check(trace.bank?.access(ipa: port, write: 1) == nil && trace.bank?.pending?.store == 1)
        try check(trace.bank?.logFull == true)
        try check(trace.access(ipa: ipa, write: nil) == nil && trace.log.count == limit && trace.bank?.log.count == limit)
        try check(trace.bank?.access(ipa: port, write: 2) == nil && trace.bank?.pending?.store == 2)
        try check(trace.bank?.logFull == nil)
    }
    for skipped: UInt64 in [0, port - 4, port - 1, port + 4, .max] {
        try check(bank.access(ipa: skipped, write: 1) == nil)
    }
    try check(bank.access(ipa: port, write: nil) == nil && bank.access(ipa: port, write: 2) == nil)
    try check(bank.log.isEmpty)
    for word: UInt32 in [1, 0] {
        try check(bank.access(ipa: port, write: word) == word)
        try check(bank.log.last?.offset == 0x74 && bank.log.last?.value == word)
    }
    try check(bank.log.count == 2 && bank.access(ipa: port, write: nil) == nil)
    try check(bank.pending?.offset == 0x74 && bank.pending?.store == nil)
    try check(bank.access(ipa: bank.window.base + 0x38, write: 0x1122) == nil)
    try check(bank.pending?.offset == 0x38 && bank.pending?.width == 4 && bank.pending?.store == 0x1122)
    try check(bank.access(ipa: port + 1, write: 1) == nil && bank.pending == nil)
    try check(bank.access(ipa: bank.window.base + bank.window.size, write: 0) == nil && bank.pending == nil)
    try check(bank.access(ipa: port, write: 0) == 0 && bank.pending == nil && bank.log.count == 3)
    let bits = bank.window.base + 0x34
    try check(bank.access(ipa: bits, write: nil) == nil && bank.pending?.offset == 0x34)
    try check(bank.access(ipa: bits, write: 0x31) == nil && bank.pending?.store == 0x31)
    try check(bank.access(ipa: bits, write: 0x30) == 0x30 && bank.pending == nil)
    try check(bank.log.last?.offset == 0x34 && bank.log.last?.value == 0x30)
    let timingMask = bank.window.base + 0x2C
    try check(bank.access(ipa: timingMask, write: 0x40) == nil)
    var timing = try VPhoneDCPDisplayBank(board.devices["disp0"], timing: true)
    try check(timing.access(ipa: timingMask, write: nil) == nil)
    for value: UInt32 in [0, 0x80, 0x1c1] { try check(timing.access(ipa: timingMask, write: value) == nil) }
    for value: UInt32 in [0x40, 0x1c0] { try check(timing.access(ipa: timingMask, write: value) == value) }
    for mode: VPhoneDCPADS.Version in [.zero, .expected] {
        var ads = try VPhoneDCPADS(board, version: mode)
        try check(ads.address == 0x2_3133_C000)
        for address: UInt64 in [0, ads.address - 4, ads.address + 1, ads.address + 4, ads.address + 0x4000, .max] {
            try check(ads.access(ipa: address, write: nil) == nil)
        }
        try check(ads.access(ipa: ads.address, write: 0) == nil && ads.reads == 0)
        try check(ads.access(ipa: ads.address, write: nil) == mode.rawValue)
        try check(ads.access(ipa: ads.address, write: nil) == mode.rawValue)
        try check(ads.access(ipa: ads.address, write: nil) == nil && ads.reads == 2)
    }
    try rejects { _ = try VPhoneDCPPipe(board.devices["dcp"], revision: .e4) }
    for revision in [VPhoneDCPPipe.Revision.a0, .e4] {
        var pipe = try VPhoneDCPPipe(board.devices["disp0"], revision: revision)
        let version = pipe.window.base + 0x46020
        try check(version == 0x2_3004_6020 && pipe.window.index == 0)
        for invalid: UInt64 in [version - 4, version + 1, version + 4, .max] {
            try check(pipe.access(ipa: invalid, write: nil) == nil)
        }
        try check(pipe.access(ipa: version, write: 0) == nil && pipe.pending?.store == 0)
        try check(pipe.log.isEmpty)
        try check(pipe.access(ipa: version, write: nil) == revision.rawValue && pipe.pending == nil)
        try check(pipe.log.last?.offset == 0x46020 && pipe.log.last?.write == false)
        let base = pipe.window.base
        try check(pipe.access(ipa: base + 0x48024, write: nil) == nil)
        var empty = try VPhoneDCPPipe(board.devices["disp0"], revision: revision, state: .empty)
        for offset: UInt64 in [0x48024, 0x4802c, 0x4892c] {
            try check(empty.access(ipa: base + offset, write: nil) == 0)
            try check(empty.access(ipa: base + offset, write: 0) == nil && empty.pending?.store == 0)
        }
        try check(empty.access(ipa: base + 0x48028, write: nil) == nil && empty.log.count == 3)
        try check(empty.access(ipa: base + 0x46040, write: nil) == 0x0020_0020)
        var canvas = try VPhoneDCPPipe(board.devices["disp0"], revision: revision, state: .canvas(board))
        try check(canvas.access(ipa: base + 0x46040, write: 0) == nil)
        try check(canvas.access(ipa: base + 0x46040, write: nil) == 1125 << 16 | 2436)
        var idle = try VPhoneDCPPipe(board.devices["disp0"], revision: revision, state: .canvas(board, .idle))
        for offset: UInt64 in [0x50004, 0x4880c] {
            try check(canvas.access(ipa: base + offset, write: nil) == nil)
            try check(idle.access(ipa: base + offset, write: nil) == 0)
            try check(idle.access(ipa: base + offset, write: 1) == nil && idle.pending?.store == 1)
        }
        try check(idle.access(ipa: base + 0x500dc, write: nil) == nil)
        let control = base + 0x126c0
        try check(canvas.access(ipa: control, write: 0xC0064) == nil)
        try check(idle.access(ipa: control, write: 0xC0064) == 0xC0064)
        try check(idle.log.last?.write == true && idle.log.last?.offset == 0x126c0)
        try check(idle.access(ipa: control, write: 0x800C0064) == nil)
        try check(idle.access(ipa: control, write: nil) == nil)
        let events = base + 0x12cfc
        try check(idle.access(ipa: events, write: 0x4140901c) == 0x4140901c)
        try check(idle.access(ipa: events, write: 1) == nil)
        try check(idle.access(ipa: events, write: nil) == nil)
        let field = base + 0x48050
        var blank = try VPhoneDCPPipe(board.devices["disp0"], revision: revision, state: .canvas(board, .blank))
        try check(idle.access(ipa: field, write: nil) == nil)
        try check(blank.access(ipa: field, write: nil) == 0)
        try check(blank.access(ipa: field, write: 0) == nil && blank.pending?.store == 0)
        guard let other = blank.secondary?.base else { throw TestFailure("Missing second display window") }
        try check(other == 0x2_3080_0000)
        try check(idle.access(ipa: other + 0x48050, write: nil) == nil)
        try check(blank.access(ipa: other + 0x48050, write: nil) == 0)
        try check(blank.log.map(\.window) == [0, 1])
        try check(blank.access(ipa: other + 0x4880c, write: nil) == 0)
        try check(blank.access(ipa: other + 0x1d4048, write: 8) == 8)
        try check(blank.access(ipa: other + 0x1d4048, write: 16) == nil)
        try check(blank.access(ipa: other + 0x1d4048, write: nil) == nil)
        try check(blank.access(ipa: base + 0x1d4048, write: 8) == nil)
        try check(blank.access(ipa: other + 0x46040, write: nil) == nil && blank.pending?.window == 1)
        try check(blank.access(ipa: other + 0x126c0, write: 0xC0064) == nil)
        try check(blank.access(ipa: other + 0x48050, write: 1) == nil && blank.pending?.store == 1)
        try check(blank.access(ipa: field, write: nil) == 0 && blank.pending == nil)
        try check(blank.access(ipa: other + 0x40000, write: 0) == nil)
        try rejects { _ = try VPhoneDCPPipe(board.devices["disp0"], revision: revision, tunableMode: .trace) }
        var capture = try VPhoneDCPPipe(board.devices["disp0"], revision: revision, state: .canvas(board, .blank),
                                       tunableMode: .trace)
        try check(capture.access(ipa: other + 0x40000, write: 0) == 0)
        try check(capture.access(ipa: other + 0x40000, write: nil) == nil)
        try check(capture.access(ipa: base + 0x40000, write: 0) == nil)
        try check(capture.access(ipa: other + 0x3fffc, write: 0) == nil)
        try check(capture.access(ipa: other + 0x80000, write: 0) == nil)
        try check(capture.access(ipa: other + 0x80004, write: 2) == 2)
        try check(capture.access(ipa: other + 0x80006, write: 1) == nil)
        try check(capture.access(ipa: other + 0x80018, write: 1) == nil)
        try check(capture.access(ipa: other + 0x40004, write: 0) == nil)
        for offset in stride(from: UInt64(0xa0200), through: 0xa41fc, by: 4) {
            try check(capture.access(ipa: other + offset, write: UInt32(offset)) == UInt32(offset))
        }
        try check(capture.log.isEmpty && capture.pending == nil)
        try check(capture.access(ipa: other + 0xa4200, write: 0) == nil)
        try check(capture.access(ipa: other + 0x46044, write: nil) == nil)
        try check(capture.pending?.reason == .unsupported && capture.tunables?.writes == 4098)
        try check(capture.tunables?.window == 1 && capture.tunables?.runs.count == 3)
        let run = capture.tunables?.runs.last
        try check(run?.start == 0xa0200 && run?.firstValue == 0xa0200)
        try check(run?.end == 0xa41fc && run?.lastValue == 0xa41fc)
        try check(capture.access(ipa: other + 0x187f14, write: 2) == 2)
        try check(capture.access(ipa: other + 0x187f18, write: 0) == nil)
        try check(capture.access(ipa: other + 0x48050, write: 0) == nil)
        try check(capture.access(ipa: other + 0x1d4048, write: 16) == nil)
        try check(capture.access(ipa: other + 0x40010, write: 1) == 1)
        try check(capture.access(ipa: field, write: nil) == 0)
        try check(capture.access(ipa: other + 0x40014, write: 2) == 2)
        try check(capture.tunables?.runs.count == 6 && capture.tunables?.runs.last?.logIndex == 1)
        for _ in 6 ..< 128 { try check(capture.access(ipa: other + 0x40000, write: 0) == 0) }
        let writes = capture.tunables?.writes
        try check(capture.access(ipa: other + 0x40000, write: 1) == nil)
        try check(capture.pending?.reason == .tunablesFull && capture.tunables?.writes == writes)
        try check(capture.access(ipa: other + 0x40004, write: 1) == nil && capture.pending?.reason == .unsupported)
        for _ in 1 ..< 512 { try check(capture.access(ipa: field, write: nil) == 0) }
        try check(capture.access(ipa: field, write: nil) == nil && capture.pending?.reason == .logFull)
        var tables = try VPhoneDCPPipe(board.devices["disp0"], revision: revision, state: .canvas(board, .blank),
                                      tunableMode: .trace)
        for _ in 0 ..< 4 {
            for offset in stride(from: UInt64(0xa0200), through: 0xa41fc, by: 4) {
                try check(tables.access(ipa: other + offset, write: 0) == 0)
            }
        }
        try check(tables.access(ipa: other + 0xa0200, write: 1) == nil)
        try check(tables.pending?.reason == .tunablesFull && tables.tunables?.writes == 16384)
        try check(tables.tunables?.runs.count == 4 && tables.tunables?.runs.last?.lastValue == 0)
        for mode: VPhoneDCPTunables.Mode in [.trace, .lastWrite, .zero, .snapshot] {
            var probe = try VPhoneDCPPipe(board.devices["disp0"], revision: revision,
                                         state: .canvas(board, .blank), tunableMode: mode)
            try check(probe.access(ipa: other + 0x46044, write: nil) == nil)
            try check(probe.access(ipa: other + 0x46094, write: nil) == nil)
            try check(probe.access(ipa: base + 0x46044, write: 1) == nil)
            try check(probe.access(ipa: other + 0x46046, write: 1) == nil)
            try check(probe.access(ipa: other + 0x46044, write: 7) == 7)
            try check(probe.access(ipa: other + 0x46044, write: 0xAA55) == 0xAA55)
            try check(probe.access(ipa: other + 0x46044, write: nil) == (mode == .trace ? nil : mode == .zero ? 0 : 0xAA55))
            try check(probe.access(ipa: base + 0x46044, write: nil) == nil)
            try check(probe.access(ipa: other + 0x46094, write: nil) == (mode == .snapshot ? 0 : nil))
            try check(probe.access(ipa: other + 0x46094, write: 0) == nil)
            try check(probe.access(ipa: other + 0x46090, write: nil) == nil)
            try check(probe.access(ipa: other + 0x46088, write: nil) == nil)
            try check(probe.access(ipa: other + 0x46088, write: 9) == 9)
            try check(probe.access(ipa: other + 0x46088, write: nil) == (mode == .snapshot ? 9 : nil))
            try check(probe.tunables?.writes == 3)
            try check(probe.access(ipa: other + 0x50024, write: 5) == 5)
            try check(probe.access(ipa: other + 0x50024, write: nil) == nil)
        }
        try testDCPTableReads(board, revision, base, other)
        try testDCPPIODMA(board, revision, base, other)
    }
    try testDCPProgramming(board)
    try testDCPDSI(board)
    try testDCPDSIPanel(board)
}

private func testDCPDSI(_ board: VPhoneD16Board) throws {
    try rejects { try board.checkDisplayProbePage(.max) }
    try rejects { try board.checkDisplayProbePage(1) }
    try rejects { try board.checkDisplayProbePage(board.aic.base) }
    var mask = try VPhoneDCPDisplayBank(board.devices["disp0"], timing: true)
    var ports = try VPhoneDCPDisplayBank(board.devices["disp0"], timing: true, dsiPorts: true)
    let field = mask.window.base + 0x2C
    try check(mask.access(ipa: field, write: 0x1C8) == nil)
    try check(ports.access(ipa: field, write: 0x1C8) == 0x1C8 && ports.access(ipa: field, write: 0x1C9) == nil)
    let modes: [VPhoneDCPDSI.Mode] = [.setup, .held, .waiting, .partial, .stop, .ports]
    for mode in modes {
        var dsi = try VPhoneDCPDSI(board, mode: mode)
        let timing = VPhoneDCPAFK.Timing(valid: 1, width: 1080, height: 2340, fpsRaw: 60 << 16, word4: 0, word5: 0)
        try check(dsi.restarted(.retained, timing: timing) == nil && dsi.restarted(.zero, timing: timing) == nil)
        try check(!dsi.restartedPortsReady && !dsi.wakePanelReady && !dsi.enableWakePanel(.on, key: nil))
        let base = dsi.base, top = base + 0x80000
        try check(base == 0x2_3100_0000)
        for invalid: UInt64 in [0, base - 4, base + 0x95, base + 0xd8, top + 0x20, top + 0x58, .max] {
            try check(dsi.access(ipa: invalid, write: nil) == nil && dsi.access(ipa: invalid, write: 0) == nil)
        }
        try check(dsi.access(ipa: base + 0xb4, write: nil) == nil)
        try check(dsi.access(ipa: top + 4, write: 16) == nil && dsi.access(ipa: base + 0xb0, write: 0) == nil)
        try check(dsi.log.isEmpty)
        for ipa in [top + 0x24, top + 0x5c, base + 0x94, base + 0xd0, base + 0xd4, top + 0x34] {
            try check(dsi.access(ipa: ipa, write: nil) == 0)
        }
        try check(dsi.access(ipa: base + 0xb4, write: 3) == nil)
        try check(dsi.access(ipa: base + 0xb4, write: 2) == 2 && dsi.access(ipa: base + 0xb4, write: nil) == 2)
        if mode == .setup {
            try check(dsi.access(ipa: base + 0xb8, write: nil) == nil)
            continue
        }
        try check(dsi.access(ipa: base + 0xb8, write: nil) == 0)
        try check(dsi.access(ipa: base + 0xb8, write: 0x10100) == nil)
        try check(dsi.access(ipa: base + 0xb8, write: 0x100aa) == 0x100aa)
        try check(dsi.access(ipa: base + 0xb8, write: nil) == 0x100aa)
        try check(dsi.access(ipa: top + 0x34, write: 0x9200_30b4) == 0x9200_30b4)
        try check(dsi.access(ipa: top + 0x34, write: nil) == (mode == .held ? 0x9200_30b4 : 0x9200_30b0))
        if mode == .held {
            for _ in dsi.log.count ..< 512 { try check(dsi.access(ipa: top + 0x34, write: nil) == 0x9200_30b4) }
            try check(dsi.access(ipa: top + 0x34, write: nil) == nil && dsi.log.count == 512)
            try check(dsi.pending?.offset == 0x80034 && dsi.full)
            continue
        }
        try check(dsi.access(ipa: top + 4, write: nil) == (mode == .waiting ? 0 : 16))
        if mode == .waiting { continue }
        try check(dsi.access(ipa: base + 0xb0, write: nil) == (mode == .partial ? 0x94 : 0x294))
        try check(dsi.access(ipa: base + 0xc0020, write: 0x3100006c) == nil)
        if mode == .partial { continue }
        try check(dsi.access(ipa: base + 4, write: 1) == 1)
        try check(dsi.access(ipa: base + 0xc0020, write: 0x31000070) == nil)
        try check(dsi.access(ipa: base + 0xc0020, write: 0x3100006c) == (mode == .ports ? 0x3100006c : nil))
        try check(dsi.access(ipa: base + 0xc0028, write: 0x31000070) == (mode == .ports ? 0x31000070 : nil))
        try check(dsi.access(ipa: base + 0xc0020, write: nil) == nil)
    }
    for empty in [false, true] {
        var dsi = try VPhoneDCPDSI(board, mode: .ports)
        let base = dsi.base
        let command = base + 0x6c, status = base + 0x74
        let write = VPhoneDCPSMC.DisplayWrite(value: 0x0300_0002, status: 1, consumed: true, notification: 0x80)
        dsi.enableCommand(write, empty: empty)
        try check(dsi.access(ipa: command, write: 0x2805) == nil)
        try check(dsi.access(ipa: base + 4, write: 1) == 1)
        for offset: UInt64 in [0xc0020, 0xc0024, 0xc0028, 0xc002c] {
            let address: UInt32 = offset < 0xc0028 ? 0x3100_006c : 0x3100_0070
            try check(dsi.access(ipa: base + offset, write: address) == address)
        }
        dsi.enableCommand(.init(value: write.value, status: 1, consumed: true), empty: empty)
        try check(dsi.access(ipa: command, write: 0x2805) == nil)
        dsi.enableCommand(.init(value: write.value, status: 0, consumed: true, notification: 0x80), empty: empty)
        try check(dsi.access(ipa: command, write: 0x2805) == nil)
        dsi.enableCommand(write, empty: empty)
        try check(dsi.access(ipa: status, write: nil) == nil && dsi.access(ipa: status, write: 1) == nil)
        try check(dsi.access(ipa: command, write: 0x2804) == nil && dsi.access(ipa: command, write: nil) == nil)
        try check(dsi.access(ipa: command, write: 0x2805) == 0x2805)
        try check(dsi.access(ipa: command, write: 0x2805) == nil)
        try check(dsi.access(ipa: status, write: nil) == (empty ? 1 : nil))
    }
}

private func testDCPProgramming(_ board: VPhoneD16Board) throws {
    var pipe = try VPhoneDCPPipe(board.devices["disp0"], revision: .e4, state: .canvas(board, .blank),
                                 tunableMode: .blocks, pioDMA: .idle, programming: .clear)
    guard let other = pipe.secondary?.base else { throw TestFailure("Missing second pipe") }
    let base = pipe.window.base
    try check(pipe.access(ipa: other + 0x46030, write: nil) == nil)
    try check(pipe.access(ipa: other + 0x48200, write: 42) == 42)
    try check(pipe.access(ipa: other + 0x46044, write: 5) == 5)
    try check(pipe.access(ipa: other + 0x46044, write: nil) == 5)
    var saved = [(UInt64, UInt32)]()
    for offset in stride(from: UInt64(0x46088), through: 0x46380, by: 4) {
        if VPhoneDCPTunables.contains(offset) {
            try check(pipe.access(ipa: other + offset, write: UInt32(offset)) == UInt32(offset))
        }
        if let value = pipe.access(ipa: other + offset, write: nil) { saved.append((offset, value)) }
    }
    try check(saved.count == 56 && saved.contains { $0.0 == 0x46094 && $0.1 == 0 })
    let writes = pipe.tunables?.writes
    try check(pipe.access(ipa: other + 0x46094, write: 0) == nil)
    try check(pipe.access(ipa: base + 0x46030, write: nil) == nil)
    try check(pipe.access(ipa: other + 0x46030, write: nil) == 0)
    try check(pipe.access(ipa: other + 0x46044, write: 5) == nil)
    try check(pipe.access(ipa: other + 0x46094, write: 1) == nil)
    try check(pipe.access(ipa: other + 0x48154, write: 1) == nil)
    for (offset, value) in saved {
        try check(pipe.access(ipa: other + offset, write: value ^ 1) == nil)
        try check(pipe.access(ipa: other + offset, write: value) == value)
        try check(pipe.access(ipa: other + offset, write: value) == nil)
    }
    try check(pipe.program?.restored == 56 && pipe.tunables?.writes == writes)
    try check(pipe.access(ipa: other + 0x48200, write: nil) == 42)
    try check(pipe.access(ipa: other + 0x48204, write: nil) == nil)
    try check(pipe.access(ipa: other + 0x48160, write: nil) == 0)
    try check(pipe.access(ipa: other + 0x48168, write: nil) == nil)
    try check(pipe.access(ipa: other + 0x48024, write: 0x2000_0000) == 0x2000_0000)
    try check(pipe.access(ipa: other + 0x48024, write: nil) == 0x2000_0000)
    try check(pipe.access(ipa: other + 0x48154, write: 2) == nil)
    for offset: UInt64 in [0x6fffc, 0x70002, 0x7240c, 0x110ffc, 0x11460c, 0xacd08, 0x18402c] {
        try check(pipe.access(ipa: other + offset, write: 0) == nil)
    }
    try check(pipe.access(ipa: base + 0x70000, write: 0) == nil)
    try check(pipe.access(ipa: other + 0x184030, write: nil) == nil)
    try check(pipe.access(ipa: other + 0x184030, write: 2) == nil)
    try check(pipe.access(ipa: other + 0x184030, write: 1) == 1)
    try check(!pipe.beginModeSet(.panel))
    try check(pipe.access(ipa: other + 0x187f88, write: .max) == nil)
    try check(pipe.access(ipa: other + 0x184030, write: nil) == 0)
    try check(pipe.access(ipa: other + 0x187f88, write: .max) == .max)
    try testDCPModeSet(pipe, base, other)
    let count = pipe.program!.writes
    var tables = pipe
    for index in count ..< 16384 {
        let offset = UInt64((index - count) % 2307) * 4
        try check(tables.access(ipa: other + 0x70000 + offset, write: UInt32(index)) == UInt32(index))
    }
    try check(tables.access(ipa: other + 0x70000, write: 0) == nil)
    try check(tables.pending?.reason == .programFull && tables.program?.writes == 16384)
    try check(tables.program?.runs.last?.lastValue == 16383 && tables.tunables?.writes == writes)
    for _ in pipe.program!.runs.count ..< 128 { try check(pipe.access(ipa: other + 0x70000, write: 1) == 1) }
    let full = pipe.program!.writes
    try check(full > count && pipe.access(ipa: other + 0x70000, write: 2) == nil)
    try check(pipe.pending?.reason == .programFull && pipe.program?.writes == full)
}

private func testDCPModeSet(_ original: VPhoneDCPPipe, _ base: UInt64, _ other: UInt64) throws {
    var pipe = original
    try check(pipe.access(ipa: other + 0x48024, write: 0x2000_C000) == nil)
    for mode: VPhoneDCPPipe.ModeSet in [.writes, .firstZero, .bothZero, .panel] {
        pipe = original
        try check(pipe.beginModeSet(mode) && !pipe.beginModeSet(mode))
        let writes: [(UInt64, UInt32)] = [
            (0x48024, 0x2000_C000), (0x4892C, 0x51), (0x4892C, 0x51), (0x48024, 0x2000_8000),
        ]
        for (i, pair) in writes.enumerated() {
            let (offset, value) = pair
            try check(pipe.access(ipa: base + 0x489B8, write: nil) == nil)
            try check(pipe.access(ipa: base + offset, write: value) == nil)
            try check(pipe.access(ipa: other + offset + 1, write: value) == nil)
            try check(pipe.access(ipa: other + offset, write: value ^ 1) == nil && pipe.modeStep == i)
            try check(pipe.access(ipa: other + offset, write: value) == value)
        }
        try check(pipe.modeStep == 4 && !pipe.modeCommandEnabled)
        try check(!pipe.beginPlane())
        try check(pipe.access(ipa: other + 0x48024, write: 0x2000_8000) == nil)
        try check(pipe.access(ipa: base + 0x4803C, write: nil) == nil)
        try check(pipe.access(ipa: base + 0x489B8, write: 0) == nil)
        try check(pipe.access(ipa: base + 0x489B8, write: nil) == (mode == .writes ? nil : 0))
        try check(pipe.access(ipa: base + 0x489B8, write: nil) == nil)
        let both = mode == .bothZero || mode == .panel
        try check(pipe.access(ipa: base + 0x4803C, write: nil) == (both ? 0 : nil))
        try check(pipe.access(ipa: base + 0x4803C, write: nil) == nil)
        try check(pipe.modeCommandEnabled == (mode == .panel))
        try check(pipe.log.count == original.log.count + pipe.modeStep)
        try check(pipe.program?.writes == original.program?.writes)
        try check(pipe.beginPlane() == (mode == .panel))
        if mode == .panel { try testDCPPlane(pipe, base, other) }
    }
}

private func testDCPSwapTables() throws {
    let syndrome: UInt64 = 0x9200_0046
    let word: UInt32 = 0xB800_46E9 // STR W9, [X23], #4
    guard let op = VPhoneARM64PostIndex(word: word, syndrome: syndrome) else {
        throw TestFailure("Missing DCP post-index store")
    }
    try check(op.base == 23 && op.data == 9)
    try check(op.writeback(base: 0x4000, far: 0x4000) == 0x4004)
    try check(op.writeback(base: 0x4000, far: 0x4004) == nil)
    try check(op.writeback(base: 0x4002, far: 0x4002) == nil)
    try check(op.writeback(base: .max - 3, far: .max - 3) == nil)
    for bit in 10 ..< 32 {
        try check(VPhoneARM64PostIndex(word: word ^ (1 << bit), syndrome: syndrome) == nil)
    }
    for bad in [word | 31, word | (31 << 5), (word & ~31) | 23] {
        try check(VPhoneARM64PostIndex(word: bad, syndrome: syndrome) == nil)
    }
    for bad in [syndrome ^ 64, syndrome ^ 1, syndrome | (1 << 24)] {
        try check(VPhoneARM64PostIndex(word: word, syndrome: bad) == nil)
    }

    var tables = VPhoneDCPSwapTables(mode: .ltm)
    try check(tables.access(1, 0x57700, 0) == nil)
    try check(tables.access(0, 0x57700, nil) == nil)
    try check(tables.access(0, 0x57700, 0, postIndex: true) == nil)
    try check(tables.access(1, 0xA0200, 0, postIndex: true) == nil)
    try check(tables.runs.isEmpty && tables.writes == 0)
    for i in stride(from: 0, to: 0x900, by: 4) {
        let offset = UInt64(0x57700 + i)
        try check(tables.access(0, offset - 4, 0) == nil)
        try check(tables.access(0, offset + 1, 0) == nil)
        try check(tables.access(0, offset + 4, 0) == nil)
        try check(tables.access(0, offset, UInt32(i)) == UInt32(i))
    }
    try check(tables.runs.count == 1 && tables.writes == 576)
    try check(tables.runs[0].start == 0x57700 && tables.runs[0].end == 0x57FFC)
    try check(tables.runs[0].firstValue == 0 && tables.runs[0].lastValue == 0x8FC)
    try check(tables.access(0, 0x58000, 0) == nil && tables.access(0, 0x57FFC, nil) == nil)
    try check(tables.access(0, 0x52000, 7) == 7 && tables.runs.count == 2)
    try check(!tables.complete && tables.zeroInputs == 0)
    var both = VPhoneDCPSwapTables(mode: .bothZero)
    for offset: UInt64 in [0x88004, 0xC258] {
        try check(both.access(0, offset, nil) == nil)
        try check(both.access(0, offset, 0) == nil)
        try check(both.access(1, offset, nil) == nil)
    }
    try check(!both.complete && both.runs.isEmpty && both.zeroInputs == 0)
    var second = VPhoneDCPSwapTables(mode: .second)
    try check(second.access(0, 0x57700, 0) == nil && second.access(0, 0x50184, nil) == nil)
    try check(second.access(1, 0x50184, 16) == nil && second.access(0, 0x50184, 16, postIndex: true) == nil)
    try check(second.access(0, 0x50184, 16) == 16 && second.access(0, 0x50200, 0) == nil)
    try check(second.access(0, 0x500E4, 0) == nil && second.access(0, 0x500E0, 0) == 0)
    try check(second.runs.count == 2 && second.writes == 2 && !second.complete)
    var update = VPhoneDCPSwapTables(mode: .repeated)
    let prefix: [UInt64] = [0x50184, 0x500E0, 0x500E4, 0x500E8, 0x500EC, 0x50218, 0x5021C, 0x50228,
                            0x50004, 0x51004, 0x58004, 0x59004, 0x58218, 0x60014, 0x60018, 0x60004]
    for offset in prefix {
        try check(update.access(1, offset, 0) == nil && update.access(0, offset, nil) == nil)
        try check(update.access(0, offset, 0, postIndex: true) == nil && update.access(0, offset, 0) == 0)
    }
    try check(update.access(0, 0x100004, 0) == nil && update.writes == 16)
    for offset: UInt64 in [0x180050, 0x180004, 0x180048, 0x18004C, 0x180000, 0x180044] {
        try check(update.access(0, offset, 1) == 1)
    }
    try check(update.access(0, 0x184010, 0) == nil && update.access(0, 0xC258, 0) == nil)
    try check(update.access(1, 0xC258, nil) == nil && update.access(0, 0xC258, nil) == 0)
    try check(update.access(1, 0xC258, 0) == 0 && update.access(1, 0x14798, 0) == 0 && !update.complete)
    try check(update.access(0, 0x4602C, 0) == 0 && update.complete && update.access(0, 0x4602C, 0) == nil)
    try check(update.runs.count == 20 && update.writes == 25 && update.zeroInputs == 1 && update.postIndexed == 0)
    for mode in [VPhoneDCPSwapTables.Mode.wakeSecondWrites, .wakeSecond] {
        var next = VPhoneDCPSwapTables(mode: mode)
        for offset in prefix { try check(next.access(0, offset, 0) == 0) }
        try check(next.access(0, 0x100004, 0) == nil && next.writes == 16)
        for offset: UInt64 in [0x180050, 0x180004, 0x180048, 0x18004C, 0x180000, 0x180044] {
            try check(next.access(0, offset, 1) == 1)
        }
        try check(next.access(0, 0xC258, nil) == nil && next.access(1, 0x184010, 1991) == nil)
        try check(next.access(0, 0x184010, 1991) == 1991 && next.writes == 23)
        try check(next.access(0, 0x184010, 1991) == nil && next.access(0, 0xC258, 0) == nil)
        if mode == .wakeSecondWrites {
            try check(next.access(0, 0xC258, nil) == nil && !next.complete)
            continue
        }
        try check(next.access(0, 0xC258, nil) == 0 && next.access(0, 0xC258, nil) == nil)
        try check(next.access(1, 0xC258, 0) == 0 && next.access(1, 0x14798, 0) == 0 && !next.complete)
        try check(next.access(0, 0x4602C, 0) == 0 && next.complete && next.writes == 26)
        try check(next.runs.count == 21 && next.zeroInputs == 1 && next.postIndexed == 0)
    }
    try testDCPWakeTables()
}

private func testDCPWakeTables() throws {
    var cold = VPhoneDCPSwapTables(mode: .bothZero), wake = VPhoneDCPSwapTables(mode: .wake)
    let common: [(Int, Int)] = [
        (0x57700, 0x57FFC), (0x52000, 0x53E08), (0x501C4, 0x501FC), (0x54118, 0x569F4),
        (0x50184, 0x50184), (0x50200, 0x50200), (0x500E0, 0x500EC), (0x50218, 0x5021C),
        (0x50228, 0x50228), (0x50004, 0x50004), (0x51004, 0x51004), (0x58004, 0x58004),
        (0x59004, 0x59004), (0x58218, 0x58218),
    ]
    for (first, last) in common {
        for offset in stride(from: first, through: last, by: 4) {
            try check(cold.access(0, UInt64(offset), 0) == 0 && wake.access(0, UInt64(offset), 0) == 0)
        }
    }
    try check(wake.writes == 5144 && wake.runs.count == 14)
    try check(cold.access(0, 0x6001C, 0) == nil && cold.access(0, 0x63C30, 0) == 0)
    try check(wake.access(0, 0x63C30, 0) == nil && wake.access(0, 0x6001C, nil) == nil)
    try check(wake.access(0, 0x6001C, 0, postIndex: true) == nil && wake.access(1, 0x6001C, 0) == nil)
    try check(wake.access(0, 0x6001C, 1) == 1 && wake.writes == 5145 && wake.runs.count == 15)
    try check(wake.access(0, 0x6001C, 1) == nil && wake.access(0, 0x60024, 1) == nil)
}

private func testDCPPlane(_ initial: VPhoneDCPPipe, _ base: UInt64, _ other: UInt64) throws {
    var pipe = initial
    try check(!pipe.beginPlane())
    try check(!pipe.beginSecondPlane(tables: nil))
    try check(!pipe.beginPlane(tables: .wake) && !pipe.beginSecondPlane(tables: .wake))
    try check(!pipe.beginRedraw(total: .cycle, tables: .wake))
    try check(!pipe.beginRedrawIRQ(.bit10, after: 1) && !pipe.beginRedrawPlane(after: 1, tables: .wakeSecond))
    try check(pipe.access(ipa: base + 0x57700, write: 0) == nil)
    try check(pipe.access(ipa: other + 0xA0200, write: 0, postIndex: true) == nil)
    try check(pipe.access(ipa: base + 0x50238, write: nil) == nil)
    try check(pipe.access(ipa: other + 0x50238, write: 4) == nil)
    try check(pipe.access(ipa: base + 0x50238, write: 5) == nil)
    try check(pipe.access(ipa: base + 0x5023C, write: 4) == nil)
    try check(pipe.access(ipa: base + 0x50030, write: 0x1000) == nil)
    try check(pipe.plane?.writes == 0 && pipe.log.count == initial.log.count)
    // Deliberately use two distinct addresses. No AFK address is available
    // to this decoder and neither pair may supply the other pair's fields.
    var second = VPhoneDCPPlane(second: true)
    try check(!second.store(0x50238, value: 4) && second.writes == 0)
    for (offset, word): (UInt64, UInt32) in [
        (0x50238, 4), (0x50030, 0x1000), (0x51008, 0x1000), (0x50034, 0x3210),
        (0x50010, 0), (0x5000C, 0), (0x50008, 0), (0x50060, 0x3456_0000), (0x50054, 8),
        (0x51018, 0x4567_0000), (0x5100C, 9), (0x500B4, 4608), (0x500C0, 0),
        (0x500CC, 0x0465_0984), (0x500F4, 0),
    ] {
        try check(pipe.access(ipa: base + offset, write: word) == word)
        if offset != 0x50238 { try check(second.store(offset, value: word)) }
    }
    try check(second.writes == 14 && second.firstAddress == 0x8_3456_0000 && second.secondAddress == 0x9_4567_0000)
    try check(second.stride == 4608 && second.width == 1125 && second.height == 2436 && !second.complete)
    try check(pipe.plane?.firstAddress == 0x8_3456_0000 && pipe.plane?.secondAddress == 0x9_4567_0000)
    try check(pipe.plane?.stride == 4608 && pipe.plane?.width == 1125 && pipe.plane?.height == 2436)
    try check(pipe.access(ipa: base + 0x50124, write: 0x0984_0465) == nil && pipe.plane?.writes == 15)
    try check(pipe.access(ipa: base + 0x50124, write: 0x0465_0984) == 0x0465_0984)
}

private func testDCPPIODMA(_ board: VPhoneD16Board, _ revision: VPhoneDCPPipe.Revision,
                           _ base: UInt64, _ other: UInt64) throws {
    var control = try VPhoneDCPPipe(board.devices["disp0"], revision: revision,
                                    state: .canvas(board, .blank), tunableMode: .blocks)
    try check(control.access(ipa: base + 0x400b4, write: nil) == nil)
    try check(control.access(ipa: base + 0x40000, write: 0) == nil)
    for (input, version): (VPhoneDCPPipe.PIODMA, UInt32) in [(.idle, 0), (.busy, 0), (.second, 0x10001), (.third, 0x50000)] {
        var pipe = try VPhoneDCPPipe(board.devices["disp0"], revision: revision, state: .canvas(board, .blank),
                                     tunableMode: .blocks, pioDMA: input)
        try check(pipe.access(ipa: base + 0x400b4, write: nil) == version)
        try check(pipe.access(ipa: other + 0x400b4, write: nil) == nil)
        try check(pipe.access(ipa: base + 0x400b4, write: version) == nil)
        try check(pipe.access(ipa: base + 0x40000, write: nil) == 0)
        try check(pipe.access(ipa: base + 0x40000, write: 1) == 1)
        try check(pipe.access(ipa: base + 0x40000, write: 2) == nil)
        try check(pipe.access(ipa: base + 0x40000, write: nil) == 1)
        try check(pipe.access(ipa: base + 0x4000c, write: nil) == (input == .busy ? 0x8000_0000 : 0))
        try check(pipe.access(ipa: base + 0x40004, write: nil) == 0)
        try check(pipe.access(ipa: base + 0x40008, write: 0x1f) == 0x1f)
        try check(pipe.access(ipa: base + 0x40054, write: 7) == 7)
        for offset: UInt64 in [0x40004, 0x40008, 0x4000c, 0x40014, 0x40044, 0x40054, 0x400ec, 0x40110] {
            try check(pipe.access(ipa: base + offset, write: 0) == nil)
        }
        for offset: UInt64 in [0x40024, 0x40040, 0x400f0, 0x4010c] {
            try check(pipe.access(ipa: base + offset, write: nil) == nil)
            try check(pipe.access(ipa: base + offset, write: 1) == nil)
            try check(pipe.access(ipa: base + offset, write: 0) == 0)
        }
        try check(pipe.access(ipa: base + 0x40014, write: nil) == nil)
        try check(pipe.access(ipa: base + 0x40026, write: 0) == nil)
        for _ in pipe.log.count ..< 512 { try check(pipe.access(ipa: base + 0x40004, write: nil) == 0) }
        try check(pipe.access(ipa: base + 0x40000, write: 0) == nil)
        try check(pipe.pending?.reason == .logFull && pipe.pioControl == 1)
    }
}

private func testDCPTableReads(_ board: VPhoneD16Board, _ revision: VPhoneDCPPipe.Revision,
                               _ base: UInt64, _ other: UInt64) throws {
    for mode: VPhoneDCPTunables.Mode in [.tables, .blocks] {
        var off = VPhoneDCPTunables(mode: mode)
        try check(off.offModeWord == nil)
        try check(off.record(0x46044, value: 7, logIndex: 0))
        for word: UInt32 in [0, 0xAA55, 0xA5A5_5A5A] {
            try check(off.record(0x489B8, value: word, logIndex: 0))
            try check(off.offModeWord == (mode == .blocks ? word : nil))
            try check(off.read(0x489B8) == nil && off.tableRead(0x489B8) == nil)
            try check(off.read(0x46044) == 7)
        }
        var pipe = try VPhoneDCPPipe(board.devices["disp0"], revision: revision, state: .canvas(board, .blank),
                                     tunableMode: mode)
        try check(pipe.access(ipa: other + 0x50038, write: nil) == nil)
        try check(pipe.access(ipa: other + 0x46044, write: 7) == 7)
        try check(pipe.access(ipa: other + 0x46094, write: nil) == 0)
        try check(pipe.access(ipa: other + 0x50024, write: nil) == nil)
        try check(pipe.access(ipa: other + 0x50038, write: 1) == nil)
        try check(pipe.access(ipa: other + 0x50038, write: nil) == 0)
        try check(pipe.access(ipa: base + 0x50038, write: nil) == nil)
        for offset: UInt64 in [0x50030, 0x50036, 0xa003c, 0xa01fc, 0xa0202, 0xa4200,
                               0x110120, 0x80030, 0x825b4, 0x835b4, 0x882ac, 0x8a630] {
            try check(pipe.access(ipa: other + offset, write: nil) == nil)
        }
        try check(pipe.access(ipa: other + 0xa0200, write: 0) == 0)
        for offset in stride(from: UInt64(0xa0200), through: 0xa41fc, by: 4) {
            try check(pipe.access(ipa: other + offset, write: UInt32(offset)) == UInt32(offset))
        }
        for offset in stride(from: UInt64(0xa0200), through: 0xa41fc, by: 4) {
            try check(pipe.access(ipa: other + offset, write: nil) == UInt32(offset))
        }
        try check(pipe.log.count == 1 && pipe.tunables?.reads == 4097 && pipe.tunables?.zeroInputs == 1)
        try check(pipe.tunables?.readRuns.count == 2 && pipe.tunables?.readRuns.first?.source == .zero)
        let run = pipe.tunables?.readRuns.last
        try check(run?.start == 0xa0200 && run?.end == 0xa41fc && run?.logIndex == 1)
        try check(run?.firstValue == 0xa0200 && run?.lastValue == 0xa41fc && run?.source == .stored)
        var interleaved = pipe
        try check(interleaved.access(ipa: other + 0x50024, write: 1) == 1)
        try check(interleaved.access(ipa: other + 0x50024, write: nil) == 1)
        try check(interleaved.access(ipa: other + 0x50028, write: 2) == 2)
        try check(interleaved.access(ipa: other + 0x50028, write: nil) == 2)
        try check(interleaved.tunables?.runs.last?.start == 0x50028)
        try check(interleaved.tunables?.readRuns.last?.start == 0x50028)
        try check(interleaved.tunables?.readRuns.last?.accessIndex == 4098 + 4097 + 1 + 3)
        var limit = pipe
        for _ in 0 ..< 126 { try check(limit.access(ipa: other + 0x50038, write: nil) == 0) }
        try check(limit.access(ipa: other + 0x50038, write: nil) == nil)
        try check(limit.pending?.reason == .readbackFull && limit.tunables?.zeroInputs == 127)
        limit = pipe
        for index in 4097 ..< 16384 {
            try check(limit.access(ipa: other + 0xa0200 + UInt64(index % 4096) * 4, write: nil) != nil)
        }
        try check(limit.access(ipa: other + 0xa0200, write: nil) == nil)
        try check(limit.pending?.reason == .readbackFull && limit.tunables?.reads == 16384)
        try check(pipe.access(ipa: other + 0x11000c, write: 0) == 0)
        try check(pipe.access(ipa: other + 0x11000c, write: nil) == 0)
        try check(pipe.access(ipa: other + 0x110010, write: nil) == (mode == .blocks ? 0 : nil))
        try check(pipe.tunables?.readRuns.count == (mode == .blocks ? 4 : 3))
        try check(pipe.access(ipa: other + 0x80000, write: 0) == nil)
        try check(pipe.access(ipa: other + 0x80000, write: nil) == (mode == .blocks ? 0 : nil))
        try check(pipe.access(ipa: other + 0x82484, write: nil) == nil)
        try check(pipe.access(ipa: other + 0x82488, write: nil) == (mode == .blocks ? 0 : nil))
        try check(pipe.access(ipa: other + 0x882a8, write: 1) == 1)
        try check(pipe.access(ipa: other + 0x882a8, write: nil) == nil)
    }
}
