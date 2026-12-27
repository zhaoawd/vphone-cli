import Foundation

func testGFXWalk() throws {
    let page = VPhoneDeviceRAM.pageSize
    let base: UInt64 = 0x8_0007_C000
    let high: UInt64 = 0xFFFF_FF80_0000_0000
    let address = high + (5 << 36) + (117 << 25) + (2047 << 14) + 0x3FFF
    let tcr: UInt64 = 0x1_4019_8080
    var bytes = Data(count: 8 * page)
    let first = 5 * 8, second = page + 117 * 8, leaf = page * 2 + 2047 * 8
    bytes.putLE(base + UInt64(page) + 0x403, at: first)
    bytes.putLE(base + UInt64(2 * page) + 0x403, at: second)
    bytes.putLE(UInt64(0x0080_0008_0000_0403), at: leaf)
    func checkWalk(_ data: Data, va: UInt64, root: UInt64, control: UInt64) throws -> VPhoneGFXWalk {
        try VPhoneGFXWalk(address: va, control: control, root: root, base: base, tables: data)
    }
    let result = try checkWalk(bytes, va: address, root: base, control: tcr)
    try check(result.ipa == "0x800003fff" && result.path.count == 3)
    try check(result.path[0].entry == "0x80007c028")
    let resolved = try VPhoneGFXWalk.resolve(address: address, control: tcr, root: base, base: base, tables: bytes)
    try check(resolved.physical == result.physical && resolved.leafAddress == base + UInt64(leaf))
    try check(resolved.leaf == result.leaf && resolved.plainTables && result.plainTables)
    let before = bytes
    var alternate = bytes
    alternate.putLE(base + UInt64(page) + 3, at: first)
    try check(try !VPhoneGFXWalk.resolve(address: address, control: tcr, root: base,
                                         base: base, tables: alternate).plainTables)
    // Every page in the reservation can be a child, except the root
    // and a page already visited. Include the last eight-byte slot.
    for child in 0 ..< 8 {
        var moved = bytes
        moved.putLE(base + UInt64(child * page) + 0x403, at: second)
        if child < 2 {
            try rejects { _ = try checkWalk(moved, va: address, root: base, control: tcr) }
            try rejects { _ = try VPhoneGFXWalk.resolve(address: address, control: tcr, root: base,
                                                         base: base, tables: moved) }
            continue
        }
        let slot = child * page + 2047 * 8
        moved.putLE(bytes.u64(leaf), at: slot)
        let full = try checkWalk(moved, va: address, root: base, control: tcr)
        let quick = try VPhoneGFXWalk.resolve(address: address, control: tcr, root: base, base: base, tables: moved)
        try check(full.leafAddress == base + UInt64(slot) && quick.leafAddress == full.leafAddress)
        try check(full.physical == 0x8_0000_3FFF && quick.physical == full.physical)
    }
    try check(bytes == before)
    try rejects { _ = try checkWalk(bytes, va: high - 1, root: base, control: tcr) }
    try rejects { _ = try checkWalk(bytes, va: address, root: base + 8, control: tcr) }
    try rejects { _ = try checkWalk(bytes.dropLast(), va: address, root: base, control: tcr) }
    for bit in [16, 23, 30, 32] {
        try rejects { _ = try checkWalk(bytes, va: address, root: base, control: tcr ^ (1 << bit)) }
    }
    for (index, value): (Int, UInt64) in [(first, 0), (second, base + 3), (first, base + UInt64(bytes.count) + 3),
                                          (leaf, 1), (leaf, (1 << 36) + 3)] {
        var bad = bytes
        bad.putLE(value, at: index)
        try rejects { _ = try checkWalk(bad, va: address, root: base, control: tcr) }
    }
}

func testGFXImages(_ directory: URL) throws {
    let board = try VPhoneD16Board(directory: directory)
    try testGFXFIFO(board)
    try rejects { _ = try VPhoneGFXPlatform(board.devices["dcp"], inputs: .both) }
    let images = try VPhoneASCPreload.loadGFX(directory)
    try check(images.map(\.tag) == ["a000", "b000"])
    try check(images.map(\.codeBytes) == [0x54000, 0x60000])
    try check(images.map(\.memory.count) == [0xF8000, 0x104000])
    try check(images.map(\.uuid) == ["89EC20B2-9603-34F8-9868-F2800120D7AC", "F9B211D7-3630-334A-9A9B-18A5E1B123D0"])
    for image in images {
        try check(image.entryOffset == 0)
        try check(image.mapping.executableBytes == image.codeBytes && image.mapping.mappedBytes == image.memory.count)
        try check(image.mapping.writable == image.codeBytes ..< image.memory.count)
        try check(image.runtime == "RTKit_release-3514.0.15.release")
        try check(image.sections["_rtk_boot"]?.size == 3 * VPhoneDeviceRAM.pageSize)
        try check(image.sections["_rtk_page_tables"]?.size == 8 * VPhoneDeviceRAM.pageSize)
        try check(image.sections["_rtk_mtab"]?.size == 912)
        let tables = try VPhoneGFXTableWindow(image)
        try check(tables.base == 0 && tables.declaredSize == 0 && tables.count == 8 * VPhoneDeviceRAM.pageSize)
        try check(tables.offset == image.sections["_rtk_page_tables"]?.offset)
        try check(tables.offset >= image.codeBytes && tables.offset + tables.count <= image.memory.count)
        try check(image.memory[tables.offset ..< tables.offset + tables.count].allSatisfy { $0 == 0 })
        let base: UInt64 = 0x8_0000_0000
        let prepared = try VPhoneGFXTableWindow(image, guestBase: base)
        try testGuardLayout(image, prepared)
        try check(prepared.base == base + UInt64(tables.offset) && prepared.declaredSize == UInt64(tables.count))
        try check(tables.preload == image.memory && tables.parameters.isEmpty)
        try check(prepared.parameters.map(\.tag) == ["PTPB", "PTPS"])
        var original = prepared.preload
        let config = image.sections["_rtk_patchbay"]!
        let fields = try VPhoneGFXSyncFault.parameters(in: original, section: config)
        try check(fields.map(\.tag) == ["CpAd", "WrAd", "IOBA", "IOSZ"])
        try check(fields.map(\.width) == [8, 8, 8, 4] && fields.allSatisfy { $0.value == 0 })
        let cpuField = image.tag == "a000" ? 329327 : 378847
        try check(fields.map(\.offset) == [cpuField, cpuField + 16, cpuField + 57, cpuField + 73])
        let args = try VPhoneRTKitParameters(original[config.offset ..< config.offset + config.size])
        try check(try args.word("PTPB") == prepared.base && args.word("PTPS") == prepared.declaredSize)
        for field in prepared.parameters {
            try check(field.offset >= config.offset && field.offset + 8 <= config.offset + config.size)
            try check(original.u64(field.offset) == field.value && field.initial == 0)
            original.putLE(field.initial, at: field.offset)
        }
        try check(original == image.memory)
        for selection in [VPhoneGFXPlatform.Inputs.wrapper, .cpu, .both] {
            let platform = try VPhoneGFXPlatform(board.devices["gfx-asc"], inputs: selection)
            let configured = try VPhoneGFXTableWindow(image, guestBase: base, platform: platform)
            let tags = ["PTPB", "PTPS"] + (selection == .cpu ? [] : ["WrAd"]) + (selection == .wrapper ? [] : ["CpAd"])
            try check(configured.parameters.map(\.tag) == tags)
            let inputs = try VPhoneGFXSyncFault.parameters(in: configured.preload, section: config)
            try check(inputs.map(\.value) == [selection == .wrapper ? 0 : 0x2_0600_0000,
                                               selection == .cpu ? 0 : 0x2_0640_0000, 0, 0])
            var copy = configured.preload
            for field in configured.parameters {
                try check(field.initial == 0 && copy.u64(field.offset) == field.value)
                copy.putLE(field.initial, at: field.offset)
            }
            try check(copy == image.memory)
            try rejects { _ = try VPhoneGFXTableWindow(image, platform: platform) }
            try rejects { _ = try VPhoneGFXTableWindow(image, guestBase: base + 0x4000, platform: platform) }
        }
        try rejects { _ = try VPhoneGFXTableWindow(image, guestBase: 7) }
        try rejects { _ = try VPhoneGFXTableWindow(image, guestBase: UInt64.max - 0x3fff) }
    }
    let field = Data("BPTP".utf8) + Data([8, 0, 0, 0, 0, 0x40, 0, 0, 0, 0, 0, 0])
    let single = Data("TSET".utf8) + Data([1, 0, 0, 0, 7])
    let params = try VPhoneRTKitParameters(single + field)
    try check(try params.word("PTPB") == 0x4000)
    try rejects { _ = try params.word("TEST") }
    try rejects { _ = try params.word("PTPS") }
    try rejects { _ = try VPhoneRTKitParameters(field + field) }
    try rejects { _ = try VPhoneRTKitParameters(field.dropLast()) }
    try rejects { _ = try VPhoneRTKitParameters(Data(count: 8)) }
    try rejects { _ = try VPhoneRTKitParameters(single + field.prefix(5)) }
    let firmware = try VPhoneD16Firmware(manifest: Data(contentsOf: directory.appendingPathComponent("BuildManifest.plist")))
    let container = try Data(contentsOf: directory.appendingPathComponent(firmware.components["GFX"]!))
    try VPhoneD16Firmware.decoded(container) { bytes in
        let raw = UnsafeRawBufferPointer(bytes)
        let table = try VPhoneD16Firmware.archive(raw)
        let original = Data(raw[table["a000"]!])
        var changed = original
        changed[changed.count - 1] ^= 1
        try rejects { _ = try VPhoneASCPreload(member: changed, tag: "a000") }
        try rejects { _ = try VPhoneASCPreload(member: original, tag: "b000") }
        try rejects { _ = try VPhoneASCPreload(member: original.dropLast(), tag: "a000") }
        try check(images[0].memory == original[0x4000 ..< 0xFC000])
    }
}

private func testGuardLayout(_ image: VPhoneASCPreload, _ window: VPhoneGFXTableWindow) throws {
    let base = VPhoneASCPreload.isolatedBase
    let control = VPhoneARM64SysRegister(esr: 0x6231_BC82)!
    let el1 = VPhoneARM64SysRegister(esr: 0x6231_BC82 | (6 << 17))!
    let slot7 = VPhoneARM64SysRegister(esr: 0x6235_BC88)!
    func profile(_ mask: UInt64 = 0, locked: Bool = true) throws -> VPhoneSPRR {
        var state = VPhoneSPRR()
        try state.write(control, value: 1)
        try state.write(el1, value: 0xA0E5_8016_F030_C000 ^ mask)
        try state.write(slot7, value: 0xF6D8)
        if locked { try state.lockGFX(control, value: 0xF3) }
        return state
    }
    let page = VPhoneDeviceRAM.pageSize
    var tables = Data(count: window.count)
    tables.putLE(window.base + UInt64(page) + 0x403, at: 0)
    tables.putLE(window.base + UInt64(page * 2) + 0x403, at: page)
    for offset in stride(from: 0, to: image.memory.count, by: page) {
        let flags: UInt64 = offset < image.codeBytes ? 0x4C3 : 0x0060_0000_0000_0443
        tables.putLE(base + UInt64(offset) + flags, at: page * 2 + 8 * (offset / page))
    }
    let permissions = try profile()
    func layout(_ bytes: Data, _ state: VPhoneSPRR) throws -> VPhoneGFXGuardLayout {
        try VPhoneGFXGuardLayout(image: image, physical: base, permissions: state,
                                 control: 0x1_4019_8080, root: window.base, tables: bytes)
    }
    let verified = try layout(tables, permissions)
    try check(verified.textPages == image.codeBytes / page && verified.dataPages == 41)
    try check(verified.enters == [0xA94, 0xAA0, 0x1A2C] && verified.exits == [0xAD8, 0xB00])
    try rejects { _ = try layout(tables, profile(locked: false)) }
    for bit in [28, 30, 48, 50] { try rejects { _ = try layout(tables, profile(1 << bit)) } }
    for parent in [0, page] {
        var altered = tables
        altered.putLE(tables.u64(parent) | UInt64(1) << 59, at: parent)
        try rejects { _ = try layout(altered, permissions) }
    }
    let leaf = 2 * page
    for index in [0, image.codeBytes / page, image.memory.count / page - 1] {
        for bit in [0, 6, 7, 10, 14, 53, 54] {
            var altered = tables
            let at = leaf + index * 8
            altered.putLE(altered.u64(at) ^ (UInt64(1) << bit), at: at)
            try rejects { _ = try layout(altered, permissions) }
        }
    }
}

func testGFXVectorSetup() throws {
    let page = VPhoneDeviceRAM.pageSize
    let high: UInt64 = 0xFFFF_FF80_0000_0000, base = VPhoneASCPreload.isolatedBase
    let root = base + UInt64(page), tcr: UInt64 = 0x1_4019_8080
    var bytes = Data(count: 8 * page)
    bytes.putLE(root + UInt64(page) + 0x403, at: 0)
    bytes.putLE(root + UInt64(2 * page) + 0x403, at: page)
    bytes.putLE(base + 0x4c3, at: page * 2)
    var setup = VPhoneGFXVectorSetup()
    func write(_ crm: UInt64, _ op2: UInt64, _ value: UInt64, lock: UInt64 = 0xf3,
               read: Bool = false) throws -> Bool {
        let esr: UInt64 = 0x6231_bc00 | crm << 1 | op2 << 17 | (read ? 1 : 0)
        let reg = VPhoneARM64SysRegister(esr: esr)!
        return try setup.write(reg, value: value, config: lock, virtual: high, physical: base, text: page) {
            try VPhoneGFXWalk(address: $0, control: tcr, root: root, base: root, tables: bytes)
        }
    }
    try check(try !write(1, 2, 0x11, lock: 1) && !write(1, 2, 0x11, read: true))
    try check(try !write(1, 2, 9) && !write(8, 1, high + 0x40))
    try check(try write(1, 2, 0x11) && !write(1, 2, 0x11) && !write(10, 2, high + 0x800))
    for invalid in [high - 4, high + 2, high + UInt64(page), UInt64.max] {
        try check(try !write(8, 1, invalid))
    }
    bytes.putLE(base + UInt64(page) + 0x4c3, at: page * 2)
    try check(try !write(8, 1, high + 0x40) && setup.entry == nil)
    bytes.putLE(base + 0x4c3, at: page * 2)
    try check(try write(8, 1, high + 0x40) && !write(10, 2, high + 0x404))
    try check(try !write(1, 2, 9) && write(10, 2, high + 0x800))
    try check(try !setup.complete && !write(1, 2, 1) && write(1, 2, 9))
    try check(try setup.complete && !write(1, 2, 9) && !write(10, 2, high + 0x1000))
    try check(setup.entry?.walk.ipa == "0x800000040" && setup.vectors?.walk.ipa == "0x800000800")
}
