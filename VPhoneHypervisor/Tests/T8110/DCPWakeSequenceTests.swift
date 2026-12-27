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

    for step in [Wake.Step.read, .writes, .restore, .swap, .program, .size] {
        var wake = trace(step)
        try check(wake.begin(initial, counts: counts, prior: swap()))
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
        let firstSize: UInt32 = step == .size ? size : 0
        try check(wake.access(window: 1, offset: 0xAC01C, write: firstSize ^ size) == nil)
        try check(wake.sizeWord == nil && wake.programWrites == 57)
        try check(wake.access(window: 1, offset: 0xAC01C, write: firstSize) == firstSize)
        try check(wake.sizeWord == (step == .size ? size : nil))
        try check(wake.access(window: 1, offset: 0xAC01C, write: 0) == nil)
        try check(wake.access(window: 1, offset: 0xAC01C, write: size) == size)
        try check(wake.access(window: 1, offset: 0x48154, write: 1) == nil)
        try check(wake.accessCount == 63 && wake.programWrites == 59)
    }
}
