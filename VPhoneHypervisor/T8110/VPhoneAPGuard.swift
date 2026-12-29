import Foundation

/// Pure-Swift ARM64 instruction decoder, 16 KiB guest page-table walker, and
/// GXF/EL2 virtual state machine for unmodified D16AP AP firmware execution.
enum VPhoneAPGuard {
    enum Instruction: Equatable, Sendable {
        case sysReg(VPhoneARM64SysRegister)
        case genter(imm: UInt32)
        case gexit
        case other(UInt32)

        init(word: UInt32) {
            if (word & 0xFFFF_FFE0) == 0x0020_1420 {
                self = .genter(imm: word & 0x1F)
                return
            }
            if word == 0x0020_1400 {
                self = .gexit
                return
            }
            // MRS Xt, sysreg (0xD530_0000) / MSR sysreg, Xt (0xD510_0000)
            if (word & 0xFFD0_0000) == 0xD510_0000 {
                let read = ((word >> 21) & 1) == 1
                let op0 = 2 | ((word >> 19) & 1)
                let op1 = (word >> 16) & 7
                let crn = (word >> 12) & 0xF
                let crm = (word >> 8) & 0xF
                let op2 = (word >> 5) & 7
                let gpr = word & 0x1F
                self = .sysReg(VPhoneARM64SysRegister(op0: op0, op1: op1, op2: op2,
                                                      crn: crn, crm: crm, gpr: gpr, read: read))
                return
            }
            self = .other(word)
        }
    }

    struct Bank: Sendable {
        var sp: UInt64 = 0
        var vbar: UInt64 = 0
        var elr: UInt64 = 0
        var spsr: UInt64 = 0
        var esr: UInt64 = 0
        var far: UInt64 = 0
    }

    /// Walk 16 KiB 3-level guest page tables and return the translated PA and leaf PTE descriptor.
    static func lookupLeaf(va: UInt64, tcr: UInt64, ttbr0: UInt64, ttbr1: UInt64,
                           readU64: (UInt64) -> UInt64?) -> (pa: UInt64, pte: UInt64)? {
        let high = (va & (1 << 55)) != 0
        let tsz: UInt64
        let root: UInt64
        if high {
            // TG1 == 0b01 means 16 KiB granule.
            guard ((tcr >> 30) & 3) == 1 else { return nil }
            tsz = (tcr >> 16) & 0x3F
            root = ttbr1 & 0x0000_FFFF_FFFF_C000
        } else {
            // TG0 == 0b10 means 16 KiB granule.
            guard ((tcr >> 14) & 3) == 2 else { return nil }
            tsz = tcr & 0x3F
            root = ttbr0 & 0x0000_FFFF_FFFF_C000
        }
        guard tsz >= 17 && tsz <= 28, root != 0 else { return nil }
        let vaBits = Int(64 - tsz)
        let upperMask = ~((UInt64(1) << vaBits) - 1)
        if high {
            guard (va & upperMask) == upperMask else { return nil }
        } else {
            guard (va & upperMask) == 0 else { return nil }
        }
        let l1Bits = vaBits - 36
        let l1Mask = (UInt64(1) << l1Bits) - 1
        let l1Index = (va >> 36) & l1Mask
        guard let l1Desc = readU64(root + l1Index * 8), (l1Desc & 3) == 3 else { return nil }
        let l2Table = l1Desc & 0x0000_FFFF_FFFF_C000
        let l2Index = (va >> 25) & 0x7FF
        guard let l2Desc = readU64(l2Table + l2Index * 8) else { return nil }
        if (l2Desc & 3) == 1 {
            // 32 MiB block descriptor.
            return ((l2Desc & 0x0000_FFFF_FE00_0000) | (va & 0x1FF_FFFF), l2Desc)
        }
        guard (l2Desc & 3) == 3 else { return nil }
        let l3Table = l2Desc & 0x0000_FFFF_FFFF_C000
        let l3Index = (va >> 14) & 0x7FF
        guard let l3Desc = readU64(l3Table + l3Index * 8), (l3Desc & 3) == 3 else { return nil }
        return ((l3Desc & 0x0000_FFFF_FFFF_C000) | (va & 0x3FFF), l3Desc)
    }

    /// Translate a 64-bit guest VA through 16 KiB ARM64 page tables (3-level L1->L2->L3).
    /// Supports D16AP's TCR_EL1 (T1SZ=25 / 39-bit TTBR1, T0SZ=17..25 / 39..47-bit TTBR0).
    static func translate(va: UInt64, tcr: UInt64, ttbr0: UInt64, ttbr1: UInt64,
                          readU64: (UInt64) -> UInt64?) -> UInt64? {
        lookupLeaf(va: va, tcr: tcr, ttbr0: ttbr0, ttbr1: ttbr1, readU64: readU64)?.pa
    }
}
