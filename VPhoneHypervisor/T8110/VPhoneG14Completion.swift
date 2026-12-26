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
    private let publication: VPhoneG14Publication
    var reservations: [VPhoneDMA.Mapping] { publication.reservations }
    init(_ notification: VPhoneG14Submission, context: UInt16,
         firmware: VPhoneAGXCommandMemory, bus: VPhoneD16Bus, guestSubmitted: Bool, continuing: Bool = false) throws {
        guard notification.initData < 1 << 44 else { throw VPhoneT8110Error("Invalid GFX InitData pointer") }
        let peer = guestSubmitted ? nil : try VPhoneRTKitDiagnostic(bus, .graphics)
        _ = try peer?.start()
        let controller = try bus.coprocessor(.graphics)
        try peer?.send(0x81 << 48 | notification.initData, endpoint: 0x20)
        try peer?.send(0x83 << 48 | UInt64(notification.channel), endpoint: 0x21)
        if continuing {
            guard guestSubmitted, controller.hasComputeDoorbell else {
                throw VPhoneT8110Error("Expected a single compute doorbell")
            }
        } else {
            guard controller.hasSubmission, controller.pop() == .initialize(notification.initData) else {
                throw VPhoneT8110Error("Missing AGX InitData")
            }
        }
        let channel = notification.channel
        guard controller.pop() == .doorbell(channel) else {
            throw VPhoneT8110Error("Missing AGX InitData or doorbell")
        }
        let item = try notification.decode(context: context, memory: firmware)
        work = item
        let stage = VPhoneG14Channels.Stage(channel: channel, channelState: item.channelState,
                                            queuePointers: item.queuePointers, workAddress: item.workAddress,
                                            next: item.next, head: item.head, event: item.event, stamp: item.stamp,
                                            firmwareStamp: item.firmwareStamp, stampValue: item.stampValue)
        publication = try VPhoneG14Publication([stage], state: item.eventState, message: item.eventMessage,
                                               next: item.eventNext, firmware: firmware, controller: controller, peer: peer)
    }

    func validate() throws { try publication.validate() }

    func finish() throws -> Report { try publication.finish()[0] }
}
