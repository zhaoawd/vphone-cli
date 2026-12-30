import Foundation

func testH26GFXWalk() throws {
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
    func checkWalk(_ data: Data, va: UInt64, root: UInt64, control: UInt64) throws -> VPhoneH26GFXWalk {
        try VPhoneH26GFXWalk(address: va, control: control, root: root, base: base, tables: data)
    }
    let result = try checkWalk(bytes, va: address, root: base, control: tcr)
    let resolved = try VPhoneH26GFXWalk.resolve(address: address, control: tcr, root: base, base: base, tables: bytes)
    try check(result.ipa == "0x800003fff" && result.path.count == 3)
    try check(resolved.physical == result.physical && resolved.leaf == result.leaf && resolved.plainTables == result.plainTables)
    try check(result.path[0].entry == "0x80007c028")
    try rejects { _ = try checkWalk(bytes, va: high - 1, root: base, control: tcr) }
    try rejects { _ = try VPhoneH26GFXWalk.resolve(address: high - 1, control: tcr, root: base, base: base, tables: bytes) }
    try rejects { _ = try checkWalk(bytes, va: address, root: base + 8, control: tcr) }
    try rejects { _ = try VPhoneH26GFXWalk.resolve(address: address, control: tcr, root: base + 8, base: base, tables: bytes) }
    try rejects { _ = try checkWalk(bytes.dropLast(), va: address, root: base, control: tcr) }
    try rejects { _ = try VPhoneH26GFXWalk.resolve(address: address, control: tcr, root: base, base: base, tables: bytes.dropLast()) }
    for bit in [16, 23, 30, 32] {
        try rejects { _ = try checkWalk(bytes, va: address, root: base, control: tcr ^ (1 << bit)) }
        try rejects { _ = try VPhoneH26GFXWalk.resolve(address: address, control: tcr ^ (1 << bit), root: base, base: base, tables: bytes) }
    }
    for (index, value): (Int, UInt64) in [(first, 0), (second, base + 3), (first, base + UInt64(bytes.count) + 3),
                                          (leaf, 1), (leaf, (1 << 36) + 3)] {
        var bad = bytes
        bad.putLE(value, at: index)
        try rejects { _ = try checkWalk(bad, va: address, root: base, control: tcr) }
        try rejects { _ = try VPhoneH26GFXWalk.resolve(address: address, control: tcr, root: base, base: base, tables: bad) }
    }

    // External L1[2] shared-region walk (used by G14P Gx2S) and its rejections.
    let sgx = VPhoneD16Device(compatible: "gpu,t8110",
                              windows: [.init(index: 0, base: 0x2_0400_0000, size: 0x400_0000)],
                              interrupts: [], mappers: [], clockGates: [], powerGates: [])
    let uat = try VPhoneGFXUATLayout(physical: VPhoneASCPreload.isolatedBase, sgx: sgx, variant: .minimal)
    var withExt = bytes
    withExt.putLE(uat.sharedL2Base | 0x403, at: 2 * 8)
    let fenderVA = VPhoneGFXUATLayout.fenderVA + 0x1C
    try rejects { _ = try checkWalk(withExt, va: fenderVA, root: base, control: tcr) }
    let extWalk = try VPhoneH26GFXWalk(address: fenderVA, control: tcr, root: base, base: base,
                                    tables: withExt, external: uat.externalWalkTable)
    try check(extWalk.physical == 0x2_0400_001C && extWalk.ipa == "0x20400001c" && extWalk.path.count == 3)
    try check(extWalk.plainTables && extWalk.leaf == (0x2_0400_0000 | VPhoneGFXUATLayout.sharedMMIOLeafFlags))
    // Wrong external l1Index or mismatched base must reject.
    try rejects {
        _ = try VPhoneH26GFXWalk(address: fenderVA, control: tcr, root: base, base: base, tables: withExt,
                              external: .init(l1Index: 3, base: uat.sharedL2Base, tables: uat.sharedTables))
    }
    try rejects {
        _ = try VPhoneH26GFXWalk(address: fenderVA, control: tcr, root: base, base: base, tables: withExt,
                              external: .init(l1Index: 2, base: uat.sharedL2Base + UInt64(page), tables: uat.sharedTables))
    }
    try testGFXUATLayout(sgx: sgx)
}

private func testGFXUATLayout(sgx: VPhoneD16Device) throws {
    let base = VPhoneASCPreload.isolatedBase
    let page = VPhoneDeviceRAM.pageSize
    try rejects { _ = try VPhoneGFXUATLayout(physical: base, sgx: nil, variant: .minimal) }
    try rejects {
        _ = try VPhoneGFXUATLayout(physical: base,
                                   sgx: .init(compatible: "gpu,other", windows: sgx.windows,
                                              interrupts: [], mappers: [], clockGates: [], powerGates: []),
                                   variant: .minimal)
    }
    try rejects { _ = try VPhoneGFXUATLayout(physical: base + 4, sgx: sgx, variant: .minimal) }

    let bootOnly = try VPhoneGFXUATLayout(physical: base, sgx: sgx, variant: .bootOnly)
    let badMsg = try VPhoneGFXUATLayout(physical: base, sgx: sgx, variant: .badMessage)
    let badMagic = try VPhoneGFXUATLayout(physical: base, sgx: sgx, variant: .badMagic)
    let noHostMap = try VPhoneGFXUATLayout(physical: base, sgx: sgx, variant: .hostMapDisabled)
    let minimal = try VPhoneGFXUATLayout(physical: base, sgx: sgx, variant: .minimal)
    try check(bootOnly.initMessage == nil)
    try check(badMsg.initMessage == 0x0080_0FA0_0000_0000)
    try check(badMagic.initMessage == 0x0081_0FA0_0000_0000 && badMagic.initialSharedData.u64(0) == 0)
    try check(noHostMap.initMessage == 0x0081_0FA0_0000_0000 &&
              noHostMap.initialSharedData.u64(0) == VPhoneGFXUATLayout.initDataMagic &&
              noHostMap.initialSharedData.u32(0x2C) == 0)
    try check(minimal.initMessage == 0x0081_0FA0_0000_0000 &&
              minimal.initialSharedData.u64(0) == VPhoneGFXUATLayout.initDataMagic &&
              minimal.initialSharedData.u32(0x2C) == 1 &&
              minimal.initialSharedData.u64(0xA8) == VPhoneGFXUATLayout.sharedRegionVABase + UInt64(4 * page))
    let fenderEntry = 2 * page + VPhoneGFXUATLayout.ioMappingsOffset +
        VPhoneGFXUATLayout.fenderRegionIndex * VPhoneGFXUATLayout.ioMappingStride
    try check(minimal.initialSharedData.u64(fenderEntry) == 0x2_0400_0000 &&
              minimal.initialSharedData.u64(fenderEntry + 8) == VPhoneGFXUATLayout.fenderVA &&
              minimal.initialSharedData.u64(fenderEntry + 16) == UInt64(page))

    var ppl = minimal.initialPPL
    ppl.putLE(VPhoneGFXUATLayout.pplHandoffMagic, at: 8)
    ppl.putLE(UInt32.max, at: 0x18)
    var sharedData = minimal.initialSharedData
    sharedData.putLE(UInt32(1), at: 4 * page + 0x04)
    sharedData.putLE(UInt32(1), at: 4 * page + 0x10)
    let report = try minimal.report(gptbat: Data(count: page), ppl: ppl, sharedData: sharedData)
    try check(report.pplHandoff.magicMatched && report.pplHandoff.activeContext == UInt32.max &&
              report.pplHandoff.sleeping == 0 && report.fwStatus.bannerPrinted == 1 &&
              report.fwStatus.initStarted == 1 && report.fwStatus.initComplete == 0 &&
              report.sharedDataChangedPages == 1 && report.gptbatNonzeroBytes == 0 &&
              report.gpuPowerState == nil && report.fwctrlReadPointer == nil &&
              report.fwctrlWritePointer == nil && report.flushSlotContext == nil &&
              report.flushSlotState == nil)
    try rejects { _ = try minimal.report(gptbat: Data(), ppl: ppl, sharedData: sharedData) }

    // H9 grounded Fender sub-region & fwctrl flush layout variants.
    try rejects { _ = try VPhoneGFXUATLayout(physical: base, sgx: sgx, variant: .fenderPower) }
    let sgxPower = VPhoneD16Device(compatible: "gpu,t8110",
                                   windows: [.init(index: 0, base: 0x2_0400_0000, size: 0x400_0000),
                                             .init(index: 1, base: 0x2_04D0_0000, size: 0x2_0000)],
                                   interrupts: [], mappers: [], clockGates: [], powerGates: [])
    try rejects { _ = try VPhoneGFXUATLayout(physical: base, sgx: sgxPower, variant: .fwctrlFlush(context: 0x41, pending: true)) }
    let fenderPower = try VPhoneGFXUATLayout(physical: base, sgx: sgxPower, variant: .fenderPower)
    try check(fenderPower.fenderVA == VPhoneGFXUATLayout.fenderVA + UInt64(page) &&
              fenderPower.fenderPhysical == 0x2_04D0_4000 &&
              fenderPower.initMessage == 0x0081_0FA0_0000_0000 && fenderPower.doorbellMessage == nil)
    try check(fenderPower.initialSharedData.u64(page + 0x26C) == VPhoneGFXUATLayout.sharedRegionVABase + UInt64(12 * page))
    func checkIOMapping(_ layout: VPhoneGFXUATLayout, index: Int, phys: UInt64, virt: UInt64, size: UInt64) throws {
        let entry = 2 * page + VPhoneGFXUATLayout.ioMappingsOffset + index * VPhoneGFXUATLayout.ioMappingStride
        try check(layout.initialSharedData.u64(entry) == phys &&
                  layout.initialSharedData.u64(entry + 8) == virt &&
                  layout.initialSharedData.u64(entry + 16) == size)
    }
    try checkIOMapping(fenderPower, index: VPhoneGFXUATLayout.dfenderMGPURegionIndex,
                       phys: 0x2_04D0_0000, virt: VPhoneGFXUATLayout.fenderVA, size: UInt64(page))
    try checkIOMapping(fenderPower, index: VPhoneGFXUATLayout.fenderRegionIndex,
                       phys: 0x2_04D0_4000, virt: VPhoneGFXUATLayout.fenderVA + UInt64(page), size: UInt64(3 * page))
    try checkIOMapping(fenderPower, index: VPhoneGFXUATLayout.gcpmsRegionIndex,
                       phys: 0x2_04D1_0000, virt: VPhoneGFXUATLayout.fenderVA + UInt64(4 * page), size: UInt64(page))
    try checkIOMapping(fenderPower, index: VPhoneGFXUATLayout.gmgifafRegionIndex,
                       phys: 0x2_04D6_1000, virt: VPhoneGFXUATLayout.fenderVA + UInt64(5 * page) + 0x1000, size: 0x1000)
    var extTables = Data(count: 8 * page)
    let root: UInt64 = 0x8_0007_C000
    extTables.putLE(fenderPower.sharedL2Base | 0x403, at: 2 * 8)
    for (va, expectedPA): (UInt64, UInt64) in [
        (VPhoneGFXUATLayout.fenderVA + 0x1780, 0x2_04D0_1780),
        (VPhoneGFXUATLayout.fenderVA + UInt64(page) + 0x1C, 0x2_04D0_401C),
        (VPhoneGFXUATLayout.fenderVA + UInt64(4 * page) + 0x100, 0x2_04D1_0100),
        (VPhoneGFXUATLayout.fenderVA + UInt64(5 * page) + 0x1070, 0x2_04D6_1070),
    ] {
        let walked = try VPhoneH26GFXWalk(address: va, control: 0x1_4019_8080, root: root, base: root,
                                       tables: extTables, external: fenderPower.externalWalkTable)
        try check(walked.plainTables && walked.physical == expectedPA &&
                  (walked.leaf & 0xFFFF_0000_0000_0FFF) == VPhoneGFXUATLayout.sharedMMIOLeafFlags)
    }
    var powerShared = fenderPower.initialSharedData
    powerShared.putLE(UInt32(4), at: 9 * page + 0x10)
    let powerReport = try fenderPower.report(gptbat: Data(count: page), ppl: ppl, sharedData: powerShared)
    try check(powerReport.gpuPowerState == 4 && powerReport.fwctrlReadPointer == nil &&
              powerReport.fwctrlWritePointer == nil && powerReport.flushSlotContext == nil &&
              powerReport.flushSlotState == nil)

    for (ctx, pending): (UInt32, Bool) in [(VPhoneGFXUATLayout.kernelFlushContext, true),
                                           (VPhoneGFXUATLayout.inactiveUserFlushContext, true),
                                           (VPhoneGFXUATLayout.kernelFlushContext, false)] {
        let flushLayout = try VPhoneGFXUATLayout(physical: base, sgx: sgxPower,
                                                 variant: .fwctrlFlush(context: ctx, pending: pending))
        try check(flushLayout.doorbellMessage == VPhoneGFXUATLayout.fwctrlDoorbellMessage)
        try check(flushLayout.initialSharedData.u32(2 * page + 0x1088) == 1)
        let ringVA = VPhoneGFXUATLayout.sharedRegionVABase + UInt64(12 * page)
        try check(flushLayout.initialSharedData.u64(5 * page + 0x4BE0) == ringVA + UInt64(VPhoneGFXUATLayout.fwctrlRingHeaderOffset) &&
                  flushLayout.initialSharedData.u64(5 * page + 0x4BE8) == ringVA + UInt64(VPhoneGFXUATLayout.fwctrlRingEntriesOffset))
        let ringPage = 12 * page
        try check(flushLayout.initialSharedData.u32(ringPage + VPhoneGFXUATLayout.fwctrlRingHeaderOffset) == 0 &&
                  flushLayout.initialSharedData.u32(ringPage + VPhoneGFXUATLayout.fwctrlRingHeaderOffset + 0x10) == 1 &&
                  flushLayout.initialSharedData.u32(ringPage + VPhoneGFXUATLayout.fwctrlRingEntriesOffset + 0x0C) == ctx)
        let slot = VPhoneGFXUATLayout.pplFlushSlotBaseOffset + Int(ctx) * VPhoneGFXUATLayout.pplFlushSlotStride
        try check(flushLayout.initialPPL.u32(slot) == (pending ? 1 : 0) &&
                  flushLayout.initialPPL.u64(slot + 0x08) == VPhoneGFXUATLayout.sharedRegionVABase &&
                  flushLayout.initialPPL.u64(slot + 0x10) == UInt64(page))
        var flushPPL = flushLayout.initialPPL
        flushPPL.putLE(VPhoneGFXUATLayout.pplHandoffMagic, at: 8)
        if pending { flushPPL.putLE(UInt32(2), at: slot) }
        var flushShared = flushLayout.initialSharedData
        flushShared.putLE(UInt32(4), at: 9 * page + 0x10)
        if pending { flushShared.putLE(UInt32(1), at: ringPage + VPhoneGFXUATLayout.fwctrlRingHeaderOffset) }
        let flushReport = try flushLayout.report(gptbat: Data(count: page), ppl: flushPPL, sharedData: flushShared)
        try check(flushReport.gpuPowerState == 4 &&
                  flushReport.fwctrlReadPointer == (pending ? 1 : 0) &&
                  flushReport.fwctrlWritePointer == 1 &&
                  flushReport.flushSlotContext == ctx &&
                  flushReport.flushSlotState == (pending ? 2 : 0))
    }
}

func testH26GFXImages(_ directory: URL) throws {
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
        try check(image.sharedData?.offset == image.memory.count - 0x8000 && image.sharedData?.size == 0x8000)
        let tables = try VPhoneH26GFXTableWindow(image)
        try check(tables.base == 0 && tables.declaredSize == 0 && tables.count == 8 * VPhoneDeviceRAM.pageSize)
        try check(tables.offset == image.sections["_rtk_page_tables"]?.offset)
        try check(tables.offset >= image.codeBytes && tables.offset + tables.count <= image.memory.count)
        try check(image.memory[tables.offset ..< tables.offset + tables.count].allSatisfy { $0 == 0 })
        let base: UInt64 = 0x8_0000_0000
        let prepared = try VPhoneH26GFXTableWindow(image, guestBase: base)
        try testGuardLayout(image, prepared)
        try check(prepared.base == base + UInt64(tables.offset) && prepared.declaredSize == UInt64(tables.count))
        try check(tables.preload == image.memory && tables.parameters.isEmpty)
        try check(prepared.parameters.map(\.tag) == ["PTPB", "PTPS"])
        var original = prepared.preload
        let config = image.sections["_rtk_patchbay"]!
        let platformParams = try VPhoneH26GFXSyncFault.platformParameters(in: image.memory, section: config)
        try check(platformParams.map(\.tag) == ["CpAd", "WrAd", "IOBA", "IOSZ"])
        try check(platformParams.allSatisfy { $0.value == 0 })
        let args = try VPhoneRTKitParameters(original[config.offset ..< config.offset + config.size])
        try check(try args.word("PTPB") == prepared.base && args.word("PTPS") == prepared.declaredSize)
        for field in prepared.parameters {
            try check(field.offset >= config.offset && field.offset + 8 <= config.offset + config.size)
            try check(original.u64(field.offset) == field.value && field.initial == 0)
            original.putLE(field.initial, at: field.offset)
        }
        try check(original == image.memory)
        let board = try VPhoneD16Board(directory: directory)
        let platform = try VPhoneH26GFXTableWindow.Platform(device: board.devices["gfx-asc"]!)
        try check(platform.wrapperBase == 0x2_0640_0000 && platform.cpuBase == 0x2_0600_0000)
        let withPlatform = try VPhoneH26GFXTableWindow(image, guestBase: base, platform: platform)
        try check(withPlatform.parameters.map(\.tag) == ["PTPB", "PTPS", "WrAd", "CpAd"])
        let withArgs = try VPhoneRTKitParameters(withPlatform.preload[config.offset ..< config.offset + config.size])
        try check(try withArgs.word("WrAd") == 0x2_0640_0000 && withArgs.word("CpAd") == 0x2_0600_0000)
        try check(try withArgs.word("IOBA") == 0 && withArgs.uint32("IOSZ") == 0)
        var restored = withPlatform.preload
        for field in withPlatform.parameters {
            try check(restored.u64(field.offset) == field.value && field.initial == 0)
            restored.putLE(field.initial, at: field.offset)
        }
        try check(restored == image.memory)
        let uatLayout = try VPhoneGFXUATLayout(physical: base, sgx: board.devices["sgx"], variant: .minimal)
        let withUAT = try VPhoneH26GFXTableWindow(image, guestBase: base, platform: platform, uat: uatLayout.patchbayUAT)
        try check(withUAT.parameters.map(\.tag) == ["PTPB", "PTPS", "WrAd", "CpAd", "GptB", "PplB", "Gx2S"])
        let uatArgs = try VPhoneRTKitParameters(withUAT.preload[config.offset ..< config.offset + config.size])
        try check(try uatArgs.word("GptB") == uatLayout.gptbatBase && uatArgs.word("GptS") == 0x4000)
        try check(try uatArgs.word("PplB") == uatLayout.pplBase && uatArgs.word("Gx2S") == uatLayout.sharedL2Base)
        try check(try uatArgs.word("IOBA") == 0 && uatArgs.uint32("IOSZ") == 0)
        var restoredUAT = withUAT.preload
        for field in withUAT.parameters {
            try check(restoredUAT.u64(field.offset) == field.value && field.initial == 0)
            restoredUAT.putLE(field.initial, at: field.offset)
        }
        try check(restoredUAT == image.memory)
        try rejects { _ = try VPhoneH26GFXTableWindow(image, guestBase: nil, platform: platform) }
        try rejects { _ = try VPhoneH26GFXTableWindow(image, guestBase: nil, uat: uatLayout.patchbayUAT) }
        try rejects { _ = try VPhoneH26GFXTableWindow(image, guestBase: 7) }
        try rejects { _ = try VPhoneH26GFXTableWindow(image, guestBase: UInt64.max - 0x3fff) }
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

private func testGuardLayout(_ image: VPhoneASCPreload, _ window: VPhoneH26GFXTableWindow) throws {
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
    func layout(_ bytes: Data, _ state: VPhoneSPRR) throws -> VPhoneH26GFXGuardLayout {
        try VPhoneH26GFXGuardLayout(image: image, physical: base, permissions: state,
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

func testH26GFXVectorSetup() throws {
    let page = VPhoneDeviceRAM.pageSize
    let high: UInt64 = 0xFFFF_FF80_0000_0000, base = VPhoneASCPreload.isolatedBase
    let root = base + UInt64(page), tcr: UInt64 = 0x1_4019_8080
    var bytes = Data(count: 8 * page)
    bytes.putLE(root + UInt64(page) + 0x403, at: 0)
    bytes.putLE(root + UInt64(2 * page) + 0x403, at: page)
    bytes.putLE(base + 0x4c3, at: page * 2)
    var setup = VPhoneH26GFXVectorSetup()
    func write(_ crm: UInt64, _ op2: UInt64, _ value: UInt64, lock: UInt64 = 0xf3,
               read: Bool = false) throws -> Bool {
        let esr: UInt64 = 0x6231_bc00 | crm << 1 | op2 << 17 | (read ? 1 : 0)
        let reg = VPhoneARM64SysRegister(esr: esr)!
        return try setup.write(reg, value: value, config: lock, virtual: high, physical: base, text: page) {
            try VPhoneH26GFXWalk(address: $0, control: tcr, root: root, base: root, tables: bytes)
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
