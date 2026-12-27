/// Save each window 1 word, including intermediate values inside
/// compressed runs. Only the second display power request can consume
/// this trace. The original register state remains available for checks.
struct VPhoneDCPWakeSequence: Encodable {
    enum Step: String, Encodable {
        case read, writes, restore, swap, program, size, acd38, acd7c

        var comparesACD38: Bool { self == .acd38 || self == .acd7c }
        var comparesSize: Bool { self == .size || comparesACD38 }
    }
    let step: Step

    private enum CodingKeys: CodingKey { case step, read, writes, programWrites, swapWord, sizeWord, acd38, acd7c }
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
    var accessCount: Int { (read == nil ? 0 : 1) + writes + programWrites }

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
        case .program, .size, .acd38, .acd7c: break
        }
        program.append(.init(offset: offset, value: value))
    }

    mutating func begin(_ initial: VPhoneDCPPipe.Access, counts: (tuning: Int, restored: Int),
                        prior: VPhoneDCPSwapTables.Run?) -> Bool {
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
        if step == .acd7c {
            guard program.count > 94, program[94].offset == 0xACD7C, program[94].value == 0 else { return false }
        }
        if step.comparesSize {
            let sizes = program.filter { $0.offset == 0xAC01C }
            guard sizes.count == 2, sizes[0].value == 0, sizes[1].value == 0x0924_0438 else { return false }
            priorSize = sizes[1].value
        }
        if step != .restore { priorSwap = prior?.firstValue }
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
        guard program.indices.contains(programWrites) else { return nil }
        let word = program[programWrites]
        guard offset == word.offset else { return nil }
        let swap = programWrites == 55 ? priorSwap : nil
        let size = offset == 0xAC01C && word.value == 0 ? priorSize : nil
        // Compare only the two observed stores. No read or alias is implied.
        let changed: UInt32? = switch programWrites {
        case 93 where step.comparesACD38, 94 where step == .acd7c: 2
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
