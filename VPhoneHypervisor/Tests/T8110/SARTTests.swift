import Foundation

func testSART() throws {
    let ram = try VPhoneDeviceRAM(base: 0x8_0000_0000, size: 0x10000)
    let sart = VPhoneSART3()
    let dma = VPhoneDMA(ram, .sart(sart))
    try rejects { _ = try sart.read(0) }
    sart.power(active: true)
    try rejects { _ = try dma.capture(at: ram.base, count: 4) }
    try rejects { try sart.write(0, 1) }
    try rejects { try sart.write(0, 0xFF) }
    try rejects { try sart.write(2, 0xFF) }
    try rejects { try sart.write(0x80, 1 << 30) }
    try rejects { try sart.write(0xC0, 0) }
    try rejects { _ = try sart.read(.max) }
    let base = UInt32(ram.base >> 12)
    for i: UInt64 in [0, 15] {
        try sart.write(0x40 + i * 4, base + (i == 0 ? 3 : 4))
        try sart.write(0x80 + i * 4, 1)
        try sart.write(i * 4, 0xFF)
        try check(try sart.read(i * 4) == 255)
    }
    let start = ram.base + 0x3000
    let data = Data(repeating: 0x72, count: 8192)
    let output = try dma.destination(at: start, count: data.count)
    try output.commit(data)
    try check(try dma.capture(at: start, count: 8192).data == data)
    try rejects { _ = try dma.capture(at: start - 1, count: data.count) }
    try rejects { _ = try dma.destination(at: start, count: data.count + 1) }
    try rejects { _ = try dma.capture(at: .max, count: 1) }
    try rejects { try sart.write(0x40, base) }
    let stale = try dma.destination(at: start, count: 4)
    try sart.write(0, 0)
    try rejects { _ = try dma.capture(at: start, count: 1) }
    try sart.write(0, 255)
    try rejects { try stale.commit(Data(count: 4)) }
    sart.power(active: false)
    try rejects { _ = try dma.capture(at: start, count: 1) }
    sart.power(active: true)
    try check(try dma.capture(at: start, count: 4).data == data.prefix(4))
    sart.power(active: false, reset: true)
    sart.power(active: true)
    try check(try sart.read(0x3C) == 0 && sart.read(0x40) == 0 && sart.read(0xBC) == 0)
    try rejects { _ = try dma.capture(at: start, count: 1) }
    try sart.write(0x40, base + 16)
    try sart.write(0x80, 1)
    try sart.write(0, 255)
    try rejects { _ = try dma.destination(at: ram.base + 0x10000, count: 1) }
}

func testStorageBoard(_ board: VPhoneD16Board) throws {
    let layout = board.storage
    try check(layout.queueEntries == 64 && layout.irq == 624 && layout.sartVersion == 3)
    try check(layout.nvme.base == 0x2_7BC_C0000 && layout.sart.base == 0x2_7BC_50000)
    let bus = try VPhoneD16Bus(board: board)
    let ram = try VPhoneDeviceRAM(base: 0x8_0000_0000, size: 0x4000)
    let dma = try bus.client(mapper: "sart-ans", bank: 0, ram: ram)
    try rejects { _ = try bus.client(mapper: "sart-ans", bank: 2, ram: ram) }
    let base = layout.sart.base
    try rejects { _ = try bus.read(base, size: 4) }
    try bus.activate(.storage)
    try bus.write(base + 64, size: 4, value: ram.base >> 12)
    try bus.write(base + 128, size: 4, value: 2)
    try bus.write(base, size: 4, value: 255)
    try check(try bus.read(base, size: 4) == 255)
    let stale = try dma.destination(at: ram.base, count: 8192)
    guard let power = try board.powerPath("ans").last?.address else { throw TestFailure("No ANS gate") }
    try bus.write(power, size: 4, value: 0)
    try bus.activate(.storage)
    try check(try bus.read(base, size: 4) == 0)
    try rejects { try stale.commit(Data(count: 8192)) }
}
