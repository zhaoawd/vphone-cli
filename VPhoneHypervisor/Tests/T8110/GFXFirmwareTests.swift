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
    try testGFXWalk()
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
        try check(prepared.base == base + UInt64(tables.offset) && prepared.declaredSize == UInt64(tables.count))
        try check(tables.preload == image.memory && tables.parameters.isEmpty)
        try check(prepared.parameters.map(\.tag) == ["PTPB", "PTPS"])
        var original = prepared.preload
        let config = image.sections["_rtk_patchbay"]!
        let args = try VPhoneRTKitParameters(original[config.offset ..< config.offset + config.size])
        try check(try args.word("PTPB") == prepared.base && args.word("PTPS") == prepared.declaredSize)
        for field in prepared.parameters {
            try check(field.offset >= config.offset && field.offset + 8 <= config.offset + config.size)
            try check(original.u64(field.offset) == field.value && field.initial == 0)
            original.putLE(field.initial, at: field.offset)
        }
        try check(original == image.memory)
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
