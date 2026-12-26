import Foundation

/// The lab serializes TA and its dependent render as one draw. Coalesce
/// their event bits. The AP cannot observe either stamp before the final
/// pixels, and a failed draw does not publish an intermediate success.
struct VPhoneG14Publication {
    typealias Write = (VPhoneDMA.Destination, Data)
    private let stages: [VPhoneG14Channels.Stage]
    private let controller: VPhoneASC
    private let peer: VPhoneRTKitDiagnostic?
    private let epoch: UInt64
    private let pages: [VPhoneDMA.Mapping]
    private let writes: [Write]
    var reservations: [VPhoneDMA.Mapping] { writes.map { $0.0.reservation } }

    init(_ stages: [VPhoneG14Channels.Stage], state: UInt64, message: UInt64, next: UInt32,
         firmware: VPhoneAGXCommandMemory, controller: VPhoneASC, peer: VPhoneRTKitDiagnostic?) throws {
        guard (1 ... 2).contains(stages.count), stages.allSatisfy({ $0.event < 128 }) else {
            throw VPhoneT8110Error("Invalid G14 event set")
        }
        self.stages = stages
        self.controller = controller
        self.peer = peer
        epoch = controller.epoch
        let pinned = firmware.mappings
        pages = pinned
        var flags = Data(count: 56)
        flags[0] = 1
        func word(_ value: UInt32) -> Data { withUnsafeBytes(of: value.littleEndian) { Data($0) } }
        var changes = [(UInt64, Data)]()
        for item in stages {
            flags[4 + Int(item.event / 8)] |= 1 << (item.event % 8)
            changes.append(contentsOf: [
                (item.stamp, word(item.stampValue)), (item.firmwareStamp, word(item.stampValue)),
                (item.queuePointers + 0x30, word(item.head)), (item.queuePointers, word(item.head)),
                (item.channelState, word(item.next)),
            ])
        }
        changes.append((message, flags))
        changes.append((state + 0x20, word(next)))
        writes = try changes.map { address, data in
            (try firmware.gpu.destination(at: address, count: data.count, protecting: pinned), data)
        }
        try validate()
    }

    func validate() throws {
        guard controller.epoch == epoch else { throw VPhoneT8110Error("GPU reset during submission") }
        for page in pages { try page.validate() }
        try VPhoneDMA.validate(writes)
    }

    func finish(pixels: [Write] = []) throws -> [VPhoneG14Completion.Report] {
        try validate()
        try controller.publishEvent(epoch: epoch) { try VPhoneDMA.commit(pixels + writes) }
        let notification = VPhoneASCMailbox.Message(endpoint: 0x20, data: 0x42 << 48)
        if let peer, try peer.receive() != notification {
            throw VPhoneT8110Error("Missing completion notification")
        }
        return stages.map {
            VPhoneG14Completion.Report(channel: $0.channel, event: $0.event, stamp: $0.stampValue,
                                       head: $0.head, notification: notification)
        }
    }

    static func graphics(_ graphics: VPhoneG14Graphics, _ submission: VPhoneG14Submission, context: UInt16,
                         layers: [VPhoneRenderLayer], firmware: VPhoneAGXCommandMemory, commands: VPhoneAGXCommandMemory,
                         bus: VPhoneD16Bus, guestSubmitted: Bool) throws -> (VPhoneG14VDM, Self) {
        let peer = guestSubmitted ? nil : try VPhoneRTKitDiagnostic(bus, .graphics)
        let controller = try bus.coprocessor(.graphics)
        let work = try graphics.decode(submission, context: context, layers: layers, memory: firmware, commands: commands)
        try peer?.send(0x83 << 48 | UInt64(graphics.tiler), endpoint: 0x21)
        try peer?.send(0x83 << 48 | UInt64(graphics.render), endpoint: 0x21)
        guard controller.hasGraphicsPair, controller.pop() == .doorbell(graphics.tiler),
              controller.pop() == .doorbell(graphics.render) else {
            throw VPhoneT8110Error("Expected G14 TA then 3D doorbell")
        }
        let publication = try Self([work.tiler, work.render], state: work.eventState, message: work.eventMessage,
                                   next: work.eventNext, firmware: firmware, controller: controller, peer: peer)
        return (work.commands, publication)
    }
}
