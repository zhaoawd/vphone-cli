import Foundation

/// Per-vCPU Apple Silicon AP system register bank grounded in 24A437 SPTM disassembly.
/// Each feature gate unlocks only the registers observed at or before that boot stage.
struct VPhoneAPSysRegs: Sendable {
    struct Profile: Sendable {
        var apstsReady: Bool?
        var pac = false
        var hid = false
        var counter = false
        var sprrExtended = false
        var el2 = false
        var gxf = false
        var cpuLock = false
        var txmDispatch = false
        var xnuEarly = false
    }

    struct Report: Encodable, Sendable {
        let midr: String?
        let cpacr: String?
        let sctlr: String
        let mair: String
        let apsts: String?
        let apctl: String?
        let pacKeyControl: String?
        let pacKeysWritten: Int?
        let ehid0: String?
        let ehid4: String?
        let ehid10: String?
        let hidAux: String?
        let counterAliasReads: Int?
        let sprrUmask1: String?
        let tpidrEL2: String?
        let hcrEL2: String?
        let gxfConfig: String?
        let gxfEnter: String?
        let gxfAbort: String?
        let vbarGL1: String?
        let tpidrGL1: String?
        let elrGL1: String?
        let spsrGL1: String?
        let apVmsaCtl: String?
        let apSecurityCtl0: String?
        let apSecurityCtl1: String?
        let gxfExtraCtl: String?
        let guestMDSCR: String?
        let cycOvrd: String?
        let amxidrReads: Int?
        let guarded: Bool?
        let genterCount: Int?
        let gexitCount: Int?
        let emulatedEL2Ops: Int?
        let totalSysRegReads: Int?
        let totalSysRegWrites: Int?
        let txmSVCCount: Int?
        let shadowRebuilds: Int?
        let shadowPagesUsed: Int?
        var faultInstruction: String?
        var faultPTE: String?
        var panicMessage: String?
        var uartText: String?
    }

    /// T8110 (A15) Blizzard E-core MIDR_EL1 (implementer 0x61, arch 0xf, part 0x030).
    /// Matches SPTM's `and x13, x12, #0xfff0; cmp x13, #0x300` check at +0x9fb30.
    static let t8110BlizzardMIDR: UInt64 = 0x610f_0300

    let profile: Profile
    private(set) var apstsReads = 0
    private(set) var apctl: UInt64 = 0
    private(set) var apctlWritten = false
    private(set) var pacKeyControl: UInt64 = 0
    private(set) var pacKeyControlWritten = false
    private(set) var kernKey = [UInt64](repeating: 0, count: 2)
    private(set) var vmKeys = [UInt64](repeating: 0, count: 4)
    private(set) var pacKeysWritten = 0
    private(set) var ehid0: UInt64 = 0
    private(set) var ehid0Written = false
    private(set) var ehid4: UInt64 = 0
    private(set) var ehid4Written = false
    private(set) var ehid10: UInt64 = 0
    private(set) var ehid10Written = false
    private(set) var hidAux: UInt64 = 0
    private(set) var hidAuxWritten = false
    private(set) var counterAliasReads = 0

    // Extended SPRR + EL2 + GXF state (24A437 SPTM +0x9fd90..+0xaf47c+)
    private(set) var sprrUmask0: UInt64 = 0
    private(set) var sprrUmask1: UInt64 = 0
    private(set) var sprrUmask1Written = false
    private(set) var tpidrEL2: UInt64 = 0
    private(set) var tpidrEL2Written = false
    private(set) var hcrEL2: UInt64 = 0
    private(set) var hcrEL2Written = false
    private(set) var emulatedEL2Ops = 0

    private(set) var guarded = false
    private(set) var genterCount = 0
    private(set) var gexitCount = 0
    private(set) var gxfConfig: UInt64 = 0
    private(set) var gxfConfigWritten = false
    private(set) var gxfEnter: UInt64 = 0
    private(set) var gxfAbort: UInt64 = 0
    private(set) var gxfVmsaLock: UInt64 = 0
    private(set) var gxfVmsaLockAlt: UInt64 = 0
    private(set) var spGL0: UInt64 = 0
    private(set) var vbarGL1: UInt64 = 0
    private(set) var spsrGL1: UInt64 = 0
    private(set) var aspsrGL1: UInt64 = 0
    private(set) var esrGL1: UInt64 = 0
    private(set) var elrGL1: UInt64 = 0
    private(set) var farGL1: UInt64 = 0
    private(set) var tpidrGL1: UInt64 = 0
    private(set) var gxfDomainCtl = [UInt64](repeating: 0, count: 3)
    // Post-GXF CPU security lock & TXM dispatch registers (24A437 SPTM +0xacda0..+0x96b08)
    private(set) var apVmsaCtl: UInt64 = 0
    private(set) var apVmsaCtlWritten = false
    private(set) var apSecurityCtl0: UInt64 = 0
    private(set) var apSecurityCtl0Written = false
    private(set) var apSecurityCtl1: UInt64 = 0
    private(set) var apSecurityCtl1Written = false
    private(set) var gxfExtraCtl: UInt64 = 0
    private(set) var gxfExtraCtlWritten = false
    private(set) var guestMDSCR: UInt64 = 0
    private(set) var guestMDSCRWritten = false
    private(set) var cycOvrd: UInt64 = 0
    private(set) var cycOvrdWritten = false
    private(set) var amxidrReads = 0
    private(set) var totalReads = 0
    private(set) var totalWrites = 0

    init(_ profile: Profile) {
        self.profile = profile
    }

    mutating func read(_ register: VPhoneARM64SysRegister, now: UInt64) -> UInt64? {
        guard register.read else { return nil }
        // S3_6_C15_C12_4 (APSTS_EL1): SPTM +0x9f77c loops on `(val & 1) == 0`.
        if register.isAPSTS, let ready = profile.apstsReady {
            apstsReads += 1
            return ready ? 1 : 0
        }
        if profile.pac {
            // S3_4_C15_C0_4 (APCTL_EL1): SPTM +0x9f788 RMW sets bits 0 and 4, clears bits 1 and 2 (-> 0x11).
            if register.isAPCTL { return apctl }
            // S3_4_C15_C15_4: SPTM +0x9f7a4 writes 2; runtime saves/clears bit 0/restores across GXF.
            if register.isPACKeyControl { return pacKeyControl }
            if let index = register.kernKeyIndex { return kernKey[index] }
            if let index = register.vmKeyIndex { return vmKeys[index] }
        }
        if profile.hid {
            // S3_0_C15_C4_1 (EHID4_EL1): SPTM +0x9f944 RMW sets bits 11 and 44 on E-core (Aff2 == 0).
            if register.isEHID4 { return ehid4 }
            // S3_0_C15_C0_1 (EHID0_EL1): SPTM +0x9f9c4 RMW sets bit 32 on E-core.
            if register.isEHID0 { return ehid0 }
            // S3_4_C15_C0_3: SPTM +0x9f9d0 RMW clears bit 5 on E-core.
            if register.isHIDAux { return hidAux }
            // S3_0_C15_C10_1 (EHID10_EL1): SPTM +0x9fb38 RMW sets bit 49 when (MIDR & 0xfff0) == 0x300.
            if register.isEHID10 { return ehid10 }
        }
        if profile.counter, register.isAppleCounterAlias {
            // S3_4_C15_C10_6: SPTM +0xcc5ac reads 24 MHz timebase counter (compared against CNTFRQ_EL0).
            counterAliasReads += 1
            return now
        }
        if profile.sprrExtended {
            if register.isSPRRUmask0 { return sprrUmask0 }
            if register.isSPRRUmask1 { return sprrUmask1 }
        }
        if profile.gxf {
            if register.isGXFConfig { return gxfConfig }
            if register.isGXFStatus { return guarded ? 1 : 0 }
            if register.isGXFEnter { return gxfEnter }
            if register.isGXFAbort { return gxfAbort }
            if register.isGXFVMsaLock { return gxfVmsaLock }
            if register.isGXFVMsaLockAlt { return gxfVmsaLockAlt }
            if register.isSPGL0 { return spGL0 }
            if register.isVBARGL1 { return vbarGL1 }
            if register.isSPSRGL1 { return spsrGL1 }
            if register.isASPSRGL1 { return aspsrGL1 }
            if register.isESRGL1 { return esrGL1 }
            if register.isELRGL1 { return elrGL1 }
            if register.isFARGL1 { return farGL1 }
            if register.isTPIDRGL1 { return tpidrGL1 }
            if let idx = register.gxfDomainCtlIndex { return gxfDomainCtl[idx] }
        }
        if profile.cpuLock {
            // S3_4_C15_C1_2: SPTM +0xacda0 writes 0x8000_0000_0000_0010 (1 mrs site in SPTM).
            if register.isAPVMSACtl { return apVmsaCtl }
            // S3_6_C15_C0_5: SPTM +0x96aec saves/clears/restores around TXM GL0 entry.
            if register.isGXFExtraCtl { return gxfExtraCtl }
        }
        if profile.txmDispatch {
            // S2_0_C0_C2_2 (MDSCR_EL1): SPTM +0x96aa0 saves/sets 0x1000/restores across TXM GL0 entry.
            // Virtualizing guest MDSCR_EL1 preserves host DBGBVR/MDE breakpoints on VBAR_GL1.
            if register.isMDSCR { return guestMDSCR }
        }
        if profile.xnuEarly {
            // S3_5_C15_C5_0 (CYC_OVRD_EL1): XNU start_first_cpu +0x40 clears bits [23:20] (ok2pwrdn).
            if register.isCycOvrd { return cycOvrd }
            // S3_6_C15_C2_7 (AMXIDR_EL1): XNU machine_routines_apple.c +0x5f78 probes supported AMX version bits [5:0].
            // T8110 (A15) advertises AMX v2 (bits 0..1 = 0x3; unknown bits [15:6] panic).
            if register.isAMXIDR {
                amxidrReads += 1
                return 0x3
            }
        }
        return nil
    }

    mutating func noteRead() { totalReads += 1 }
    mutating func noteWrite() { totalWrites += 1 }

    mutating func write(_ register: VPhoneARM64SysRegister, value: UInt64) -> Bool {
        guard !register.read else { return false }
        if profile.pac {
            if register.isAPCTL {
                apctl = value
                apctlWritten = true
                return true
            }
            if register.isPACKeyControl {
                pacKeyControl = value
                pacKeyControlWritten = true
                return true
            }
            if let index = register.kernKeyIndex {
                kernKey[index] = value
                pacKeysWritten += 1
                return true
            }
            if let index = register.vmKeyIndex {
                vmKeys[index] = value
                pacKeysWritten += 1
                return true
            }
        }
        if profile.hid {
            if register.isEHID4 {
                ehid4 = value
                ehid4Written = true
                return true
            }
            if register.isEHID0 {
                ehid0 = value
                ehid0Written = true
                return true
            }
            if register.isHIDAux {
                hidAux = value
                hidAuxWritten = true
                return true
            }
            if register.isEHID10 {
                ehid10 = value
                ehid10Written = true
                return true
            }
        }
        if profile.sprrExtended {
            if register.isSPRRUmask0 {
                sprrUmask0 = value
                return true
            }
            if register.isSPRRUmask1 {
                sprrUmask1 = value
                sprrUmask1Written = true
                return true
            }
        }
        if profile.gxf {
            if register.isGXFConfig {
                gxfConfig = value
                gxfConfigWritten = true
                return true
            }
            if register.isGXFEnter {
                gxfEnter = value
                return true
            }
            if register.isGXFAbort {
                gxfAbort = value
                return true
            }
            if register.isGXFVMsaLock {
                gxfVmsaLock = value
                return true
            }
            if register.isGXFVMsaLockAlt {
                gxfVmsaLockAlt = value
                return true
            }
            if register.isSPGL0 {
                spGL0 = value
                return true
            }
            if register.isVBARGL1 {
                vbarGL1 = value
                return true
            }
            if register.isSPSRGL1 {
                spsrGL1 = value
                return true
            }
            if register.isASPSRGL1 {
                aspsrGL1 = value
                return true
            }
            if register.isESRGL1 {
                esrGL1 = value
                return true
            }
            if register.isELRGL1 {
                elrGL1 = value
                return true
            }
            if register.isFARGL1 {
                farGL1 = value
                return true
            }
            if register.isTPIDRGL1 {
                tpidrGL1 = value
                return true
            }
            if let idx = register.gxfDomainCtlIndex {
                gxfDomainCtl[idx] = value
                return true
            }
        }
        if profile.cpuLock {
            if register.isAPVMSACtl {
                apVmsaCtl = value
                apVmsaCtlWritten = true
                return true
            }
            if register.isAPSecurityCtl0 {
                apSecurityCtl0 = value
                apSecurityCtl0Written = true
                return true
            }
            if register.isAPSecurityCtl1 {
                apSecurityCtl1 = value
                apSecurityCtl1Written = true
                return true
            }
            if register.isGXFExtraCtl {
                gxfExtraCtl = value
                gxfExtraCtlWritten = true
                return true
            }
        }
        if profile.txmDispatch {
            if register.isMDSCR {
                guestMDSCR = value
                guestMDSCRWritten = true
                return true
            }
        }
        if profile.xnuEarly {
            if register.isCycOvrd {
                cycOvrd = value
                cycOvrdWritten = true
                return true
            }
        }
        return false
    }

    mutating func readEL2(_ register: VPhoneARM64SysRegister) -> UInt64? {
        guard profile.el2, register.read else { return nil }
        // S3_4_C13_C0_2 (TPIDR_EL2): SPTM +0xd4414 / +0xb0aa8 per-CPU struct pointer.
        if register.isTPIDREL2 {
            emulatedEL2Ops += 1
            return tpidrEL2
        }
        // S3_4_C1_C1_0 (HCR_EL2): SPTM +0x9fe2c toggles bit 20 around TPIDR_GL1 setup.
        if register.isHCREL2 {
            emulatedEL2Ops += 1
            return hcrEL2
        }
        return nil
    }

    mutating func writeEL2(_ register: VPhoneARM64SysRegister, value: UInt64) -> Bool {
        guard profile.el2, !register.read else { return false }
        if register.isTPIDREL2 {
            tpidrEL2 = value
            tpidrEL2Written = true
            emulatedEL2Ops += 1
            return true
        }
        if register.isHCREL2 {
            hcrEL2 = value
            hcrEL2Written = true
            emulatedEL2Ops += 1
            return true
        }
        return false
    }

    mutating func enterGXF(imm: UInt32, returnPC: UInt64, savedCPSR: UInt64) -> UInt64? {
        guard profile.gxf, (gxfConfig & 1) == 1, gxfEnter != 0 else { return nil }
        guarded = true
        genterCount += 1
        elrGL1 = returnPC
        spsrGL1 = savedCPSR
        esrGL1 = (0x16 << 26) | UInt64(imm)
        aspsrGL1 = (aspsrGL1 | 1) & 0xFFFF_FFFF
        return gxfEnter
    }

    mutating func exitGXF() -> (pc: UInt64, cpsr: UInt64)? {
        guard profile.gxf, guarded, elrGL1 != 0 else { return nil }
        guarded = false
        gexitCount += 1
        return (elrGL1, spsrGL1 & 0xFFFF_FFFF & ~(UInt64(1) << 22))
    }

    mutating func captureLowerException(esr: UInt64, elr: UInt64, spsr: UInt64, far: UInt64) {
        esrGL1 = esr
        elrGL1 = elr
        spsrGL1 = spsr
        farGL1 = far
    }

    func report(midr: UInt64?, cpacr: UInt64?, sctlr: UInt64, mair: UInt64,
                txmSVCCount: Int? = nil, shadowRebuilds: Int? = nil, shadowPagesUsed: Int? = nil,
                faultInstruction: UInt32? = nil, faultPTE: UInt64? = nil,
                panicMessage: String? = nil, uartText: String? = nil) -> Report {
        func hex(_ value: UInt64) -> String { "0x" + String(value, radix: 16) }
        return Report(
            midr: midr.map(hex),
            cpacr: cpacr.map(hex),
            sctlr: hex(sctlr),
            mair: hex(mair),
            apsts: apstsReads > 0 ? hex(profile.apstsReady == true ? 1 : 0) : nil,
            apctl: apctlWritten ? hex(apctl) : nil,
            pacKeyControl: pacKeyControlWritten ? hex(pacKeyControl) : nil,
            pacKeysWritten: pacKeysWritten > 0 ? pacKeysWritten : nil,
            ehid0: ehid0Written ? hex(ehid0) : nil,
            ehid4: ehid4Written ? hex(ehid4) : nil,
            ehid10: ehid10Written ? hex(ehid10) : nil,
            hidAux: hidAuxWritten ? hex(hidAux) : nil,
            counterAliasReads: counterAliasReads > 0 ? counterAliasReads : nil,
            sprrUmask1: sprrUmask1Written ? hex(sprrUmask1) : nil,
            tpidrEL2: tpidrEL2Written ? hex(tpidrEL2) : nil,
            hcrEL2: hcrEL2Written ? hex(hcrEL2) : nil,
            gxfConfig: gxfConfigWritten ? hex(gxfConfig) : nil,
            gxfEnter: gxfEnter != 0 ? hex(gxfEnter) : nil,
            gxfAbort: gxfAbort != 0 ? hex(gxfAbort) : nil,
            vbarGL1: vbarGL1 != 0 ? hex(vbarGL1) : nil,
            tpidrGL1: tpidrGL1 != 0 ? hex(tpidrGL1) : nil,
            elrGL1: profile.cpuLock && elrGL1 != 0 ? hex(elrGL1) : nil,
            spsrGL1: profile.cpuLock && spsrGL1 != 0 ? hex(spsrGL1) : nil,
            apVmsaCtl: apVmsaCtlWritten ? hex(apVmsaCtl) : nil,
            apSecurityCtl0: apSecurityCtl0Written ? hex(apSecurityCtl0) : nil,
            apSecurityCtl1: apSecurityCtl1Written ? hex(apSecurityCtl1) : nil,
            gxfExtraCtl: gxfExtraCtlWritten ? hex(gxfExtraCtl) : nil,
            guestMDSCR: guestMDSCRWritten ? hex(guestMDSCR) : nil,
            cycOvrd: cycOvrdWritten ? hex(cycOvrd) : nil,
            amxidrReads: amxidrReads > 0 ? amxidrReads : nil,
            guarded: profile.gxf ? guarded : nil,
            genterCount: genterCount > 0 ? genterCount : nil,
            gexitCount: gexitCount > 0 ? gexitCount : nil,
            emulatedEL2Ops: emulatedEL2Ops > 0 ? emulatedEL2Ops : nil,
            totalSysRegReads: profile.cpuLock ? totalReads : nil,
            totalSysRegWrites: profile.cpuLock ? totalWrites : nil,
            txmSVCCount: txmSVCCount,
            shadowRebuilds: shadowRebuilds,
            shadowPagesUsed: shadowPagesUsed,
            faultInstruction: faultInstruction.map { hex(UInt64($0)) },
            faultPTE: faultPTE.map(hex),
            panicMessage: panicMessage,
            uartText: uartText
        )
    }
}

extension VPhoneARM64SysRegister {
    /// S3_6_C15_C12_4 (APSTS_EL1)
    var isAPSTS: Bool { op0 == 3 && op1 == 6 && crn == 15 && crm == 12 && op2 == 4 }
    /// S3_4_C15_C0_4 (APCTL_EL1)
    var isAPCTL: Bool { op0 == 3 && op1 == 4 && crn == 15 && crm == 0 && op2 == 4 }
    /// S3_4_C15_C15_4 (Apple PAC key control)
    var isPACKeyControl: Bool { op0 == 3 && op1 == 4 && crn == 15 && crm == 15 && op2 == 4 }
    /// S3_4_C15_C1_0..1 (KERNKeyLo/Hi_EL1)
    var kernKeyIndex: Int? {
        guard op0 == 3, op1 == 4, crn == 15, crm == 1, op2 <= 1 else { return nil }
        return Int(op2)
    }
    /// S3_4_C15_C10_0..3 (Apple PAC key bank)
    var vmKeyIndex: Int? {
        guard op0 == 3, op1 == 4, crn == 15, crm == 10, op2 <= 3 else { return nil }
        return Int(op2)
    }
    /// S3_0_C15_C0_1 (EHID0_EL1)
    var isEHID0: Bool { op0 == 3 && op1 == 0 && crn == 15 && crm == 0 && op2 == 1 }
    /// S3_0_C15_C4_1 (EHID4_EL1)
    var isEHID4: Bool { op0 == 3 && op1 == 0 && crn == 15 && crm == 4 && op2 == 1 }
    /// S3_0_C15_C10_1 (EHID10_EL1)
    var isEHID10: Bool { op0 == 3 && op1 == 0 && crn == 15 && crm == 10 && op2 == 1 }
    /// S3_4_C15_C0_3 (Apple E-core HID control)
    var isHIDAux: Bool { op0 == 3 && op1 == 4 && crn == 15 && crm == 0 && op2 == 3 }
    /// S3_4_C15_C10_6 (Apple 24 MHz timebase counter alias)
    var isAppleCounterAlias: Bool { op0 == 3 && op1 == 4 && crn == 15 && crm == 10 && op2 == 6 }
    /// S3_6_C15_C3_0 (SPRR_UMASK0_EL1)
    var isSPRRUmask0: Bool { op0 == 3 && op1 == 6 && crn == 15 && crm == 3 && op2 == 0 }
    /// S3_6_C15_C3_1 (SPRR_UMASK1_EL1)
    var isSPRRUmask1: Bool { op0 == 3 && op1 == 6 && crn == 15 && crm == 3 && op2 == 1 }
    /// S3_4_C13_C0_2 (TPIDR_EL2)
    var isTPIDREL2: Bool { op0 == 3 && op1 == 4 && crn == 13 && crm == 0 && op2 == 2 }
    /// S3_4_C1_C1_0 (HCR_EL2)
    var isHCREL2: Bool { op0 == 3 && op1 == 4 && crn == 1 && crm == 1 && op2 == 0 }
    /// S3_6_C15_C1_2 (GXF_CONFIG_EL1)
    var isGXFConfig: Bool { op0 == 3 && op1 == 6 && crn == 15 && crm == 1 && op2 == 2 }
    /// S3_6_C15_C8_0 (GXF_STATUS_EL1)
    var isGXFStatus: Bool { op0 == 3 && op1 == 6 && crn == 15 && crm == 8 && op2 == 0 }
    /// S3_6_C15_C8_1 (GXF_ENTER_EL1)
    var isGXFEnter: Bool { op0 == 3 && op1 == 6 && crn == 15 && crm == 8 && op2 == 1 }
    /// S3_6_C15_C8_2 (GXF_ABORT_EL1)
    var isGXFAbort: Bool { op0 == 3 && op1 == 6 && crn == 15 && crm == 8 && op2 == 2 }
    /// S3_6_C15_C8_5 (Apple GXF VMSA lock / domain config)
    var isGXFVMsaLock: Bool { op0 == 3 && op1 == 6 && crn == 15 && crm == 8 && op2 == 5 }
    /// S3_1_C15_C8_2 (companion VMSA lock register written beside S3_6_C15_C8_5 at SPTM +0xafbf4)
    var isGXFVMsaLockAlt: Bool { op0 == 3 && op1 == 1 && crn == 15 && crm == 8 && op2 == 2 }
    /// S3_6_C15_C10_0 (SP_GL0)
    var isSPGL0: Bool { op0 == 3 && op1 == 6 && crn == 15 && crm == 10 && op2 == 0 }
    /// S3_6_C15_C10_2 (VBAR_GL1)
    var isVBARGL1: Bool { op0 == 3 && op1 == 6 && crn == 15 && crm == 10 && op2 == 2 }
    /// S3_6_C15_C10_3 (SPSR_GL1)
    var isSPSRGL1: Bool { op0 == 3 && op1 == 6 && crn == 15 && crm == 10 && op2 == 3 }
    /// S3_6_C15_C10_4 (ASPSR_GL1)
    var isASPSRGL1: Bool { op0 == 3 && op1 == 6 && crn == 15 && crm == 10 && op2 == 4 }
    /// S3_6_C15_C10_5 (ESR_GL1)
    var isESRGL1: Bool { op0 == 3 && op1 == 6 && crn == 15 && crm == 10 && op2 == 5 }
    /// S3_6_C15_C10_6 (ELR_GL1)
    var isELRGL1: Bool { op0 == 3 && op1 == 6 && crn == 15 && crm == 10 && op2 == 6 }
    /// S3_6_C15_C10_7 (FAR_GL1)
    var isFARGL1: Bool { op0 == 3 && op1 == 6 && crn == 15 && crm == 10 && op2 == 7 }
    /// S3_6_C15_C11_1 (TPIDR_GL1)
    var isTPIDRGL1: Bool { op0 == 3 && op1 == 6 && crn == 15 && crm == 11 && op2 == 1 }
    /// S3_6_C15_C15_1..3 (Apple GXF domain/lock controls cleared at SPTM +0x9ff60..+0x9ff68)
    var gxfDomainCtlIndex: Int? {
        guard op0 == 3, op1 == 6, crn == 15, crm == 15, (1 ... 3).contains(op2) else { return nil }
        return Int(op2 - 1)
    }
    /// S3_4_C15_C1_2 (Apple AP VMSA/security lock control, SPTM +0xacda0)
    var isAPVMSACtl: Bool { op0 == 3 && op1 == 4 && crn == 15 && crm == 1 && op2 == 2 }
    /// S3_4_C15_C0_5 (Apple AP security control 0, SPTM +0xacdc4)
    var isAPSecurityCtl0: Bool { op0 == 3 && op1 == 4 && crn == 15 && crm == 0 && op2 == 5 }
    /// S3_4_C15_C12_5 (Apple AP security control 1, SPTM +0xacdd4)
    var isAPSecurityCtl1: Bool { op0 == 3 && op1 == 4 && crn == 15 && crm == 12 && op2 == 5 }
    /// S3_6_C15_C0_5 (Apple GXF extra control saved/cleared across GL0 TXM entry, SPTM +0x96aec)
    var isGXFExtraCtl: Bool { op0 == 3 && op1 == 6 && crn == 15 && crm == 0 && op2 == 5 }
    /// S2_0_C0_C2_2 (MDSCR_EL1, trapped by HV debug trap during TXM GL0 dispatch at SPTM +0x96aa0)
    var isMDSCR: Bool { op0 == 2 && op1 == 0 && crn == 0 && crm == 2 && op2 == 2 }
    /// S3_5_C15_C5_0 (CYC_OVRD_EL1, XNU start_first_cpu +0x40 clears ok2pwrdn bits [23:20])
    var isCycOvrd: Bool { op0 == 3 && op1 == 5 && crn == 15 && crm == 5 && op2 == 0 }
    /// S3_6_C15_C2_7 (AMXIDR_EL1, XNU machine_routines_apple.c +0x5f78 AMX feature ID)
    var isAMXIDR: Bool { op0 == 3 && op1 == 6 && crn == 15 && crm == 2 && op2 == 7 }
}
