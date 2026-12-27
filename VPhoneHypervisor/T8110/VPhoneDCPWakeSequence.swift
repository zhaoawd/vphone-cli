/// Save each window 1 word, including intermediate values inside
/// compressed runs. Only the second display power request can consume
/// this trace. The original register state remains available for checks.
struct VPhoneDCPWakeSequence: Encodable {
    enum Step: String, Encodable {
        case read, writes, restore, swap, program, size, acd38, acd7c, tables, power, held, clear
        case zero, eight, timing, gp13

        var readsTimingTail: Bool { self == .timing || self == .gp13 }
        var readsTiming: Bool { self == .zero || self == .eight || readsTimingTail }
        var comparesPower: Bool { self == .power || self == .held || self == .clear || readsTiming }
        var comparesTables: Bool { self == .tables || comparesPower }
        var comparesACD7C: Bool { self == .acd7c || comparesTables }
        var comparesACD38: Bool { self == .acd38 || comparesACD7C }
        var comparesSize: Bool { self == .size || comparesACD38 }
    }
    let step: Step
    enum Mode: String, Encodable { case writes, firstZero, bothZero }
    private(set) var mode: Mode?
    private(set) var modeAccesses: [VPhoneDCPPipe.Access]?
    var modeComplete: Bool { mode == .bothZero && modeAccesses?.count == 6 }

    private enum CodingKeys: CodingKey {
        case step, read, writes, programWrites, swapWord, sizeWord, acd38, acd7c, tableStores, resetRead
        case timingReads, afterTiming, mode, modeAccesses
    }
    private var priorTiming = [VPhoneDCPPipe.Access]()
    private(set) var timingReads: [VPhoneDCPPipe.Access]?
    private(set) var afterTiming: VPhoneDCPPipe.Access?
    private var firstUpload: Range<Int>?
    private(set) var resetRead: UInt32?
    private(set) var tableStores: [VPhoneDCPPipe.Access]?
    // Each of two groups repeats the same seven stores in this order.
    private static let controlWords: [Word] = [
        .init(offset: 0x50038, value: 0),
        .init(offset: 0x5021C, value: 0x10000), .init(offset: 0x50228, value: 0),
        .init(offset: 0x50220, value: 0x10000), .init(offset: 0x5022C, value: 0),
        .init(offset: 0x50224, value: 0x10000), .init(offset: 0x50230, value: 0),
    ]
    private struct Word {
        let offset: UInt64
        let value: UInt32
    }
    private var tuning = [Word]()
    private var program = [Word]()
    private var input: VPhoneDCPPipe.Access?
    private var priorSwap: UInt32?
    private var priorSize: UInt32?
    private(set) var swapWord: UInt32?
    private(set) var sizeWord: UInt32?
    private(set) var acd38: UInt32?
    private(set) var acd7c: UInt32?
    private(set) var read: UInt32?
    private(set) var writes = 0
    private(set) var programWrites = 0

    init(_ step: Step) { self.step = step }

    var started: Bool { input != nil }
    var accessCount: Int {
        let reads = (read == nil ? 0 : 1) + (resetRead == nil ? 0 : 1) + (timingReads?.count ?? 0)
        let setup = reads + writes + programWrites + (tableStores?.count ?? 0) + (afterTiming == nil ? 0 : 1)
        return setup + (modeAccesses?.count ?? 0)
    }

    mutating func beginMode(_ input: Mode) -> Bool {
        guard step == .gp13, afterTiming != nil, mode == nil else { return false }
        mode = input
        modeAccesses = []
        return true
    }

    private func hasTableInputs(_ reads: [VPhoneDCPTunables.Run]) -> Bool {
        guard reads.count >= 4 else { return false }
        for group in 0 ..< 2 {
            let base = UInt64(0x50000 + 0x8000 * group)
            let stored = reads[group * 2], zero = reads[group * 2 + 1]
            guard stored.source == .stored, stored.start == base + 0x24, stored.end == base + 0x2C,
                  zero.source == .zero, zero.start == base + 0x38, zero.end == zero.start,
                  zero.firstValue == 0, zero.lastValue == 0 else { return false }
        }
        return true
    }

    // Require both original uploads and an exact match between the
    // tunables, the second upload and the completed shutdown readback.
    private func powerRange(_ table: VPhoneDCPPowerTable) -> Range<Int>? {
        let base = VPhoneDCPPowerTable.base, count = VPhoneDCPPowerTable.count
        guard let start = program.firstIndex(where: { $0.offset == base }),
              let tuningStart = tuning.firstIndex(where: { $0.offset == base }),
              start > 108, start + 2 * count <= program.count, tuningStart + count <= tuning.count
        else { return nil }
        for i in 0 ..< count {
            let offset = base + UInt64(i * 4)
            let first = program[start + i], last = program[start + count + i], tuned = tuning[tuningStart + i]
            guard first.offset == offset, last.offset == offset, tuned.offset == offset, tuned.value == last.value,
                  table.matchesReadback(at: i, first: first.value, last: last.value) else { return nil }
        }
        return start ..< start + count
    }

    // Both sources are already bounded by the first-pass register model.
    mutating func captureTuning(_ offset: UInt64, value: UInt32) {
        guard !started, step != .read else { return }
        tuning.append(.init(offset: offset, value: value))
    }

    mutating func captureProgram(_ offset: UInt64, value: UInt32) {
        guard !started else { return }
        switch step {
        case .read, .writes: return
        case .restore, .swap: guard program.count < 56 else { return }
        case .program, .size, .acd38, .acd7c, .tables, .power, .held, .clear, .zero, .eight, .timing, .gp13: break
        }
        program.append(.init(offset: offset, value: value))
    }

    // On the first pass the precision read separates the final two
    // window 1 stores. The other two window 0 reads follow both stores.
    private func timingInputs(_ runs: [VPhoneDCPTunables.Run], log: [VPhoneDCPPipe.Access]) -> [VPhoneDCPPipe.Access]? {
        guard runs.count >= 2, program.count >= 2 else { return nil }
        let first = runs[runs.count - 2], last = runs[runs.count - 1]
        let start = first.logIndex
        guard start >= 0, start <= log.count - 3, last.logIndex == start + 1,
              first.accessIndex >= 0, last.accessIndex >= 2, last.accessIndex - 2 == first.accessIndex,
              first.source == nil, last.source == nil else { return nil }
        for (run, word) in zip([first, last], program.suffix(2)) {
            guard run.start == word.offset, run.end == word.offset,
                  run.firstValue == word.value, run.lastValue == word.value else { return nil }
        }
        guard first.start == 0x45864, first.firstValue == 0xC010_0C08,
              last.start == 0x461D0, last.firstValue == 0x202 else { return nil }
        let reads = Array(log[start ..< start + 3])
        guard reads.allSatisfy({ $0.window == 0 && !$0.write }),
              reads[0].offset == 0x460E4, reads[0].value == 8 << 28,
              reads[1].offset == 0x46378, reads[1].value == 0,
              reads[2].offset == 0x4637C, reads[2].value == 0 else { return nil }
        return reads
    }

    mutating func begin(_ initial: VPhoneDCPPipe.Access, counts: (tuning: Int, restored: Int),
                        prior: VPhoneDCPSwapTables.Run?, tableReads: [VPhoneDCPTunables.Run] = [],
                        powerTable: VPhoneDCPPowerTable? = nil, programRuns: [VPhoneDCPTunables.Run] = [],
                        log: [VPhoneDCPPipe.Access] = []) -> Bool {
        guard !started, initial.window == 1, initial.offset == 0x46030, !initial.write, initial.value == 0,
              counts.tuning > 0, counts.restored == 56, step == .read || tuning.count == counts.tuning else { return false }
        if step != .read && step != .writes && program.count < counts.restored { return false }
        // Compare the last restored store with a standalone swap word.
        // This does not make the two windows aliases.
        if step == .swap || step == .program || step.comparesSize {
            guard program[55].offset == 0x46094, program[55].value == 0,
                  let prior, prior.kind == .write, prior.window == 0, prior.start == 0x46094,
                  prior.end == prior.start, prior.firstValue == 0x0E, prior.lastValue == prior.firstValue
            else { return false }
        }
        if step.comparesACD38 {
            guard program.count > 93, program[93].offset == 0xACD38, program[93].value == 0 else { return false }
        }
        if step.comparesACD7C {
            guard program.count > 94, program[94].offset == 0xACD7C, program[94].value == 0 else { return false }
        }
        if step.comparesTables {
            guard program.count > 108, program[107].offset == 0x120000, program[107].value == 1,
                  program[108].offset == 0x70000, hasTableInputs(tableReads) else { return false }
        }
        if step.comparesSize {
            let sizes = program.filter { $0.offset == 0xAC01C }
            guard sizes.count == 2, sizes[0].value == 0, sizes[1].value == 0x0924_0438 else { return false }
            priorSize = sizes[1].value
        }
        if step.comparesPower {
            guard let powerTable, let range = powerRange(powerTable) else { return false }
            if step.readsTiming {
                guard let reads = timingInputs(programRuns, log: log) else { return false }
                priorTiming = reads
                timingReads = []
            }
            firstUpload = range
        }
        if step != .restore { priorSwap = prior?.firstValue }
        if step.comparesTables { tableStores = [] }
        input = initial
        return true
    }

    mutating func access(window: Int, offset: UInt64, write: UInt32?) -> UInt32? {
        if let mode, let index = modeAccesses?.count {
            // The first of the two +0x4892c stores differs from initial
            // SET_MODE. Both zero reads are separate window 0 inputs.
            switch (index, window, offset, write) {
            case (0, 1, 0x48024, 0x2000_C000), (1, 1, 0x4892C, 0x40),
                 (2, 1, 0x4892C, 0x51), (3, 1, 0x48024, 0x2000_8000): break
            case (4, 0, 0x489B8, nil) where mode != .writes: break
            case (5, 0, 0x4803C, nil) where mode == .bothZero: break
            default: return nil
            }
            modeAccesses?.append(.init(window: window, offset: offset, write: write != nil, value: write ?? 0))
            return write ?? 0
        }
        if resetRead == 0, program.last?.offset == 0x461D0, programWrites + 1 >= program.count {
            guard let index = timingReads?.count else { return nil }
            if programWrites == program.count {
                // This store is absent from the first program. Record it
                // once without assigning a register function or a readback.
                if step == .gp13, index == priorTiming.count, afterTiming == nil,
                   window == 1, offset == 0x48000, write == 0 {
                    afterTiming = .init(window: window, offset: offset, write: true, value: 0)
                    return 0
                }
                guard step.readsTimingTail, priorTiming.indices.contains(index), index > 0,
                      window == 0, write == nil, priorTiming[index].offset == offset else { return nil }
                let access = priorTiming[index]
                timingReads?.append(access)
                return access.value
            }
            if index == 0 {
                guard window == 0, write == nil, priorTiming[0].offset == offset else { return nil }
                let value = step == .zero ? 0 : priorTiming[0].value
                timingReads?.append(.init(window: window, offset: offset, write: false, value: value))
                return value
            }
            // Zero stops at the changed store. Only the precision-eight
            // probes compare the last word with the original program.
            if step == .zero { return nil }
        }
        guard let input, window == input.window else { return nil }
        if read == nil {
            guard offset == input.offset, write == nil else { return nil }
            read = input.value
            return input.value
        }
        if writes < tuning.count {
            let word = tuning[writes]
            guard offset == word.offset, write == word.value else { return nil }
            writes += 1
            return word.value
        }
        let length = Self.controlWords.count
        if let index = tableStores?.count, programWrites == 108, index < 2 * length {
            let group = UInt64(index / length) * 0x8000
            let word = Self.controlWords[index % length]
            guard offset == word.offset + group, write == word.value else { return nil }
            tableStores?.append(.init(window: window, offset: offset, write: true, value: word.value))
            return word.value
        }
        if step.comparesTables, programWrites > 0, program[programWrites - 1].offset == 0x184030,
           resetRead != 0 {
            guard step == .held || step == .clear || step.readsTiming,
                  resetRead == nil, program[programWrites - 1].value == 1,
                  offset == 0x184030, write == nil else { return nil }
            resetRead = step == .held ? 1 : 0
            return resetRead
        }
        guard program.indices.contains(programWrites) else { return nil }
        // The wake stream still has two uploads. Only the first comparison
        // changes source. Both stores and the original table remain intact.
        let repeatLast = firstUpload?.contains(programWrites) == true
        let word = program[programWrites + (repeatLast ? VPhoneDCPPowerTable.count : 0)]
        guard offset == word.offset else { return nil }
        let swap = programWrites == 55 ? priorSwap : nil
        let size = offset == 0xAC01C && word.value == 0 ? priorSize : nil
        // Compare only the two observed stores. No read or alias is implied.
        let changed: UInt32? = switch programWrites {
        case 93 where step.comparesACD38, 94 where step.comparesACD7C: 2
        default: nil
        }
        let value = swap ?? size ?? changed ?? word.value
        guard write == value else { return nil }
        if let swap { swapWord = swap }
        if let size { sizeWord = size }
        if let changed {
            if programWrites == 93 { acd38 = changed } else { acd7c = changed }
        }
        programWrites += 1
        return value
    }
}
