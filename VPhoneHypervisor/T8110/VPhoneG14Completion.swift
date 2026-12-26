import Foundation

/// A single in-order submission from the lab AP peer. Keep event-ring
/// publication, both stamp updates and all consumer moves in one batch.
struct VPhoneG14Completion {
    struct Report: Encodable {
        let channel: UInt16
        let event, stamp, head: UInt32
        let notification: VPhoneASCMailbox.Message
    }

    let work: VPhoneG14Submission.Work
    private let channel: UInt16
    private let controller: VPhoneASC
    private let peer: VPhoneRTKitDiagnostic?
    private let epoch: UInt64
    private let writes: [(VPhoneDMA.Destination, Data)]
    var reservations: [VPhoneDMA.Mapping] { writes.map { $0.0.reservation } }

    init(_ notification: VPhoneG14Submission, context: UInt16,
         firmware: VPhoneAGXCommandMemory, bus: VPhoneD16Bus, guestSubmitted: Bool) throws {
        guard notification.initData < 1 << 44 else { throw VPhoneT8110Error("Invalid GFX InitData pointer") }
        peer = guestSubmitted ? nil : try VPhoneRTKitDiagnostic(bus, .graphics)
        _ = try peer?.start()
        controller = try bus.coprocessor(.graphics)
        epoch = controller.epoch
        try peer?.send(0x81 << 48 | notification.initData, endpoint: 0x20)
        try peer?.send(0x83 << 48 | UInt64(notification.channel), endpoint: 0x21)
        guard controller.hasSubmission, case let .initialize(initData) = controller.pop(),
              case let .doorbell(channel) = controller.pop(), initData == notification.initData,
              channel == notification.channel else {
            throw VPhoneT8110Error("Missing AGX InitData or doorbell")
        }
        self.channel = channel
        let request = VPhoneG14Submission(layout: notification.layout, initData: initData, channel: channel)
        let item = try request.decode(context: context, memory: firmware)
        work = item

        var flag = Data(count: 56)
        flag[0] = 1
        flag[4 + Int(item.event / 8)] = 1 << (item.event % 8)
        func word(_ value: UInt32) -> Data { withUnsafeBytes(of: value.littleEndian) { Data($0) } }
        let changes: [(UInt64, Data)] = [
            (item.stamp, word(item.stampValue)), (item.firmwareStamp, word(item.stampValue)),
            (item.queuePointers + 0x30, word(item.head)), (item.queuePointers, word(item.head)),
            (item.channelState, word(item.next)), (item.eventMessage, flag),
            (item.eventState + 0x20, word(item.eventNext)),
        ]
        let pages = firmware.mappings
        writes = try changes.map { address, data in
            let output = try firmware.gpu.destination(at: address, count: data.count, protecting: pages)
            return (output, data)
        }
        try validate()
    }

    func validate() throws {
        guard controller.epoch == epoch else { throw VPhoneT8110Error("GPU reset during submission") }
        try VPhoneDMA.validate(writes)
    }

    func finish() throws -> Report {
        try controller.publishEvent(epoch: epoch) { try VPhoneDMA.commit(writes) }
        let notification = VPhoneASCMailbox.Message(endpoint: 0x20, data: 0x42 << 48)
        if let peer, try peer.receive() != notification {
            throw VPhoneT8110Error("Missing completion notification")
        }
        return Report(channel: channel, event: work.event, stamp: work.stampValue,
                      head: work.head, notification: notification)
    }
}
