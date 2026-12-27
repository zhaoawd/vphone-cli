import Foundation

private func jump(_ target: UInt64, flags: UInt32 = 0) -> Data {
    var data = Data(count: 8)
    data.putLE(UInt32(4 << 29) | flags | UInt32(target >> 32), at: 0)
    data.putLE(UInt32(truncatingIfNeeded: target), at: 4)
    return data
}

/// Each fragment is its entire readable extent. Reading any padding
/// beyond a jump or interpreting a pointer as a byte offset fails.
func testVDMLinks(_ command: Data) throws {
    let root: UInt64 = 0x1000, middle: UInt64 = 0x81_0000_1000, tail: UInt64 = 0x8000
    func resolve(_ pieces: [UInt64: Data], declared: Int? = nil) throws -> Data {
        // Prefer the most specific start in the overlap rejection case.
        let ordered = pieces.sorted { $0.key > $1.key }
        return try VPhoneG14VDM.command(at: root, length: declared) { address, count in
            for (base, data) in ordered where address >= base && address - base < data.count {
                let index = Int(address - base)
                guard count > 0, count <= data.count - index else { throw VPhoneT8110Error("Truncated VDM link fragment") }
                return data.dropFirst(index).prefix(count)
            }
            throw VPhoneT8110Error("No VDM link fragment")
        }
    }
    try check(command.count == 104)
    // A call can enclose any nonempty sequence of full records, including
    // the initial PPP state. The terminator must remain in the caller.
    let call = jump(middle, flags: 1 << 28)
    var resume = Data(count: 4)
    resume.putLE(UInt32(1 << 29 | 1 << 27), at: 0)
    let boundaries = [0, 8, 24, 40, 56, 72]
    for start in boundaries {
        for end in boundaries where end > start {
            let caller = Data(command.prefix(start)) + call + command.dropFirst(end)
            let substream = command.subdata(in: start ..< end) + resume
            let pieces = [root: caller, middle: substream]
            try check(try resolve(pieces) == command)
            try check(try resolve(pieces, declared: command.count) == command)
            try rejects { _ = try resolve(pieces, declared: command.count + 4) }
            try rejects { _ = try resolve(pieces, declared: command.count - 4) }
        }
    }
    // A jump inside a call must leave its return address intact.
    let caller = Data(command.prefix(24)) + call + command.dropFirst(40)
    let draw = command.subdata(in: 24 ..< 40)
    try check(try resolve([root: caller, middle: jump(tail), tail: draw + resume]) == command)
    let pair = Data(command.prefix(24)) + call + jump(tail, flags: 1 << 28) + command.dropFirst(56)
    try check(try resolve([root: pair, middle: draw + resume, tail: command.subdata(in: 40 ..< 56) + resume]) == command)
    var invalid = resume
    invalid[0] |= 8 // cache invalidation is outside the return-only profile
    for bad in [resume, draw, draw + resume.prefix(3), draw + invalid, draw + jump(root + 32)] {
        try rejects { _ = try resolve([root: caller, middle: bad]) }
    }
    try rejects { _ = try resolve([root: resume + command]) }
    try rejects { _ = try resolve([root: Data(command.prefix(24)) + resume + command.dropFirst(24)]) }
    try rejects { _ = try resolve([root: caller, middle: jump(tail, flags: 1 << 28) + resume, tail: draw + resume]) }
    try rejects { _ = try resolve([root: caller, middle: draw + command.suffix(32)]) }
    try rejects { _ = try resolve([root: caller.prefix(32), middle: draw + resume]) }
    try rejects { _ = try resolve([root: pair, middle: draw + resume, tail: jump(middle)]) }
    let edge: UInt64 = 1 << 40
    func nearLimit(_ target: UInt64) throws -> Data {
        let prefix = Data(command.prefix(24)) + jump(target, flags: 1 << 28)
        return try resolve([root: prefix + command.dropFirst(40), target: draw + resume])
    }
    try check(try nearLimit(edge - 24) == command)
    try rejects { _ = try nearLimit(edge - 16) }
    for length in [Int.min, -1, 0, 65, 105, 452, Int.max] {
        try rejects { _ = try resolve([root: command], declared: length) }
    }
    for split in boundaries {
        let parts = [root: Data(command.prefix(split)) + jump(middle), middle: jump(tail), tail: command.dropFirst(split)]
        try check(try resolve(parts) == command)
        try check(try resolve(parts, declared: command.count) == command)
        try rejects { _ = try resolve(parts, declared: command.count - 4) }
        try rejects { _ = try resolve(parts, declared: command.count + 4) }
    }
    let prefix = Data(command.prefix(40)), rest = Data(command.dropFirst(40))
    for flags: UInt32 in [0x100, 1 << 17, 1 << 27, 1 << 28] {
        try rejects { _ = try resolve([root: prefix + jump(tail, flags: flags), tail: rest]) }
    }
    for bad in [0, tail + 2, root, root + 8, root + 40, root + 44] {
        try rejects { _ = try resolve([root: prefix + jump(bad), tail: rest, 0: rest]) }
    }
    try rejects { _ = try resolve([root: prefix + jump(middle), middle: jump(root + 40)]) }
    try rejects { _ = try resolve([root: prefix + jump(tail).prefix(7), tail: rest]) }
    try rejects { _ = try resolve([root: prefix + jump(tail), tail: rest.dropLast()]) }
    try rejects { _ = try resolve([root: prefix + jump(tail), tail: jump(middle), middle: jump(tail)]) }
    try rejects { _ = try resolve([root: prefix + jump((1 << 40) - 8), (1 << 40) - 8: rest]) }
    // A target can start before, then run into a previously consumed link.
    try rejects { _ = try resolve([root: jump(root - 8), root - 8: command]) }
    var many = [UInt64: Data]()
    for i in 0 ..< 8 { many[root + UInt64(i * 16)] = jump(root + UInt64((i + 1) * 16)) }
    many[root + 128] = command
    try check(try resolve(many) == command)
    many[root + 128] = jump(tail)
    many[tail] = command
    try rejects { _ = try resolve(many) }
    // A return does not consume an extra link. A ninth link is still excessive.
    many[root + 112] = caller
    many[middle] = draw + resume
    many[root + 128] = nil
    try check(try resolve(many) == command)
    many[middle] = jump(tail)
    many[tail] = draw + resume
    try rejects { _ = try resolve(many) }
}

/// A gap separates the link from its target. The restart case splits
/// the link itself. For calls, put only the return on a fourth page.
func testVDMJumpPages(_ board: VPhoneD16Board, base: VPhoneFrameTrace, program: VPhoneAGXRenderProgram) throws {
    let page = UInt64(VPhoneDeviceRAM.pageSize), source: UInt64 = 0xF8_0000
    let target = source + 3 * page
    let pte = base.contexts + 3 * page + (source / page) * 8
    let first = base.ramBase + 0xFC_8000, low = base.ramBase + 0xFC_4000, last = base.ramBase + 0xFC_0000
    let returnPage = base.ramBase + 0xFB_C000
    let flags: UInt64 = 0x00E0_0000_0000_0443
    enum Variant {
        case valid, loop, absent, absentLow, header, pointer, payload, remap
        case absentReturn, returnWord, returnRemap, continuation
    }
    var jumps = 0, calls = 0
    for (shape, split, body): (VPhoneG14Geometry, Int, Int) in [
        (.multi, 40, 0), (.restart32, 52, 0), (.multi, 40, 24), (.restart32, 28, 24),
    ] {
        let trace = try base.withGeometry(program, textureLayout: .gpu, shape: shape).withGraphicsQueues()
        let crosses = split % 8 != 0
        let called = body != 0
        let offset = called ? page - UInt64(body) : 0
        let continuation = low + (crosses ? 4 : 0)
        var variants: [Variant] = [.valid, .loop, .absent, .header, .pointer, .payload, .remap]
        if crosses || called { variants.append(.absentLow) }
        if called { variants += [.absentReturn, .returnWord, .returnRemap, .continuation] }
        func prepare(_ memory: VPhoneFrameMemory) throws {
            try memory.configureDisplay()
            _ = try memory.runCompute { code, input, count in
                (try VPhoneAGXComputeProgram(code: code).evaluate(input, threads: count), false)
            }
        }
        let control = try VPhoneFrameMemory(trace, board: board)
        try prepare(control)
        let reference = try control.prepare().input.reference()
        for variant in variants {
            let frame = try VPhoneFrameMemory(trace, board: board)
            let app = VPhoneDMA(frame.ram, .uat(contexts: trace.contexts, context: trace.context))
            let fw = VPhoneDMA(frame.ram, .uat(contexts: trace.contexts, context: 0))
            let job = try frame.inspectGraphics(reservingComputeSlot: true)
            let original = try app.capture(at: job.commands.address, count: job.commands.length).data
            let size = UInt64(split + (crosses ? 4 : 8))
            let address = source + page - size
            let link = jump(variant == .loop ? address : target + offset, flags: called ? 1 << 28 : 0)
            let branch = first + page - size + UInt64(split)
            let pointer = crosses ? low : branch + 4
            for i in 0 ..< 5 { try check(try frame.ram.word(at: pte + UInt64(i * 8)) == 0) }
            try frame.ram.storeWord(first | flags, at: pte)
            if (crosses || called) && variant != .absentLow { try frame.ram.storeWord(low | flags, at: pte + 8) }
            if variant != .absent { try frame.ram.storeWord(last | flags, at: pte + 24) }
            try frame.ram.store(original.prefix(split), at: first + page - size)
            try frame.ram.store(link.prefix(4), at: branch)
            try frame.ram.store(link.suffix(4), at: pointer)
            if called {
                if variant != .absentReturn { try frame.ram.storeWord(returnPage | flags, at: pte + 32) }
                try frame.ram.store(original.subdata(in: split ..< split + body), at: last + offset)
                try frame.ram.storeWord(1 << 29 | 1 << 27, at: returnPage)
                try frame.ram.store(original.dropFirst(split + body), at: continuation)
                calls += 1
            } else {
                try frame.ram.store(original.dropFirst(split), at: last)
                jumps += 1
            }
            var field = Data(count: 8)
            field.putLE(address, at: 0)
            try fw.destination(at: job.tiler.workAddress + 0xB0, count: 8).commit(field)
            try prepare(frame)
            let output = try app.capture(at: trace.target.address, count: trace.target.byteCount())
            let event = try fw.capture(at: job.eventMessage, count: 56)
            if [.loop, .absent, .absentLow, .absentReturn].contains(variant) {
                try rejects { _ = try frame.inspectGraphics() }
                try rejects { _ = try frame.prepare() }
            } else {
                let commands = try frame.inspectGraphics().commands
                try check(commands.address == address && commands.length == original.count)
                let pending = try frame.prepare()
                if variant == .valid {
                    let pixels = pending.input.reference()
                    try check(pixels == reference)
                    try check(try frame.publish(pending, bytes: pixels) == pixels)
                    try check(frame.graphicsCompletion?.map(\.event) == [17, 73])
                    continue
                }
                switch variant {
                case .header: try frame.ram.store(Data([link[0] ^ 1]), at: branch)
                case .pointer: try frame.ram.store(Data([link[4] ^ 8]), at: pointer)
                case .payload: try frame.ram.store(Data([original[split] ^ 1]), at: last + offset)
                case .remap: try frame.ram.storeWord(first | flags, at: pte + 24)
                case .returnWord: try frame.ram.store(Data([8]), at: returnPage)
                case .returnRemap: try frame.ram.storeWord(first | flags, at: pte + 32)
                case .continuation: try frame.ram.store(Data([original[split + body] ^ 1]), at: continuation)
                default: throw TestFailure("Expected linked stream mutation")
                }
                try rejects { try frame.commit(pending, bytes: reference) }
            }
            // The remap also invalidates the old output translation.
            // Walk it again to check the addresses and bytes independently.
            let after = try app.capture(at: trace.target.address, count: output.data.count)
            let message = try fw.capture(at: job.eventMessage, count: event.data.count)
            try check(after.ranges == output.ranges && after.data == output.data)
            try check(message.ranges == event.ranges && message.data == event.data)
            try check(try fw.capture(at: job.tiler.stamp, count: 4).data.u32(0) == 0x200)
            try check(try fw.capture(at: job.render.stamp, count: 4).data.u32(0) == 0x300)
            try check(try fw.capture(at: job.eventState + 32, count: 4).data.u32(0) == 0)
            try check(frame.graphicsCompletion == nil)
        }
    }
    try check(jumps == 15 && calls == 24)
    print("Verified \(jumps) linked VDM cases and \(calls) calls across sparse UAT pages, including split links and stale returns")
}
