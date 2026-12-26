import Foundation

func testCDMGridPages(_ board: VPhoneD16Board, shader: Data) throws {
    try rejects { _ = try VPhoneFrameTrace.diagnostic(board, shader: shader, indirectCDM: true) }
    let vertices = VPhoneG14VertexDispatch()
    let trace = try VPhoneFrameTrace.diagnostic(board, shader: shader, useCDM: true, vertices: vertices,
                                                indirectCDM: true).withFirmwareQueue()
    let page = UInt64(VPhoneDeviceRAM.pageSize)
    let pointers: [UInt64] = [0x1C_7FF8, 0x1D_3FF4]
    let direct = try VPhoneFrameTrace.diagnostic(board, shader: shader, useCDM: true, vertices: vertices).withFirmwareQueue()
    func rendered(_ input: VPhoneFrameTrace) throws -> [Data] {
        let frame = try VPhoneFrameMemory(input, board: board)
        try frame.configureDisplay()
        let app = VPhoneDMA(frame.ram, .uat(contexts: input.contexts, context: input.context))
        let work = try frame.decodeCommands()
        let reports = try frame.runCompute { code, values, count in
            (try VPhoneAGXComputeProgram(code: code).evaluate(values, threads: count), false)
        }
        try check(reports.map(\.threads) == [16384, 12] && frame.completion?.event == 67)
        return try zip(work, reports).map { try app.capture(at: $0.dispatch.outputAddress, count: $1.outputBytes).data }
    }
    try check(try rendered(trace) == rendered(direct))
    enum Mutation: CaseIterable { case missing, changed, remapped }
    var trials = 0
    for index in 0 ..< 2 {
        let address = pointers[index], gridSize = index == 0 ? 12 : 24
        for part in 0 ..< 2 {
            for mutation in Mutation.allCases {
                let frame = try VPhoneFrameMemory(trace, board: board)
                try frame.configureDisplay()
                let work = try frame.inspectSubmission()
                let app = VPhoneDMA(frame.ram, .uat(contexts: trace.contexts, context: trace.context))
                let fw = VPhoneDMA(frame.ram, .uat(contexts: trace.contexts, context: 0))
                let grid = try app.capture(at: address, count: gridSize)
                try check(grid.ranges.count == 2 && grid.ranges[0].lowerBound > grid.ranges[1].lowerBound)
                try rejects { _ = try app.mapping(at: address, count: gridSize, write: true) }
                let launches = try frame.decodeCommands()
                try check(work.commands.length == 52 && launches.compactMap(\.indirectAddress) == pointers)
                try check(launches.map(\.mode) == [.indirectGlobal, .indirectLocal])
                try check(launches.map(\.localSize) == [64, 4] && launches.map { $0.dispatch.threads } == [16384, 12])
                let output = launches[index].dispatch.outputAddress
                let size = launches[index].dispatch.threads * 16
                let before = try app.capture(at: output, count: size)
                let pte = trace.contexts + 3 * page + (address / page + UInt64(part)) * 8
                let event = try fw.capture(at: work.eventMessage, count: 56)
                if mutation == .missing { try frame.ram.storeWord(0, at: pte) }
                var invoked = 0
                try rejects {
                    _ = try frame.runCompute { code, input, count in
                        if invoked == index {
                            switch mutation {
                            case .missing: throw TestFailure("Read from absent indirect grid")
                            case .changed:
                                let ipa = grid.ranges[part].lowerBound
                                let byte = try frame.ram.copy(at: ipa, count: 1)[0]
                                try frame.ram.store(Data([byte ^ 1]), at: ipa)
                            case .remapped:
                                let other = grid.ranges[1 - part].lowerBound & ~(page - 1)
                                try frame.ram.storeWord(other | 0x00E0_0000_0000_0443, at: pte)
                            }
                        }
                        invoked += 1
                        return (try VPhoneAGXComputeProgram(code: code).evaluate(input, threads: count), false)
                    }
                }
                try check(invoked == (mutation == .missing ? 0 : index + 1))
                let after = try app.capture(at: output, count: size)
                try check(after.ranges == before.ranges && after.data == before.data)
                try check(try fw.capture(at: work.eventMessage, count: 56).data == event.data)
                func word(_ va: UInt64) throws -> UInt32 { try fw.capture(at: va, count: 4).data.u32(0) }
                try check(try word(work.stamp) == 0x100 && word(work.firmwareStamp) == 0x100)
                try check(try word(work.channelState) == 255 && word(work.queuePointers) == 3)
                try check(try word(work.eventState + 0x20) == 255 && frame.completion == nil)
                try rejects { _ = try frame.prepare() }
                trials += 1
            }
        }
    }
    try check(trials == 12)
    print("Verified \(trials) split CDM grid failures without current dispatch output or completion")
}
