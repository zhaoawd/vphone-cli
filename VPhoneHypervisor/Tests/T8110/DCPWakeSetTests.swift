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
    struct Syslog: Decodable {
        struct Record: Decodable {
            let index: Int
            let message: String
        }
        let records: [Record]
    }
    struct AFK: Decodable {
        struct Fields: Decodable, Equatable { let word4, word36: UInt32 }
        struct RedrawHPD: Decodable {
            let header, word52: UInt32
            let fields: Fields
            let hpd: VPhoneDCPAFK.HPD
        }
        struct Layer: Decodable, Equatable {
            struct Surface: Decodable, Equatable {
                let address: UInt64
                let width, height, stride: Int
                let format: String
            }
            let mappedBytes, rectangleWidth: Int
            let surface: Surface
        }
        struct Completed: Decodable {
            let id: Int
            let layer: Layer
            let fields: Fields
            let beginWord4, layerWord4: UInt32
        }
        struct Wrap: Decodable, Equatable { let sequence, from, to: Int }
        let phase: String
        let sequence, writeCursor, readCursor, series: Int
        let swapID, query, redrawSeries: Int?
        let beginWord4, wakeBeginHeader, layerWord4, layerResult, endResult: UInt32?
        let nextEndHeader: UInt32?
        let endFields: Fields?
        let layer: Layer?
        let previousSwap: Completed?
        let earlierSwaps: [Completed]
        let txWraps, rxWraps: [Wrap]
        let repeatIRQ: Bool
        let powerResult, modeResult, offResult, wakeResult: Int
        let hpd, finalHPD, wakeHPD: VPhoneDCPAFK.HPD
        let redrawHPD: RedrawHPD?
        let redrawTiming: VPhoneDCPAFK.Timing?
        let redrawColor: VPhoneDCPAFK.Color?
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
    struct Performance: Decodable {
        struct Completed: Decodable {
            let swapNotification, returnNotification: UInt64
        }
        let previous: Completed?
        let earlier: [Completed]
        let control, port, notification: UInt64
        let series, selection: Int
        let redrawSwaps: Int?
        let offNotification, wakeNotification, swapNotification, returnNotification: UInt64?
        let swap, returnStep: String?
        let log: [Access]
    }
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
        struct Tables: Decodable {
            struct Run: Decodable {
                let window, start, end: Int
                let firstValue, lastValue: UInt32
                let kind: String
            }
            let mode: String
            let writes, postIndexed, zeroInputs: Int
            let runs: [Run]
        }
        struct Redraw: Decodable {
            struct Plane: Decodable {
                let writes, width, height, stride: Int
                let firstAddress, secondAddress: UInt64
                let second: Bool
            }
            struct Update: Decodable {
                struct IRQ: Decodable {
                    let log: [Word]
                    let mask: UInt32
                    let input: String
                    let pending: Bool
                    let step: String?
                }
                let irq: IRQ
                let plane: Plane?
                let tables: Tables?
            }
            let updates: [Update]
            let limit: Int
            let plane: Plane
            let log: [Word]
            let tables: Tables?
        }
        let swapTables, secondTables: Tables
        let redraw: Redraw?
        let pending: Stop?
        let series: Int
        let wake: Wake
        let modeStep: Int
    }
    let pipe: Pipe
    let performance: Performance
    let wakePerformance: Performance?
    let timerDelivery: Timer
    let displayBank: Bank
    let afk: AFK
    let afkProgress: Progress
    let smc: SMC
    let syslog: Syslog?
    let dsi: DSI
    let wakeDSI: DSI?
    let stop: String
    let pcOffset, pendingForIOP, changedTextPages: Int
    let accessIPA: String?
    let toAP: [VPhoneASCMailbox.Message]
    let sentByAP, receivedByAP, receivedByIOP: [VPhoneASCMailbox.Message]
    let pendingOffWords: [UInt32]?
    let logPaddingChanged: Bool
}

private enum RedrawQuery: String {
    case hpdPending = "redraw-hpd-pending"
    case hpd = "redraw-hpd"
    case timingsPending = "redraw-timings-pending"
    case colorsPending = "redraw-colors-pending"
    case modes = "redraw-modes"

    var commands: Int {
        switch self {
        case .hpdPending, .hpd: 1
        case .timingsPending: 2
        case .colorsPending, .modes: 3
        }
    }
    var pending: Bool { self != .hpd && self != .modes }
}

func testDCPWakeSet(_ requested: String, count total: Int, data: Data) throws {
    guard (2 ... 1024).contains(total) else { throw TestFailure("Invalid DCP series length") }
    let query = RedrawQuery(rawValue: requested)
    if query != nil && total < 3 { throw TestFailure("Missing redraw before HPD") }
    let control = query == nil ? requested : total == 3 ? "frame" : total == 4 ? "next" : "frames"
    let next = ["next-idle", "next-zero", "next-irq", "next-writes", "next-pending", "next"].contains(control)
    let series = control == "frames"
    let frame = series || next || ["plane", "frame-writes", "frame-first", "frame-pending", "frame"].contains(control)
    let redraw = frame || ["begin-pending", "layer-pending", "layer"].contains(control)
    let mode = redraw ? "mode-reply" : control
    let count = series ? 2 : next ? total - 2 : redraw ? total - 1 : total
    let modeSet = ["mode-writes", "mode-first", "mode-pending", "mode-reply"].contains(mode)
    let subsequent = modeSet || ["next-gp13", "next-gp13-zero", "next-gp13-one",
                                 "panel-setup", "panel-command", "panel-bounds", "panel-on"].contains(mode)
    guard subsequent || ["set", "dsi-zero", "gp12", "gp12-zero", "gp12-one"].contains(mode),
          count >= 2, !series || total >= 5 else {
        throw TestFailure("Invalid wake SET_MODE control")
    }
    let report = try JSONDecoder().decode(WakeSetReport.self, from: data)
    let afk = report.afk, smc = report.smc, first = report.dsi
    let tx = report.afkProgress.tx, rx = report.afkProgress.rx
    try check(report.changedTextPages == 0 && !report.logPaddingChanged)
    try check(report.displayBank.logLimit == (mode == "set" ? 128 : 192) + 8 * max(0, total - 8))
    try check(report.displayBank.logFull == nil)
    try check(report.pendingForIOP == 0 && report.pipe.modeStep == 6)
    try check(afk.series == count && report.pipe.series == count)
    if query == nil { try check(afk.redrawHPD == nil) }
    if query != .colorsPending && query != .modes { try check(afk.redrawTiming == nil) }
    if query != .modes { try check(afk.redrawColor == nil) }
    if !frame { try check(report.pipe.redraw == nil && report.wakePerformance == nil) }
    if redraw {
        try testWakeLayer(report, control, total, frame: frame, query: query)
    } else {
        try check(afk.redrawSeries == nil && afk.wakeBeginHeader == nil)
        try check(afk.phase == (mode == "mode-reply" ? "modeReply" : "settingMode"))
        try check(afk.sequence == 3 * count + 12 && afk.swapID == count)
    }
    try check(afk.powerResult == 0 && afk.modeResult == 0 && afk.offResult == 0 && afk.wakeResult == 0)
    try check(tx.reader == tx.writer && tx.writer == afk.writeCursor && rx.reader == afk.readCursor)
    if mode != "mode-pending" && !redraw {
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
        return try testWakePanel(report, wake, mode, control: control)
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

private func testRedrawQuery(_ report: WakeSetReport, _ query: RedrawQuery, _ total: Int) throws {
    let afk = report.afk, rx = report.afkProgress.rx
    let echo = UInt32((13 + 3 * total) & 255) << 8 | 2
    let word52: UInt32 = total == 4 ? 0x10001 : 1
    let connected = VPhoneDCPAFK.HPD(result: 0, connected: true, timingCount: 1, colorCount: 1)
    try check(afk.hpd == connected && afk.wakeHPD == connected)
    try check(afk.finalHPD == .init(result: 0, connected: false, timingCount: 0, colorCount: 0))
    try check(afk.sequence == 12 + 3 * total + query.commands && afk.endResult == 0 && afk.swapID == total + 1)
    if query.pending {
        let message = UInt64(0x85) << 48 | UInt64(rx.reader) << 32 | UInt64(rx.writer) << 16 | UInt64(rx.reader)
        try check(report.toAP == [.init(endpoint: 35, data: message)])
        try check(afk.phase == "querying" && afk.query == 2 + query.commands)
    } else {
        try check(afk.phase == (query == .hpd ? "queried" : "colorReply") && afk.query == nil)
        try check(report.pendingOffWords == nil && report.toAP.isEmpty && rx.reader == rx.writer)
    }
    let header, word4: UInt32
    if query == .hpdPending {
        guard let words = report.pendingOffWords, words.count == 16 else { throw TestFailure("Missing final HPD packet") }
        try check(afk.redrawHPD == nil)
        try check(words[2 ... 5].elementsEqual([0, 0, 24, 0x00C0_2004]))
        try check(words[8...].elementsEqual([1, 0, 0, 3, 20, word52, 1, 1]))
        header = words[0]
        word4 = words[1]
    } else {
        guard let result = afk.redrawHPD else { throw TestFailure("Missing final HPD result") }
        try check(result.hpd == connected)
        try check(result.word52 == word52 && result.fields.word36 == 0)
        header = result.header
        word4 = result.fields.word4
    }
    try check((header == echo && word4 == 0) || (header == (0x6000_0000 | echo) && word4 == 0xF812_FDC7))
    guard query.commands > 1 else { return }
    // Compare the D16AP trailing words separately from the mode parameters.
    let timing = VPhoneDCPAFK.Timing(valid: 1, width: 1080, height: 2340, fpsRaw: 60 << 16,
                                     word4: total == 4 ? 0x41FD_F128 : word4 == 0 ? 0 : 0x38,
                                     word5: total == 4 ? .max : 0)
    let color = VPhoneDCPAFK.Color(valid: 1, colorimetry: 1, eotf: 1, encoding: 2, bpp: 32, word5: 0)
    try check(timing.matchesDisplay(afk.wakeTiming) && color == afk.wakeColor)
    if query.commands == 3 { try check(afk.redrawTiming == timing) }
    if query == .modes {
        try check(afk.redrawColor == color)
        return
    }
    guard let words = report.pendingOffWords, words.count == 20 else { throw TestFailure("Missing final mode packet") }
    let modeEcho = UInt32(afk.sequence & 255) << 8 | 2
    try check(words[0] == (header & 0xFF00_0000 | modeEcho) && words[1] == word4)
    try check(words[2 ... 5].elementsEqual([0, 0, 40, 0x00C0_2004]))
    try check(words[8 ... 13].elementsEqual([1, 0, 0, query == .timingsPending ? 4 : 5, 36, 1]))
    let record = query == .timingsPending ?
        [timing.valid, timing.width, timing.height, timing.fpsRaw, timing.word4, timing.word5] :
        [color.valid, color.colorimetry, color.eotf, color.encoding, color.bpp, color.word5]
    try check(words[14...].elementsEqual(record))
}

private func testWakeLayer(_ report: WakeSetReport, _ mode: String, _ total: Int, frame: Bool, query: RedrawQuery?) throws {
    let afk = report.afk, rx = report.afkProgress.rx
    let begin = mode == "begin-pending", pending = mode.hasSuffix("-pending") || mode == "next-idle" || mode == "next-zero"
    let initial = afk.series, sequence = 3 * initial + 13
    let series = mode == "frames"
    let following = mode == "next-irq" ? 0 : total - initial - 1
    let additional = following > 0
    let consumed = mode == "frame" || mode == "next-irq" || mode == "next" || series
    try check(afk.redrawSeries == total && afk.repeatIRQ == (additional && mode != "next-idle" && mode != "next-zero"))
    if !consumed { try check(afk.endResult == nil && afk.endFields == nil) }
    if mode != "next" && !series { try check(afk.nextEndHeader == nil) }
    let endSequence = sequence + (begin ? 0 : frame ? 2 : 1) + 3 * following
    let expectedSequence = endSequence + (query?.commands ?? 0)
    guard afk.sequence == expectedSequence else {
        throw TestFailure("DCP \(query?.rawValue ?? mode) at \(total) swaps expected AFK sequence \(expectedSequence), " +
                          "observed \(afk.sequence) in \(afk.phase) (\(report.stop), pcOffset \(report.pcOffset))")
    }
    guard let previous = afk.previousSwap, let first = afk.earlierSwaps.first, let prior = afk.earlierSwaps.last else {
        throw TestFailure("Missing pre-wake swap history")
    }
    let history = afk.earlierSwaps + [previous]
    try check(history.count == initial + following)
    let base = first.layer.surface.address
    try check(base.isMultiple(of: 16384) && base <= UInt64.max - 2 * 10190848)
    for (i, record) in history.enumerated() {
        let word: UInt32 = i < 2 || i >= initial ? 0 : 0x100
        try check(record.id == i + (i >= initial ? 2 : 1) && record.layerWord4 == word)
        if i != initial { try check(record.beginWord4 == word) }
        if i == initial + 1 {
            let echo = UInt32((sequence + 5) & 255) << 8 | 2
            try check(record.fields.word36 == 0)
            try check((afk.nextEndHeader == echo && record.fields.word4 == 0) ||
                      (afk.nextEndHeader == (0x6000_0000 | echo) && record.fields.word4 == 0xF812_FDC7))
        } else {
            try check(record.fields == (i == 0 ? .init(word4: 1080, word36: 1080) : .init(word4: word, word36: 0)))
        }
        try check(record.layer.rectangleWidth == 1080 && record.layer.mappedBytes == 10190848)
        try check(record.layer.surface == .init(address: base + UInt64(i % 2 * 10190848),
                                                width: 1080, height: 2340, stride: 4352, format: "bgra8"))
    }
    let words = report.pendingOffWords
    try check((0 ..< 16192).contains(rx.reader) && (0 ..< 16192).contains(rx.writer))
    if let query {
        try testRedrawQuery(report, query, total)
    } else if pending {
        guard let words, words.count == (begin ? 18 : 11) else { throw TestFailure("Missing wake swap reply") }
        try check(words[2] == 0 && words[3] == 0 && words[4] == (begin ? 32 : 4) && words[5] == 0x00C0_2004)
        try check(Array(words[8 ... 10]) == [1, 0, 0])
        let message = UInt64(0x85) << 48 | UInt64(rx.reader) << 32 | UInt64(rx.writer) << 16 | UInt64(rx.reader)
        try check(report.toAP == [.init(endpoint: 35, data: message)])
    } else {
        try check(words == nil && report.toAP.isEmpty && rx.reader == rx.writer)
    }
    let echo = UInt32(sequence & 255) << 8 | 2
    let header = begin ? words?.first : afk.wakeBeginHeader
    let field = begin ? words?[1] : additional ? history[initial].beginWord4 : afk.beginWord4
    try check((header == echo && field == 0) || (header == (0x6000_0000 | echo) && field == 0xF812_FDC7))
    if begin {
        try check(afk.phase == "querying" && afk.query == 15 && afk.wakeBeginHeader == nil && afk.beginWord4 == nil)
        try check(afk.swapID == nil && afk.layer == nil && afk.layerWord4 == nil && afk.layerResult == nil)
        try check(words?.suffix(7) == [15, 284, 1, 1, 1, UInt32(initial + 2), 2])
    } else {
        if query == nil { try check(afk.query == nil) }
        try check(afk.swapID == history.count + 2 && afk.layer == prior.layer && afk.layer != previous.layer)
        let echo = UInt32(endSequence & 255) << 8 | 2
        if series {
            try check(afk.beginWord4 == 0 && afk.endResult == 0 && afk.endFields == .init(word4: 0, word36: 0))
        } else if additional {
            try check(afk.beginWord4 == 0)
            if pending || consumed {
                let header = pending ? words?[0] : afk.nextEndHeader
                let field = pending ? words?[1] : afk.endFields?.word4
                try check((header == echo && field == 0) || (header == (0x6000_0000 | echo) && field == 0xF812_FDC7))
                if consumed { try check(afk.endResult == 0 && afk.endFields?.word36 == 0) }
            }
        } else if pending {
            try check(words?[0] == echo && words?[1] == 0)
        }
        if frame {
            try testWakeFrame(report, mode, total, query: query)
        } else if pending {
            try check(afk.phase == "settingLayer")
            try check(afk.layerWord4 == nil && afk.layerResult == nil)
        } else {
            try check(afk.phase == "layerReply" && afk.layerWord4 == 0 && afk.layerResult == 0)
        }
    }
    try testWakeCursors(report, pending: pending || query?.pending == true, awaitingReply: frame && !pending && !consumed,
                        extra: query?.commands ?? 0)
}

private func testWakePlane(_ plane: WakeSetReport.Pipe.Redraw.Plane, _ log: ArraySlice<WakeSetReport.Pipe.Word>,
                           _ surface: WakeSetReport.AFK.Layer.Surface) throws {
    var replay = VPhoneDCPPlane(second: true)
    for access in log {
        try check(access.write && access.window == 0 && replay.store(UInt64(access.offset), value: access.value))
    }
    try check(replay.complete && log.count == 34 && plane.writes == 34 && plane.second)
    try check(plane.firstAddress == surface.address && plane.secondAddress == surface.address)
    try check(replay.firstAddress == plane.firstAddress && replay.secondAddress == plane.secondAddress)
    try check(plane.width == surface.width && plane.height == surface.height && plane.stride == surface.stride)
    try check(replay.width == UInt32(plane.width) && replay.height == UInt32(plane.height) && replay.stride == UInt32(plane.stride))
}

private func testWakeFrame(_ report: WakeSetReport, _ mode: String, _ total: Int, query: RedrawQuery?) throws {
    let afk = report.afk, pipe = report.pipe, original = report.performance
    let next = total - afk.series >= 2
    let finished = next || mode == "frame" || mode == "frame-pending"
    let returned = finished && mode != "next-writes"
    let consumed = mode == "frame" || mode == "next" || mode == "next-irq" || mode == "frames"
    guard let redraw = pipe.redraw, let perf = report.wakePerformance, let surface = afk.layer?.surface,
          let previous = afk.previousSwap else { throw TestFailure("Missing wake plane or PTD history") }
    let signal: UInt64 = 1 << 61
    try check(original.series == afk.series && original.redrawSwaps == nil)
    try check(original.returnNotification == signal && original.offNotification == signal && original.wakeNotification == signal)
    try check(perf.control == original.control && perf.port == original.port && perf.notification == signal)
    try check(redraw.limit == total - afk.series && perf.series == total && perf.redrawSwaps == redraw.limit)
    let programmed = afk.repeatIRQ ? redraw.limit : 1
    try check(perf.offNotification == nil && perf.wakeNotification == nil && perf.earlier.count == max(0, programmed - 2))
    for pair in perf.earlier {
        try check(pair.swapNotification == signal | 2 && pair.returnNotification == signal)
    }
    try check(perf.swap == "notify" && perf.swapNotification == signal | 2 && perf.selection == (returned ? 1 : 3))
    try check(perf.returnStep == (returned ? "notify" : nil) && perf.returnNotification == (returned ? signal : nil))
    if afk.repeatIRQ {
        try check(perf.previous?.swapNotification == signal | 2 && perf.previous?.returnNotification == signal)
    } else { try check(perf.previous == nil) }
    var log = [WakeSetReport.Access]()
    var targets: [UInt32] = [3]
    for _ in 1 ..< programmed { targets += [1, 3] }
    if returned { targets.append(1) }
    for target in targets {
        log.append(.init(offset: 4, value: 0, write: false))
        for _ in 0 ..< 2 { log.append(.init(offset: 0, value: 4 - target, write: false)) }
        log.append(.init(offset: 0, value: target, write: true))
    }
    try check(perf.log == log)
    if query == nil { try check(afk.phase == (consumed ? "endReply" : "endingSwap")) }
    try check(afk.layerResult == 0 && afk.layerWord4 == 0)
    if consumed && !afk.repeatIRQ { try check(afk.endResult == 0 && afk.endFields == .init(word4: 0, word36: 0)) }
    let surfaces = (afk.earlierSwaps + [previous]).dropFirst(afk.series).map { $0.layer.surface } + [surface]
    try check(redraw.log.count == programmed * 34 && surfaces.count == (mode == "next-irq" ? 1 : redraw.limit))
    try testWakePlane(redraw.plane, redraw.log.prefix(34), surfaces[0])
    try check(redraw.updates.count == (mode == "next-idle" ? 0 : redraw.limit - 1))
    for (i, update) in redraw.updates.enumerated() {
        try testFollowupIRQ(pipe, mode, redraw, update, index: i + 1, surfaces: surfaces)
    }
    if mode == "next-irq" {
        try check(pipe.pending == nil)
    } else if mode == "next-writes" {
        try check(report.stop == "memoryRead" && report.pcOffset == 1594748 && report.accessIPA == "0x23000c258")
        try check(pipe.pending?.window == 0 && pipe.pending?.offset == 0xC258 && pipe.pending?.width == 4 && pipe.pending?.store == nil)
    } else if finished {
        try check(report.stop == "wait" && report.pcOffset == 8996 && report.accessIPA == nil && pipe.pending == nil)
    } else {
        guard let stop = pipe.pending else { throw TestFailure("Missing first unhandled display access") }
        try check(stop.window == 0 && stop.width == 4)
        if mode == "plane" {
            try check(redraw.tables == nil && report.stop == "memoryWrite" && report.pcOffset == 985372)
            try check(report.accessIPA == "0x230057700" && stop.offset == 0x57700 && stop.store == 0)
            return
        }
        let first = mode == "frame-writes"
        try check(report.stop == "memoryRead" && report.pcOffset == (first ? 1615800 : 1594748))
        try check(report.accessIPA == (first ? "0x230088004" : "0x23000c258"))
        try check(stop.offset == (first ? 0x88004 : 0xC258) && stop.store == nil)
    }
    guard let tables = redraw.tables else { throw TestFailure("Missing wake tables") }
    let inputs = finished ? 2 : mode == "frame-writes" ? 0 : 1
    try check(tables.mode == ["wakeWrites", "wakeFirst", "wake"][inputs])
    try check(tables.zeroInputs == inputs && tables.postIndexed == (finished ? 8192 : 4096))
    try check(tables.writes == [41703, 42270, 46385][inputs] && tables.runs.count == [90, 95, 103][inputs])
    try testWakeTableRuns(pipe, tables)
}

private func testFollowupIRQ(_ pipe: WakeSetReport.Pipe, _ mode: String, _ redraw: WakeSetReport.Pipe.Redraw,
                             _ update: WakeSetReport.Pipe.Redraw.Update, index: Int,
                             surfaces: [WakeSetReport.AFK.Layer.Surface]) throws {
    let irq = update.irq, zero = mode == "next-zero"
    try check(irq.input == (zero ? "zero" : "bit10") && !irq.pending && irq.step == (zero ? nil : "reply"))
    try check(irq.mask == 0xC010_0C08)
    var log = [WakeSetReport.Pipe.Word(window: 0, offset: 0x45860, value: zero ? 0 : 1024, write: false)]
    for offset: UInt32 in [0x45870, 0x97F88, 0xFFF88, 0x121F88] {
        log.append(.init(window: 0, offset: offset, value: 0, write: false))
    }
    if !zero {
        log.append(.init(window: 1, offset: 0x45860, value: 1024, write: true))
        log.append(.init(window: 0, offset: 0x46384, value: 0, write: false))
        log.append(.init(window: 0, offset: 0x45004, value: 0, write: false))
    }
    try check(irq.log == log)
    if zero || mode == "next-irq" { return try check(update.plane == nil && update.tables == nil) }
    guard let plane = update.plane, let tables = update.tables else { throw TestFailure("Missing wake plane") }
    try testWakePlane(plane, redraw.log[index * 34 ..< (index + 1) * 34], surfaces[index])
    if index > 1 {
        guard let first = redraw.updates.first?.tables, first.runs.count == 21 else {
            throw TestFailure("Missing second wake tables")
        }
        try check(tables.mode == "repeated" && tables.writes == 25 && tables.postIndexed == 0 && tables.zeroInputs == 1)
        // The update drops the +0x184010 store after the second frame.
        let expected = Array(first.runs.prefix(16)) + first.runs.suffix(4)
        try check(tables.runs.count == 20)
        for (run, original) in zip(tables.runs, expected) {
            try check(run.window == original.window && run.kind == original.kind)
            try check(run.start == original.start && run.end == original.end)
            if run.start == 0x4602C {
                let value = UInt32(0x1000 | ((index + 1) & 15) << 8)
                try check(run.firstValue == value && run.lastValue == value)
            } else {
                try check(run.firstValue == original.firstValue && run.lastValue == original.lastValue)
            }
        }
        return
    }
    let stops = mode == "next-writes"
    try check(tables.mode == (stops ? "wakeSecondWrites" : "wakeSecond"))
    try check(tables.writes == (stops ? 23 : 26) && tables.postIndexed == 0 && tables.zeroInputs == (stops ? 0 : 1))
    let second = pipe.secondTables.runs
    try check(second.count == 30 && tables.runs.count == (stops ? 17 : 21))
    let reference = Array(second.prefix(11)) + Array(second.suffix(10))
    for (value, original) in zip(tables.runs, reference) {
        try check(value.window == original.window && value.start == original.start && value.end == original.end)
        try check(value.kind == original.kind)
    }
    try check(tables.runs[16].start == 0x184010 && tables.runs[16].firstValue == 0x7C7)
    if !stops {
        try check(tables.runs[17].start == 0xC258 && tables.runs[17].kind == "zero" && tables.runs[17].firstValue == 0)
        try check(tables.runs[20].start == 0x4602C && tables.runs[20].lastValue == 0x1200)
    }
}

private func testWakeTableRuns(_ pipe: WakeSetReport.Pipe, _ tables: WakeSetReport.Pipe.Tables) throws {
    // Use the cold and second sequences captured in the same run as
    // references. Check each group independently of the model's spans.
    let cold = pipe.swapTables.runs, second = pipe.secondTables.runs
    try check(cold.count == 83 && second.count == 30 && pipe.swapTables.writes == 46037)
    var expected = Array(cold[0 ... 13])
    expected += cold[15 ... 19]
    expected += cold[21 ... 22]
    expected.append(.init(window: 0, start: 0x672F4, end: 0x672F4, firstValue: 2, lastValue: 2, kind: "write"))
    expected += cold[23 ... 24]
    expected.append(second[11])
    expected += second[13 ... 19]
    expected += cold[25 ... 34]
    expected.append(.init(window: 0, start: 0x115E54, end: 0x1161F8, firstValue: 0, lastValue: 0, kind: "write"))
    expected += cold[36 ... 40]
    expected.append(.init(window: 1, start: 0x488D0, end: 0x488E0, firstValue: 0x665201, lastValue: 0, kind: "write"))
    for start in [0x488EC, 0x488F8, 0x48904, 0x488E4, 0x488F0, 0x488FC, 0x48908, 0x488E8, 0x488F4, 0x48900, 0x4890C] {
        expected.append(.init(window: 1, start: start, end: start, firstValue: 0, lastValue: 0, kind: "write"))
    }
    expected += cold[41 ... 68]
    expected.append(.init(window: 0, start: 0x4615C, end: 0x4615C, firstValue: 0, lastValue: 0, kind: "write"))
    expected += cold[69 ... 82]
    try check(expected.count == 103)
    var postIndexed = 0, writes = 0, reads = 0
    for (i, run) in tables.runs.enumerated() {
        let reference = expected[i]
        try check(run.window == reference.window && run.kind == reference.kind)
        try check(run.start == reference.start && run.end == reference.end)
        try check(run.start >= 0 && run.end >= run.start && run.end < 0x200000)
        try check(run.start.isMultiple(of: 4) && run.end.isMultiple(of: 4))
        let count = 1 + (run.end - run.start) / 4
        if run.kind == "zero" {
            try check(count == 1 && run.firstValue == 0 && run.lastValue == 0)
            reads += 1
        } else {
            try check(run.kind == "write" || run.kind == "postIndex")
            if run.kind == "postIndex" { postIndexed += count }
            writes += count
        }
        if i == 21 || i == 42 || (48 ... 59).contains(i) || (86 ... 88).contains(i) {
            try check(run.firstValue == reference.firstValue && run.lastValue == reference.lastValue)
        }
    }
    try check(tables.runs[86].firstValue == 0x1120210 && tables.runs[87].firstValue == 0xE)
    try check(tables.writes == writes && tables.zeroInputs == reads && tables.postIndexed == postIndexed)
}

private func testWakeCursors(_ report: WakeSetReport, pending: Bool, awaitingReply: Bool, extra: Int) throws {
    let afk = report.afk
    var tx = 640, rx = 704, writer = rx, sequence = 5
    var sent = [WakeSetReport.AFK.Wrap](), received = sent
    var replies = [UInt64]()
    func advance(_ cursor: Int, _ bytes: Int) -> Int {
        cursor + bytes > 16192 ? bytes : (cursor + bytes) % 16192
    }
    func command(_ write: Int, _ read: Int) {
        guard sequence < afk.sequence else { return }
        sequence += 1
        let next = advance(tx, write)
        if next < tx { sent.append(.init(sequence: sequence, from: tx, to: next)) }
        tx = next
        if awaitingReply && sequence == afk.sequence { return }
        writer = advance(rx, read)
        if pending && sequence == afk.sequence { return }
        replies.append(0x85 << 48 | UInt64(rx) << 32 | UInt64(writer) << 16 | UInt64(rx))
        if writer < rx { received.append(.init(sequence: sequence, from: rx, to: writer)) }
        rx = writer
    }
    func swap() {
        command(128, 128)
        command(320, 64)
        command(128, 64)
    }
    for _ in 0 ..< afk.series { swap() }
    for read in [64, 128, 64, 128, 128, 128, 64] { command(128, read) }
    for _ in 0 ..< (afk.redrawSeries ?? afk.series) - afk.series { swap() }
    for _ in 0 ..< extra { command(128, 128) }
    try check(sequence == afk.sequence && tx == afk.writeCursor && rx == afk.readCursor)
    try check(report.afkProgress.rx.writer == writer && afk.txWraps == sent && afk.rxWraps == received)
    if let total = afk.redrawSeries, total > afk.series + 2 || extra > 0 {
        // Each list query after HPD emits one syslog notification before
        // the reply. The AP acknowledges it on the same endpoint.
        let logs = max(0, extra - 1)
        let count = (total == 3 ? 198 : 202) + 3 * total + extra + logs
        try check(report.sentByAP == report.receivedByIOP && report.sentByAP.count == count)
        try check(report.receivedByAP.count == report.sentByAP.count - (pending ? 2 : 1))
        if logs > 0 {
            let requests = Array(report.sentByAP.suffix(2 * logs))
            let responses = Array((report.receivedByAP + report.toAP).suffix(2 * logs))
            guard let records = report.syslog?.records.suffix(logs), records.count == logs else {
                throw TestFailure("Missing mode query syslog records")
            }
            try check(responses.count == 2 * logs)
            for (i, record) in records.enumerated() {
                let slot = (total == 3 ? 32 : 36) + i
                try check(record.index == slot && record.message == (i == 0 ? "getTimingModesRequest" : "getColorModesRequest"))
                let log = VPhoneASCMailbox.Message(endpoint: 2, data: 0x0050_0000_0000_0000 | UInt64(slot))
                try check(requests[2 * i].endpoint == 35 && requests[2 * i + 1] == log)
                try check(responses[2 * i] == log && responses[2 * i + 1].endpoint == 35)
            }
        }
        let sent = report.sentByAP.filter { $0.endpoint == 35 }
        let received = report.receivedByAP.filter { $0.endpoint == 35 }
        try check(sent.count == sequence + 3 && sent.dropFirst(3).allSatisfy { $0.data == 0x00A2_0000_0000_0000 })
        try check(received.count == sequence + (pending ? 5 : 6) && received.dropFirst(11).map { $0.data } == replies)
    }
}

private func testWakePanel(_ report: WakeSetReport, _ wake: WakeSetReport.DSI, _ mode: String, control: String) throws {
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
    let sent = control == "next-pending" || control == "next" || control == "frames"
    try check(panel.offCommand == nil && panel.displayOn == on)
    try check(panel.swapCommand == (sent ? "sent" : control == "next-writes" ? "issued" : nil))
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
    if sent || control == "next-writes" { command(0x205315) }
    if sent {
        expected.append(.init(offset: 0x70, value: 0x1F951, write: true))
        command(0x329)
        expected.append(statusRead)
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
        if control == "next-irq" { try pendingCommand(0x205315) }
        else { try check(wake.pending == nil) }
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
    if pipe.redraw == nil {
        try check(report.stop == "wait" && report.pcOffset == 8996 && report.accessIPA == nil && pipe.pending == nil)
    }
    let echo = UInt32((3 * afk.series + 12) & 255) << 8 | 2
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
