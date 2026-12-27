func testDCPWakeSequence() throws {
    typealias Wake = VPhoneDCPWakeSequence
    typealias Run = VPhoneDCPSwapTables.Run
    typealias Access = VPhoneDCPPipe.Access
    let initial = Access(window: 1, offset: 0x46030, write: false, value: 0)
    let counts = (tuning: 3, restored: 56)
    let size: UInt32 = 0x0924_0438
    let tuning: [(UInt64, UInt32)] = [(0x40000, 0), (0x40004, 12), (0x40000, 17)]
    let saved = (0 ..< 55).map { (UInt64(0x46100 + 4 * $0), UInt32($0)) }
    func swap(_ kind: VPhoneDCPSwapTables.Kind = .write, bank: Int = 0, offset: UInt64 = 0x46094,
              value: UInt32 = 14) -> Run {
        Run(kind: kind, window: bank, start: offset, firstValue: value, end: offset, lastValue: value)
    }
    func trace(_ step: Wake.Step, last: UInt32 = 0, sizes: [UInt32] = [0, 0x0924_0438]) -> Wake {
        var wake = Wake(step)
        for (offset, value) in tuning { wake.captureTuning(offset, value: value) }
        for (offset, value) in saved { wake.captureProgram(offset, value: value) }
        wake.captureProgram(0x46094, value: last)
        wake.captureProgram(0x48154, value: 1)
        for value in sizes { wake.captureProgram(0xAC01C, value: value) }
        return wake
    }

    var missing = Wake(.restore)
    for (offset, value) in tuning { missing.captureTuning(offset, value: value) }
    try check(!missing.begin(initial, counts: counts, prior: nil))
    var probe = trace(.size)
    try check(probe.access(window: 1, offset: 0x46030, write: nil) == nil)
    try check(!probe.begin(initial, counts: (2, 56), prior: swap()))
    try check(!probe.begin(initial, counts: (3, 55), prior: swap()))
    for bad in [
        Access(window: 0, offset: 0x46030, write: false, value: 0),
        Access(window: 1, offset: 0x46034, write: false, value: 0),
        Access(window: 1, offset: 0x46030, write: true, value: 0),
        Access(window: 1, offset: 0x46030, write: false, value: 1),
    ] { try check(!probe.begin(bad, counts: counts, prior: swap())) }
    var extended = swap()
    extended.end += 4
    var different = swap()
    different.lastValue = 3
    let invalid: [Run?] = [nil, swap(.zero), swap(.postIndex), swap(bank: 1), swap(offset: 0x46090),
                           swap(value: 13), extended, different]
    for bad in invalid { try check(!probe.begin(initial, counts: counts, prior: bad)) }
    for var bad in [trace(.swap, last: 14), trace(.size, sizes: [size]), trace(.size, sizes: [size, 0]),
                    trace(.size, sizes: [0, 0]), trace(.size, sizes: [0, size, size])] {
        try check(!bad.begin(initial, counts: counts, prior: swap()))
    }
    try check(!probe.started && probe.accessCount == 0)

    func acdTrace(_ step: Wake.Step, first: UInt64 = 0xACD38, initial: UInt32 = 0,
                  second: UInt64? = 0xACD7C, next: UInt32 = 0) -> Wake {
        var wake = trace(step)
        for i in 59 ..< 93 { wake.captureProgram(0xAC108, value: UInt32(i)) }
        wake.captureProgram(first, value: initial)
        if let second { wake.captureProgram(second, value: next) }
        return wake
    }
    for var bad in [trace(.acd38), acdTrace(.acd38, first: 0xACD3C), acdTrace(.acd38, initial: 2),
                    acdTrace(.acd7c, initial: 2), acdTrace(.acd7c, second: nil),
                    acdTrace(.acd7c, second: 0xACD78), acdTrace(.acd7c, next: 2)] {
        try check(!bad.begin(initial, counts: counts, prior: swap()))
        try check(!bad.started && bad.accessCount == 0)
    }
    let tables = try WakeTableFixture()
    let tableCounts = (tuning.count + VPhoneDCPPowerTable.count, counts.restored)
    var incomplete = acdTrace(.tables)
    try check(!incomplete.begin(initial, counts: counts, prior: swap(), tableReads: tables.reads))
    var wrong = acdTrace(.power)
    tables.capture(in: &wrong, changed: true)
    try check(!wrong.begin(initial, counts: tableCounts, prior: swap(),
                           tableReads: tables.reads, powerTable: tables.power))
    var probeTable = acdTrace(.power)
    tables.capture(in: &probeTable)
    try check(!probeTable.begin(initial, counts: tableCounts, prior: swap(), tableReads: tables.reads))
    var nonzero = tables.reads
    nonzero[3].lastValue = 1
    for bad in [[], Array(tables.reads.dropLast()), Array(tables.reads.reversed()), nonzero] {
        try check(!probeTable.begin(initial, counts: tableCounts, prior: swap(),
                                    tableReads: bad, powerTable: tables.power))
        try check(!probeTable.started && probeTable.tableStores == nil && probeTable.accessCount == 0)
    }
    var missingTiming = acdTrace(.timing)
    tables.capture(in: &missingTiming)
    try check(!missingTiming.begin(initial, counts: tableCounts, prior: swap(),
                                   tableReads: tables.reads, powerTable: tables.power))
    try check(!missingTiming.started && missingTiming.timingReads == nil)
    let runs = tables.timingRuns()
    let log = tables.timingLog
    for i in log.indices {
        let read = log[i]
        for replacement in [Access(window: 1, offset: read.offset, write: false, value: read.value),
                            Access(window: 0, offset: read.offset, write: true, value: read.value),
                            Access(window: 0, offset: read.offset, write: false, value: read.value ^ 1)] {
            var changed = log
            changed[i] = replacement
            try check(!missingTiming.begin(initial, counts: tableCounts, prior: swap(), tableReads: tables.reads,
                                           powerTable: tables.power, programRuns: runs, log: changed))
        }
    }
    for bad in [[], Array(log.dropLast()), Array(log.reversed())] {
        try check(!missingTiming.begin(initial, counts: tableCounts, prior: swap(), tableReads: tables.reads,
                                       powerTable: tables.power, programRuns: runs, log: bad))
    }
    var changedRun = runs
    changedRun[1].lastValue = 0x303
    for bad in [[], Array(runs.dropLast()), Array(runs.reversed()), changedRun, tables.timingRuns(gap: 3)] {
        try check(!missingTiming.begin(initial, counts: tableCounts, prior: swap(), tableReads: tables.reads,
                                       powerTable: tables.power, programRuns: bad, log: log))
    }
    try check(!missingTiming.started && missingTiming.timingReads == nil && missingTiming.accessCount == 0)
    for step in [Wake.Step.read, .writes, .restore, .swap, .program, .size,
                 .acd38, .acd7c, .tables, .power, .held, .clear, .zero, .eight, .timing, .gp13] {
        var wake = step.comparesACD38 ? acdTrace(step) : trace(step)
        if step.comparesTables { tables.capture(in: &wake) }
        try check(wake.begin(initial, counts: step.comparesTables ? tableCounts : counts, prior: swap(),
                             tableReads: tables.reads, powerTable: tables.power, programRuns: runs, log: log))
        try check(wake.timingReads?.count == (step.readsTiming ? 0 : nil))
        try check(!wake.begin(initial, counts: counts, prior: swap()))
        wake.captureTuning(0x40004, value: 99)
        wake.captureProgram(0x48154, value: 1)
        try check(wake.access(window: 0, offset: 0x46030, write: nil) == nil)
        try check(wake.access(window: 1, offset: 0x46030, write: 0) == nil)
        try check(wake.accessCount == 0 && wake.read == nil)
        try check(wake.access(window: 1, offset: 0x46030, write: nil) == 0)
        try check(wake.access(window: 1, offset: 0x46030, write: nil) == nil)
        try check(wake.accessCount == 1 && wake.read == 0)
        if step == .read {
            try check(wake.access(window: 1, offset: 0x40000, write: 0) == nil)
            continue
        }
        try check(wake.access(window: 1, offset: 0x40000, write: 17) == nil)
        for (offset, value) in tuning {
            try check(wake.access(window: 1, offset: offset, write: value ^ 1) == nil)
            try check(wake.access(window: 0, offset: offset, write: value) == nil)
            try check(wake.access(window: 1, offset: offset + 4, write: value) == nil)
            try check(wake.access(window: 1, offset: offset, write: value) == value)
        }
        try check(wake.writes == 3 && wake.accessCount == 4)
        if step.comparesTables {
            for i in 0 ..< VPhoneDCPPowerTable.count {
                let value = tables.word(i, last: true)
                try check(wake.access(window: 1, offset: tables.offset(i), write: value) == value)
            }
        }
        if step == .writes {
            try check(wake.access(window: 1, offset: 0x46100, write: 0) == nil)
            continue
        }
        for (offset, value) in saved {
            try check(wake.access(window: 1, offset: offset, write: value) == value)
        }
        let last: UInt32 = step == .restore ? 0 : 14
        try check(wake.access(window: 0, offset: 0x46094, write: last) == nil)
        try check(wake.access(window: 1, offset: 0x46094, write: last ^ 14) == nil)
        try check(wake.programWrites == 55 && wake.swapWord == nil)
        try check(wake.access(window: 1, offset: 0x46094, write: last) == last)
        try check(wake.swapWord == (step == .restore ? nil : 14))
        if step == .restore || step == .swap {
            try check(wake.access(window: 1, offset: 0x48154, write: 1) == nil)
            continue
        }
        try check(wake.access(window: 1, offset: 0x46040, write: nil) == nil)
        try check(wake.access(window: 1, offset: 0x48154, write: 1) == 1)
        let firstSize: UInt32 = step == .program ? 0 : size
        try check(wake.access(window: 1, offset: 0xAC01C, write: firstSize ^ size) == nil)
        try check(wake.sizeWord == nil && wake.programWrites == 57)
        try check(wake.access(window: 1, offset: 0xAC01C, write: firstSize) == firstSize)
        try check(wake.sizeWord == (step == .program ? nil : size))
        try check(wake.access(window: 1, offset: 0xAC01C, write: 0) == nil)
        try check(wake.access(window: 1, offset: 0xAC01C, write: size) == size)
        try check(wake.access(window: 1, offset: 0x48154, write: 1) == nil)
        try check(wake.accessCount == 60 + wake.writes && wake.programWrites == 59)
        if step.comparesACD38 {
            for i in 59 ..< 93 {
                try check(wake.access(window: 1, offset: 0xAC108, write: UInt32(i)) == UInt32(i))
            }
            try check(wake.access(window: 0, offset: 0xACD38, write: 2) == nil)
            try check(wake.access(window: 1, offset: 0xACD38, write: nil) == nil)
            try check(wake.access(window: 1, offset: 0xACD38, write: 0) == nil)
            try check(wake.access(window: 1, offset: 0xACD38, write: 3) == nil)
            try check(wake.programWrites == 93 && wake.acd38 == nil)
            try check(wake.access(window: 1, offset: 0xACD38, write: 2) == 2)
            try check(wake.acd38 == 2 && wake.programWrites == 94)
            let next: UInt32 = step == .acd38 ? 0 : 2
            try check(wake.access(window: 0, offset: 0xACD7C, write: next) == nil)
            try check(wake.access(window: 1, offset: 0xACD7C, write: nil) == nil)
            try check(wake.access(window: 1, offset: 0xACD38, write: next) == nil)
            try check(wake.access(window: 1, offset: 0xACD7C, write: next ^ 2) == nil)
            try check(wake.programWrites == 94 && wake.acd7c == nil)
            try check(wake.access(window: 1, offset: 0xACD7C, write: next) == next)
            try check(wake.programWrites == 95 && wake.acd7c == (step == .acd38 ? nil : 2))
            try check(wake.access(window: 1, offset: 0xACD7C, write: next) == nil)
            try check(wake.access(window: 1, offset: 0x48154, write: 1) == nil)
            if step.comparesTables { try tables.checkStores(&wake) }
        }
    }
}

// The synthetic uploads differ in their middle words. Checking only
// the first and last values would miss a change of source.
private struct WakeTableFixture {
    typealias Power = VPhoneDCPPowerTable
    var reads = [VPhoneDCPTunables.Run]()
    var power = Power(.last, tailZero: true)

    init() throws {
        for base: UInt64 in [0x50000, 0x58000] {
            reads.append(.init(logIndex: 1, accessIndex: reads.count * 2, source: .stored,
                               start: base + 0x24, firstValue: 1, end: base + 0x2C, lastValue: 1))
            reads.append(.init(logIndex: 1, accessIndex: reads.count * 2 + 1, source: .zero,
                               start: base + 0x38, firstValue: 0, end: base + 0x38, lastValue: 0))
        }
        for last in [false, true] {
            for i in 0 ..< Power.count {
                try check(power.store(offset(i), word(i, last: last)))
            }
        }
        for i in 0 ..< Power.count {
            try check(power.read(offset(i)) == word(i, last: true))
        }
        try check(!power.matchesReadback(at: 0, first: 0, last: 0))
        for i in 0 ..< 228 { try check(power.read(0x115E6C + UInt64(4 * i)) == 0) }
        try check(!power.matchesReadback(at: -1, first: 0, last: 0))
        try check(!power.matchesReadback(at: Power.count, first: 0, last: 0))
        try check(!power.matchesReadback(at: 1, first: 2, last: 0x201))
    }

    func offset(_ i: Int) -> UInt64 { Power.base + UInt64(i * 4) }

    func word(_ i: Int, last: Bool) -> UInt32 {
        UInt32(i) + (last && i > 0 && i < Power.count - 1 ? 0x200 : 0)
    }

    let timingLog: [VPhoneDCPPipe.Access] = [
        .init(window: 0, offset: 0x460E4, write: false, value: 8 << 28),
        .init(window: 0, offset: 0x46378, write: false, value: 0),
        .init(window: 0, offset: 0x4637C, write: false, value: 0),
    ]
    func timingRuns(gap: Int = 2) -> [VPhoneDCPTunables.Run] {
        [.init(logIndex: 0, accessIndex: 100, source: nil, start: 0x45864, firstValue: 0xC010_0C08,
               end: 0x45864, lastValue: 0xC010_0C08),
         .init(logIndex: 1, accessIndex: 100 + gap, source: nil, start: 0x461D0, firstValue: 0x202,
               end: 0x461D0, lastValue: 0x202)]
    }

    func capture(in wake: inout VPhoneDCPWakeSequence, changed: Bool = false) {
        for i in 0 ..< Power.count {
            let value = word(i, last: true) ^ (changed && i == Power.count / 2 ? 1 : 0)
            wake.captureTuning(offset(i), value: value)
        }
        for i in 95 ..< 107 { wake.captureProgram(0xAC108, value: UInt32(i)) }
        wake.captureProgram(0x120000, value: 1)
        wake.captureProgram(0x70000, value: 0)
        for last in [false, true] {
            for i in 0 ..< Power.count {
                wake.captureProgram(offset(i), value: word(i, last: last))
            }
        }
        wake.captureProgram(0x184030, value: 1)
        wake.captureProgram(0x187F88, value: 3)
        wake.captureProgram(0x45864, value: 0xC010_0C08)
        wake.captureProgram(0x461D0, value: 0x202)
    }

    func checkStores(_ wake: inout VPhoneDCPWakeSequence) throws {
        for i in 95 ..< 107 {
            try check(wake.access(window: 1, offset: 0xAC108, write: UInt32(i)) == UInt32(i))
        }
        try check(wake.access(window: 1, offset: 0x120000, write: 1) == 1)
        let before = wake.accessCount
        let controls: [(UInt64, UInt32)] = [(0x38, 0), (0x21C, 65536), (0x228, 0), (0x220, 65536),
                                            (0x22C, 0), (0x224, 65536), (0x230, 0)]
        for base: UInt64 in [0x50000, 0x58000] {
            for (address, value) in controls {
                let reg = base + address
                try check(wake.access(window: 1, offset: 0x70000, write: 0) == nil)
                try check(wake.access(window: 0, offset: reg, write: value) == nil)
                try check(wake.access(window: 1, offset: reg, write: nil) == nil)
                try check(wake.access(window: 1, offset: reg, write: value ^ 1) == nil)
                try check(wake.access(window: 1, offset: reg ^ 0x8000, write: value) == nil)
                try check(wake.access(window: 1, offset: reg, write: value) == value)
            }
        }
        try check(wake.accessCount == before + 14 && wake.programWrites == 108 && wake.tableStores?.count == 14)
        try check(wake.access(window: 1, offset: 0x58230, write: 0) == nil)
        try check(wake.access(window: 1, offset: 0x70000, write: 0) == 0)
        for second in [false, true] {
            let useLast = second || wake.step != .tables
            for i in 0 ..< Power.count {
                let value = word(i, last: useLast)
                if i == 1 {
                    try check(wake.access(window: 1, offset: offset(i), write: word(i, last: !useLast)) == nil)
                }
                try check(wake.access(window: 1, offset: offset(i), write: value) == value)
            }
        }
        try check(wake.access(window: 1, offset: 0x184030, write: nil) == nil)
        try check(wake.access(window: 1, offset: 0x184030, write: 1) == 1)
        let count = wake.accessCount
        try check(wake.access(window: 1, offset: 0x187F88, write: 3) == nil)
        try check(wake.access(window: 0, offset: 0x184030, write: nil) == nil)
        try check(wake.access(window: 1, offset: 0x184030, write: 1) == nil)
        let expected: UInt32? = switch wake.step {
        case .held: 1
        case .clear, .zero, .eight, .timing, .gp13: 0
        default: nil
        }
        try check(wake.access(window: 1, offset: 0x184030, write: nil) == expected)
        try check(wake.access(window: 1, offset: 0x184030, write: nil) == nil)
        try check(wake.accessCount == count + (expected == nil ? 0 : 1) && wake.resetRead == expected)
        try check(wake.access(window: 0, offset: 0x460E4, write: nil) == nil)
        try check(wake.access(window: 1, offset: 0x187F88, write: 3) == (expected == 0 ? 3 : nil))
        guard expected == 0 else { return }
        try check(wake.access(window: 1, offset: 0x45864, write: 0xC010_0C08) == 0xC010_0C08)
        try checkTiming(&wake)
    }

    private func checkTiming(_ wake: inout VPhoneDCPWakeSequence) throws {
        let before = wake.accessCount
        try check(wake.access(window: 1, offset: 0x461D0, write: 0x202) == nil)
        try check(wake.access(window: 0, offset: 0x46378, write: nil) == nil)
        try check(wake.access(window: 1, offset: 0x460E4, write: nil) == nil)
        try check(wake.access(window: 0, offset: 0x460E4, write: 0) == nil)
        let value: UInt32? = wake.step.readsTiming ? (wake.step == .zero ? 0 : 8 << 28) : nil
        try check(wake.access(window: 0, offset: 0x460E4, write: nil) == value)
        try check(wake.access(window: 0, offset: 0x460E4, write: nil) == nil)
        try check(wake.access(window: 0, offset: 0x46378, write: nil) == nil)
        try check(wake.accessCount == before + (value == nil ? 0 : 1))
        try check(wake.timingReads?.first?.value == value)
        try check(wake.access(window: 1, offset: 0x461D0, write: 0x303) == nil)
        try check(wake.access(window: 0, offset: 0x461D0, write: 0x202) == nil)
        let accepted = value == 8 << 28
        try check(wake.access(window: 1, offset: 0x461D0, write: 0x202) == (accepted ? 0x202 : nil))
        try check(wake.access(window: 1, offset: 0x461D0, write: 0x202) == nil)
        try check(wake.access(window: 0, offset: 0x4637C, write: nil) == nil)
        let next = wake.accessCount
        let readsTail = wake.step == .timing || wake.step == .gp13
        for offset: UInt64 in [0x46378, 0x4637C] {
            try check(wake.access(window: 1, offset: 0x48000, write: 0) == nil)
            try check(wake.access(window: 1, offset: offset, write: nil) == nil)
            try check(wake.access(window: 0, offset: offset, write: 0) == nil)
            try check(wake.access(window: 0, offset: offset, write: nil) == (readsTail ? 0 : nil))
            try check(wake.access(window: 0, offset: offset, write: nil) == nil)
        }
        let end = next + (readsTail ? 2 : 0)
        try check(wake.accessCount == end && wake.afterTiming == nil)
        try check(!wake.beginMode(.bothZero))
        try check(wake.access(window: 0, offset: 0x48000, write: 0) == nil)
        try check(wake.access(window: 1, offset: 0x48004, write: 0) == nil)
        try check(wake.access(window: 1, offset: 0x48000, write: 1) == nil)
        try check(wake.access(window: 1, offset: 0x48000, write: nil) == nil)
        try check(wake.access(window: 1, offset: 0x48000, write: 0) == (wake.step == .gp13 ? 0 : nil))
        try check(wake.access(window: 1, offset: 0x48000, write: nil) == nil)
        try check(wake.access(window: 1, offset: 0x48000, write: 0) == nil)
        try check(wake.accessCount == end + (wake.step == .gp13 ? 1 : 0))
        try check(wake.afterTiming?.offset == (wake.step == .gp13 ? 0x48000 : nil))
        if wake.step == .gp13 { try checkMode(wake) }
    }

    private func checkMode(_ source: VPhoneDCPWakeSequence) throws {
        let accesses: [(Int, UInt64, UInt32?)] = [
            (1, 0x48024, 0x2000_C000), (1, 0x4892C, 0x40), (1, 0x4892C, 0x51),
            (1, 0x48024, 0x2000_8000), (0, 0x489B8, nil), (0, 0x4803C, nil),
        ]
        for (input, count): (VPhoneDCPWakeSequence.Mode, Int) in [(.writes, 4), (.firstZero, 5), (.bothZero, 6)] {
            var trial = source
            try check(trial.access(window: 1, offset: 0x48024, write: 0x2000_C000) == nil)
            try check(trial.beginMode(input) && !trial.beginMode(.bothZero) && !trial.modeComplete)
            for (index, (bank, offset, word)) in accesses.enumerated() {
                try check(trial.access(window: 1 - bank, offset: offset, write: word) == nil)
                try check(trial.access(window: bank, offset: offset + 4, write: word) == nil)
                try check(trial.access(window: bank, offset: offset, write: word == nil ? 0 : nil) == nil)
                if let word {
                    try check(trial.access(window: bank, offset: offset, write: word ^ 1) == nil)
                    if index == 1 { try check(trial.access(window: 1, offset: offset, write: 0x51) == nil) }
                }
                try check(trial.modeAccesses?.count == min(index, count))
                try check(trial.access(window: bank, offset: offset, write: word) == (index < count ? word ?? 0 : nil))
                try check(trial.access(window: bank, offset: offset, write: word) == nil)
            }
            try check(trial.accessCount == source.accessCount + count && trial.modeComplete == (count == 6))
            try check(!trial.beginMode(input) && source.modeAccesses == nil)
        }
    }
}
