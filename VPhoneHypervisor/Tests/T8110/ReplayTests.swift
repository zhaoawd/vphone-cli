import Foundation
import IOSurface

extension VPhoneRenderInput {
    var pixels: [Data] { sources.map(\.reference) }

    var passes: [Int: VPhoneAGXRenderPass] {
        var result = [Int: VPhoneAGXRenderPass]()
        for (i, source) in sources.enumerated() {
            if case let .geometry(pass) = source { result[i] = pass }
        }
        return result
    }

    var geometry: [Int: VPhoneAGXMesh] {
        passes.compactMapValues { $0.meshes.count == 1 ? $0.meshes.first : nil }
    }
}

func testFloatLayer() throws {
    let target = VPhoneFrameSurface(address: 0x4000, width: 2, height: 1, stride: 8)
    let source = VPhoneFrameSurface(address: 0x8000, width: 2, height: 1, stride: 36, format: .rgba32Float)
    let layer = VPhoneRenderLayer(source: source, x: 0, y: 0, width: 2, height: 1, opacity: 255, operation: .copy)
    var values: [Float] = [0.25, 0.5, 0.75, 1, 0, 1.25, -0.25, 1, 0]
    let input = try VPhoneRenderInput(target: target, layers: [layer], pixels: [values.withUnsafeBytes { Data($0) }])
    try check(input.reference() == Data([191, 128, 64, 255, 0, 255, 0, 255]))
    values[0] = .nan
    try rejects { _ = try VPhoneRenderInput(target: target, layers: [layer], pixels: [values.withUnsafeBytes { Data($0) }]) }
    var bad = source
    bad.stride = 16
    try rejects { _ = try bad.byteCount() }
    try rejects { _ = try VPhoneRenderInput(target: source, layers: [layer], pixels: [Data(count: 36)]) }
}

func testReplayMemory(_ board: VPhoneD16Board) throws {
    try testDCPHostTiming()
    try testShaderMemory(board)
    try testBootTiming(board)
    let source = try VPhoneFrameTrace.diagnostic(board)
    let data = try JSONEncoder().encode(source)
    let trace = try JSONDecoder().decode(VPhoneFrameTrace.self, from: data)
    try check(trace.origin == .synthetic)
    let memory = try VPhoneFrameMemory(trace, board: board)
    try rejects { _ = try memory.prepare() }
    try memory.configureDisplay()
    let frame = try memory.prepare()
    try check(frame.input.target.width == 1125 && frame.input.target.height == 2436)
    try check(frame.destination.ranges.count > 600)
    let first = frame.destination.ranges[0], second = frame.destination.ranges[1]
    try check(second.upperBound == first.lowerBound)
    let output = Data(repeating: 0xAB, count: try frame.input.target.byteCount())
    let readback = try memory.publish(frame, bytes: output)
    try check(readback == output)
    try rejects { _ = try memory.publish(frame, bytes: output) }
    let pending = try memory.prepare()
    try memory.bus.write(memory.bankBase + 0x80, size: 4, value: 0)
    try rejects { _ = try memory.publish(pending, bytes: output) }
    var stale = trace
    stale.displayAddress += 0x4000
    let other = try VPhoneFrameMemory(stale, board: board)
    try other.configureDisplay()
    try rejects { _ = try other.prepare() }
    var invalid = trace
    invalid.ramSize = Int.max
    try rejects { _ = try VPhoneFrameMemory(invalid, board: board) }
    invalid = trace
    invalid.version += 1
    try rejects { _ = try VPhoneFrameMemory(invalid, board: board) }
}

private func testDCPHostTiming() throws {
    let ms: UInt64 = 1_000_000
    var raw = VPhoneDCPBootCycle.HostTiming(limitMilliseconds: 1000, redraw: false)
    var replay = VPhoneDCPBootCycle.HostTiming(limitMilliseconds: 1000, redraw: true)
    // Seven 26 ms callbacks leave 840 ms of other work at 1022 ms.
    for _ in 0 ..< 7 {
        try raw.recordLayer(26 * ms)
        try replay.recordLayer(26 * ms)
    }
    try check(raw.totalLayerNanoseconds == 182 * ms && raw.creditedNanoseconds == 0)
    try check(raw.deadlineNanoseconds == 1000 * ms)
    try check(replay.deadlineNanoseconds == 1182 * ms)
    try check(try replay.beginLayer(at: 1022 * ms) == 1532 * ms)
    try rejects { _ = try replay.beginLayer(at: 1182 * ms) }
    // Only the measured duration up to one allowance can extend the clock.
    try replay.recordLayer(500 * ms)
    try check(replay.totalLayerNanoseconds == 682 * ms && replay.creditedNanoseconds == 532 * ms)
    try check(replay.deadlineNanoseconds == 1532 * ms)
    try rejects { _ = try replay.beginLayer(at: 1200 * ms) }
    try rejects { try replay.recordLayer(1) }
    try check(replay.layerNanoseconds.count == 8 && replay.deadlineNanoseconds == 1532 * ms)

    // A raw probe keeps the wall limit. A rendered replay can reserve
    // time for waits but must justify it using the final measurements.
    let elapsed: UInt64 = 1_077_408_250, thread: UInt64 = 216_376_291, vcpu: UInt64 = 798_852
    raw.finish(elapsed: elapsed, thread: thread, vcpu: vcpu, runs: 44536)
    try check(!raw.withinBudget && raw.waitCreditNanoseconds == 0)
    var frame = VPhoneDCPBootCycle.HostTiming(limitMilliseconds: 1000, redraw: false, replay: true)
    try check(frame.deadlineNanoseconds == 2000 * ms)
    frame.finish(elapsed: elapsed, thread: thread, vcpu: vcpu, runs: 44536)
    try check(frame.withinBudget && frame.waitCreditNanoseconds == elapsed - thread - vcpu)
    frame.finish(elapsed: 1200 * ms, thread: 999 * ms, vcpu: ms, runs: 1000)
    try check(!frame.withinBudget && frame.waitCreditNanoseconds == 200 * ms)
    frame.finish(elapsed: 2000 * ms, thread: ms, vcpu: ms, runs: 1)
    try check(!frame.withinBudget && frame.waitCreditNanoseconds == 0)
    frame.finish(elapsed: 1500 * ms, thread: .max, vcpu: .max, runs: 1)
    try check(!frame.withinBudget && frame.waitCreditNanoseconds == 0)

    var redraw = VPhoneDCPBootCycle.HostTiming(limitMilliseconds: 1000, redraw: true, replay: true)
    try redraw.recordLayer(500 * ms)
    try check(redraw.deadlineNanoseconds == 2350 * ms)
    redraw.finish(elapsed: 1400 * ms, thread: 400 * ms, vcpu: 2 * ms, runs: 1000)
    try check(redraw.withinBudget && redraw.waitCreditNanoseconds == 498 * ms)
    redraw.finish(elapsed: 2200 * ms, thread: 400 * ms, vcpu: 2 * ms, runs: 1000)
    try check(redraw.withinBudget && redraw.waitCreditNanoseconds == 1000 * ms)
    redraw.finish(elapsed: 900 * ms, thread: 400 * ms, vcpu: 2 * ms, runs: 1000)
    try check(redraw.withinBudget && redraw.waitCreditNanoseconds == 0)

    // Preserve both historical setup failures. The first reached modeReply
    // before the hard stop. The second exceeded the entire reservation.
    frame.finish(elapsed: 1_968_519_125, thread: 1_432_946_500, vcpu: 9_755_232, runs: 46_967)
    try check(!frame.withinBudget && frame.waitCreditNanoseconds == 525_817_393)
    frame.finish(elapsed: 2_004_300_167, thread: 1_454_528_166, vcpu: 9_827_010, runs: 44_853)
    try check(!frame.withinBudget && frame.waitCreditNanoseconds == 0)

    // Stream observations must not participate in replay timing or alter
    // the watchdog. AFK can stop during a layer before the matching reply.
    var stream = VPhoneDCPStreamTiming(limitMilliseconds: 40_900)
    for index in 1 ... 81 {
        stream.layers.record(UInt64(index) * ms)
        if index < 81 { stream.replies.record(ms) }
    }
    try check(stream.layers.count == 81 && stream.layers.totalNanoseconds == 3_321 * ms)
    try check(stream.layers.maximumNanoseconds == 81 * ms && stream.layers.slowestFrame == 81)
    try check(stream.replies.count == 80 && stream.replies.slowestFrame == 1)
    try check(stream.limitMilliseconds == 40_900)
    let overdue = VPhoneDCPStreamTiming.TimerSample(step: .claim, elapsedNanoseconds: 31_000 * ms,
                                                     control: 1, compare: 20, start: 1, now: 23, claims: 9, disables: 8)
    let future = VPhoneDCPStreamTiming.TimerSample(step: .wait, elapsedNanoseconds: 31_001 * ms,
                                                    control: 1, compare: 2, start: .max - 5, now: .max, claims: 9, disables: 9)
    try check(overdue.compareTicksFromStart == 19 && future.compareTicksFromStart == 8)
    try check(overdue.remainingTicks == -3 && future.remainingTicks == 3)
    try check(overdue.claims == 9 && overdue.disables == 8)
}

private func testBootTiming(_ board: VPhoneD16Board) throws {
    func frame(_ width: UInt32, _ height: UInt32, valid: UInt32 = 1) throws -> VPhoneFrameTrace {
        let timing = VPhoneDCPAFK.Timing(valid: valid, width: width, height: height, fpsRaw: 60 << 16, word4: 0, word5: 0)
        return try VPhoneFrameTrace.diagnostic(board, timing: timing)
    }
    try rejects { _ = try frame(1080, 2340, valid: 0) }
    try rejects { _ = try frame(0, 2340) }
    try rejects { _ = try frame(4096, 4096) }
    try rejects { _ = try frame(.max, .max) }
    let trace = try frame(1080, 2340)
    let ordinary = try VPhoneFrameMemory(trace, board: board, reserveDisplayIPC: true)
    try ordinary.configureDisplay()
    let control = try VPhoneDCPDiagnostic(ordinary)
    try control.connect()
    let id = try control.begin()
    try rejects { try control.submit(id) }
    for (valid, width, fps): (UInt32, UInt32, UInt32) in [(0, 1080, 60), (1, 1125, 60), (1, 1080, 0)] {
        let timing = VPhoneDCPAFK.Timing(valid: valid, width: width, height: 2340, fpsRaw: fps << 16, word4: 0, word5: 0)
        try rejects { _ = try VPhoneDCPIOMFB(ordinary, timing: timing) }
    }
    try check(trace.target.width == 1080 && trace.target.height == 2340 && trace.target.stride == 4352)
    try check(trace.layers[0].width == 1080 && trace.layers[0].height == 2340)
    try check(trace.displayAddress == 0x9_0001_0000 && trace.target.address == 0x20_0000)
    let memory = try VPhoneFrameMemory(trace, board: board)
    try memory.configureDisplay()
    let work = try memory.prepare()
    let pages = work.destination.ranges
    try check(pages.count == 622 && pages[1].upperBound == pages[0].lowerBound)
    try check(pages.last?.count == 0x2400)
    var pixels = Data(count: try trace.target.byteCount())
    for i in pages.indices { pixels[i * 0x4000] = UInt8(truncatingIfNeeded: i) }
    pixels[pixels.count - 1] = 0xAB
    try check(try memory.publish(work, bytes: pixels) == pixels)
    try rejects { _ = try VPhoneDCPBootFrame(memory, rendered: pages) }
    try testBootFrameMappings(board, trace, pixels)
    try testBootBufferPair(board, trace, pixels)

    // Same leaf index in another directory must have no mapping.
    var other = trace
    other.displayAddress = 0x1_0000
    let stale = try VPhoneFrameMemory(other, board: board)
    try stale.configureDisplay()
    try rejects { _ = try stale.prepare() }
}

private func testBootBufferPair(_ board: VPhoneD16Board, _ trace: VPhoneFrameTrace, _ pixels: Data) throws {
    func pair(_ source: VPhoneFrameTrace) throws -> VPhoneFrameMemory {
        try VPhoneFrameMemory(source, board: board, reserveDisplayIPC: true, doubleBuffered: true)
    }
    let memory = try pair(trace)
    try memory.configureDisplay()
    try check(memory.buffers.count == 2 && memory.trace.ramSize == 32 << 20)
    let back = memory.buffers[1]
    try check(back.target.address == 0x120_0000 && back.displayAddress == 0x9_0101_0000)
    try rejects { _ = try memory.prepare(buffer: 2) }
    try rejects { _ = try memory.prepare(buffer: -1) }
    let first = try memory.prepare(), second = try memory.prepare(buffer: 1)
    let a = first.destination.ranges, b = second.destination.ranges
    try check(a.count == 622 && b.count == a.count && b.last?.count == 0x2400)
    for (left, right) in zip(a, b) {
        try check(right.lowerBound == left.lowerBound + 0x100_0000 && left.count == right.count)
    }
    var other = pixels
    other[0] ^= 1
    other[other.count - 1] ^= 1
    try check(try memory.publish(first, bytes: pixels) == pixels)
    try check(try memory.publish(second, bytes: other) == other)
    try check(try memory.scanout(expected: a) == pixels)
    try rejects { _ = try memory.scanout(expected: a, buffer: 1) }
    try rejects { _ = try VPhoneDCPBootFrame.bind(memory, buffers: []) }
    try rejects { _ = try VPhoneDCPBootFrame.bind(memory, buffers: [(0, a), (0, a)]) }
    try rejects { _ = try VPhoneDCPBootFrame.bind(memory, buffers: [(0, a), (1, a)]) }
    try rejects { _ = try VPhoneDCPBootFrame.bind(memory, buffers: [(0, a), (1, b), (0, a)]) }
    let frames = try VPhoneDCPBootFrame.bind(memory, buffers: [(1, b), (0, a)])
    try check(frames[0].pages == b && frames[1].pages == a)
    try rejects { _ = try VPhoneDCPBootFrame.bind(memory, buffers: [(0, a), (1, Array(b.dropLast()))]) }
    try rejects { _ = try VPhoneDCPBootFrame.bind(memory, buffers: [(2, b)]) }
    // A rejected second list must not replace the last valid DART table.
    try check(try frames[0].readSubmitted() == other && frames[1].readSubmitted() == pixels)
    // Decode independent firmware-style stores with a reversed buffer order.
    // A correct first address cannot compensate for an incorrect second pair.
    func program(_ primary: UInt64, _ secondary: UInt64, second: Bool) throws -> VPhoneDCPPlane {
        var plane = VPhoneDCPPlane(second: second)
        if !second { try check(plane.store(0x50238, value: 4)) }
        for (offset, value): (UInt64, UInt32) in [
            (0x50030, 4096), (0x51008, 4096), (0x50034, 0x3210), (0x50010, 0), (0x5000C, 0), (0x50008, 0),
            (0x50060, UInt32(truncatingIfNeeded: primary)), (0x50054, UInt32(primary >> 32)),
            (0x51018, UInt32(truncatingIfNeeded: secondary)), (0x5100C, UInt32(secondary >> 32)),
            (0x500B4, 4352), (0x500C0, 0), (0x500CC, 0x0438_0924), (0x500F4, 0), (0x50124, 0x0438_0924),
            (0x500F0, 0x101), (0x50014, 8), (0x50018, 8), (0x5001C, 8), (0x50020, 8), (0x500D8, 0), (0x500DC, 0x0438_0924),
            (0x50154, 0), (0x5015C, 1 << 20), (0x50164, 1 << 20), (0x50174, 0), (0x5017C, 1 << 20), (0x5016C, 1 << 20),
            (0x50158, 0), (0x50160, 1 << 20), (0x50168, 1 << 20), (0x50178, 0), (0x50180, 1 << 20), (0x50170, 1 << 20),
        ] { try check(plane.store(offset, value: value)) }
        try check(plane.complete && !plane.store(0x50170, value: 1 << 20))
        return plane
    }
    let from = frames[0].layer.surface.address, to = frames[1].layer.surface.address
    let front = try program(from, from, second: false), next = try program(to, to, second: true)
    try check(front.writes == 35 && next.writes == 34)
    try check(try frames[0].read(front) == other && frames[1].read(next) == pixels)
    try rejects { _ = try frames[1].read(front) }
    try rejects { _ = try frames[0].read(next) }
    try rejects { _ = try frames[1].read(program(to, from, second: true)) }
    // Re-issue eight frames against an inactive buffer. A bad render,
    // mixed address pair or stale reservation must leave its peer intact.
    func preparedCycle() throws -> (VPhoneFrameMemory, VPhoneDCPBootCycle) {
        let pair = try pair(trace)
        try pair.configureDisplay()
        let slots = try VPhoneDCPBootFrame.bind(pair, buffers: [(1, b), (0, a)])
        try rejects { _ = try VPhoneDCPBootCycle(pair, frames: slots, first: 0) }
        try rejects { _ = try VPhoneDCPBootCycle(memory, frames: slots, first: 1) }
        return (pair, try VPhoneDCPBootCycle(pair, frames: slots, first: 1))
    }
    let (running, cycle) = try preparedCycle()
    let later = try program(from, from, second: true)
    let mixed = try program(from, to, second: true)
    var active: VPhoneDCPPlane?
    for i in 0 ..< 8 {
        let index = (i + 1) % 2, pages = index == 1 ? b : a
        var value = pixels
        value[0] = UInt8(i + 1)
        value[value.count - 1] = UInt8(i + 21)
        let before = try running.scanout(expected: pages, buffer: index)
        var renders = 0
        func submit(_ ordinal: Int, _ slot: Int, _ ranges: [Range<UInt64>], _ plane: VPhoneDCPPlane?, _ output: Data) throws {
            _ = try cycle.submit(ordinal, buffer: slot, pages: ranges, expected: value, previous: plane) {
                renders += 1
                return output
            }
        }
        try rejects { try submit(i + 1, index, pages, active, value) }
        try rejects { try submit(i, 1 - index, pages, active, value) }
        try rejects { try submit(i, index, Array(pages.reversed()), active, value) }
        try rejects { try submit(i, index, pages, mixed, value) }
        try check(renders == 0)
        try rejects { try submit(i, index, pages, active, pixels) }
        try check(renders == 1 && cycle.submitted == i)
        try check(try running.scanout(expected: pages, buffer: index) == before)
        try submit(i, index, pages, active, value)
        try check(try running.scanout(expected: pages, buffer: index) == value)
        try check(cycle.submitted == i + 1 && cycle.checked == i)
        active = index == 0 ? next : (i == 0 ? front : later)
        try rejects { try cycle.finish(mixed) }
    }
    try rejects { _ = try cycle.submit(8, buffer: 1, pages: b, expected: pixels, previous: next) { pixels } }
    try cycle.finish(next)
    try check(cycle.checked == 8)
    try rejects { try cycle.finish(next) }
    for ranges in [a, b] {
        let (stale, pending) = try preparedCycle()
        _ = try pending.submit(0, buffer: 1, pages: b, expected: pixels, previous: nil) { pixels }
        let before = try stale.scanout(expected: a, buffer: 0)
        try rejects {
            _ = try pending.submit(1, buffer: 0, pages: a, expected: other, previous: front) {
                let address = ranges.last!.lowerBound
                try stale.ram.store(stale.ram.copy(at: address, count: 1), at: address)
                return other
            }
        }
        try check(pending.submitted == 1 && pending.checked == 0)
        try check(try stale.scanout(expected: a, buffer: 0) == before)
    }
    print("Verified eight alternating UAT redraws, DCP plane readback and stale-buffer rejection")
    let dcp = try memory.bus.client(mapper: "mapper-dcp", bank: 0, ram: memory.ram)
    try rejects { _ = try dcp.mapping(at: back.displayAddress, count: 4, write: true) }
    try rejects { _ = try dcp.mapping(at: back.displayAddress - 4, count: 4) }
    try memory.ram.store(Data([1]), at: b[0].lowerBound)
    try rejects { try frames[0].validate() }
    try rejects { _ = try frames[0].read(front) }
    try check(try frames[1].read(next) == pixels)
    try frames[1].validate()
    let pte = 3 * 0x4000 + Int(back.target.address >> 14) * 8
    let leaf = 5 * 0x4000 + Int(back.displayAddress >> 14 & 2047) * 8
    for offset in [pte, leaf] {
        var occupied = trace
        guard let i = occupied.regions.firstIndex(where: { $0.address == trace.contexts }) else {
            throw TestFailure("No diagnostic page tables")
        }
        var bytes = occupied.regions[i].data
        bytes.putLE(UInt64(1), at: offset)
        occupied.regions[i] = .init(address: trace.contexts, data: bytes)
        try rejects { _ = try pair(occupied) }
    }
    // Make both back-buffer translations agree on one front-buffer page.
    try memory.ram.storeWord(a[0].lowerBound | 0x00E0_0000_0000_0403, at: trace.contexts + UInt64(pte))
    try memory.ram.storeWord(a[0].lowerBound >> 4 | 0x000F_FF00_0000_0005, at: trace.contexts + UInt64(leaf))
    var alias = b
    alias[0] = a[0]
    try rejects { _ = try memory.prepare(buffer: 1) }
    try rejects { _ = try VPhoneDCPBootFrame.bind(memory, buffers: [(0, a), (1, alias)]) }
    print("Verified independent G14P targets, reversed DCP submission order and rejected shared pages")
}

private func testBootFrameMappings(_ board: VPhoneD16Board, _ trace: VPhoneFrameTrace, _ pixels: Data) throws {
    let memory = try VPhoneFrameMemory(trace, board: board, reserveDisplayIPC: true)
    try memory.configureDisplay()
    let work = try memory.prepare()
    try memory.commit(work, bytes: pixels)
    let pages = work.destination.ranges
    func bind() throws -> VPhoneDCPBootFrame { try VPhoneDCPBootFrame(memory, rendered: pages) }
    let dcp = try memory.bus.client(mapper: "mapper-dcp", bank: 0, ram: memory.ram)
    let io = trace.displayAddress
    try rejects { _ = try dcp.mapping(at: io, count: 4) }
    try rejects { _ = try VPhoneDCPBootFrame(memory, rendered: Array(pages.dropLast())) }
    var reordered = pages
    reordered.swapAt(0, 1)
    try rejects { _ = try VPhoneDCPBootFrame(memory, rendered: reordered) }
    try rejects { _ = try dcp.mapping(at: io, count: 4) }

    let timing = VPhoneDCPAFK.Timing(valid: 1, width: 1080, height: 2340, fpsRaw: 60 << 16, word4: 0, word5: 0)
    let model = try VPhoneDCPDiagnostic(memory, timing: timing)
    try model.connect()
    let id = try model.begin()
    try model.submit(id)
    try model.complete(id) { shape, displayed in
        try check(shape.address == io && shape.width == 1080 && shape.height == 2340)
        try check(displayed == pixels)
    }
    let ipc = try dcp.mapping(at: model.iova, count: 16)
    let scratch = memory.ram.base + UInt64(trace.ramSize)
    let old = try memory.ram.copy(at: scratch, count: VPhoneDCPMemory.ipcBytes)
    let frame = try bind()
    try check(try memory.ram.copy(at: scratch, count: old.count) == old)
    try rejects { try ipc.validate() }
    try check(frame.layer.surface.address == io && frame.pages == pages)
    try frame.validate()
    let snapshot = try dcp.capture(at: io, count: pixels.count)
    try check(snapshot.data == pixels && snapshot.ranges == pages)
    try rejects { _ = try dcp.mapping(at: io, count: 4, write: true) }
    try rejects { _ = try dcp.mapping(at: io - 4, count: 4) }
    try rejects { _ = try dcp.mapping(at: io + UInt64(frame.layer.mappedBytes), count: 4) }
    try rejects { _ = try frame.read(VPhoneDCPPlane()) }
    guard let controller = board.devices["dart-dcp"] else { throw TestFailure("Missing DCP DART") }
    try memory.bus.write(controller.base + 0x80, size: 4, value: 0)
    try rejects { try frame.validate() }
    let displayStale = try bind()
    try memory.bus.write(memory.bankBase + 0x80, size: 4, value: 0)
    try rejects { try displayStale.validate() }
    let tableStale = try bind()
    let root = scratch + UInt64(VPhoneDCPMemory.ipcBytes)
    try memory.ram.storeWord(0, at: root + (io >> 25) * 8)
    try rejects { try tableStale.validate() }
    let targetStale = try bind()
    try memory.ram.store(Data([0x21]), at: pages[621].lowerBound)
    try rejects { try targetStale.validate() }
    try memory.ram.store(Data([1]), at: pages[621].upperBound)
    try rejects { _ = try bind() }
    try memory.ram.store(Data([0]), at: pages[621].upperBound)
    let uatStale = try bind()
    let ttbr = trace.contexts + UInt64(trace.context) * 16
    try memory.ram.storeWord(try memory.ram.word(at: ttbr), at: ttbr)
    try rejects { try uatStale.validate() }

    // Neither mapper can donate an IPC page to the boot display even
    // if both translations and the submitted page list agree.
    let leaf = trace.ramBase + 5 * 0x4000 + (io >> 14 & 2047) * 8
    let pte = trace.contexts + 3 * 0x4000 + (trace.target.address >> 14) * 8
    try memory.ram.storeWord(scratch | 0x00E0_0000_0000_0403, at: pte)
    try memory.ram.storeWord(scratch >> 4 | 0x000F_FF00_0000_0005, at: leaf)
    var alias = pages
    alias[0] = scratch ..< scratch + 0x4000
    let app = VPhoneDMA(memory.ram, .uat(contexts: trace.contexts, context: trace.context))
    let disp = try memory.bus.client(mapper: "mapper-disp0", bank: trace.displayBank, ram: memory.ram)
    try check(try app.mapping(at: trace.target.address, count: pixels.count).ranges == alias)
    try check(try disp.mapping(at: io, count: pixels.count).ranges == alias)
    try rejects { _ = try VPhoneDCPBootFrame(memory, rendered: alias) }
}

func testShaderMemory(_ board: VPhoneD16Board) throws {
    // vphone_scale from Shaders/Arithmetic.metal, metal-tt 27B47, applegpu_g14p.
    let code = Data(base64Encoded: "chkQBAURwA4AyPIAOAA6AcgCAhAahcYCAQAaicSCAgB+DcoKgABFAcQOAMjyAIgA")!
    var trace = try VPhoneFrameTrace.diagnostic(board, shader: code)
    let bytes = try JSONEncoder().encode(trace)
    let memory = try VPhoneFrameMemory(JSONDecoder().decode(VPhoneFrameTrace.self, from: bytes), board: board)
    try memory.configureDisplay()
    try rejects { _ = try memory.prepare() }
    let stats = try memory.runCompute { fetched, input, threads in
        try check(fetched == code && threads == 128 * 128 && input.count == 4 * threads)
        let result = try VPhoneAGXComputeProgram(code: fetched).evaluate(input, threads: threads)
        return (result, false)
    }
    try check(stats.count == 1 && stats[0].threads == 16384 && stats[0].byteCount == 48)
    let frame = try memory.prepare()
    try check(frame.input.pixels.last?.prefix(4) == Data([0, 0, 64, 255]))
    let dispatch = trace.dispatches![0]
    var commands = try VPhoneFrameTrace.diagnostic(board, shader: code, useCDM: true)
    try check(commands.dispatches == nil && commands.commandStream != nil)
    let fromStream = try VPhoneFrameMemory(commands, board: board)
    let decoded = try fromStream.decodeCommands()
    try check(decoded.count == 1 && decoded[0].dispatch.byteCount == dispatch.byteCount)
    try check(decoded[0].dispatch.inputAddress == dispatch.inputAddress && decoded[0].localSize == 64)
    try fromStream.configureDisplay()
    let decodedStats = try fromStream.runCompute { fetched, input, count in
        try check(code == fetched)
        return (try VPhoneAGXComputeProgram(code: fetched).evaluate(input, threads: count), false)
    }
    try check(decodedStats.count == 1)
    try check(try fromStream.prepare().input.pixels == frame.input.pixels)
    commands.dispatches = [dispatch]
    try rejects { _ = try VPhoneFrameMemory(commands, board: board) }
    commands.dispatches = nil
    commands.commandStream?.length = 32
    let truncated = try VPhoneFrameMemory(commands, board: board)
    try rejects { _ = try truncated.decodeCommands() }
    try rejects { _ = try truncated.prepare() }
    let stale = try VPhoneFrameMemory(try .diagnostic(board, shader: code, useCDM: true), board: board)
    try stale.configureDisplay()
    try rejects {
        _ = try stale.runCompute { fetched, input, count in
            try stale.ram.storeWord(0, at: trace.ramBase + dispatch.programAddress + 0x4000)
            return (try VPhoneAGXComputeProgram(code: fetched).evaluate(input, threads: count), false)
        }
    }
    func invalid(_ change: (inout VPhoneAGXDispatch) -> Void) throws {
        var bad = dispatch
        change(&bad)
        trace.dispatches = [bad]
        var called = false
        try rejects {
            let broken = try VPhoneFrameMemory(trace, board: board)
            try broken.configureDisplay()
            _ = try broken.runCompute { _, _, _ in called = true; return ([], false) }
        }
        try check(!called)
    }
    try invalid { $0.outputAddress = $0.programAddress }
    try invalid { $0.programAddress += 0x4000 }
    try invalid { $0.byteCount = 4 }
    try invalid { $0.inputAddress = nil }
    try invalid { $0.threads = Int.max }
    try invalid { $0.outputAddress += 4 }
    trace.dispatches = [dispatch]
    let mismatch = try VPhoneFrameMemory(trace, board: board)
    try mismatch.configureDisplay()
    try rejects { _ = try mismatch.runCompute { _, input, _ in (input, false) } }
    try rejects { _ = try mismatch.prepare() }
}

func testMetalReplay() throws {
    let renderer = try VPhoneAGXRenderer()
    let source = VPhoneFrameSurface(address: 0x10000, width: 3, height: 2, stride: 16)
    let target = VPhoneFrameSurface(address: 0x18000, width: 73, height: 51, stride: 320)
    let background = VPhoneRenderLayer(source: source, x: -3, y: -6, width: 79, height: 60,
                                       opacity: 255, operation: .copy)
    let foreground = VPhoneRenderLayer(source: source, x: 13, y: 5, width: 30, height: 29,
                                       opacity: 203, operation: .swapRedBlue)
    let data = Data([5, 90, 22, 100, 127, 34, 51, 255, 0, 120, 88, 128, 22, 22, 22, 22,
                     173, 2, 90, 255, 25, 50, 75, 100, 127, 90, 0, 127, 11, 11, 11, 11])
    let input = try VPhoneRenderInput(target: target, layers: [background, foreground], pixels: [data, data])
    let frame = try renderer.render(input)
    let reference = input.reference()
    try check(frame.bytes.count == reference.count)
    try check(frame.computePasses == 1 && frame.draws == 2)
    try check(frame.privateAllocations == 1 && frame.privateReuses == 0)
    try check(zip(frame.bytes, reference).allSatisfy { abs(Int($0) - Int($1)) <= 1 })
    let second = try renderer.render(input)
    try check(frame.bytes == second.bytes)
    try check(frame.textureUploads == 1 && frame.textureHits == 1)
    try check(second.textureUploads == 0 && second.textureHits == 2)
    try check(second.privateAllocations == 0 && second.privateReuses == 1)
    var replacement = data
    replacement[0] = 37
    let updated = try VPhoneRenderInput(target: target, layers: [background, foreground],
                                        pixels: [replacement, replacement])
    let changedSource = try renderer.render(updated)
    try check(changedSource.textureUploads == 1 && changedSource.textureHits == 1)
    try check(changedSource.privateAllocations == 0 && changedSource.privateReuses == 1)
    try check(changedSource.bytes != frame.bytes)
    try check(zip(changedSource.bytes, updated.reference()).allSatisfy { abs(Int($0) - Int($1)) <= 1 })
    renderer.resetTextures()
    let reset = try renderer.render(updated)
    try check(reset.textureUploads == 1 && reset.textureHits == 1 && reset.bytes == changedSource.bytes)
    try check(reset.privateAllocations == 1 && reset.privateReuses == 0)
    try testAGXIntermediates()
    try testAGXTextureCache(renderer)
    var display = target
    display.address = 0x80000
    let ids = [frame, second, changedSource, reset].compactMap(\.surfaceID)
    try check(Set(ids).count == 4)
    let other = try VPhoneAGXRenderer()
    try rejects { _ = try other.export(frame, scanout: display, address: display.address, bytes: frame.bytes) }
    try rejects { _ = try renderer.export(frame, scanout: display, address: target.address, bytes: frame.bytes) }
    var changed = frame.bytes
    changed[changed.count - 1] ^= 1
    try rejects { _ = try renderer.export(frame, scanout: display, address: display.address, bytes: changed) }
    for key in [\VPhoneFrameSurface.stride, \.width, \.height] {
        var bad = display
        bad[keyPath: key] -= 4
        try rejects { _ = try renderer.export(frame, scanout: bad, address: display.address, bytes: frame.bytes) }
    }
    display.format = .rgba32Float
    try rejects { _ = try renderer.export(frame, scanout: display, address: display.address, bytes: frame.bytes) }
    display.format = .bgra8
    let alias = frame
    let surface = try renderer.export(frame, scanout: display, address: display.address, bytes: frame.bytes)
    try check(IOSurfaceGetID(surface) == ids[0] && alias.surfaceID == nil)
    try rejects { _ = try renderer.export(alias, scanout: display, address: display.address, bytes: frame.bytes) }
    for _ in 0 ..< 5 {
        let next = try renderer.render(updated)
        try check(next.surfaceID != ids[0] && next.bytes == changedSource.bytes)
    }
    try check(IOSurfaceLock(surface, .readOnly, nil) == 0)
    defer { IOSurfaceUnlock(surface, .readOnly, nil) }
    let pitch = IOSurfaceGetBytesPerRow(surface)
    try check(pitch >= target.width * 4 && IOSurfaceGetHeight(surface) == target.height)
    try frame.bytes.withUnsafeBytes { reference in
        for row in 0 ..< target.height {
            try check(memcmp(IOSurfaceGetBaseAddress(surface) + row * pitch,
                             reference.baseAddress! + row * target.stride, target.width * 4) == 0)
        }
    }
    print("Metal compute, clipping, blending, direct IOSurface ownership and row padding passed")
}

func testReferenceFrame() throws {
    try testFloatLayer()
    let image = VPhoneFrameSurface(address: 0x4000, width: 2, height: 1, stride: 12)
    let target = VPhoneFrameSurface(address: 0x8000, width: 4, height: 2, stride: 20)
    let layer = VPhoneRenderLayer(source: image, x: -1, y: 0, width: 4, height: 2, opacity: 255, operation: .swapRedBlue)
    let pixels = Data([31, 63, 127, 255, 0, 10, 90, 128, 3, 3, 3, 3])
    let draw = try VPhoneRenderInput(target: target, layers: [layer], pixels: [pixels])
    let result = draw.reference()
    let row = Data([127, 63, 31, 255, 90, 10, 0, 255, 90, 10, 0, 255, 0, 0, 0, 255, 0, 0, 0, 0])
    try check(result == row + row)
    var second = layer
    second.operation = .copy
    second.opacity = 128
    let blended = try VPhoneRenderInput(target: target, layers: [layer, second], pixels: [pixels, pixels])
    try check(blended.reference().prefix(4) == Data([79, 63, 79, 255]))
    try rejects { _ = try VPhoneRenderInput(target: target, layers: [layer], pixels: []) }
    try rejects { _ = try VPhoneRenderInput(target: target, layers: [layer], pixels: [nil]) }
    try rejects { _ = try VPhoneRenderInput(target: target, layers: [layer], pixels: [pixels.dropLast()]) }
    var invalid = target
    invalid.stride = 15
    try rejects { _ = try invalid.byteCount() }
    invalid.width = Int.max
    try rejects { _ = try invalid.byteCount() }
    second.width = 0
    try rejects { _ = try VPhoneRenderInput(target: target, layers: [second], pixels: [pixels]) }
    second.width = 1
    second.x = .max
    try rejects { _ = try VPhoneRenderInput(target: target, layers: [second], pixels: [pixels]) }
}
