import Foundation

func testG14Loop(_ board: VPhoneD16Board) throws {
    let program = try VPhoneAGXRenderProgram(vertex: uvVertex, fragment: textureFragment)
    func loop(_ count: Int) throws -> VPhoneG14Loop {
        try VPhoneG14Loop(board: board, compute: scaleCode, draw: program, count: count)
    }
    try rejects { _ = try loop(1) }
    try rejects { _ = try loop(1025) }
    let stream = try loop(260)
    try check(stream.drawsPerFrame == 1)
    let fill = try VPhoneAGXRenderProgram(vertex: colorVertex, fragment: colorFragment)
    try rejects { _ = try VPhoneG14Loop(board: board, compute: scaleCode, draw: program, count: 2, background: program) }
    let paired = try VPhoneG14Loop(board: board, compute: scaleCode, draw: program, count: 260, background: fill)
    let commands = try paired.memory.inspectGraphics(reservingComputeSlot: true).commands
    try check(paired.drawsPerFrame == 2 && commands.length == 184 && paired.writablePages.count == 7)
    let base = paired.memory.trace.ramBase + commands.address
    try check(!paired.writablePages.contains(base))
    try check(paired.writablePages.contains(base + 0x4000) && paired.descriptor.u64(104) == base + 0x4800)
    try check(paired.descriptor.suffix(64 * 36) == stream.descriptor.suffix(64 * 36))
    let dual = try VPhoneG14Loop(board: board, compute: scaleCode, draw: program, count: 3,
                                 background: fill, doubleBuffered: true)
    try check(dual.memory.buffers.map(\.displayAddress) == [0x1_0000, 0x101_0000])
    try check(dual.writablePages == paired.writablePages && dual.memory.buffers.count == 2)
    try check(dual.descriptor.dropFirst(8) == paired.descriptor.dropFirst(8))
    let memory = stream.memory
    let trace = memory.trace
    let work = try memory.inspectGraphics(reservingComputeSlot: true)
    let descriptor = stream.descriptor
    try check(descriptor.count == 112 + 64 * 36 && descriptor.u64(0) == 260)
    try check(stream.writablePages.count == 7 && Set(stream.writablePages).count == 7)
    let cpu = VPhoneDMA(memory.ram, .uat(contexts: trace.contexts, context: 2))
    let fw = VPhoneDMA(memory.ram, .uat(contexts: trace.contexts, context: 0))
    let positions = try cpu.capture(at: work.commands.address + 0x800, count: 144)
    try check(positions.ranges[0].lowerBound == descriptor.u64(104))
    for i in 0 ..< 9 {
        try check(positions.data.u32(i * 16) == descriptor.u32(112 + 4 * i))
    }
    for index in 0 ..< 64 {
        let row = 112 + 36 * index
        for i in 0 ..< 9 {
            let x = Float(bitPattern: descriptor.u32(row + 4 * i))
            try check(abs(x) <= 1 && Int(exactly: x * 128) != nil)
        }
    }
    for (i, stage) in [work.tiler, work.render].enumerated() {
        let descriptor = try fw.capture(at: 0x80_0000_8000 + UInt64(i * 16), count: 16).data
        let ring = try fw.capture(at: descriptor.u64(8), count: 256 * 64).data
        let address = ring.u64(4)
        for j in 0 ..< 256 {
            let item = j * 64
            try check(ring.u32(item) == i && ring.u64(item + 4) == address)
            try check(ring.u32(item + 12) == (Int(stage.head) + (j + 1) * (i + 1)) % 4)
            try check(ring.u32(item + 16) == stage.event)
        }
        let queue = try fw.capture(at: address, count: 16).data
        let entries = try fw.capture(at: queue.u64(8), count: 32).data
        for j in 0 ..< 4 {
            try check(entries.u64(8 * j) == (i == 1 && j % 2 == 1 ? work.barrier : stage.workAddress))
        }
    }
    try rejects { try stream.validateCompletion(frame: 1) }
    print("Verified cyclic TA, 3D and event ring inputs for 260 frames")
}
