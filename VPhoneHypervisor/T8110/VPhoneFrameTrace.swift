import Foundation

/// Replay schema for translated operations. No opaque guest work packet
/// is assumed to have the same structure as this file.
struct VPhoneFrameTrace: Codable {
    enum Origin: String, Codable { case synthetic, normalized }
    var version: Int
    let origin: Origin
    let ramBase: UInt64
    var ramSize: Int
    var regions: [VPhoneCaptureRegion]
    let contexts: UInt64
    let context: UInt16
    let target: VPhoneFrameSurface
    var layers: [VPhoneRenderLayer]
    let displayBank: Int
    let displayTTBR: UInt32
    var displayAddress: UInt64
    var dispatches: [VPhoneAGXDispatch]?
    var commandStream: VPhoneG14CDM?
    var submission: VPhoneG14Submission?
    var geometry: [VPhoneG14VDM]?
    var graphics: VPhoneG14Graphics?

    func makeRAM(reserveDisplayIPC: Bool = false) throws -> VPhoneDeviceRAM {
        guard (1 ... (256 << 20)).contains(ramSize) else { throw VPhoneT8110Error("Invalid frame RAM size") }
        let extra = reserveDisplayIPC ? VPhoneDCPMemory.scratchSize : 0
        let ram = try VPhoneDeviceRAM(base: ramBase, size: ramSize + extra)
        for span in try VPhoneCaptureRegion.validated(regions) {
            guard span.address >= ram.base, span.data.count <= ramSize,
                  span.address - ram.base <= UInt64(ramSize - span.data.count)
            else { throw VPhoneT8110Error("Frame payload outside its declared RAM") }
            try ram.store(span.data, at: span.address)
        }
        return ram
    }
}

/// Prepare and publish on the vCPU owner. Only a VPhoneRenderInput needs
/// to leave this thread. Display input must alias the entire render target.
final class VPhoneFrameMemory {
    struct Submission {
        let buffer: Int
        let input: VPhoneRenderInput
        let destination: VPhoneDMA.Destination
        fileprivate let owner: VPhoneDeviceRAM
        fileprivate let publication: VPhoneG14Publication?
        fileprivate let inputs: [VPhoneDMA.Mapping]
    }

    let trace: VPhoneFrameTrace
    let buffers: [VPhoneFrameBuffer]
    let bus: VPhoneD16Bus
    let ram: VPhoneDeviceRAM
    let bankBase: UInt64
    let stream: UInt32
    private let gpu: VPhoneDMA
    private let display: VPhoneDMA
    private var computeReady = false
    private var guestSubmitted = false
    private var submissionEpoch: UInt64?
    private(set) var completion: VPhoneG14Completion.Report?
    private(set) var graphicsCompletion: [VPhoneG14Completion.Report]?

    private static func validateLayers(_ streams: [VPhoneG14VDM], _ trace: VPhoneFrameTrace) throws {
        var privateLayers = Set<Int>()
        for stream in streams {
            guard trace.layers.indices.contains(stream.layer), privateLayers.insert(stream.layer).inserted,
                  trace.layers[stream.layer].operation == .copy else {
                throw VPhoneT8110Error("Unknown, duplicate or transformed VDM layer")
            }
            let source = trace.layers[stream.layer].source
            let span = source.address ..< source.address + UInt64(try source.byteCount())
            let others = trace.layers.indices.filter { $0 != stream.layer }.map { trace.layers[$0].source }
            for other in others + [trace.target] {
                let range = other.address ..< other.address + UInt64(try other.byteCount())
                guard !span.overlaps(range) else { throw VPhoneT8110Error("Private VDM layer aliases another surface") }
            }
        }
    }

    init(_ source: VPhoneFrameTrace, board: VPhoneD16Board, reserveDisplayIPC: Bool = false,
         doubleBuffered: Bool = false, storageProfile: VPhoneRTKit.StorageProfile = .management) throws {
        var trace = source
        var outputs = [VPhoneFrameBuffer(target: trace.target, displayAddress: trace.displayAddress)]
        if doubleBuffered { outputs.append(try trace.addBackBuffer()) }
        buffers = outputs
        guard trace.version == 1,
              (trace.dispatches?.count ?? 0) <= 32,
              trace.dispatches == nil || trace.commandStream == nil,
              trace.submission == nil || (trace.dispatches == nil && trace.commandStream == nil),
              trace.graphics == nil || (trace.submission != nil && trace.geometry == nil),
              (1 ... 32).contains(trace.layers.count),
              let mapper = board.dartMappers["mapper-disp0"],
              let bank = board.devices[mapper.controller]?.windows.first(where: { $0.index == trace.displayBank })
        else { throw VPhoneT8110Error("Invalid frame schema or display bank") }
        _ = try trace.target.byteCount()
        var budget = VPhoneDeviceRAM.transferLimit
        for layer in trace.layers {
            budget -= try layer.source.byteCount()
            guard budget >= 0 else { throw VPhoneT8110Error("Frame inputs exceed the replay budget") }
        }
        try Self.validateLayers(trace.geometry ?? [], trace)
        self.trace = trace
        computeReady = trace.submission == nil && trace.commandStream == nil && (trace.dispatches?.isEmpty ?? true)
        bankBase = bank.base
        stream = mapper.stream
        ram = try trace.makeRAM(reserveDisplayIPC: reserveDisplayIPC)
        bus = try VPhoneD16Bus(board: board, storageProfile: storageProfile)
        gpu = VPhoneDMA(ram, .uat(contexts: trace.contexts, context: trace.context))
        display = try bus.client(mapper: "mapper-disp0", bank: trace.displayBank, ram: ram)
    }

    func configureDisplay() throws {
        try bus.write(bankBase + 0x1400 + UInt64(stream) * 4, size: 4, value: UInt64(trace.displayTTBR))
        try bus.write(bankBase + 0x1000 + UInt64(stream) * 4, size: 4, value: 1)
        try bus.write(bankBase + 0xC00, size: 4, value: 1 << stream)
    }

    private func firmwareMemory() -> VPhoneAGXCommandMemory {
        VPhoneAGXCommandMemory(VPhoneDMA(ram, .uat(contexts: trace.contexts, context: 0)))
    }

    func inspectSubmission() throws -> VPhoneG14Submission.Work {
        guard let submission = trace.submission else { throw VPhoneT8110Error("No firmware submission") }
        return try submission.decode(context: trace.context, memory: firmwareMemory())
    }

    func inspectGraphics(reservingComputeSlot: Bool = false) throws -> VPhoneG14Graphics.Work {
        guard let graphics = trace.graphics, let submission = trace.submission else {
            throw VPhoneT8110Error("No G14 graphics queues")
        }
        let work = try graphics.decode(submission, context: trace.context, layers: trace.layers,
                                       memory: firmwareMemory(), commands: VPhoneAGXCommandMemory(gpu),
                                       reservingComputeSlot: reservingComputeSlot)
        try Self.validateLayers([work.commands], trace)
        return work
    }

    func decodeCommands() throws -> [VPhoneG14CDM.Launch] {
        let stream: VPhoneG14CDM
        if let commandStream = trace.commandStream { stream = commandStream }
        else { stream = try inspectSubmission().commands }
        return try stream.decode(VPhoneAGXCommandMemory(gpu).read)
    }

    func runCompute(guestSubmitted: Bool = false, continuing: Bool = false,
                    _ run: VPhoneAGXDispatch.Run) throws -> [VPhoneAGXDispatch.Report] {
        if continuing {
            guard guestSubmitted, self.guestSubmitted, computeReady, graphicsCompletion?.count == 2,
                  let submissionEpoch, try bus.coprocessor(.graphics).epoch == submissionEpoch else {
                throw VPhoneT8110Error("Missing previous guest draw in this GFX session")
            }
        }
        computeReady = false
        submissionEpoch = nil
        self.guestSubmitted = guestSubmitted
        completion = nil
        graphicsCompletion = nil
        let commands = VPhoneAGXCommandMemory(gpu)
        let firmware = firmwareMemory()
        let pending: VPhoneG14Completion?
        let stream: VPhoneG14CDM?
        if let submission = trace.submission {
            pending = try VPhoneG14Completion(submission, context: trace.context, firmware: firmware,
                                             bus: bus, guestSubmitted: guestSubmitted, continuing: continuing)
            stream = pending?.work.commands
        } else {
            guard !guestSubmitted else { throw VPhoneT8110Error("Guest submission requires a firmware queue") }
            pending = nil
            stream = trace.commandStream
        }
        let dispatches = try stream?.decode(commands.read).map(\.dispatch) ?? trace.dispatches ?? []
        let controlPages = commands.mappings + firmware.mappings + (pending?.reservations ?? [])
        var budget = 64 << 20
        let reports = try dispatches.map {
            let scanout = try display.mapping(at: trace.displayAddress, count: trace.target.byteCount())
            return try $0.execute(gpu, protecting: scanout, commands: controlPages, budget: &budget) { code, input, count in
                let output = try run(code, input, count)
                try pending?.validate()
                return output
            }
        }
        completion = try pending?.finish()
        if guestSubmitted { submissionEpoch = try bus.coprocessor(.graphics).epoch }
        computeReady = true
        return reports
    }

    func prepare(buffer: Int = 0) throws -> Submission {
        guard computeReady else { throw VPhoneT8110Error("Pending or failed compute dispatches") }
        guard buffers.indices.contains(buffer) else { throw VPhoneT8110Error("Missing render buffer") }
        let target = buffers[buffer].target
        let count = try target.byteCount()
        let scanout = try display.mapping(at: buffers[buffer].displayAddress, count: count)
        if buffers.count == 2 {
            let other = try display.mapping(at: buffers[1 - buffer].displayAddress, count: count)
            guard Set(scanout.ranges.map(\.lowerBound)).isDisjoint(with: other.ranges.map(\.lowerBound)) else {
                throw VPhoneT8110Error("Overlapping display buffers")
            }
        }
        var geometry = [Int: VPhoneAGXRenderPass]()
        let commands = VPhoneAGXCommandMemory(gpu)
        let firmware = firmwareMemory()
        var streams = trace.geometry ?? []
        var publication: VPhoneG14Publication?
        if let graphics = trace.graphics, let submission = trace.submission {
            let (stream, pending) = try VPhoneG14Publication.graphics(graphics, submission, context: trace.context,
                                                                     layers: trace.layers, firmware: firmware, commands: commands,
                                                                     bus: bus, guestSubmitted: guestSubmitted)
            streams = [stream]
            try Self.validateLayers(streams, trace)
            publication = pending
        }
        var work = 16 << 20
        for stream in streams {
            let source = trace.layers[stream.layer].source
            let pass = try stream.decode(target: source, resource: commands.resource, read: commands.read)
            work -= source.width * source.height * pass.triangleCount
            guard work >= 0 else { throw VPhoneT8110Error("Frame raster budget exceeded") }
            geometry[stream.layer] = pass
        }
        var mappings = [scanout] + commands.mappings + firmware.mappings + (publication?.reservations ?? [])
        var pixels = [Data?]()
        for (index, layer) in trace.layers.enumerated() {
            if geometry[index] != nil {
                pixels.append(nil)
            } else {
                let capture = try gpu.capture(at: layer.source.address, count: layer.source.byteCount())
                mappings.append(capture.mapping)
                pixels.append(capture.data)
            }
        }
        let destination = try gpu.destination(at: target.address, count: count, protecting: mappings)
        guard destination.ranges == scanout.ranges else { throw VPhoneT8110Error("Mismatched scanout backing pages") }
        let input = try VPhoneRenderInput(target: target, layers: trace.layers, pixels: pixels, geometry: geometry)
        return Submission(buffer: buffer, input: input, destination: destination, owner: ram,
                          publication: publication, inputs: mappings)
    }

    func commit(_ submission: Submission, bytes: Data) throws {
        guard submission.owner === ram else { throw VPhoneT8110Error("Foreign frame submission") }
        for input in submission.inputs { try input.validate() }
        if let publication = submission.publication {
            graphicsCompletion = try publication.finish(pixels: [(submission.destination, bytes)])
        } else {
            try submission.destination.commit(bytes)
        }
    }

    func scanout(expected: [Range<UInt64>], buffer: Int = 0) throws -> Data {
        guard buffers.indices.contains(buffer) else { throw VPhoneT8110Error("Missing scanout buffer") }
        let source = buffers[buffer]
        let snapshot = try display.capture(at: source.displayAddress, count: source.target.byteCount())
        guard snapshot.ranges == expected else { throw VPhoneT8110Error("Changed display mapping") }
        return snapshot.data
    }

    func publish(_ submission: Submission, bytes: Data) throws -> Data {
        try commit(submission, bytes: bytes)
        let frame = try scanout(expected: submission.destination.ranges, buffer: submission.buffer)
        guard frame == bytes else {
            throw VPhoneT8110Error("Display and GPU disagree after completion")
        }
        return frame
    }
}
