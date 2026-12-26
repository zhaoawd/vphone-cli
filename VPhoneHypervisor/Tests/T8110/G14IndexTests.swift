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
    let indices: [UInt16] = [0, 1, 2, 2, 1, 3, 4, 5, 6, 6, 5, 7, 8, 9, 10, 10, 9, 11]
    enum Mutation: CaseIterable { case firstPage, secondPage, remap, missingPage }
    for shape: VPhoneG14Geometry in [.u8, .u16, .u32] {
        let trace = try base.withGeometry(program, textureLayout: .gpu, shape: shape).withGraphicsQueues()
        let width = 1 << shape.indexCode!
        // Use nonzero high bytes so a little-endian load cannot be
        // replaced by reading the low byte alone.
        let bias: UInt32 = width == 1 ? 244 : (width == 2 ? 0xFE80 : 0x1234_5680)
        let split = 5 * width
        let address = virtual + page - UInt64(split)
        let words = UInt32((indices.count * width + 3) / 4)
        var elements = Data(count: width * indices.count)
        for (i, index) in indices.enumerated() {
            let value = bias + UInt32(index)
            for j in 0 ..< width { elements[i * width + j] = UInt8(truncatingIfNeeded: value >> (8 * j)) }
        }
        for mutation in Mutation.allCases {
            let frame = try VPhoneFrameMemory(trace, board: board)
            let app = VPhoneDMA(frame.ram, .uat(contexts: trace.contexts, context: trace.context))
            let fw = VPhoneDMA(frame.ram, .uat(contexts: trace.contexts, context: 0))
            let job = try frame.inspectGraphics(reservingComputeSlot: true)
            let list = job.commands.address
            let command = try app.capture(at: list, count: 80)
            try check(command.ranges.count == 1 && command.data.u32(44) == words)
            var bytes = command.data
            bytes.putLE(UInt32(address), at: 28)
            bytes.putLE(-Int32(bias), at: 40)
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
            let before = try app.capture(at: trace.target.address, count: 64).data
            if mutation == .missingPage {
                try rejects { _ = try frame.prepare() }
            } else {
                let pending = try frame.prepare()
                try check(pending.input.geometry[job.commands.layer]?.indices == indices)
                switch mutation {
                case .firstPage: try frame.ram.store(Data([0]), at: start)
                case .secondPage: try frame.ram.store(Data([0]), at: physical[1])
                case .remap: try frame.ram.storeWord(physical[0] | 0x00E0_0000_0000_0443, at: pte + 8)
                case .missingPage: throw TestFailure("Expected an absent index page")
                }
                let pixels = Data(repeating: 0xA3, count: try trace.target.byteCount())
                try rejects { try frame.commit(pending, bytes: pixels) }
            }
            try check(try app.capture(at: trace.target.address, count: 64).data == before)
            try check(try fw.capture(at: job.tiler.stamp, count: 4).data.u32(0) == 0x200)
            try check(try fw.capture(at: job.render.stamp, count: 4).data.u32(0) == 0x300)
            try check(try fw.capture(at: job.eventState + 32, count: 4).data.u32(0) == 0)
            try check(frame.graphicsCompletion == nil)
        }
    }
    print("Verified 12 cross-page U8/U16/U32 invalidation and missing-page cases")
}
