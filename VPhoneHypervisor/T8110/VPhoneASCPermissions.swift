/// AArch64 ESR_EL2 for a trapped AArch64 system instruction.
struct VPhoneARM64SysRegister: Equatable, Sendable {
    let op0, op1, op2, crn, crm, gpr: UInt32
    let read: Bool
    var name: String { "S\(op0)_\(op1)_C\(crn)_C\(crm)_\(op2)" }

    init(op0: UInt32, op1: UInt32, op2: UInt32, crn: UInt32, crm: UInt32, gpr: UInt32, read: Bool) {
        self.op0 = op0
        self.op1 = op1
        self.op2 = op2
        self.crn = crn
        self.crm = crm
        self.gpr = gpr
        self.read = read
    }

    init?(esr: UInt64) {
        guard esr >> 26 & 63 == 0x18, esr & (1 << 25) != 0 else { return nil }
        let value = UInt32(truncatingIfNeeded: esr)
        op0 = value >> 20 & 3
        op1 = value >> 14 & 7
        op2 = value >> 17 & 7
        crn = value >> 10 & 15
        crm = value >> 1 & 15
        gpr = value >> 5 & 31
        read = value & 1 == 1
    }

    var isPermissionWrite: Bool {
        !read && op0 == 3 && op1 == 6 && crn == 15 && crm == 1 && [0, 5, 6].contains(op2)
    }

    var isPermissionRead: Bool {
        read && op0 == 3 && op1 == 6 && crn == 15 && crm == 1 && [0, 5, 6].contains(op2)
    }

    /// UPERM_SH01...07 and PPERM_SH01...07 occupy adjacent encodings.
    /// Exclude the following EL2 bank and the preceding PMPRR registers.
    var permissionSlot: Int? {
        let value = Int(crm * 8 + op2)
        guard op0 == 3, op1 == 6, crn == 15, (27 ... 40).contains(value) else { return nil }
        return value - 27
    }
}

/// Reference SPRR state for early CPU setup. One instance per vCPU.
/// The probe stops before enabling translations. It never grants a guest
/// mapping based on these observations.
struct VPhoneSPRR {
    private(set) var config: UInt64 = 0
    private(set) var el0: UInt64 = 0
    private(set) var el1: UInt64 = 0
    private(set) var slots = [UInt64?](repeating: nil, count: 14)

    /// Isolated GFX experiment only. Retain the observed configuration
    /// verbatim and conservatively freeze all banks. The effects of bits
    /// 6 and 7 on the physical device have not been established.
    mutating func lockGFX(_ register: VPhoneARM64SysRegister, value: UInt64) throws {
        guard register.isPermissionWrite, register.op2 == 0, config == 1,
              value == 0xf3, slots[7] != nil else {
            throw VPhoneT8110Error("Unexpected GFX permission configuration")
        }
        config = value
    }

    mutating func write(_ register: VPhoneARM64SysRegister, value: UInt64) throws {
        let failure = VPhoneT8110Error("Unsupported or locked SPRR write to \(register.name)")
        if !register.read, let slot = register.permissionSlot {
            let mask: UInt64 = slot < 7 ? 0x11 : 0x21
            guard config & mask == 1 else { throw failure }
            slots[slot] = value
            return
        }
        guard register.isPermissionWrite else { throw failure }
        switch register.op2 {
        case 0:
            guard config & 2 == 0, value & ~0x33 == 0, (value & config & 0x30) == config & 0x30 else { throw failure }
            config = value
        case 5:
            guard config & 0x11 == 1 else { throw failure }
            el0 = value
        case 6:
            guard config & 0x21 == 1 else { throw failure }
            el1 = value
        default: throw failure
        }
    }

    /// Readback of SPRR_CONFIG_EL1 / SPRR_PERM_EL0 / SPRR_PERM_EL1 for AP progression probes.
    /// Verified in 24A437 SPTM +0x9fdd0 (`mrs x1, S3_6_C15_C1_6` compared against 0x2020a52a302abaf5).
    func readAP(_ register: VPhoneARM64SysRegister) -> UInt64? {
        guard register.isPermissionRead else { return nil }
        switch register.op2 {
        case 0: return config
        case 5: return el0
        case 6: return el1
        default: return nil
        }
    }

    /// Extended AP SPRR write semantics grounded in 24A437 SPTM:
    /// +0x9f6c4 (0x1 -> EL1 perm -> 0x0), +0x9fdb0 (0x1 -> EL0 perm -> 0xfb),
    /// inside GL1 +0x9fe90 (EL1 perm -> 0xff lock), and normal-EL1 `zalloc_ro_mut`
    /// (`0xfffffff00a360154`) toggling SPRR_PERM_EL1 index 2 (`0xa <-> 0xb`) when
    /// `allowNormalEL1Perm` is enabled.
    mutating func writeAP(_ register: VPhoneARM64SysRegister, value: UInt64, guarded: Bool,
                          allowNormalEL1Perm: Bool = false) throws {
        let failure = VPhoneT8110Error("Unsupported AP SPRR write to \(register.name)")
        guard register.isPermissionWrite else { throw failure }
        switch register.op2 {
        case 0:
            if config == 0xFF { throw failure }
            if config == 0xFB {
                guard guarded, value == 0xFF else { throw failure }
                config = value
                return
            }
            guard value == 0 || value == 1 || value == 0x33 || value == 0xFB else { throw failure }
            config = value
        case 5:
            guard config & 1 == 1 else { throw failure }
            el0 = value
        case 6:
            guard config & 1 == 1, config != 0xFF || guarded || allowNormalEL1Perm else { throw failure }
            el1 = value
        default: throw failure
        }
    }

    /// EL1/GL1 permission selected by AP[1:0], UXN and PXN in the leaf.
    func permission(pte: UInt64, guarded: Bool) throws -> String {
        guard config & ~0x33 == 0, config & 1 == 1, pte & 3 == 3 else {
            throw VPhoneT8110Error("Unsupported SPRR state or invalid leaf")
        }
        let index = (pte >> 6 & 3) << 2 | (pte >> 53 & 3)
        let entry = Int(el1 >> (index * 4) & 15)
        let modes = ["---", "r-x", "r--", "rw-"]
        if guarded { return modes[entry >> 2] }
        switch entry {
        case 7: return "---"
        case 9: return "--x"
        default: return modes[entry & 3]
        }
    }
}
