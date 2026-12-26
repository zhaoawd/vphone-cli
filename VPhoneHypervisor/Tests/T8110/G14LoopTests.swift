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
    let linked = try VPhoneG14Loop(board: board, compute: scaleCode, draw: program, count: 3,
                                   background: fill, doubleBuffered: true, linkedVDM: true)
    try check(linked.writablePages == dual.writablePages && linked.descriptor == dual.descriptor)
    func command(_ input: VPhoneG14Loop, links: Bool) throws -> Data {
        let memory = input.memory
        let trace = memory.trace
        let app = VPhoneDMA(memory.ram, .uat(contexts: trace.contexts, context: trace.context))
        let vdm = try memory.inspectGraphics(reservingComputeSlot: true).commands
        let reader = VPhoneAGXCommandMemory(app)
        let bytes = try VPhoneG14VDM.command(at: vdm.address, length: vdm.length, read: reader.read)
        let pages = reader.mappings.flatMap { $0.ranges }
        try check(pages.count == (links ? 3 : 1))
        for page in pages { try check(!input.writablePages.contains(page.lowerBound)) }
        if links {
            for address: UInt64 in [0xF8_0000, 0xFA_0000] {
                try rejects { _ = try app.mapping(at: address, count: 4, write: true) }
            }
        }
        return bytes
    }
    try check(try command(linked, links: true) == command(dual, links: false))
    let memory = stream.memory
    let trace = memory.trace
    let work = try memory.inspectGraphics(reservingComputeSlot: true)
    let descriptor = stream.descriptor
    try check(descriptor.count == 120 + 64 * 36 && descriptor.u64(0) == 260 && descriptor.u64(112) == 0)
    try check(stream.writablePages.count == 7 && Set(stream.writablePages).count == 7)
    let cpu = VPhoneDMA(memory.ram, .uat(contexts: trace.contexts, context: 2))
    let fw = VPhoneDMA(memory.ram, .uat(contexts: trace.contexts, context: 0))
    let positions = try cpu.capture(at: work.commands.address + 0x800, count: 144)
    try check(positions.ranges[0].lowerBound == descriptor.u64(104))
    for i in 0 ..< 9 {
        try check(positions.data.u32(i * 16) == descriptor.u32(120 + 4 * i))
    }
    for index in 0 ..< 64 {
        let row = 120 + 36 * index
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
    for overlay in [false, true] {
        let generated = try VPhoneG14Loop(board: board, compute: scaleCode, draw: program, count: 260,
                                         background: overlay ? fill : nil, doubleBuffered: overlay, computedVertices: true)
        let frame = generated.memory
        let app = VPhoneDMA(frame.ram, .uat(contexts: frame.trace.contexts, context: frame.trace.context))
        let vdm = try frame.inspectGraphics(reservingComputeSlot: true).commands
        let triangles = vdm.address + (overlay ? 0x4000 : 0)
        let pointer = generated.descriptor.u64(104)
        let output = generated.descriptor.u64(112)
        try check(generated.descriptor.count == 120 && output == 0xDC_C000)
        try check(generated.writablePages.count == 7 && generated.writablePages.contains(pointer))
        for page: UInt64 in [vdm.address, triangles, 0xDC_8000, output] {
            try check(!generated.writablePages.contains(frame.trace.ramBase + page))
        }
        let uniform = try app.capture(at: triangles + 0x200, count: 8).data.u64(0)
        let table = try app.capture(at: uniform >> 24, count: 16)
        try check(table.ranges[0].lowerBound == pointer && table.data.u64(0) == output)
        try check(table.data.u64(8) == triangles + 0x900)
        try check(try app.capture(at: triangles + 0x800, count: 144).data == Data(count: 144))
        try rejects { _ = try app.destination(at: uniform >> 24, count: 16) }
        try frame.configureDisplay()
        let reports = try frame.runCompute { code, input, count in
            (try VPhoneAGXComputeProgram(code: code).evaluate(input, threads: count), false)
        }
        try check(reports.map(\.threads) == [16384, 576])
        let points = try app.capture(at: output, count: 64 * 144).data
        for phase in 0 ..< 64 {
            for i in 0 ..< 9 {
                let start = phase * 144 + i * 16
                try check(points.u32(start) == descriptor.u32(120 + phase * 36 + i * 4))
                try check(points[start + 4 ..< start + 16] == positions.data[i * 16 + 4 ..< i * 16 + 16])
            }
        }
    }
    print("Verified 64 CDM motion phases, a separate binding table and read-only vertex and command pages")
    print("Verified cyclic TA, 3D and event ring inputs for 260 frames")
    try testG14FrameCompute(board, program, fill)
}
