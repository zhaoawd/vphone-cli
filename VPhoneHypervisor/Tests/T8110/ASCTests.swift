import Foundation

func testD16Mailboxes(_ board: VPhoneD16Board) throws {
    let bus = try VPhoneD16Bus(board: board)
    let irq: UInt64 = 612
    let gfx = board.devices["gfx-asc"]!.base
    let dcp = board.devices["dcp"]!.base
    let ans = board.devices["ans"]!.base
    for role in VPhoneRTKit.Role.allCases { try bus.activate(role) }
    try bus.write(board.aic.base + 0x14, size: 4, value: 1)
    try bus.write(board.aic.base + VPhoneAIC2.maskClear + 4 * (irq / 32), size: 4, value: 1 << (irq % 32))
    try bus.write(gfx + 0x44, size: 4, value: 0x10)
    try bus.write(dcp + 0x44, size: 4, value: 0x10)
    try check(bus.irq)
    try check(try bus.read(board.aic.base + VPhoneAIC2.event, size: 4) == 0x10000 + irq)
    try check(try bus.read(ans + 0x48, size: 4) == 2)
    try check(try bus.read(gfx + 0x8830, size: 8) == 0x0010_0000_000C_000B)
    try check(try bus.read(gfx + 0x8838, size: 8) == 0)
    try bus.write(board.aic.base + VPhoneAIC2.maskClear + 4 * (irq / 32), size: 4, value: 1 << (irq % 32))
    try check(!bus.irq)
    try check(try bus.read(dcp + 0x8114, size: 4) & 0x20000 == 0)
    try check(try bus.read(gfx + 0x8114, size: 4) & 0x20000 != 0)
    try rejects { _ = try bus.read(gfx + 0x8830, size: 4) }
    try bus.write(gfx + 0x8800, size: 8, value: 0x0020_0000_000B_000B)
    try bus.write(gfx + 0x8808, size: 8, value: 0)
    try check(bus.irq)
    try check(try bus.coprocessor(.graphics).service.version == 11)
    try check(try bus.coprocessor(.display).service.version == nil)
    try check(try bus.coprocessor(.storage).service.version == nil)
    let lab = try VPhoneD16Bus(board: board)
    let gfxSession = try VPhoneRTKitDiagnostic(lab, .graphics)
    let displaySession = try VPhoneRTKitDiagnostic(lab, .display)
    let storageSession = try VPhoneRTKitDiagnostic(lab, .storage)
    try check(try gfxSession.start().endpoints == [32, 33])
    try check(try displaySession.start().endpoints == [32, 55])
    try check(try storageSession.start().endpoints.isEmpty)
    try gfxSession.send(0x0081_0080_0000_4000, endpoint: 32)
    try gfxSession.send(0x0083_0000_0000_0002, endpoint: 33)
    let controller = try lab.coprocessor(.graphics)
    try check(controller.pop() == .initialize(0x80_0000_4000))
    try check(controller.pop() == .doorbell(2))
    let epoch = controller.epoch
    try rejects { try controller.publishEvent(epoch: epoch) { throw VPhoneT8110Error("Failed writeback") } }
    try rejects { _ = try gfxSession.receive() }
    try controller.publishEvent(epoch: epoch) {}
    try check(try gfxSession.receive() == .init(endpoint: 32, data: 0x0042_0000_0000_0000))
    _ = try gfxSession.start()
    try rejects { try controller.publishEvent(epoch: epoch) { throw TestFailure("Accepted stale completion") } }
    try displaySession.send(0x1234, endpoint: 55)
    try check(try lab.coprocessor(.display).pop() == .display(.init(endpoint: 55, data: 0x1234)))
}

func testASC() throws {
    try testRTKit()
    var asc = VPhoneASCMailbox()
    try check(try asc.read(0x48, 4) == 2)
    try check(asc.irqLevels == [false, false, false, false])
    try rejects { try asc.write(0x8800, 8, 1) }
    try asc.write(0x44, 4, 0x10)
    try check(try asc.read(0x48, 4) == 1)
    try check(asc.irqLevels == [false, true, false, true])
    try check(try asc.read(0x8110, 4) & (1 << 17) != 0)
    try rejects { try asc.write(0x8808, 8, 1) }
    try rejects { _ = try asc.read(0x8830, 8) }
    try rejects { try asc.write(0x8800, 4, 1) }
    try asc.write(0x8800, 8, 0x83_0000_0000_0007)
    try check(asc.receive() == nil)
    try asc.write(0x8808, 8, 0x21)
    try check(asc.irqLevels == [true, false, false, true])
    try check(asc.receive() == .init(endpoint: 0x21, data: 0x83_0000_0000_0007))
    try check(asc.receive() == nil)
    try asc.send(.init(endpoint: 0x20, data: 0x42_0000_0000_0000))
    try check(asc.irqLevels == [false, true, true, false])
    try rejects { _ = try asc.read(0x8838, 8) }
    try check(try asc.read(0x8830, 8) == 0x42_0000_0000_0000)
    try check(try asc.read(0x8830, 8) == 0x42_0000_0000_0000)
    try check(try asc.read(0x8838, 8) & 0xFF == 0x20)
    try rejects { _ = try asc.read(0x8838, 8) }
    try check(asc.irqLevels == [false, true, false, true])
    for i in 0 ..< 16 {
        try asc.send(.init(endpoint: 0, data: UInt64(i)))
    }
    try check(try asc.read(0x8114, 4) & (1 << 16) != 0)
    try rejects { try asc.send(.init(endpoint: 0, data: 17)) }
    try check(try asc.read(0x8114, 4) & (1 << 18) != 0)
    for i in 0 ..< 16 {
        try check(try asc.read(0x8830, 8) == UInt64(i))
        _ = try asc.read(0x8838, 8)
        try asc.send(.init(endpoint: 0, data: UInt64(i + 16)))
    }
    try check(try asc.read(0x8830, 8) == 16)
    try asc.write(0x44, 4, 0)
    try asc.write(0x44, 4, 16)
    try rejects { _ = try asc.read(0x8838, 8) }
    try check(try asc.read(0x8114, 4) == 0x20001)
    try asc.write(0x8114, 4, 0)
    try check(asc.irqLevels == [false, true, false, false])
    try rejects { try asc.send(.init(endpoint: 0x20, data: 11)) }
}

private func testRTKit() throws {
    let gfx = VPhoneASC(.graphics)
    func send(_ message: UInt64, _ endpoint: UInt8 = 0) throws {
        try gfx.write(0x8800, 8, message)
        try gfx.write(0x8808, 8, UInt64(endpoint))
    }
    func expect(_ message: UInt64) throws {
        try check(try gfx.read(0x8830, 8) == message)
        try check(try gfx.read(0x8838, 8) == 0)
    }
    try gfx.write(0x44, 4, 16)
    try expect(0x0010_0000_000C_000B)
    try rejects { try send(0x0020_0000_000D_000D) }
    try rejects { try send(0x0050_0020_0000_0002) }
    try send(0x0060_0000_0000_0220)
    try expect(0x0070_0000_0000_0020)
    try send(0x0020_0000_000C_000C)
    try expect(0x0080_0000_0000_0001)
    try rejects { try send(0x0088_0001_0000_0000) }
    try send(0x0080_0000_0000_0001)
    try expect(0x0088_0001_0000_0003)
    try send(0x0088_0001_0000_0000)
    try send(0x00B0_0000_0000_0020)
    try expect(0x00B0_0000_0000_0020)
    try check(gfx.service.ready)
    try rejects { try send(0x0050_0037_0000_0002) }
    try rejects { try send(0x0083_0000_0000_0008, 0x21) }
    try send(0x0050_0020_0000_0002)
    try send(0x0050_0021_0000_0002)
    try rejects { try send(0x0083_0000_0000_0008, 0x21) }
    try send(0x0081_0008_5555_0000, 0x20)
    try send(0x0083_0000_0000_0008, 0x21)
    try check(gfx.pop() == .initialize(0x8_5555_0000))
    try check(gfx.pop() == .doorbell(8))
    try check(gfx.pop() == nil)
    // No implicit successful completion when the firmware has no handler.
    try check(try gfx.read(0x8114, 4) & (1 << 17) != 0)
    try rejects { try send(0x0083_0000_0001_0008, 0x21) }
    try send(0x0030_0000_0000_00AB)
    try expect(0x0040_0000_0000_00AB)
    try gfx.write(0x44, 4, 0)
    try check(!gfx.service.ready && gfx.service.started.isEmpty)
    try gfx.write(0x44, 4, 16)
    try expect(0x0010_0000_000C_000B)
    try rejects { try send(0x0081_0008_5555_0000, 0x20) }
}
