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
    for length in [Int.min, -1, 0, 65, 105, 452, Int.max] {
        try rejects { _ = try resolve([root: command], declared: length) }
    }
    for split in [0, 8, 24, 40, 56, 72] {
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
}

/// Split the link itself for a restart draw. A separate unmapped page
/// always separates the jump from its target, even when it straddles pages.
func testVDMJumpPages(_ board: VPhoneD16Board, base: VPhoneFrameTrace, program: VPhoneAGXRenderProgram) throws {
    let page = UInt64(VPhoneDeviceRAM.pageSize), source: UInt64 = 0xF8_0000
    let target = source + 3 * page
    let pte = base.contexts + 3 * page + (source / page) * 8
    let first = base.ramBase + 0xFC_8000, low = base.ramBase + 0xFC_4000, last = base.ramBase + 0xFC_0000
    let flags: UInt64 = 0x00E0_0000_0000_0443
    enum Variant: CaseIterable { case valid, loop, absent, absentLow, header, pointer, payload, remap }
    var trials = 0
    for (shape, split): (VPhoneG14Geometry, Int) in [(.multi, 40), (.restart32, 52)] {
        let trace = try base.withGeometry(program, textureLayout: .gpu, shape: shape).withGraphicsQueues()
        let crosses = split % 8 != 0
        func prepare(_ memory: VPhoneFrameMemory) throws {
            try memory.configureDisplay()
            _ = try memory.runCompute { code, input, count in
                (try VPhoneAGXComputeProgram(code: code).evaluate(input, threads: count), false)
            }
        }
        let control = try VPhoneFrameMemory(trace, board: board)
        try prepare(control)
        let reference = try control.prepare().input.reference()
        for variant in Variant.allCases where crosses || variant != .absentLow {
            let frame = try VPhoneFrameMemory(trace, board: board)
            let app = VPhoneDMA(frame.ram, .uat(contexts: trace.contexts, context: trace.context))
            let fw = VPhoneDMA(frame.ram, .uat(contexts: trace.contexts, context: 0))
            let job = try frame.inspectGraphics(reservingComputeSlot: true)
            let original = try app.capture(at: job.commands.address, count: job.commands.length).data
            let size = UInt64(split + (crosses ? 4 : 8))
            let address = source + page - size
            let link = jump(variant == .loop ? address : target)
            let branch = first + page - size + UInt64(split)
            let pointer = crosses ? low : branch + 4
            for i in 0 ..< 4 { try check(try frame.ram.word(at: pte + UInt64(i * 8)) == 0) }
            try frame.ram.storeWord(first | flags, at: pte)
            if crosses && variant != .absentLow { try frame.ram.storeWord(low | flags, at: pte + 8) }
            if variant != .absent { try frame.ram.storeWord(last | flags, at: pte + 24) }
            try frame.ram.store(original.prefix(split), at: first + page - size)
            try frame.ram.store(link.prefix(4), at: branch)
            try frame.ram.store(link.suffix(4), at: pointer)
            try frame.ram.store(original.dropFirst(split), at: last)
            var field = Data(count: 8)
            field.putLE(address, at: 0)
            try fw.destination(at: job.tiler.workAddress + 0xB0, count: 8).commit(field)
            try prepare(frame)
            let output = try app.capture(at: trace.target.address, count: trace.target.byteCount())
            let event = try fw.capture(at: job.eventMessage, count: 56)
            trials += 1
            if variant == .loop || variant == .absent || variant == .absentLow {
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
                case .payload: try frame.ram.store(Data([original[split] ^ 1]), at: last)
                case .remap: try frame.ram.storeWord(first | flags, at: pte + 24)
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
    try check(trials == 15)
    print("Verified \(trials) linked VDM cases across sparse UAT pages, including split targets and stale submissions")
}
