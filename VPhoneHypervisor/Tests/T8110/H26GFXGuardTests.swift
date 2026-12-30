import Foundation

// MARK: - GL1 Model Synthetic Tests

/// Verify virtual GL1 register bank save/restore, stack address boundaries,
/// exception classification and mapping-retirement policy independently of
/// Hypervisor.framework and firmware binaries.
func testH26GFXGuardModel() throws {
    try testGFXGuardBank()
    try testGFXGuardExceptionClassification()
    try testGFXGuardPolicyAndPermissions()
    try testGFXMapRequestAndMMIOAccess()
    try testGFXUATCommandAndFenderIO()
    try testGFXCPUIO()
    print("Verified GL1 register bank, stack boundaries, exception classification, map/UAT requests, MMIO, Fender and CpAd checks")
}

private func testGFXGuardBank() throws {
    let high: UInt64 = 0xFFFF_FF80_0000_0000
    let el1Vectors = high + 0x2000
    let gl1Vectors = high + 0x1000
    var bank = VPhoneH26GFXGuardBank(vectors: gl1Vectors)
    try check(bank.inactive == [0, 0, 0, 0, 0, 0, gl1Vectors])
    try check(bank.returnFlags == nil && bank.savedException == nil)

    // Mock live EL1 system registers (including the observed caller fault at 0x8000006fc)
    // and unrelated registers that must remain untouched across bank switches.
    var live: [VPhoneH26GFXGuardBank.Slot: UInt64] = [
        .sp: high + 0x60DE0,
        .elr: 0x8_0000_06FC,
        .spsr: 0x6000_03C5,
        .far: 0x8_0000_06FC,
        .esr: 0x8600_0004,
        .tpidr: 0x1122_3344_5566_7788,
        .vbar: el1Vectors,
    ]
    let callerSnapshot = VPhoneH26GFXGuardBank.Slot.allCases.map { live[$0]! }
    let untouchedSP0: UInt64 = high + 0x60D80
    var sp0 = untouchedSP0

    // Enter GL1 (first GENTER): valid EL1t flags -> EL1h + DAIF masked.
    for badFlags: UInt64 in [0x0, 0x1, 0x3C5, 0x3C8, 0x3C9, 0x3CD, 0x3CF] {
        try rejects { _ = try bank.enter(callerFlags: badFlags) }
    }
    try check(bank.returnFlags == nil)
    let callerFlags: UInt64 = 0x6000_0084 // NZCV=0x6, I=1, EL1t (M=4)
    let guardedFlags = try bank.enter(callerFlags: callerFlags)
    try check(guardedFlags == (callerFlags | 0x3C5) && guardedFlags & 15 == 5 && (guardedFlags & 0x3C0) == 0x3C0)
    try check(bank.returnFlags == callerFlags)

    // Restoring exception registers before capture must fail without touching live state.
    var writes = 0
    try rejects { try bank.restoreException { _, _ in writes += 1 } }
    try check(writes == 0)

    // EL1 -> GL1 bank swap.
    try bank.swap(read: { live[$0]! }, write: { live[$0] = $1 })
    try check(live[.sp] == 0 && live[.elr] == 0 && live[.spsr] == 0 && live[.far] == 0 && live[.esr] == 0)
    try check(live[.tpidr] == 0 && live[.vbar] == gl1Vectors)
    try check(bank.inactive == callerSnapshot && sp0 == untouchedSP0)

    // Simulate firmware GL1 setup writing SP_EL1 and TPIDR_EL1.
    live[.sp] = high + 0x58000
    live[.tpidr] = 0xCAFE_BABE
    let gl1Configured = VPhoneH26GFXGuardBank.Slot.allCases.map { live[$0]! }

    // Incomplete write-back must fail without overwriting the inactive bank.
    let savedInactive = bank.inactive
    try rejects {
        try bank.swap(read: { live[$0]! }, write: { slot, value in
            if slot != .vbar { live[slot] = value }
        })
    }
    try check(bank.inactive == savedInactive)

    // Restore GL1 live registers and perform clean GL1 -> EL1 swap (GEXIT).
    for (slot, value) in zip(VPhoneH26GFXGuardBank.Slot.allCases, gl1Configured) { live[slot] = value }
    try bank.swap(read: { live[$0]! }, write: { live[$0] = $1 })
    try check(VPhoneH26GFXGuardBank.Slot.allCases.map { live[$0]! } == callerSnapshot)
    try check(bank.inactive == gl1Configured)
    try check(bank.takeReturnFlags() == callerFlags && bank.takeReturnFlags() == nil)

    // Re-enter GL1 (second GENTER): restore configured GL1 bank and capture exception state.
    let reentryFlags: UInt64 = 0xA000_0004
    try check(try bank.enter(callerFlags: reentryFlags) == (reentryFlags | 0x3C5))
    try bank.swap(read: { live[$0]! }, write: { live[$0] = $1 })
    try check(live[.sp] == high + 0x58000 && live[.tpidr] == 0xCAFE_BABE && live[.vbar] == gl1Vectors)
    try check(bank.inactive == callerSnapshot)
    try bank.captureException { live[$0]! }
    try check(bank.savedException == [0, 0, 0, 0])

    // Simulate two Data Aborts overwriting ELR/SPSR/FAR/ESR while preserving SP/TPIDR/VBAR.
    for (faultPC, faultFAR): (UInt64, UInt64) in [(high + 0x48D68, high + 0x1FE_8090),
                                                  (high + 0x48D68, high + 0x1FE_80A8)] {
        live[.elr] = faultPC
        live[.spsr] = 0x2000_03C5
        live[.far] = faultFAR
        live[.esr] = VPhoneH26GFXGuardException.writePermissionFaultESR
        live[.sp] = high + 0x57DD0
        sp0 = untouchedSP0
        try bank.restoreException { live[$0] = $1 }
        try check(live[.elr] == 0 && live[.spsr] == 0 && live[.far] == 0 && live[.esr] == 0)
        try check(live[.sp] == high + 0x57DD0 && live[.tpidr] == 0xCAFE_BABE && live[.vbar] == gl1Vectors)
        try check(sp0 == untouchedSP0)
    }
}

private func testGFXGuardExceptionClassification() throws {
    let page = UInt64(VPhoneDeviceRAM.pageSize)
    let high: UInt64 = 0xFFFF_FF80_0000_0000
    let vectors = high + 0x1000
    let syncVector = vectors + 0x200
    let esr = VPhoneH26GFXGuardException.writePermissionFaultESR
    let spsr: UInt64 = 0x6000_03C5

    // Observed a000 and b000 stack write faults at SP + 0x24.
    for (stackOffset, spOffset, farOffset): (UInt64, UInt64, UInt64) in [
        (0x54000, 0x57DD0, 0x57DF4),
        (0x60000, 0x63DD0, 0x63DF4),
    ] {
        let base = high + stackOffset
        let result = VPhoneH26GFXGuardException.classify(active: true, hasRequest: true, pc: syncVector,
                                                      vectors: vectors, esr: esr, spsr: spsr,
                                                      sp: high + spOffset, far: high + farOffset,
                                                      stackBase: base, lastChange: .stack)
        try check(result == .stackWrite(offset: 36) && result?.stopLabel == "guardedStackWrite")
    }

    // Valid stack page boundaries: offset 0, last byte of page (0x3FFF), and SP at last byte.
    let stackBase = high + 0x54000
    try check(VPhoneH26GFXGuardException.stackWriteOffset(sp: stackBase, far: stackBase, stackBase: stackBase) == 0)
    try check(VPhoneH26GFXGuardException.stackWriteOffset(sp: stackBase, far: stackBase + page - 1,
                                                       stackBase: stackBase) == Int(page - 1))
    try check(VPhoneH26GFXGuardException.stackWriteOffset(sp: stackBase + page - 1, far: stackBase + page - 1,
                                                       stackBase: stackBase) == 0)
    try check(VPhoneH26GFXGuardException.stackWriteOffset(sp: stackBase + 0x2000, far: stackBase + 0x2024,
                                                       stackBase: stackBase) == 0x24)

    // Invalid stack boundaries: below base, below SP (including pre-indexed push), at/past stack top,
    // into second __gxf_data page (+0x58000), zero addresses, non-positive pageSize, and UInt64 overflow.
    let invalidPairs: [(UInt64, UInt64)] = [
        (stackBase - 1, stackBase),
        (stackBase - 0x10, stackBase - 0x10),
        (stackBase + 0x100, stackBase + 0xF0), // far < sp (e.g., pre-indexed STP [SP, #-0x10]!)
        (stackBase + 0x3DD0, stackBase + 0x3DCF),
        (stackBase + 0x3FF0, stackBase + page), // exact stack top / start of __gxf_data page 1
        (stackBase + page, stackBase + page),
        (stackBase + 0x3DD0, stackBase + page + 0x24),
        (0, 0),
        (stackBase, .max),
    ]
    for (sp, far) in invalidPairs {
        try check(VPhoneH26GFXGuardException.stackWriteOffset(sp: sp, far: far, stackBase: stackBase) == nil)
        let classified = VPhoneH26GFXGuardException.classify(active: true, hasRequest: true, pc: syncVector,
                                                          vectors: vectors, esr: esr, spsr: spsr,
                                                          sp: sp, far: far, stackBase: stackBase,
                                                          lastChange: .stack)
        try check(classified == .unexpected && classified?.stopLabel == "guardedException")
    }
    try check(VPhoneH26GFXGuardException.stackWriteOffset(sp: .max - 0x800, far: .max - 0x100,
                                                       stackBase: .max - 0x1000) == nil)
    try check(VPhoneH26GFXGuardException.stackWriteOffset(sp: stackBase, far: stackBase,
                                                       stackBase: stackBase, pageSize: 0) == nil)
    try check(VPhoneH26GFXGuardException.stackWriteOffset(sp: stackBase, far: stackBase,
                                                       stackBase: stackBase, pageSize: -1) == nil)

    // Non-matching entry gates must return nil (not a guarded vector event).
    try check(VPhoneH26GFXGuardException.classify(active: false, hasRequest: true, pc: syncVector, vectors: vectors,
                                               esr: esr, spsr: spsr, sp: stackBase, far: stackBase,
                                               stackBase: stackBase, lastChange: .stack) == nil)
    try check(VPhoneH26GFXGuardException.classify(active: true, hasRequest: false, pc: syncVector, vectors: vectors,
                                               esr: esr, spsr: spsr, sp: stackBase, far: stackBase,
                                               stackBase: stackBase, lastChange: .stack) == nil)
    for badPC in [vectors, syncVector - 4, syncVector + 4, vectors + 0x400] {
        try check(VPhoneH26GFXGuardException.classify(active: true, hasRequest: true, pc: badPC, vectors: vectors,
                                                   esr: esr, spsr: spsr, sp: stackBase, far: stackBase,
                                                   stackBase: stackBase, lastChange: .stack) == nil)
    }
    try check(VPhoneH26GFXGuardException.classify(active: true, hasRequest: true, pc: .max, vectors: .max - 0x100,
                                               esr: esr, spsr: spsr, sp: stackBase, far: stackBase,
                                               stackBase: stackBase, lastChange: .stack) == nil)

    // Wrong ESR_EL1 or non-EL1h SPSR_EL1 must classify as .unexpected regardless of lastChange.
    let badESRs: [UInt64] = [0, 0x0200_0000, 0x8600_0004, 0x8600_000F, 0x9400_004F, 0x9600_000F,
                             0x9600_0044, 0x9600_0047, 0x9600_004E]
    for badESR in badESRs {
        for last: VPhoneGFXMappingChange.Kind? in [nil, .text, .stack] {
            let result = VPhoneH26GFXGuardException.classify(active: true, hasRequest: true, pc: syncVector,
                                                          vectors: vectors, esr: badESR, spsr: spsr,
                                                          sp: stackBase + 0x3DD0, far: stackBase + 0x3DF4,
                                                          stackBase: stackBase, lastChange: last)
            try check(result == .unexpected)
        }
    }
    for badSPSR: UInt64 in [0x0, 0x3C0, 0x3C4, 0x3C8, 0x3C9, 0x3CD] {
        for last: VPhoneGFXMappingChange.Kind? in [nil, .text, .stack] {
            let result = VPhoneH26GFXGuardException.classify(active: true, hasRequest: true, pc: syncVector,
                                                          vectors: vectors, esr: esr, spsr: badSPSR,
                                                          sp: stackBase + 0x3DD0, far: stackBase + 0x3DF4,
                                                          stackBase: stackBase, lastChange: last)
            try check(result == .unexpected)
        }
    }

    // Before the stack page is restricted (nil or .text), valid write permission fault -> .tableWrite.
    for last: VPhoneGFXMappingChange.Kind? in [nil, .text] {
        let result = VPhoneH26GFXGuardException.classify(active: true, hasRequest: true, pc: syncVector,
                                                      vectors: vectors, esr: esr, spsr: spsr,
                                                      sp: stackBase + 0x3DD0, far: high + 0x1FE_8090,
                                                      stackBase: stackBase, lastChange: last)
        try check(result == .tableWrite && result?.stopLabel == "guardedTableWrite")
    }
}

private func testGFXGuardPolicyAndPermissions() throws {
    let page = VPhoneDeviceRAM.pageSize
    let high: UInt64 = 0xFFFF_FF80_0000_0000
    let base = VPhoneASCPreload.isolatedBase
    let control: UInt64 = 0x1_4019_8080
    let alias: UInt64 = high + 0x1FE_8000
    let sprr: UInt64 = 0xA0E5_8016_F030_C000
    let instruction: UInt32 = 0xF836_7AA8 // STR X8, [X21, X22, LSL #3]

    // Exercise both a000 (text 0x54000) and b000 (text 0x60000) geometry.
    for (textSize, rootOffset, codeIndex, stackIndex, siteOffset): (Int, UInt64, UInt64, UInt64, UInt64) in [
        (0x54000, 0x7C000, 18, 21, 0x48D68),
        (0x60000, 0x88000, 21, 24, 0x54D68),
    ] {
        let root = base + rootOffset
        var tables = Data(count: 8 * page)
        tables.putLE(root + UInt64(page) + 0x403, at: 0)
        tables.putLE(root + UInt64(2 * page) + 0x403, at: page)
        let aliasEntry = 2 * page + 2042 * 8
        tables.putLE(root + UInt64(2 * page) + 0x0020_0000_0000_04CB, at: aliasEntry)

        let codePage = base + codeIndex * UInt64(page)
        let stackPage = base + stackIndex * UInt64(page)
        let globalsPage = base + (stackIndex + 1) * UInt64(page)
        tables.putLE(codePage | 0x4C3, at: 2 * page + Int(codeIndex * 8))
        tables.putLE(stackPage | 0x0060_0000_0000_0443, at: 2 * page + Int(stackIndex * 8))
        tables.putLE(globalsPage | 0x0060_0000_0000_0443, at: 2 * page + Int((stackIndex + 1) * 8))

        func decode(index: UInt64, value: UInt64, pcOffset: UInt64 = siteOffset,
                    snapshot: Data = tables) throws -> VPhoneGFXMappingChange {
            try VPhoneGFXMappingChange(guarded: true, pc: high + pcOffset, instruction: instruction,
                                       far: alias + index * 8, virtual: high, physical: base,
                                       text: textSize, sprr: sprr, control: control, root: root,
                                       tables: snapshot) { reg in
                switch reg {
                case 21: alias
                case 22: index
                case 8: value
                default: 0
                }
            }
        }

        let textChange = try decode(index: codeIndex, value: codePage | 0x483)
        let stackChange = try decode(index: stackIndex, value: stackPage | 0x0020_0000_0000_06C3)
        try check(textChange.kind == .text && stackChange.kind == .stack)

        // Confirm the permission split behind the virtual GL1 stack write fault:
        // Before: AP[2:1]=0b01 (EL1 RW) and SPRR index 7 -> 0xF (GL1 RW / EL1 RW).
        // After:  AP[2:1]=0b11 (EL1 RO under ordinary ARMv8-A) while SPRR index 13 -> 0xE (GL1 RW / EL1 RO).
        let beforeAP = (stackChange.before >> 6) & 3
        let afterAP = (stackChange.after >> 6) & 3
        let beforeSPRRIndex = Int(((stackChange.before >> 6 & 3) << 2) | (stackChange.before >> 53 & 3))
        let afterSPRRIndex = Int(((stackChange.after >> 6 & 3) << 2) | (stackChange.after >> 53 & 3))
        try check(beforeAP == 1 && afterAP == 3)
        try check(beforeSPRRIndex == 7 && ((sprr >> (beforeSPRRIndex * 4)) & 15) == 0xF)
        try check(afterSPRRIndex == 13 && ((sprr >> (afterSPRRIndex * 4)) & 15) == 0xE)

        // The second __gxf_data page (+0x58000 / +0x64000) is outside the current single-stack-page model.
        try rejects { _ = try decode(index: stackIndex + 1, value: globalsPage | 0x0020_0000_0000_06C3) }

        // Mode retirement gates: dispatch never retires, restrict retires only text, stack-page retires both.
        try check(!VPhoneH26GFXGuardPolicy.shouldRetire(control: nil, committed: [], allowStack: false))
        try check(!VPhoneH26GFXGuardPolicy.shouldRetire(control: nil, committed: [], allowStack: true))
        try check(VPhoneH26GFXGuardPolicy.shouldRetire(control: textChange, committed: [], allowStack: false))
        try check(!VPhoneH26GFXGuardPolicy.shouldRetire(control: textChange, committed: [textChange], allowStack: false))
        try check(VPhoneH26GFXGuardPolicy.shouldRetire(control: textChange, committed: [textChange], allowStack: true))

        // Valid retirement sequence: text control match, then stack match with matching source and stack top.
        let stackTop = textSize + page
        try VPhoneH26GFXGuardPolicy.validateRetirement(change: textChange, control: textChange,
                                                    committed: [], stackTop: stackTop)
        try VPhoneH26GFXGuardPolicy.validateRetirement(change: stackChange, control: textChange,
                                                    committed: [textChange], stackTop: stackTop)

        // Error cases: control mismatch, wrong kind, wrong source PC, wrong/missing stack top, extra 3rd write.
        let otherSourceText = try decode(index: codeIndex, value: codePage | 0x483, pcOffset: siteOffset - 4)
        let otherSourceStack = try decode(index: stackIndex, value: stackPage | 0x0020_0000_0000_06C3,
                                          pcOffset: siteOffset - 4)
        try rejects {
            try VPhoneH26GFXGuardPolicy.validateRetirement(change: otherSourceText, control: textChange,
                                                        committed: [], stackTop: stackTop)
        }
        try rejects {
            try VPhoneH26GFXGuardPolicy.validateRetirement(change: stackChange, control: textChange,
                                                        committed: [], stackTop: stackTop)
        }
        try rejects {
            try VPhoneH26GFXGuardPolicy.validateRetirement(change: textChange, control: textChange,
                                                        committed: [textChange], stackTop: stackTop)
        }
        try rejects {
            try VPhoneH26GFXGuardPolicy.validateRetirement(change: otherSourceStack, control: textChange,
                                                        committed: [textChange], stackTop: stackTop)
        }
        for badTop in [nil, stackTop - page, stackTop + page, stackTop - 16, stackTop + 16] {
            try rejects {
                try VPhoneH26GFXGuardPolicy.validateRetirement(change: stackChange, control: textChange,
                                                            committed: [textChange], stackTop: badTop)
            }
        }
        try rejects {
            try VPhoneH26GFXGuardPolicy.validateRetirement(change: stackChange, control: textChange,
                                                        committed: [textChange, stackChange], stackTop: stackTop)
        }
    }
}

private func testGFXMapRequestAndMMIOAccess() throws {
    let page = VPhoneDeviceRAM.pageSize
    let high: UInt64 = 0xFFFF_FF80_0000_0000
    let base = VPhoneASCPreload.isolatedBase
    let textSize = 0x54000
    let memSize = 0xF8000
    let sprr: UInt64 = 0xA0E5_8016_F030_C000
    let control: UInt64 = 0x1_4019_8080

    // 1. VPhoneH26GFXTableWindow.Platform validation (D16AP gfx-asc WrAd=0x206400000, CpAd=0x206000000).
    let validDevice = VPhoneD16Device(compatible: "iop,ascwrap-v4",
                                      windows: [.init(index: 0, base: 0x2_0640_0000, size: 0x6C000),
                                                .init(index: 1, base: 0x2_0605_0000, size: 8)],
                                      interrupts: [], mappers: ["mapper-gfx-asc"], clockGates: [], powerGates: [])
    let platform = try VPhoneH26GFXTableWindow.Platform(device: validDevice)
    try check(platform.wrapperBase == 0x2_0640_0000 && platform.cpuBase == 0x2_0600_0000)

    let badDevices: [VPhoneD16Device] = [
        .init(compatible: "iop,ascwrap-v2", windows: validDevice.windows, interrupts: [], mappers: [], clockGates: [], powerGates: []),
        .init(compatible: "iop,ascwrap-v4", windows: [.init(index: 0, base: 0x2_0640_0004, size: 0x6C000)], interrupts: [], mappers: [], clockGates: [], powerGates: []),
        .init(compatible: "iop,ascwrap-v4", windows: [.init(index: 0, base: 0x20_0000, size: 0x6C000)], interrupts: [], mappers: [], clockGates: [], powerGates: []),
        .init(compatible: "iop,ascwrap-v4", windows: [.init(index: 0, base: 0x2_0640_0000, size: 0x2000)], interrupts: [], mappers: [], clockGates: [], powerGates: []),
        .init(compatible: "iop,ascwrap-v4", windows: [.init(index: 0, base: (1 << 36) - 0x4000, size: 0x8000)], interrupts: [], mappers: [], clockGates: [], powerGates: []),
    ]
    for bad in badDevices {
        try rejects { _ = try VPhoneH26GFXTableWindow.Platform(device: bad) }
    }

    // 2. VPhoneH26GFXMapRequest decoding & rejections.
    var memory = Data(count: memSize)
    let reqOff = 0x60B70
    let bodyOff = 0x60B38
    func writeRequest(cmd: UInt32 = 0x10, bodyPtr: UInt64? = nil,
                      vaPFN: UInt64 = 0xFFFF_FF91_0000_0000 >> 14,
                      physPFN: UInt64 = 0x2_0640_0000 >> 14,
                      count: UInt64 = 8, flags: UInt32 = 0x21B) {
        memory.putLE(cmd, at: reqOff)
        memory.putLE(bodyPtr ?? (high + UInt64(bodyOff)), at: reqOff + 8)
        memory.putLE(vaPFN, at: bodyOff)
        memory.putLE(physPFN, at: bodyOff + 8)
        memory.putLE(count, at: bodyOff + 16)
        memory.putLE(flags, at: bodyOff + 24)
    }
    func parseReq(addr: UInt64 = high + UInt64(reqOff)) throws -> VPhoneH26GFXMapRequest {
        try VPhoneH26GFXMapRequest(callOffset: 0xA94, requestAddress: addr, virtual: high,
                                codeBytes: textSize, memorySize: memSize) { off, len in
            Data(memory[off ..< off + len])
        }
    }

    writeRequest()
    let validReq = try parseReq()
    try check(validReq.command == 0x10 && validReq.virtualAddress == "0xffffff9100000000" &&
              validReq.physicalAddress == "0x206400000" && validReq.pageCount == 8 && validReq.flags == "0x21b")

    // Second observed GL1 command == 0x10 request: CpAd 4 MiB (256 pages) at 0xffffff9100020000.
    writeRequest(vaPFN: 0xFFFF_FF91_0002_0000 >> 14, physPFN: 0x2_0600_0000 >> 14, count: 256, flags: 0x21B)
    let cpReq = try parseReq()
    try check(cpReq.command == 0x10 && cpReq.virtualAddress == "0xffffff9100020000" &&
              cpReq.physicalAddress == "0x206000000" && cpReq.pageCount == 256 && cpReq.flags == "0x21b")

    // Reject bad commands, misaligned/out-of-bounds addresses, zero count, invalid VA/PA/flags.
    try rejects { _ = try parseReq(addr: high + UInt64(textSize - 16)) } // inside RX __TEXT
    try rejects { _ = try parseReq(addr: high + UInt64(reqOff + 4)) }    // misaligned header
    try rejects { _ = try parseReq(addr: high + UInt64(memSize - 8)) }   // header past end
    writeRequest(cmd: 1); try rejects { _ = try parseReq() }
    writeRequest(cmd: 0x11); try rejects { _ = try parseReq() }
    writeRequest(bodyPtr: high + UInt64(textSize - 36)); try rejects { _ = try parseReq() }
    writeRequest(bodyPtr: high + UInt64(bodyOff + 4)); try rejects { _ = try parseReq() }
    writeRequest(count: 0); try rejects { _ = try parseReq() }
    writeRequest(flags: 0x0100_021B); try rejects { _ = try parseReq() }
    writeRequest(vaPFN: 0x0000_0001_0000_0000 >> 14); try rejects { _ = try parseReq() } // TTBR0 VA
    writeRequest(vaPFN: UInt64(1) << 50); try rejects { _ = try parseReq() }
    writeRequest(physPFN: (1 << 22) - 4, count: 8); try rejects { _ = try parseReq() } // >= 36-bit IPA

    // 3. VPhoneH26GFXMMIOAccess verification & rejections.
    let root = base + 0x7C000
    var tables = Data(count: VPhoneH26GFXShadowTables.tableBytes)
    tables.putLE((root + UInt64(3 * page)) | 0x403, at: 8)                      // L1[1] -> page 3
    tables.putLE((root + UInt64(4 * page)) | 0x403, at: 3 * page + 128 * 8)     // L2[128] -> page 4
    tables.putLE(UInt64(0x0060_0002_0640_0447), at: 4 * page)                  // L3[0] -> 0x206400000 Device RW
    var text = Data(count: textSize)
    let pcOffset = 0x402D8
    text.putLE(UInt32(0xB940_410A), at: pcOffset) // LDR W10, [X8, #0x40]

    let mmio = try VPhoneH26GFXMMIOAccess(pc: high + UInt64(pcOffset), syndrome: 0x938A_0006,
                                       far: 0xFFFF_FF91_0000_0040, ipa: 0x2_0640_0040,
                                       virtual: high, text: text, sprrEL1: sprr,
                                       control: control, root: root, tables: tables)
    try check(!mmio.write && mmio.width == 4 && mmio.register == 10 && mmio.instructionWord == "0xb940410a" &&
              mmio.attrIndex == 1 && mmio.leafDescriptor == "0x60000206400447" &&
              mmio.el1ShadowLeaf == "0x60000206400c07" && mmio.el1Permission == .rw &&
              mmio.gl1Permission == .rw && mmio.walk.ipa == "0x206400040")

    // Reject Stage-1 ESR, invalid ISV, SSE set, mismatched sf/width, IPA mismatch, unmapped VA, bad PC.
    try rejects {
        _ = try VPhoneH26GFXMMIOAccess(pc: high + UInt64(pcOffset), syndrome: 0x9600_0004,
                                    far: 0xFFFF_FF91_0000_0040, ipa: 0x2_0640_0040,
                                    virtual: high, text: text, sprrEL1: sprr,
                                    control: control, root: root, tables: tables)
    }
    try rejects {
        _ = try VPhoneH26GFXMMIOAccess(pc: high + UInt64(pcOffset), syndrome: 0x9200_0006,
                                    far: 0xFFFF_FF91_0000_0040, ipa: 0x2_0640_0040,
                                    virtual: high, text: text, sprrEL1: sprr,
                                    control: control, root: root, tables: tables)
    }
    try rejects {
        _ = try VPhoneH26GFXMMIOAccess(pc: high + UInt64(pcOffset), syndrome: 0x938A_0006,
                                    far: 0xFFFF_FF91_0000_0040, ipa: 0x2_0640_0044,
                                    virtual: high, text: text, sprrEL1: sprr,
                                    control: control, root: root, tables: tables)
    }
    try rejects {
        _ = try VPhoneH26GFXMMIOAccess(pc: high + UInt64(pcOffset), syndrome: 0x938A_0006,
                                    far: 0xFFFF_FF91_0000_4040, ipa: 0x2_0640_4040,
                                    virtual: high, text: text, sprrEL1: sprr,
                                    control: control, root: root, tables: tables)
    }
    try rejects {
        _ = try VPhoneH26GFXMMIOAccess(pc: high + UInt64(textSize), syndrome: 0x938A_0006,
                                    far: 0xFFFF_FF91_0000_0040, ipa: 0x2_0640_0040,
                                    virtual: high, text: text, sprrEL1: sprr,
                                    control: control, root: root, tables: tables)
    }
}

private func testGFXCPUIO() throws {
    let valid = VPhoneD16Device(compatible: "iop,ascwrap-v4",
                                windows: [.init(index: 0, base: 0x2_0640_0000, size: 0x6C000),
                                          .init(index: 1, base: 0x2_0605_0000, size: 8)],
                                interrupts: [], mappers: ["mapper-gfx-asc"], clockGates: [], powerGates: [])
    var cpuIO = try VPhoneH26GFXCPUIO(device: valid)
    try check(cpuIO.base == 0x2_0600_0000 && cpuIO.size == 0x40_0000)

    // Reject missing device, missing secondary anchor, wrong anchor offset, or non-v4 compatible.
    try rejects { _ = try VPhoneH26GFXCPUIO(device: nil) }
    try rejects {
        _ = try VPhoneH26GFXCPUIO(device: .init(compatible: "iop,ascwrap-v4",
                                             windows: [.init(index: 0, base: 0x2_0640_0000, size: 0x6C000)],
                                             interrupts: [], mappers: [], clockGates: [], powerGates: []))
    }
    try rejects {
        _ = try VPhoneH26GFXCPUIO(device: .init(compatible: "iop,ascwrap-v4",
                                             windows: [.init(index: 0, base: 0x2_0640_0000, size: 0x6C000),
                                                       .init(index: 1, base: 0x2_0604_0000, size: 8)],
                                             interrupts: [], mappers: [], clockGates: [], powerGates: []))
    }

    // Observed +0x120008 (zero-init control R/W with UInt32 range check) and +0x51838 (read-only EHID10 mirror).
    let tuning = VPhoneIcestormTuning(aon: 0)
    let controlIPA = cpuIO.base + VPhoneH26GFXCPUIO.controlOffset
    let ehid10IPA = cpuIO.base + VPhoneH26GFXCPUIO.ehid10Offset
    try check(controlIPA == 0x2_0612_0008 && ehid10IPA == 0x2_0605_1838)
    try check(cpuIO.access(ipa: controlIPA, write: nil, tuning: tuning) == 0)
    try check(cpuIO.access(ipa: ehid10IPA, write: nil, tuning: nil) == nil)
    try check(cpuIO.access(ipa: ehid10IPA, write: nil, tuning: tuning) == 0x3000528002788)
    try check(cpuIO.access(ipa: ehid10IPA, write: 0, tuning: tuning) == nil)
    try check(cpuIO.access(ipa: controlIPA, write: 0x1234_5678, tuning: tuning) == 0x1234_5678)
    try check(cpuIO.access(ipa: controlIPA, write: nil, tuning: tuning) == 0x1234_5678)
    try check(cpuIO.access(ipa: controlIPA, write: UInt64(1) << 32, tuning: tuning) == nil)
    for badIPA: UInt64 in [0, cpuIO.base, controlIPA + 4, cpuIO.base + cpuIO.size, 0x2_0640_0040, .max] {
        try check(cpuIO.access(ipa: badIPA, write: nil, tuning: tuning) == nil)
    }
    try check(cpuIO.log.count == 4)

    // Crashlog CPU/L2 error-status offsets are rejected by default and read-only zero when enabled.
    for errOffset in VPhoneH26GFXCPUIO.errorStatusOffsets {
        try check(cpuIO.access(ipa: cpuIO.base + errOffset, write: nil, tuning: tuning) == nil)
    }
    var crashCPUIO = try VPhoneH26GFXCPUIO(device: valid, allowErrorStatusReads: true)
    for errOffset in VPhoneH26GFXCPUIO.errorStatusOffsets.sorted() {
        try check(crashCPUIO.access(ipa: crashCPUIO.base + errOffset, write: nil, tuning: tuning) == 0)
        try check(crashCPUIO.access(ipa: crashCPUIO.base + errOffset, write: 1, tuning: tuning) == nil)
    }
    try check(crashCPUIO.log.count == VPhoneH26GFXCPUIO.errorStatusOffsets.count)

    // Cluster-config 64-bit RMW (+0x140120) is rejected by default and full 64-bit R/W when enabled.
    let clusterIPA = cpuIO.base + VPhoneH26GFXCPUIO.clusterConfigOffset
    try check(clusterIPA == 0x2_0614_0120)
    try check(cpuIO.access(ipa: clusterIPA, write: nil, tuning: tuning) == nil)
    try check(cpuIO.access(ipa: clusterIPA, write: 0, tuning: tuning) == nil)
    var clusterCPUIO = try VPhoneH26GFXCPUIO(device: valid, allowErrorStatusReads: true, allowClusterConfigRMW: true)
    try check(clusterCPUIO.access(ipa: clusterIPA, write: nil, tuning: tuning) == 0)
    let sample64: UInt64 = 0x1234_5678_9ABC_DEF0
    try check(clusterCPUIO.access(ipa: clusterIPA, write: sample64, tuning: tuning) == sample64)
    try check(clusterCPUIO.access(ipa: clusterIPA, write: nil, tuning: tuning) == sample64)
    try check(clusterCPUIO.access(ipa: clusterIPA + 4, write: nil, tuning: tuning) == nil)
    try check(clusterCPUIO.log.count == 3 && clusterCPUIO.log[1].write && clusterCPUIO.log[1].value == sample64)

    // Verify log capacity bound (64 entries).
    var bounded = try VPhoneH26GFXCPUIO(device: valid)
    for _ in 0 ..< 64 { try check(bounded.access(ipa: controlIPA, write: nil, tuning: tuning) == 0) }
    try check(bounded.access(ipa: controlIPA, write: nil, tuning: tuning) == nil && bounded.log.count == 64)

    // Verify observed G14P pre-indexed CpAd load (`LDR X0, [X8, #8]!`) and OUTBOX/INBOX pair ops.
    guard let preIdx = VPhoneARM64PreIndex(word: 0xF840_8D00, syndrome: 0x9200_0006) else {
        throw TestFailure("Missing G14P CpAd pre-indexed load decoding")
    }
    try check(!preIdx.store && preIdx.base == 8 && preIdx.data == 0 && preIdx.displacement == 8)
    try check(preIdx.matches(base: 0xFFFF_FF91_0014_0000, far: 0xFFFF_FF91_0014_0008))
    try check(!preIdx.matches(base: 0xFFFF_FF91_0014_0000, far: 0xFFFF_FF91_0014_0000))
    guard let sendPair = VPhoneASCPair(word: 0xA900_5117, syndrome: 0x9200_0046),
          let recvPair = VPhoneASCPair(word: 0xA940_2508, syndrome: 0x9200_0006) else {
        throw TestFailure("Missing G14P OUTBOX/INBOX pair decoding")
    }
    try check(sendPair.store && sendPair.base == 8 && sendPair.first == 23 && sendPair.second == 20)
    try check(!recvPair.store && recvPair.base == 8 && recvPair.first == 8 && recvPair.second == 9)
}

private func testGFXUATCommandAndFenderIO() throws {
    let high: UInt64 = 0xFFFF_FF80_0000_0000
    let codeBytes = 0x54000
    let memSize = 0xF8000
    var guest = Data(count: memSize)
    let reqOff = 0xE6630
    for cmd: UInt32 in [VPhoneGFXUATCommand.idleCommand, VPhoneGFXUATCommand.wakeCommand] {
        guest.putLE(cmd, at: reqOff)
        let decoded = try VPhoneGFXUATCommand(callOffset: 0xA94, requestAddress: high + UInt64(reqOff),
                                              virtual: high, codeBytes: codeBytes, memorySize: memSize) {
            Data(guest[$0 ..< ($0 + $1)])
        }
        try check(decoded.callOffset == 0xA94 && decoded.requestOffset == reqOff && decoded.command == cmd &&
                  decoded.contextID == nil && decoded.returnedTo == nil && decoded.result == nil)
    }
    for badCmd: UInt32 in [0, 1, 4, 0x10, 0x21] {
        guest.putLE(badCmd, at: reqOff)
        try rejects {
            _ = try VPhoneGFXUATCommand(callOffset: 0xA94, requestAddress: high + UInt64(reqOff),
                                        virtual: high, codeBytes: codeBytes, memorySize: memSize) {
                Data(guest[$0 ..< ($0 + $1)])
            }
        }
    }
    let payloadOff = 0xE6700
    guest.putLE(VPhoneGFXUATCommand.flushCommand, at: reqOff)
    guest.putLE(high + UInt64(payloadOff), at: reqOff + 8)
    for ctx: UInt32 in [VPhoneGFXUATLayout.kernelFlushContext, VPhoneGFXUATLayout.inactiveUserFlushContext] {
        guest.putLE(ctx, at: payloadOff + 4)
        let decoded = try VPhoneGFXUATCommand(callOffset: 0xA94, requestAddress: high + UInt64(reqOff),
                                              virtual: high, codeBytes: codeBytes, memorySize: memSize,
                                              allowFlush: true) {
            Data(guest[$0 ..< ($0 + $1)])
        }
        try check(decoded.callOffset == 0xA94 && decoded.requestOffset == reqOff &&
                  decoded.command == VPhoneGFXUATCommand.flushCommand && decoded.contextID == ctx &&
                  decoded.returnedTo == nil && decoded.result == nil)
    }
    for badPayload: UInt64 in [0, high + UInt64(codeBytes - 8), high + UInt64(payloadOff + 4),
                               high + UInt64(memSize - 4), high + UInt64(memSize)] {
        guest.putLE(badPayload, at: reqOff + 8)
        try rejects {
            _ = try VPhoneGFXUATCommand(callOffset: 0xA94, requestAddress: high + UInt64(reqOff),
                                        virtual: high, codeBytes: codeBytes, memorySize: memSize,
                                        allowFlush: true) {
                Data(guest[$0 ..< ($0 + $1)])
            }
        }
    }
    guest.putLE(VPhoneGFXUATCommand.flushCommand, at: memSize - 8)
    try rejects {
        _ = try VPhoneGFXUATCommand(callOffset: 0xA94, requestAddress: high + UInt64(memSize - 8),
                                    virtual: high, codeBytes: codeBytes, memorySize: memSize,
                                    allowFlush: true) {
            Data(guest[$0 ..< ($0 + $1)])
        }
    }
    guest.putLE(VPhoneGFXUATCommand.idleCommand, at: reqOff)
    for badAddr: UInt64 in [high, high + UInt64(codeBytes - 8), high + UInt64(reqOff + 4),
                            high + UInt64(memSize - 4), high + UInt64(memSize)] {
        try rejects {
            _ = try VPhoneGFXUATCommand(callOffset: 0xA94, requestAddress: badAddr,
                                        virtual: high, codeBytes: codeBytes, memorySize: memSize) {
                Data(guest[$0 ..< ($0 + $1)])
            }
        }
    }

    let sgx = VPhoneD16Device(compatible: "gpu,t8110",
                              windows: [.init(index: 0, base: 0x2_0400_0000, size: 0x400_0000)],
                              interrupts: [], mappers: [], clockGates: [], powerGates: [])
    try rejects { _ = try VPhoneGFXFenderIO(sgx: nil) }
    try rejects {
        _ = try VPhoneGFXFenderIO(sgx: .init(compatible: "gpu,other", windows: sgx.windows,
                                             interrupts: [], mappers: [], clockGates: [], powerGates: []))
    }
    try rejects {
        _ = try VPhoneGFXFenderIO(sgx: .init(compatible: "gpu,t8110",
                                             windows: [.init(index: 0, base: 0x2_0400_0004, size: 0x4000)],
                                             interrupts: [], mappers: [], clockGates: [], powerGates: []))
    }
    var fender = try VPhoneGFXFenderIO(sgx: sgx)
    try check(fender.base == 0x2_0400_0000 && fender.size == 0x400_0000 && fender.configValue == 0)
    try check(fender.access(ipa: fender.base + 0x1C, write: nil) == 0)
    try check(fender.access(ipa: fender.base + 0x1C, write: 0) == nil)
    for badIPA: UInt64 in [0, fender.base, fender.base + 0x18, fender.base + 0x1E, fender.base + 0x20,
                           fender.base + 0x2040, fender.base + fender.size] {
        try check(fender.access(ipa: badIPA, write: nil) == nil)
    }
    try check(fender.log == [.init(offset: 0x1C, write: false, value: 0)])
    var nonzero = try VPhoneGFXFenderIO(sgx: sgx, configValue: 0x4000)
    try check(nonzero.access(ipa: nonzero.base + 0x1C, write: nil) == 0x4000)
    var bounded = try VPhoneGFXFenderIO(sgx: sgx)
    for _ in 0 ..< 64 { try check(bounded.access(ipa: bounded.base + 0x1C, write: nil) == 0) }
    try check(bounded.access(ipa: bounded.base + 0x1C, write: nil) == nil && bounded.log.count == 64)

    // Grounded H9 Fender power sub-region profile (DFenderMGPUCfg, GFenderCfg, GCPMS, GMGIFAF).
    try rejects { _ = try VPhoneGFXFenderIO(sgx: sgx, profile: .fenderPower) }
    try rejects {
        _ = try VPhoneGFXFenderIO(sgx: .init(compatible: "gpu,t8110",
                                             windows: [.init(index: 0, base: 0x2_0400_0000, size: 0x400_0000),
                                                       .init(index: 1, base: 0x2_04D0_4000, size: 0x2_0000)],
                                             interrupts: [], mappers: [], clockGates: [], powerGates: []),
                                  profile: .fenderPower)
    }
    try rejects {
        _ = try VPhoneGFXFenderIO(sgx: .init(compatible: "gpu,t8110",
                                             windows: [.init(index: 0, base: 0x2_0400_0000, size: 0x400_0000),
                                                       .init(index: 1, base: 0x2_04D0_0000, size: 0x1_0000)],
                                             interrupts: [], mappers: [], clockGates: [], powerGates: []),
                                  profile: .fenderPower)
    }
    try rejects {
        _ = try VPhoneGFXFenderIO(sgx: .init(compatible: "gpu,t8110",
                                             windows: [.init(index: 0, base: 0x2_0400_0000, size: 0xD6_0000),
                                                       .init(index: 1, base: 0x2_04D0_0000, size: 0x2_0000)],
                                             interrupts: [], mappers: [], clockGates: [], powerGates: []),
                                  profile: .fenderPower)
    }
    let sgxPower = VPhoneD16Device(compatible: "gpu,t8110",
                                   windows: [.init(index: 0, base: 0x2_0400_0000, size: 0x400_0000),
                                             .init(index: 1, base: 0x2_04D0_0000, size: 0x2_0000)],
                                   interrupts: [], mappers: [], clockGates: [], powerGates: [])
    var powerFender = try VPhoneGFXFenderIO(sgx: sgxPower, profile: .fenderPower)
    try check(powerFender.profile == .fenderPower)
    try check(powerFender.access(ipa: sgxPower.base + VPhoneGFXFenderIO.gfenderCfgCoreOffset, write: nil) == 0)
    try check(powerFender.access(ipa: sgxPower.base + VPhoneGFXFenderIO.gfenderCfgCoreOffset, write: 1) == nil)
    try check(powerFender.access(ipa: sgxPower.base + VPhoneGFXFenderIO.dfenderMGPUPowerOffset, write: nil) == nil)
    try check(powerFender.access(ipa: sgxPower.base + VPhoneGFXFenderIO.dfenderMGPUPowerOffset, write: 0x8C21) == 0x8C21)
    for off in stride(from: VPhoneGFXFenderIO.gcpmsTableOffsets.lowerBound,
                      through: VPhoneGFXFenderIO.gcpmsTableOffsets.upperBound, by: 4) {
        try check(powerFender.access(ipa: sgxPower.base + off, write: nil) == nil)
        try check(powerFender.access(ipa: sgxPower.base + off, write: 0) == 0)
    }
    try check(powerFender.access(ipa: sgxPower.base + VPhoneGFXFenderIO.gmgifafControlOffset, write: nil) == 0)
    try check(powerFender.access(ipa: sgxPower.base + VPhoneGFXFenderIO.gmgifafControlOffset, write: 0x1234) == 0x1234)
    try check(powerFender.access(ipa: sgxPower.base + VPhoneGFXFenderIO.gmgifafControlOffset, write: nil) == 0x1234)
    for badOffset: UInt64 in [0x1C, 0xD0_177C, 0xD0_1784, 0xD1_00FC, 0xD1_0140, 0xD6_106C, 0xD6_1072, 0xD6_1074] {
        try check(powerFender.access(ipa: sgxPower.base + badOffset, write: nil) == nil)
        try check(powerFender.access(ipa: sgxPower.base + badOffset, write: 0) == nil)
    }
    try check(powerFender.log.count == 21)
    var powerBounded = try VPhoneGFXFenderIO(sgx: sgxPower, profile: .fenderPower)
    for _ in 0 ..< 64 {
        try check(powerBounded.access(ipa: sgxPower.base + VPhoneGFXFenderIO.gfenderCfgCoreOffset, write: nil) == 0)
    }
    try check(powerBounded.access(ipa: sgxPower.base + VPhoneGFXFenderIO.gfenderCfgCoreOffset, write: nil) == nil &&
              powerBounded.log.count == 64)

    // H10: VPhoneH26GFXGuardBank.enterResumeConfig (EL1h M == 5) and GFenderCfg +0x2040 sleep-flag opt-in.
    var resumeBank = VPhoneH26GFXGuardBank(vectors: 0xFFFF_FF80_0000_1000)
    try rejects { _ = try resumeBank.enter(callerFlags: 0x3C5) }
    try check(resumeBank.returnFlags == nil)
    for badMode: UInt64 in [0, 1, 2, 3, 4, 6, 7, 8, 9, 15] {
        try rejects { _ = try resumeBank.enterResumeConfig(callerFlags: 0x3C0 | badMode) }
        try check(resumeBank.returnFlags == nil)
    }
    try check(try resumeBank.enterResumeConfig(callerFlags: 0x3C5) == 0x3C5)
    try check(resumeBank.takeReturnFlags() == 0x3C5 && resumeBank.takeReturnFlags() == nil)
    try check(try resumeBank.enterResumeConfig(callerFlags: 0x6000_0005) == 0x6000_03C5)
    try check(resumeBank.takeReturnFlags() == 0x6000_0005)

    // Default .fenderPower (allowSleepFlag == false) and .legacyGFenderCfg reject GFenderCfg +0x2040.
    try check(powerFender.access(ipa: sgxPower.base + VPhoneGFXFenderIO.gfenderCfgSleepOffset, write: nil) == nil)
    try check(powerFender.access(ipa: sgxPower.base + VPhoneGFXFenderIO.gfenderCfgSleepOffset, write: 0) == nil)
    var legacyWithFlag = try VPhoneGFXFenderIO(sgx: sgxPower, profile: .legacyGFenderCfg, allowSleepFlag: true)
    try check(legacyWithFlag.access(ipa: sgxPower.base + VPhoneGFXFenderIO.gfenderCfgSleepOffset, write: nil) == nil)
    try check(legacyWithFlag.access(ipa: sgxPower.base + VPhoneGFXFenderIO.gfenderCfgSleepOffset, write: 0) == nil)
    var wakeFender = try VPhoneGFXFenderIO(sgx: sgxPower, profile: .fenderPower, allowSleepFlag: true)
    try check(wakeFender.allowSleepFlag)
    try check(wakeFender.access(ipa: sgxPower.base + VPhoneGFXFenderIO.gfenderCfgSleepOffset, write: nil) == 0)
    try check(wakeFender.access(ipa: sgxPower.base + VPhoneGFXFenderIO.gfenderCfgSleepOffset, write: 3) == 3)
    try check(wakeFender.access(ipa: sgxPower.base + VPhoneGFXFenderIO.gfenderCfgSleepOffset, write: nil) == 3)
    try check(wakeFender.access(ipa: sgxPower.base + VPhoneGFXFenderIO.gfenderCfgSleepOffset, write: 2) == 2)
    try check(wakeFender.access(ipa: sgxPower.base + VPhoneGFXFenderIO.gfenderCfgSleepOffset, write: nil) == 2)
    for badOffset: UInt64 in [0xD0_603C, 0xD0_6042, 0xD0_6044] {
        try check(wakeFender.access(ipa: sgxPower.base + badOffset, write: nil) == nil)
        try check(wakeFender.access(ipa: sgxPower.base + badOffset, write: 0) == nil)
    }
    try check(wakeFender.log.count == 5)

    // H11: Isolated 64-bit SGX Core aperture observation model (.mmuFlush) and H11 UAT layout variants.
    try rejects { _ = try VPhoneGFXSGXIO(sgx: nil, profile: .mmuFlush) }
    try rejects {
        _ = try VPhoneGFXSGXIO(sgx: .init(compatible: "gpu,other", windows: sgxPower.windows,
                                          interrupts: [], mappers: [], clockGates: [], powerGates: []),
                               profile: .mmuFlush)
    }
    try rejects {
        _ = try VPhoneGFXSGXIO(sgx: .init(compatible: "gpu,t8110",
                                          windows: [.init(index: 0, base: 0x2_0400_0004, size: 0x2_0000)],
                                          interrupts: [], mappers: [], clockGates: [], powerGates: []),
                               profile: .mmuFlush)
    }
    try rejects {
        _ = try VPhoneGFXSGXIO(sgx: .init(compatible: "gpu,t8110",
                                          windows: [.init(index: 0, base: 0x2_0400_0000, size: 0x1_0000)],
                                          interrupts: [], mappers: [], clockGates: [], powerGates: []),
                               profile: .mmuFlush)
    }
    var sgxIO = try VPhoneGFXSGXIO(sgx: sgxPower, profile: .mmuFlush)
    try check(sgxIO.base == 0x2_0400_0000 && sgxIO.size == 0x2_0000 && sgxIO.lastFlushCommand == nil)
    let flushCmdIPA = sgxIO.base + VPhoneGFXSGXIO.mmuFlushCommandOffset
    let flushStatusIPA = sgxIO.base + VPhoneGFXSGXIO.mmuFlushStatusOffset
    let flushValue: UInt64 = 0x0000_0011_000B_0000
    // Reject wrong width, unaligned IPA, disallowed directions, and unmodeled offsets (including AGFACREInit +0x17608).
    try check(sgxIO.access(ipa: flushCmdIPA, width: 4, write: flushValue) == nil)
    try check(sgxIO.access(ipa: flushCmdIPA + 4, width: 8, write: flushValue) == nil)
    try check(sgxIO.access(ipa: flushCmdIPA, width: 8, write: nil) == nil)
    try check(sgxIO.access(ipa: flushStatusIPA, width: 4, write: nil) == nil)
    try check(sgxIO.access(ipa: flushStatusIPA, width: 8, write: 0) == nil)
    for badOffset: UInt64 in [0x0, 0x1_7608, 0x1_8028, 0x1_8034, 0x1_8040, 0x2_0000] {
        try check(sgxIO.access(ipa: sgxIO.base + badOffset, width: 8, write: nil) == nil)
        try check(sgxIO.access(ipa: sgxIO.base + badOffset, width: 8, write: 3) == nil)
    }
    try check(sgxIO.log.isEmpty && sgxIO.lastFlushCommand == nil)
    try check(sgxIO.access(ipa: flushCmdIPA, width: 8, write: flushValue) == flushValue)
    try check(sgxIO.access(ipa: flushStatusIPA, width: 8, write: nil) == 0)
    try check(sgxIO.lastFlushCommand == flushValue && sgxIO.log == [
        .init(offset: VPhoneGFXSGXIO.mmuFlushCommandOffset, width: 8, write: true, value: flushValue),
        .init(offset: VPhoneGFXSGXIO.mmuFlushStatusOffset, width: 8, write: false, value: 0),
    ])
    var sgxBounded = try VPhoneGFXSGXIO(sgx: sgxPower, profile: .mmuFlush)
    for _ in 0 ..< 64 { try check(sgxBounded.access(ipa: flushStatusIPA, width: 8, write: nil) == 0) }
    try check(sgxBounded.access(ipa: flushStatusIPA, width: 8, write: nil) == nil && sgxBounded.log.count == 64)

    // H11 UAT layout variants: doorbell sequences, SGX Core mapping opt-in, and snapshot validation.
    let basePA: UInt64 = 0x8_0000_0000
    let dcEventLayout = try VPhoneGFXUATLayout(physical: basePA, sgx: sgxPower, variant: .deviceControlEvent)
    try check(dcEventLayout.h11DataBase == basePA + VPhoneGFXUATLayout.h11DataOffset &&
              dcEventLayout.initialH11Data?.count == VPhoneGFXUATLayout.h11DataBytes &&
              dcEventLayout.sgxCorePhysical == nil && dcEventLayout.sgxCoreVA == nil &&
              dcEventLayout.doorbellMessages == [VPhoneGFXUATLayout.deviceControlDoorbellMessage] &&
              dcEventLayout.doorbellWritePointerOffset(step: 0) == VPhoneGFXUATLayout.h11DeviceControlWritePtrOffset &&
              dcEventLayout.doorbellWritePointerOffset(step: 1) == nil)
    let mmuLayout = try VPhoneGFXUATLayout(physical: basePA, sgx: sgxPower, variant: .deviceControlMMUFlush)
    try check(mmuLayout.sgxCorePhysical == sgxPower.base && mmuLayout.sgxCoreVA == VPhoneGFXUATLayout.sgxCoreVA &&
              mmuLayout.doorbellMessages == [VPhoneGFXUATLayout.deviceControlDoorbellMessage])
    let taLayout = try VPhoneGFXUATLayout(physical: basePA, sgx: sgxPower, variant: .submitTA)
    try check(taLayout.sgxCorePhysical == sgxPower.base &&
              taLayout.doorbellMessages == [VPhoneGFXUATLayout.taDoorbellMessage] &&
              taLayout.doorbellWritePointerOffset(step: 0) == VPhoneGFXUATLayout.h11TARingWritePtrOffset)
    let wakeLayout = try VPhoneGFXUATLayout(physical: basePA, sgx: sgxPower, variant: .earlyWake)
    try check(wakeLayout.sgxCorePhysical == sgxPower.base &&
              wakeLayout.doorbellMessages == [VPhoneGFXUATLayout.deviceControlDoorbellMessage,
                                              VPhoneGFXUATLayout.earlyWakeDoorbellMessage] &&
              wakeLayout.doorbellWritePointerOffset(step: 0) == VPhoneGFXUATLayout.h11DeviceControlWritePtrOffset &&
              wakeLayout.doorbellWritePointerOffset(step: 1) == nil)
    let emptyGPT = Data(count: VPhoneGFXUATLayout.gptbatSize)
    try rejects {
        _ = try dcEventLayout.report(gptbat: emptyGPT, ppl: dcEventLayout.initialPPL,
                                     sharedData: dcEventLayout.initialSharedData, h11Data: nil)
    }
    try rejects {
        _ = try dcEventLayout.report(gptbat: emptyGPT, ppl: dcEventLayout.initialPPL,
                                     sharedData: dcEventLayout.initialSharedData, h11Data: Data(count: 16))
    }
    let h9Layout = try VPhoneGFXUATLayout(physical: basePA, sgx: sgxPower, variant: .fenderPower)
    try rejects {
        _ = try h9Layout.report(gptbat: emptyGPT, ppl: h9Layout.initialPPL,
                                sharedData: h9Layout.initialSharedData,
                                h11Data: Data(count: VPhoneGFXUATLayout.h11DataBytes))
    }

    // H12: Opt-in DFenderMGPUCfg +0x1500 (`allowPowerUp`), SGX Core `.powerUp` profile, and 0x86 Host Halt layouts.
    try check(powerFender.access(ipa: sgxPower.base + VPhoneGFXFenderIO.dfenderMGPUCoreMaskOffset, write: nil) == nil)
    try check(powerFender.access(ipa: sgxPower.base + VPhoneGFXFenderIO.dfenderMGPUCoreMaskOffset, write: 0) == nil)
    var legacyPowerUp = try VPhoneGFXFenderIO(sgx: sgxPower, profile: .legacyGFenderCfg, allowPowerUp: true)
    try check(legacyPowerUp.access(ipa: sgxPower.base + VPhoneGFXFenderIO.dfenderMGPUCoreMaskOffset, write: nil) == nil)
    var powerUpFender = try VPhoneGFXFenderIO(sgx: sgxPower, profile: .fenderPower, allowPowerUp: true)
    try check(powerUpFender.allowPowerUp)
    try check(powerUpFender.access(ipa: sgxPower.base + VPhoneGFXFenderIO.dfenderMGPUCoreMaskOffset, write: nil) == 0)
    try check(powerUpFender.access(ipa: sgxPower.base + VPhoneGFXFenderIO.dfenderMGPUCoreMaskOffset, write: 1) == nil)
    for badOffset: UInt64 in [0xD0_14FC, 0xD0_1504, 0xD1_0000, 0xD1_0010, 0xD1_1008] {
        try check(powerUpFender.access(ipa: sgxPower.base + badOffset, write: nil) == nil)
        try check(powerUpFender.access(ipa: sgxPower.base + badOffset, write: 0) == nil)
    }
    try check(powerUpFender.log == [.init(offset: VPhoneGFXFenderIO.dfenderMGPUCoreMaskOffset, write: false, value: 0)])

    // SGX Core `.powerUp`: 92 empirically hit 64-bit offsets (84 WO, 1 RO, 7 RW) + 2 `.mmuFlush` offsets; logLimit = 256.
    try check(VPhoneGFXSGXIO.powerUpWriteOnlyOffsets.count == 84 &&
              VPhoneGFXSGXIO.powerUpReadOnlyOffsets.count == 1 &&
              VPhoneGFXSGXIO.powerUpReadWriteOffsets.count == 7 &&
              VPhoneGFXSGXIO.powerUpWriteOnlyOffsets.isDisjoint(with: VPhoneGFXSGXIO.powerUpReadOnlyOffsets) &&
              VPhoneGFXSGXIO.powerUpWriteOnlyOffsets.isDisjoint(with: VPhoneGFXSGXIO.powerUpReadWriteOffsets) &&
              VPhoneGFXSGXIO.powerUpReadOnlyOffsets.isDisjoint(with: VPhoneGFXSGXIO.powerUpReadWriteOffsets))
    var sgxPowerUp = try VPhoneGFXSGXIO(sgx: sgxPower, profile: .powerUp)
    try check(sgxPowerUp.logLimit == 256 && sgxIO.logLimit == 64)
    try check(sgxPowerUp.access(ipa: sgxPowerUp.base + 0x1_7608, width: 8, write: 3) == 3)
    try check(sgxPowerUp.access(ipa: sgxPowerUp.base + 0x1_7608, width: 8, write: nil) == nil)
    try check(sgxPowerUp.access(ipa: sgxPowerUp.base + 0x1_7608, width: 4, write: 3) == nil)
    try check(sgxPowerUp.access(ipa: sgxPowerUp.base + 0x1_C058, width: 8, write: 0) == 0)
    try check(sgxPowerUp.access(ipa: sgxPowerUp.base + 0x1_0A08, width: 8, write: 0xA_0002_0C3C) == 0xA_0002_0C3C)
    try check(sgxPowerUp.access(ipa: sgxPowerUp.base + 0x1_3028, width: 8, write: nil) == 0)
    try check(sgxPowerUp.access(ipa: sgxPowerUp.base + 0x1_3028, width: 8, write: 1) == nil)
    try check(sgxPowerUp.access(ipa: sgxPowerUp.base + 0x1_5200, width: 8, write: nil) == 0)
    try check(sgxPowerUp.access(ipa: sgxPowerUp.base + 0x1_5200, width: 8, write: 0x1_0000) == 0x1_0000)
    try check(sgxPowerUp.access(ipa: sgxPowerUp.base + 0x1_5200, width: 8, write: nil) == 0x1_0000)
    try check(sgxPowerUp.access(ipa: flushCmdIPA, width: 8, write: flushValue) == flushValue)
    try check(sgxPowerUp.access(ipa: flushStatusIPA, width: 8, write: nil) == 0)
    for unhitOffset: UInt64 in [0x0, 0x0_1048, 0x0_1108, 0x0_1B08, 0x0_40E0, 0x1_5050, 0x1_7610, 0x1_C054, 0x2_0000] {
        try check(sgxPowerUp.access(ipa: sgxPowerUp.base + unhitOffset, width: 8, write: nil) == nil)
        try check(sgxPowerUp.access(ipa: sgxPowerUp.base + unhitOffset, width: 8, write: 0) == nil)
    }
    try check(sgxPowerUp.log.count == 9)
    var sgxPowerUpBounded = try VPhoneGFXSGXIO(sgx: sgxPower, profile: .powerUp)
    for _ in 0 ..< 256 { try check(sgxPowerUpBounded.access(ipa: sgxPowerUpBounded.base + 0x1_3028, width: 8, write: nil) == 0) }
    try check(sgxPowerUpBounded.access(ipa: sgxPowerUpBounded.base + 0x1_3028, width: 8, write: nil) == nil &&
              sgxPowerUpBounded.log.count == 256)

    // H12 Host Halt (0x86) layouts: cookie mismatch, watchpoint wait, and 4-state recovery + post-recovery cmd 0x29.
    let expectedHaltVA = VPhoneGFXUATLayout.sharedRegionVABase +
        UInt64(VPhoneGFXUATLayout.sharedDataPages * VPhoneGFXUATLayout.pageSize + VPhoneGFXUATLayout.h11RegionDHaltStateOffset)
    let haltBad = try VPhoneGFXUATLayout(physical: basePA, sgx: sgxPower, variant: .hostHaltBadCookie)
    try check(haltBad.sgxCorePhysical == nil && haltBad.hostHaltStateVA == nil &&
              haltBad.doorbellMessages == [VPhoneGFXUATLayout.hostHaltDoorbellTag | VPhoneGFXUATLayout.hostHaltWrongCookie] &&
              haltBad.doorbellWritePointerOffset(step: 0) == nil)
    let haltWait = try VPhoneGFXUATLayout(physical: basePA, sgx: sgxPower, variant: .hostHaltWait)
    try check(haltWait.sgxCorePhysical == nil && haltWait.hostHaltStateVA == expectedHaltVA &&
              haltWait.doorbellMessages == [VPhoneGFXUATLayout.hostHaltDoorbellTag | VPhoneGFXUATLayout.hostHaltCookie] &&
              haltWait.doorbellWritePointerOffset(step: 0) == nil)
    let haltRecover = try VPhoneGFXUATLayout(physical: basePA, sgx: sgxPower, variant: .hostHaltRecover)
    try check(haltRecover.sgxCorePhysical == sgxPower.base && haltRecover.hostHaltStateVA == expectedHaltVA &&
              haltRecover.doorbellMessages == [VPhoneGFXUATLayout.hostHaltDoorbellTag | VPhoneGFXUATLayout.hostHaltCookie,
                                               VPhoneGFXUATLayout.deviceControlDoorbellMessage] &&
              haltRecover.doorbellWritePointerOffset(step: 0) == nil &&
              haltRecover.doorbellWritePointerOffset(step: 1) == VPhoneGFXUATLayout.h11DeviceControlWritePtrOffset)
    let haltReport = try haltRecover.report(gptbat: emptyGPT, ppl: haltRecover.initialPPL,
                                            sharedData: haltRecover.initialSharedData,
                                            h11Data: haltRecover.initialH11Data,
                                            observedHaltStates: [1, 3])
    try check(haltReport.haltCookie == "0x4812c004b1d" && haltReport.haltState == 0 && haltReport.haltFlag == 0 &&
              haltReport.haltStatusState == 0 && haltReport.haltStatusCount == 0 &&
              haltReport.observedHaltStates == [1, 3])

    // H13: SGX Core `.submitKick` profile (48 WO64, 2 RO64, 1 RW64, 15 WO32, 3 RO32 + 2 kicks + 6 GPU IRQ regs; logLimit = 512).
    try check(VPhoneGFXSGXIO.submitKickWriteOnly64Offsets.count == 48 &&
              VPhoneGFXSGXIO.submitKickReadOnly64Offsets.count == 2 &&
              VPhoneGFXSGXIO.submitKickReadWrite64Offsets.count == 1 &&
              VPhoneGFXSGXIO.submitKickWriteOnly32Offsets.count == 15 &&
              VPhoneGFXSGXIO.submitKickReadOnly32Offsets.count == 3 &&
              VPhoneGFXSGXIO.submitKickWriteOnly64Offsets.isDisjoint(with: VPhoneGFXSGXIO.submitKickReadOnly64Offsets) &&
              VPhoneGFXSGXIO.submitKickWriteOnly64Offsets.isDisjoint(with: VPhoneGFXSGXIO.submitKickReadWrite64Offsets) &&
              VPhoneGFXSGXIO.submitKickReadOnly64Offsets.isDisjoint(with: VPhoneGFXSGXIO.submitKickReadWrite64Offsets) &&
              VPhoneGFXSGXIO.submitKickWriteOnly32Offsets.isDisjoint(with: VPhoneGFXSGXIO.submitKickReadOnly32Offsets) &&
              VPhoneGFXSGXIO.submitKickWriteOnly64Offsets.isDisjoint(with: VPhoneGFXSGXIO.powerUpWriteOnlyOffsets) &&
              VPhoneGFXSGXIO.submitKickReadOnly64Offsets.isDisjoint(with: VPhoneGFXSGXIO.powerUpReadOnlyOffsets))
    // `.powerUp` must continue rejecting 32-bit writes, kick registers, and submitKick offsets.
    try check(sgxPowerUp.kickSummary == nil && !sgxPowerUp.hasPendingGPUIRQ)
    try check(sgxPowerUp.access(ipa: sgxPowerUp.base + VPhoneGFXSGXIO.cdmKickOffset, width: 4, write: 1) == nil)
    try check(sgxPowerUp.access(ipa: sgxPowerUp.base + VPhoneGFXSGXIO.vdmKickOffset, width: 4, write: 1) == nil)
    try check(sgxPowerUp.access(ipa: sgxPowerUp.base + 0x1_0200, width: 4, write: 0) == nil)
    try check(sgxPowerUp.access(ipa: sgxPowerUp.base + 0x0_1930, width: 8, write: 1) == nil)

    var sgxKick = try VPhoneGFXSGXIO(sgx: sgxPower, profile: .submitKick)
    try check(sgxKick.logLimit == 512 && !sgxKick.hasPendingGPUIRQ)
    try check(sgxKick.kickSummary == .init(cdmKicks: 0, vdmKicks: 0, gpuIRQDeliveries: 0,
                                           pendingGPUIRQStatus: "0x0",
                                           pendingCDMCompleteMask: "0x0",
                                           pendingTACompleteMask: "0x0"))
    // Slot selection + CDM kick derives slot mask (slot 2 -> 0x4) and raises/ACKs GPU IRQ bit 17 (0x20000).
    try check(sgxKick.access(ipa: sgxKick.base + VPhoneGFXSGXIO.cdmSlotSelectOffset, width: 8, write: 2) == 2)
    try check(sgxKick.access(ipa: sgxKick.base + VPhoneGFXSGXIO.cdmKickOffset, width: 4, write: nil) == nil)
    try check(sgxKick.access(ipa: sgxKick.base + VPhoneGFXSGXIO.cdmKickOffset, width: 8, write: 1) == nil)
    try check(sgxKick.access(ipa: sgxKick.base + VPhoneGFXSGXIO.cdmKickOffset, width: 4, write: 1) == 1)
    try check(sgxKick.cdmKickCount == 1 && sgxKick.vdmKickCount == 0 && sgxKick.lastCDMSlotMask == 0x4)
    sgxKick.raiseCDMCompletionIRQ()
    try check(sgxKick.hasPendingGPUIRQ &&
              sgxKick.access(ipa: sgxKick.base + VPhoneGFXSGXIO.gpuIRQStatusOffset, width: 8, write: nil) == 0x2_0000 &&
              sgxKick.access(ipa: sgxKick.base + VPhoneGFXSGXIO.cdmCompleteStatusOffset, width: 8, write: nil) == 0x4)
    try check(sgxKick.access(ipa: sgxKick.base + VPhoneGFXSGXIO.gpuIRQStatusOffset, width: 8, write: 0) == nil)
    try check(sgxKick.access(ipa: sgxKick.base + VPhoneGFXSGXIO.gpuIRQAckOffset, width: 8, write: nil) == nil)
    try check(sgxKick.access(ipa: sgxKick.base + VPhoneGFXSGXIO.gpuIRQAckOffset, width: 8, write: 0x2_0000) == 0x2_0000 &&
              sgxKick.access(ipa: sgxKick.base + VPhoneGFXSGXIO.cdmCompleteAckOffset, width: 8, write: 0x4) == 0x4 &&
              !sgxKick.hasPendingGPUIRQ && sgxKick.cdmCompleteMask == 0)
    // Slot selection + VDM kick derives slot mask (slot 1 -> 0x2) and raises/ACKs GPU IRQ bit 2 (0x4).
    try check(sgxKick.access(ipa: sgxKick.base + VPhoneGFXSGXIO.taSlotSelectOffset, width: 8, write: 1) == 1)
    try check(sgxKick.access(ipa: sgxKick.base + VPhoneGFXSGXIO.vdmKickOffset, width: 4, write: 1) == 1)
    try check(sgxKick.vdmKickCount == 1 && sgxKick.lastVDMSlotMask == 0x2)
    sgxKick.raiseTACompletionIRQ()
    try check(sgxKick.hasPendingGPUIRQ &&
              sgxKick.access(ipa: sgxKick.base + VPhoneGFXSGXIO.gpuIRQStatusOffset, width: 8, write: nil) == 0x4 &&
              sgxKick.access(ipa: sgxKick.base + VPhoneGFXSGXIO.taCompleteStatusOffset, width: 8, write: nil) == 0x2)
    try check(sgxKick.access(ipa: sgxKick.base + VPhoneGFXSGXIO.gpuIRQAckOffset, width: 8, write: 0x4) == 0x4 &&
              sgxKick.access(ipa: sgxKick.base + VPhoneGFXSGXIO.taCompleteAckOffset, width: 8, write: 0x2) == 0x2 &&
              !sgxKick.hasPendingGPUIRQ && sgxKick.taCompleteMask == 0)
    // Read-only 32/64, write-only 32/64, R/W 64, and strict rejection of pruned/unhit offsets.
    try check(sgxKick.access(ipa: sgxKick.base + 0x1_A450, width: 4, write: nil) == 0)
    try check(sgxKick.access(ipa: sgxKick.base + 0x1_A450, width: 4, write: 1) == nil)
    try check(sgxKick.access(ipa: sgxKick.base + 0x1_7638, width: 8, write: nil) == 0)
    try check(sgxKick.access(ipa: sgxKick.base + 0x1_7638, width: 8, write: 1) == nil)
    try check(sgxKick.access(ipa: sgxKick.base + 0x1_7610, width: 8, write: 0x55) == 0x55)
    try check(sgxKick.access(ipa: sgxKick.base + 0x1_7610, width: 8, write: nil) == 0x55)
    for badOff: UInt64 in [0x0_1920, 0x0_40D0, 0x0_40D8, 0x1_0A50, 0x1_0A58, 0x1_6854, 0x1_7640] {
        try check(sgxKick.access(ipa: sgxKick.base + badOff, width: 4, write: nil) == nil)
        try check(sgxKick.access(ipa: sgxKick.base + badOff, width: 4, write: 0) == nil)
        try check(sgxKick.access(ipa: sgxKick.base + badOff, width: 8, write: nil) == nil)
        try check(sgxKick.access(ipa: sgxKick.base + badOff, width: 8, write: 0) == nil)
    }
    var sgxKickBounded = try VPhoneGFXSGXIO(sgx: sgxPower, profile: .submitKick)
    for _ in 0 ..< 512 { try check(sgxKickBounded.access(ipa: sgxKickBounded.base + 0x1_7638, width: 8, write: nil) == 0) }
    try check(sgxKickBounded.access(ipa: sgxKickBounded.base + 0x1_7638, width: 8, write: nil) == nil &&
              sgxKickBounded.log.count == 512)

    // H13 Compute & TA work submission UAT layouts and reports.
    let clWork = try VPhoneGFXUATLayout(physical: basePA, sgx: sgxPower, variant: .submitCompute)
    try check(clWork.sgxCorePhysical == sgxPower.base &&
              clWork.doorbellMessages == [VPhoneGFXUATLayout.taDoorbellMessage] &&
              clWork.doorbellWritePointerOffset(step: 0) == VPhoneGFXUATLayout.h13ComputeRingWritePtrOffset &&
              clWork.doorbellWritePointerOffset(step: 1) == nil)
    let clReport = try clWork.report(gptbat: emptyGPT, ppl: clWork.initialPPL,
                                     sharedData: clWork.initialSharedData, h11Data: clWork.initialH11Data)
    try check(clReport.dagInitFlag == 1 && clReport.computeRingReadPointer == 0 &&
              clReport.computeChannelReadPointer == 0 && clReport.workStamp64 == "0x0" &&
              clReport.workFWStamp32 == 0 && clReport.eventRingWritePointer == 0 &&
              clReport.secondEventType == nil && clReport.secondEventMask == nil)
    let taWork = try VPhoneGFXUATLayout(physical: basePA, sgx: sgxPower, variant: .submitTAWork)
    try check(taWork.sgxCorePhysical == sgxPower.base &&
              taWork.doorbellMessages == [VPhoneGFXUATLayout.taDoorbellMessage] &&
              taWork.doorbellWritePointerOffset(step: 0) == VPhoneGFXUATLayout.h11TARingWritePtrOffset &&
              taWork.doorbellWritePointerOffset(step: 1) == nil)
    let taWorkReport = try taWork.report(gptbat: emptyGPT, ppl: taWork.initialPPL,
                                         sharedData: taWork.initialSharedData, h11Data: taWork.initialH11Data)
    try check(taWorkReport.dagInitFlag == 1 && taWorkReport.taRingReadPointer == 0 &&
              taWorkReport.taChannelReadPointer == 0 && taWorkReport.workStamp64 == "0x0" &&
              taWorkReport.workFWStamp32 == 0 && taWorkReport.eventRingWritePointer == 0 &&
              taWorkReport.secondEventType == nil && taWorkReport.secondEventMask == nil &&
              taWorkReport.render3DRingReadPointer == nil && taWorkReport.render3DStamp64 == nil)

    // H14: SGX Core `.submit3D` profile (54 WO64, 15 WO32, 2 RW32 + ISP_KICK + 3D status + 2 IRQ bit 10 regs; logLimit = 1024).
    try check(VPhoneGFXSGXIO.submit3DWriteOnly64Offsets.count == 54 &&
              VPhoneGFXSGXIO.submit3DWriteOnly32Offsets.count == 15 &&
              VPhoneGFXSGXIO.submit3DReadWrite32Offsets.count == 2 &&
              VPhoneGFXSGXIO.submit3DWriteOnly64Offsets.isDisjoint(with: VPhoneGFXSGXIO.powerUpWriteOnlyOffsets) &&
              VPhoneGFXSGXIO.submit3DWriteOnly64Offsets.isDisjoint(with: VPhoneGFXSGXIO.submitKickWriteOnly64Offsets) &&
              VPhoneGFXSGXIO.submit3DWriteOnly64Offsets.isDisjoint(with: VPhoneGFXSGXIO.submitKickReadOnly64Offsets) &&
              VPhoneGFXSGXIO.submit3DWriteOnly64Offsets.isDisjoint(with: VPhoneGFXSGXIO.submitKickReadWrite64Offsets) &&
              VPhoneGFXSGXIO.submit3DWriteOnly32Offsets.isDisjoint(with: VPhoneGFXSGXIO.submitKickWriteOnly32Offsets) &&
              VPhoneGFXSGXIO.submit3DWriteOnly32Offsets.isDisjoint(with: VPhoneGFXSGXIO.submitKickReadOnly32Offsets) &&
              VPhoneGFXSGXIO.submit3DWriteOnly32Offsets.isDisjoint(with: VPhoneGFXSGXIO.submit3DReadWrite32Offsets))
    // `.submitKick` must strictly reject 3D-only registers and omit 3D fields from KickSummary.
    try check(sgxKick.kickSummary?.render3DKicks == nil && sgxKick.kickSummary?.pending3DCompleteMask == nil)
    try check(sgxKick.access(ipa: sgxKick.base + 0x0_1920, width: 8, write: 1) == nil)
    try check(sgxKick.access(ipa: sgxKick.base + VPhoneGFXSGXIO.ispKickOffset, width: 4, write: 1) == nil)
    try check(sgxKick.access(ipa: sgxKick.base + VPhoneGFXSGXIO.render3DStatusOffset, width: 8, write: nil) == nil)
    try check(sgxKick.access(ipa: sgxKick.base + VPhoneGFXSGXIO.render3DCompleteStatusOffset, width: 8, write: nil) == nil)
    try check(sgxKick.access(ipa: sgxKick.base + VPhoneGFXSGXIO.render3DCompleteAckOffset, width: 8, write: 1) == nil)
    try check(sgxKick.access(ipa: sgxKick.base + 0x1_6830, width: 4, write: nil) == nil)
    try check(sgxKick.access(ipa: sgxKick.base + 0x1_6838, width: 4, write: 0) == nil)
    try check(sgxKick.access(ipa: sgxKick.base + 0x1_5020, width: 8, write: 0) == nil)

    var sgx3D = try VPhoneGFXSGXIO(sgx: sgxPower, profile: .submit3D)
    try check(sgx3D.logLimit == 1024 && !sgx3D.hasPendingGPUIRQ)
    try check(sgx3D.kickSummary == .init(cdmKicks: 0, vdmKicks: 0, render3DKicks: 0,
                                         gpuIRQDeliveries: 0,
                                         pendingGPUIRQStatus: "0x0",
                                         pendingCDMCompleteMask: "0x0",
                                         pendingTACompleteMask: "0x0",
                                         pending3DCompleteMask: "0x0"))
    // Slot selection (+0x100e0) + ISP_KICK (+0x10040) derives 3D slot mask (slot 2 -> 0x4), resets +0x16038 to 0,
    // and raises/ACKs GPU IRQ bit 10 (0x400) + +0x10aa0/+0x10aa8 + sets +0x16038 = 1.
    try check(sgx3D.access(ipa: sgx3D.base + VPhoneGFXSGXIO.render3DSlotSelectOffset, width: 8, write: 2) == 2)
    try check(sgx3D.access(ipa: sgx3D.base + VPhoneGFXSGXIO.ispKickOffset, width: 4, write: nil) == nil)
    try check(sgx3D.access(ipa: sgx3D.base + VPhoneGFXSGXIO.ispKickOffset, width: 8, write: 1) == nil)
    try check(sgx3D.access(ipa: sgx3D.base + VPhoneGFXSGXIO.ispKickOffset, width: 4, write: 1) == 1)
    try check(sgx3D.render3DKickCount == 1 && sgx3D.last3DSlotMask == 0x4 &&
              sgx3D.access(ipa: sgx3D.base + VPhoneGFXSGXIO.render3DStatusOffset, width: 8, write: nil) == 0)
    try check(sgx3D.access(ipa: sgx3D.base + VPhoneGFXSGXIO.render3DStatusOffset, width: 8, write: 1) == nil)
    sgx3D.raise3DCompletionIRQ()
    try check(sgx3D.hasPendingGPUIRQ && sgx3D.render3DIRQDeliveredCount == 1 && sgx3D.gpuIRQDeliveredCount == 1 &&
              sgx3D.access(ipa: sgx3D.base + VPhoneGFXSGXIO.gpuIRQStatusOffset, width: 8, write: nil) == 0x400 &&
              sgx3D.access(ipa: sgx3D.base + VPhoneGFXSGXIO.render3DCompleteStatusOffset, width: 8, write: nil) == 0x4 &&
              sgx3D.access(ipa: sgx3D.base + VPhoneGFXSGXIO.render3DStatusOffset, width: 8, write: nil) == 1)
    try check(sgx3D.access(ipa: sgx3D.base + VPhoneGFXSGXIO.render3DCompleteStatusOffset, width: 8, write: 0) == nil)
    try check(sgx3D.access(ipa: sgx3D.base + VPhoneGFXSGXIO.render3DCompleteAckOffset, width: 8, write: nil) == nil)
    try check(sgx3D.access(ipa: sgx3D.base + VPhoneGFXSGXIO.gpuIRQAckOffset, width: 8, write: 0x400) == 0x400 &&
              sgx3D.access(ipa: sgx3D.base + VPhoneGFXSGXIO.render3DCompleteAckOffset, width: 8, write: 0x4) == 0x4 &&
              !sgx3D.hasPendingGPUIRQ && sgx3D.render3DCompleteMask == 0)
    // Next ISP kick clears +0x16038 back to 0 until the next 3D completion IRQ.
    try check(sgx3D.access(ipa: sgx3D.base + VPhoneGFXSGXIO.ispKickOffset, width: 4, write: 1) == 1 &&
              sgx3D.access(ipa: sgx3D.base + VPhoneGFXSGXIO.render3DStatusOffset, width: 8, write: nil) == 0)
    // 32-bit R/W sync registers (+0x16830, +0x16838) and strict rejection of unhit offsets in `.submit3D`.
    try check(sgx3D.access(ipa: sgx3D.base + 0x1_6830, width: 4, write: 0x12) == 0x12 &&
              sgx3D.access(ipa: sgx3D.base + 0x1_6830, width: 4, write: nil) == 0x12 &&
              sgx3D.access(ipa: sgx3D.base + 0x1_6838, width: 4, write: 0x34) == 0x34 &&
              sgx3D.access(ipa: sgx3D.base + 0x1_6838, width: 4, write: nil) == 0x34)
    for badOff: UInt64 in [0x0_40D0, 0x1_0A50, 0x1_0AB0, 0x1_1900, 0x1_68D8, 0x1_6908, 0x1_7040] {
        try check(sgx3D.access(ipa: sgx3D.base + badOff, width: 4, write: nil) == nil)
        try check(sgx3D.access(ipa: sgx3D.base + badOff, width: 4, write: 0) == nil)
        try check(sgx3D.access(ipa: sgx3D.base + badOff, width: 8, write: nil) == nil)
        try check(sgx3D.access(ipa: sgx3D.base + badOff, width: 8, write: 0) == nil)
    }
    var sgx3DBounded = try VPhoneGFXSGXIO(sgx: sgxPower, profile: .submit3D)
    for _ in 0 ..< 1024 { try check(sgx3DBounded.access(ipa: sgx3DBounded.base + VPhoneGFXSGXIO.render3DStatusOffset, width: 8, write: nil) == 0) }
    try check(sgx3DBounded.access(ipa: sgx3DBounded.base + VPhoneGFXSGXIO.render3DStatusOffset, width: 8, write: nil) == nil &&
              sgx3DBounded.log.count == 1024)

    // H14 3D & TA->3D barrier UAT layouts, snapshot validation, and reports.
    let render3D = try VPhoneGFXUATLayout(physical: basePA, sgx: sgxPower, variant: .submit3D)
    try check(render3D.sgxCorePhysical == sgxPower.base &&
              render3D.h14DataBase == basePA + VPhoneGFXUATLayout.h14DataOffset &&
              render3D.initialH14Data?.count == VPhoneGFXUATLayout.h14DataBytes &&
              render3D.doorbellMessages == [VPhoneGFXUATLayout.taDoorbellMessage] &&
              render3D.doorbellWritePointerOffset(step: 0) == nil &&
              render3D.doorbellH14WritePointerOffset(step: 0) == VPhoneGFXUATLayout.h14Render3DRingWritePtrOffset &&
              render3D.doorbellH14WritePointerOffset(step: 1) == nil)
    try rejects {
        _ = try render3D.report(gptbat: emptyGPT, ppl: render3D.initialPPL,
                                sharedData: render3D.initialSharedData, h11Data: render3D.initialH11Data, h14Data: nil)
    }
    try rejects {
        _ = try render3D.report(gptbat: emptyGPT, ppl: render3D.initialPPL,
                                sharedData: render3D.initialSharedData, h11Data: render3D.initialH11Data,
                                h14Data: Data(count: 16))
    }
    try rejects {
        _ = try taWork.report(gptbat: emptyGPT, ppl: taWork.initialPPL,
                              sharedData: taWork.initialSharedData, h11Data: taWork.initialH11Data,
                              h14Data: Data(count: VPhoneGFXUATLayout.h14DataBytes))
    }
    let render3DReport = try render3D.report(gptbat: emptyGPT, ppl: render3D.initialPPL,
                                             sharedData: render3D.initialSharedData,
                                             h11Data: render3D.initialH11Data,
                                             h14Data: render3D.initialH14Data)
    try check(render3DReport.dagInitFlag == 1 && render3DReport.taRingReadPointer == nil &&
              render3DReport.render3DRingReadPointer == 0 && render3DReport.render3DChannelReadPointer == 0 &&
              render3DReport.render3DStamp64 == "0x0" && render3DReport.render3DFWStamp32 == 0 &&
              render3DReport.eventRingWritePointer == 0 && render3DReport.thirdEventType == nil &&
              render3DReport.fourthEventType == nil)
    let ta3D = try VPhoneGFXUATLayout(physical: basePA, sgx: sgxPower, variant: .submitTA3D)
    try check(ta3D.sgxCorePhysical == sgxPower.base &&
              ta3D.h14DataBase == basePA + VPhoneGFXUATLayout.h14DataOffset &&
              ta3D.doorbellMessages == [VPhoneGFXUATLayout.taDoorbellMessage] &&
              ta3D.doorbellWritePointerOffset(step: 0) == VPhoneGFXUATLayout.h11TARingWritePtrOffset &&
              ta3D.doorbellH14WritePointerOffset(step: 0) == VPhoneGFXUATLayout.h14Render3DRingWritePtrOffset)
    let ta3DReport = try ta3D.report(gptbat: emptyGPT, ppl: ta3D.initialPPL,
                                     sharedData: ta3D.initialSharedData,
                                     h11Data: ta3D.initialH11Data,
                                     h14Data: ta3D.initialH14Data)
    try check(ta3DReport.dagInitFlag == 1 && ta3DReport.taRingReadPointer == 0 &&
              ta3DReport.render3DRingReadPointer == 0 && ta3DReport.workStamp64 == "0x0" &&
              ta3DReport.render3DStamp64 == "0x0" && ta3DReport.eventRingWritePointer == 0)

    // H15: SGX Core `.submitG14` profile (2 new WO64 attachment cache-range registers +0x17040/+0x17048; logLimit = 1024).
    try check(VPhoneGFXSGXIO.submitG14WriteOnly64Offsets.count == 2 &&
              VPhoneGFXSGXIO.submitG14WriteOnly64Offsets == [
                  VPhoneGFXSGXIO.attachmentRange0StartOffset,
                  VPhoneGFXSGXIO.attachmentRange0EndOffset,
              ] &&
              VPhoneGFXSGXIO.submitG14WriteOnly64Offsets.isDisjoint(with: VPhoneGFXSGXIO.powerUpWriteOnlyOffsets) &&
              VPhoneGFXSGXIO.submitG14WriteOnly64Offsets.isDisjoint(with: VPhoneGFXSGXIO.submitKickWriteOnly64Offsets) &&
              VPhoneGFXSGXIO.submitG14WriteOnly64Offsets.isDisjoint(with: VPhoneGFXSGXIO.submit3DWriteOnly64Offsets))
    // `.submit3D` must continue strictly rejecting `+0x17040` and `+0x17048`.
    try check(sgx3D.access(ipa: sgx3D.base + VPhoneGFXSGXIO.attachmentRange0StartOffset, width: 8, write: 0) == nil)
    try check(sgx3D.access(ipa: sgx3D.base + VPhoneGFXSGXIO.attachmentRange0EndOffset, width: 8, write: 0) == nil)

    var sgxG14 = try VPhoneGFXSGXIO(sgx: sgxPower, profile: .submitG14)
    try check(sgxG14.logLimit == 1024 && sgxG14.kickSummary?.render3DKicks == 0)
    let startRangeVal: UInt64 = (VPhoneGFXG14Bridge.outputBufferVA >> 7) | (1 << 47)
    let endRangeVal: UInt64 = ((VPhoneGFXG14Bridge.outputBufferVA >> 7) + UInt64(VPhoneGFXG14Bridge.renderCacheLines)) | (1 << 33) | (2 << 34)
    try check(sgxG14.access(ipa: sgxG14.base + VPhoneGFXSGXIO.attachmentRange0StartOffset, width: 8, write: nil) == nil)
    try check(sgxG14.access(ipa: sgxG14.base + VPhoneGFXSGXIO.attachmentRange0StartOffset, width: 4, write: 0) == nil)
    try check(sgxG14.access(ipa: sgxG14.base + VPhoneGFXSGXIO.attachmentRange0EndOffset, width: 8, write: nil) == nil)
    try check(sgxG14.access(ipa: sgxG14.base + VPhoneGFXSGXIO.attachmentRange0StartOffset, width: 8, write: startRangeVal) == startRangeVal)
    try check(sgxG14.access(ipa: sgxG14.base + VPhoneGFXSGXIO.attachmentRange0EndOffset, width: 8, write: endRangeVal) == endRangeVal)
    try check(sgxG14.registers[VPhoneGFXSGXIO.attachmentRange0StartOffset] == startRangeVal &&
              sgxG14.registers[VPhoneGFXSGXIO.attachmentRange0EndOffset] == endRangeVal)
    try check(sgxG14.access(ipa: sgxG14.base + VPhoneGFXSGXIO.attachmentRange0EndOffset, width: 8, write: 0) == 0 &&
              sgxG14.registers[VPhoneGFXSGXIO.attachmentRange0EndOffset] == 0)
    // Unmodeled neighbor slots (+0x17050, +0x17038) must remain rejected in `.submitG14`.
    for badOff: UInt64 in [0x1_7038, 0x1_7050, 0x1_7058, 0x1_71E0] {
        try check(sgxG14.access(ipa: sgxG14.base + badOff, width: 8, write: nil) == nil)
        try check(sgxG14.access(ipa: sgxG14.base + badOff, width: 8, write: 0) == nil)
    }

    // H15 UAT layouts (`submitG14Compute`, `submitG14Draw`) stage grounded hardware registers without altering H13/H14.
    let g14CL = try VPhoneGFXUATLayout(physical: basePA, sgx: sgxPower, variant: .submitG14Compute)
    try check(g14CL.sgxCorePhysical == sgxPower.base && g14CL.h14DataBase == nil &&
              g14CL.doorbellWritePointerOffset(step: 0) == VPhoneGFXUATLayout.h13ComputeRingWritePtrOffset &&
              g14CL.initialH11Data?.u64(VPhoneGFXUATLayout.h13Regs64Offset + 0x08) == VPhoneGFXG14Bridge.cdmStreamVA &&
              g14CL.initialH11Data?.u64(VPhoneGFXUATLayout.h13Regs64Offset + 0x30) == VPhoneGFXG14Bridge.shaderHeapVA)
    let g14Draw = try VPhoneGFXUATLayout(physical: basePA, sgx: sgxPower,
                                         variant: .submitG14Draw(attachmentCacheLines: VPhoneGFXG14Bridge.renderCacheLines))
    try check(g14Draw.sgxCorePhysical == sgxPower.base && g14Draw.h14DataBase == basePA + VPhoneGFXUATLayout.h14DataOffset &&
              g14Draw.doorbellWritePointerOffset(step: 0) == VPhoneGFXUATLayout.h11TARingWritePtrOffset &&
              g14Draw.doorbellH14WritePointerOffset(step: 0) == VPhoneGFXUATLayout.h14Render3DRingWritePtrOffset &&
              g14Draw.initialH11Data?.u64(VPhoneGFXUATLayout.h13Regs64Offset + 0x70) == VPhoneGFXG14Bridge.vdmStreamVA &&
              g14Draw.initialH11Data?.u64(VPhoneGFXUATLayout.h13Regs64Offset + 0xA8) == VPhoneGFXG14Bridge.shaderHeapVA &&
              g14Draw.initialH14Data?.u64(VPhoneGFXUATLayout.h14Render3DRegs64Offset + 0x38) ==
                  (UInt64(VPhoneGFXG14Bridge.renderWidth) | (UInt64(VPhoneGFXG14Bridge.renderHeight) << 32)) &&
              g14Draw.initialH14Data?.u64(VPhoneGFXUATLayout.h14Render3DRegs64Offset + 0x170) == VPhoneGFXG14Bridge.shaderHeapVA &&
              g14Draw.initialH14Data?.u64(VPhoneGFXUATLayout.h14Render3DMicroseqOffset + 0x0A0) == VPhoneGFXG14Bridge.outputBufferVA &&
              g14Draw.initialH14Data?.u32(VPhoneGFXUATLayout.h14Render3DMicroseqOffset + 0x1A0) == 1 &&
              g14Draw.initialH14Data?[VPhoneGFXUATLayout.h14Render3DMicroseqOffset + 0x1B8 + 0x9C] == 1)

    // H15 VPhoneGFXG14Bridge direct unit tests: CDM decode/execute, VDM+3D decode/rasterize, and strict negative controls.
    let computeBridge = try VPhoneGFXG14Bridge(workload: .compute)
    let cdmRegs: [UInt64: UInt64] = [
        VPhoneGFXSGXIO.cdmControlStreamStartOffset: VPhoneGFXG14Bridge.cdmStreamVA,
        VPhoneGFXSGXIO.uscExecBaseCDMOffset: VPhoneGFXG14Bridge.shaderHeapVA,
    ]
    try check(computeBridge.handleCDMKick(registers: cdmRegs))
    let computeReport = computeBridge.report(registers: cdmRegs)
    try check(computeReport.status == "completed" && computeReport.rejectionStage == nil &&
              computeReport.cdmStreamBase == "0x100004000" && computeReport.cdmStreamLength == 76 &&
              computeReport.cdmShaderBase == "0x100000000" &&
              computeReport.computeLaunches == 2 && computeReport.computeBarriers == 1 &&
              computeReport.computeThreads == 32 && computeReport.computeOutputBytes == 128 &&
              computeReport.computeOutputAddress == "0x100010000" &&
              computeReport.computeOutputSHA256 == "81b9bf440e9ec93a8d07257cd734a6333d778ae109aabff2f62f1a7c59c864ca" &&
              computeReport.computeSampleOutputs == [-1.125, -0.78125, -0.4375, -0.09375, 0, 0.21875, 0.4375, 0.65625] &&
              computeReport.attachmentRangeReleased == nil)
    // Verify UAT output buffer actually holds all 32 expected floats (vphone_sum followed by vphone_limit).
    let expectedSum = try VPhoneAGXComputeProgram(code: VPhoneGFXG14Bridge.computeSumCode)
        .evaluate(VPhoneGFXG14Bridge.computeInputs(), threads: VPhoneGFXG14Bridge.computeThreadsPerLaunch)
    let expectedLimit = try VPhoneAGXComputeProgram(code: VPhoneGFXG14Bridge.computeLimitCode)
        .evaluate(VPhoneGFXG14Bridge.computeInputs(), threads: VPhoneGFXG14Bridge.computeThreadsPerLaunch)
    let expectedComputeData = (expectedSum + expectedLimit).withUnsafeBytes { Data($0) }
    try check(try computeBridge.dma.capture(at: VPhoneGFXG14Bridge.outputBufferVA, count: 128).data == expectedComputeData)

    let badComputeBridge = try VPhoneGFXG14Bridge(workload: .computeBadStream)
    try check(!badComputeBridge.handleCDMKick(registers: cdmRegs))
    let badComputeReport = badComputeBridge.report(registers: cdmRegs)
    try check(badComputeReport.status == "rejected" && badComputeReport.rejectionStage == "cdm" &&
              badComputeReport.computeLaunches == nil && badComputeReport.computeOutputSHA256 == nil)
    try check(try badComputeBridge.dma.capture(at: VPhoneGFXG14Bridge.outputBufferVA, count: 128).data == Data(count: 128))

    let zeroCDMBridge = try VPhoneGFXG14Bridge(workload: .compute)
    try check(!zeroCDMBridge.handleCDMKick(registers: [:]))
    try check(zeroCDMBridge.report(registers: [:]).status == "rejected")
    try rejects { _ = try VPhoneGFXG14Bridge.scanCDMLength(at: 0x1_0000_4002) { _, _ in Data(count: 4) } }
    try rejects { _ = try VPhoneGFXG14Bridge.scanCDMLength(at: 0x1_0000_4000) { _, _ in Data([0, 0, 0, 0x40]) } }

    let taDimWord = UInt64(((VPhoneGFXG14Bridge.renderHeight - 1) << 16) | (VPhoneGFXG14Bridge.renderWidth - 1))
    let r3dDimWord = UInt64(VPhoneGFXG14Bridge.renderWidth) | (UInt64(VPhoneGFXG14Bridge.renderHeight) << 32)
    let drawRegs: [UInt64: UInt64] = [
        VPhoneGFXSGXIO.vdmControlStreamBaseOffset: VPhoneGFXG14Bridge.vdmStreamVA,
        VPhoneGFXSGXIO.uscExecBaseTAOffset: VPhoneGFXG14Bridge.shaderHeapVA,
        VPhoneGFXSGXIO.taDimensionsOffset: taDimWord,
        VPhoneGFXSGXIO.taTilesOffset: UInt64(VPhoneGFXG14Bridge.renderTilesWord),
        VPhoneGFXSGXIO.render3DDimensionsOffset: r3dDimWord,
        VPhoneGFXSGXIO.render3DTilesOffset: UInt64(VPhoneGFXG14Bridge.renderTilesWord),
        VPhoneGFXSGXIO.uscExecBase3DOffset: VPhoneGFXG14Bridge.shaderHeapVA,
        VPhoneGFXSGXIO.attachmentRange0StartOffset: startRangeVal,
        VPhoneGFXSGXIO.attachmentRange0EndOffset: endRangeVal,
    ]
    let drawBridge = try VPhoneGFXG14Bridge(workload: .draw)
    try check(drawBridge.handleVDMKick(registers: drawRegs))
    try check(drawBridge.handle3DKick(registers: drawRegs))
    try check(drawBridge.report(registers: drawRegs).attachmentRangeReleased == false)
    var releasedRegs = drawRegs
    releasedRegs[VPhoneGFXSGXIO.attachmentRange0EndOffset] = 0
    let drawReport = drawBridge.report(registers: releasedRegs)
    try check(drawReport.status == "completed" && drawReport.rejectionStage == nil &&
              drawReport.vdmStreamBase == "0x100008000" && drawReport.vdmStreamLength == 112 &&
              drawReport.taShaderBase == "0x100000000" && drawReport.render3DShaderBase == "0x100000000" &&
              drawReport.render3DWidth == 64 && drawReport.render3DHeight == 64 &&
              drawReport.renderTargetAddress == "0x100010000" && drawReport.renderTargetBytes == 16384 &&
              drawReport.meshCount == 2 && drawReport.triangleCount == 3 && drawReport.nonzeroPixels == 4096 &&
              drawReport.cornerPixelBGRA == "0xffff8020" && drawReport.centerPixelBGRA == "0xff3e7c46" &&
              drawReport.renderOutputSHA256 == "7affec9e19255c77a5c8c2b53c7fd42cbff996f417072256f7cea81cff4bb963" &&
              drawReport.attachmentRangeReleased == true)

    let badVDMBridge = try VPhoneGFXG14Bridge(workload: .drawBadVDM)
    try check(!badVDMBridge.handleVDMKick(registers: drawRegs))
    try check(!badVDMBridge.handle3DKick(registers: drawRegs))
    try check(badVDMBridge.report(registers: drawRegs).rejectionStage == "vdm")

    let badTargetBridge = try VPhoneGFXG14Bridge(workload: .drawBadTarget)
    var smallTargetRegs = drawRegs
    smallTargetRegs[VPhoneGFXSGXIO.attachmentRange0EndOffset] =
        ((VPhoneGFXG14Bridge.outputBufferVA >> 7) + UInt64(VPhoneGFXG14Bridge.badRenderCacheLines)) | (1 << 33) | (2 << 34)
    try check(badTargetBridge.handleVDMKick(registers: smallTargetRegs))
    try check(!badTargetBridge.handle3DKick(registers: smallTargetRegs))
    let badTargetReport = badTargetBridge.report(registers: smallTargetRegs)
    try check(badTargetReport.status == "rejected" && badTargetReport.rejectionStage == "3d" &&
              badTargetReport.renderTargetBytes == 2048 && badTargetReport.attachmentRangeReleased == false)
    try check(try badTargetBridge.dma.capture(at: VPhoneGFXG14Bridge.outputBufferVA, count: 16384).data == Data(count: 16384))

    // Unstaged 3D kick and mismatched TA/3D dimension registers must be rejected cleanly.
    let unstagedBridge = try VPhoneGFXG14Bridge(workload: .draw)
    try check(!unstagedBridge.handle3DKick(registers: drawRegs))
    let mismatchBridge = try VPhoneGFXG14Bridge(workload: .draw)
    try check(mismatchBridge.handleVDMKick(registers: drawRegs))
    var mismatchRegs = drawRegs
    mismatchRegs[VPhoneGFXSGXIO.render3DDimensionsOffset] = UInt64(32) | (UInt64(64) << 32)
    try check(!mismatchBridge.handle3DKick(registers: mismatchRegs))

    // H16 UAT layout (`submitG14Chain`): 3-pipe Compute(slot 0) -> TA(slot 1) -> 3D(slot 2) with opt-in h16Data (L3[23]).
    let g14Chain = try VPhoneGFXUATLayout(physical: basePA, sgx: sgxPower, variant: .submitG14Chain)
    try check(g14Chain.sgxCorePhysical == sgxPower.base &&
              g14Chain.h11DataBase == basePA + VPhoneGFXUATLayout.h11DataOffset &&
              g14Chain.h14DataBase == basePA + VPhoneGFXUATLayout.h14DataOffset &&
              g14Chain.h16DataBase == basePA + VPhoneGFXUATLayout.h16DataOffset &&
              g14Chain.doorbellWritePointerOffsets(step: 0) == [
                  VPhoneGFXUATLayout.h13ComputeRingWritePtrOffset,
                  VPhoneGFXUATLayout.h11TARingWritePtrOffset,
              ] &&
              g14Chain.doorbellH14WritePointerOffset(step: 0) == VPhoneGFXUATLayout.h14Render3DRingWritePtrOffset &&
              g14Chain.initialH11Data?[VPhoneGFXUATLayout.h13ComputeRingEntriesOffset + 0x16] == 0 &&
              g14Chain.initialH11Data?[VPhoneGFXUATLayout.h11TARingEntriesOffset + 0x16] == 1 &&
              g14Chain.initialH11Data?.u16(VPhoneGFXUATLayout.h11TARingEntriesOffset + 0x14) == 2 &&
              g14Chain.initialH14Data?[VPhoneGFXUATLayout.h14Render3DRingEntriesOffset + 0x16] == 2 &&
              g14Chain.initialH14Data?.u16(VPhoneGFXUATLayout.h14Render3DRingEntriesOffset + 0x14) == 2 &&
              g14Chain.initialH16Data?.u64(VPhoneGFXUATLayout.h16ComputeRegs64Offset + 0x08) == VPhoneGFXG14Bridge.cdmStreamVA &&
              g14Chain.initialH16Data?.u64(VPhoneGFXUATLayout.h16ComputeRegs64Offset + 0x30) == VPhoneGFXG14Bridge.shaderHeapVA &&
              g14Chain.initialH16Data?.u32(VPhoneGFXUATLayout.h16TABarrierMicroOpOffset + 0x00) == 4 &&
              g14Chain.initialH16Data?.u32(VPhoneGFXUATLayout.h16TABarrierMicroOpOffset + 0x14) == UInt32(VPhoneGFXUATLayout.computeStampValue) &&
              g14Chain.initialH16Data?.u32(VPhoneGFXUATLayout.h16TABarrierMicroOpOffset + 0x20) == 0 &&
              g14Chain.initialH16Data?.u32(VPhoneGFXUATLayout.h16TABarrierMicroOpOffset + 0x24) == UInt32(VPhoneGFXUATLayout.taWorkStampValue) &&
              g14Chain.initialH14Data?.u32(VPhoneGFXUATLayout.h14BarrierMicroOpOffset + 0x20) == 1 &&
              g14Chain.initialH14Data?.u32(VPhoneGFXUATLayout.h14BarrierMicroOpOffset + 0x14) == UInt32(VPhoneGFXUATLayout.taWorkStampValue))
    try rejects {
        _ = try g14Chain.report(gptbat: Data(count: VPhoneGFXUATLayout.gptbatSize),
                                ppl: g14Chain.initialPPL,
                                sharedData: g14Chain.initialSharedData,
                                h11Data: g14Chain.initialH11Data,
                                h14Data: g14Chain.initialH14Data,
                                h16Data: nil)
    }

    // H16 VPhoneGFXG14Bridge direct 3-pipe chain + DCP scanout compositing unit tests.
    let chainBridge = try VPhoneGFXG14Bridge(workload: .chain)
    // Vertex buffer (0x1_0001_4000) and output target (0x1_0001_0000) MUST start all zero before Compute executes.
    try check(try chainBridge.dma.capture(at: VPhoneGFXG14Bridge.vertexBufferVA, count: 112).data == Data(count: 112))
    try check(try chainBridge.dma.capture(at: VPhoneGFXG14Bridge.outputBufferVA, count: 16384).data == Data(count: 16384))
    var chainRegs = drawRegs
    chainRegs[VPhoneGFXSGXIO.cdmControlStreamStartOffset] = VPhoneGFXG14Bridge.cdmStreamVA
    chainRegs[VPhoneGFXSGXIO.uscExecBaseCDMOffset] = VPhoneGFXG14Bridge.shaderHeapVA
    try check(chainBridge.handleCDMKick(registers: chainRegs))
    let afterCL = chainBridge.report(registers: chainRegs)
    try check(afterCL.status == "compute-completed" && afterCL.computeLaunches == 1 && afterCL.computeThreads == 7 &&
              afterCL.computeOutputAddress == "0x100014000" && afterCL.computeOutputBytes == 112 &&
              afterCL.computeOutputSHA256 == "0ce0d2b41128beb62e4609766a2697fa892c363b46a7282a31549b7e5408b142" &&
              afterCL.computeSampleOutputs == [-1, 1, 0, 1])
    try check(chainBridge.handleVDMKick(registers: chainRegs))
    try check(chainBridge.handle3DKick(registers: chainRegs))
    chainRegs[VPhoneGFXSGXIO.attachmentRange0EndOffset] = 0
    let chainReport = chainBridge.report(registers: chainRegs)
    try check(chainReport.status == "completed" && chainReport.rejectionStage == nil &&
              chainReport.renderOutputSHA256 == "7affec9e19255c77a5c8c2b53c7fd42cbff996f417072256f7cea81cff4bb963" &&
              chainReport.cornerPixelBGRA == "0xffff8020" && chainReport.centerPixelBGRA == "0xff3e7c46" &&
              chainReport.attachmentRangeReleased == true)
    let agxFrame = try chainBridge.renderedPixels()
    try check(agxFrame.count == 16384 &&
              VPhoneGFXG14Bridge.sha256Hex(agxFrame) == "7affec9e19255c77a5c8c2b53c7fd42cbff996f417072256f7cea81cff4bb963")
    let bootTarget = VPhoneFrameSurface(address: 0x9_0001_0000, width: 1080, height: 2340, stride: 4352, format: .bgra8)
    let (composited, rect) = try VPhoneGFXG14Bridge.compositeForBootDisplay(agxPixels: agxFrame, target: bootTarget)
    try check(rect == [28, 658, 1024, 1024] && composited.count == 10_183_680 &&
              composited.u32(0) == 0xFF00_0000 &&
              composited.u32(658 * 4352 + 28 * 4) == 0xFFFF_8020 &&
              composited.u32((658 + 32 * 16 + 8) * 4352 + (28 + 32 * 16 + 8) * 4) == 0xFF3E_7C46 &&
              VPhoneGFXG14Bridge.sha256Hex(composited) == "d59b5aac182bd116dd9a86a9f9525b0fec531a559dfd572153c0a2a051c9e6e9")

    let blockedChainBridge = try VPhoneGFXG14Bridge(workload: .chainBlocked)
    try check(!blockedChainBridge.handleCDMKick(registers: chainRegs))
    try check(blockedChainBridge.report(registers: chainRegs).rejectionStage == "cdm")
    try check(try blockedChainBridge.dma.capture(at: VPhoneGFXG14Bridge.vertexBufferVA, count: 112).data == Data(count: 112))
    try rejects { _ = try blockedChainBridge.renderedPixels() }

    // H17: Fender opt-in `allowPowerDown` (GCPMS +0x00/+0x10/+0x80 & DFenderMGPU +0x1000) isolated from H1-H16.
    var fenderNoPD = try VPhoneGFXFenderIO(sgx: sgxPower, profile: .fenderPower, allowPowerUp: true)
    try check(fenderNoPD.logLimit == 64 && !fenderNoPD.allowPowerDown)
    for pdOff: UInt64 in [
        VPhoneGFXFenderIO.gcpmsDashboardOffset,
        VPhoneGFXFenderIO.gcpmsDisableControlOffset,
        VPhoneGFXFenderIO.gcpmsDisableStatusOffset,
        VPhoneGFXFenderIO.dfenderMGPUPStateOffset,
    ] {
        try check(fenderNoPD.access(ipa: fenderNoPD.base + pdOff, write: nil) == nil)
        try check(fenderNoPD.access(ipa: fenderNoPD.base + pdOff, write: 0) == nil)
    }
    var fenderPD = try VPhoneGFXFenderIO(sgx: sgxPower, profile: .fenderPower, allowPowerUp: true, allowPowerDown: true)
    try check(fenderPD.logLimit == 256 && fenderPD.allowPowerDown)
    try check(fenderPD.access(ipa: fenderPD.base + VPhoneGFXFenderIO.gcpmsDashboardOffset, write: 3) == 3)
    try check(fenderPD.access(ipa: fenderPD.base + VPhoneGFXFenderIO.gcpmsDashboardOffset, write: nil) == 0)
    try check(fenderPD.access(ipa: fenderPD.base + VPhoneGFXFenderIO.gcpmsDisableControlOffset, write: nil) == nil)
    try check(fenderPD.access(ipa: fenderPD.base + VPhoneGFXFenderIO.gcpmsDisableControlOffset, write: 0xA5) == 0xA5)
    try check(fenderPD.access(ipa: fenderPD.base + VPhoneGFXFenderIO.gcpmsDisableStatusOffset, write: 0) == nil)
    try check(fenderPD.access(ipa: fenderPD.base + VPhoneGFXFenderIO.gcpmsDisableStatusOffset, write: nil) == 0xA5)
    try check(fenderPD.access(ipa: fenderPD.base + VPhoneGFXFenderIO.dfenderMGPUPStateOffset, write: 0x17) == 0x17)
    try check(fenderPD.access(ipa: fenderPD.base + VPhoneGFXFenderIO.dfenderMGPUPStateOffset, write: nil) == 0x07)
    try check(fenderPD.access(ipa: fenderPD.base + VPhoneGFXFenderIO.gcpmsOffset + 0x20, write: nil) == nil)

    // H17: SGX Core `.submitG14Fault` isolation, 251-offset exact boundary, multi-slot concurrency, and GPU Page-Fault IRQ bit 35.
    // `.submitG14` must strictly reject `.submitG14Fault`-only accesses (including 32-bit reads on slot-select/CDM context).
    for ro64: UInt64 in [
        VPhoneGFXSGXIO.gpuCycleCounterOffset,
        VPhoneGFXSGXIO.gpuActiveCounterOffset,
        VPhoneGFXSGXIO.powerDownFenceOffset,
        VPhoneGFXSGXIO.mmuFaultInfoOffset,
    ] {
        try check(sgxG14.access(ipa: sgxG14.base + ro64, width: 8, write: nil) == nil)
        try check(sgxG14.access(ipa: sgxG14.base + ro64, width: 8, write: 0) == nil)
    }
    for ro32: UInt64 in [
        VPhoneGFXSGXIO.render3DSlotSelectOffset,
        VPhoneGFXSGXIO.taSlotSelectOffset,
        VPhoneGFXSGXIO.cdmSlotSelectOffset,
        VPhoneGFXSGXIO.cdmContextOffset,
    ] {
        try check(sgxG14.access(ipa: sgxG14.base + ro32, width: 4, write: nil) == nil)
    }
    var sgxFault = try VPhoneGFXSGXIO(sgx: sgxPower, profile: .submitG14Fault)
    try check(sgxFault.logLimit == 2048)
    // Unhit offset `+0x11108` must remain rejected (100% empirical hit coverage).
    try check(sgxFault.access(ipa: sgxFault.base + 0x1_1108, width: 8, write: nil) == nil)
    try check(sgxFault.access(ipa: sgxFault.base + 0x1_1108, width: 8, write: 0) == nil)
    // Multi-slot CDM + multi-pipe concurrent kick queueing & high-water tracking.
    try check(sgxFault.access(ipa: sgxFault.base + VPhoneGFXSGXIO.cdmSlotSelectOffset, width: 8, write: 0) == 0)
    try check(sgxFault.access(ipa: sgxFault.base + VPhoneGFXSGXIO.cdmContextOffset, width: 4, write: 0x200) == 0x200)
    try check(sgxFault.access(ipa: sgxFault.base + VPhoneGFXSGXIO.cdmKickOffset, width: 4, write: 1) == 1)
    try check(sgxFault.access(ipa: sgxFault.base + VPhoneGFXSGXIO.cdmSlotSelectOffset, width: 8, write: 1) == 1)
    try check(sgxFault.access(ipa: sgxFault.base + VPhoneGFXSGXIO.cdmKickOffset, width: 4, write: 1) == 1)
    try check(sgxFault.access(ipa: sgxFault.base + VPhoneGFXSGXIO.taSlotSelectOffset, width: 8, write: 0) == 0)
    try check(sgxFault.access(ipa: sgxFault.base + VPhoneGFXSGXIO.vdmKickOffset, width: 4, write: 1) == 1)
    try check(sgxFault.maxConcurrentCDMSlots == 2 && sgxFault.maxConcurrentPipes == 2 &&
              sgxFault.observedCDMSlots == [0, 1] && sgxFault.pendingCDMKicks.count == 2 &&
              sgxFault.pendingVDMKicks.count == 1)
    let drainedCDM = sgxFault.takePendingCDMKicks()
    let drainedVDM = sgxFault.takePendingVDMKicks()
    try check(drainedCDM.map(\.slot) == [0, 1] && drainedVDM.map(\.slot) == [0] && !sgxFault.hasPendingKick)
    // Fault IRQ bit 35, 32-bit slot/context reads, and power-down counter/fence R64 reads.
    sgxFault.raiseGPUFaultIRQ(mmuFaultInfo: VPhoneGFXSGXIO.mmuFaultInfoCDMRequestor)
    try check(sgxFault.hasPendingGPUIRQ &&
              sgxFault.access(ipa: sgxFault.base + VPhoneGFXSGXIO.gpuIRQStatusOffset, width: 8, write: nil) == VPhoneGFXSGXIO.gpuIRQBitFault &&
              sgxFault.access(ipa: sgxFault.base + VPhoneGFXSGXIO.gpuIRQAckOffset, width: 8, write: VPhoneGFXSGXIO.gpuIRQBitFault) == VPhoneGFXSGXIO.gpuIRQBitFault &&
              !sgxFault.hasPendingGPUIRQ)
    try check(sgxFault.access(ipa: sgxFault.base + VPhoneGFXSGXIO.mmuFaultInfoOffset, width: 8, write: nil) == VPhoneGFXSGXIO.mmuFaultInfoCDMRequestor &&
              sgxFault.access(ipa: sgxFault.base + VPhoneGFXSGXIO.mmuFaultInfoOffset, width: 8, write: 0) == nil &&
              sgxFault.access(ipa: sgxFault.base + VPhoneGFXSGXIO.gpuCycleCounterOffset, width: 8, write: nil) == 0 &&
              sgxFault.access(ipa: sgxFault.base + VPhoneGFXSGXIO.gpuActiveCounterOffset, width: 8, write: nil) == 0 &&
              sgxFault.access(ipa: sgxFault.base + VPhoneGFXSGXIO.powerDownFenceOffset, width: 8, write: nil) == 0 &&
              sgxFault.access(ipa: sgxFault.base + VPhoneGFXSGXIO.cdmSlotSelectOffset, width: 4, write: nil) == 1 &&
              sgxFault.access(ipa: sgxFault.base + VPhoneGFXSGXIO.cdmSlotSelectOffset, width: 4, write: 0) == nil &&
              sgxFault.access(ipa: sgxFault.base + VPhoneGFXSGXIO.taSlotSelectOffset, width: 4, write: nil) == 0 &&
              sgxFault.access(ipa: sgxFault.base + VPhoneGFXSGXIO.render3DSlotSelectOffset, width: 4, write: nil) == 0 &&
              sgxFault.access(ipa: sgxFault.base + VPhoneGFXSGXIO.cdmContextOffset, width: 4, write: nil) == 0x200)

    // H17 UAT layouts: concurrentPipes, multiSlot, multiFrame, fault(recover: false/true).
    let g14Concurrent = try VPhoneGFXUATLayout(physical: basePA, sgx: sgxPower, variant: .submitG14ConcurrentPipes)
    try check(g14Concurrent.h16DataBase == basePA + VPhoneGFXUATLayout.h16DataOffset &&
              g14Concurrent.h17DataBase == nil &&
              g14Concurrent.initialH11Data?.u16(VPhoneGFXUATLayout.h11TARingEntriesOffset + 0x14) == 1 &&
              g14Concurrent.doorbellMessages.count == 1)
    let g14MultiSlot = try VPhoneGFXUATLayout(physical: basePA, sgx: sgxPower, variant: .submitG14MultiSlot)
    try check(g14MultiSlot.h17DataBase == basePA + VPhoneGFXUATLayout.h17DataOffset &&
              g14MultiSlot.doorbellWritePointerValue(step: 0) == 2 &&
              g14MultiSlot.initialH17Data?.u64(VPhoneGFXUATLayout.h17Compute2Regs64Offset + 0x08) == VPhoneGFXG14Bridge.cdmStream2VA)
    let g14MultiFrame = try VPhoneGFXUATLayout(physical: basePA, sgx: sgxPower, variant: .submitG14MultiFrame)
    try check(g14MultiFrame.h17DataBase == basePA + VPhoneGFXUATLayout.h17DataOffset &&
              g14MultiFrame.doorbellMessages.count == 2 &&
              g14MultiFrame.doorbellWritePointerValue(step: 0) == 1 &&
              g14MultiFrame.doorbellWritePointerValue(step: 1) == 2 &&
              g14MultiFrame.initialH16Data?.u32(VPhoneGFXUATLayout.h16ComputeMicroseqOffset + 0x1F4) == 2 &&
              g14MultiFrame.initialH11Data?.u32(VPhoneGFXUATLayout.h13MicroseqOffset + 0x23C) == 2 &&
              g14MultiFrame.initialH14Data?.u32(VPhoneGFXUATLayout.h14Render3DMicroseqOffset + 0x274) == 2)
    let g14FaultTrap = try VPhoneGFXUATLayout(physical: basePA, sgx: sgxPower, variant: .submitG14Fault(recover: false))
    let g14FaultRecover = try VPhoneGFXUATLayout(physical: basePA, sgx: sgxPower, variant: .submitG14Fault(recover: true))
    let ptdMappingEntry = 2 * VPhoneGFXUATLayout.pageSize + VPhoneGFXUATLayout.ioMappingsOffset +
        VPhoneGFXUATLayout.ptdRegionIndex * VPhoneGFXUATLayout.ioMappingStride
    try check(g14FaultTrap.doorbellMessages.count == 1 && g14FaultTrap.hostHaltStateVA == nil &&
              g14FaultTrap.initialSharedData.u64(ptdMappingEntry + 0x08) == 0 &&
              g14FaultRecover.doorbellMessages.count == 2 && g14FaultRecover.hostHaltStateVA != nil &&
              g14FaultRecover.initialSharedData.u64(ptdMappingEntry + 0x08) != 0 &&
              g14FaultRecover.initialH16Data?.u32(VPhoneGFXUATLayout.h16ComputeMicroseqOffset + 0x1F4) == 2 &&
              g14FaultRecover.initialH17Data?[VPhoneGFXUATLayout.h17Compute2MicroseqOffset + 0x168] == 1)
    try rejects {
        _ = try g14FaultRecover.report(gptbat: Data(count: VPhoneGFXUATLayout.gptbatSize),
                                       ppl: g14FaultRecover.initialPPL,
                                       sharedData: g14FaultRecover.initialSharedData,
                                       h11Data: g14FaultRecover.initialH11Data,
                                       h14Data: g14FaultRecover.initialH14Data,
                                       h16Data: g14FaultRecover.initialH16Data,
                                       h17Data: nil)
    }

    // H17 VPhoneGFXG14Bridge unit tests: multiSlot, multiFrame (2 distinct frames), and faultRecover.
    let msBridge = try VPhoneGFXG14Bridge(workload: .multiSlot)
    let msRegs0 = cdmRegs
    var msRegs1 = cdmRegs
    msRegs1[VPhoneGFXSGXIO.cdmControlStreamStartOffset] = VPhoneGFXG14Bridge.cdmStream2VA
    try check(msBridge.executeCDMKick(registers: msRegs0) == .completed &&
              msBridge.executeCDMKick(registers: msRegs1) == .completed)
    let msReport = msBridge.report(registers: msRegs1)
    try check(msReport.status == "completed" && msReport.computeDispatches == 2 &&
              msReport.computeDispatchSHA256s == [
                  "3e1750884d3e5e07c4004adae0ab6797eb009184027b16c650efa6226cc7f648",
                  "be35a357bba2575f3559d3ed33a50c3b62a48ffefa4d44f7d9ba14c87200bd33",
              ])
    let mfBridge = try VPhoneGFXG14Bridge(workload: .multiFrame)
    var mfRegs1 = chainRegs
    mfRegs1[VPhoneGFXSGXIO.attachmentRange0EndOffset] = endRangeVal
    try check(mfBridge.handleCDMKick(registers: mfRegs1) &&
              mfBridge.handleVDMKick(registers: mfRegs1) &&
              mfBridge.handle3DKick(registers: mfRegs1))
    var mfRegs2 = mfRegs1
    mfRegs2[VPhoneGFXSGXIO.cdmControlStreamStartOffset] = VPhoneGFXG14Bridge.cdmStream2VA
    try check(mfBridge.handleCDMKick(registers: mfRegs2) &&
              mfBridge.handleVDMKick(registers: mfRegs2) &&
              mfBridge.handle3DKick(registers: mfRegs2))
    mfRegs2[VPhoneGFXSGXIO.attachmentRange0EndOffset] = 0
    let mfReport = mfBridge.report(registers: mfRegs2)
    try check(mfReport.status == "completed" && mfReport.computeDispatches == 2 && mfReport.renderFrames == 2 &&
              mfReport.computeDispatchSHA256s == [
                  "0ce0d2b41128beb62e4609766a2697fa892c363b46a7282a31549b7e5408b142",
                  "69bafd32621c3d40ec1eedefa8a0d77446c292ab0f57c62fa95210521f155302",
              ] &&
              mfReport.renderFrameSHA256s == [
                  "7affec9e19255c77a5c8c2b53c7fd42cbff996f417072256f7cea81cff4bb963",
                  "a08aa8ddbd9d6d9769fff56eab4a960cf25e7b0f300225844764d4f535408973",
              ] &&
              mfReport.centerPixelBGRA == "0xff3b8340" && mfReport.attachmentRangeReleased == true)
    let faultBridge = try VPhoneGFXG14Bridge(workload: .faultRecover)
    try check(faultBridge.executeCDMKick(registers: msRegs0) ==
              .pageFault(mmuFaultInfo: VPhoneGFXSGXIO.mmuFaultInfoCDMRequestor, faultVA: VPhoneGFXG14Bridge.unmappedFaultVA))
    try check(faultBridge.executeCDMKick(registers: msRegs1) == .completed)
    let faultReport = faultBridge.report(registers: msRegs1)
    try check(faultReport.status == "completed" && faultReport.faultedVA == "0x1000f0000" &&
              faultReport.faultInterruptCount == 1 &&
              faultReport.computeOutputSHA256 == "81b9bf440e9ec93a8d07257cd734a6333d778ae109aabff2f62f1a7c59c864ca")

    // H18: Double-buffered AGX multi-frame UAT layout & bridge isolation (0x1_0001_0000 + 0x1_0002_0000).
    let g14MultiFrameDB = try VPhoneGFXUATLayout(physical: basePA, sgx: sgxPower, variant: .submitG14MultiFrameDoubleBuffered)
    try check(g14MultiFrameDB.h17DataBase == basePA + VPhoneGFXUATLayout.h17DataOffset &&
              g14MultiFrameDB.doorbellMessages.count == 2 &&
              g14MultiFrameDB.doorbellWritePointerValue(step: 0) == 1 &&
              g14MultiFrameDB.doorbellWritePointerValue(step: 1) == 2 &&
              g14MultiFrameDB.initialH14Data?.u64(VPhoneGFXUATLayout.h14Render3DMicroseqOffset + 0x0A0) == VPhoneGFXG14Bridge.outputBufferVA &&
              g14MultiFrameDB.initialH17Data?.u64(VPhoneGFXUATLayout.h17F23DMicroseqOffset + 0x0A0) == VPhoneGFXG14Bridge.outputBuffer2VA &&
              g14MultiFrame.initialH17Data?.u64(VPhoneGFXUATLayout.h17F23DMicroseqOffset + 0x0A0) == VPhoneGFXG14Bridge.outputBufferVA)
    // Secondary render target (0x1_0002_0000) must stay unmapped on non-double-buffered H17 multiFrame.
    try rejects { _ = try mfBridge.dma.capture(at: VPhoneGFXG14Bridge.outputBuffer2VA, count: 64) }
    try check(mfReport.renderTargetAddresses == nil && mfReport.dcpMultiFrameScanout == nil)

    let dbBridge = try VPhoneGFXG14Bridge(workload: .multiFrameDCP)
    try check(try dbBridge.dma.capture(at: VPhoneGFXG14Bridge.outputBufferVA, count: 16384).data == Data(count: 16384))
    try check(try dbBridge.dma.capture(at: VPhoneGFXG14Bridge.outputBuffer2VA, count: 16384).data == Data(count: 16384))
    try check(dbBridge.handleCDMKick(registers: mfRegs1) &&
              dbBridge.handleVDMKick(registers: mfRegs1) &&
              dbBridge.handle3DKick(registers: mfRegs1))
    try check(dbBridge.renderedFrameCount == 1 &&
              (try dbBridge.renderedFrame(at: 0).address) == VPhoneGFXG14Bridge.outputBufferVA &&
              (try dbBridge.dma.capture(at: VPhoneGFXG14Bridge.outputBuffer2VA, count: 16384).data) == Data(count: 16384))
    var dbRegs2 = mfRegs2
    dbRegs2[VPhoneGFXSGXIO.attachmentRange0StartOffset] = (VPhoneGFXG14Bridge.outputBuffer2VA >> 7) | (1 << 47)
    dbRegs2[VPhoneGFXSGXIO.attachmentRange0EndOffset] =
        ((VPhoneGFXG14Bridge.outputBuffer2VA >> 7) + UInt64(VPhoneGFXG14Bridge.renderCacheLines)) | (1 << 33) | (2 << 34)
    try check(dbBridge.handleCDMKick(registers: dbRegs2) &&
              dbBridge.handleVDMKick(registers: dbRegs2) &&
              dbBridge.handle3DKick(registers: dbRegs2))
    dbRegs2[VPhoneGFXSGXIO.attachmentRange0EndOffset] = 0
    // Both UAT render targets must remain simultaneously intact without overwrite.
    let dbFrame0 = try dbBridge.renderedFrame(at: 0)
    let dbFrame1 = try dbBridge.renderedFrame(at: 1)
    try check(dbBridge.renderedFrameCount == 2 &&
              dbFrame0.address == VPhoneGFXG14Bridge.outputBufferVA &&
              dbFrame1.address == VPhoneGFXG14Bridge.outputBuffer2VA &&
              dbFrame0.sha256 == "7affec9e19255c77a5c8c2b53c7fd42cbff996f417072256f7cea81cff4bb963" &&
              dbFrame1.sha256 == "a08aa8ddbd9d6d9769fff56eab4a960cf25e7b0f300225844764d4f535408973" &&
              dbFrame0.centerPixelBGRA == 0xFF3E_7C46 && dbFrame1.centerPixelBGRA == 0xFF3B_8340)
    let (composited2, rect2) = try VPhoneGFXG14Bridge.compositeForBootDisplay(
        agxPixels: dbFrame1.pixels, target: bootTarget, sourceAddress: dbFrame1.address)
    try check(rect2 == [28, 658, 1024, 1024] && composited2.count == 10_183_680 &&
              composited2.u32(658 * 4352 + 28 * 4) == 0xFFFF_8020 &&
              composited2.u32((658 + 32 * 16 + 8) * 4352 + (28 + 32 * 16 + 8) * 4) == 0xFF3B_8340 &&
              VPhoneGFXG14Bridge.sha256Hex(composited2) == "4cee67e9d9f3cc04e26b5490324ab360a7e9312a17aeea65339aee9cd37c8d20")
    let dbReport = dbBridge.report(registers: dbRegs2)
    try check(dbReport.status == "completed" && dbReport.computeDispatches == 2 && dbReport.renderFrames == 2 &&
              dbReport.renderTargetAddresses == ["0x100010000", "0x100020000"] &&
              dbReport.renderFrameSHA256s == [dbFrame0.sha256, dbFrame1.sha256] &&
              dbReport.attachmentRangeReleased == true)
    let dummyScanout = VPhoneGFXG14Bridge.DCPMultiFrameScanout(
        deliveryMode: "display-irq", dcpStop: "wait", dcpChangedTextPages: 0,
        afkPhase: "endReply", afkSequence: 11, txCursor: 1792, rxCursor: 1216,
        displayIRQDelivered: true, displayIRQInput: "bit10",
        swapEndWord4: 0, swapEndWord36: 0, programmedPlanes: 2,
        displayWidth: 1080, displayHeight: 2340, displayStride: 4352,
        layerRect: rect2, totalCheckedBytes: 20_367_360, distinctScanoutFrames: true, swaps: [])
    let attachedReport = dbReport.with(dcpMultiFrameScanout: dummyScanout)
    try check(attachedReport.dcpMultiFrameScanout == dummyScanout &&
              attachedReport.renderTargetAddresses == ["0x100010000", "0x100020000"] &&
              attachedReport.renderFrameSHA256s == [dbFrame0.sha256, dbFrame1.sha256] &&
              attachedReport.computeDispatches == 2)

    // H19: `.submitG14Preempt` and `.submitG14NonMMUFault` SGX register isolation & mechanics.
    for preemptReg: UInt64 in [VPhoneGFXSGXIO.cdmPreemptOffset, VPhoneGFXSGXIO.cdmResumeKickOffset] {
        try check(sgxG14.access(ipa: sgxG14.base + preemptReg, width: 4, write: 1) == nil)
        try check(sgxG14.access(ipa: sgxG14.base + preemptReg, width: 4, write: nil) == nil)
        try check(sgxFault.access(ipa: sgxFault.base + preemptReg, width: 4, write: 1) == nil)
    }
    for nonMMUReg: UInt64 in [
        VPhoneGFXSGXIO.nonMMUFaultControlTAOffset,
        VPhoneGFXSGXIO.nonMMUFaultInfoOffset,
        VPhoneGFXSGXIO.nonMMUFaultControl3DOffset,
        VPhoneGFXSGXIO.nonMMUFaultControlCDMOffset,
    ] {
        try check(sgxG14.access(ipa: sgxG14.base + nonMMUReg, width: 8, write: nil) == nil)
        try check(sgxG14.access(ipa: sgxG14.base + nonMMUReg, width: 8, write: 0) == nil)
        try check(sgxFault.access(ipa: sgxFault.base + nonMMUReg, width: 8, write: nil) == nil)
        try check(sgxFault.access(ipa: sgxFault.base + nonMMUReg, width: 8, write: 0) == nil)
    }

    var sgxPreempt = try VPhoneGFXSGXIO(sgx: sgxPower, profile: .submitG14Preempt)
    try check(sgxPreempt.logLimit == 1024)
    // Non-MMU fault registers remain rejected on `.submitG14Preempt`.
    try check(sgxPreempt.access(ipa: sgxPreempt.base + VPhoneGFXSGXIO.nonMMUFaultInfoOffset, width: 8, write: nil) == nil)
    try check(sgxPreempt.access(ipa: sgxPreempt.base + VPhoneGFXSGXIO.cdmPreemptOffset, width: 4, write: nil) == nil)
    try check(sgxPreempt.access(ipa: sgxPreempt.base + VPhoneGFXSGXIO.cdmResumeKickOffset, width: 4, write: nil) == nil)
    // Initial CDM slot 0 kick -> preempt via +0x10088 -> preempt completion IRQ sets bit 1 on +0x1a450 -> resume kick via +0x10188 clears bit 1.
    try check(sgxPreempt.access(ipa: sgxPreempt.base + VPhoneGFXSGXIO.cdmSlotSelectOffset, width: 8, write: 0) == 0)
    try check(sgxPreempt.access(ipa: sgxPreempt.base + VPhoneGFXSGXIO.cdmKickOffset, width: 4, write: 1) == 1)
    try check(sgxPreempt.hasPendingKick && sgxPreempt.cdmKickCount == 1 && !sgxPreempt.hasPendingPreempt)
    try check(sgxPreempt.access(ipa: sgxPreempt.base + VPhoneGFXSGXIO.cdmPreemptOffset, width: 4, write: 1) == 1)
    try check(sgxPreempt.cdmPreemptCount == 1 && sgxPreempt.hasPendingPreempt && !sgxPreempt.hasPendingKick)
    try check(sgxPreempt.takePendingCDMPreemptSlots() == [0] && !sgxPreempt.hasPendingPreempt)
    sgxPreempt.raiseCDMPreemptCompletionIRQ(slotMask: 1)
    try check(sgxPreempt.hasPendingGPUIRQ &&
              sgxPreempt.access(ipa: sgxPreempt.base + VPhoneGFXSGXIO.gpuIRQStatusOffset, width: 8, write: nil) == VPhoneGFXSGXIO.gpuIRQBitCDM &&
              sgxPreempt.access(ipa: sgxPreempt.base + VPhoneGFXSGXIO.cdmCompleteStatusOffset, width: 8, write: nil) == 1 &&
              sgxPreempt.access(ipa: sgxPreempt.base + VPhoneGFXSGXIO.cdmStatusOffset, width: 4, write: nil) == 2)
    try check(sgxPreempt.access(ipa: sgxPreempt.base + VPhoneGFXSGXIO.cdmCompleteAckOffset, width: 8, write: 1) == 1 &&
              sgxPreempt.access(ipa: sgxPreempt.base + VPhoneGFXSGXIO.gpuIRQAckOffset, width: 8, write: VPhoneGFXSGXIO.gpuIRQBitCDM) == VPhoneGFXSGXIO.gpuIRQBitCDM)
    try check(sgxPreempt.access(ipa: sgxPreempt.base + VPhoneGFXSGXIO.cdmResumeKickOffset, width: 4, write: 1) == 1)
    try check(sgxPreempt.cdmResumeKickCount == 1 && sgxPreempt.cdmKickCount == 2 &&
              sgxPreempt.access(ipa: sgxPreempt.base + VPhoneGFXSGXIO.cdmStatusOffset, width: 4, write: nil) == 0 &&
              sgxPreempt.takePendingCDMKicks().map(\.slot) == [0])
    try check(sgxPreempt.kickSummary?.cdmPreempts == 1 && sgxPreempt.kickSummary?.cdmResumeKicks == 1 &&
              sgxPreempt.kickSummary?.gpuNonMMUFaultIRQDeliveries == nil)

    var sgxNonMMU = try VPhoneGFXSGXIO(sgx: sgxPower, profile: .submitG14NonMMUFault)
    try check(sgxNonMMU.logLimit == 2048)
    // Preempt registers remain rejected on `.submitG14NonMMUFault`.
    try check(sgxNonMMU.access(ipa: sgxNonMMU.base + VPhoneGFXSGXIO.cdmPreemptOffset, width: 4, write: 1) == nil)
    for ctrlOff: UInt64 in [
        VPhoneGFXSGXIO.nonMMUFaultControlTAOffset,
        VPhoneGFXSGXIO.nonMMUFaultControl3DOffset,
        VPhoneGFXSGXIO.nonMMUFaultControlCDMOffset,
    ] {
        try check(sgxNonMMU.access(ipa: sgxNonMMU.base + ctrlOff, width: 8, write: nil) == 0)
        try check(sgxNonMMU.access(ipa: sgxNonMMU.base + ctrlOff, width: 8, write: 0x3) == 0x3)
        try check(sgxNonMMU.access(ipa: sgxNonMMU.base + ctrlOff, width: 8, write: nil) == 0x3)
        try check(sgxNonMMU.access(ipa: sgxNonMMU.base + ctrlOff, width: 4, write: nil) == nil)
    }
    try check(sgxNonMMU.access(ipa: sgxNonMMU.base + VPhoneGFXSGXIO.nonMMUFaultInfoOffset, width: 8, write: 1) == nil)
    sgxNonMMU.raiseNonMMUGPUFaultIRQ(faultInfo: VPhoneGFXSGXIO.nonMMUFaultInfoCDM)
    try check(sgxNonMMU.hasPendingGPUIRQ &&
              sgxNonMMU.access(ipa: sgxNonMMU.base + VPhoneGFXSGXIO.gpuIRQStatusOffset, width: 8, write: nil) == VPhoneGFXSGXIO.gpuIRQBitNonMMUFault &&
              sgxNonMMU.access(ipa: sgxNonMMU.base + VPhoneGFXSGXIO.nonMMUFaultInfoOffset, width: 8, write: nil) == VPhoneGFXSGXIO.nonMMUFaultInfoCDM &&
              sgxNonMMU.access(ipa: sgxNonMMU.base + VPhoneGFXSGXIO.gpuIRQAckOffset, width: 8, write: VPhoneGFXSGXIO.gpuIRQBitNonMMUFault) == VPhoneGFXSGXIO.gpuIRQBitNonMMUFault &&
              !sgxNonMMU.hasPendingGPUIRQ &&
              sgxNonMMU.kickSummary?.gpuNonMMUFaultIRQDeliveries == 1 &&
              sgxNonMMU.kickSummary?.gpuFaultIRQDeliveries == 1 &&
              sgxNonMMU.kickSummary?.cdmPreempts == nil)

    // H19 UAT layouts & G14 bridge workloads: preempt, non-MMU fault, queue lifecycle.
    let g14Preempt = try VPhoneGFXUATLayout(physical: basePA, sgx: sgxPower, variant: .submitG14Preempt)
    try check(g14Preempt.h17DataBase == basePA + VPhoneGFXUATLayout.h17DataOffset &&
              g14Preempt.doorbellMessages.count == 2 &&
              g14Preempt.doorbellH17WritePointerOffset(step: 0) == VPhoneGFXUATLayout.h19LoComputeRingWritePtrOffset &&
              g14Preempt.doorbellH17WritePointerOffset(step: 1) == nil &&
              g14Preempt.doorbellWritePointerOffsets(step: 0).isEmpty &&
              g14Preempt.doorbellWritePointerOffsets(step: 1) == [VPhoneGFXUATLayout.h13ComputeRingWritePtrOffset] &&
              g14Preempt.initialSharedData.u32(2 * VPhoneGFXUATLayout.pageSize + 0x2670) == 1 &&
              g14Preempt.initialH11Data?.u32(VPhoneGFXUATLayout.h13ComputeChannelOffset + 0x30) == 1 &&
              g14Preempt.initialH11Data?.u64(VPhoneGFXUATLayout.h13ComputeChannelOffset + 0x38) == 0xFFFF_FFFF_FFFF_0000 &&
              g14Preempt.initialH17Data?.u32(VPhoneGFXUATLayout.h17Compute2ChannelOffset + 0x30) == 0 &&
              g14Preempt.initialH17Data?.u64(VPhoneGFXUATLayout.h17Compute2ChannelOffset + 0x38) == UInt64.max &&
              g14Preempt.initialH16Data?.u32(VPhoneGFXUATLayout.h16ComputeMicroseqOffset + 0x170 + 0x5C) == UInt32(bitPattern: Int32(-0x170)) &&
              g14Preempt.initialH17Data?.u32(VPhoneGFXUATLayout.h17Compute2MicroseqOffset + 0x1F4) == 2)
    let g14NonMMUTrap = try VPhoneGFXUATLayout(physical: basePA, sgx: sgxPower, variant: .submitG14NonMMUFault(recover: false))
    let g14NonMMURecover = try VPhoneGFXUATLayout(physical: basePA, sgx: sgxPower, variant: .submitG14NonMMUFault(recover: true))
    try check(g14NonMMUTrap.initialSharedData.u32(2 * VPhoneGFXUATLayout.pageSize + 0x1024) == 2 &&
              g14NonMMUTrap.doorbellMessages.count == 1 && g14NonMMUTrap.hostHaltStateVA == nil &&
              g14NonMMURecover.initialSharedData.u32(2 * VPhoneGFXUATLayout.pageSize + 0x1024) == 2 &&
              g14NonMMURecover.doorbellMessages.count == 2 && g14NonMMURecover.hostHaltStateVA != nil &&
              g14NonMMURecover.initialSharedData.u64(ptdMappingEntry + 0x08) != 0)
    let g14QueueLifecycle = try VPhoneGFXUATLayout(physical: basePA, sgx: sgxPower, variant: .submitG14QueueLifecycle)
    let h11BaseVA = VPhoneGFXUATLayout.sharedRegionVABase + UInt64(VPhoneGFXUATLayout.sharedDataBytes)
    try check(g14QueueLifecycle.doorbellMessages.count == 3 &&
              g14QueueLifecycle.doorbellMessages[1] == VPhoneGFXUATLayout.deviceControlDoorbellMessage &&
              g14QueueLifecycle.doorbellWritePointerValue(step: 0) == 1 &&
              g14QueueLifecycle.doorbellWritePointerValue(step: 1) == 1 &&
              g14QueueLifecycle.doorbellWritePointerValue(step: 2) == 2 &&
              g14QueueLifecycle.initialH11Data?.u32(3 * VPhoneGFXUATLayout.pageSize) == VPhoneGFXUATLayout.deviceControlDestroyQueueCommand &&
              g14QueueLifecycle.initialH11Data?.u64(3 * VPhoneGFXUATLayout.pageSize + 4) ==
                  h11BaseVA + UInt64(VPhoneGFXUATLayout.h13ComputeChannelAuxOffset))

    let preemptBridge = try VPhoneGFXG14Bridge(workload: .preemptResume)
    try check(preemptBridge.executeCDMKick(registers: msRegs1) == .completed &&
              preemptBridge.executeCDMKick(registers: msRegs0) == .completed)
    let preemptReport = preemptBridge.report(registers: msRegs0)
    try check(preemptReport.status == "completed" && preemptReport.computeDispatches == 2 &&
              preemptReport.computeDispatchSHA256s == [
                  "be35a357bba2575f3559d3ed33a50c3b62a48ffefa4d44f7d9ba14c87200bd33",
                  "3e1750884d3e5e07c4004adae0ab6797eb009184027b16c650efa6226cc7f648",
              ])
    let nonMMUBridge = try VPhoneGFXG14Bridge(workload: .nonMMUFaultRecover)
    try check(nonMMUBridge.executeCDMKick(registers: msRegs0) ==
              .nonMMUFault(faultInfo: VPhoneGFXSGXIO.nonMMUFaultInfoCDM, faultVA: VPhoneGFXG14Bridge.unmappedFaultVA) &&
              nonMMUBridge.executeCDMKick(registers: msRegs1) == .completed)
    let nonMMUReport = nonMMUBridge.report(registers: msRegs1)
    try check(nonMMUReport.status == "completed" && nonMMUReport.faultedVA == "0x1000f0000" &&
              nonMMUReport.faultInterruptCount == 1 &&
              nonMMUReport.computeOutputSHA256 == "81b9bf440e9ec93a8d07257cd734a6333d778ae109aabff2f62f1a7c59c864ca")
    let qlBridge = try VPhoneGFXG14Bridge(workload: .queueLifecycle)
    try check(qlBridge.executeCDMKick(registers: msRegs0) == .completed &&
              qlBridge.executeCDMKick(registers: msRegs1) == .completed)
    let qlReport = qlBridge.report(registers: msRegs1)
    try check(qlReport.status == "completed" && qlReport.computeDispatches == 2 &&
              qlReport.computeDispatchSHA256s == [
                  "3e1750884d3e5e07c4004adae0ab6797eb009184027b16c650efa6226cc7f648",
                  "be35a357bba2575f3559d3ed33a50c3b62a48ffefa4d44f7d9ba14c87200bd33",
              ])

    // H20: Opt-in SGX custom logLimit, 8-frame `.submitG14Stream` UAT layout & dynamic restaging,
    // and 8-frame animated G14 bridge verification.
    let sgxStream = try VPhoneGFXSGXIO(sgx: sgxPower, profile: .submitG14, logLimit: 4096)
    try check(sgxStream.logLimit == 4096 && sgxG14.logLimit == 1024)

    let g14Stream = try VPhoneGFXUATLayout(physical: basePA, sgx: sgxPower, variant: .submitG14Stream(frames: 8))
    try check(g14Stream.doorbellMessages.count == 8 &&
              g14Stream.doorbellWritePointerValue(step: 7) == 8 &&
              g14Stream.doorbellWritePointerOffsets(step: 7) == [VPhoneGFXUATLayout.h13ComputeRingWritePtrOffset,
                                                                 VPhoneGFXUATLayout.h11TARingWritePtrOffset] &&
              g14Stream.doorbellH14WritePointerOffset(step: 7) == VPhoneGFXUATLayout.h14Render3DRingWritePtrOffset &&
              g14Stream.initialH11Data?.u32(VPhoneGFXUATLayout.h13ComputeChannelStateOffset + 0x50) == 32 &&
              g14Stream.initialH11Data?.u32(VPhoneGFXUATLayout.h11TAChannelStateOffset + 0x50) == 32 &&
              g14Stream.initialH14Data?.u32(VPhoneGFXUATLayout.h14Render3DChannelStateOffset + 0x50) == 32 &&
              g14Stream.initialH11Data?.u16(VPhoneGFXUATLayout.h13ComputeRingEntriesOffset + 7 * 0x18 + 0x14) == 8 &&
              g14Stream.initialH11Data?.u16(VPhoneGFXUATLayout.h11TARingEntriesOffset + 7 * 0x18 + 0x14) == 16 &&
              g14Stream.initialH14Data?.u16(VPhoneGFXUATLayout.h14Render3DRingEntriesOffset + 7 * 0x18 + 0x14) == 16)
    var h11Buf = g14Stream.initialH11Data!
    var h14Buf = g14Stream.initialH14Data!
    var h16Buf = g14Stream.initialH16Data!
    var h17Buf = g14Stream.initialH17Data!
    h11Buf.withUnsafeMutableBytes { h11Raw in
        h14Buf.withUnsafeMutableBytes { h14Raw in
            h16Buf.withUnsafeMutableBytes { h16Raw in
                h17Buf.withUnsafeMutableBytes { h17Raw in
                    g14Stream.stageStreamFrame(step: 6, h11: h11Raw, h14: h14Raw, h16: h16Raw, h17: h17Raw)
                    g14Stream.stageStreamFrame(step: 7, h11: h11Raw, h14: h14Raw, h16: h16Raw, h17: h17Raw)
                }
            }
        }
    }
    try check(h11Buf.u32(VPhoneGFXUATLayout.h13ComputeMicroOpOffset + 0x2A8) == 0x700 &&
              h16Buf.u32(VPhoneGFXUATLayout.h16ComputeMicroseqOffset + 0x1F4) == 2 &&
              h11Buf.u32(VPhoneGFXUATLayout.h13MicroseqOffset + 0x23C) == 2 &&
              h14Buf.u32(VPhoneGFXUATLayout.h14Render3DMicroseqOffset + 0x274) == 2 &&
              h17Buf.u32(VPhoneGFXUATLayout.h17F2ComputeMicroOpOffset + 0x2A8) == 0x800 &&
              h17Buf.u32(VPhoneGFXUATLayout.h17F2ComputeMicroseqOffset + 0x1F4) == 14 &&
              h17Buf.u32(VPhoneGFXUATLayout.h17F2TAMicroseqOffset + 0x23C) == 14 &&
              h17Buf.u32(VPhoneGFXUATLayout.h17F23DMicroseqOffset + 0x274) == 14 &&
              h17Buf.u32(VPhoneGFXUATLayout.h17F23DMicroseqOffset + 0x274 + 0x38) == 0xA00)

    let streamBridge = try VPhoneGFXG14Bridge(workload: .streamCycle)
    for step in 0 ..< VPhoneGFXG14Bridge.streamFrameCount {
        try streamBridge.stageStreamFrame(step)
        var regs = step.isMultiple(of: 2) ? mfRegs1 : dbRegs2
        let targetVA = step.isMultiple(of: 2) ? VPhoneGFXG14Bridge.outputBufferVA : VPhoneGFXG14Bridge.outputBuffer2VA
        regs[VPhoneGFXSGXIO.attachmentRange0StartOffset] = (targetVA >> 7) | (1 << 47)
        regs[VPhoneGFXSGXIO.attachmentRange0EndOffset] =
            ((targetVA >> 7) + UInt64(VPhoneGFXG14Bridge.renderCacheLines)) | (1 << 33) | (2 << 34)
        try check(streamBridge.handleCDMKick(registers: regs) &&
                  streamBridge.handleVDMKick(registers: regs) &&
                  streamBridge.handle3DKick(registers: regs))
    }
    var finalStreamRegs = dbRegs2
    finalStreamRegs[VPhoneGFXSGXIO.attachmentRange0EndOffset] = 0
    let streamReport = streamBridge.report(registers: finalStreamRegs)
    let uniqueCL = Set(streamReport.computeDispatchSHA256s ?? [])
    let unique3D = Set(streamReport.renderFrameSHA256s ?? [])
    try check(streamReport.status == "completed" &&
              streamReport.computeDispatches == 8 && streamReport.renderFrames == 8 &&
              uniqueCL.count == 8 && unique3D.count == 8 &&
              streamReport.renderFrameSHA256s?.first == "7affec9e19255c77a5c8c2b53c7fd42cbff996f417072256f7cea81cff4bb963" &&
              streamReport.renderFrameSHA256s?[1] == "a08aa8ddbd9d6d9769fff56eab4a960cf25e7b0f300225844764d4f535408973" &&
              streamReport.renderTargetAddresses == [
                  "0x100010000", "0x100020000", "0x100010000", "0x100020000",
                  "0x100010000", "0x100020000", "0x100010000", "0x100020000",
              ] &&
              streamReport.attachmentRangeReleased == true)
    // Both penultimate (Frame 6 at 0x100010000) and final (Frame 7 at 0x100020000) remain simultaneously resident.
    let streamF6 = try streamBridge.renderedFrame(at: 6)
    let streamF7 = try streamBridge.renderedFrame(at: 7)
    try check(streamF6.address == VPhoneGFXG14Bridge.outputBufferVA &&
              streamF7.address == VPhoneGFXG14Bridge.outputBuffer2VA &&
              streamF6.sha256 != streamF7.sha256)

    // H21: Opt-in 32-bit pre-indexed load/store (`0xB843_8D09`: `ldr w9, [x8, #0x38]!` at a000 0x17c50).
    let ldrW9Pre: UInt32 = 0xB843_8D09
    try check(VPhoneARM64PreIndex(word: ldrW9Pre, syndrome: 0x9200_0006) == nil)
    guard let preIdx32 = VPhoneARM64PreIndex(word: ldrW9Pre, syndrome: 0x9200_0006, allow32Bit: true) else {
        throw TestFailure("Missing opt-in 32-bit pre-indexed load decoder")
    }
    try check(preIdx32.width == 4 && preIdx32.base == 8 && preIdx32.data == 9 &&
              !preIdx32.store && preIdx32.displacement == 0x38 &&
              preIdx32.matches(base: 0xFFFF_FFA0_0103_0000, far: 0xFFFF_FFA0_0103_0038) &&
              !preIdx32.matches(base: 0xFFFF_FFA0_0103_0000, far: 0xFFFF_FFA0_0103_003A))

    // H21: SGX Core isolation for all 5 new TA/3D preemption offsets + RW32/RW64 preemption semantics.
    for w4Off: UInt64 in [VPhoneGFXSGXIO.vdmPreemptOffset, VPhoneGFXSGXIO.ispPreemptOffset] {
        try check(sgxG14.access(ipa: sgxG14.base + w4Off, width: 4, write: 1) == nil)
        try check(sgxFault.access(ipa: sgxFault.base + w4Off, width: 4, write: 1) == nil)
        try check(sgxNonMMU.access(ipa: sgxNonMMU.base + w4Off, width: 4, write: 1) == nil)
    }
    for w8Off: UInt64 in [VPhoneGFXSGXIO.vdmResumeSceneOffset] {
        try check(sgxG14.access(ipa: sgxG14.base + w8Off, width: 8, write: 1) == nil)
        try check(sgxFault.access(ipa: sgxFault.base + w8Off, width: 8, write: 1) == nil)
    }
    for r8Off: UInt64 in [VPhoneGFXSGXIO.ispPreemptSave0Offset, VPhoneGFXSGXIO.ispPreemptSave1Offset] {
        try check(sgxG14.access(ipa: sgxG14.base + r8Off, width: 8, write: nil) == nil)
        try check(sgxFault.access(ipa: sgxFault.base + r8Off, width: 8, write: nil) == nil)
    }
    // Negative-control traps on `.submitG14`: 32-bit reads of VDM_KICK/ISP_KICK/ISP_CTRL and 64-bit reads of +0x16950/+0x16958 must reject.
    try check(sgxG14.access(ipa: sgxG14.base + VPhoneGFXSGXIO.vdmKickOffset, width: 4, write: nil) == nil)
    try check(sgxG14.access(ipa: sgxG14.base + VPhoneGFXSGXIO.ispKickOffset, width: 4, write: nil) == nil)
    try check(sgxG14.access(ipa: sgxG14.base + VPhoneGFXSGXIO.ispControlOffset, width: 4, write: nil) == nil)
    try check(sgxG14.access(ipa: sgxG14.base + VPhoneGFXSGXIO.vdmPreemptStateLoOffset, width: 8, write: nil) == nil)
    try check(sgxG14.access(ipa: sgxG14.base + VPhoneGFXSGXIO.vdmPreemptStateHiOffset, width: 8, write: nil) == nil)

    var sgxPreemptTA3D = try VPhoneGFXSGXIO(sgx: sgxPower, profile: .submitG14Preempt)
    try check(sgxPreemptTA3D.access(ipa: sgxPreemptTA3D.base + VPhoneGFXSGXIO.taSlotSelectOffset, width: 8, write: 0) == 0)
    try check(sgxPreemptTA3D.access(ipa: sgxPreemptTA3D.base + VPhoneGFXSGXIO.vdmPreemptStateHiOffset, width: 8, write: VPhoneGFXUATLayout.h21TAPreemptSave0Token) == VPhoneGFXUATLayout.h21TAPreemptSave0Token)
    try check(sgxPreemptTA3D.access(ipa: sgxPreemptTA3D.base + VPhoneGFXSGXIO.vdmPreemptStateLoOffset, width: 8, write: VPhoneGFXUATLayout.h21TAPreemptSave1Token) == VPhoneGFXUATLayout.h21TAPreemptSave1Token)
    try check(sgxPreemptTA3D.access(ipa: sgxPreemptTA3D.base + VPhoneGFXSGXIO.vdmKickOffset, width: 4, write: 1) == 1)
    try check(sgxPreemptTA3D.hasPendingVDMKick &&
              sgxPreemptTA3D.access(ipa: sgxPreemptTA3D.base + VPhoneGFXSGXIO.vdmKickOffset, width: 4, write: 2) == 2 &&
              sgxPreemptTA3D.access(ipa: sgxPreemptTA3D.base + VPhoneGFXSGXIO.vdmKickOffset, width: 4, write: nil) == 0x1_0000 &&
              sgxPreemptTA3D.access(ipa: sgxPreemptTA3D.base + VPhoneGFXSGXIO.vdmPreemptOffset, width: 4, write: 1) == 1 &&
              sgxPreemptTA3D.vdmPreemptCount == 1 && sgxPreemptTA3D.takePendingVDMPreemptSlots() == [0])
    sgxPreemptTA3D.raiseTAPreemptCompletionIRQ(slotMask: 1)
    try check(sgxPreemptTA3D.access(ipa: sgxPreemptTA3D.base + VPhoneGFXSGXIO.vdmStatusOffset, width: 4, write: nil) == 2 &&
              sgxPreemptTA3D.access(ipa: sgxPreemptTA3D.base + VPhoneGFXSGXIO.vdmPreemptStateHiOffset, width: 8, write: nil) == VPhoneGFXUATLayout.h21TAPreemptSave0Token &&
              sgxPreemptTA3D.access(ipa: sgxPreemptTA3D.base + VPhoneGFXSGXIO.vdmPreemptStateLoOffset, width: 8, write: nil) == VPhoneGFXUATLayout.h21TAPreemptSave1Token &&
              sgxPreemptTA3D.access(ipa: sgxPreemptTA3D.base + VPhoneGFXSGXIO.vdmResumeSceneOffset, width: 8, write: 1) == 1 &&
              sgxPreemptTA3D.access(ipa: sgxPreemptTA3D.base + VPhoneGFXSGXIO.vdmKickOffset, width: 4, write: 5) == 5 &&
              sgxPreemptTA3D.vdmResumeKickCount == 1 &&
              sgxPreemptTA3D.access(ipa: sgxPreemptTA3D.base + VPhoneGFXSGXIO.vdmStatusOffset, width: 4, write: nil) == 0)
    _ = sgxPreemptTA3D.takePendingVDMKicks()
    try check(sgxPreemptTA3D.access(ipa: sgxPreemptTA3D.base + VPhoneGFXSGXIO.render3DSlotSelectOffset, width: 8, write: 0) == 0)
    try check(sgxPreemptTA3D.access(ipa: sgxPreemptTA3D.base + VPhoneGFXSGXIO.ispKickOffset, width: 4, write: 1) == 1)
    try check(sgxPreemptTA3D.hasPending3DKick &&
              sgxPreemptTA3D.access(ipa: sgxPreemptTA3D.base + VPhoneGFXSGXIO.ispKickOffset, width: 4, write: 2) == 2 &&
              sgxPreemptTA3D.access(ipa: sgxPreemptTA3D.base + VPhoneGFXSGXIO.ispKickOffset, width: 4, write: nil) == 0x2_0000 &&
              sgxPreemptTA3D.access(ipa: sgxPreemptTA3D.base + VPhoneGFXSGXIO.ispPreemptOffset, width: 4, write: 1) == 1 &&
              sgxPreemptTA3D.render3DPreemptCount == 1 && sgxPreemptTA3D.takePending3DPreemptSlots() == [0])
    sgxPreemptTA3D.raise3DPreemptCompletionIRQ(slotMask: 1)
    try check(sgxPreemptTA3D.access(ipa: sgxPreemptTA3D.base + VPhoneGFXSGXIO.render3DStatusOffset, width: 8, write: nil) == 0 &&
              sgxPreemptTA3D.access(ipa: sgxPreemptTA3D.base + VPhoneGFXSGXIO.ispPreemptSave0Offset, width: 8, write: nil) == VPhoneGFXSGXIO.ispPreemptSave0Token &&
              sgxPreemptTA3D.access(ipa: sgxPreemptTA3D.base + VPhoneGFXSGXIO.ispPreemptSave1Offset, width: 8, write: nil) == VPhoneGFXSGXIO.ispPreemptSave1Token &&
              sgxPreemptTA3D.access(ipa: sgxPreemptTA3D.base + VPhoneGFXSGXIO.ispControlOffset, width: 4, write: 0x10) == 0x10 &&
              sgxPreemptTA3D.access(ipa: sgxPreemptTA3D.base + VPhoneGFXSGXIO.ispKickOffset, width: 4, write: 1) == 1 &&
              sgxPreemptTA3D.render3DResumeKickCount == 1 &&
              sgxPreemptTA3D.kickSummary?.vdmPreempts == 1 && sgxPreemptTA3D.kickSummary?.vdmResumeKicks == 1 &&
              sgxPreemptTA3D.kickSummary?.render3DPreempts == 1 && sgxPreemptTA3D.kickSummary?.render3DResumeKicks == 1)

    let sgxLongStream = try VPhoneGFXSGXIO(sgx: sgxPower, profile: .submitG14, logLimit: 20480)
    try check(sgxLongStream.logLimit == 20480)
    _ = try VPhoneASCFIFOTrace(logLimit: 2048)

    // H21: 64-frame wraparound UAT layout & bridge (256-entry TX wrap 224->32, 32-entry cmdRing wrap, 256-entry Event RX wrap).
    let g14LongStream = try VPhoneGFXUATLayout(physical: basePA, sgx: sgxPower, variant: .submitG14Stream(frames: 64))
    try check(g14LongStream.variant.isLongStream && g14LongStream.doorbellMessages.count == 64 &&
              g14LongStream.doorbellWritePointerValue(step: 0) == 225 &&
              g14LongStream.doorbellWritePointerValue(step: 31) == 0 &&
              g14LongStream.doorbellWritePointerValue(step: 63) == 32 &&
              g14LongStream.initialH11Data?.u32(VPhoneGFXUATLayout.h13ComputeRingReadPtrOffset) == 224 &&
              g14LongStream.initialH11Data?.u32(VPhoneGFXUATLayout.h11TARingReadPtrOffset) == 224 &&
              g14LongStream.initialH14Data?.u32(VPhoneGFXUATLayout.h14Render3DRingReadPtrOffset) == 224 &&
              g14LongStream.initialH11Data?.u32(VPhoneGFXUATLayout.h11EventHeaderOffset) == 128 &&
              g14LongStream.initialH11Data?.u32(VPhoneGFXUATLayout.h11EventHeaderOffset + 0x20) == 128 &&
              g14LongStream.initialH17Data?.u16(VPhoneGFXUATLayout.h21LongComputeTXRingEntriesOffset + 255 * 0x18 + 0x14) == 0 &&
              g14LongStream.initialH17Data?.u16(VPhoneGFXUATLayout.h21LongComputeTXRingEntriesOffset + 0 * 0x18 + 0x14) == 1 &&
              g14LongStream.initialH11Data?.u16(VPhoneGFXUATLayout.h11TARingEntriesOffset + 255 * 0x18 + 0x14) == 0 &&
              g14LongStream.initialH11Data?.u16(VPhoneGFXUATLayout.h11TARingEntriesOffset + 0 * 0x18 + 0x14) == 2 &&
              g14LongStream.initialH17Data?.u16(VPhoneGFXUATLayout.h21Long3DTXRingEntriesOffset + 255 * 0x18 + 0x14) == 0 &&
              g14LongStream.initialH17Data?.u16(VPhoneGFXUATLayout.h21Long3DTXRingEntriesOffset + 0 * 0x18 + 0x14) == 2)
    let longBridge = try VPhoneGFXG14Bridge(workload: .streamWrap)
    for step in 0 ..< 64 {
        try longBridge.stageStreamFrame(step)
        var regs = step.isMultiple(of: 2) ? mfRegs1 : dbRegs2
        let targetVA = step.isMultiple(of: 2) ? VPhoneGFXG14Bridge.outputBufferVA : VPhoneGFXG14Bridge.outputBuffer2VA
        regs[VPhoneGFXSGXIO.attachmentRange0StartOffset] = (targetVA >> 7) | (1 << 47)
        regs[VPhoneGFXSGXIO.attachmentRange0EndOffset] =
            ((targetVA >> 7) + UInt64(VPhoneGFXG14Bridge.renderCacheLines)) | (1 << 33) | (2 << 34)
        try check(longBridge.handleCDMKick(registers: regs) &&
                  longBridge.handleVDMKick(registers: regs) &&
                  longBridge.handle3DKick(registers: regs))
    }
    let longReport = longBridge.report(registers: finalStreamRegs)
    try check(longReport.status == "completed" && longReport.computeDispatches == 64 && longReport.renderFrames == 64 &&
              Set(longReport.computeDispatchSHA256s ?? []).count == 64 &&
              Set(longReport.renderFrameSHA256s ?? []).count == 64 &&
              longReport.renderFrameSHA256s?.prefix(8).map { $0 } == streamReport.renderFrameSHA256s)

    // H21: TA & 3D cross-priority preemption UAT layouts and inverted-order G14 bridge checks.
    let g14TAPreempt = try VPhoneGFXUATLayout(physical: basePA, sgx: sgxPower, variant: .submitG14TAPreempt)
    let h17BaseVA = VPhoneGFXUATLayout.sharedRegionVABase +
        UInt64(VPhoneGFXUATLayout.sharedDataBytes + VPhoneGFXUATLayout.h11DataBytes +
               VPhoneGFXUATLayout.h14DataBytes + VPhoneGFXUATLayout.h16DataBytes)
    try check(g14TAPreempt.doorbellMessages.count == 2 &&
              g14TAPreempt.initialSharedData.u32(2 * VPhoneGFXUATLayout.pageSize + 0x2668) == 1 &&
              g14TAPreempt.doorbellH17WritePointerOffset(step: 0) == VPhoneGFXUATLayout.h19LoComputeRingWritePtrOffset &&
              g14TAPreempt.doorbellWritePointerOffsets(step: 1) == [VPhoneGFXUATLayout.h11TARingWritePtrOffset] &&
              g14TAPreempt.initialH11Data?.u64(VPhoneGFXUATLayout.h13MicroseqOffset + 0x24) == h17BaseVA + UInt64(VPhoneGFXUATLayout.h17StatusBuf0Offset) + 4 &&
              g14TAPreempt.initialH11Data?.u32(VPhoneGFXUATLayout.h13MicroseqOffset + 0x1A0 + 0x78) == UInt32(bitPattern: Int32(-0x1A0)) &&
              g14TAPreempt.initialH17Data?.u64(VPhoneGFXUATLayout.h19PreemptResumeFlagOffset + 0x24) == VPhoneGFXG14Bridge.vdmStreamVA &&
              g14TAPreempt.initialH14Data?.u32(VPhoneGFXUATLayout.h14Render3DMicroseqOffset + 0x23C) == 2)

    let g143DPreempt = try VPhoneGFXUATLayout(physical: basePA, sgx: sgxPower, variant: .submitG143DPreempt)
    try check(g143DPreempt.doorbellMessages.count == 2 &&
              g143DPreempt.initialSharedData.u32(2 * VPhoneGFXUATLayout.pageSize + 0x266C) == 1 &&
              g143DPreempt.doorbellWritePointerOffsets(step: 0) == [VPhoneGFXUATLayout.h11TARingWritePtrOffset] &&
              g143DPreempt.doorbellH17WritePointerOffset(step: 0) == VPhoneGFXUATLayout.h19LoComputeRingWritePtrOffset &&
              g143DPreempt.doorbellH14WritePointerOffset(step: 1) == VPhoneGFXUATLayout.h14Render3DRingWritePtrOffset &&
              g143DPreempt.initialH14Data?.u64(VPhoneGFXUATLayout.h14Render3DMicroseqOffset + 0x1C) == h17BaseVA + UInt64(VPhoneGFXUATLayout.h17StatusBuf1Offset) + 8 &&
              g143DPreempt.initialH14Data?.u32(VPhoneGFXUATLayout.h14Render3DMicroseqOffset + 0x1B8 + 0x98) == UInt32(bitPattern: Int32(-0x1B8)) &&
              g143DPreempt.initialH17Data?.u32(VPhoneGFXUATLayout.h17F23DMicroseqOffset + 0x274) == 2)

    let taPreemptBridge = try VPhoneGFXG14Bridge(workload: .taPreemptResume)
    var taHiRegs = mfRegs1
    taHiRegs[VPhoneGFXSGXIO.vdmControlStreamBaseOffset] = VPhoneGFXG14Bridge.vdmStream2VA
    try check(taPreemptBridge.handleVDMKick(registers: taHiRegs) &&
              taPreemptBridge.handleVDMKick(registers: mfRegs1))
    let taPreemptReport = taPreemptBridge.report(registers: mfRegs1)
    try check(taPreemptReport.status == "completed" && taPreemptReport.vdmDispatches == 2 &&
              taPreemptReport.vdmDispatchAddresses == ["0x100018000", "0x100008000"] &&
              Set(taPreemptReport.vdmDispatchSHA256s ?? []).count == 2)

    let r3dPreemptBridge = try VPhoneGFXG14Bridge(workload: .render3DPreemptResume)
    try check(r3dPreemptBridge.handleVDMKick(registers: mfRegs1) &&
              r3dPreemptBridge.handleVDMKick(registers: taHiRegs))
    var r3dHiRegs = dbRegs2
    r3dHiRegs[VPhoneGFXSGXIO.attachmentRange0StartOffset] = (VPhoneGFXG14Bridge.outputBuffer2VA >> 7) | (1 << 47)
    r3dHiRegs[VPhoneGFXSGXIO.attachmentRange0EndOffset] =
        ((VPhoneGFXG14Bridge.outputBuffer2VA >> 7) + UInt64(VPhoneGFXG14Bridge.renderCacheLines)) | (1 << 33) | (2 << 34)
    r3dHiRegs[VPhoneGFXSGXIO.tvbTilemapOffset] = VPhoneGFXG14Bridge.vdmStream2VA
    var r3dLoRegs = mfRegs1
    r3dLoRegs[VPhoneGFXSGXIO.tvbTilemapOffset] = VPhoneGFXG14Bridge.vdmStreamVA
    try check(r3dPreemptBridge.handle3DKick(registers: r3dHiRegs) &&
              r3dPreemptBridge.handle3DKick(registers: r3dLoRegs))
    r3dLoRegs[VPhoneGFXSGXIO.attachmentRange0EndOffset] = 0
    let r3dPreemptReport = r3dPreemptBridge.report(registers: r3dLoRegs)
    try check(r3dPreemptReport.status == "completed" && r3dPreemptReport.renderFrames == 2 &&
              r3dPreemptReport.renderTargetAddresses == ["0x100020000", "0x100010000"] &&
              r3dPreemptReport.renderFrameSHA256s == [
                  "a08aa8ddbd9d6d9769fff56eab4a960cf25e7b0f300225844764d4f535408973",
                  "7affec9e19255c77a5c8c2b53c7fd42cbff996f417072256f7cea81cff4bb963",
              ] &&
              r3dPreemptReport.attachmentRangeReleased == true)

    // H22 & H23: Runtime display sink, power/reset, and 3-process worker workloads preserve exact double-buffered UAT/G14 behavior and omit hvRuntimeIntegration on H1-H21.
    try check(r3dPreemptReport.hvRuntimeIntegration == nil && longReport.hvRuntimeIntegration == nil)
    for hvWorkload in [VPhoneGFXG14Bridge.Workload.hvSink, .hvPowerReset, .hvWorkers, .hvWorkersReset] {
        try check(hvWorkload.isH22RuntimeIntegration &&
                  hvWorkload.isDoubleBufferedMultiFrame &&
                  hvWorkload.mapsSecondaryOutputBuffer &&
                  !hvWorkload.isStreamMultiFrame)
        try check(hvWorkload.isH23MultiprocessWorkers == (hvWorkload == .hvWorkers || hvWorkload == .hvWorkersReset))
        let hvBridge = try VPhoneGFXG14Bridge(workload: hvWorkload)
        try check(hvBridge.handleCDMKick(registers: mfRegs1) &&
                  hvBridge.handleVDMKick(registers: mfRegs1) &&
                  hvBridge.handle3DKick(registers: mfRegs1))
        var hvRegs2 = dbRegs2
        hvRegs2[VPhoneGFXSGXIO.attachmentRange0StartOffset] = (VPhoneGFXG14Bridge.outputBuffer2VA >> 7) | (1 << 47)
        hvRegs2[VPhoneGFXSGXIO.attachmentRange0EndOffset] =
            ((VPhoneGFXG14Bridge.outputBuffer2VA >> 7) + UInt64(VPhoneGFXG14Bridge.renderCacheLines)) | (1 << 33) | (2 << 34)
        try check(hvBridge.handleCDMKick(registers: hvRegs2) &&
                  hvBridge.handleVDMKick(registers: hvRegs2) &&
                  hvBridge.handle3DKick(registers: hvRegs2))
        hvRegs2[VPhoneGFXSGXIO.attachmentRange0EndOffset] = 0
        let hvReport = hvBridge.report(registers: hvRegs2)
        try check(hvReport.status == "completed" && hvReport.renderFrames == 2 &&
                  hvReport.renderTargetAddresses == ["0x100010000", "0x100020000"] &&
                  hvReport.attachmentRangeReleased == true)
    }
}
