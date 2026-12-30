import Foundation

/// A data abort on a pre-indexed load or store may omit the instruction
/// syndrome. Admit only the 64-bit immediate forms with distinct general
/// registers. The guest's reported virtual address must match writeback.
struct VPhoneARM64PreIndex {
    let base, data, width: UInt32
    let store: Bool
    let displacement: Int

    init?(word: UInt32, syndrome: UInt64, allow32Bit: Bool = false) {
        // Data abort from EL1, no valid instruction syndrome, stage-2
        // translation fault. No sign extension, atomics or pair transfers.
        let top = word >> 24
        guard syndrome & ~UInt64(0x40) == 0x9200_0006,
              top == 0xF8 || (allow32Bit && top == 0xB8),
              word & (1 << 23 | 1 << 21) == 0, (word >> 10) & 3 == 3 else { return nil }
        width = top == 0xF8 ? 8 : 4
        base = (word >> 5) & 31
        data = word & 31
        store = word & (1 << 22) == 0
        guard base != data, base != 31, (store || data != 31), store == (syndrome & 64 != 0) else { return nil }
        displacement = Int(Int32(bitPattern: word << 11) >> 23)
    }

    func matches(base: UInt64, far: UInt64) -> Bool {
        let (address, overflow) = displacement < 0 ? base.subtractingReportingOverflow(UInt64(-displacement)) :
            base.addingReportingOverflow(UInt64(displacement))
        return !overflow && address == far && far.isMultiple(of: UInt64(width))
    }
}

/// Write trace for 32-bit ports on disp0 window 4. The firmware
/// maintains its own bitmaps. No readback or interrupt is inferred.
struct VPhoneDCPDisplayBank: Encodable {
    let window: VPhoneD16Device.Window
    let timing: Bool
    let dsiPorts: Bool
    let logLimit: Int
    private(set) var log = [VPhoneASCIOP.Access]()
    private(set) var pending: VPhoneASCIOP.Pending?
    private(set) var logFull: Bool?

    init(_ device: VPhoneD16Device?, timing: Bool = false, dsiPorts: Bool = false, extended: Bool = false,
         series: VPhoneDCPAFK.Series = .cycle, restartDSI: Bool = false) throws {
        guard let device, device.compatible == "disp0,t8110",
              let window = device.windows.first(where: { $0.index == 4 }),
              window.base.isMultiple(of: 0x4000), window.size >= 0x78,
              window.base <= UInt64.max - window.size else {
            throw VPhoneT8110Error("Missing disp0 window 4")
        }
        self.window = window
        self.timing = timing
        self.dsiPorts = dsiPorts
        // A second DSI initialization can fill the extended trace before
        // the gP12 wait. Keep the original limits for all other inputs.
        logLimit = extended ? (restartDSI ? 192 : 128) + 8 * series.additionalSwaps : 64
    }

    mutating func access(ipa: UInt64, write: UInt32?) -> UInt32? {
        pending = nil
        logFull = nil
        guard ipa >= window.base, ipa - window.base <= window.size - 4, ipa.isMultiple(of: 4) else { return nil }
        let offset = ipa - window.base
        let mask: UInt32? = switch offset {
        case 0x74: 1
        case 0x34: 0x30
        case 0x2C where timing && (write == 0x40 || write == 0x1C0): write
        case 0x2C where dsiPorts && write == 0x1C8: 0x1C8
        default: nil
        }
        guard let write, let mask, write & ~mask == 0 else {
            pending = .init(offset: offset, width: 4, store: write.map(UInt64.init))
            return nil
        }
        guard log.count < logLimit else {
            logFull = true
            pending = .init(offset: offset, width: 4, store: UInt64(write))
            return nil
        }
        log.append(.init(offset: offset, write: true, value: write))
        return write
    }
}

extension VPhoneD16Board {
    func checkDisplayProbePage(_ candidate: UInt64) throws {
        guard candidate.isMultiple(of: 0x4000), candidate <= UInt64.max - 0x4000
        else { throw VPhoneT8110Error("Invalid display probe page") }
        for device in devices.values {
            for range in device.windows where range.base < candidate + 0x4000 {
                guard range.base <= candidate, range.size <= candidate - range.base else {
                    throw VPhoneT8110Error("Display probe overlaps a device window")
                }
            }
        }
    }
}

/// ADSHandler reads a version word one page below disp0 window 3.
/// This experimental address is outside the AP tree's disp0 windows.
struct VPhoneDCPADS: Encodable {
    enum Version: UInt32, Encodable { case zero = 0, expected = 0x10000 }
    let address: UInt64
    let version: Version
    private(set) var reads = 0

    init(_ board: VPhoneD16Board, version: Version) throws {
        guard let device = board.devices["disp0"], device.compatible == "disp0,t8110",
              let anchor = device.windows.first(where: { $0.index == 3 }),
              anchor.size == 0x4000, anchor.base >= anchor.size, anchor.base.isMultiple(of: anchor.size)
        else { throw VPhoneT8110Error("Missing ADS address reference") }
        let candidate = anchor.base - anchor.size
        try board.checkDisplayProbePage(candidate)
        address = candidate
        self.version = version
    }

    mutating func access(ipa: UInt64, write: UInt32?) -> UInt32? {
        guard ipa == address, write == nil, reads < 2 else { return nil }
        reads += 1
        return version.rawValue
    }
}

/// Window 1 target 1 stores and the subsequent readback. Large tables
/// have independent bounds so they cannot displace ordinary pipe events.
struct VPhoneDCPTunables: Encodable {
    enum Mode: String, Encodable { case trace, lastWrite, zero, snapshot, tables, blocks }
    private enum CodingKeys: CodingKey { case mode, window, writes, runs, reads, readRuns, zeroInputs }
    let mode: Mode
    private var stored = [UInt64: UInt32]()
    var offModeWord: UInt32? { stored[0x489B8] }

    init(mode: Mode) { self.mode = mode }

    // The D16AP routine copies 57 words and then reads the size pair.
    // Only +0x46094 has no preceding write. Its zero input is a separate
    // experiment, independent of the +0x46044 readback controls.
    private static func snapshotField(_ offset: UInt64) -> Bool {
        switch offset {
        case 0x46040 ... 0x46044, 0x46088, 0x460E0 ... 0x460E4, 0x46124, 0x4615C, 0x461C4 ... 0x461CC,
             0x461D4, 0x461DC ... 0x461F0, 0x46258 ... 0x46260, 0x462AC ... 0x462F8, 0x46318 ... 0x4631C,
             0x46338 ... 0x46350, 0x46358, 0x46360 ... 0x4636C, 0x46378 ... 0x46380: true
        default: false
        }
    }

    func read(_ offset: UInt64) -> UInt32? {
        guard mode != .trace, let first = stored[0x46044] else { return nil }
        if offset == 0x46044 { return mode == .zero ? 0 : first }
        guard mode == .snapshot || mode == .tables || mode == .blocks else { return nil }
        guard Self.snapshotField(offset) || offset == 0x46094 else { return nil }
        return offset == 0x46094 ? 0 : stored[offset]
    }

    enum Source: String, Encodable { case stored, zero }

    // Only gaps in the observed copies have explicit zero inputs. Missing
    // writes within a stored range must still stop the probe.
    private func source(_ offset: UInt64) -> Source? {
        guard mode == .tables || mode == .blocks else { return nil }
        switch offset {
        case 0x50024 ... 0x5002C, 0x58024 ... 0x5802C, 0x10004C, 0xA0004 ... 0xA0038,
             0xA0200 ... 0xA41FC, 0x110004 ... 0x11000C: return .stored
        case 0x50038, 0x58038, 0x64004, 0x100004: return .zero
        default: break
        }
        guard mode == .blocks else { return nil }
        return switch offset {
        case 0x80004 ... 0x80014, 0x82000 ... 0x82484, 0x825B0, 0x83000 ... 0x83484, 0x835B0,
             0x4802C, 0x88008, 0x88018 ... 0x88294, 0x8A000 ... 0x8A62C,
             0x90618, 0x90634, 0x90E24, 0x9000C, 0x90640, 0xAC008, 0xAC014,
             0xF4004 ... 0xF4038, 0xF4200 ... 0xF81FC: .stored
        case 0x110010 ... 0x11011C, 0x80000, 0x80018 ... 0x8002C, 0x82488 ... 0x825AC,
             0x83488 ... 0x835AC, 0x81000 ... 0x81080, 0x48024, 0x4892C, 0x50004, 0x94004,
             0x88004, 0x8800C ... 0x88014, 0x88298 ... 0x882A4, 0x90004 ... 0x90008, 0x90104: .zero
        default: nil
        }
    }

    func tableRead(_ offset: UInt64) -> (UInt32, Source)? {
        guard stored[0x46044] != nil, let source = source(offset) else { return nil }
        switch source {
        case .stored: return stored[offset].map { ($0, source) }
        case .zero: return (0, source)
        }
    }

    struct Run: Encodable {
        let logIndex: Int
        let accessIndex: Int
        let source: Source?
        let start: UInt64
        let firstValue: UInt32
        var end: UInt64
        var lastValue: UInt32
    }
    let window = 1
    private(set) var writes = 0
    private(set) var runs = [Run]()
    private(set) var reads = 0
    private(set) var readRuns = [Run]()
    private(set) var zeroInputs = 0

    // Aligned offsets observed on D16AP with target 1. Preserve the holes
    // between adjacent tables. These stores have no modeled side effects.
    static func contains(_ offset: UInt64) -> Bool {
        switch offset {
        case 0x40000, 0x40010 ... 0x40020, 0x400D0, 0x45010, 0x45878 ... 0x45880, 0x45888 ... 0x45898,
             0x4603C ... 0x46044, 0x46078, 0x46088, 0x460E0 ... 0x460E4, 0x46124, 0x4615C, 0x461C4 ... 0x461CC,
             0x461D4 ... 0x461F0, 0x46258 ... 0x46260, 0x46270 ... 0x46274, 0x46284 ... 0x462A0,
             0x462AC ... 0x462F8, 0x46318 ... 0x4631C, 0x46338 ... 0x4636C, 0x46378 ... 0x46380,
             0x46390 ... 0x463B0, 0x4802C ... 0x48038, 0x48044, 0x48200 ... 0x4827C, 0x48300 ... 0x4837C,
             0x48400 ... 0x4847C, 0x48500 ... 0x4857C, 0x48600 ... 0x4867C, 0x48700 ... 0x4877C, 0x48800,
             0x48808 ... 0x4880C, 0x48880 ... 0x488AC, 0x488C4, 0x488D0 ... 0x488DC, 0x48918 ... 0x4891C,
             0x48928, 0x48950, 0x489A4 ... 0x489B8, 0x489D0 ... 0x489D4, 0x489F4 ... 0x489F8,
             0x50024 ... 0x5002C, 0x58024 ... 0x5802C, 0x80004 ... 0x80014, 0x82000 ... 0x82484, 0x825B0,
             0x83000 ... 0x83484, 0x835B0, 0x88008, 0x88018 ... 0x88294, 0x882A8, 0x8A000 ... 0x8A62C, 0x9000C,
             0x90618, 0x90634, 0x90640, 0x90E24, 0x90F2C, 0xA0004 ... 0xA0038, 0xA0200 ... 0xA41FC, 0xAC008,
             0xAC014 ... 0xAC01C, 0xAC108 ... 0xAC13C, 0xACD18, 0xACD34, 0xACD3C ... 0xACD40, 0xACD5C, 0xACD78,
             0xACF54 ... 0xACF58, 0xF4004 ... 0xF4038, 0xF4200 ... 0xF81FC, 0xFC014, 0x100008 ... 0x10000C,
             0x10004C, 0x110004 ... 0x11000C, 0x111000 ... 0x114608, 0x120000, 0x180020, 0x18002C ... 0x180030,
             0x180054, 0x184010, 0x184020, 0x18403C, 0x184200 ... 0x184210, 0x184300 ... 0x184310,
             0x184400 ... 0x184780, 0x184C00 ... 0x184C1C, 0x184D00 ... 0x184F00, 0x185804 ... 0x18580C,
             0x185814 ... 0x18581C, 0x185A00 ... 0x185C14, 0x186000 ... 0x186010, 0x187F04 ... 0x187F14:
            true
        default: false
        }
    }

    // logIndex counts ordinary accesses. accessIndex includes both sets
    // of runs and prevents merging across intervening reads or writes.
    static func append(_ offset: UInt64, value: UInt32, logIndex: Int, accessIndex: Int,
                       source: Source?, to runs: inout [Run]) -> Bool {
        if let last = runs.last, last.source == source, last.end + 4 == offset,
           last.accessIndex + Int((offset - last.start) / 4) == accessIndex {
            runs[runs.count - 1].end = offset
            runs[runs.count - 1].lastValue = value
        } else {
            guard runs.count < 128 else { return false }
            runs.append(.init(logIndex: logIndex, accessIndex: accessIndex, source: source,
                              start: offset, firstValue: value, end: offset, lastValue: value))
        }
        return true
    }

    mutating func record(_ offset: UInt64, value: UInt32, logIndex: Int) -> Bool {
        guard writes < 16384, Self.append(offset, value: value, logIndex: logIndex,
                                         accessIndex: logIndex + reads + writes, source: nil, to: &runs) else { return false }
        if mode != .trace && (Self.snapshotField(offset) || source(offset) == .stored ||
                             (mode == .blocks && offset == 0x489B8)) { stored[offset] = value }
        writes += 1
        return true
    }

    mutating func recordRead(_ offset: UInt64, value: UInt32, source: Source, logIndex: Int, accessIndex: Int) -> Bool {
        guard reads < 16384, Self.append(offset, value: value, logIndex: logIndex,
                                        accessIndex: accessIndex, source: source, to: &readRuns) else { return false }
        reads += 1
        if source == .zero { zeroInputs += 1 }
        return true
    }
}

/// Display pipeline experiments under disp0. Each bank has its own
/// register selection, with a common chronological access log.
struct VPhoneDCPPipe: Encodable {
    struct Access: Encodable {
        let window: Int
        let offset: UInt64
        let write: Bool
        let value: UInt32
    }
    struct Pending: Encodable {
        enum Reason: String, Encodable { case unsupported, logFull, tunablesFull, readbackFull, programFull }
        let window: Int
        let offset: UInt64
        let width = 4
        let store: UInt32?
        var reason = Reason.unsupported
    }
    enum Revision: UInt32, Encodable { case a0 = 0xE0000, e4 = 0xE4000 }
    enum Readback: String, Encodable { case dimensions, idle, blank }
    // One input per packet format selected by figure_hw_version. The
    // busy control holds bit 31 of the first status register high.
    enum PIODMA: String, Encodable {
        case idle, busy, second, third
        var version: UInt32 {
            switch self {
            case .idle, .busy: 0
            case .second: 0x10001
            case .third: 0x50000
            }
        }
    }
    enum State { case revisionOnly, empty, canvas(VPhoneD16Board, Readback = .dimensions) }
    let revision: Revision
    let series: VPhoneDCPAFK.Series
    let dimensions: UInt32?
    let readback: Readback?
    private var idle: Bool { readback == .idle || readback == .blank }
    let window: VPhoneD16Device.Window
    let secondary: VPhoneD16Device.Window?
    let pioDMA: PIODMA?
    private(set) var pioControl: UInt32 = 0
    private(set) var tunables: VPhoneDCPTunables?
    private(set) var program: VPhoneDCPPipeProgram?
    private(set) var wake: VPhoneDCPWakeSequence?

    mutating func beginWake() -> Bool {
        guard offIRQ?.completedM3 == true, powerTable?.tailComplete == true, program?.resetObserved == true,
              let writes = tunables?.writes, let count = program?.restored,
              let input = log.first(where: { $0.window == 1 && $0.offset == 0x46030 && !$0.write })
        else { return false }
        let matches = swapTables?.runs.filter { $0.window == 0 && $0.start == 0x46094 }
        let prior = swapTables?.complete == true && matches?.count == 1 ? matches?.first : nil
        return wake?.begin(input, counts: (writes, count), prior: prior,
                           tableReads: tunables?.readRuns ?? [], powerTable: powerTable,
                           programRuns: program?.runs ?? [], log: log) == true
    }

    enum ModeSet: String, Encodable { case writes, firstZero, bothZero, panel }
    private(set) var modeSet: ModeSet?
    private(set) var modeStep = 0
    var modeCommandEnabled: Bool { modeSet == .panel && modeStep == 6 }
    private(set) var plane: VPhoneDCPPlane?
    private(set) var swapTables: VPhoneDCPSwapTables?
    private(set) var displayIRQ: VPhoneDCPDisplayIRQ?
    private(set) var secondPlane: VPhoneDCPPlane?
    private(set) var secondTables: VPhoneDCPSwapTables?
    struct Update: Encodable {
        var irq: VPhoneDCPDisplayIRQ
        var plane: VPhoneDCPPlane?
        var tables: VPhoneDCPSwapTables?
    }
    private(set) var updates = [Update]()
    struct Redraw: Encodable {
        let limit: Int
        var plane = VPhoneDCPPlane(second: true)
        var tables: VPhoneDCPSwapTables?
        var log = [Access]()
        var updates = [Update]()

        var accessCount: Int {
            updates.reduce(log.count + (tables?.writes ?? 0) + (tables?.zeroInputs ?? 0)) { count, update in
                count + update.irq.log.count + (update.tables?.writes ?? 0) + (update.tables?.zeroInputs ?? 0)
            }
        }
        var activePlane: VPhoneDCPPlane? { updates.isEmpty ? plane : updates.last?.plane }
        var tablesComplete: Bool { (updates.isEmpty ? tables : updates.last?.tables)?.complete == true }

        func matches(_ layer: VPhoneDCPBootLayer?) -> Bool {
            guard let plane = activePlane, plane.complete, tablesComplete, let surface = layer?.surface,
                  let width = plane.width, let height = plane.height, let stride = plane.stride else { return false }
            return plane.firstAddress == surface.address && plane.secondAddress == surface.address &&
                width == surface.width && height == surface.height && stride == surface.stride
        }

        mutating func access(_ window: Int, _ offset: UInt64, _ write: UInt32?, postIndex: Bool) -> UInt32? {
            if let i = updates.indices.last {
                guard !postIndex else { return nil }
                if let value = updates[i].irq.access(window, offset, write) { return value }
                guard let current = updates[i].plane else { return nil }
                if current.complete { return updates[i].tables?.access(window, offset, write) }
            } else if plane.complete {
                return tables?.access(window, offset, write, postIndex: postIndex)
            }
            guard !postIndex, window == 0, let write, var current = activePlane, current.store(offset, value: write) else { return nil }
            if let i = updates.indices.last { updates[i].plane = current }
            else { plane = current }
            log.append(.init(window: window, offset: offset, write: true, value: write))
            return write
        }
    }
    private(set) var redraw: Redraw?

    mutating func beginRedraw(total: VPhoneDCPAFK.Series, tables: VPhoneDCPSwapTables.Mode?) -> Bool {
        guard redraw == nil, wake?.modeComplete == true, offIRQ?.completedM3 == true,
              series.rawValue == updates.count + 2, activeTablesComplete, total.rawValue > series.rawValue,
              tables == nil || tables?.firstAfterWake == true else { return false }
        redraw = Redraw(limit: total.rawValue - series.rawValue, tables: tables.map { VPhoneDCPSwapTables(mode: $0) })
        return true
    }

    mutating func beginRedrawIRQ(_ input: VPhoneDCPDisplayIRQ.Input, after count: Int) -> Bool {
        guard let state = redraw, count == state.updates.count + 1, count < state.limit, state.tablesComplete,
              input == .bit10 || input == .zero,
              let irq = VPhoneDCPDisplayIRQ(input, mask: program?.displayMask, step: input == .bit10 ? .reply : nil)
        else { return false }
        redraw?.updates.append(.init(irq: irq))
        return true
    }

    mutating func beginRedrawPlane(after count: Int, tables: VPhoneDCPSwapTables.Mode) -> Bool {
        guard let i = redraw?.updates.indices.last, count == i + 1,
              i == 0 ? tables.secondAfterWake : tables == .repeated,
              redraw?.updates[i].plane == nil, redraw?.updates[i].irq.commandReady == true else { return false }
        redraw?.updates[i].plane = VPhoneDCPPlane(second: true)
        redraw?.updates[i].tables = VPhoneDCPSwapTables(mode: tables)
        return true
    }

    private(set) var offIRQ: VPhoneDCPDisplayIRQ?
    private(set) var powerTable: VPhoneDCPPowerTable?
    var currentIRQ: VPhoneDCPDisplayIRQ? { redraw?.updates.last?.irq ?? offIRQ ?? updates.last?.irq ?? displayIRQ }
    var activeTablesComplete: Bool {
        if let last = updates.last { return last.tables?.complete == true }
        return secondPlane == nil ? swapTables?.complete == true : secondTables?.complete == true
    }

    mutating func beginDisplayIRQ(_ input: VPhoneDCPDisplayIRQ.Input, step: VPhoneDCPDisplayIRQ.Step? = nil) -> Bool {
        guard displayIRQ == nil, swapTables?.complete == true else { return false }
        displayIRQ = VPhoneDCPDisplayIRQ(input, mask: program?.displayMask, step: step)
        return displayIRQ != nil
    }

    mutating func claimDisplayIRQ(_ event: UInt32) -> Bool {
        if let i = redraw?.updates.indices.last { return redraw?.updates[i].irq.claim(event) == true }
        if offIRQ != nil { return offIRQ?.claim(event) == true }
        if let i = updates.indices.last { return updates[i].irq.claim(event) }
        return displayIRQ?.claim(event) == true
    }

    // One independent IRQ after the last plane. It has no associated
    // SWAP_BEGIN and cannot allocate another plane or table sequence.
    mutating func beginOffIRQ(_ step: VPhoneDCPDisplayIRQ.OffStep) -> Bool {
        guard offIRQ == nil, updates.count + 2 == series.rawValue, currentIRQ?.step == .reply,
              currentIRQ?.commandReady == true, secondTables?.complete == true, activeTablesComplete,
              let irq = VPhoneDCPDisplayIRQ(powerOff: step, mask: program?.displayMask)
        else { return false }
        offIRQ = irq
        return true
    }

    // Each additional interrupt follows a complete plane and table
    // sequence. Keep the first two submissions available independently.
    mutating func beginRepeatIRQ(_ input: VPhoneDCPDisplayIRQ.Input, after count: Int) -> Bool {
        guard count == updates.count + 2, count < series.rawValue, input == .bit10 || input == .zero,
              currentIRQ?.step == .reply, currentIRQ?.commandReady == true,
              secondTables?.complete == true, activeTablesComplete,
              let irq = VPhoneDCPDisplayIRQ(input, mask: program?.displayMask, step: input == .bit10 ? .reply : nil)
        else { return false }
        updates.append(.init(irq: irq))
        return true
    }

    mutating func beginRepeatPlane(after count: Int) -> Bool {
        guard let i = updates.indices.last, count == i + 2, updates[i].plane == nil,
              updates[i].irq.commandReady else { return false }
        updates[i].plane = VPhoneDCPPlane(second: true)
        updates[i].tables = VPhoneDCPSwapTables(mode: .repeated)
        return true
    }

    mutating func beginPlane(tables: VPhoneDCPSwapTables.Mode? = nil) -> Bool {
        guard modeCommandEnabled, plane == nil, tables?.firstAfterWake != true, tables?.secondAfterWake != true,
              tables != .second, tables != .secondWrites, tables != .repeated else { return false }
        plane = VPhoneDCPPlane()
        swapTables = tables.map { VPhoneDCPSwapTables(mode: $0) }
        return true
    }

    mutating func beginSecondPlane(tables: VPhoneDCPSwapTables.Mode?) -> Bool {
        guard secondPlane == nil, plane?.complete == true, swapTables?.complete == true,
              displayIRQ?.commandReady == true, tables == nil || tables == .second || tables == .secondWrites else { return false }
        secondPlane = VPhoneDCPPlane(second: true)
        secondTables = tables.map { VPhoneDCPSwapTables(mode: $0) }
        return true
    }
    var accessCount: Int {
        let setup = log.count + (tunables?.reads ?? 0) + (tunables?.writes ?? 0)
        let swap = (swapTables?.writes ?? 0) + (swapTables?.zeroInputs ?? 0) + (displayIRQ?.log.count ?? 0)
        let second = (secondTables?.writes ?? 0) + (secondTables?.zeroInputs ?? 0)
        let repeated = updates.reduce(0) { total, update in
            total + update.irq.log.count + (update.tables?.writes ?? 0) + (update.tables?.zeroInputs ?? 0)
        }
        let off = (offIRQ?.log.count ?? 0) + (powerTable?.accessCount ?? 0)
        let initial = setup + (program?.writes ?? 0) + swap + second
        return initial + repeated + off + (wake?.accessCount ?? 0) + (redraw?.accessCount ?? 0)
    }
    private(set) var log = [Access]()
    private(set) var pending: Pending?

    init(_ device: VPhoneD16Device?, revision: Revision, state: State = .revisionOnly,
         tunableMode: VPhoneDCPTunables.Mode? = nil, pioDMA: PIODMA? = nil,
         programming: VPhoneDCPPipeProgram.Mode? = nil, timing: VPhoneDCPPipeProgram.Timing? = nil,
         series: VPhoneDCPAFK.Series = .cycle, powerTable input: VPhoneDCPPowerTable.Input? = nil,
         tailZero: Bool = false, wakeStep: VPhoneDCPWakeSequence.Step? = nil) throws {
        self.series = series
        guard !tailZero || input == .last else { throw VPhoneT8110Error("Missing last upload for DCP tail reads") }
        powerTable = input.map { VPhoneDCPPowerTable($0, tailZero: tailZero) }
        guard timing == nil || programming == .clear else { throw VPhoneT8110Error("Missing reset input for timing") }
        guard programming == nil || pioDMA == .idle else { throw VPhoneT8110Error("Missing PIODMA for pipe programming") }
        program = programming.map { VPhoneDCPPipeProgram($0, timing: timing) }
        guard pioDMA == nil || tunableMode == .blocks else { throw VPhoneT8110Error("Missing pipe blocks for PIODMA") }
        self.pioDMA = pioDMA
        if let tunableMode { tunables = .init(mode: tunableMode) }
        wake = wakeStep.map(VPhoneDCPWakeSequence.init)
        switch state {
        case .revisionOnly:
            dimensions = nil
            readback = nil
        case .empty:
            dimensions = 0x0020_0020
            readback = .dimensions
        case .canvas(let board, let readback):
            self.readback = readback
            guard let width = UInt16(exactly: board.width), let height = UInt16(exactly: board.height) else {
                throw VPhoneT8110Error("Invalid pipe dimensions")
            }
            dimensions = UInt32(width) << 16 | UInt32(height)
        }
        let required: UInt64 = switch readback {
        case nil: 0x46024
        case .dimensions: 0x48930
        case .idle, .blank: 0x50008
        }
        guard let device, device.compatible == "disp0,t8110",
              let window = device.windows.first, window.index == 0, window.size >= required,
              window.base.isMultiple(of: 0x4000), window.base <= UInt64.max - window.size
        else { throw VPhoneT8110Error("Missing display pipe window") }
        self.window = window
        self.revision = revision
        guard tunableMode == nil || readback == .blank else { throw VPhoneT8110Error("Missing pipe state for tunables") }
        if readback == .blank {
            guard let second = device.windows.dropFirst().first, second.index == 1,
                  second.base >= window.base + window.size, second.base.isMultiple(of: 0x4000),
                  second.size >= 0x1D404C, second.base <= UInt64.max - second.size else {
                throw VPhoneT8110Error("Missing second display pipe window")
            }
            secondary = second
        } else { secondary = nil }
    }

    mutating func beginModeSet(_ input: ModeSet) -> Bool {
        guard modeSet == nil, program?.resetObserved == true, program?.read(0x48024) == 0x2000_0000 else { return false }
        modeSet = input
        return true
    }

    mutating func beginWakeModeSet(_ input: VPhoneDCPWakeSequence.Mode) -> Bool {
        guard modeCommandEnabled, pending == nil else { return false }
        return wake?.beginMode(input) == true
    }

    // SET_MODE writes window 1, then reads window 0. The zero inputs
    // are independent of any earlier tunable in the other window.
    private mutating func modeAccess(_ window: Int, _ offset: UInt64, _ write: UInt32?) -> UInt32? {
        guard let modeSet else { return nil }
        switch (modeStep, window, offset, write) {
        case (0, 1, 0x48024, 0x2000_C000), (1, 1, 0x4892C, 0x51),
             (2, 1, 0x4892C, 0x51), (3, 1, 0x48024, 0x2000_8000): break
        case (4, 0, 0x489B8, nil) where modeSet != .writes: break
        case (5, 0, 0x4803C, nil) where modeSet == .bothZero || modeSet == .panel: break
        default: return nil
        }
        let access = Access(window: window, offset: offset, write: write != nil, value: write ?? 0)
        guard let value = record(access) else { return nil }
        modeStep += 1
        return value
    }

    mutating func access(ipa: UInt64, write: UInt32?, postIndex: Bool = false,
                         afterDSI tail: VPhoneDCPDisplayIRQ.OffTail? = nil) -> UInt32? {
        pending = nil
        guard ipa.isMultiple(of: 4) else { return nil }
        let bank: VPhoneD16Device.Window
        if let secondary, ipa >= secondary.base { bank = secondary } else { bank = window }
        guard ipa >= bank.base, ipa - bank.base <= bank.size - 4 else { return nil }
        let offset = ipa - bank.base
        pending = .init(window: bank.index, offset: offset, store: write)
        if redraw != nil {
            guard tail == nil, let value = redraw?.access(bank.index, offset, write, postIndex: postIndex) else { return nil }
            pending = nil
            return value
        }
        if wake?.started == true {
            guard !postIndex, tail == nil,
                  let result = wake?.access(window: bank.index, offset: offset, write: write) else { return nil }
            pending = nil
            return result
        }
        if offIRQ != nil {
            if !postIndex, tail == .m3Cycle, modeCommandEnabled, offIRQ?.completedM3 == true,
               bank.index == 1, write == nil, let value = powerTable?.read(offset) {
                pending = nil
                return value
            }
            let prior = tail?.usesPrior == true && offset == 0x48930 ?
                log.last(where: { $0.window == 1 && $0.offset == 0x4892C && $0.write })?.value : nil
            guard !postIndex, tail == nil || modeCommandEnabled,
                  let value = offIRQ?.access(bank.index, offset, write, afterDSI: tail,
                                             stored: tunables?.offModeWord, prior: prior) else { return nil }
            pending = nil
            return value
        }
        if let i = updates.indices.last {
            guard !postIndex else { return nil }
            if let value = updates[i].irq.access(bank.index, offset, write) {
                pending = nil
                return value
            }
            guard var plane = updates[i].plane else { return nil }
            if plane.complete {
                guard let value = updates[i].tables?.access(bank.index, offset, write) else { return nil }
                pending = nil
                return value
            }
            guard bank.index == 0, let write, plane.store(offset, value: write),
                  let value = record(.init(window: 0, offset: offset, write: true, value: write)) else { return nil }
            updates[i].plane = plane
            return value
        }
        let second = secondPlane != nil
        if (secondPlane ?? plane)?.complete == true {
            if !postIndex, let value = displayIRQ?.access(bank.index, offset, write) {
                pending = nil
                return value
            }
            let result = second ? secondTables?.access(bank.index, offset, write, postIndex: postIndex) :
                swapTables?.access(bank.index, offset, write, postIndex: postIndex)
            guard let result else { return nil }
            pending = nil
            return result
        }
        guard !postIndex else { return nil }
        if var plane = secondPlane ?? plane {
            guard bank.index == 0, let write, plane.store(offset, value: write),
                  let value = record(.init(window: 0, offset: offset, write: true, value: write)) else { return nil }
            if second { secondPlane = plane } else { self.plane = plane }
            return value
        }
        if modeSet != nil, (bank.index == 1 && (offset == 0x48024 || offset == 0x4892C)) ||
            (bank.index == 0 && (offset == 0x489B8 || offset == 0x4803C)) {
            return modeAccess(bank.index, offset, write)
        }
        if bank.index == 0, let pioDMA, (0x40000 ... 0x4010C).contains(offset) {
            return accessPIODMA(pioDMA, offset: offset, write: write)
        }
        if let write {
            guard idle else { return nil }
            // Capture the DCP configuration without synthesizing events.
            switch (bank.index, offset) {
            case (0, 0x126C0):
                // Variable fields 7...17, 21...22, 25...26 and 28.
                guard write & ~0x1663_FF80 == 0x000C_0064 else { return nil }
            case (0, 0x12CFC):
                // Bit 12 is set with the M3 TSQ notification log.
                guard write == 0x4140_901C else { return nil }
            case (1, 0x1D4048):
                guard write == 8 else { return nil }
            case (1, _) where program?.started == true:
                let capture = powerTable != nil && (VPhoneDCPPowerTable.base ... VPhoneDCPPowerTable.end).contains(offset)
                if capture && powerTable?.expects(offset) != true { return nil }
                let index = accessCount
                if let reason = program?.store(offset, value: write, logIndex: log.count, accessIndex: index) {
                    pending?.reason = reason
                    return nil
                }
                if capture { _ = powerTable?.store(offset, write) }
                wake?.captureProgram(offset, value: write)
                pending = nil
                return write
            case (1, _) where tunables != nil && VPhoneDCPTunables.contains(offset):
                guard tunables?.record(offset, value: write, logIndex: log.count) == true else {
                    pending?.reason = .tunablesFull
                    return nil
                }
                program?.captureStore(offset, value: write)
                wake?.captureTuning(offset, value: write)
                pending = nil
                return write
            default: return nil
            }
            return record(.init(window: bank.index, offset: offset, write: true, value: write))
        }
        if bank.index == 0, let value = program?.timingRead(offset) {
            return record(.init(window: 0, offset: offset, write: false, value: value))
        }
        if bank.index == 1, let value = program?.read(offset) ?? tunables?.read(offset) {
            guard record(.init(window: 1, offset: offset, write: false, value: value)) != nil else { return nil }
            program?.captureRead(offset, value: value)
            return value
        }
        if bank.index == 1, let (value, source) = tunables?.tableRead(offset) {
            let index = accessCount
            guard tunables?.recordRead(offset, value: value, source: source, logIndex: log.count, accessIndex: index) == true else {
                pending?.reason = .readbackFull
                return nil
            }
            pending = nil
            return value
        }
        if bank.index == 1 && offset != 0x48050 && offset != 0x4880C { return nil }
        let value: UInt32
        switch offset {
        case 0x46020: value = revision.rawValue
        case 0x46040:
            guard let dimensions else { return nil }
            value = dimensions
        // Read pair and optional low nibble checked before unpacking
        // four pairs of 16-bit values. This input has no previous state.
        case 0x48024, 0x4802C, 0x4892C:
            guard dimensions != nil else { return nil }
            value = 0
        // With bit 31 clear, there is no second size pair at +0x500dc.
        // Supply a zero field for the subsequent bits 8...15 query.
        case 0x50004, 0x4880C:
            guard idle else { return nil }
            value = 0
        case 0x48050:
            guard readback == .blank else { return nil }
            value = 0
        default: return nil
        }
        return record(.init(window: bank.index, offset: offset, write: false, value: value))
    }

    // PIODMA initialization only. Observe the eight base register pairs
    // being cleared without executing transfers or issuing interrupts.
    private mutating func accessPIODMA(_ input: PIODMA, offset: UInt64, write: UInt32?) -> UInt32? {
        let value: UInt32
        if let write {
            switch offset {
            case 0x40000: guard write <= 1 else { return nil }
            case 0x40008: guard write == 0x1F else { return nil }
            case 0x40054: guard write == 7 else { return nil }
            case 0x40010, 0x40018 ... 0x40040, 0x400F0 ... 0x4010C: guard write == 0 else { return nil }
            default: return nil
            }
            value = write
        } else {
            switch offset {
            case 0x400B4: value = input.version
            case 0x40000: value = pioControl
            case 0x4000C: value = input == .busy ? 1 << 31 : 0
            case 0x40004, 0x40010, 0x40018 ... 0x40020: value = 0
            default: return nil
            }
        }
        guard record(.init(window: 0, offset: offset, write: write != nil, value: value)) != nil else { return nil }
        if offset == 0x40000, let write { pioControl = write }
        return value
    }

    private mutating func record(_ access: Access) -> UInt32? {
        guard log.count < 512 + 40 * series.additionalSwaps else {
            pending?.reason = .logFull
            return nil
        }
        log.append(access)
        pending = nil
        return access.value
    }
}

/// A display register and a candidate EHID10 mirror. Offsets are relative
/// to the D16AP disp0 aperture, which overlaps several other devices.
/// Never map that window as RAM.
struct VPhoneDCPDisplayIO {
    struct Access: Encodable {
        let offset: UInt64
        let write: Bool
        let value: UInt64
    }

    let window: VPhoneD16Device.Window
    private(set) var log = [Access]()
    var bank: VPhoneDCPDisplayBank?
    var pmgr: VPhoneDCPPMGR?
    var performance: VPhoneDCPPerformance?
    var wakePerformance: VPhoneDCPPerformance?
    var pipe: VPhoneDCPPipe?
    var ads: VPhoneDCPADS?
    var dsi: VPhoneDCPDSI?
    var wakeDSI: VPhoneDCPDSI?

    mutating func accessDSI(ipa: UInt64, write: UInt32?, modeCommand: Bool,
                            display: VPhoneDCPDSIPanel.Display?) -> UInt32? {
        if wakeDSI != nil {
            let step = display == .afterWakeIRQ || display == .afterWakeReturn ? display : nil
            return wakeDSI?.access(ipa: ipa, write: write, display: step)
        }
        return dsi?.access(ipa: ipa, write: write, modeCommand: modeCommand, display: display)
    }
    private var control: UInt32 = 0
    private let emptySnapshot: Bool

    // Two register selections from the routine that builds a 56-byte
    // snapshot. Empty is an explicit test input, not an inferred reset.
    private static let snapshotOffsets: Set<UInt64> = [
        0x140008, 0x140010, 0x140018, 0x145018,
        0x52038, 0x52058, 0x52068, 0x52138, 0x52158,
    ]

    init(_ device: VPhoneD16Device?, dcp: VPhoneD16Device?, emptySnapshot: Bool = false) throws {
        guard let device, device.compatible == "disp0,t8110",
              let window = device.windows.first(where: { $0.index == 5 }),
              window.base.isMultiple(of: 0x4000), window.base <= UInt64.max - window.size,
              window.size >= (emptySnapshot ? 0x145020 : 0x120010), let dcp, dcp.compatible == "iop,ascwrap-v4",
              let bank = dcp.windows.first(where: { $0.index == 1 }),
              bank.base == window.base + 0x50000, bank.size >= (emptySnapshot ? 0x2160 : 0x1840) else {
            throw VPhoneT8110Error("Missing D16AP display and DCP apertures")
        }
        self.window = window
        self.emptySnapshot = emptySnapshot
    }

    mutating func access(ipa: UInt64, write: UInt64?, tuning: VPhoneIcestormTuning? = nil) -> UInt64? {
        // Both windows can receive a pair of accesses per timer event,
        // even when the display series stops at exactly two frames.
        let limit = bank?.logLimit ?? 64
        guard log.count < limit else { return nil }
        if emptySnapshot, write == nil, ipa >= window.base, Self.snapshotOffsets.contains(ipa - window.base) {
            log.append(.init(offset: ipa - window.base, write: false, value: 0))
            return 0
        }
        if ipa == window.base + 0x51838, write == nil, let value = tuning?.ehid10 {
            log.append(.init(offset: 0x51838, write: false, value: value))
            return value
        }
        guard ipa == window.base + 0x120008 else { return nil }
        if let write {
            guard let word = UInt32(exactly: write) else { return nil }
            control = word
        }
        let value = UInt64(control)
        log.append(.init(offset: ipa - window.base, write: write != nil, value: value))
        return value
    }
}
