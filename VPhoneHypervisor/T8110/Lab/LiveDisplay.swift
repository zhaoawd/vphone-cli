import Foundation

/// The AP and DCP both map their private RAM at 0x800000000. Use a
/// second process and a socket pair so neither guest can address the
/// other's RAM. The D589 callback waits for the matching plane readback.
final class VPhoneDCPLiveDisplay {
    enum Queries: String {
        case last = "--display-modes"
        case resume = "--display-resume"
        case off = "--display-off"
        case wake = "--display-wake"
        case redraw = "--display-redraw"
        case redrawModes = "--display-redraw-modes"

        var endsWithPowerReport: Bool { self == .off || self == .wake }
        var redraws: Bool { self == .redraw || self == .redrawModes }
        var requiresThirdFrame: Bool { self == .resume || redraws }
        var readsModes: Bool { self == .last || self == .resume || self == .redrawModes }
    }

    struct Report: Encodable {
        let firstFrame: Int
        var checkedBytes = 0
        var replies = [VPhoneDCPLiveLink.Reply]()
        var finalModes: VPhoneDCPLiveLink.Modes?
        var powerOff: VPhoneDCPLiveLink.PowerOff?
        var wake: VPhoneDCPLiveLink.Wake?
    }

    private let process = Process()
    private let link: VPhoneDCPLiveLink
    private let series: VPhoneDCPAFK.Series
    private let timing: VPhoneDCPAFK.Timing
    private let queries: Queries?
    private let stopped = DispatchSemaphore(value: 0)
    private(set) var report: Report

    init(_ directory: URL, firstFrame: Int, series: VPhoneDCPAFK.Series,
         queries: Queries?, timing: VPhoneDCPAFK.Timing) throws {
        guard let executable = Bundle.main.executableURL, firstFrame >= 1,
              queries?.requiresThirdFrame != true || series.rawValue >= 3 else {
            throw VPhoneT8110Error("Missing DCP process or AP frame")
        }
        self.series = series
        self.timing = timing
        self.queries = queries
        report = Report(firstFrame: firstFrame)
        let (local, remote) = try VPhoneDCPLiveLink.pair(series: series)
        link = local
        defer { try? remote.close() }
        process.executableURL = executable
        process.arguments = ["dcp-live-worker", directory.path, String((firstFrame - 1) % 2), String(series.rawValue)]
        if let queries { process.arguments?.append(queries.rawValue) }
        process.standardInput = remote
        process.standardOutput = FileHandle.nullDevice
        process.terminationHandler = { [stopped] _ in stopped.signal() }
        try process.run()
    }

    func stop() {
        try? link.close()
        if process.isRunning {
            process.terminate()
            process.waitUntilExit()
        }
    }

    func present(frame: Int, surface: VPhoneFrameSurface, pixels: Data) throws {
        let index = report.replies.count
        guard frame == report.firstFrame + index, index < series.rawValue else {
            throw VPhoneT8110Error("Unexpected live AP frame")
        }
        let id = index + 1
        let resume = queries == .resume
        try link.sendFrame(id, surface, pixels)
        let reply = try link.receiveReply(id, surface, pixels, after: report.replies.last,
                                          resumeTiming: resume ? timing : nil,
                                          redrawTiming: queries?.redraws == true ? timing : nil)
        if id == series.rawValue {
            let previous: VPhoneDCPLiveLink.Modes.Previous
            if resume {
                guard let pair = (id == 3 ? reply : report.replies[2]).pairModes else {
                    throw VPhoneT8110Error("Missing live mode lists after the second swap")
                }
                previous = .pair(pair)
            } else if queries == .redrawModes {
                previous = .redraw(second: report.replies[1], third: id == 3 ? reply : report.replies[2])
            } else {
                previous = .initial
            }
            let modes = try queries?.readsModes == true ? link.receiveModes(after: reply, timing: timing, matching: previous) : nil
            let powerOff = try queries?.endsWithPowerReport == true ? link.receivePowerOff(after: reply) : nil
            var wake: VPhoneDCPLiveLink.Wake?
            if queries == .wake, let powerOff {
                wake = try link.receiveWake(after: reply, off: powerOff, timing: timing)
            }
            // Accept the last callback only after the firmware run has
            // also verified the final WFI, ring positions and code pages.
            guard stopped.wait(timeout: .now() + .seconds(5)) == .success,
                  process.terminationReason == .exit, process.terminationStatus == 0 else {
                throw VPhoneT8110Error("DCP process did not complete the live series")
            }
            report.finalModes = modes
            report.powerOff = powerOff
            report.wake = wake
        }
        report.replies.append(reply)
        report.checkedBytes += pixels.count
    }

    static func serve(_ directory: URL, first: Int, series: VPhoneDCPAFK.Series, queries: Queries?) throws {
        let link = try VPhoneDCPLiveLink(.standardInput, series: series)
        guard first == 0 || first == 1, queries?.requiresThirdFrame != true || series.rawValue >= 3 else {
            throw VPhoneT8110Error("Invalid first display buffer or display series")
        }
        let board = try VPhoneD16Board(directory: directory)
        let timing = try T8110Lab.bootTiming(directory, board)
        let trace = try VPhoneFrameTrace.diagnostic(board, timing: timing)
        let memory = try VPhoneFrameMemory(trace, board: board, reserveDisplayIPC: true, doubleBuffered: true)
        try memory.configureDisplay()
        let uat = VPhoneDMA(memory.ram, .uat(contexts: trace.contexts, context: trace.context))
        let frames = try VPhoneDCPBootFrame.bind(memory, buffers: [first, 1 - first].map { index in
            let target = memory.buffers[index].target
            return (index, try uat.mapping(at: target.address, count: target.byteCount()).ranges)
        })
        let cycle = try VPhoneDCPBootCycle(memory, frames: frames, first: first, series: series)
        var pending: VPhoneDCPBootFrame?
        var complete = 0
        let supply: VPhoneASCEntry.Redraw = { index, previous in
            guard pending == nil, index == complete else { throw VPhoneT8110Error("Overlapping live DCP layers") }
            let slot = index % 2
            let frame = try cycle.submit(index, buffer: (first + index) % 2, pages: frames[slot].pages, previous: previous) {
                try link.receiveFrame(index + 1, frames[slot].layer.surface)
            }
            pending = frame
            return frame
        }
        let reply: VPhoneASCEntry.SwapObserver = { afk, plane, redraw in
            let id = complete + 1
            let afterWake = queries?.redraws == true && id >= 3
            guard let frame = pending, afk.timing == timing, afk.powerResult == 0, afk.modeResult == 0,
                  afk.tx?.capacity == VPhoneDCPLiveLink.ringCapacity, afk.rx?.capacity == VPhoneDCPLiveLink.ringCapacity,
                  afk.layer == frame.layer, afk.layerResult == 0, let status = afk.endResult, status == 0,
                  let swapID = afk.swapID, swapID == id + (afterWake ? 1 : 0), afk.priorCount == complete,
                  afk.redrawIndex == (afterWake ? id - 3 : nil), (redraw != nil) == (afterWake && id == 3),
                  let address = plane.firstAddress, let second = plane.secondAddress, let rx = afk.readCursor else {
                throw VPhoneT8110Error("Unexpected live SWAP_END reply")
            }
            let pixels = try frame.read(plane)
            var pair: VPhoneDCPLiveLink.Modes?
            if queries == .resume, id == 3 {
                guard let record = afk.pairModes, record.hpd == afk.hpd, record.timing == timing,
                      record.color == afk.color else { throw VPhoneT8110Error("Missing second-swap mode records") }
                pair = .init(sequence: Int(record.sequence), txCursor: record.txCursor, rxCursor: record.rxCursor,
                             txWraps: afk.txWraps.filter { $0.sequence <= record.sequence }.count,
                             rxWraps: afk.rxWraps.filter { $0.sequence <= record.sequence }.count,
                             hpd: record.hpd, timing: record.timing, color: record.color)
            }
            try link.sendReply(.init(id: id, sequence: Int(afk.sequence), writes: plane.writes,
                                     first: address, second: second, endResult: status,
                                     txWraps: afk.txWraps.count, rxWraps: afk.rxWraps.count,
                                     txCursor: afk.writeCursor, rxCursor: rx, pairModes: pair,
                                     swapID: afterWake ? swapID : nil, redraw: redraw), pixels)
            complete += 1
            pending = nil
        }
        let mode: VPhoneASCEntry.Mode = switch queries {
        case .last: .displayModes
        case .resume: .displayResume
        case .off: .displayOffHPD
        case .wake: .displayOffOnModes
        case .redraw: series.rawValue == 3 ? .displayOffOnFrame : series.rawValue == 4 ? .displayOffOnNext : .displayOffOnFrames
        case .redrawModes: .displayOffOnRedrawModes
        case nil: series == .cycle ? .displayCycle : .displayStream
        }
        let observation = try VPhoneASCEntry.run(VPhoneASCPreload.loadDCP(directory), mode: mode,
                                                  board: board, directory: directory, bootFrames: frames, redraw: supply,
                                                  didSwap: reply, stream: mode.isStream ? series : nil)
        observation.reportFrameTiming()
        let result = try T8110Lab.bootPlanes(observation, frames, displayIRQ: true, cycle: cycle, queries: queries)
        guard pending == nil, complete == series.rawValue else {
            throw VPhoneT8110Error("Incomplete synchronous DCP replies")
        }
        if queries?.endsWithPowerReport == true {
            let afk = result.afk
            guard observation.dsi?.panel?.offCommand == .portZero,
                  observation.smc?.sleepGP12?.notification == 0x80,
                  observation.performance?.offNotification == 1 << 61 else {
                throw VPhoneT8110Error("Missing DCP display shutdown after live swaps")
            }
            if queries == .wake {
                guard let off = observation.beforeWake, off.hpd == afk.finalHPD, off.offResult == afk.offResult,
                      off.sleepTicks == observation.timerDelivery?.sleepTicks,
                      observation.performance?.wakeNotification == 1 << 61,
                      observation.pipe?.wake?.afterTiming != nil, let key = observation.smc?.wakeGP13,
                      key.consumed, key.status == 0, key.notification == 0x80 else {
                    throw VPhoneT8110Error("Missing DCP wake status or mode lists after live swaps")
                }
                let wake = try VPhoneDCPLiveLink.Wake.capture(afk)
                try link.sendPowerOff(off)
                try link.sendWake(wake)
            } else {
                try link.sendPowerOff(.capture(afk, sleepTicks: observation.timerDelivery?.sleepTicks))
            }
        } else if queries?.readsModes == true {
            let afk = result.afk
            let afterWake = queries == .redrawModes
            let raw = afk.redrawHPD
            guard let hpd = afterWake ? raw?.hpd : afk.finalHPD, hpd == afk.hpd,
                  let finalTiming = afterWake ? afk.redrawTiming : afk.finalTiming,
                  let color = afterWake ? afk.redrawColor : afk.finalColor, let rx = afk.readCursor else {
                throw VPhoneT8110Error("Missing DCP mode lists after live swaps")
            }
            if afterWake {
                guard afk.wakeHPD == hpd, finalTiming.matchesDisplay(afk.wakeTiming), color.matchesDisplay(afk.wakeColor) else {
                    throw VPhoneT8110Error("DCP display parameters changed after redraw")
                }
            } else if finalTiming != afk.timing || color != afk.color || raw != nil {
                throw VPhoneT8110Error("DCP mode lists changed during live swaps")
            }
            try link.sendModes(.init(sequence: Int(afk.sequence), txCursor: afk.writeCursor, rxCursor: rx,
                                     txWraps: afk.txWraps.count, rxWraps: afk.rxWraps.count,
                                     hpd: hpd, timing: finalTiming, color: color, redrawHeader: raw.map {
                                         .init(header: $0.header, word4: $0.fields.word4, word36: $0.fields.word36, word52: $0.word52)
                                     }))
        }
    }
}
