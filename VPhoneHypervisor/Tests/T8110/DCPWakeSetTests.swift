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
        let mode: String
        let displayOn: Bool
        let swapCommand, offCommand: String?
    }
    struct DSI: Decodable {
        let restart: String?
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
        let wakeGP12: Key?
    }
    struct AFK: Decodable {
        let phase: String
        let sequence, swapID, writeCursor, readCursor: Int
        let powerResult, modeResult, offResult, wakeResult: Int
        let hpd, finalHPD, wakeHPD: VPhoneDCPAFK.HPD
        let timing, wakeTiming: VPhoneDCPAFK.Timing
        let color, wakeColor: VPhoneDCPAFK.Color
    }
    struct Progress: Decodable {
        struct Cursor: Decodable { let reader, writer: Int }
        let tx, rx: Cursor
    }
    struct Bank: Decodable { let logLimit: Int, logFull: Bool? }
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
    guard ["set", "dsi-zero", "gp12", "gp12-zero", "gp12-one"].contains(mode), (2 ... 1024).contains(count) else {
        throw TestFailure("Invalid wake SET_MODE control")
    }
    let report = try JSONDecoder().decode(WakeSetReport.self, from: data)
    let afk = report.afk, smc = report.smc, first = report.dsi
    let tx = report.afkProgress.tx, rx = report.afkProgress.rx
    try check(report.changedTextPages == 0 && !report.logPaddingChanged)
    try check(report.displayBank.logLimit == (mode == "set" ? 128 : 192) + 8 * max(0, count - 8))
    try check(report.displayBank.logFull == nil)
    try check(report.pendingForIOP == 0 && report.toAP.isEmpty && report.pendingOffWords == nil)
    try check(afk.phase == "settingMode" && afk.sequence == 3 * count + 12 && afk.swapID == count)
    try check(afk.powerResult == 0 && afk.modeResult == 0 && afk.offResult == 0 && afk.wakeResult == 0)
    try check(tx.reader == tx.writer && tx.writer == afk.writeCursor && rx.reader == rx.writer && rx.reader == afk.readCursor)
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
    if mode == "set" {
        try check(report.stop == "memoryWrite" && report.pcOffset == 762172 && report.accessIPA == "0x23100000c")
        try check(first.pending == .init(offset: 12, width: 4, store: 0) && report.wakeDSI == nil)
        try check(smc.requests.count == 7 && smc.replyReads == 7 && smc.wakeGP12 == nil)
        return
    }
    guard let wake = report.wakeDSI, let key = smc.wakeGP12 else { throw TestFailure("Missing DSI restart or gP12") }
    let clear = mode == "dsi-zero"
    try check(first.pending == nil && !wake.full && wake.panel == nil && wake.restart == (clear ? "zero" : "retained"))
    var expected = Array(first.log[7 ..< 406])
    if !clear {
        for index in [48, 49, 50, 51, 54] {
            let old = expected[index]
            try check(old.offset == 0xB8 && old.value == (index < 51 ? 0 : 0x10000))
            expected[index] = .init(offset: old.offset, value: old.value | 14, write: old.write)
        }
    }
    try check(wake.log == expected)
    try check(smc.requests.count == 8 && smc.requests.last == .init(endpoint: 32, data: 0x6750_3132_0004_0011))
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
