import Foundation

/// The diagnostic AP keeps the gradient from the first job. Later work
/// starts at the final launch in that same immutable CDM stream. It can
/// select another input through a separate page, but the output stays
/// fixed so that each draw must consume the current nine positions.
struct VPhoneG14FrameCompute {
    let first: VPhoneG14Submission.Work
    let launch: VPhoneG14CDM.Launch
    let eventRing: UInt64
    let vertices: VPhoneG14VertexDispatch

    init(_ memory: VPhoneFrameMemory, graphics: VPhoneG14Graphics.Work, vertices: VPhoneG14VertexDispatch) throws {
        let item = try memory.inspectSubmission()
        guard let tail = try memory.decodeCommands().last, tail.callSite == nil,
              tail.dispatch.inputAddress == vertices.input, tail.dispatch.outputAddress == vertices.output,
              tail.dispatch.threads == 9, item.event == 67, item.eventNext == 0,
              item.next == 0, item.head == 0, item.stampValue == 512,
              item.eventState == graphics.eventState, item.eventMessage == graphics.eventMessage + 255 * 56 else {
            throw VPhoneT8110Error("Unexpected initial CDM vertex job")
        }
        self.first = item
        self.launch = tail
        self.eventRing = graphics.eventMessage
        self.vertices = vertices
    }

    /// Inspect all AP stores before allowing any new dispatch to write.
    /// Every continuation consumes exactly one new channel notification.
    func validatePending(_ memory: VPhoneFrameMemory, index n: UInt32) throws {
        let item = try memory.inspectSubmission()
        let launches = try memory.decodeCommands()
        let slot = (2 * n - 1) % 256
        let oldStamp = first.stampValue + (n - 1) * 256
        let fw = VPhoneDMA(memory.ram, .uat(contexts: memory.trace.contexts, context: 0))
        func word(_ address: UInt64) throws -> UInt32 { try fw.capture(at: address, count: 4).data.u32(0) }
        guard item.workAddress == first.workAddress, item.channelState == first.channelState,
              item.queuePointers == first.queuePointers, item.head == n % 4, item.next == n % 256,
              item.stamp == first.stamp, item.firmwareStamp == first.firmwareStamp,
              item.stampValue == oldStamp + 256, memory.completion?.stamp == oldStamp,
              try word(first.stamp) == oldStamp, try word(first.firmwareStamp) == oldStamp,
              item.event == first.event, item.eventState == first.eventState,
              item.eventMessage == eventRing + UInt64(slot) * 56, try word(first.eventState) == slot,
              item.commands.address == launch.address, item.commands.shaderBase == first.commands.shaderBase,
              item.commands.address + UInt64(item.commands.length) == first.commands.address + UInt64(first.commands.length),
              launches.count == 1, launches[0].dispatch.threads == 9,
              launches[0].dispatch.inputAddress == vertices.input + UInt64(n % 64) * 144,
              launches[0].dispatch.outputAddress == vertices.output else {
            throw VPhoneT8110Error("Unexpected CDM vertex submission at frame \(n + 1)")
        }
    }

    func validateCompleted(_ memory: VPhoneFrameMemory, index n: UInt32) throws {
        let fw = VPhoneDMA(memory.ram, .uat(contexts: memory.trace.contexts, context: 0))
        func word(_ address: UInt64) throws -> UInt32 { try fw.capture(at: address, count: 4).data.u32(0) }
        let value = first.stampValue + n * 256, head = n % 4
        let slot = (2 * n + 255) % 256
        let message = eventRing + UInt64(slot) * 56
        guard let report = memory.completion, report.channel == 2, report.event == first.event,
              report.head == head, report.stamp == value,
              try word(first.stamp) == value, try word(first.firmwareStamp) == value,
              try word(first.channelState) == n % 256, try word(first.channelState + 32) == n % 256,
              try word(first.queuePointers) == head, try word(first.queuePointers + 0x30) == head,
              try word(first.queuePointers + 0x40) == head,
              try word(message) == 1, try word(message + 12) == 8 else {
            throw VPhoneT8110Error("Incomplete CDM vertex job at frame \(n + 1)")
        }
    }
}
