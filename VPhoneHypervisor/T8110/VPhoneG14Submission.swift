import Foundation

/// A doorbell in the Asahi G14 (13.2) reference profile. InitData and
/// queue metadata belong to firmware context zero. The actual encoder
/// and user pointers belong to the work command's application context.
struct VPhoneG14Submission: Codable {
    enum Layout: String, Codable { case asahi = "asahi-g14-13.2" }

    let layout: Layout
    var initData: UInt64
    var channel: UInt16

    struct Work: Encodable {
        let context: UInt16
        let channelState, queuePointers, workAddress: UInt64
        let consumer, next, head: UInt32
        let stamp, firmwareStamp: UInt64
        let stampValue: UInt32
        let eventState, eventMessage: UInt64
        let event, eventNext: UInt32
        let commands: VPhoneG14CDM
    }

    /// Firmware references occur as compact 40-bit, extended 44-bit
    /// and signed 64-bit addresses. Reject other high bits before masking.
    static func address(_ raw: UInt64) throws -> UInt64 {
        let high = raw >> 40
        guard raw & (1 << 39) != 0, high == 0 || high == 15 || high == 0xFF_FFFF else {
            throw VPhoneT8110Error("Invalid firmware reference 0x\(String(raw, radix: 16))")
        }
        return raw & ((1 << 40) - 1)
    }

    func decode(context: UInt16, memory: VPhoneAGXCommandMemory) throws -> Work {
        guard initData < 1 << 44, channel < 16, channel & 3 == 2,
              context > 0, context < 1024 else { throw VPhoneT8110Error("Invalid G14 compute notification") }

        let channels = try VPhoneG14Channels(initData, memory: memory)
        let pending = try channels.pending(channel, .compute)
        let queue = pending.queue
        guard queue.work.count == 1, queue.work[0].kind == .compute else {
            throw VPhoneT8110Error("Expected one unblocked compute work item")
        }
        let workAddress = try Self.address(queue.work[0].address)
        let work = try channels.read(workAddress, 0x29C)
        // Layout contains the post-13.0b4 counter and pre-G14X inline
        // ComputeInfo. ComputeInfo2 describes the end of this encoder.
        let start = work.u64(0x78), end = work.u64(0x22C)
        guard work.u32(0x10) == context, work.u32(0xB0) & 1 == 0, start < end,
              end <= 1 << 39, end - start <= 4096, (end - start).isMultiple(of: 4) else {
            throw VPhoneT8110Error("Unsupported compute context, helper or encoder range")
        }
        let commands = VPhoneG14CDM(layout: .g14, address: start, length: Int(end - start), shaderBase: work.u64(0xA0))
        let stamp = try Self.address(work.u64(0x288)), firmwareStamp = try Self.address(work.u64(0x290))
        guard stamp != firmwareStamp, stamp.isMultiple(of: 4), firmwareStamp.isMultiple(of: 4) else {
            throw VPhoneT8110Error("Expected separate aligned completion stamps")
        }
        let slot = try channels.eventSlot()
        return Work(context: context, channelState: pending.state, queuePointers: pending.pointers,
                    workAddress: workAddress, consumer: pending.consumer, next: pending.next, head: queue.head,
                    stamp: stamp, firmwareStamp: firmwareStamp, stampValue: work.u32(0x298),
                    eventState: slot.state, eventMessage: slot.message, event: queue.event,
                    eventNext: slot.next, commands: commands)
    }
}
