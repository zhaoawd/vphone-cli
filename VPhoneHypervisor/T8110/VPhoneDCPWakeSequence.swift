/// Save each window 1 word, including intermediate values inside
/// compressed runs. Only the second display power request can consume
/// this trace. The original register state remains available for checks.
struct VPhoneDCPWakeSequence: Encodable {
    enum Step: String, Encodable {
        case read, writes, restore, swap, program, size, acd38, acd7c, tables, power, held, clear

        var comparesPower: Bool { self == .power || self == .held || self == .clear }
        var comparesTables: Bool { self == .tables || comparesPower }
        var comparesACD7C: Bool { self == .acd7c || comparesTables }
        var comparesACD38: Bool { self == .acd38 || comparesACD7C }
        var comparesSize: Bool { self == .size || comparesACD38 }
    }
    let step: Step

    private enum CodingKeys: CodingKey {
        case step, read, writes, programWrites, swapWord, sizeWord, acd38, acd7c, tableStores, resetRead
    }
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
        let reads = (read == nil ? 0 : 1) + (resetRead == nil ? 0 : 1)
        return reads + writes + programWrites + (tableStores?.count ?? 0)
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
        case .program, .size, .acd38, .acd7c, .tables, .power, .held, .clear: break
        }
        program.append(.init(offset: offset, value: value))
    }

    mutating func begin(_ initial: VPhoneDCPPipe.Access, counts: (tuning: Int, restored: Int),
                        prior: VPhoneDCPSwapTables.Run?, tableReads: [VPhoneDCPTunables.Run] = [],
                        powerTable: VPhoneDCPPowerTable? = nil) -> Bool {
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
            firstUpload = range
        }
        if step != .restore { priorSwap = prior?.firstValue }
        if step.comparesTables { tableStores = [] }
        input = initial
        return true
    }

    mutating func access(window: Int, offset: UInt64, write: UInt32?) -> UInt32? {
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
            guard step == .held || step == .clear, resetRead == nil, program[programWrites - 1].value == 1,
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
