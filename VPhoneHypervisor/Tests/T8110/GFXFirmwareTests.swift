import Foundation

func testGFXImages(_ directory: URL) throws {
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
    }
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
