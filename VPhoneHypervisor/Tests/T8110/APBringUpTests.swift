import Foundation

func testAPBringUp() throws {
    try testAPSysRegs()
    try testAPGuard()
    try testAPMMIO()
    try testAPShadow()
}

private func testAPSysRegs() throws {
    // Negative control: apstsReady == false stalls APSTS_EL1 and rejects later-stage registers.
    var stall = VPhoneAPSysRegs(.init(apstsReady: false))
    let apstsRead = VPhoneARM64SysRegister(op0: 3, op1: 6, op2: 4, crn: 15, crm: 12, gpr: 8, read: true)
    let apctlWrite = VPhoneARM64SysRegister(op0: 3, op1: 4, op2: 4, crn: 15, crm: 0, gpr: 8, read: false)
    try check(stall.read(apstsRead, now: 100) == 0 && stall.apstsReads == 1)
    try check(!stall.write(apctlWrite, value: 0x11))

    // Full D16AP AP sysreg profile: SPTM -> GXF -> CPU lock -> TXM -> XNU early boot.
    let fullProfile = VPhoneAPSysRegs.Profile(
        apstsReady: true, pac: true, hid: true, counter: true, sprrExtended: true,
        el2: true, gxf: true, cpuLock: true, txmDispatch: true, xnuEarly: true
    )
    var regs = VPhoneAPSysRegs(fullProfile)
    try check(regs.read(apstsRead, now: 0) == 1 && regs.apstsReads == 1)

    // PAC control + 6 PAC keys (2 kernel + 4 VM).
    let apctlRead = VPhoneARM64SysRegister(op0: 3, op1: 4, op2: 4, crn: 15, crm: 0, gpr: 8, read: true)
    try check(regs.write(apctlWrite, value: 0x11) && regs.read(apctlRead, now: 0) == 0x11)
    let pacCtlWrite = VPhoneARM64SysRegister(op0: 3, op1: 4, op2: 4, crn: 15, crm: 15, gpr: 8, read: false)
    try check(regs.write(pacCtlWrite, value: 2) && regs.pacKeyControl == 2)
    for op2: UInt32 in 0 ... 1 {
        let keyWr = VPhoneARM64SysRegister(op0: 3, op1: 4, op2: op2, crn: 15, crm: 1, gpr: 8, read: false)
        let keyRd = VPhoneARM64SysRegister(op0: 3, op1: 4, op2: op2, crn: 15, crm: 1, gpr: 8, read: true)
        let val = 0x1111_0000_0000_0000 | UInt64(op2 + 1)
        try check(regs.write(keyWr, value: val) && regs.read(keyRd, now: 0) == val)
    }
    for op2: UInt32 in 0 ... 3 {
        let keyWr = VPhoneARM64SysRegister(op0: 3, op1: 4, op2: op2, crn: 15, crm: 10, gpr: 8, read: false)
        let keyRd = VPhoneARM64SysRegister(op0: 3, op1: 4, op2: op2, crn: 15, crm: 10, gpr: 8, read: true)
        let val = 0x2222_0000_0000_0000 | UInt64(op2 + 1)
        try check(regs.write(keyWr, value: val) && regs.read(keyRd, now: 0) == val)
    }
    try check(regs.pacKeysWritten == 6)

    // E-core HID bank + Apple 24 MHz counter alias.
    let ehid4Wr = VPhoneARM64SysRegister(op0: 3, op1: 0, op2: 1, crn: 15, crm: 4, gpr: 8, read: false)
    let ehid4Rd = VPhoneARM64SysRegister(op0: 3, op1: 0, op2: 1, crn: 15, crm: 4, gpr: 8, read: true)
    try check(regs.write(ehid4Wr, value: 0x1000_0000_0800) && regs.read(ehid4Rd, now: 0) == 0x1000_0000_0800)
    let ehid0Wr = VPhoneARM64SysRegister(op0: 3, op1: 0, op2: 1, crn: 15, crm: 0, gpr: 8, read: false)
    let ehid10Wr = VPhoneARM64SysRegister(op0: 3, op1: 0, op2: 1, crn: 15, crm: 10, gpr: 8, read: false)
    let hidAuxWr = VPhoneARM64SysRegister(op0: 3, op1: 4, op2: 3, crn: 15, crm: 0, gpr: 8, read: false)
    try check(regs.write(ehid0Wr, value: 1 << 32) && regs.write(ehid10Wr, value: 1 << 49) && regs.write(hidAuxWr, value: 0))
    let cntAlias = VPhoneARM64SysRegister(op0: 3, op1: 4, op2: 6, crn: 15, crm: 10, gpr: 8, read: true)
    try check(regs.read(cntAlias, now: 0x1234_5678) == 0x1234_5678 && regs.counterAliasReads == 1)

    // Extended SPRR umask + EL2 emulation.
    let umask1Wr = VPhoneARM64SysRegister(op0: 3, op1: 6, op2: 1, crn: 15, crm: 3, gpr: 8, read: false)
    let umask1Rd = VPhoneARM64SysRegister(op0: 3, op1: 6, op2: 1, crn: 15, crm: 3, gpr: 8, read: true)
    try check(regs.write(umask1Wr, value: 0x4_0010) && regs.read(umask1Rd, now: 0) == 0x4_0010)
    let tpidrEL2Wr = VPhoneARM64SysRegister(op0: 3, op1: 4, op2: 2, crn: 13, crm: 0, gpr: 8, read: false)
    let tpidrEL2Rd = VPhoneARM64SysRegister(op0: 3, op1: 4, op2: 2, crn: 13, crm: 0, gpr: 8, read: true)
    let hcrEL2Wr = VPhoneARM64SysRegister(op0: 3, op1: 4, op2: 0, crn: 1, crm: 1, gpr: 8, read: false)
    let hcrEL2Rd = VPhoneARM64SysRegister(op0: 3, op1: 4, op2: 0, crn: 1, crm: 1, gpr: 8, read: true)
    try check(regs.writeEL2(tpidrEL2Wr, value: 0xFFFF_FFF0_07C3_2080))
    try check(regs.readEL2(tpidrEL2Rd) == 0xFFFF_FFF0_07C3_2080)
    try check(regs.writeEL2(hcrEL2Wr, value: 1 << 20) && regs.readEL2(hcrEL2Rd) == (1 << 20))
    try check(regs.emulatedEL2Ops == 4)

    // GXF state machine: genter rejected before config/entry setup, then round-trips cleanly.
    try check(regs.enterGXF(imm: 0, returnPC: 0x1004, savedCPSR: 0x3C5) == nil)
    try check(regs.exitGXF() == nil)
    let gxfCfgWr = VPhoneARM64SysRegister(op0: 3, op1: 6, op2: 2, crn: 15, crm: 1, gpr: 8, read: false)
    let gxfEnterWr = VPhoneARM64SysRegister(op0: 3, op1: 6, op2: 1, crn: 15, crm: 8, gpr: 8, read: false)
    let gxfStatusRd = VPhoneARM64SysRegister(op0: 3, op1: 6, op2: 0, crn: 15, crm: 8, gpr: 8, read: true)
    try check(regs.write(gxfCfgWr, value: 1) && regs.write(gxfEnterWr, value: 0xFFFF_FFF0_07BC_A5D8))
    try check(regs.read(gxfStatusRd, now: 0) == 0)
    try check(regs.enterGXF(imm: 3, returnPC: 0xFFFF_FFF0_2B57_C0BC, savedCPSR: 0x6040_03C4) == 0xFFFF_FFF0_07BC_A5D8)
    try check(regs.guarded && regs.genterCount == 1 && regs.read(gxfStatusRd, now: 0) == 1)
    try check(regs.esrGL1 == ((0x16 << 26) | 3) && regs.elrGL1 == 0xFFFF_FFF0_2B57_C0BC)
    regs.captureLowerException(esr: 0x5600_0000, elr: 0xFFFF_FFF0_17BB_4010, spsr: 0x13C0, far: 0x100)
    try check(regs.esrGL1 == 0x5600_0000 && regs.elrGL1 == 0xFFFF_FFF0_17BB_4010 && regs.farGL1 == 0x100)
    let exited = regs.exitGXF()
    try check(exited?.pc == 0xFFFF_FFF0_17BB_4010 && exited?.cpsr == 0x13C0)
    try check(!regs.guarded && regs.gexitCount == 1 && regs.read(gxfStatusRd, now: 0) == 0)

    // CPU lock, TXM MDSCR, and XNU CYC_OVRD + AMXIDR.
    let vmsaWr = VPhoneARM64SysRegister(op0: 3, op1: 4, op2: 2, crn: 15, crm: 1, gpr: 8, read: false)
    let mdscrWr = VPhoneARM64SysRegister(op0: 2, op1: 0, op2: 2, crn: 0, crm: 2, gpr: 8, read: false)
    let mdscrRd = VPhoneARM64SysRegister(op0: 2, op1: 0, op2: 2, crn: 0, crm: 2, gpr: 8, read: true)
    let cycWr = VPhoneARM64SysRegister(op0: 3, op1: 5, op2: 0, crn: 15, crm: 5, gpr: 9, read: false)
    let cycRd = VPhoneARM64SysRegister(op0: 3, op1: 5, op2: 0, crn: 15, crm: 5, gpr: 9, read: true)
    let amxRd = VPhoneARM64SysRegister(op0: 3, op1: 6, op2: 7, crn: 15, crm: 2, gpr: 8, read: true)
    let amxWr = VPhoneARM64SysRegister(op0: 3, op1: 6, op2: 7, crn: 15, crm: 2, gpr: 8, read: false)
    try check(regs.write(vmsaWr, value: 0x8000_0000_0000_0010) && regs.apVmsaCtl == 0x8000_0000_0000_0010)
    try check(regs.write(mdscrWr, value: 0x1000) && regs.read(mdscrRd, now: 0) == 0x1000)
    try check(regs.write(cycWr, value: 0x1234) && regs.read(cycRd, now: 0) == 0x1234)
    try check(regs.read(amxRd, now: 0) == 0x3 && regs.amxidrReads == 1 && !regs.write(amxWr, value: 0))

    // Extended AP SPRR transitions: 1 -> 0 -> 1 -> 0xFB -> (guarded) 0xFF lock.
    var sprr = VPhoneSPRR()
    let sprrCfgWr = VPhoneARM64SysRegister(op0: 3, op1: 6, op2: 0, crn: 15, crm: 1, gpr: 0, read: false)
    let sprrEL1Wr = VPhoneARM64SysRegister(op0: 3, op1: 6, op2: 6, crn: 15, crm: 1, gpr: 0, read: false)
    let sprrEL1Rd = VPhoneARM64SysRegister(op0: 3, op1: 6, op2: 6, crn: 15, crm: 1, gpr: 0, read: true)
    try sprr.writeAP(sprrCfgWr, value: 1, guarded: false)
    try sprr.writeAP(sprrEL1Wr, value: 0x2020_A52A_302A_BAF5, guarded: false)
    try check(sprr.readAP(sprrEL1Rd) == 0x2020_A52A_302A_BAF5)
    try sprr.writeAP(sprrCfgWr, value: 0, guarded: false)
    try sprr.writeAP(sprrCfgWr, value: 1, guarded: false)
    try sprr.writeAP(sprrCfgWr, value: 0xFB, guarded: false)
    try rejects("unguarded 0xFF lock") { try sprr.writeAP(sprrCfgWr, value: 0xFF, guarded: false) }
    try sprr.writeAP(sprrCfgWr, value: 0xFF, guarded: true)
    try rejects("config write after 0xFF lock") { try sprr.writeAP(sprrCfgWr, value: 0, guarded: true) }
    try rejects("unguarded EL1 perm write after 0xFF") { try sprr.writeAP(sprrEL1Wr, value: 0, guarded: false) }
    try sprr.writeAP(sprrEL1Wr, value: 0x2020_A52A_302A_BAE6, guarded: true)
    try check(sprr.readAP(sprrEL1Rd) == 0x2020_A52A_302A_BAE6)
}

private func testAPGuard() throws {
    try check(VPhoneAPGuard.Instruction(word: 0x0020_1420) == .genter(imm: 0))
    try check(VPhoneAPGuard.Instruction(word: 0x0020_1421) == .genter(imm: 1))
    try check(VPhoneAPGuard.Instruction(word: 0x0020_143F) == .genter(imm: 31))
    try check(VPhoneAPGuard.Instruction(word: 0x0020_1400) == .gexit)
    try check(VPhoneAPGuard.Instruction(word: 0xD503_201F) == .other(0xD503_201F))

    // msr TPIDR_EL2, x8 (0xD51C_D048) and mrs x9, TPIDR_EL2 (0xD53C_D049).
    if case let .sysReg(wr) = VPhoneAPGuard.Instruction(word: 0xD51C_D048) {
        try check(!wr.read && wr.name == "S3_4_C13_C0_2" && wr.gpr == 8 && wr.isTPIDREL2)
    } else {
        throw TestFailure("expected MSR TPIDR_EL2 decode")
    }
    if case let .sysReg(rd) = VPhoneAPGuard.Instruction(word: 0xD53C_D049) {
        try check(rd.read && rd.name == "S3_4_C13_C0_2" && rd.gpr == 9 && rd.isTPIDREL2)
    } else {
        throw TestFailure("expected MRS TPIDR_EL2 decode")
    }

    // 16 KiB 3-level guest page-table walk (T1SZ = 25, TG1 = 0b01 -> 39-bit TTBR1).
    let tcr: UInt64 = (1 << 30) | (25 << 16) | (2 << 14) | 25
    let l1PA: UInt64 = 0x8_0001_0000
    let l2PA: UInt64 = 0x8_0002_0000
    let l3PA: UInt64 = 0x8_0003_0000
    let pagePA: UInt64 = 0x8_07BC_0000
    let blockPA: UInt64 = 0x8_0400_0000
    let vaPage: UInt64 = 0xFFFF_FFF0_07BC_1234
    let vaBlock: UInt64 = 0xFFFF_FFF0_0400_5678
    let l1Idx = (vaPage >> 36) & 7
    let l2PageIdx = (vaPage >> 25) & 0x7FF
    let l3PageIdx = (vaPage >> 14) & 0x7FF
    let l2BlockIdx = (vaBlock >> 25) & 0x7FF
    let leafPTE = pagePA | 0x603
    let blockPTE = blockPA | 0x601
    let table: [UInt64: UInt64] = [
        l1PA + l1Idx * 8: l2PA | 3,
        l2PA + l2PageIdx * 8: l3PA | 3,
        l3PA + l3PageIdx * 8: leafPTE,
        l2PA + l2BlockIdx * 8: blockPTE,
    ]
    let resolvedPage = VPhoneAPGuard.lookupLeaf(va: vaPage, tcr: tcr, ttbr0: 0, ttbr1: l1PA, readU64: { table[$0] })
    try check(resolvedPage?.pa == pagePA + 0x1234 && resolvedPage?.pte == leafPTE)
    let resolvedBlock = VPhoneAPGuard.lookupLeaf(va: vaBlock, tcr: tcr, ttbr0: 0, ttbr1: l1PA, readU64: { table[$0] })
    try check(resolvedBlock?.pa == blockPA + 0x5678 && resolvedBlock?.pte == blockPTE)
    // Out-of-range 41-bit VA must fail translation under T1SZ=25.
    try check(VPhoneAPGuard.translate(va: 0xFFFF_FE00_07BC_1234, tcr: tcr, ttbr0: 0, ttbr1: l1PA, readU64: { table[$0] }) == nil)
}

private func testAPMMIO() throws {
    try rejects("overlapping CPU/CPM banks") {
        _ = try VPhoneAPMMIO(cpuImplBase: 0x2_1005_0000, cpuImplSize: 0x1_0000,
                             cpmImplBase: 0x2_1005_8000, cpmImplSize: 0x1_0000)
    }
    try rejects("undersized CPU bank") {
        _ = try VPhoneAPMMIO(cpuImplBase: 0x2_1005_0000, cpuImplSize: 0x4000,
                             cpmImplBase: 0x2_1020_0000, cpmImplSize: 0x1_0000)
    }
    var mmio = try VPhoneAPMMIO(cpuImplBase: 0x2_1005_0000, cpuImplSize: 0x1_0000,
                                cpmImplBase: 0x2_1020_0000, cpmImplSize: 0x1_0000,
                                uartBase: 0x2_3520_0000, uartSize: 0x4000)
    try check(mmio.hasUART && mmio.uartText == nil)
    // Allowed 8-byte CPU/CPM implementation offsets (+0x5000/+0x5008 and +0x9000/+0x9008).
    try check(mmio.access(ipa: 0x2_1005_5008, width: 8, write: nil) == 0)
    try check(mmio.access(ipa: 0x2_1005_5008, width: 8, write: 0xFFBF_FFFF_FFFF_FFFF) == 0xFFBF_FFFF_FFFF_FFFF)
    try check(mmio.access(ipa: 0x2_1005_5008, width: 8, write: nil) == 0xFFBF_FFFF_FFFF_FFFF)
    try check(mmio.access(ipa: 0x2_1020_9008, width: 8, write: 0xFF5F_FFFF_FFFF_FFFF) == 0xFF5F_FFFF_FFFF_FFFF)
    try check(mmio.access(ipa: 0x2_1020_9000, width: 8, write: 1) == 1)
    // Unmodeled offsets & wrong widths must fail explicitly.
    try check(mmio.access(ipa: 0x2_1005_5010, width: 8, write: nil) == nil)
    try check(mmio.access(ipa: 0x2_1005_5008, width: 4, write: nil) == nil)
    try check(mmio.access(ipa: 0x2_1020_9010, width: 8, write: nil) == nil)
    // Samsung UART TX capture.
    try check(mmio.access(ipa: 0x2_3520_0020, width: 4, write: UInt64(UInt8(ascii: "X"))) == UInt64(UInt8(ascii: "X")))
    try check(mmio.access(ipa: 0x2_3520_0020, width: 1, write: UInt64(UInt8(ascii: "N"))) == UInt64(UInt8(ascii: "N")))
    try check(mmio.uartText == "XN")
}

private func testAPShadow() throws {
    try rejects("unaligned shadow arena") { _ = try VPhoneAPShadow(arenaBase: 0x8_0000_1000) }
    try rejects("undersized shadow arena") { _ = try VPhoneAPShadow(arenaBase: 0x8_0000_0000, arenaSize: 4 * VPhoneAPShadow.pageSize) }

    // SPRR index extraction & permission translation across guarded GL1 vs normal EL1 vs EL0.
    let idx10PTE: UInt64 = 0x8_07BC_0003 | (2 << 6) | (2 << 53) // AP[2:1]=2, {UXN,PXN}=2 -> idx = (2<<2)|2 = 10
    try check(VPhoneAPShadow.sprrIndex(pte: idx10PTE) == 10)
    let sprrEL1: UInt64 = 0x2020_A52A_302A_BAE6
    // idx 0 -> nibble 0x6 (GL1 r-x, EL1 r--)
    let idx0PTE: UInt64 = 0x8_07BC_0003
    let idx0GL1 = VPhoneAPShadow.translateLeaf(idx0PTE, sprr0: 0, sprr1: sprrEL1, guarded: true)
    let idx0EL1 = VPhoneAPShadow.translateLeaf(idx0PTE, sprr0: 0, sprr1: sprrEL1, guarded: false)
    try check((idx0GL1 & (1 << 53)) == 0 && (idx0GL1 & (1 << 11)) != 0) // GL1 RX, nG=1
    try check((idx0EL1 & (1 << 53)) != 0 && (idx0EL1 & (1 << 11)) != 0) // EL1 RO NX, nG=1
    // idx 10 -> nibble 0x5 (EL1 r-x)
    let idx10EL1 = VPhoneAPShadow.translateLeaf(idx10PTE, sprr0: 0, sprr1: sprrEL1, guarded: false)
    try check((idx10EL1 & (1 << 53)) == 0 && (idx10EL1 & (1 << 54)) != 0)
    // EL0 nibble 0x1 (RX) -> AP=3 (EL0 RO), PXN=1, UXN=0
    let el0RX = VPhoneAPShadow.decodeSPRRPermBits(n0: 1, n1: 0, guarded: true)
    try check(el0RX == ((3 << 6) | (1 << 53)))
    // Normal EL1 special nibbles: 7 -> nil, 9 -> --x
    try check(VPhoneAPShadow.decodeSPRRPermBits(n0: 0, n1: 7, guarded: false) == nil)
    try check(VPhoneAPShadow.decodeSPRRPermBits(n0: 0, n1: 9, guarded: false) == ((2 << 6) | (1 << 54)))

    // End-to-end shadow table rebuild, bank alternation, ASID allocation, and deactivate.
    let arenaBase: UInt64 = 0x8_0FC0_0000
    var shadow = try VPhoneAPShadow(arenaBase: arenaBase)
    let tcrA0: UInt64 = (1 << 30) | (25 << 16) | (2 << 14) | 25
    let guestL1: UInt64 = 0x8_0010_0000
    let guestL2: UInt64 = 0x8_0011_0000
    let guestL3: UInt64 = 0x8_0012_0000
    var mem: [UInt64: UInt64] = [
        guestL1 + 7 * 8: guestL2 | 3,
        guestL2 + 0 * 8: guestL3 | 3,
        guestL3 + 0 * 8: idx10PTE,
        guestL2 + 1 * 8: 0x8_0600_0001 | (3 << 6) | (0 << 53), // idx 12 -> nibble 0 -> unmapped
    ]
    let roots1 = try shadow.rebuild(
        guestTTBR0: 0x8_0020_0000, guestTTBR1: guestL1, tcr: tcrA0, sprr0: 0, sprr1: sprrEL1, guarded: false,
        readU64: { mem[$0] }, writeZeroPage: { _ in }, writeU64: { mem[$0] = $1 }
    )
    try check(shadow.active && shadow.rebuilds == 1 && shadow.lastPagesUsed == 3 && shadow.lastLeafCount == 1)
    try check((roots1.ttbr0 >> 48) == 1 && roots1.ttbr1 == arenaBase)
    let roots2 = try shadow.rebuild(
        guestTTBR0: 0x8_0020_0000, guestTTBR1: guestL1, tcr: tcrA0 | (1 << 22), sprr0: 0, sprr1: sprrEL1, guarded: true,
        readU64: { mem[$0] }, writeZeroPage: { _ in }, writeU64: { mem[$0] = $1 }
    )
    try check(shadow.rebuilds == 2 && (roots2.ttbr1 >> 48) == 2 && (roots2.ttbr1 & 0xFFFF_FFFF_C000) > arenaBase)
    let restored = shadow.deactivate()
    try check(!shadow.active && restored?.ttbr0 == 0x8_0020_0000 && restored?.ttbr1 == guestL1)
}
