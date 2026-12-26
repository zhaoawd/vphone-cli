import Foundation

/// Paired G14 TA and 3D doorbells using the same InitData as compute.
/// Scope: one VDM stream, one color attachment, no auxiliary pipelines.
/// Only the two Start records are accepted as microsequence metadata.
struct VPhoneG14Graphics: Codable {
    var tiler, render: UInt16

    typealias Stage = VPhoneG14Channels.Stage
    struct Work: Encodable {
        let tiler, render: Stage
        let barrier, startTiler, startRender: UInt64
        let tilesX, tilesY, cacheLines: Int
        let eventState, eventMessage: UInt64
        let eventNext: UInt32
        let commands: VPhoneG14VDM
    }

    func decode(_ submission: VPhoneG14Submission, context: UInt16, layers: [VPhoneRenderLayer],
                memory: VPhoneAGXCommandMemory, commands: VPhoneAGXCommandMemory,
                reservingComputeSlot: Bool = false) throws -> Work {
        guard submission.channel < 16, submission.channel & 3 == 2,
              tiler == submission.channel - 2, render == submission.channel - 1,
              (1 ..< 1024).contains(context) else {
            throw VPhoneT8110Error("Expected one G14 channel group")
        }
        let channels = try VPhoneG14Channels(submission.initData, memory: memory)
        let ta = try channels.pending(tiler, .tiler)
        let draw = try channels.pending(render, .render)
        guard ta.queue.work.map(\.kind) == [.tiler], draw.queue.work.map(\.kind) == [.barrier, .render],
              ta.queue.event != draw.queue.event, ta.pointers != draw.pointers, ta.state != draw.state,
              let fence = draw.queue.work[0].barrier else {
            throw VPhoneT8110Error("Expected one TA and a dependent 3D work item")
        }
        let address = VPhoneG14Submission.address
        let a = try address(ta.queue.work[0].address)
        let b = try address(draw.queue.work[1].address)
        let c = try address(draw.queue.work[0].address)
        let t = try channels.read(a, 0x59C)
        let d = try channels.read(b, 0x8FC)
        guard t.u32(12) == context, d.u32(12) == context, t.u64(0x14) == d.u64(0x20),
              t.u64(0x24) == d.u64(0x28), t.u64(0x2C) == d.u64(0x30),
              t.u64(0x50) != 0, d.u64(0x40) == t.u64(0x50), d.u64(0x190) == d.u64(0x40),
              t.u64(0xE8) == d.u64(0x1F0), t.u32(0xF8) & 1 == 0, d.u32(0x200) & 1 == 0,
              d.u32(0x50) == 1, t.u32(0x3F0) == 0, d.u32(0x408) == 0,
              t.u32(0x47C) == 0x18C, d.u32(0x1C) == 0x1A4 else {
            throw VPhoneT8110Error("Inconsistent G14 work records or unsupported helper, sample count or sequence")
        }
        let first = try address(t.u64(0x474)), second = try address(d.u64(0x14))
        let startTA = try channels.read(first, 0x18C), start3D = try channels.read(second, 0x1A4)
        guard startTA.u32(0) == 0x22, start3D.u32(0) == 0x24,
              try address(startTA.u64(4)) == a + 0x3C4, try address(startTA.u64(12)) == a + 0x40,
              try address(startTA.u64(0x54)) == a + 0x488,
              try address(startTA.u64(0x2C)) == address(ta.queue.queue), startTA.u32(0x34) == context,
              startTA.u64(0x40) == t.u64(0x1C), startTA.u64(0x178) == t.u64(4),
              try address(start3D.u64(4)) == b + 0x3C8, try address(start3D.u64(12)) == b + 0x80,
              try address(start3D.u64(0x2C)) == b + 0x88C, try address(start3D.u64(0x34)) == b + 0x8C8,
              try address(start3D.u64(0x3C)) == address(draw.queue.queue),
              try address(start3D.u64(0x44)) == b, start3D.u32(0x4C) == context,
              start3D.u32(0x54) == startTA.u32(0x3C), start3D.u32(0x58) == t.u64(0x1C),
              start3D.u64(0x194) == d.u64(4) else {
            throw VPhoneT8110Error("Inconsistent G14 StartTA or Start3D references")
        }

        func stage(_ id: UInt16, _ pending: VPhoneG14Channels.Pending, _ work: UInt64,
                   _ bytes: Data, _ offset: Int) throws -> Stage {
            let stamp = try address(bytes.u64(offset)), firmwareStamp = try address(bytes.u64(offset + 8))
            let value = bytes.u32(offset + 16)
            guard bytes.u32(offset + 20) == pending.queue.event, value & 255 == 0,
                  try channels.read(stamp, 4).u32(0) &+ 256 == value,
                  try channels.read(firmwareStamp, 4).u32(0) &+ 256 == value else {
                throw VPhoneT8110Error("Inconsistent or stale G14 graphics stamps")
            }
            return Stage(channel: id, channelState: pending.state, queuePointers: pending.pointers,
                         workAddress: work, next: pending.next, head: pending.queue.head,
                         event: pending.queue.event, stamp: stamp, firmwareStamp: firmwareStamp, stampValue: value)
        }

        let tiling = try stage(tiler, ta, a, t, 0x570)
        let rendering = try stage(render, draw, b, d, 0x8D0)
        guard Set([tiling.stamp, tiling.firmwareStamp, rendering.stamp, rendering.firmwareStamp]).count == 4,
              try address(fence.stamp) == tiling.firmwareStamp, fence.event == tiling.event,
              fence.expected == tiling.stampValue, t.u32(0x480) == rendering.event,
              t.u32(0x484) == tiling.stampValue, try channels.read(c, 24).u32(20) == rendering.stampValue else {
            throw VPhoneT8110Error("3D barrier does not wait for this TA")
        }

        let width = Int(t.u16(0x3D0)) + 1, height = Int(t.u16(0x3D2)) + 1
        let x = (width + 31) / 32, y = (height + 31) / 32
        let tiles = UInt32((y - 1) << 12 | (x - 1))
        let matches = layers.indices.filter { layers[$0].source.address == start3D.u64(0x8C) }
        guard d.u32(0xB8) == width, d.u32(0xBC) == height, d.u64(0x78) == x * y,
              d.u32(0x3F0) == tiles, t.u32(0x3D4) == tiles,
              start3D.u32(0x18C) == 1, matches.count == 1, let layer = matches.first,
              layers[layer].operation == .copy else {
            throw VPhoneT8110Error("G14 tile grid or attachment mismatch")
        }
        let surface = layers[layer].source
        let cacheLines = (try surface.byteCount() + 127) / 128
        let encoder = t.u64(0xB0), shaderBase = t.u64(0xE8)
        guard surface.isBGRA, surface.width == width, surface.height == height, surface.stride == width * 4,
              surface.address < 1 << 39, start3D.u32(0x94) == cacheLines,
              encoder != 0, encoder < 1 << 39, encoder.isMultiple(of: 8),
              shaderBase < 1 << 39, shaderBase.isMultiple(of: 1 << 32) else {
            throw VPhoneT8110Error("Invalid G14 attachment extent, VDM or pipeline address")
        }
        let slot = try channels.eventSlot(reservingComputeSlot: reservingComputeSlot)
        // Retain every header page in the submitting context until the
        // final validation and fence writes, including later draw records.
        let length = try VPhoneG14VDM.scan { offset in
            try commands.read(encoder + UInt64(offset), 4).u32(0)
        }.length
        let vdm = VPhoneG14VDM(layout: .g14, address: encoder, length: length, shaderBase: shaderBase, layer: layer)
        return Work(tiler: tiling, render: rendering, barrier: c, startTiler: first, startRender: second,
                    tilesX: x, tilesY: y, cacheLines: cacheLines, eventState: slot.state,
                    eventMessage: slot.message, eventNext: slot.next, commands: vdm)
    }
}
