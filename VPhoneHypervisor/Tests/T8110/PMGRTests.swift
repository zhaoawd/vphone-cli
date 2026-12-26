import Foundation

func testPMGRLayout() throws {
    let windows: [VPhoneD16Device.Window] = [.init(index: 2, base: 0x10000, size: 0x4000)]
    func record(_ id: UInt8, _ parent: UInt8 = 0, virtual: Bool = false, slot: UInt8 = 1) -> Data {
        var data = Data(repeating: 0, count: 48)
        data[0] = virtual ? 16 : 0
        data[4] = parent
        data[10] = slot
        data[26] = id
        data[32] = 65 + id
        return data
    }
    func topology(_ input: Data, _ banks: [UInt32] = [2, 8, 0]) throws -> VPhonePMGRLayout {
        try VPhonePMGRLayout(records: input, registers: banks, windows: windows)
    }
    let root = record(1), child = record(2, 1, slot: 2), alias = record(3, 2, virtual: true)
    let layout = try topology(root + child + alias)
    try check(try layout.path([3, 2, 3]).map(\.address) == [0x10010, 0x10018])
    try rejects { _ = try layout.path([4]) }
    try rejects { _ = try topology(root.dropLast()) }
    try rejects { _ = try topology(root, [1, 0, 0]) }
    try rejects { _ = try topology(root, [2, 0x4000, 0]) }
    try rejects { _ = try topology(root, [2, 1, 0]) }
    try rejects { _ = try topology(root + root) }
    try rejects { _ = try topology(root + record(2)) }
    try rejects { _ = try topology(child) }
    try rejects { _ = try topology(record(1, 2) + child) }
    try rejects { _ = try topology(root, [2, 0]) }
    var pmgr = try VPhonePMGR(layout)
    try check(try pmgr.read(0x10010) == 0)
    try rejects { try pmgr.write(0x10018, 15) }
    try pmgr.write(0x10010, 15)
    try pmgr.write(0x10018, 15)
    try check(try pmgr.read(0x10018) == 0xFF)
    try rejects { try pmgr.write(0x10010, 0) }
    try rejects { try pmgr.write(0x10018, 0x8000_000F) }
    try rejects { try pmgr.write(0x10018, 3) }
    try rejects { try pmgr.write(0x10020, 15) }
    try check(try pmgr.read(0x10018) == 0xFF)
    try pmgr.write(0x10018, 0xF4)
    try check(try pmgr.read(0x10018) == 0x44)
    try pmgr.write(0x10018, 0)
    try pmgr.write(0x10010, 0)
    try check(try pmgr.read(0x10010) == 0)
}

func testTargetPMGR(_ board: VPhoneD16Board) throws {
    let layout = board.pmgr
    try check(layout.devices.count == 223)
    try check(layout.devices.filter { $0.address != nil }.count == 117)
    try check(board.devices["sgx"]?.clockGates == [259, 260])
    try check(board.devices["gfx-asc"]?.powerGates == [261])
    try check(board.devices["disp0"]?.clockGates == [369, 369, 370, 371])
    let gfx = try board.powerPath("gfx-asc")
    try check(gfx.map(\.name) == ["GFX"])
    try check(gfx[0].address == 0x23B70_03C8)
    try check(try board.powerPath("sgx").map(\.id) == gfx.map(\.id))
    try check(try board.powerPath("dcp").map(\.name) == ["RMX", "DISP0_SYS", "DISP0_FE", "DISP0_CPU0"])
    try check(try board.powerPath("ans").map(\.name) == ["IMX", "APCIE", "ANS", "APCIE_ST"])
    try check(try board.powerPath("uart0").last?.name == "UART0")
    try check(try board.powerPath("disp0").isEmpty)
    let bus = try VPhoneD16Bus(board: board)
    let power = gfx[0].address!, base = board.devices["gfx-asc"]!.base
    try rejects { try bus.write(base + 0x44, size: 4, value: 16) }
    try rejects { _ = try bus.read(power, size: 8) }
    try bus.write(power, size: 4, value: 15)
    try bus.write(base + 0x44, size: 4, value: 16)
    let asc = try bus.coprocessor(.graphics)
    let epoch = asc.epoch
    try check(asc.irqLevels[2])
    try bus.write(power, size: 4, value: 4)
    try rejects { _ = try bus.read(base + 0x48, size: 4) }
    try bus.write(power, size: 4, value: 15)
    try check(asc.epoch == epoch)
    try bus.write(power, size: 4, value: 0)
    try check(asc.epoch != epoch && !asc.irqLevels[2])
    try bus.write(power, size: 4, value: 15)
    try check(try bus.read(base + 0x48, size: 4) == 2)
    let ap = try VPhoneRTKitDiagnostic(bus, .graphics)
    _ = try ap.start()
    try ap.send(0x0081_0080_0000_4000, endpoint: 32)
    try ap.send(0x0083_0000_0000_0002, endpoint: 33)
    try check(asc.hasSubmission)
    try bus.write(power, size: 4, value: 0)
    try check(!asc.hasSubmission && asc.pop() == nil && !asc.service.ready)
}
