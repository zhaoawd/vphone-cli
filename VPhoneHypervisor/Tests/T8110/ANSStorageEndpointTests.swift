import Foundation

func testANSStorageEndpoint(_ board: VPhoneD16Board) throws {
    let bus = try VPhoneD16Bus(board: board, storageProfile: .endpoint1)
    let client = try VPhoneRTKitDiagnostic(bus, .storage)
    let peer = try bus.coprocessor(.storage)
    let base = board.devices["ans"]!.base
    let nvme = board.storage.nvme.base
    try bus.attachANS(ram: VPhoneANSMemory().dma, image: Data(count: 4096), delays: .init(boot: 2))
    try bus.activate(.storage)
    func expect(_ value: UInt64) throws {
        try check(try client.receive() == .init(endpoint: 0, data: value))
    }
    func offline() throws {
        try bus.advanceANS()
        try check(try !peer.service.ready && !bus.irq && bus.read(nvme + 0x1300, size: 4) == 0)
        try rejects { _ = try bus.read(nvme + 0x1C, size: 4) }
        try rejects { try bus.write(nvme + 0x24910, size: 4, value: 0) }
    }
    func online() throws {
        try check(peer.service.ready && peer.service.started == [0x20])
        for _ in 0 ..< 2 {
            try check(try bus.read(nvme + 0x1300, size: 4) == 0)
            try bus.advanceANS()
        }
        try check(try bus.read(nvme + 0x1300, size: 4) == 0xDE71_CE55 && bus.read(nvme + 0x1C, size: 4) == 0)
        try rejects { try client.send(0x0081_0008_5555_0000, endpoint: 0x20) }
        try check(peer.pop() == nil && !peer.hasSubmission && !peer.service.canNotify)
    }
    let hello: UInt64 = 0x0010_0000_000C_000B, power: UInt64 = 0x0060_0000_0000_0220
    let powerReply: UInt64 = 0x0070_0000_0000_0020, start: UInt64 = 0x0050_0020_0000_0002
    let ap: UInt64 = 0x00B0_0000_0000_0020
    for startLast in [false, true] {
        try bus.write(base + 0x44, size: 4, value: 16)
        try expect(hello)
        try client.send(power)
        try rejects { _ = try client.receive() }
        try check(peer.service.iopPower == 0 && peer.service.started.isEmpty)
        try offline()
        try rejects { try client.send(start) }
        try client.send(0x0020_0000_000C_000C)
        try expect(0x0080_0000_0000_0001)
        try rejects { try client.send(0x0088_0000_0000_0000) }
        try client.send(0x0080_0000_0000_0001)
        try expect(0x0088_0001_0000_0001)
        try rejects { _ = try client.receive() }
        try offline()
        try client.send(0x0088_0001_0000_0000)
        try expect(powerReply)
        try rejects { _ = try client.receive() }
        try check(peer.service.iopPower == 0x20 && peer.service.endpointMapAcknowledged)
        try rejects { try client.send(0x0050_0021_0000_0002) }
        try rejects { try client.send(0x0050_0020_0000_0000) }
        try offline()
        if startLast {
            try client.send(ap)
            try expect(ap)
            try offline()
            try client.send(start)
        } else {
            try client.send(start)
            try offline()
            try client.send(ap)
            try expect(ap)
        }
        try online()
        let epoch = peer.epoch
        try client.send(0x00B0_0000_0000_0000)
        try expect(0x00B0_0000_0000_0000)
        try check(peer.epoch == epoch + 1)
        try offline()
        try client.send(ap)
        try expect(ap)
        try online()
        try bus.write(base + 0x44, size: 4, value: 0)
        try check(peer.service.started.isEmpty && peer.service.version == nil)
        try offline()
    }
    // Cancel the deferred reply. A later negotiation must not deliver
    // the previous IOP acknowledgment or select the management-only map.
    try bus.write(base + 0x44, size: 4, value: 16)
    try expect(hello)
    try client.send(power)
    try client.send(0x0060_0000_0000_0000)
    try expect(0x0070_0000_0000_0000)
    try client.send(0x0020_0000_000B_000B)
    try expect(0x0080_0000_0000_0001)
    try client.send(0x0080_0000_0000_0001)
    try expect(0x0088_0001_0000_0001)
    try client.send(0x0088_0001_0000_0000)
    try rejects { _ = try client.receive() }
    try client.send(ap)
    try expect(ap)
    try client.send(start)
    try offline()
    try client.send(power)
    try expect(powerReply)
    try online()
    try check(try bus.coprocessor(.graphics).service.started.isEmpty && bus.coprocessor(.display).service.started.isEmpty)
    let restarted = try client.start()
    try check(restarted.endpoints == [0x20] && restarted.version == 12)
    try online()

    // Compare a new power request with a retry of one sent before HELLO_REPLY.
    // Only an outstanding early request stays deferred across both map pages.
    for early in [false, true] {
        for pages in 0 ... 2 {
            var service = VPhoneRTKit(.storage, storageProfile: .endpoint1)
            if early { try check(try service.manage(power) == nil) }
            for page in 0 ... 2 {
                if page == pages {
                    let reply = try service.manage(0x0060_0000_0000_0020)
                    try check(reply == (early || pages == 0 ? nil : powerReply))
                }
                switch page {
                case 0: try check(try service.manage(0x0020_0000_000C_000C) == 0x0080_0000_0000_0001)
                case 1: try check(try service.manage(0x0080_0000_0000_0001) == 0x0088_0001_0000_0001)
                default:
                    let reply = try service.manage(0x0088_0001_0000_0000)
                    try check(reply == (early || pages == 0 ? powerReply : nil))
                }
            }
            try check(service.iopPower == 0x20 && service.endpointMapAcknowledged && !service.ready)
            try check(try service.manage(power) == powerReply)
        }
    }
    print("Verified six ANS IOP power request and retry sequences during RTKit endpoint negotiation")
}
