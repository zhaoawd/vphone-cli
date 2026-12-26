import Foundation

extension VPhoneFrameTrace {
    /// Synthetic reference firmware memory, separate from the application
    /// UAT context. Both submission rings and the event ring wrap on success.
    func withFirmwareQueue(cyclic: Bool = false) throws -> Self {
        guard origin == .synthetic, let stream = commandStream, stream.layout == .g14, submission == nil,
              let index = regions.firstIndex(where: { $0.address == contexts }), contexts == ramBase,
              regions[index].data.count >= 16, context == 2 else {
            throw VPhoneT8110Error("Expected diagnostic G14 CDM frame")
        }
        var result = self
        let root = ramBase + 0xD8_0000
        let page: UInt64 = 0x4000
        let base: UInt64 = 0x80_0000_0000
        var tables = Data(count: 3 * Int(page))
        var bytes = Data(count: 10 * Int(page))
        func descriptor(_ table: Int, _ slot: Int, _ value: UInt64) {
            let offset = table * Int(page) + slot * 8
            tables.withUnsafeMutableBytes { $0.storeBytes(of: value.littleEndian, toByteOffset: offset, as: UInt64.self) }
        }
        var contexts = regions[index].data
        contexts.withUnsafeMutableBytes { $0.storeBytes(of: (root | 1).littleEndian, toByteOffset: 8, as: UInt64.self) }
        result.regions[index] = .init(address: self.contexts, data: contexts)
        descriptor(0, 0, (root + page) | 3)
        descriptor(1, 0, (root + page * 2) | 3)
        for i in 0 ..< 10 {
            let address = root + page * UInt64(i + 3)
            descriptor(2, i + 1, address | 0x00E0_0000_0000_0403)
        }

        let initial = base + 0x4000, channels = base + 0x8000
        let state = base + 0xC000, messages = base + 0x10000
        let queue = base + 0x14000, pointers = queue + 0x200, ring = queue + 0x400
        let item = base + 0x18000, stamps = base + 0x1C000
        let events = base + 0x20000, eventRing = base + 0x24000
        func write<T: FixedWidthInteger>(_ va: UInt64, _ value: T) {
            let offset = Int(va - initial)
            bytes.withUnsafeMutableBytes { $0.storeBytes(of: value.littleEndian, toByteOffset: offset, as: T.self) }
        }
        write(initial + 24, channels)
        write(channels + 2 * 16, state)
        write(channels + 2 * 16 + 8, messages)
        write(channels + 13 * 16, events)
        write(channels + 13 * 16 + 8, eventRing)
        write(state, UInt32(255))
        write(state + 32, UInt32(0))
        write(events, UInt32(255))
        write(events + 32, UInt32(255))

        // A serial AP may reuse the same work only after consuming its event.
        for i in (cyclic ? 0 : 255) ... 255 {
            let message = messages + UInt64(i * 64)
            write(message, UInt32(2))
            write(message + 4, queue)
            write(message + 12, UInt32((i + 1) % 4))
            write(message + 16, UInt32(67))
        }
        write(queue, pointers)
        write(queue + 8, ring)
        write(pointers, UInt32(3))
        write(pointers + 0x30, UInt32(3))
        write(pointers + 0x40, UInt32(0))
        write(pointers + 0x50, UInt32(4))
        for i in (cyclic ? 0 : 3) ... 3 { write(ring + UInt64(i * 8), item) }
        write(item, UInt32(3))
        write(item + 0x10, UInt32(context))
        write(item + 0x78, stream.address)
        write(item + 0xA0, stream.shaderBase)
        write(item + 0x22C, stream.address + UInt64(stream.length))
        write(item + 0x288, stamps)
        write(item + 0x290, stamps + 4)
        write(item + 0x298, UInt32(512))
        write(stamps, UInt32(256))
        write(stamps + 4, UInt32(256))
        result.regions.append(.init(address: root, data: tables))
        result.regions.append(.init(address: root + 3 * page, data: bytes))
        result.commandStream = nil
        result.submission = VPhoneG14Submission(layout: .asahi, initData: initial, channel: 2)
        return result
    }
}
