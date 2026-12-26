import Foundation

/// The VDM and index buffers must not share pages in this test. Otherwise
/// changing an index could go unnoticed while the VDM revision caught it.
func testG14IndexPages(_ board: VPhoneD16Board) throws {
    let program = try VPhoneAGXRenderProgram(vertex: uvVertex, fragment: textureFragment)
    let base = try VPhoneFrameTrace.diagnostic(board, shader: scaleCode, useCDM: true).withFirmwareQueue()
    let page = UInt64(VPhoneDeviceRAM.pageSize)
    let virtual: UInt64 = 0xF8_0000
    let physical = [base.ramBase + 0xFC_8000, base.ramBase + 0xFC_0000]
    let pte = base.contexts + 3 * page + (virtual / page) * 8
    let list: [UInt16] = [0, 1, 2, 2, 1, 3, 4, 5, 6, 6, 5, 7, 8, 9, 10, 10, 9, 11]
    let strip: [UInt16] = [0, 1, 2, 3, 3, 4, 4, 5, 6, 7, 7, 8, 8, 9, 10, 11]
    enum Mutation: CaseIterable { case firstPage, secondPage, remap, missingPage }
    func exercise(_ trace: VPhoneFrameTrace, elements: Data, split: Int, indices: [UInt16]?,
                  patch: (inout Data, UInt32) throws -> Void) throws {
        let address = virtual + page - UInt64(split)
        for mutation in Mutation.allCases {
            let frame = try VPhoneFrameMemory(trace, board: board)
            let app = VPhoneDMA(frame.ram, .uat(contexts: trace.contexts, context: trace.context))
            let fw = VPhoneDMA(frame.ram, .uat(contexts: trace.contexts, context: 0))
            let job = try frame.inspectGraphics(reservingComputeSlot: true)
            let list = job.commands.address
            let command = try app.capture(at: list, count: job.commands.length)
            try check(command.ranges.count == 1)
            var bytes = command.data
            try patch(&bytes, UInt32(address))
            try frame.ram.store(bytes, at: command.ranges[0].lowerBound)
            for i in 0 ..< 2 {
                let slot = pte + UInt64(8 * i)
                try check(try frame.ram.word(at: slot) == 0)
                if i == 1 && mutation == .missingPage { continue }
                try frame.ram.storeWord(physical[i] | 0x00E0_0000_0000_0443, at: slot)
            }
            let start = physical[0] + page - UInt64(split)
            try frame.ram.store(elements.prefix(split), at: start)
            try frame.ram.store(elements.dropFirst(split), at: physical[1])
            try frame.configureDisplay()
            _ = try frame.runCompute { code, input, count in
                (try VPhoneAGXComputeProgram(code: code).evaluate(input, threads: count), false)
            }
            // Remapping the second input invalidates a shared UAT table
            // page. Compare the destination pages independently of it.
            let target = try app.capture(at: trace.target.address, count: trace.target.byteCount())
            let event = try fw.capture(at: job.eventMessage, count: 56)
            if mutation == .missingPage {
                try rejects { _ = try frame.prepare() }
            } else {
                let pending = try frame.prepare()
                let mesh = pending.input.geometry[job.commands.layer]
                try check(mesh != nil && mesh?.indices == indices)
                switch mutation {
                case .firstPage: try frame.ram.store(Data([elements[0] ^ 1]), at: start)
                case .secondPage: try frame.ram.store(Data([elements[split] ^ 1]), at: physical[1])
                case .remap: try frame.ram.storeWord(physical[0] | 0x00E0_0000_0000_0443, at: pte + 8)
                case .missingPage: throw TestFailure("Expected an absent input page")
                }
                let pixels = Data(repeating: 0xA3, count: try trace.target.byteCount())
                try rejects { try frame.commit(pending, bytes: pixels) }
            }
            let after = try app.capture(at: trace.target.address, count: target.data.count)
            let message = try fw.capture(at: job.eventMessage, count: event.data.count)
            try check(after.ranges == target.ranges && after.data == target.data)
            try check(message.ranges == event.ranges && message.data == event.data)
            try check(try fw.capture(at: job.tiler.stamp, count: 4).data.u32(0) == 0x200)
            try check(try fw.capture(at: job.render.stamp, count: 4).data.u32(0) == 0x300)
            try check(try fw.capture(at: job.eventState + 32, count: 4).data.u32(0) == 0)
            try check(frame.graphicsCompletion == nil)
        }
    }

    for shape: VPhoneG14Geometry in [.u8, .u16, .u32, .strip8, .strip16, .strip32, .restart8, .restart16, .restart32] {
        let restarting = shape.restartIndex != nil
        let indices = shape.primitive == .triangleStrip && !restarting ? strip : list
        let trace = try base.withGeometry(program, textureLayout: .gpu, shape: shape).withGraphicsQueues()
        let width = 1 << shape.indexCode!
        // Use nonzero high bytes so a little-endian load cannot be
        // replaced by reading the low byte alone.
        let bias: UInt32 = width == 1 ? (restarting ? 240 : 244) : (width == 2 ? 0xFE80 : 0x1234_5680)
        // With restart enabled, the first marker begins the second page.
        let split = (restarting ? 4 : 5) * width
        let words = UInt32((shape.elements.count * width + 3) / 4)
        var elements = Data(count: width * shape.elements.count)
        for (i, index) in shape.elements.enumerated() {
            let value = UInt32(index) == shape.restartIndex ? UInt32(index) : bias + UInt32(index)
            for j in 0 ..< width { elements[i * width + j] = UInt8(truncatingIfNeeded: value >> (8 * j)) }
        }
        try exercise(trace, elements: elements, split: split, indices: indices) { bytes, address in
            let draw = restarting ? 28 : 24
            try check(bytes.u32(draw + 20) == words)
            bytes.putLE(address, at: draw + 4)
            bytes.putLE(-Int32(bias), at: draw + 16)
        }
    }
    print("Verified 36 cross-page U8/U16/U32 list, strip and restart invalidation and missing-page cases")
    for shape: VPhoneG14Geometry in [.indirect, .indirect16, .indirectRestart] {
        let trace = try base.withGeometry(program, textureLayout: .gpu, shape: shape).withGraphicsQueues()
        let indexed = shape.indexCode != nil
        let count: UInt32 = shape == .indirectRestart ? 14 : 18
        let args: [UInt32] = indexed ? [count, 1, 3, UInt32(bitPattern: -7), 0] : [count, 1, 2, 0]
        let elements = args.withUnsafeBytes { Data($0) }
        try exercise(trace, elements: elements, split: 8, indices: indexed ? list : nil) { bytes, address in
            let pointer = (shape == .indirectRestart ? 28 : 24) + (indexed ? 8 : 4)
            try check(bytes.u32(pointer) == 0)
            bytes.putLE(address, at: pointer + 4)
        }
    }
    print("Verified 12 indirect argument page changes, remaps and missing mappings without publication")
    try testVDMCommandPages(board, base: base, program: program)
    try testVDMJumpPages(board, base: base, program: program)
}

/// Move only the VDM stream. Its indices, attributes and shader bindings
/// remain on the original page, independent of either command page.
private func testVDMCommandPages(_ board: VPhoneD16Board, base: VPhoneFrameTrace,
                                 program: VPhoneAGXRenderProgram) throws {
    let page = UInt64(VPhoneDeviceRAM.pageSize)
    let virtual: UInt64 = 0xF8_0000
    let pte = base.contexts + 3 * page + (virtual / page) * 8
    let first = base.ramBase + 0xFC_8000, second = base.ramBase + 0xFC_0000
    enum Placement: CaseIterable { case missing, stale, crossing, exactEnd }
    func exercise(_ placement: Placement, boundary: Int, trace: VPhoneFrameTrace, length: Int) throws {
        let frame = try VPhoneFrameMemory(trace, board: board)
        let app = VPhoneDMA(frame.ram, .uat(contexts: trace.contexts, context: trace.context))
        let fw = VPhoneDMA(frame.ram, .uat(contexts: trace.contexts, context: 0))
        let job = try frame.inspectGraphics(reservingComputeSlot: true)
        try check(job.commands.length == length)
        let captured = try app.capture(at: job.commands.address, count: job.commands.length)
        // The second draw, second PPP update, its vertex state or restart
        // word begins a new page. Keep just one final terminator.
        let repeated = boundary != 40
        var bytes = Data()
        if repeated { bytes.append(captured.data.dropLast(32)) }
        bytes.append(captured.data)
        let split = placement == .exactEnd ? bytes.count : boundary
        let address = virtual + page - UInt64(split)
        try check(try frame.ram.word(at: pte) == 0 && frame.ram.word(at: pte + 8) == 0)
        try frame.ram.storeWord(first | 0x00E0_0000_0000_0443, at: pte)
        try frame.ram.store(bytes.prefix(split), at: first + page - UInt64(split))
        if placement == .crossing || placement == .stale {
            try frame.ram.storeWord(second | 0x00E0_0000_0000_0443, at: pte + 8)
            try frame.ram.store(bytes.dropFirst(split), at: second)
        }
        var pointer = Data(count: 8)
        pointer.putLE(address, at: 0)
        try fw.destination(at: job.tiler.workAddress + 0xB0, count: 8).commit(pointer)
        try frame.configureDisplay()
        _ = try frame.runCompute { code, input, count in
            (try VPhoneAGXComputeProgram(code: code).evaluate(input, threads: count), false)
        }
        let target = try app.mapping(at: trace.target.address, count: trace.target.byteCount())
        let event = try fw.mapping(at: job.eventMessage, count: 56)
        if placement == .missing {
            try rejects { _ = try frame.inspectGraphics() }
            try rejects { _ = try frame.prepare() }
        } else {
            let stream = try frame.inspectGraphics().commands
            try check(stream.address == address && stream.length == bytes.count)
            let pending = try frame.prepare()
            let pass = pending.input.passes[stream.layer]
            try check(pass?.meshes.count == (repeated ? 2 : 1))
            try check(pass?.triangleCount == (repeated ? 12 : 6))
            let pixels = pending.input.reference()
            if placement != .stale {
                try check(try frame.publish(pending, bytes: pixels) == pixels)
                try check(frame.graphicsCompletion?.map(\.event) == [17, 73])
                return
            }
            try frame.ram.store(Data([bytes[split] ^ 1]), at: second)
            try rejects { try frame.commit(pending, bytes: pixels) }
        }
        try target.validate()
        try event.validate()
        try check(try fw.capture(at: job.tiler.stamp, count: 4).data.u32(0) == 0x200)
        try check(try fw.capture(at: job.render.stamp, count: 4).data.u32(0) == 0x300)
        try check(try fw.capture(at: job.eventState + 32, count: 4).data.u32(0) == 0)
        try check(frame.graphicsCompletion == nil)
    }
    let trace = try base.withGeometry(program, textureLayout: .gpu, shape: .multi).withGraphicsQueues()
    for boundary in [40, 80, 88] {
        for placement in Placement.allCases where boundary != 88 || placement != .exactEnd {
            try exercise(placement, boundary: boundary, trace: trace, length: 112)
        }
    }
    let restart = try base.withGeometry(program, textureLayout: .gpu, shape: .restart32).withGraphicsQueues()
    for placement in Placement.allCases {
        try exercise(placement, boundary: 52 + 12, trace: restart, length: 84)
    }
    print("Verified cross-page VDM draws, PPP updates, restart words, stale states and exact page-end termination")
}

/// The prefix of each attribute array is on a deliberately unmapped
/// UAT page. The first referenced slot is at the next page boundary.
/// Permute the three groups to catch accidental vertex/UV reordering.
func testSparseVertexPages(_ board: VPhoneD16Board, base: VPhoneFrameTrace,
                           program: VPhoneAGXRenderProgram, reference: Data, shape: VPhoneG14Geometry) throws {
    let trace = try base.withGeometry(program, textureLayout: .gpu, shape: shape).withGraphicsQueues()
    let frame = try VPhoneFrameMemory(trace, board: board)
    let app = VPhoneDMA(frame.ram, .uat(contexts: trace.contexts, context: trace.context))
    let job = try frame.inspectGraphics(reservingComputeSlot: true)
    let list = job.commands.address
    let page = UInt64(VPhoneDeviceRAM.pageSize)
    let original = try app.capture(at: list + 0x400, count: 16).data
    let slots = [110, 111, 112, 113, 188, 189, 190, 191, 12, 13, 14, 15]
    // The CPU publishes the fixture. The GPU has read-only inputs.
    func publish(_ data: Data, at address: UInt64) throws {
        let mapping = try app.capture(at: address, count: data.count)
        try check(mapping.ranges.count == 1)
        try frame.ram.store(data, at: mapping.ranges[0].lowerBound)
    }
    var pointers = original
    for (offset, stride, va, ipa): (Int, Int, UInt64, UInt64) in [
        (0, 16, 0xF8_0000, 0xFC_8000), (8, 8, 0xF9_0000, 0xFC_0000),
    ] {
        let pte = trace.contexts + 3 * page + (va / page) * 8
        try check(try frame.ram.word(at: pte) == 0)
        let start = va - UInt64(12 * stride)
        try rejects { _ = try app.capture(at: start, count: stride) }
        try frame.ram.storeWord((trace.ramBase + ipa) | 0x00E0_0000_0000_0443, at: pte)
        let bytes = try app.capture(at: original.u64(offset), count: slots.count * stride).data
        for (i, slot) in slots.enumerated() {
            let data = bytes.subdata(in: i * stride ..< (i + 1) * stride)
            try publish(data, at: start + UInt64(slot * stride))
        }
        pointers.putLE(start, at: offset)
    }
    if shape == .rebind {
        // All groups start at the same logical slot. Only their pointer
        // tables select which four positions and UVs are visible.
        for group in 0 ..< 3 {
            var table = pointers
            let bias = UInt64(slots[group * 4] - 12)
            table.putLE(pointers.u64(0) + bias * 16, at: 0)
            table.putLE(pointers.u64(8) + bias * 8, at: 8)
            try publish(table, at: list + 0x400 + UInt64(16 * group))
        }
        try publish(Data([12]), at: list + 36)
        try publish(Data([12]), at: list + 108)
        let indexVA = UInt64(try app.capture(at: list + 60, count: 4).data.u32(0))
        try publish(Data([12, 13, 14, 14, 13, 15]), at: indexVA)
    } else {
        if shape == .multi {
            // The two direct strips use the first and last groups. The
            // indexed list between them uses the middle group.
            try publish(Data([UInt8(slots[0])]), at: list + 36)
            try publish(Data([UInt8(slots[8])]), at: list + 76)
        }
        let offset: UInt64 = shape == .multi ? 44 : (shape.restartIndex == nil ? 28 : 32)
        let indexVA = UInt64(try app.capture(at: list + offset, count: 4).data.u32(0))
        let indices = try app.capture(at: indexVA, count: shape.elements.count).data
        try publish(pointers, at: list + 0x400)
        try publish(Data(indices.map { UInt32($0) == shape.restartIndex ? $0 : UInt8(slots[Int($0)]) }), at: indexVA)
    }
    try frame.configureDisplay()
    _ = try frame.runCompute { bytes, input, count in
        (try VPhoneAGXComputeProgram(code: bytes).evaluate(input, threads: count), false)
    }
    let pixels = Data(count: try trace.target.byteCount())
    if shape == .rebind {
        // Give just the second draw a separate uniform page. Neither
        // the commands nor the UV and vertex buffers change with it.
        let va: UInt64 = 0xFA_0000
        let pte = trace.contexts + 3 * page + (va / page) * 8
        try check(try frame.ram.word(at: pte) == 0)
        let table = try app.capture(at: list + 0x410, count: 16).data
        var binding = Data(count: 8)
        binding.putLE(va << 24 | 0x80_001D, at: 0)
        try publish(binding, at: list + 0x240)
        try rejects { _ = try frame.prepare() }
        try frame.ram.storeWord((trace.ramBase + 0xFC_C000) | 0x00E0_0000_0000_0443, at: pte)
        try publish(table, at: va)
        let target = try app.mapping(at: trace.target.address, count: pixels.count)
        let stale = try frame.prepare()
        try publish(Data([table[0] ^ 0x10]), at: va)
        try rejects { try frame.commit(stale, bytes: pixels) }
        try target.validate()
        try check(frame.graphicsCompletion == nil)
        try publish(table, at: va)
    }
    let prepared = try frame.prepare()
    guard let mesh = prepared.input.geometry[job.commands.layer] else { throw TestFailure("Missing sparse mesh") }
    try check(mesh.vertices.count == 12 && mesh.reference() == reference)
    try publish(Data([1]), at: 0xF9_0000)
    try rejects { try frame.commit(prepared, bytes: pixels) }
    try check(frame.graphicsCompletion == nil)
    print("Verified sparse \(shape) positions and UVs after unmapped UAT pages and stale UV rejection")
}
