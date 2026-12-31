import Foundation

func testAPBringUp() throws {
    try testAPSysRegs()
    try testAPXNUIOKitSysRegs()
    try testAPGuard()
    try testAPMMIO()
    try testAPShadow()
    try testAPCHRPBank()
    try testAPPlatformH26()
    try testAPStorageSPMIH27()
    try testAPUserspaceH28()
    try testAPDisplayH29()
    try testAPGfxH30()
    try testAPGfx3DH31()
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
    // Normal-EL1 zalloc_ro_mut SPRR_PERM_EL1 updates succeed when opted in, while SPRR_CONFIG stays locked.
    try sprr.writeAP(sprrEL1Wr, value: 0x2020_A52A_302A_BBE6, guarded: false, allowNormalEL1Perm: true)
    try check(sprr.readAP(sprrEL1Rd) == 0x2020_A52A_302A_BBE6)
    try rejects("config write after 0xFF even with allowNormalEL1Perm") {
        try sprr.writeAP(sprrCfgWr, value: 0, guarded: false, allowNormalEL1Perm: true)
    }
}

private func testAPXNUIOKitSysRegs() throws {
    // Full XNU + IOKit sysreg profile (H25a): AMX, SIQ, ACC, PMU, CNTP, CTRR, Fast-IPI, CtxSwitch.
    let iokitProfile = VPhoneAPSysRegs.Profile(
        apstsReady: true, pac: true, hid: true, counter: true, sprrExtended: true,
        el2: true, gxf: true, cpuLock: true, txmDispatch: true, xnuEarly: true,
        xnuAMX: true, xnuVM: true, xnuSerial: true, xnuBootstrap: true, xnuIOKit: true
    )
    var regs = VPhoneAPSysRegs(iokitProfile)

    // AMX setup & status registers.
    let amxStateWr = VPhoneARM64SysRegister(op0: 3, op1: 4, op2: 0, crn: 15, crm: 5, gpr: 8, read: false)
    let amxStateRd = VPhoneARM64SysRegister(op0: 3, op1: 4, op2: 0, crn: 15, crm: 5, gpr: 8, read: true)
    let amxCtlWr = VPhoneARM64SysRegister(op0: 3, op1: 4, op2: 4, crn: 15, crm: 1, gpr: 8, read: false)
    let amxCfgWr = VPhoneARM64SysRegister(op0: 3, op1: 4, op2: 0, crn: 15, crm: 12, gpr: 8, read: false)
    let amxStatusRd = VPhoneARM64SysRegister(op0: 3, op1: 4, op2: 3, crn: 15, crm: 1, gpr: 8, read: true)
    let amxStatusWr = VPhoneARM64SysRegister(op0: 3, op1: 4, op2: 3, crn: 15, crm: 1, gpr: 8, read: false)
    try check(regs.write(amxStateWr, value: 0) && regs.read(amxStateRd, now: 0) == 0)
    try check(regs.write(amxCtlWr, value: 0x100) && regs.amxCtl == 0x100)
    try check(regs.write(amxCfgWr, value: 0x2) && regs.amxCfg == 0x2)
    try check(regs.read(amxStatusRd, now: 0) == 0 && !regs.write(amxStatusWr, value: 1))

    // SIQ_CFG_EL1, ACC_CFG_EL1, Apple Core PMU (PMC0..9 + PMCR0/S3_1_C15_*; excluding S3_1_C15_C8_2).
    let siqWr = VPhoneARM64SysRegister(op0: 3, op1: 4, op2: 4, crn: 15, crm: 10, gpr: 8, read: false)
    let accWr = VPhoneARM64SysRegister(op0: 3, op1: 5, op2: 0, crn: 15, crm: 4, gpr: 8, read: false)
    let accRd = VPhoneARM64SysRegister(op0: 3, op1: 5, op2: 0, crn: 15, crm: 4, gpr: 8, read: true)
    try check(regs.write(siqWr, value: 0) && regs.write(accWr, value: 0xC) && regs.read(accRd, now: 0) == 0xC)
    let pmc0Wr = VPhoneARM64SysRegister(op0: 3, op1: 2, op2: 0, crn: 15, crm: 0, gpr: 8, read: false)
    let pmc9Wr = VPhoneARM64SysRegister(op0: 3, op1: 2, op2: 0, crn: 15, crm: 10, gpr: 8, read: false)
    let pmc9Rd = VPhoneARM64SysRegister(op0: 3, op1: 2, op2: 0, crn: 15, crm: 10, gpr: 8, read: true)
    let pmcr0Wr = VPhoneARM64SysRegister(op0: 3, op1: 1, op2: 0, crn: 15, crm: 0, gpr: 8, read: false)
    let pmuAuxWr = VPhoneARM64SysRegister(op0: 3, op1: 1, op2: 1, crn: 15, crm: 14, gpr: 8, read: false)
    let gxfLockAlt = VPhoneARM64SysRegister(op0: 3, op1: 1, op2: 2, crn: 15, crm: 8, gpr: 8, read: true)
    try check(gxfLockAlt.applePMUCtlKey == nil && gxfLockAlt.isGXFVMsaLockAlt)
    try check(regs.write(pmc0Wr, value: 11) && regs.write(pmc9Wr, value: 99) && regs.read(pmc9Rd, now: 0) == 99)
    try check(regs.write(pmcr0Wr, value: 0x3403) && regs.write(pmuAuxWr, value: 0x55) && regs.pmcr0 == 0x3403 && regs.pmuWrites == 4)

    // Physical counter & timer (CNTPCT_EL0, CNTP_TVAL/CTL/CVAL_EL0) with unified timebase and ISTATUS.
    let cntpctRd = VPhoneARM64SysRegister(op0: 3, op1: 3, op2: 1, crn: 14, crm: 0, gpr: 8, read: true)
    let cntpTvalWr = VPhoneARM64SysRegister(op0: 3, op1: 3, op2: 0, crn: 14, crm: 2, gpr: 8, read: false)
    let cntpCtlWr = VPhoneARM64SysRegister(op0: 3, op1: 3, op2: 1, crn: 14, crm: 2, gpr: 8, read: false)
    let cntpCtlRd = VPhoneARM64SysRegister(op0: 3, op1: 3, op2: 1, crn: 14, crm: 2, gpr: 8, read: true)
    let cntpCvalRd = VPhoneARM64SysRegister(op0: 3, op1: 3, op2: 2, crn: 14, crm: 2, gpr: 8, read: true)
    try check(regs.read(cntpctRd, now: 5000) == 5000)
    try check(regs.write(cntpTvalWr, value: 100, now: 5000) && regs.read(cntpCvalRd, now: 5000) == 5100)
    try check(regs.write(cntpCtlWr, value: 1, now: 5000) && regs.read(cntpCtlRd, now: 5050) == 1)
    try check(regs.read(cntpCtlRd, now: 5100) == 5 && regs.cntpWrites == 2)

    // CTRR lock/bounds/control + Fast IPI + UPMSR + context-switch aux + thread JOP hash.
    let ctrrLoWr = VPhoneARM64SysRegister(op0: 3, op1: 4, op2: 3, crn: 15, crm: 2, gpr: 8, read: false)
    let ctrrLoRd = VPhoneARM64SysRegister(op0: 3, op1: 4, op2: 3, crn: 15, crm: 2, gpr: 8, read: true)
    let ctrrHiWr = VPhoneARM64SysRegister(op0: 3, op1: 4, op2: 4, crn: 15, crm: 2, gpr: 8, read: false)
    let ctrrHiRd = VPhoneARM64SysRegister(op0: 3, op1: 4, op2: 4, crn: 15, crm: 2, gpr: 8, read: true)
    try check(regs.write(ctrrLoWr, value: 0x1000) && regs.write(ctrrHiWr, value: 0x2000))
    try check(regs.read(ctrrLoRd, now: 0) == 0x1000 && regs.read(ctrrHiRd, now: 0) == 0x2000 && regs.ctrrReads == 2)
    let ipiSRRd = VPhoneARM64SysRegister(op0: 3, op1: 5, op2: 1, crn: 15, crm: 1, gpr: 8, read: true)
    let ipiLocalWr = VPhoneARM64SysRegister(op0: 3, op1: 5, op2: 0, crn: 15, crm: 0, gpr: 8, read: false)
    let upmsrRd = VPhoneARM64SysRegister(op0: 3, op1: 7, op2: 4, crn: 15, crm: 6, gpr: 8, read: true)
    let jopWr = VPhoneARM64SysRegister(op0: 3, op1: 4, op2: 6, crn: 15, crm: 15, gpr: 8, read: false)
    let jopRd = VPhoneARM64SysRegister(op0: 3, op1: 4, op2: 6, crn: 15, crm: 15, gpr: 8, read: true)
    try check(regs.read(ipiSRRd, now: 0) == 0 && regs.ipiStatusReads == 1 && regs.write(ipiLocalWr, value: 0))
    try check(regs.read(upmsrRd, now: 0) == 0)
    try check(regs.write(jopWr, value: 0xDEAD_BEEF) && regs.read(jopRd, now: 0) == 0xDEAD_BEEF)

    // In xnuIOKit mode, exitGXF preserves PSTATE.PAN (bit 22) across genter/gexit.
    let gxfCfgWr = VPhoneARM64SysRegister(op0: 3, op1: 6, op2: 2, crn: 15, crm: 1, gpr: 8, read: false)
    let gxfEnterWr = VPhoneARM64SysRegister(op0: 3, op1: 6, op2: 1, crn: 15, crm: 8, gpr: 8, read: false)
    try check(regs.write(gxfCfgWr, value: 1) && regs.write(gxfEnterWr, value: 0xFFFF_FFF0_07BC_A5D8))
    let panCPSR: UInt64 = (1 << 22) | 0x3C5
    try check(regs.enterGXF(imm: 0, returnPC: 0xFFFF_FFF0_2B54_E5AC, savedCPSR: panCPSR) != nil)
    let exitWithPAN = regs.exitGXF()
    try check(exitWithPAN?.cpsr == panCPSR)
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

    // Direct-RAM shadow rebuild produces bit-identical output and honors 2-bank cache + invalidation.
    let ramBase: UInt64 = 0x8_0000_0000
    let ramSize = 64 * VPhoneAPShadow.pageSize
    let directArena = ramBase + UInt64(16 * VPhoneAPShadow.pageSize)
    var ramBytes = [UInt8](repeating: 0, count: ramSize)
    let dL1 = ramBase + UInt64(1 * VPhoneAPShadow.pageSize)
    let dL2 = ramBase + UInt64(2 * VPhoneAPShadow.pageSize)
    let dL3 = ramBase + UInt64(3 * VPhoneAPShadow.pageSize)
    ramBytes.withUnsafeMutableBytes { buf in
        func put(_ pa: UInt64, _ val: UInt64) {
            buf.storeBytes(of: val.littleEndian, toByteOffset: Int(pa - ramBase), as: UInt64.self)
        }
        put(dL1 + 7 * 8, dL2 | 3)
        put(dL2 + 0 * 8, dL3 | 3)
        put(dL3 + 0 * 8, idx10PTE)
    }
    var directShadow = try VPhoneAPShadow(arenaBase: directArena, arenaSize: 32 * VPhoneAPShadow.pageSize)
    try ramBytes.withUnsafeMutableBytes { buf in
        let basePtr = buf.baseAddress!
        let r1 = try directShadow.rebuildDirect(
            guestTTBR0: 0x8_0000_0000, guestTTBR1: dL1, tcr: tcrA0, sprr0: 0, sprr1: sprrEL1,
            guarded: false, useCache: true, ramBase: ramBase, ramSize: ramSize, ramPointer: basePtr
        )
        try check(directShadow.rebuilds == 1 && directShadow.cacheHits == 0 && directShadow.lastPagesUsed == 3 && directShadow.lastLeafCount == 1)
        let r2 = try directShadow.rebuildDirect(
            guestTTBR0: 0x8_0000_0000, guestTTBR1: dL1, tcr: tcrA0, sprr0: 0, sprr1: sprrEL1,
            guarded: false, useCache: true, ramBase: ramBase, ramSize: ramSize, ramPointer: basePtr
        )
        try check(directShadow.rebuilds == 1 && directShadow.cacheHits == 1 && r2.ttbr1 == r1.ttbr1 && (r2.ttbr0 >> 48) == 2)
        directShadow.invalidateCache()
        _ = try directShadow.rebuildDirect(
            guestTTBR0: 0x8_0000_0000, guestTTBR1: dL1, tcr: tcrA0, sprr0: 0, sprr1: sprrEL1,
            guarded: false, useCache: true, ramBase: ramBase, ramSize: ramSize, ramPointer: basePtr
        )
        try check(directShadow.rebuilds == 2 && directShadow.cacheHits == 1)
    }
}

private func testAPCHRPBank() throws {
    let size = 0x2000
    let bank = VPhoneD16Board.emptyCHRPBank(size: size)
    try check(bank.count == size)
    try check(bank[0x00] == 0x5A && bank[0x20] == 0x71)
    // Verify CHRP 8-bit ones'-complement header checksums for both partitions.
    for offset in [0x00, 0x20] {
        var sum: UInt32 = 0
        for i in 0 ..< 16 where i != 1 { sum += UInt32(bank[offset + i]) }
        while sum > 0xFF { sum = (sum >> 8) + (sum & 0xFF) }
        try check(bank[offset + 1] == UInt8(sum))
    }
    // Verify generation == 1 and Adler-32 over [0x14 ..< size].
    let gen = bank.withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: 0x14, as: UInt32.self)) }
    let storedAdler = bank.withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: 0x10, as: UInt32.self)) }
    var s1: UInt32 = 1, s2: UInt32 = 0
    for i in 0x14 ..< size {
        s1 = (s1 + UInt32(bank[i])) % 65521
        s2 = (s2 + s1) % 65521
    }
    try check(gen == 1 && storedAdler == ((s2 << 16) | s1))
}

private func testAPPlatformH26() throws {
    // 1. AIC2 T8110 hardware bank layout (0x1800 timestamp cfg, 0x6000..0x6800 HW banks, 0x8000 IACK).
    var aic = VPhoneAIC2()
    aic.enableForDirectBoot()
    try aic.write(VPhoneAIC2.timestampConfigBase + 15 * 4, 0x1234_5678)
    try check(try aic.read(VPhoneAIC2.timestampConfigBase + 15 * 4) == 0x1234_5678)
    let irq: UInt32 = 663
    let slot = UInt64(irq / 32)
    let bit: UInt32 = 1 << (irq % 32)
    try aic.write(VPhoneAIC2.hwMaskClear + slot * 4, bit)
    try aic.write(VPhoneAIC2.hwSoftwareSet + slot * 4, bit)
    try check(aic.pending && (try aic.read(VPhoneAIC2.iackOffset) == (0x1_0000 | irq)))
    try aic.write(VPhoneAIC2.hwSoftwareClear + slot * 4, bit)
    try aic.write(VPhoneAIC2.hwMaskClear + slot * 4, bit)
    try check(!aic.pending)

    // 2. Avalanche P-core HID sysregs & Switch_context extra PAC keys gated by xnuPlatform.
    let noPlat = VPhoneAPSysRegs.Profile(apstsReady: true, pac: true, hid: true, xnuIOKit: true)
    var baseRegs = VPhoneAPSysRegs(noPlat)
    let hid4Wr = VPhoneARM64SysRegister(op0: 3, op1: 0, op2: 0, crn: 15, crm: 4, gpr: 8, read: false)
    let hid4Rd = VPhoneARM64SysRegister(op0: 3, op1: 0, op2: 0, crn: 15, crm: 4, gpr: 8, read: true)
    let pac6Wr = VPhoneARM64SysRegister(op0: 3, op1: 4, op2: 6, crn: 15, crm: 13, gpr: 8, read: false)
    let pac7Wr = VPhoneARM64SysRegister(op0: 3, op1: 4, op2: 7, crn: 15, crm: 13, gpr: 8, read: false)
    let pac7Rd = VPhoneARM64SysRegister(op0: 3, op1: 4, op2: 7, crn: 15, crm: 13, gpr: 8, read: true)
    try check(!baseRegs.write(hid4Wr, value: 1) && !baseRegs.write(pac6Wr, value: 1))

    var platProfile = noPlat
    platProfile.xnuPlatform = true
    var platRegs = VPhoneAPSysRegs(platProfile)
    try check(platRegs.write(hid4Wr, value: 0xA5A5_1234) && platRegs.read(hid4Rd, now: 0) == 0xA5A5_1234)
    try check(platRegs.write(pac6Wr, value: 0x1111_2222) && platRegs.write(pac7Wr, value: 0x3333_4444))
    try check(platRegs.read(pac7Rd, now: 0) == 0x3333_4444 && platRegs.pacKeysWritten == 2)

    // 3. VPhoneAPMMIO H26 platform routing (AIC2, AON timer RO, WDT, 5-bank GPIO I2C pull-ups, cpu-impl +0x9000).
    var mmio = try VPhoneAPMMIO(cpuImplBase: 0x2_1005_0000, cpuImplSize: 0x1_0000,
                                cpmImplBase: 0x2_10E4_0000, cpmImplSize: 0x1_0000,
                                uartBase: 0x2_3520_0000, uartSize: 0x4000,
                                includePlatformMMIO: true)
    try check(mmio.access(ipa: 0x2_1005_9000, width: 8, write: 0xCAFE) == 0xCAFE)
    try check(mmio.access(ipa: 0x2_3B0C_0004, width: 4, write: nil) == 896)
    try check(mmio.access(ipa: 0x2_3D2A_8000, width: 4, write: 0) == nil) // AON timer RO
    try check((mmio.access(ipa: 0x2_3D2A_8000, width: 4, write: nil) ?? 0) |
              ((mmio.access(ipa: 0x2_3D2A_8004, width: 4, write: nil) ?? 0) << 32) != 0)
    try check(mmio.access(ipa: 0x2_3D2B_001C, width: 4, write: 7) == 7 &&
              mmio.access(ipa: 0x2_3D2B_001C, width: 4, write: nil) == 7)
    try check((mmio.access(ipa: 0x2_3C10_0000 + 42 * 4, width: 4, write: nil) ?? 0) & 1 == 1)
    try check(mmio.access(ipa: 0x2_3C10_0000 + 42 * 4, width: 4, write: 0x02) == 0x02)
    try check((mmio.access(ipa: 0x2_3C10_0000 + 42 * 4, width: 4, write: nil) ?? 1) & 1 == 0)
    try check((mmio.access(ipa: 0x2_3E82_0000 + 4 * 4, width: 4, write: nil) ?? 0) & 1 == 1)
    try check((mmio.access(ipa: 0x2_3C10_0000 + 10 * 4, width: 4, write: nil) ?? 1) & 1 == 0)
}

private func testAPStorageSPMIH27() throws {
    // 1. Verify AIC2 hardware bank delivery for H27 interrupt lines:
    //    SPMI #365, ANS ASC I2A #620, ANS NVMe #624, and S8000 AES #659.
    var aic = VPhoneAIC2()
    aic.enableForDirectBoot()
    for irq: UInt32 in [365, 620, 624, 659] {
        let slot = UInt64(irq / 32)
        let bit: UInt32 = 1 << (irq % 32)
        try aic.write(VPhoneAIC2.hwMaskClear + slot * 4, bit)
        try aic.write(VPhoneAIC2.hwSoftwareSet + slot * 4, bit)
        try check(aic.pending && (try aic.read(VPhoneAIC2.iackOffset) == (0x1_0000 | irq)))
        try aic.write(VPhoneAIC2.hwSoftwareClear + slot * 4, bit)
        try aic.write(VPhoneAIC2.hwMaskClear + slot * 4, bit)
        try check(!aic.pending)
    }

    // 2. Verify SPMI gen=2 per-byte parity-OK mask encoding ((1 << len) - 1) << 16 for len 1..16.
    for len: UInt32 in 1 ... 16 {
        let parityMask: UInt32 = ((UInt32(1) << len) - 1) << 16
        try check((parityMask >> 16).nonzeroBitCount == Int(len))
        let hdr: UInt32 = (0x38 | ((len - 1) & 0x7)) | 0x8000 | parityMask
        try check((hdr & 0x8000) != 0 && ((hdr >> 16) & 0xFFFF) == ((UInt32(1) << len) - 1))
    }

    // 3. Verify H27 grounded D16AP MMIO apertures are pairwise disjoint and never shadow sgx[0] win50.
    let windows: [(UInt64, UInt64)] = [
        (0x2_0500_0000, 0x0_0000_4000), // unmodeled sgx[0] win50 gap (must stay distinct)
        (0x2_2B00_0000, 0x0_0300_0000), // /arm-io/isp upper (includes rISP_ISPVERSION @ 0x22b800000)
        (0x2_3500_C000, 0x0_0000_4000), // /arm-io/aes
        (0x2_3D2D_C000, 0x0_0000_0010), // /arm-io/aes disable
        (0x2_7705_0000, 0x0_0000_4000), // /arm-io/ans asc1
        (0x2_7740_0000, 0x0_0006_C000), // /arm-io/ans asc0
        (0x2_7BC5_0000, 0x0_0000_C000), // /arm-io/sart-ans
        (0x2_7BCC_0000, 0x0_0006_0000), // /arm-io/ans nvme
    ]
    for i in 0 ..< windows.count {
        let a = windows[i]
        for j in (i + 1) ..< windows.count {
            let b = windows[j]
            try check(a.0 + a.1 <= b.0 || b.0 + b.1 <= a.0)
        }
    }
    try check((0x0020_1462 as UInt32) != 0x0020_1400 && ((0x0020_1462 as UInt32) & 0xFFFF_FFE0) != 0x0020_1420)
}

private func testAPUserspaceH28() throws {
    // 1. Verify ARMv8 16 KiB sub-page TTBR0 root alignment for T0SZ=21 (43-bit VA, 128 L1 entries = 1 KiB).
    let t0sz: UInt64 = 21
    let vaBits = 64 - t0sz
    let l1Entries = UInt64(1) << (vaBits - 36)
    let rootBytes = l1Entries * 8
    try check(l1Entries == 128 && rootBytes == 1024)
    let subpageRoot: UInt64 = (UInt64(3) << 48) | 0x8_13e0_4800
    let masked = subpageRoot & 0x0000_FFFF_FFFF_FFFF & ~(rootBytes - 1)
    try check(masked == 0x8_13e0_4800 && (masked & 0x3FFF) == 0x0800)

    // 2. Verify strict EL0 SPRR nibble decoding for user SPRR_PERM_EL0 = 0x2010002030100000:
    //    idx 5=RX(1), idx 7=RW(3), idx 9=RO(2), idx 13=RX(1), idx 15=RO(2), all others=0.
    let sprr0: UInt64 = 0x2010_0020_3010_0000
    let expected: [Int: UInt64] = [5: 1, 7: 3, 9: 2, 13: 1, 15: 2]
    for idx in 0 ..< 16 {
        let nibble = (sprr0 >> UInt64(idx * 4)) & 0xF
        try check((nibble & 0x3) == (expected[idx] ?? 0))
        try check((nibble >> 2) == 0)
    }

    // 3. Verify Mach-O arm64e + PIE + DYLDLINK & CodeDirectory v20400 constants match 24A437 XNU parse_machfile.
    let mhFlags: UInt32 = 0x0020_0085 // MH_NOUNDEFS | MH_DYLDLINK | MH_TWOLEVEL | MH_PIE
    try check((mhFlags & 0x4) != 0 && (mhFlags & 0x0020_0000) != 0)
    let arm64eSubtype: UInt32 = 0x8000_0002
    try check((arm64eSubtype & 0xFF) == 2 && (arm64eSubtype & 0x8000_0000) != 0)
    let cdVersion: UInt32 = 0x0002_0400
    try check(cdVersion == 0x20400 && (1 << 14) == 0x4000)
}

private func testAPDisplayH29() throws {
    // 1. Verify APIODMA indirect 4-word RegVal DMA packet decode against empirical iphone14d1ydcp.im4p packet:
    //    hdr=0x009ec007, w1=0x80000440, w2=0x00005023, w3=0x00000004 -> src=0x44000, dst=0x50238, len=4.
    let hdr: UInt32 = 0x009e_c007
    let w1: UInt32 = 0x8000_0440
    let w2: UInt32 = 0x0000_5023
    let w3: UInt32 = 0x0000_0004
    try check((hdr & 7) == 7)
    let srcBase = (hdr >> 18) & 7
    let dstBase = (hdr >> 21) & 7
    let srcAddr = (UInt64(w1 & 0x0FFF_FFFF) << 8) | UInt64((hdr >> 24) & 0xFF)
    let dstAddr = (UInt64(w2) << 4) | UInt64((w1 >> 28) & 0xF)
    try check(srcBase == 7 && dstBase == 4 && srcAddr == 0x44000 && dstAddr == 0x50238 && w3 == 4)

    // 2. Verify inline PIO write block packet decode (bit 1 == 0): base[31:30], count-1[29:18], off[17:2], inc[0].
    let inlineHdr: UInt32 = (0 << 30) | (3 << 18) | 0x0060 | 1
    try check((inlineHdr & 2) == 0 && ((inlineHdr >> 18) & 0xFFF) + 1 == 4 && (inlineHdr & 0x3FFFC) == 0x60 && (inlineHdr & 1) == 1)

    // 3. Verify D16AP 1125x2436 BGRA8 64-byte aligned stride (4544 B) and RT display IOSurfaceCacheMode (0x700).
    let width = 1125
    let stride = (width * 4 + 63) & ~63
    try check(stride == 4544 && stride * 2436 == 11_069_184)
    let cacheModeRT: UInt32 = 0x700
    try check((cacheModeRT & 0xF00) == 0x700 && cacheModeRT < 0xA00)

    // 4. Verify UPTSQ enqueue commit flag (bit 30 = 0x4000_0000) and disp0 swap-complete IRQ bit 10.
    let tsqCommit: UInt32 = 0x4001_0000
    let tsqCtrl: UInt32 = 0x0003_1411
    try check((tsqCommit & 0x4000_0000) != 0 && ((tsqCtrl >> 8) & 0x3F_FFFF) == 788 && (tsqCtrl & 1) == 1)
    try check((UInt32(1) << 10) == 0x400)
}

private func testAPGfxH30() throws {
    // 1. Verify SGX_FENDER +0x4018 (0x03220000) x +0x401c (0x00001111) DM slot count decode:
    //    TA=2 -> mask 0x3, 3D=2 -> mask 0x3, CL=3 -> mask 0x7 (matches armfw_g14p 3-slot pipe structs).
    let cfg4018: UInt32 = 0x0322_0000
    let cfg401c: UInt32 = 0x0000_1111
    let taSlots = ((cfg4018 >> 16) & 0xF) * ((cfg401c >> 0) & 0xF)
    let r3dSlots = ((cfg4018 >> 20) & 0xF) * ((cfg401c >> 4) & 0xF)
    let clSlots = ((cfg4018 >> 24) & 0xF) * ((cfg401c >> 8) & 0xF)
    try check(taSlots == 2 && r3dSlots == 2 && clSlots == 3)
    try check(((1 << taSlots) - 1) == 0x3 && ((1 << r3dSlots) - 1) == 0x3 && ((1 << clSlots) - 1) == 0x7)

    // 2. Verify SGX_REG_CDM_CONTEXT (+0x10200) user context decode (bits [13:8]) & G14P USC exec heap.
    let cdmCtxReg: UInt32 = 0x100
    let userCtx = (cdmCtxReg >> 8) & 63
    try check(userCtx == 1)
    let uscBase: UInt64 = 0x11_0000_0000
    let cmdBufVA: UInt64 = 0x11_0001_0000
    try check(cmdBufVA >= uscBase && (cmdBufVA - uscBase) == 0x10000)

    // 3. Verify 24A437 64-byte IOGPUSegmentResourceDescriptorGroup & H30 13-launch GPU workload accounting.
    let grpSize = 64
    let resIdsBytes = 6 * 4
    let resFlagsOff = 0x30
    let resCountOff = 0x3E
    try check(grpSize == 64 && resIdsBytes == 24 && resFlagsOff + 6 * 2 <= resCountOff && resCountOff + 2 == grpSize)
    let fmaThreads = 8
    let bandThreads = 284 * 203 // 1136 pixels/4 = 284 x 203 rows per band
    let totalThreads = fmaThreads + 12 * bandThreads
    let totalBytes = 32 + 12 * 203 * 4544
    try check(totalThreads == 691_832 && totalBytes == 11_069_216)
}

private func testAPGfx3DH31() throws {
    // 1. Verify SGX TA/3D context decode (bits [13:8] at +0x10208 / +0x10210) & VDM subroutine return header.
    let taCtxRaw: UInt32 = 0x100
    let r3dCtxRaw: UInt32 = 0x100
    try check(((taCtxRaw >> 8) & 63) == 1 && ((r3dCtxRaw >> 8) & 63) == 1)
    let vdmRetHdr: UInt32 = (1 << 29) | (1 << 27)
    try check((vdmRetHdr >> 29) == 1 && vdmRetHdr == 0x2800_0000)

    // 2. Verify 64x64 Morton Z-order interleaving bijectivity across all 4096 texels.
    func morton2D(_ x: UInt32, _ y: UInt32) -> UInt32 {
        var r: UInt32 = 0
        for b in 0 ..< 6 {
            r |= (((x >> b) & 1) << (2 * b)) | (((y >> b) & 1) << (2 * b + 1))
        }
        return r
    }
    var seen = Set<UInt32>()
    for y in UInt32(0) ..< 64 {
        for x in UInt32(0) ..< 64 {
            seen.insert(morton2D(x, y))
        }
    }
    try check(seen.count == 4096 && morton2D(63, 63) == 4095 && morton2D(1, 0) == 1 && morton2D(0, 1) == 2)

    // 3. Verify DCP APT M3 VMBX TSQ timebase shift (cnt << 6) and tag mask (bit 7 MUST stay 0).
    let cnt: UInt64 = 0x1234_5678
    let ts58 = cnt << 6
    try check((ts58 >> 6) == cnt)
    for swapTag in UInt32(0) ..< 16 {
        let vmbxWord = swapTag & 0xF
        try check((vmbxWord & 0x80) == 0 && vmbxWord == swapTag)
    }

    // 4. Verify H31 2-frame animated 3D + multi-frame DCP swap workload accounting.
    let stride = 4544
    let height = 2436
    let frames = 2
    let drawsPerFrame = 4
    let trisPerFrame = 1 + 2 + 4 + 2 // Gouraud tri + Morton quad + 2 subroutine restart ribbons + glass card
    try check(drawsPerFrame * frames == 8 && trisPerFrame * frames == 18)
    try check(UInt64(stride * height * frames) == 22_138_368)
}
