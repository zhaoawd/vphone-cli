import Foundation

func testFirmwareInventory() throws {
    let firmware = try VPhoneD16Firmware(manifest: manifest(variants: ["Customer Upgrade Install (IPSW)"]))
    try rejects { try firmware.verify(Data(), component: "GFX") }
    try rejects { try firmware.verify(Data(), component: "RestoreGFX") }
    var table = [UInt8](repeating: 0, count: 0x60)
    table[0x20 ..< 0x28] = Array("rkosftab".utf8)[...]
    table[0x28] = 2
    table[0x30 ..< 0x34] = Array("a000".utf8)[...]
    table[0x34] = 0x50
    table[0x38] = 8
    table[0x40 ..< 0x44] = Array("b000".utf8)[...]
    table[0x44] = 0x58
    table[0x48] = 8
    let files = try table.withUnsafeBytes { try VPhoneD16Firmware.archive($0) }
    try check(files == ["a000": 0x50 ..< 0x58, "b000": 0x58 ..< 0x60])
    try rejects { _ = try table.dropLast().withUnsafeBytes { try VPhoneD16Firmware.archive($0) } }
    table[0x44] = 0x55
    try rejects { _ = try table.withUnsafeBytes { try VPhoneD16Firmware.archive($0) } }
    table[0x44] = 0x58
    table[0x40] = 0x61
    try rejects { _ = try table.withUnsafeBytes { try VPhoneD16Firmware.archive($0) } }
    table[0x28] = 0xFF
    try rejects { _ = try table.withUnsafeBytes { try VPhoneD16Firmware.archive($0) } }
    try rejects { _ = try table.withUnsafeBytes { try VPhoneD16Firmware.filesetEntries($0) } }
}

private func manifest(variants: [String], chip: String = "0x8110", gpu: String = "Firmware/agx/armfw_g14p.im4p",
                      dcp: String = "Firmware/dcp/iphone14d1ydcp.im4p") throws -> Data {
    let identities: [[String: Any]] = variants.map { variant in
        [
            "ApChipID": chip, "ApBoardID": "0x08",
            "Info": ["DeviceClass": "d16ap", "Variant": variant],
            "Manifest": [
                "KernelCache": ["Info": ["Path": "kernelcache.release.iphone14"]],
                "DeviceTree": ["Info": ["Path": "Firmware/all_flash/DeviceTree.d16ap.im4p"], "Digest": Data(repeating: 0, count: 48)],
                "GFX": ["Info": ["Path": gpu]],
                "DCP": ["Info": ["Path": dcp]],
                "Ap,SecurePageTableMonitor": ["Info": ["Path": "Firmware/sptm.t8110.release.im4p"]],
                "Ap,TrustedExecutionMonitor": ["Info": ["Path": "Firmware/txm.iphoneos.release.im4p"]],
                "ANS": ["Info": ["Path": "Firmware/ansf.t8110.release.im4p"]],
                "SEP": ["Info": ["Path": "Firmware/all_flash/sep-firmware.d16.RELEASE.im4p"]],
            ],
        ]
    }
    return try PropertyListSerialization.data(fromPropertyList: [
        "ProductVersion": "27.0", "ProductBuildVersion": "24A437", "SupportedProductTypes": ["iPhone14,4"],
        "BuildIdentities": identities,
    ], format: .binary, options: 0)
}

func testD16Manifest() throws {
    let variant = "Customer Upgrade Install (IPSW)"
    let mixed = try manifest(variants: ["Research " + variant, variant])
    let firmware = try VPhoneD16Firmware(manifest: mixed)
    try check(firmware.components["GFX"] == "Firmware/agx/armfw_g14p.im4p")
    try rejects { _ = try VPhoneD16Firmware(manifest: manifest(variants: ["Research " + variant])) }
    try rejects { _ = try VPhoneD16Firmware(manifest: manifest(variants: [variant, variant])) }
    try rejects { _ = try VPhoneD16Firmware(manifest: manifest(variants: [variant], chip: "0xfe01")) }
    try rejects { _ = try VPhoneD16Firmware(manifest: manifest(variants: [variant], gpu: "Firmware/other.im4p")) }
    try rejects { _ = try VPhoneD16Firmware(manifest: manifest(variants: [variant], dcp: "Firmware/dcp/iphone14d1ydcp_restore.im4p")) }
    try rejects { try firmware.verifyTree(Data([1, 2, 3])) }
    try rejects {
        try [UInt8](repeating: 0, count: 7).withUnsafeBufferPointer { _ = try VPhoneD16Board(raw: $0) }
    }
}

func testTargetTree(_ directory: URL) throws {
    let board = try VPhoneD16Board(directory: directory)
    try testTargetPMGR(board)
    try testTargetDCP(board)
    try check(board.width == 1125 && board.height == 2436)
    try check(board.cpuTypes == ["E", "E", "E", "E", "P", "P"])
    try check(board.uart.interrupts == [639])
    try check(board.uart.base == 0x23520_0000)
    try check(board.aic.size == 0x20000)
    try check(board.devices["gfx-asc"]?.mappers == ["mapper-gfx-asc"])
    try check(board.devices["disp0"]?.mappers == ["mapper-disp0", "mapper-disp0-piodma"])
    try check(board.devices["ans"]?.mappers == ["sart-ans"])
    try check(board.templateSize == 249932)
    try check(board.dartMappers.count == 7)
    try check(board.dartMappers["mapper-dcp"]?.stream == 5)
    try check(board.dartMappers["mapper-dcp"]?.base == 0x8_0000_0000)
    try check(board.dartMappers["mapper-disp0"]?.stream == 0)
    try check(board.dartMappers["mapper-disp0"]?.size == 0xF_FFFF_0000)
    try check(board.dartMappers["mapper-disp0-piodma"]?.stream == 4)
    try check(board.dartMappers["mapper-scaler"]?.controller == "dart-scaler")
    try check(board.dartMappers["mapper-gfx-asc"] == nil)
    let bus = try VPhoneD16Bus(board: board)
    try bus.receive(73)
    try bus.write(board.uart.base + 4, size: 4, value: 0x1001)
    try bus.write(board.aic.base + 0x14, size: 4, value: 1)
    try check(!bus.irq)
    try bus.write(board.aic.base + 0x31CC, size: 4, value: 1 << 31)
    try check(bus.irq)
    try check(try bus.read(board.aic.base + 0x4000, size: 4) == 0x1027F)
    try check(!bus.irq)
    try check(try bus.read(board.uart.base + 0x24, size: 1) == 73)
    try bus.write(board.uart.base + 0x10, size: 4, value: 0x10)
    try bus.write(board.uart.base + 0x20, size: 1, value: 65)
    try check(bus.console == [65])
    let banks = board.devices["dart-disp0"]!.windows
    try check(banks.count == 2)
    let ram = try VPhoneDeviceRAM(base: 0x8_0000_0000, size: 0x10000)
    let display = try bus.client(mapper: "mapper-disp0", bank: 0, ram: ram)
    try rejects { _ = try bus.client(mapper: "mapper-gfx-asc", bank: 0, ram: ram) }
    try rejects { _ = try bus.client(mapper: "mapper-dcp", bank: 1, ram: ram) }
    try bus.write(banks[0].base + 0x1400, size: 4, value: 0x800001)
    try bus.write(banks[0].base + 0x1000, size: 4, value: 1)
    try bus.write(banks[0].base + 0xC00, size: 4, value: 1)
    try check(try bus.read(banks[1].base + 0xC00, size: 4) == 0)
    try check(try bus.read(banks[0].base + 0xC00, size: 4) == 1)
    try ram.storeWord(0x8000_0401, at: ram.base)
    try ram.storeWord(0x000F_FF00_8000_0801, at: ram.base + 0x4000)
    try ram.store(Data([9, 8, 7, 6]), at: ram.base + 0x8000)
    try check(try display.capture(at: 0, count: 4).data == Data([9, 8, 7, 6]))
    let frame = try display.destination(at: 0, count: 4)
    try bus.write(banks[0].base + 0x80, size: 4, value: 0)
    try rejects { try frame.commit(Data(repeating: 0, count: 4)) }
    try rejects { _ = try bus.read(board.aic.base, size: 1) }
    try rejects { _ = try bus.read(board.uart.base + board.uart.size, size: 1) }
    try rejects { _ = try bus.read(.max, size: 4) }
    try rejects { try bus.write(board.uart.base + 0x20, size: 8, value: 1) }
    print("Verified iPhone14,4 24A437 device tree and board links")
    try testReplayMemory(board)
    try testSharedDARTIRQ(board)
    try testD16Mailboxes(board)
    try testG14Submission(board)
    try testG14VDM(board)
    try testG14Loop(board)
    try testASCIOP(board)
    try testRTKitCrash()
    try testG14Graphics(board)
    try testStorageBoard(board)
    try testANS2(board)
    try testClusters(board)
}

private func testSharedDARTIRQ(_ board: VPhoneD16Board) throws {
    let bus = try VPhoneD16Bus(board: board)
    let ram = try VPhoneDeviceRAM(base: 0x8_0000_0000, size: 0x10000)
    let windows = board.devices["dart-disp0"]!.windows
    let bit: UInt64 = 1 << (469 % 32)
    let enable = board.aic.base + VPhoneAIC2.maskClear + 4 * (469 / 32)
    try bus.write(board.aic.base + 0x14, size: 4, value: 1)
    try bus.write(enable, size: 4, value: bit)
    for window in windows {
        let display = try bus.client(mapper: "mapper-disp0", bank: window.index, ram: ram)
        try bus.write(window.base + 0x1000, size: 4, value: 1)
        try bus.write(window.base + 0xC00, size: 4, value: 1)
        try rejects { _ = try display.capture(at: 0, count: 8) }
    }
    try check(bus.irq)
    try check(try bus.read(board.aic.base + VPhoneAIC2.event, size: 4) == 0x101D5)
    try bus.write(windows[0].base + 0x100, size: 4, value: 0x8000_0001)
    try bus.write(enable, size: 4, value: bit)
    try check(bus.irq)
    try bus.write(windows[1].base + 0x100, size: 4, value: 0x8000_0001)
    try check(!bus.irq)
}
