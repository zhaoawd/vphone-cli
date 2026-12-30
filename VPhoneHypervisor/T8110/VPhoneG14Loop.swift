import Foundation

/// Repeated submissions are restricted to an internally built guest image.
/// A trace file cannot grant the AP additional writable pages. Every draw
/// has its own DCP callback. Optional CDM work precedes each new draw.
struct VPhoneG14Loop {
    let memory: VPhoneFrameMemory
    let count: Int
    let drawsPerFrame: Int
    let timing: VPhoneDCPAFK.Timing?
    let descriptor: Data
    let writablePages: [UInt64]
    let frameCompute: VPhoneG14FrameCompute?
    private let first: VPhoneG14Graphics.Work
    private let vertices: VPhoneG14VertexDispatch?

    init(board: VPhoneD16Board, compute: Data, draw: VPhoneAGXRenderProgram, count: Int,
         background: VPhoneAGXRenderProgram? = nil, timing: VPhoneDCPAFK.Timing? = nil,
         doubleBuffered: Bool = false, computedVertices: Bool = false, vdmPlacement: VPhoneG14VDMPlacement = .contiguous,
         indirectCDM: Bool = false, chainedCDM: Bool = false, frameCompute: Bool = false,
         storageProfile: VPhoneRTKit.StorageProfile = .management) throws {
        guard (2 ... 1024).contains(count), draw.operation == .sample,
              let graphics = board.devices["gfx-asc"], graphics.interrupts.count >= 4 else {
            throw VPhoneT8110Error("Expected a textured pipeline and 2...1024 frames")
        }
        guard background?.operation != .sample, background?.operation != .read else {
            throw VPhoneT8110Error("Expected an untextured background")
        }
        self.count = count
        self.timing = timing
        drawsPerFrame = background == nil ? 1 : 2
        let generated = computedVertices || frameCompute ? VPhoneG14VertexDispatch(moving: true, perFrame: frameCompute) : nil
        vertices = generated
        let trace = try VPhoneFrameTrace.diagnostic(board, shader: compute, useCDM: true, timing: timing,
                                                   vertices: generated, indirectCDM: indirectCDM, chainedCDM: chainedCDM)
            .withFirmwareQueue(cyclic: frameCompute)
            .withGeometry(background ?? draw, textureLayout: .gpu, shape: background == nil ? .triangles : .rebind,
                          overlay: background == nil ? nil : draw, vertices: generated, vdmPlacement: vdmPlacement)
            .withGraphicsQueues(cyclic: true)
        let frame = try VPhoneFrameMemory(trace, board: board, reserveDisplayIPC: true, doubleBuffered: doubleBuffered,
                                          storageProfile: storageProfile)
        memory = frame
        let work = try frame.inspectGraphics(reservingComputeSlot: true)
        first = work
        let fw = VPhoneDMA(frame.ram, .uat(contexts: trace.contexts, context: 0))
        let app = VPhoneDMA(frame.ram, .uat(contexts: trace.contexts, context: trace.context))
        let ta = work.tiler, render = work.render
        let irq = UInt64(graphics.interrupts[2])
        let unmask = board.aic.base + VPhoneAIC2.maskClear + (irq / 32) * 4
        let page = UInt64(VPhoneDeviceRAM.pageSize)
        var pages = Set<UInt64>()
        func physical(_ dma: VPhoneDMA, _ address: UInt64, _ length: Int) throws -> UInt64 {
            let mapping = try dma.mapping(at: address, count: length)
            guard mapping.ranges.count == 1, let physical = mapping.ranges.first,
                  physical.lowerBound.isMultiple(of: 4), physical.lowerBound >= trace.ramBase,
                  physical.upperBound <= trace.ramBase + UInt64(trace.ramSize) else {
                throw VPhoneT8110Error("Invalid AP queue mapping")
            }
            return physical.lowerBound
        }
        func writable(_ dma: VPhoneDMA, _ address: UInt64, _ length: Int) throws -> UInt64 {
            let ipa = try physical(dma, address, length)
            guard ipa.isMultiple(of: 8), ipa % page + UInt64(length) <= page else {
                throw VPhoneT8110Error("Unaligned AP queue mapping")
            }
            pages.insert(ipa & ~(page - 1))
            return ipa
        }
        // Appended after the two immutable completion records. These
        // addresses are IPAs. The VDM stream itself remains UAT-addressed.
        // Move only the textured triangles. With two programs the VDM
        // stream and the background remain on a read-only guest page.
        let positions = work.commands.address + (background == nil ? 0 : page) + 0x800
        let pointer = generated?.computeBinding ?? generated?.binding ?? positions
        var args: [UInt64] = try [
            UInt64(count), graphics.base + 0x8000, unmask, 1 << (irq % 32), 0x10000 | irq,
            writable(fw, work.eventState, 0x24),
            writable(fw, ta.channelState, 0x24), writable(fw, render.channelState, 0x24),
            writable(fw, ta.queuePointers, 0x44), writable(fw, render.queuePointers, 0x44),
            writable(fw, ta.workAddress, 0x59C), writable(fw, render.workAddress, 0x8FC),
            writable(fw, work.barrier, 24), writable(app, pointer, generated == nil ? 9 * 16 : 16),
            frameCompute ? 1 : (generated?.output ?? 0),
        ]
        if frameCompute, let generated {
            let job = try VPhoneG14FrameCompute(frame, graphics: work, vertices: generated)
            self.frameCompute = job
            let item = job.first
            args += try [
                generated.input, job.launch.address, writable(fw, item.channelState, 0x24),
                writable(fw, item.queuePointers, 0x44), writable(fw, item.workAddress, 0x29C),
                physical(fw, item.stamp, 4), physical(fw, item.firmwareStamp, 4),
                physical(fw, job.eventRing, 256 * 56),
            ]
        } else {
            self.frameCompute = nil
        }
        guard args.count == (frameCompute ? 23 : 15), pages.count == (frameCompute ? 10 : 7), work.eventNext == 1 else {
            throw VPhoneT8110Error("Unexpected cyclic queue layout")
        }
        var bytes = Data(count: args.count * 8 + (generated == nil ? 64 * 36 : 0))
        for (index, arg) in args.enumerated() { bytes.putLE(arg, at: index * 8) }
        if generated == nil {
            let geometry = try app.capture(at: positions, count: 9 * 16)
            for phase in 0 ..< 64 {
                // Integral 256-pixel viewport coordinates, +/-16 pixels.
                let delta = Float(16 - abs(((phase + 16) % 64) - 32)) / 128
                for index in 0 ..< 9 {
                    let x = Float(bitPattern: geometry.data.u32(index * 16))
                    bytes.putLE((x + delta).bitPattern, at: 120 + phase * 36 + index * 4)
                }
            }
        }
        descriptor = bytes
        writablePages = pages.sorted()
    }

    func observeGuestStores() throws {
        for page in writablePages { try memory.ram.guestWrite(at: page, count: VPhoneDeviceRAM.pageSize) }
    }

    func runNextCompute(frame: Int, _ run: VPhoneAGXDispatch.Run) throws -> VPhoneAGXDispatch.Report {
        guard let frameCompute, (2 ... count).contains(frame),
              let previous = memory.graphicsCompletion, previous.count == 2,
              previous[0].stamp == first.tiler.stampValue + UInt32(frame - 2) * 256,
              previous[1].stamp == first.render.stampValue + UInt32(frame - 2) * 256 else {
            throw VPhoneT8110Error("Unexpected cyclic compute submission")
        }
        try observeGuestStores()
        try frameCompute.validatePending(memory, index: UInt32(frame - 1))
        let reports = try memory.runCompute(guestSubmitted: true, continuing: true, run)
        guard reports.count == 1, reports[0].threads == 9, reports[0].outputBytes == 144 else {
            throw VPhoneT8110Error("Unexpected CDM vertex output")
        }
        return reports[0]
    }

    func validateDraw(frame: Int) throws {
        guard let frameCompute else { return }
        guard (1 ... count).contains(frame), memory.graphicsCompletion == nil else {
            throw VPhoneT8110Error("Unexpected draw before compute")
        }
        let n = UInt32(frame - 1)
        try frameCompute.validateCompleted(memory, index: n)
        let fw = VPhoneDMA(memory.ram, .uat(contexts: memory.trace.contexts, context: 0))
        let state = try fw.capture(at: first.eventState, count: 0x24).data
        guard state.u32(0) == (2 * n + 255) % 256, state.u32(32) == 2 * n % 256 else {
            throw VPhoneT8110Error("Unexpected CDM event cursor at frame \(frame)")
        }
    }

    /// Cross-check both producer and consumer positions before allowing
    /// the next swap. A wrapped index alone never proves completion.
    func validateCompletion(frame: Int, acknowledged: Bool = false) throws {
        guard (1 ... count).contains(frame), let reports = memory.graphicsCompletion, reports.count == 2 else {
            throw VPhoneT8110Error("Missing cyclic completion")
        }
        let fw = VPhoneDMA(memory.ram, .uat(contexts: memory.trace.contexts, context: 0))
        func word(_ address: UInt64) throws -> UInt32 { try fw.capture(at: address, count: 4).data.u32(0) }
        let n = UInt32(frame - 1)
        if let vertices, let binding = vertices.binding {
            let app = VPhoneDMA(memory.ram, .uat(contexts: memory.trace.contexts, context: memory.trace.context))
            let address = try app.capture(at: binding, count: 8).data.u64(0)
            guard address == vertices.output + (vertices.perFrame ? 0 : UInt64(n % 64) * 144) else {
                throw VPhoneT8110Error("Unexpected generated position pointer at frame \(frame)")
            }
        }
        try frameCompute?.validateCompleted(memory, index: n)
        let producer = frameCompute == nil ? n + 1 : 2 * n + 1
        let prior = frameCompute == nil ? (n == 0 ? 255 : n % 256) : (2 * n + 255) % 256
        let consumer = acknowledged ? producer % 256 : prior
        guard try word(first.eventState) == consumer, try word(first.eventState + 32) == producer % 256 else {
            throw VPhoneT8110Error("Incorrect GPU event cursor at frame \(frame)")
        }
        for (i, stage) in [first.tiler, first.render].enumerated() {
            let stamp = stage.stampValue + n * 256
            let head = (stage.head + n * UInt32(i + 1)) % 4
            guard reports[i].event == stage.event, reports[i].stamp == stamp, reports[i].head == head,
                  try word(stage.stamp) == stamp, try word(stage.firmwareStamp) == stamp,
                  try word(stage.channelState) == n % 256, try word(stage.channelState + 32) == n % 256,
                  try word(stage.queuePointers) == head, try word(stage.queuePointers + 0x30) == head,
                  try word(stage.queuePointers + 0x40) == head else {
                throw VPhoneT8110Error("Inconsistent GPU state at frame \(frame), stage \(i)")
            }
        }
    }
}
