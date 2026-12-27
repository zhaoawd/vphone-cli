import Foundation

// Check every DSI access against the first initialization in the same
// run. An opaque trailing word in the mode list can vary with the series.
private struct WakeSetReport: Decodable {
    struct Access: Decodable, Equatable {
        let offset, value: UInt32
        let write: Bool
    }
    struct Pending: Decodable, Equatable {
        let offset, width, store: UInt32
    }
    struct Panel: Decodable {
        struct Read: Decodable { let bytes: Int }
        let reads: [Read]
        let mode: String
        let displayOn: Bool
        let columns, rows: Int?
        let swapCommand, offCommand: String?
    }
    struct DSI: Decodable {
        let restart, wakePanel: String?
        let full: Bool
        let log: [Access]
        let pending: Pending?
        let panel: Panel?
    }
    struct Key: Decodable {
        let value: UInt32
        let status, notification: Int?
        let consumed: Bool
    }
    struct SMC: Decodable {
        let requests: [VPhoneASCMailbox.Message]
        let replyReads: Int
        let gp12, sleepGP12, wakeGP13: Key
        let wakeGP12, wakeNextGP13: Key?
    }
    struct AFK: Decodable {
        struct Fields: Decodable { let word4, word36: UInt32 }
        let phase: String
        let sequence, swapID, writeCursor, readCursor: Int
        let powerResult, modeResult, offResult, wakeResult: Int
        let hpd, finalHPD, wakeHPD: VPhoneDCPAFK.HPD
        let timing, wakeTiming: VPhoneDCPAFK.Timing
        let color, wakeColor: VPhoneDCPAFK.Color
        let wakeModeHeader, wakeModeResult: UInt32?
        let wakeModeFields: Fields?
    }
    struct Progress: Decodable {
        struct Cursor: Decodable { let reader, writer: Int }
        let tx, rx: Cursor
    }
    struct Bank: Decodable { let logLimit: Int, logFull: Bool? }
    struct Timer: Decodable {
        let budget, claims, disables: Int
        let offStart, wakeStart, wakePanelStart: Int?
    }
    struct Pipe: Decodable {
        struct Word: Decodable, Equatable {
            let window: Int
            let offset, value: UInt32
            let write: Bool
        }
        struct Wake: Decodable {
            let mode: String?
            let modeAccesses: [Word]?
        }
        struct Stop: Decodable { let window, offset, width: Int, store: UInt32? }
        let pending: Stop?
        let wake: Wake
        let modeStep: Int
    }
    let pipe: Pipe
    let timerDelivery: Timer
    let displayBank: Bank
    let afk: AFK
    let afkProgress: Progress
    let smc: SMC
    let dsi: DSI
    let wakeDSI: DSI?
    let stop: String
    let pcOffset, pendingForIOP, changedTextPages: Int
    let accessIPA: String?
    let toAP: [VPhoneASCMailbox.Message]
    let pendingOffWords: [UInt32]?
    let logPaddingChanged: Bool
}

func testDCPWakeSet(_ mode: String, count: Int, data: Data) throws {
    let modeSet = ["mode-writes", "mode-first", "mode-pending", "mode-reply"].contains(mode)
    let subsequent = modeSet || ["next-gp13", "next-gp13-zero", "next-gp13-one",
                                 "panel-setup", "panel-command", "panel-bounds", "panel-on"].contains(mode)
    guard subsequent || ["set", "dsi-zero", "gp12", "gp12-zero", "gp12-one"].contains(mode),
          (2 ... 1024).contains(count) else {
        throw TestFailure("Invalid wake SET_MODE control")
    }
    let report = try JSONDecoder().decode(WakeSetReport.self, from: data)
    let afk = report.afk, smc = report.smc, first = report.dsi
    let tx = report.afkProgress.tx, rx = report.afkProgress.rx
    try check(report.changedTextPages == 0 && !report.logPaddingChanged)
    try check(report.displayBank.logLimit == (mode == "set" ? 128 : 192) + 8 * max(0, count - 8))
    try check(report.displayBank.logFull == nil)
    try check(report.pendingForIOP == 0 && report.pipe.modeStep == 6)
    try check(afk.phase == (mode == "mode-reply" ? "modeReply" : "settingMode"))
    try check(afk.sequence == 3 * count + 12 && afk.swapID == count)
    try check(afk.powerResult == 0 && afk.modeResult == 0 && afk.offResult == 0 && afk.wakeResult == 0)
    try check(tx.reader == tx.writer && tx.writer == afk.writeCursor && rx.reader == afk.readCursor)
    if mode != "mode-pending" {
        try check(report.toAP.isEmpty && report.pendingOffWords == nil && rx.reader == rx.writer)
    }
    if mode != "mode-reply" {
        try check(afk.wakeModeHeader == nil && afk.wakeModeResult == nil && afk.wakeModeFields == nil)
    }
    if !modeSet { try check(report.pipe.wake.mode == nil && report.pipe.wake.modeAccesses == nil) }
    try check(afk.hpd.connected && !afk.finalHPD.connected && afk.wakeHPD == afk.hpd)
    try check(afk.wakeTiming.matchesDisplay(afk.timing) && afk.wakeColor.matchesDisplay(afk.color))
    try check(afk.timing.word4 == 0 && afk.wakeTiming.word4 == ([5, 6].contains(count) ? 0x38 : 0x531698))
    try check(afk.color.word5 == .max && afk.wakeColor.word5 == 0)
    try check(first.log.count == 531 && !first.full && first.restart == nil && first.panel?.mode == "zeros")
    try check(first.panel?.displayOn == true && first.panel?.swapCommand == "sent" && first.panel?.offCommand == "portZero")
    try check(smc.gp12.value == 0x0300_0002 && smc.sleepGP12.value == 0x0300_0001 && smc.wakeGP13.value == 0x0080_0000)
    for key in [smc.gp12, smc.sleepGP12, smc.wakeGP13] {
        try check(key.status == 0 && key.consumed && key.notification == 0x80)
    }
    if !subsequent {
        try check(report.timerDelivery.wakeStart == nil && report.timerDelivery.wakePanelStart == nil)
        try check(report.timerDelivery.budget == 16 && smc.wakeNextGP13 == nil)
    }
    if mode == "set" {
        try check(report.stop == "memoryWrite" && report.pcOffset == 762172 && report.accessIPA == "0x23100000c")
        try check(first.pending == .init(offset: 12, width: 4, store: 0) && report.wakeDSI == nil)
        try check(smc.requests.count == 7 && smc.replyReads == 7 && smc.wakeGP12 == nil)
        return
    }
    guard let wake = report.wakeDSI, let key = smc.wakeGP12 else { throw TestFailure("Missing DSI restart or gP12") }
    let clear = mode == "dsi-zero"
    try check(first.pending == nil && !wake.full && wake.restart == (clear ? "zero" : "retained"))
    var expected = Array(first.log[7 ..< 406])
    if !clear {
        for index in [48, 49, 50, 51, 54] {
            let old = expected[index]
            try check(old.offset == 0xB8 && old.value == (index < 51 ? 0 : 0x10000))
            expected[index] = .init(offset: old.offset, value: old.value | 14, write: old.write)
        }
    }
    try check(smc.requests.count == (subsequent ? 9 : 8))
    try check(smc.requests[7] == .init(endpoint: 32, data: 0x6750_3132_0004_0011))
    if subsequent {
        try check(wake.log.prefix(399).elementsEqual(expected))
        try check(key.value == 0x0300_0002 && key.status == 0 && key.consumed && key.notification == 0x80)
        return try testWakePanel(report, wake, mode)
    }
    try check(wake.log == expected && wake.panel == nil && wake.wakePanel == nil)
    let status: Int? = mode == "gp12-zero" ? 0 : mode == "gp12-one" ? 1 : nil
    try check(key.value == 0x0300_0002 && key.status == status && key.consumed == (status != nil))
    try check(key.notification == (status == nil ? nil : 0x80) && smc.replyReads == (status == nil ? 7 : 8))
    if status == 1 {
        try check(report.stop == "memoryWrite" && report.pcOffset == 755504 && report.accessIPA == "0x23100006c")
        try check(wake.pending == .init(offset: 0x6C, width: 4, store: 0x2805))
    } else {
        try check(report.stop == "wait" && report.pcOffset == 8996 && report.accessIPA == nil && wake.pending == nil)
    }
}

private func testWakePanel(_ report: WakeSetReport, _ wake: WakeSetReport.DSI, _ mode: String) throws {
    let smc = report.smc, timer = report.timerDelivery
    guard let key = smc.wakeNextGP13, let start = timer.wakeStart, let off = timer.offStart else {
        throw TestFailure("Missing wake timer or ninth SMC key")
    }
    let status: Int? = mode == "next-gp13" ? nil : mode == "next-gp13-one" ? 1 : 0
    try check(smc.requests[8] == .init(endpoint: 32, data: 0x6750_3133_0004_0011))
    try check(smc.replyReads == (status == nil ? 8 : 9) && key.value == 0x0080_0001 && key.status == status)
    try check(key.consumed == (status != nil) && key.notification == (status == nil ? nil : 0x80))
    try check(off < start && start < timer.claims && timer.claims == timer.disables && timer.claims <= timer.budget)
    let on = mode == "panel-on" || mode.hasPrefix("mode-")
    if on {
        guard let panelStart = timer.wakePanelStart else { throw TestFailure("Missing panel timer start") }
        try check(panelStart > start && panelStart <= 16 && timer.budget == 24)
    } else {
        try check(timer.wakePanelStart == nil && timer.budget == 16)
    }
    func pendingCommand(_ value: UInt32) throws {
        try check(report.stop == "memoryWrite" && report.pcOffset == 755504 && report.accessIPA == "0x23100006c")
        try check(wake.pending == .init(offset: 0x6C, width: 4, store: value))
    }
    func idle() throws {
        try check(report.stop == "wait" && report.pcOffset == 8996 && report.accessIPA == nil && wake.pending == nil)
    }
    if mode.hasPrefix("next-") {
        try check(wake.log.count == 399 && wake.panel == nil && wake.wakePanel == nil)
        if status == nil { return try idle() }
        return try pendingCommand(status == 0 ? 0x4905 : 0x2805)
    }
    guard let panel = wake.panel else { throw TestFailure("Missing new panel") }
    try check(wake.wakePanel == (on ? "on" : String(mode.dropFirst(6))) && panel.mode == "zeros" && panel.reads.isEmpty)
    try check(panel.offCommand == nil && panel.swapCommand == nil && panel.displayOn == on)
    let sized = on || mode == "panel-bounds"
    try check(panel.columns == (sized ? 1080 : nil) && panel.rows == (sized ? 2340 : nil))
    var expected = Array(report.dsi.log[406 ..< 418])
    let statusRead = WakeSetReport.Access(offset: 0x74, value: 5, write: false)
    func command(_ value: UInt32) {
        expected.append(.init(offset: 0x6C, value: value, write: true))
        expected.append(statusRead)
    }
    if mode != "panel-setup" { command(0x14B815) }
    if sized {
        command(0x205315)
        for (high, low): (UInt32, UInt32) in [(0x0400_002A, 0x37), (0x0900_002B, 0x23)] {
            expected.append(.init(offset: 0x70, value: high, write: true))
            expected.append(.init(offset: 0x70, value: low, write: true))
            command(0x529)
            expected.append(statusRead)
        }
    }
    if on {
        command(0x2905)
        expected.append(.init(offset: 0x34, value: 1, write: true))
        expected.append(.init(offset: 0x68, value: 0x010F_7F00, write: false))
        expected.append(.init(offset: 0x68, value: 0x0107_7F00, write: true))
    }
    try check(wake.log.dropFirst(399).elementsEqual(expected))
    switch mode {
    case "panel-setup": try pendingCommand(0x14B815)
    case "panel-command": try pendingCommand(0x205315)
    case "panel-bounds":
        // A different number of events can precede the second gP12.
        // Never consume 0x2905 in the 16-event control.
        if wake.pending != nil {
            try pendingCommand(0x2905)
        } else {
            try check(timer.claims == 16)
            try idle()
        }
    case "panel-on":
        let stop = report.pipe.pending
        try check(report.stop == "memoryWrite" && report.accessIPA == "0x230848024" && report.pcOffset == 1753316)
        try check(wake.pending == nil && stop?.window == 1 && stop?.offset == 0x48024 && stop?.width == 4 && stop?.store == 0x2000_C000)
    default:
        try check(wake.pending == nil)
        try testWakeModeReply(report, mode)
    }
}

private func testWakeModeReply(_ report: WakeSetReport, _ mode: String) throws {
    let pipe = report.pipe, afk = report.afk, rx = report.afkProgress.rx
    let expected: [WakeSetReport.Pipe.Word] = [
        .init(window: 1, offset: 0x48024, value: 0x2000_C000, write: true),
        .init(window: 1, offset: 0x4892C, value: 0x40, write: true),
        .init(window: 1, offset: 0x4892C, value: 0x51, write: true),
        .init(window: 1, offset: 0x48024, value: 0x2000_8000, write: true),
        .init(window: 0, offset: 0x489B8, value: 0, write: false),
        .init(window: 0, offset: 0x4803C, value: 0, write: false),
    ]
    let count = mode == "mode-writes" ? 4 : mode == "mode-first" ? 5 : 6
    try check(pipe.wake.modeAccesses == Array(expected.prefix(count)))
    try check(pipe.wake.mode == (count == 4 ? "writes" : count == 5 ? "firstZero" : "bothZero"))
    if count < 6 {
        try check(report.stop == "memoryRead" && report.pcOffset == (count == 4 ? 1751204 : 1751380))
        try check(report.accessIPA == (count == 4 ? "0x2300489b8" : "0x23004803c"))
        try check(pipe.pending?.window == 0 && pipe.pending?.offset == Int(expected[count].offset))
        try check(pipe.pending?.width == 4 && pipe.pending?.store == nil)
        return
    }
    try check(report.stop == "wait" && report.pcOffset == 8996 && report.accessIPA == nil && pipe.pending == nil)
    let echo = UInt32(afk.sequence & 255) << 8 | 2
    func checkFields(_ header: UInt32?, _ word4: UInt32?, _ word36: UInt32?) throws {
        try check((header == echo && word4 == 0) || (header == (0x6000_0000 | echo) && word4 == 0xF812_FDC7))
        try check(word36 == 0)
    }
    if mode == "mode-pending" {
        guard let words = report.pendingOffWords, words.count == 11 else { throw TestFailure("Missing mode status") }
        try checkFields(words[0], words[1], words[9])
        try check(Array(words[2 ... 5]) == [0, 0, 4, 0x00C0_2004] && words[8] == 1 && words[10] == 0)
        try check(rx.writer == (rx.reader + 64) % 16192)
        let doorbell = UInt64(0x85) << 48 | UInt64(rx.reader) << 32 | UInt64(rx.writer) << 16 | UInt64(rx.reader)
        try check(report.toAP == [.init(endpoint: 35, data: doorbell)])
    } else {
        try checkFields(afk.wakeModeHeader, afk.wakeModeFields?.word4, afk.wakeModeFields?.word36)
        try check(afk.wakeModeResult == 0)
    }
}
