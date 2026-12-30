import Foundation

// MARK: - Post-GEXIT EL1 Synchronous Fault Classification Tests

/// Verify architectural ESR_EL1 / TCR_EL1 / ARM64 unsigned-offset load-store
/// decoding, base-pointer provenance verification, RTKit platform parameter
/// inspection, and boundary/error handling independently of Hypervisor.framework.
func testH26GFXSyncFault() throws {
    try testGFXSyncFaultInstructionDecoding()
    try testGFXSyncFaultObservedNullBaseRead()
    try testGFXSyncFaultDistinguishesCategories()
    try testGFXSyncFaultBoundariesAndClobbering()
    try testGFXSyncFaultPlatformParameters()
    print("Verified post-GEXIT EL1 sync fault decoding, null-base classification and platform parameter checks")
}

private func testGFXSyncFaultInstructionDecoding() throws {
    // 32-bit LDR W10, [X8, #0x40] (observed at a000 +0x402d8 and b000 +0x48a50).
    let ldrW = try unwrap(VPhoneH26GFXSyncFault.decodeUnsignedOffsetLoadStore(0xB940_410A))
    try check(!ldrW.write && ldrW.width == 4 && ldrW.baseRegister == 8 && ldrW.targetRegister == 10 && ldrW.offset == 0x40)

    // 32-bit STR W9, [X10, #0x0] (observed at gfx-nested a000 +0x3dc18 and b000 +0x46390).
    let strW0 = try unwrap(VPhoneH26GFXSyncFault.decodeUnsignedOffsetLoadStore(0xB900_0149))
    try check(strW0.write && strW0.width == 4 && strW0.baseRegister == 10 && strW0.targetRegister == 9 && strW0.offset == 0)

    // 32-bit STR W8, [SP, #0x24] (observed at gfx-stack-page a000 +0x48d18 and b000 +0x54d18).
    let strWSP = try unwrap(VPhoneH26GFXSyncFault.decodeUnsignedOffsetLoadStore(0xB900_27E8))
    try check(strWSP.write && strWSP.width == 4 && strWSP.baseRegister == 31 && strWSP.targetRegister == 8 && strWSP.offset == 0x24)

    // 64-bit LDR X8, [X0, #0x8] (observed at a000 +0x402d0 and b000 +0x48a48).
    let ldrX = try unwrap(VPhoneH26GFXSyncFault.decodeUnsignedOffsetLoadStore(0xF940_0408))
    try check(!ldrX.write && ldrX.width == 8 && ldrX.baseRegister == 0 && ldrX.targetRegister == 8 && ldrX.offset == 8)

    // 64-bit STR X1, [X2, #0x7ff8] (max imm12 = 0xfff scaled by 8).
    let strXMax = try unwrap(VPhoneH26GFXSyncFault.decodeUnsignedOffsetLoadStore(0xF93F_FC41))
    try check(strXMax.write && strXMax.width == 8 && strXMax.baseRegister == 2 && strXMax.targetRegister == 1 && strXMax.offset == 0x7FF8)

    // Unsupported encodings (GENTER #1, register-offset STR, LDRB, ADD, NOP, RET) must return nil.
    for word: UInt32 in [0x0020_1421, 0xF836_7AA8, 0x3940_9009, 0x9100_1108, 0xD503_201F, 0xD65F_03C0] {
        try check(VPhoneH26GFXSyncFault.decodeUnsignedOffsetLoadStore(word) == nil)
    }
}

private func testGFXSyncFaultObservedNullBaseRead() throws {
    let high: UInt64 = 0xFFFF_FF80_0000_0000
    let tcr: UInt64 = 0x1_4019_8080 // EPD0=1, EPD1=0, T1SZ=25
    let esrReadL0: UInt64 = 0x9600_0004
    let spsrEL1t: UInt64 = 0x6000_0084

    // Exact observed a000 and b000 post-GEXIT fault shapes.
    for (faultOffset, linkOffset, objOffset): (Int, Int, UInt64) in [
        (0x402D8, 0x401C0, 0xEF2C8),
        (0x48A50, 0x48938, 0xFB2C8),
    ] {
        var text = Data(count: faultOffset + 0x20)
        text.putLE(UInt32(0xF940_0408), at: faultOffset - 8) // ldr x8, [x0, #0x8]
        text.putLE(UInt32(0xB940_2009), at: faultOffset - 4) // ldr w9, [x0, #0x20]
        text.putLE(UInt32(0xB940_410A), at: faultOffset)     // ldr w10, [x8, #0x40]

        let objAddr = high + objOffset
        let params: [VPhoneH26GFXSyncFault.PlatformParameter] = [
            .init(tag: "CpAd", offset: 0x5066F, width: 8, value: 0),
            .init(tag: "WrAd", offset: 0x5067F, width: 8, value: 0),
            .init(tag: "IOBA", offset: 0x506A8, width: 8, value: 0),
            .init(tag: "IOSZ", offset: 0x506B8, width: 4, value: 0),
        ]
        // Pass shadow ASID in TTBR0[63:48] to confirm ttbr0Base masks out ASID bits.
        let report = try VPhoneH26GFXSyncFault(elr: high + UInt64(faultOffset), esr: esrReadL0, far: 0x40,
                                            spsr: spsrEL1t, tcr: tcr, ttbr0: 0x0001_0000_0000_0000,
                                            spEL0: high + 0x60DE0, spEL1: high + 0x697C0,
                                            virtual: high, text: text, platformParameters: params,
                                            register: { reg in
                                                switch reg {
                                                case 0: objAddr
                                                case 8: 0
                                                case 30: high + UInt64(linkOffset)
                                                default: 0
                                                }
                                            },
                                            readWord64: { va in
                                                va == objAddr + 8 ? 0 : nil
                                            })
        try check(report.classification == .nullBaseDisabledTTBR0Read)
        try check(report.stage1Only)
        try check(report.ec == 0x25 && report.write == false && report.dfsc == 4 && report.faultKind == "translationL0")
        try check(report.addressSpace == .ttbr0 && report.epd0 && !report.epd1 && report.translationDisabled)
        try check(report.ttbr0Base == "0x0")
        try check(report.faultPCOffset == faultOffset && report.linkOffset == linkOffset)
        try check(report.link == "0x" + String(high + UInt64(linkOffset), radix: 16))

        let access = try unwrap(report.access)
        try check(access.word == "0xb940410a" && !access.write && access.width == 4)
        try check(access.baseRegister == 8 && access.targetRegister == 10 && access.baseValue == "0x0")
        try check(access.offset == 0x40 && access.computedAddress == "0x40" && access.matchesFAR)

        let baseLoad = try unwrap(report.baseLoad)
        try check(baseLoad.sourceOffset == faultOffset - 8 && baseLoad.objectRegister == 0)
        try check(baseLoad.objectAddress == "0x" + String(objAddr, radix: 16))
        try check(baseLoad.fieldOffset == 8 && baseLoad.loadedValue == "0x0" && baseLoad.matchesBase)
        try check(report.platformParameters == params)
    }
}

private func testGFXSyncFaultDistinguishesCategories() throws {
    let high: UInt64 = 0xFFFF_FF80_0000_0000
    let tcrEPD0: UInt64 = 0x1_4019_8080
    let tcrTTBR0Enabled: UInt64 = 0x1_4019_8000
    var text = Data(count: 0x40)
    text.putLE(UInt32(0xB900_410A), at: 0x00) // str w10, [x8, #0x40]
    text.putLE(UInt32(0xB900_0149), at: 0x04) // str w9, [x10] (gfx-nested pattern)
    text.putLE(UInt32(0xB940_410A), at: 0x08) // ldr w10, [x8, #0x40]
    text.putLE(UInt32(0xB900_27E8), at: 0x0C) // str w8, [sp, #0x24] (gfx-stack-page pattern)
    text.putLE(UInt32(0x0020_1421), at: 0x10) // genter #1 (gfx-tuning pattern)

    // 1. Null-base write under disabled TTBR0 -> nullBaseDisabledTTBR0Write.
    let nullWrite = try VPhoneH26GFXSyncFault(elr: high, esr: 0x9600_0044, far: 0x40, spsr: 0x4,
                                           tcr: tcrEPD0, ttbr0: 0, spEL0: 0, spEL1: 0,
                                           virtual: high, text: text,
                                           register: { _ in 0 }, readWord64: { _ in nil })
    try check(nullWrite.classification == .nullBaseDisabledTTBR0Write && nullWrite.write == true)
    try check(nullWrite.access?.matchesFAR == true && nullWrite.baseLoad == nil)

    // 2. Non-zero base write under disabled TTBR0 (gfx-nested: x10 == 0xa00, imm == 0) -> disabledTTBR0Write.
    let nested = try VPhoneH26GFXSyncFault(elr: high + 0x04, esr: 0x9600_0044, far: 0xA00, spsr: 0x5,
                                        tcr: tcrEPD0, ttbr0: 0, spEL0: 0, spEL1: 0,
                                        virtual: high, text: text,
                                        register: { $0 == 10 ? 0xA00 : 0 }, readWord64: { _ in nil })
    try check(nested.classification == .disabledTTBR0Write)
    try check(nested.access?.baseValue == "0xa00" && nested.access?.offset == 0 && nested.access?.matchesFAR == true)

    // 3. Non-zero base read under disabled TTBR0 -> disabledTTBR0Read (NOT nullBase!).
    let nonZeroRead = try VPhoneH26GFXSyncFault(elr: high + 0x08, esr: 0x9600_0004, far: 0x1040, spsr: 0x4,
                                             tcr: tcrEPD0, ttbr0: 0, spEL0: 0, spEL1: 0,
                                             virtual: high, text: text,
                                             register: { $0 == 8 ? 0x1000 : 0 }, readWord64: { _ in nil })
    try check(nonZeroRead.classification == .disabledTTBR0Read)

    // 4. Low address read with EPD0 == 0 (TTBR0 enabled) -> stage1TranslationRead (NOT disabledTTBR0).
    let ttbr0Enabled = try VPhoneH26GFXSyncFault(elr: high + 0x08, esr: 0x9600_0004, far: 0x40, spsr: 0x4,
                                              tcr: tcrTTBR0Enabled, ttbr0: 0x8_0001_0000, spEL0: 0, spEL1: 0,
                                              virtual: high, text: text,
                                              register: { _ in 0 }, readWord64: { _ in nil })
    try check(ttbr0Enabled.classification == .stage1TranslationRead && !ttbr0Enabled.translationDisabled)
    try check(ttbr0Enabled.ttbr0Base == "0x800010000")

    // 5. High TTBR1 translation fault (unmapped page at level 3) -> stage1TranslationRead.
    let highUnmapped = try VPhoneH26GFXSyncFault(elr: high + 0x08, esr: 0x9600_0007, far: high + 0x200_0040, spsr: 0x4,
                                              tcr: tcrEPD0, ttbr0: 0, spEL0: 0, spEL1: 0,
                                              virtual: high, text: text,
                                              register: { $0 == 8 ? high + 0x200_0000 : 0 }, readWord64: { _ in nil })
    try check(highUnmapped.classification == .stage1TranslationRead && highUnmapped.addressSpace == .ttbr1)
    try check(highUnmapped.faultKind == "translationL3" && !highUnmapped.translationDisabled)

    // 6. Stage-1 permission fault on SP_EL1 (gfx-stack-page: STR W8, [SP, #0x24]) -> stage1PermissionWrite.
    let stackPerm = try VPhoneH26GFXSyncFault(elr: high + 0x0C, esr: 0x9600_004F, far: high + 0x57DF4, spsr: 0x5,
                                           tcr: tcrEPD0, ttbr0: 0, spEL0: high + 0x60DE0, spEL1: high + 0x57DD0,
                                           virtual: high, text: text,
                                           register: { _ in 0 }, readWord64: { _ in nil })
    try check(stackPerm.classification == .stage1PermissionWrite && stackPerm.faultKind == "permissionL3")
    try check(stackPerm.access?.baseRegister == 31 && stackPerm.access?.baseValue == "0xffffff8000057dd0")
    try check(stackPerm.access?.matchesFAR == true)

    // 7. Stage-1 read permission fault -> stage1PermissionRead; alignment fault -> stage1OtherDataAbort.
    let permRead = try VPhoneH26GFXSyncFault(elr: high + 0x08, esr: 0x9600_000F, far: high + 0x40, spsr: 0x4,
                                          tcr: tcrEPD0, ttbr0: 0, spEL0: 0, spEL1: 0,
                                          virtual: high, text: text,
                                          register: { $0 == 8 ? high : 0 }, readWord64: { _ in nil })
    try check(permRead.classification == .stage1PermissionRead)
    let alignFault = try VPhoneH26GFXSyncFault(elr: high + 0x08, esr: 0x9600_0021, far: high + 0x41, spsr: 0x4,
                                            tcr: tcrEPD0, ttbr0: 0, spEL0: 0, spEL1: 0,
                                            virtual: high, text: text,
                                            register: { $0 == 8 ? high + 1 : 0 }, readWord64: { _ in nil })
    try check(alignFault.classification == .stage1OtherDataAbort && alignFault.faultKind == "alignment")

    // 8. Non-Data-Abort (EC=0x00 GENTER #1 undefined instruction) -> nonDataAbort, stage1Only == false.
    let genter = try VPhoneH26GFXSyncFault(elr: high + 0x10, esr: 0x0200_0000, far: 0x8_0000_06FC, spsr: 0x4,
                                        tcr: tcrEPD0, ttbr0: 0, spEL0: 0, spEL1: 0,
                                        virtual: high, text: text,
                                        register: { _ in 0 }, readWord64: { _ in nil })
    try check(genter.classification == .nonDataAbort && !genter.stage1Only)
    try check(genter.ec == 0 && genter.write == nil && genter.dfsc == nil && genter.faultKind == "unknownInstruction")
    try check(genter.access == nil && genter.baseLoad == nil)
}

private func testGFXSyncFaultBoundariesAndClobbering() throws {
    let high: UInt64 = 0xFFFF_FF80_0000_0000
    let tcr: UInt64 = 0x1_4019_8080
    var text = Data(count: 0x40)
    text.putLE(UInt32(0xF940_0408), at: 0x00) // ldr x8, [x0, #0x8]
    text.putLE(UInt32(0xF940_0820), at: 0x04) // ldr x0, [x1, #0x10] (clobbers x0!)
    text.putLE(UInt32(0xB940_410A), at: 0x08) // ldr w10, [x8, #0x40]

    // Intervening load that clobbers X0 must suppress baseLoad provenance.
    let clobbered = try VPhoneH26GFXSyncFault(elr: high + 0x08, esr: 0x9600_0004, far: 0x40, spsr: 0x4,
                                           tcr: tcr, ttbr0: 0, spEL0: 0, spEL1: 0,
                                           virtual: high, text: text,
                                           register: { $0 == 0 ? high + 0xEF2C8 : 0 },
                                           readWord64: { _ in 0 })
    try check(clobbered.classification == .nullBaseDisabledTTBR0Read)
    try check(clobbered.baseLoad == nil)

    // Direction mismatch (LDR instruction vs WnR=1 write ESR) must mark matchesFAR=false and NOT classify nullBase.
    let dirMismatch = try VPhoneH26GFXSyncFault(elr: high + 0x08, esr: 0x9600_0044, far: 0x40, spsr: 0x4,
                                             tcr: tcr, ttbr0: 0, spEL0: 0, spEL1: 0,
                                             virtual: high, text: text,
                                             register: { _ in 0 }, readWord64: { _ in 0 })
    try check(dirMismatch.access?.matchesFAR == false && dirMismatch.classification == .disabledTTBR0Write)
    try check(dirMismatch.baseLoad == nil)

    // UInt64 addition overflow (base = UInt64.max - 0x1F, offset = 0x40 -> wraps to 0x20) must NOT match FAR.
    let wrapBase = UInt64.max - 0x1F
    let overflowed = try VPhoneH26GFXSyncFault(elr: high + 0x08, esr: 0x9600_0004, far: wrapBase &+ 0x40, spsr: 0x4,
                                            tcr: tcr, ttbr0: 0, spEL0: 0, spEL1: 0,
                                            virtual: high, text: text,
                                            register: { $0 == 8 ? wrapBase : 0 }, readWord64: { _ in nil })
    try check(overflowed.access?.matchesFAR == false && overflowed.classification == .disabledTTBR0Read)

    // Misaligned or out-of-text ELR_EL1 must safely leave access == nil and fall back to disabledTTBR0Read.
    for badELR: UInt64 in [0, high - 4, high + 2, high + UInt64(text.count), .max] {
        let outOfText = try VPhoneH26GFXSyncFault(elr: badELR, esr: 0x9600_0004, far: 0x40, spsr: 0x4,
                                               tcr: tcr, ttbr0: 0, spEL0: 0, spEL1: 0,
                                               virtual: high, text: text,
                                               register: { _ in 0 }, readWord64: { _ in 0 })
        try check(outOfText.faultPCOffset == nil && outOfText.access == nil && outOfText.baseLoad == nil)
        try check(outOfText.classification == .disabledTTBR0Read)
    }

    // Memory disagreement: [x0 + 8] != x8 records matchesBase == false rather than hiding the mismatch.
    var cleanText = Data(count: 0x10)
    cleanText.putLE(UInt32(0xF940_0408), at: 0x00) // ldr x8, [x0, #0x8]
    cleanText.putLE(UInt32(0xB940_410A), at: 0x04) // ldr w10, [x8, #0x40]
    let staleMem = try VPhoneH26GFXSyncFault(elr: high + 0x04, esr: 0x9600_0004, far: 0x40, spsr: 0x4,
                                          tcr: tcr, ttbr0: 0, spEL0: 0, spEL1: 0,
                                          virtual: high, text: cleanText,
                                          register: { $0 == 0 ? high + 0xEF2C8 : 0 },
                                          readWord64: { _ in 0x2_0640_0000 })
    try check(staleMem.baseLoad?.loadedValue == "0x206400000" && staleMem.baseLoad?.matchesBase == false)
}

private func testGFXSyncFaultPlatformParameters() throws {
    func entry(_ tag: String, bytes: Data) -> Data {
        var out = Data(tag.utf8.reversed())
        var count = UInt32(bytes.count).littleEndian
        withUnsafeBytes(of: &count) { out.append(contentsOf: $0) }
        out.append(bytes)
        return out
    }
    var patchbay = Data()
    patchbay.append(entry("CpAd", bytes: Data(count: 8)))
    patchbay.append(entry("WrAd", bytes: Data(count: 8)))
    patchbay.append(entry("IOBA", bytes: Data(count: 8)))
    patchbay.append(entry("IOSZ", bytes: Data(count: 4)))

    var preload = Data(count: 0x20)
    preload.append(patchbay)
    let section = VPhoneASCPreload.Section(offset: 0x20, size: patchbay.count)
    let parsed = try VPhoneH26GFXSyncFault.platformParameters(in: preload, section: section)
    try check(parsed.map(\.tag) == ["CpAd", "WrAd", "IOBA", "IOSZ"])
    try check(parsed.map(\.width) == [8, 8, 8, 4])
    try check(parsed.allSatisfy { $0.value == 0 })
    try check(parsed[0].offset == 0x28 && parsed[1].offset == 0x38 && parsed[2].offset == 0x48 && parsed[3].offset == 0x58)

    // Non-zero values are reported accurately; missing tags or bad bounds are rejected.
    var populated = preload
    populated.putLE(UInt64(0x2_0640_0000), at: parsed[1].offset)
    populated.putLE(UInt32(0x6_C000), at: parsed[3].offset)
    let updated = try VPhoneH26GFXSyncFault.platformParameters(in: populated, section: section)
    try check(updated[1].value == 0x2_0640_0000 && updated[3].value == 0x6_C000)

    try rejects { _ = try VPhoneH26GFXSyncFault.platformParameters(in: preload, section: .init(offset: 0x20, size: patchbay.count + 1)) }
    try rejects { _ = try VPhoneH26GFXSyncFault.platformParameters(in: preload, section: .init(offset: -1, size: 16)) }
    let missingIOSZ = Data(patchbay.dropLast(12))
    try rejects { _ = try VPhoneH26GFXSyncFault.platformParameters(in: missingIOSZ, section: .init(offset: 0, size: missingIOSZ.count)) }
}

private func unwrap<T>(_ value: T?, _ message: String = #function,
                       file: StaticString = #fileID, line: UInt = #line) throws -> T {
    guard let value else { throw TestFailure("\(file):\(line) \(message)") }
    return value
}
