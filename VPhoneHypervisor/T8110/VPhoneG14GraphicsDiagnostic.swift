import Foundation

extension VPhoneFrameTrace {
    /// Extend the synthetic firmware page table with a separate region for
    /// two messages, three work items and two Start records. The AP still
    /// owns the compositing layout. The queue owns the VDM and attachment.
    func withGraphicsQueues(cyclic: Bool = false) throws -> Self {
        let base: UInt64 = 0x80_0000_0000, root: UInt64 = 0x8_00D8_0000
        let extra: UInt64 = 0x8_00DD_0000
        guard origin == .synthetic, ramBase == 0x8_0000_0000, ramSize == 16 << 20, context == 2,
              submission?.channel == 2, submission?.initData == base + 0x4000, graphics == nil,
              let source = geometry?.first, geometry?.count == 1, source.validLength,
              layers.indices.contains(source.layer),
              let pte = regions.firstIndex(where: { $0.address == root }),
              let fw = regions.firstIndex(where: { $0.address == root + 0xC000 }),
              regions[pte].data.count == 3 * 0x4000, regions[fw].data.count == 10 * 0x4000 else {
            throw VPhoneT8110Error("Expected a queued diagnostic with one VDM layer")
        }
        // The synthetic TA item carries the encoder address only. Check
        // the direct trace's declared extent before dropping that length.
        let gpu = try VPhoneDMA(makeRAM(), .uat(contexts: contexts, context: context))
        let command = try VPhoneG14VDM.command(at: source.address, length: source.length,
                                              read: VPhoneAGXCommandMemory(gpu).read)
        _ = try source.records(in: command)
        let target = layers[source.layer].source
        let extent = try target.byteCount()
        let x = (target.width + 31) / 32, y = (target.height + 31) / 32
        let tiles = UInt32((y - 1) << 12 | (x - 1))
        let start = base + 0x2C000
        let ta = start + 0x10000, draw = start + 0x14000
        let stamps = start + 0x18000, barrier = stamps + 0x100
        let first = start + 0x1C000, second = first + 0x200
        let tilemap: UInt64 = 0xE4_0000
        var table = regions[pte].data, header = regions[fw].data
        var data = Data(count: 8 * 0x4000)
        for i in 0 ..< 8 {
            let entry = 0x8000 + (11 + i) * 8
            guard table.u64(entry) == 0 else { throw VPhoneT8110Error("Occupied G14 firmware slot") }
            table.putLE((extra + UInt64(i * 0x4000)) | 0x00E0_0000_0000_0403, at: entry)
        }

        func write<T: FixedWidthInteger>(_ va: UInt64, _ value: T) {
            data.putLE(value, at: Int(va - start))
        }
        func channel(_ id: Int, _ item: UInt64, _ event: UInt32, _ stamp: UInt64,
                     _ record: UInt64, _ sequence: UInt64, _ value: UInt32) {
            let state = start + UInt64(id * 0x100), messages = start + UInt64((id + 1) * 0x4000)
            let queue = start + 0xC000 + UInt64(id * 0x1000)
            let pointers = queue + 0x200, ring = queue + 0x400
            let head = UInt32(id)
            header.putLE(state, at: 0x4000 + id * 16)
            header.putLE(messages, at: 0x4008 + id * 16)
            write(state, UInt32(255))
            // With one draw in flight, the AP can reuse both work records.
            // Each TA consumes one pointer and each 3D two (barrier, draw).
            for slot in (cyclic ? 0 : 255) ..< 256 {
                let message = messages + UInt64(slot * 64)
                write(message, UInt32(id))
                write(message + 4, queue)
                write(message + 12, UInt32((id + (slot + 1) * (id + 1)) % 4))
                write(message + 16, event)
            }
            write(queue, pointers)
            write(queue + 8, ring)
            write(pointers, UInt32(3))
            write(pointers + 0x30, UInt32(3))
            write(pointers + 0x40, head)
            write(pointers + 0x50, UInt32(4))
            for slot in 0 ..< 4 where cyclic || slot == 3 || (id == 1 && slot == 0) {
                write(ring + UInt64(slot * 8), id == 1 && slot % 2 == 1 ? barrier : item)
            }
            write(item, UInt32(id))
            write(item + 12, UInt32(context))
            write(record, stamp)
            write(record + 8, stamp + 4)
            write(record + 16, value)
            write(record + 20, event)
            write(stamp, value - 256)
            write(stamp + 4, value - 256)
            write(sequence + (id == 0 ? 0x2C : 0x3C), queue)
            write(sequence + (id == 0 ? 0x34 : 0x4C), UInt32(context))
        }
        channel(0, ta, 17, stamps, ta + 0x570, first, 0x300)
        channel(1, draw, 73, stamps + 8, draw + 0x8D0, second, 0x400)

        write(ta + 4, UInt64(1))
        write(ta + 0x50, tilemap)
        write(ta + 0xB0, source.address)
        write(ta + 0xE8, source.shaderBase)
        write(ta + 0x3D0, UInt16(target.width - 1))
        write(ta + 0x3D2, UInt16(target.height - 1))
        write(ta + 0x3D4, tiles)
        write(ta + 0x474, first)
        write(ta + 0x47C, UInt32(0x18C))
        write(ta + 0x480, UInt32(73))
        write(ta + 0x484, UInt32(0x300))
        write(first, UInt32(0x22))
        write(first + 4, ta + 0x3C4)
        write(first + 12, ta + 0x40)
        write(first + 0x54, ta + 0x488)
        write(first + 0x178, UInt64(1))

        write(barrier, UInt32(4))
        write(barrier + 4, stamps + 4)
        write(barrier + 12, UInt32(0x300))
        write(barrier + 16, UInt32(17))
        write(barrier + 20, UInt32(0x400))

        write(draw + 0x14, second)
        write(draw + 0x1C, UInt32(0x1A4))
        write(draw + 0x40, tilemap)
        write(draw + 0x50, UInt32(1))
        write(draw + 0x78, UInt64(x * y))
        write(draw + 0xB8, UInt32(target.width))
        write(draw + 0xBC, UInt32(target.height))
        write(draw + 0x190, tilemap)
        write(draw + 0x1F0, source.shaderBase)
        write(draw + 0x3F0, tiles)
        write(second, UInt32(0x24))
        write(second + 4, draw + 0x3C8)
        write(second + 12, draw + 0x80)
        write(second + 0x2C, draw + 0x88C)
        write(second + 0x34, draw + 0x8C8)
        write(second + 0x44, draw)
        write(second + 0x8C, target.address)
        write(second + 0x94, UInt32((extent + 127) / 128))
        write(second + 0x98, UInt16(0x17))
        write(second + 0x9A, UInt16(1))
        write(second + 0x18C, UInt32(1))

        var result = self
        result.regions[pte] = .init(address: root, data: table)
        result.regions[fw] = .init(address: root + 0xC000, data: header)
        result.regions.append(.init(address: extra, data: data))
        _ = try VPhoneCaptureRegion.validated(result.regions)
        result.geometry = nil
        result.graphics = VPhoneG14Graphics(tiler: 0, render: 1)
        return result
    }
}
