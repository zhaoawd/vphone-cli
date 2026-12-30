import Foundation
import Hypervisor

/// Hardware-breakpoint observer on the active AP EL1 synchronous exception vectors
/// (`VBAR_EL1 + 0x0` for SP0 and `VBAR_EL1 + 0x200` for SPx).
/// Allows unmodified D16AP SPTM binaries to run EL2 sysregs and GXF `genter`/`gexit`
/// instructions on an EL1-only HVF vCPU while stopping immediately on any unexpected
/// synchronous guest exception.
final class VPhoneAPGuardCPU {
    enum Action {
        case resumed
        case stop(reason: String, faultPC: UInt64, faultInstruction: UInt32?, faultPTE: UInt64?,
                  systemRegister: String?, panicMessage: String? = nil)
    }

    private let cpu: hv_vcpu_t
    private let ramBase: UInt64
    private let ramSize: Int
    private let ramPointer: UnsafeRawPointer
    private(set) var armed = false
    private(set) var watchedVBAR: UInt64 = 0
    private(set) var lowerVectorArmed = false
    private(set) var watchedERET: UInt64 = 0
    private(set) var watchedVBARWrite: UInt64 = 0
    private(set) var watchedGenter: UInt64 = 0
    private(set) var watchedVBARRead: UInt64 = 0
    private(set) var txmSVCCount = 0
    private(set) var guestSyncVectorsForwarded = 0
    private var lastForwardedFaultPC: UInt64 = 0
    private var lastForwardedFaultESR: UInt64 = 0
    private var lastForwardedFaultFAR: UInt64 = 0
    let keepShadowOnExit: Bool
    let allowGuestSyncVectors: Bool
    let useShadowCache: Bool
    let sptmReadVBARVA: UInt64?
    var shadow: VPhoneAPShadow?
    private var savedBVR0: UInt64 = 0, savedBCR0: UInt64 = 0
    private var savedBVR1: UInt64 = 0, savedBCR1: UInt64 = 0
    private var savedBVR2: UInt64 = 0, savedBCR2: UInt64 = 0
    private var savedBVR3: UInt64 = 0, savedBCR3: UInt64 = 0
    private var savedMDSCR: UInt64 = 0
    private var lastShadowRefreshFAR: UInt64 = 0
    private var lastShadowRefreshGuarded: Bool?

    /// Saved pre-GXF EL1 exception bank while `guarded == true`.
    private(set) var savedEL1 = VPhoneAPGuard.Bank()
    /// Saved GL1 SP_EL1 while `guarded == false`.
    private(set) var savedGL1SP: UInt64 = 0

    init(cpu: hv_vcpu_t, ramBase: UInt64, ramSize: Int, ramPointer: UnsafeRawPointer,
         shadow: VPhoneAPShadow? = nil, keepShadowOnExit: Bool = false,
         allowGuestSyncVectors: Bool = false, useShadowCache: Bool = false,
         sptmReadVBARVA: UInt64? = nil) {
        self.cpu = cpu
        self.ramBase = ramBase
        self.ramSize = ramSize
        self.ramPointer = ramPointer
        self.shadow = shadow
        self.keepShadowOnExit = keepShadowOnExit
        self.allowGuestSyncVectors = allowGuestSyncVectors
        self.useShadowCache = useShadowCache
        self.sptmReadVBARVA = sptmReadVBARVA
    }

    /// Locate SPTM's unique banked `VBAR_EL1` reader stub (`bti c; mrs x0, VBAR_EL1; ret`)
    /// inside the unmodified SPTM executable segment without hardcoded offsets.
    static func findSPTMReadVBARVA(ramBase: UInt64, ramSize: Int, ramPointer: UnsafeRawPointer,
                                   physical: UInt64, virtual: UInt64?, codeEnd: UInt64) -> UInt64? {
        guard let virtual, codeEnd > physical + 12,
              physical >= ramBase, codeEnd - ramBase <= UInt64(ramSize) else { return nil }
        let start = Int(physical - ramBase)
        let length = Int(codeEnd - physical)
        var matchOffset: Int?
        for offset in stride(from: 0, to: length - 8, by: 4) {
            let w0 = UInt32(littleEndian: ramPointer.loadUnaligned(fromByteOffset: start + offset, as: UInt32.self))
            guard w0 == 0xD503_245F else { continue }
            let w1 = UInt32(littleEndian: ramPointer.loadUnaligned(fromByteOffset: start + offset + 4, as: UInt32.self))
            let w2 = UInt32(littleEndian: ramPointer.loadUnaligned(fromByteOffset: start + offset + 8, as: UInt32.self))
            if w1 == 0xD538_C000 && w2 == 0xD65F_03C0 {
                if matchOffset != nil { return nil }
                matchOffset = offset + 4
            }
        }
        return matchOffset.map { virtual &+ UInt64($0) }
    }

    /// Locate SPTM's unique banked `VBAR_EL1` writer stub (`bti c; msr VBAR_EL1, x0; ret`)
    /// inside the unmodified SPTM executable segment without hardcoded offsets.
    static func findSPTMWriteVBARVA(ramBase: UInt64, ramSize: Int, ramPointer: UnsafeRawPointer,
                                    physical: UInt64, virtual: UInt64?, codeEnd: UInt64) -> UInt64? {
        guard let virtual, codeEnd > physical + 12,
              physical >= ramBase, codeEnd - ramBase <= UInt64(ramSize) else { return nil }
        let start = Int(physical - ramBase)
        let length = Int(codeEnd - physical)
        var matchOffset: Int?
        for offset in stride(from: 0, to: length - 8, by: 4) {
            let w0 = UInt32(littleEndian: ramPointer.loadUnaligned(fromByteOffset: start + offset, as: UInt32.self))
            guard w0 == 0xD503_245F else { continue }
            let w1 = UInt32(littleEndian: ramPointer.loadUnaligned(fromByteOffset: start + offset + 4, as: UInt32.self))
            let w2 = UInt32(littleEndian: ramPointer.loadUnaligned(fromByteOffset: start + offset + 8, as: UInt32.self))
            if w1 == 0xD518_C000 && w2 == 0xD65F_03C0 {
                if matchOffset != nil { return nil }
                matchOffset = offset + 4
            }
        }
        return matchOffset.map { virtual &+ UInt64($0) }
    }

    /// Locate SPTM's unique cold secondary-CPU reset entry (`mov x27, xzr; msr OSLAR_EL1, xzr;
    /// msr DAIFSet, #0xf; mrs x15, MPIDR_EL1`) inside unmodified SPTM without hardcoded offsets.
    static func findSPTMSecondaryEntryPA(ramBase: UInt64, ramSize: Int, ramPointer: UnsafeRawPointer,
                                         physical: UInt64, codeEnd: UInt64) -> UInt64? {
        guard codeEnd > physical + 16,
              physical >= ramBase, codeEnd - ramBase <= UInt64(ramSize) else { return nil }
        let start = Int(physical - ramBase)
        let length = Int(codeEnd - physical)
        var matchOffset: Int?
        for offset in stride(from: 0, to: length - 12, by: 4) {
            let w0 = UInt32(littleEndian: ramPointer.loadUnaligned(fromByteOffset: start + offset, as: UInt32.self))
            guard w0 == 0xAA1F_03FB else { continue }
            let w1 = UInt32(littleEndian: ramPointer.loadUnaligned(fromByteOffset: start + offset + 4, as: UInt32.self))
            let w2 = UInt32(littleEndian: ramPointer.loadUnaligned(fromByteOffset: start + offset + 8, as: UInt32.self))
            let w3 = UInt32(littleEndian: ramPointer.loadUnaligned(fromByteOffset: start + offset + 12, as: UInt32.self))
            if w1 == 0xD510_109F && w2 == 0xD503_4FDF && w3 == 0xD538_00AF {
                if matchOffset != nil { return nil }
                matchOffset = offset
            }
        }
        return matchOffset.map { physical &+ UInt64($0) }
    }

    func armIfNeeded(vbar: UInt64, system: (hv_sys_reg_t) throws -> UInt64) throws {
        guard vbar != 0 else { return }
        if !armed {
            savedBVR0 = try system(HV_SYS_REG_DBGBVR0_EL1)
            savedBCR0 = try system(HV_SYS_REG_DBGBCR0_EL1)
            savedBVR1 = try system(HV_SYS_REG_DBGBVR1_EL1)
            savedBCR1 = try system(HV_SYS_REG_DBGBCR1_EL1)
            savedBVR2 = try system(HV_SYS_REG_DBGBVR2_EL1)
            savedBCR2 = try system(HV_SYS_REG_DBGBCR2_EL1)
            savedBVR3 = try system(HV_SYS_REG_DBGBVR3_EL1)
            savedBCR3 = try system(HV_SYS_REG_DBGBCR3_EL1)
            savedMDSCR = try system(HV_SYS_REG_MDSCR_EL1)
            try requireHV(hv_vcpu_set_trap_debug_exceptions(cpu, true), "trap AP vector debug exits")
            try requireHV(hv_vcpu_set_sys_reg(cpu, HV_SYS_REG_MDSCR_EL1, savedMDSCR | 0xA000), "enable AP vector breakpoints")
            armed = true
        }
        try updateVBAR(vbar)
    }

    func updateVBAR(_ vbar: UInt64) throws {
        guard armed, vbar != 0, vbar != watchedVBAR else { return }
        try requireHV(hv_vcpu_set_sys_reg(cpu, HV_SYS_REG_DBGBVR0_EL1, vbar), "watch AP SP0 sync vector")
        try requireHV(hv_vcpu_set_sys_reg(cpu, HV_SYS_REG_DBGBCR0_EL1, 0x1E3), "arm AP SP0 sync vector")
        try requireHV(hv_vcpu_set_sys_reg(cpu, HV_SYS_REG_DBGBVR1_EL1, vbar + 0x200), "watch AP SPx sync vector")
        try requireHV(hv_vcpu_set_sys_reg(cpu, HV_SYS_REG_DBGBCR1_EL1, 0x1E3), "arm AP SPx sync vector")
        try requireHV(hv_vcpu_set_sys_reg(cpu, HV_SYS_REG_DBGBVR2_EL1, vbar + 0x400), "watch AP lower-EL sync vector")
        try requireHV(hv_vcpu_set_sys_reg(cpu, HV_SYS_REG_DBGBCR2_EL1, 0x1E3), "arm AP lower-EL sync vector")
        lowerVectorArmed = true
        watchedVBAR = vbar
    }

    func setLowerVectorArmed(_ enable: Bool) throws {
        guard armed, lowerVectorArmed != enable else { return }
        try requireHV(hv_vcpu_set_sys_reg(cpu, HV_SYS_REG_DBGBCR2_EL1, enable ? 0x1E3 : 0),
                      enable ? "re-arm AP lower-EL sync vector" : "disarm AP lower-EL sync vector")
        lowerVectorArmed = enable
    }

    func activateShadow(sprr0: UInt64, sprr1: UInt64, guarded: Bool = true, armLowerVector: Bool,
                        system: (hv_sys_reg_t) throws -> UInt64) throws {
        guard var currentShadow = shadow else { return }
        let liveTTBR0 = try system(HV_SYS_REG_TTBR0_EL1)
        let liveTTBR1 = try system(HV_SYS_REG_TTBR1_EL1)
        currentShadow.recordGuestRoots(ttbr0: liveTTBR0, ttbr1: liveTTBR1)
        let tcr = try system(HV_SYS_REG_TCR_EL1)
        let mutableRAM = UnsafeMutableRawPointer(mutating: ramPointer)
        let roots = try currentShadow.rebuildDirect(
            guestTTBR0: currentShadow.guestTTBR0, guestTTBR1: currentShadow.guestTTBR1,
            tcr: tcr, sprr0: sprr0, sprr1: sprr1, guarded: guarded,
            useCache: useShadowCache && !guarded,
            ramBase: ramBase, ramSize: ramSize, ramPointer: mutableRAM
        )
        if guarded { currentShadow.invalidateCache() }
        shadow = currentShadow
        try requireHV(hv_vcpu_set_sys_reg(cpu, HV_SYS_REG_TTBR0_EL1, roots.ttbr0), "switch to shadow ASID")
        try requireHV(hv_vcpu_set_sys_reg(cpu, HV_SYS_REG_TTBR1_EL1, roots.ttbr1), "switch to shadow TTBR1")
        if armLowerVector { try setLowerVectorArmed(true) }
    }

    func deactivateShadow() throws {
        guard var currentShadow = shadow, let roots = currentShadow.deactivate() else { return }
        shadow = currentShadow
        try requireHV(hv_vcpu_set_sys_reg(cpu, HV_SYS_REG_TTBR0_EL1, roots.ttbr0), "restore guest TTBR0")
        try requireHV(hv_vcpu_set_sys_reg(cpu, HV_SYS_REG_TTBR1_EL1, roots.ttbr1), "restore guest TTBR1")
    }

    func ensureDebugEnabled(system: (hv_sys_reg_t) throws -> UInt64) throws {
        guard armed else { return }
        let mdscr = try system(HV_SYS_REG_MDSCR_EL1)
        if (mdscr & 0xA000) != 0xA000 {
            try requireHV(hv_vcpu_set_sys_reg(cpu, HV_SYS_REG_MDSCR_EL1, mdscr | 0xA000), "re-enable AP vector breakpoints")
        }
    }

    func armNextERET(from pc: UInt64, system: (hv_sys_reg_t) throws -> UInt64) throws {
        guard armed, shadow != nil else { return }
        for step in 1 ... 48 {
            let candidate = pc &+ UInt64(step * 4)
            let fetched = try fetchInstruction(va: candidate, system: system)
            if fetched.word == 0xD69F_03E0 {
                if watchedERET != candidate {
                    try requireHV(hv_vcpu_set_sys_reg(cpu, HV_SYS_REG_DBGBVR3_EL1, candidate), "watch AP GL0 eret")
                    try requireHV(hv_vcpu_set_sys_reg(cpu, HV_SYS_REG_DBGBCR3_EL1, 0x1E3), "arm AP GL0 eret")
                    watchedERET = candidate
                    watchedVBARWrite = 0
                    watchedGenter = 0
                    watchedVBARRead = 0
                }
                return
            }
        }
    }

    /// Scan forward from a normal-EL1 entry point (e.g. XNU `start_first_cpu`) for
    /// `msr VBAR_EL1, Xt` (`0xD518_C000`) and watch the immediately following instruction
    /// so `DBGBVR0/1/2_EL1` follow the new exception vector table without binary patching.
    func armNextVBARWrite(from pc: UInt64, system: (hv_sys_reg_t) throws -> UInt64) throws {
        guard armed, keepShadowOnExit else { return }
        for step in 0 ... 48 {
            let candidate = pc &+ UInt64(step * 4)
            let fetched = try fetchInstruction(va: candidate, system: system)
            if let word = fetched.word, (word & 0xFFFF_FFE0) == 0xD518_C000 {
                let after = candidate &+ 4
                if watchedVBARWrite != after {
                    try requireHV(hv_vcpu_set_sys_reg(cpu, HV_SYS_REG_DBGBVR3_EL1, after), "watch AP VBAR_EL1 update")
                    try requireHV(hv_vcpu_set_sys_reg(cpu, HV_SYS_REG_DBGBCR3_EL1, 0x1E3), "arm AP VBAR_EL1 update")
                    watchedVBARWrite = after
                    watchedERET = 0
                    watchedGenter = 0
                    watchedVBARRead = 0
                }
                return
            }
        }
    }

    /// Scan forward from a post-`msr VBAR_EL1` PC for a `genter #imm` instruction (`0x0020_1420`)
    /// so `genter` is intercepted directly before execution even when the newly installed
    /// `VBAR_EL1` page (`BootKC-rx`) is not yet executable until that SPTM call completes.
    func armNextGenter(from pc: UInt64, system: (hv_sys_reg_t) throws -> UInt64) throws {
        guard armed, keepShadowOnExit else { return }
        for step in 0 ... 24 {
            let candidate = pc &+ UInt64(step * 4)
            let fetched = try fetchInstruction(va: candidate, system: system)
            if let word = fetched.word, (word & 0xFFFF_FFE0) == 0x0020_1420 {
                if watchedGenter != candidate {
                    try requireHV(hv_vcpu_set_sys_reg(cpu, HV_SYS_REG_DBGBVR3_EL1, candidate), "watch AP pre-exec genter")
                    try requireHV(hv_vcpu_set_sys_reg(cpu, HV_SYS_REG_DBGBCR3_EL1, 0x1E3), "arm AP pre-exec genter")
                    watchedGenter = candidate
                    watchedERET = 0
                    watchedVBARWrite = 0
                    watchedVBARRead = 0
                }
                return
            }
        }
    }

    /// While running in GL1 with `HV_SYS_REG_VBAR_EL1` temporarily holding `VBAR_GL1`,
    /// watch SPTM's `mrs x0, VBAR_EL1` helper so it reads normal EL1's banked `VBAR_EL1`.
    func armSPTMVBARReadIfNeeded() throws {
        guard armed, keepShadowOnExit, savedEL1.vbar != 0, let target = sptmReadVBARVA else { return }
        if watchedVBARRead != target {
            try requireHV(hv_vcpu_set_sys_reg(cpu, HV_SYS_REG_DBGBVR3_EL1, target), "watch SPTM mrs VBAR_EL1")
            try requireHV(hv_vcpu_set_sys_reg(cpu, HV_SYS_REG_DBGBCR3_EL1, 0x1E3), "arm SPTM mrs VBAR_EL1")
            watchedVBARRead = target
            watchedERET = 0
            watchedVBARWrite = 0
            watchedGenter = 0
        }
    }

    func disarmERET() throws {
        guard watchedERET != 0 || watchedVBARWrite != 0 || watchedGenter != 0 || watchedVBARRead != 0 else { return }
        try requireHV(hv_vcpu_set_sys_reg(cpu, HV_SYS_REG_DBGBCR3_EL1, 0), "disarm AP BVR3")
        watchedERET = 0
        watchedVBARWrite = 0
        watchedGenter = 0
        watchedVBARRead = 0
    }

    func close() throws {
        guard armed else { return }
        try requireHV(hv_vcpu_set_sys_reg(cpu, HV_SYS_REG_DBGBCR3_EL1, savedBCR3), "restore AP BCR3")
        try requireHV(hv_vcpu_set_sys_reg(cpu, HV_SYS_REG_DBGBVR3_EL1, savedBVR3), "restore AP BVR3")
        try requireHV(hv_vcpu_set_sys_reg(cpu, HV_SYS_REG_DBGBCR2_EL1, savedBCR2), "restore AP BCR2")
        try requireHV(hv_vcpu_set_sys_reg(cpu, HV_SYS_REG_DBGBVR2_EL1, savedBVR2), "restore AP BVR2")
        try requireHV(hv_vcpu_set_sys_reg(cpu, HV_SYS_REG_DBGBCR1_EL1, savedBCR1), "restore AP BCR1")
        try requireHV(hv_vcpu_set_sys_reg(cpu, HV_SYS_REG_DBGBVR1_EL1, savedBVR1), "restore AP BVR1")
        try requireHV(hv_vcpu_set_sys_reg(cpu, HV_SYS_REG_DBGBCR0_EL1, savedBCR0), "restore AP BCR0")
        try requireHV(hv_vcpu_set_sys_reg(cpu, HV_SYS_REG_DBGBVR0_EL1, savedBVR0), "restore AP BVR0")
        try requireHV(hv_vcpu_set_sys_reg(cpu, HV_SYS_REG_MDSCR_EL1, savedMDSCR), "restore AP MDSCR")
        try requireHV(hv_vcpu_set_trap_debug_exceptions(cpu, false), "release AP debug trap")
        armed = false
        watchedVBAR = 0
    }

    private func readGuestU64(pa: UInt64) -> UInt64? {
        guard pa >= ramBase, pa.isMultiple(of: 8), pa - ramBase <= UInt64(ramSize - 8) else { return nil }
        let offset = Int(pa - ramBase)
        return UInt64(littleEndian: ramPointer.loadUnaligned(fromByteOffset: offset, as: UInt64.self))
    }

    private func readGuestU32(pa: UInt64) -> UInt32? {
        guard pa >= ramBase, pa.isMultiple(of: 4), pa - ramBase <= UInt64(ramSize - 4) else { return nil }
        let offset = Int(pa - ramBase)
        return UInt32(littleEndian: ramPointer.loadUnaligned(fromByteOffset: offset, as: UInt32.self))
    }

    private func readGuestCString(va: UInt64, maxLength: Int = 256,
                                  system: (hv_sys_reg_t) throws -> UInt64) throws -> String? {
        guard va != 0 else { return nil }
        let mmu = try (system(HV_SYS_REG_SCTLR_EL1) & 1) != 0
        guard mmu else { return nil }
        let tcr = try system(HV_SYS_REG_TCR_EL1)
        let ttbr0 = try system(HV_SYS_REG_TTBR0_EL1)
        let ttbr1 = try system(HV_SYS_REG_TTBR1_EL1)
        var bytes = [UInt8]()
        bytes.reserveCapacity(maxLength)
        for i in 0 ..< maxLength {
            guard let pa = VPhoneAPGuard.translate(va: va &+ UInt64(i), tcr: tcr, ttbr0: ttbr0, ttbr1: ttbr1,
                                                   readU64: { self.readGuestU64(pa: $0) }),
                  pa >= ramBase, pa - ramBase < UInt64(ramSize) else { break }
            let b = ramPointer.load(fromByteOffset: Int(pa - ramBase), as: UInt8.self)
            if b == 0 { break }
            bytes.append(b)
        }
        guard !bytes.isEmpty else { return nil }
        return String(decoding: bytes, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func fetchInstruction(va: UInt64, system: (hv_sys_reg_t) throws -> UInt64) throws -> (word: UInt32?, pte: UInt64?) {
        let mmu = try (system(HV_SYS_REG_SCTLR_EL1) & 1) != 0
        if mmu {
            let tcr = try system(HV_SYS_REG_TCR_EL1)
            let ttbr0 = try system(HV_SYS_REG_TTBR0_EL1)
            let ttbr1 = try system(HV_SYS_REG_TTBR1_EL1)
            guard let leaf = VPhoneAPGuard.lookupLeaf(va: va, tcr: tcr, ttbr0: ttbr0, ttbr1: ttbr1,
                                                      readU64: { self.readGuestU64(pa: $0) }) else {
                return (nil, nil)
            }
            return (readGuestU32(pa: leaf.pa), leaf.pte)
        }
        return (readGuestU32(pa: va), nil)
    }

    func handleBreakpoint(pc: UInt64, sysRegs: inout VPhoneAPSysRegs, sprrEL0: UInt64, sprrEL1: UInt64,
                          reads: inout [String], writes: inout [String],
                          system: (hv_sys_reg_t) throws -> UInt64) throws -> Action {
        if armed, watchedERET != 0, pc == watchedERET {
            // Exact GL1 -> GL0 ERET boundary: SPTM has completed all GL1 writes.
            // Switch to nG=1 GL0 shadow TTBR1 with fresh ASID, arm VBAR_GL1+0x400, and execute ERET.
            try disarmERET()
            try activateShadow(sprr0: sprrEL0, sprr1: sprrEL1, guarded: true, armLowerVector: true, system: system)
            try requireHV(hv_vcpu_set_reg(cpu, HV_REG_CPSR, sysRegs.spsrGL1 & 0xFFFF_FFFF), "enter GL0 via ERET")
            try requireHV(hv_vcpu_set_reg(cpu, HV_REG_PC, sysRegs.elrGL1), "branch to GL0 ELR_GL1")
            lastShadowRefreshFAR = 0
            lastShadowRefreshGuarded = nil
            return .resumed
        }
        if armed, watchedVBARWrite != 0, pc == watchedVBARWrite {
            // Guest just executed `msr VBAR_EL1, Xt` in normal EL1: move vector breakpoints
            // onto the newly installed VBAR_EL1 and watch an imminent `genter` in case
            // the new vector page (`BootKC-rx`) is still NX until that SPTM call finishes.
            try disarmERET()
            let newVBAR = try system(HV_SYS_REG_VBAR_EL1)
            try updateVBAR(newVBAR)
            try armNextGenter(from: pc, system: system)
            return .resumed
        }
        if armed, watchedVBARRead != 0, pc == watchedVBARRead, sysRegs.guarded {
            // Emulate banked `mrs x0, VBAR_EL1` inside GL1 returning normal EL1's saved VBAR_EL1.
            try requireHV(hv_vcpu_set_reg(cpu, HV_REG_X0, savedEL1.vbar), "return banked EL1 VBAR_EL1")
            try requireHV(hv_vcpu_set_reg(cpu, HV_REG_PC, pc + 4), "advance past SPTM mrs VBAR_EL1")
            return .resumed
        }
        if armed, watchedGenter != 0, pc == watchedGenter {
            try disarmERET()
            let fetched = try fetchInstruction(va: pc, system: system)
            guard let word = fetched.word, case let .genter(imm) = VPhoneAPGuard.Instruction(word: word) else {
                return .stop(reason: "guestVector", faultPC: pc, faultInstruction: fetched.word,
                             faultPTE: fetched.pte, systemRegister: nil)
            }
            var liveCPSR: UInt64 = 0
            try requireHV(hv_vcpu_get_reg(cpu, HV_REG_CPSR, &liveCPSR), "read pre-genter CPSR")
            guard sysRegs.profile.gxf, !sysRegs.guarded,
                  let enterTarget = sysRegs.enterGXF(imm: imm, returnPC: pc + 4, savedCPSR: liveCPSR) else {
                return .stop(reason: "guestVector", faultPC: pc, faultInstruction: word,
                             faultPTE: fetched.pte, systemRegister: nil)
            }
            savedEL1 = try VPhoneAPGuard.Bank(
                sp: system(HV_SYS_REG_SP_EL1),
                vbar: system(HV_SYS_REG_VBAR_EL1),
                elr: system(HV_SYS_REG_ELR_EL1),
                spsr: system(HV_SYS_REG_SPSR_EL1),
                esr: system(HV_SYS_REG_ESR_EL1),
                far: system(HV_SYS_REG_FAR_EL1)
            )
            try requireHV(hv_vcpu_set_sys_reg(cpu, HV_SYS_REG_SP_EL1, savedGL1SP), "load GL1 SP_EL1")
            if sysRegs.vbarGL1 != 0 {
                try requireHV(hv_vcpu_set_sys_reg(cpu, HV_SYS_REG_VBAR_EL1, sysRegs.vbarGL1), "activate VBAR_GL1")
                try updateVBAR(sysRegs.vbarGL1)
            }
            if shadow?.active == true {
                try activateShadow(sprr0: 0, sprr1: sprrEL1, guarded: true, armLowerVector: false, system: system)
            }
            try armSPTMVBARReadIfNeeded()
            lastShadowRefreshFAR = 0
            lastShadowRefreshGuarded = nil
            try requireHV(hv_vcpu_set_sys_reg(cpu, HV_SYS_REG_ESR_EL1, 0), "clear ESR on direct genter")
            try requireHV(hv_vcpu_set_sys_reg(cpu, HV_SYS_REG_ELR_EL1, 0), "clear ELR on direct genter")
            try requireHV(hv_vcpu_set_reg(cpu, HV_REG_CPSR, 0x3C5), "enter GL1 EL1h")
            try requireHV(hv_vcpu_set_reg(cpu, HV_REG_PC, enterTarget), "branch to GXF_ENTER_EL1")
            return .resumed
        }
        guard armed, pc == watchedVBAR || pc == watchedVBAR + 0x200 || pc == watchedVBAR + 0x400 else {
            return .stop(reason: "unexpectedDebugExit", faultPC: pc, faultInstruction: nil, faultPTE: nil, systemRegister: nil)
        }
        let esr = try system(HV_SYS_REG_ESR_EL1)
        let elr = try system(HV_SYS_REG_ELR_EL1)
        let spsr = try system(HV_SYS_REG_SPSR_EL1)
        let ec = (esr >> 26) & 0x3F
        let fetched = try fetchInstruction(va: elr, system: system)
        if pc == watchedVBAR + 0x400 {
            if shadow != nil, sysRegs.guarded, ec == 0x15 {
                // GL0 (TXM) SVC into SPTM: capture *_GL1 exception state, switch to nG=1 GL1 shadow
                // (so SPTM has full GL1 RW and never pollutes the global nG=0 TLB), disarm
                // VBAR_GL1+0x400 breakpoint so SPTM's handler executes natively.
                let far = try system(HV_SYS_REG_FAR_EL1)
                sysRegs.captureLowerException(esr: esr, elr: elr, spsr: spsr, far: far)
                try activateShadow(sprr0: 0, sprr1: sprrEL1, guarded: true, armLowerVector: false, system: system)
                try setLowerVectorArmed(false)
                txmSVCCount += 1
                lastShadowRefreshFAR = 0
                lastShadowRefreshGuarded = nil
                return .resumed
            }
            let far = try system(HV_SYS_REG_FAR_EL1)
            let faultVA = (ec == 0x24 || ec == 0x25) ? far : elr
            let faultLeaf = try fetchInstruction(va: faultVA, system: system)
            return .stop(reason: "guestLowerVector", faultPC: elr, faultInstruction: fetched.word,
                         faultPTE: faultLeaf.pte, systemRegister: nil)
        }
        if (ec == 0x25 || ec == 0x21), shadow?.active == true, (sysRegs.guarded || keepShadowOnExit) {
            // If SPTM mapped a fresh page into guest TTBR1 while our shadow was active,
            // rebuild the shadow table once for this (FAR, guarded) pair and retry cleanly.
            let far = try system(HV_SYS_REG_FAR_EL1)
            if far != lastShadowRefreshFAR || lastShadowRefreshGuarded != sysRegs.guarded {
                lastShadowRefreshFAR = far
                lastShadowRefreshGuarded = sysRegs.guarded
                shadow?.invalidateCache()
                try activateShadow(sprr0: 0, sprr1: sprrEL1, guarded: sysRegs.guarded,
                                   armLowerVector: false, system: system)
                try requireHV(hv_vcpu_set_reg(cpu, HV_REG_CPSR, spsr), "restore CPSR after shadow refresh")
                try requireHV(hv_vcpu_set_sys_reg(cpu, HV_SYS_REG_ESR_EL1, 0), "clear ESR after shadow refresh")
                if sysRegs.guarded {
                    try requireHV(hv_vcpu_set_sys_reg(cpu, HV_SYS_REG_ELR_EL1, sysRegs.elrGL1), "preserve GL1 ELR")
                    try requireHV(hv_vcpu_set_sys_reg(cpu, HV_SYS_REG_SPSR_EL1, sysRegs.spsrGL1), "preserve GL1 SPSR")
                } else {
                    try requireHV(hv_vcpu_set_sys_reg(cpu, HV_SYS_REG_ELR_EL1, 0), "clear ELR after normal shadow refresh")
                }
                try requireHV(hv_vcpu_set_reg(cpu, HV_REG_PC, elr), "retry instruction after shadow refresh")
                return .resumed
            }
        }
        if allowGuestSyncVectors, !sysRegs.guarded, ec != 0x00,
           let vecWord = try fetchInstruction(va: pc, system: system).word,
           (vecWord & 0xFC00_0000) == 0x1400_0000 {
            let imm26 = Int64(Int32(bitPattern: vecWord << 6) >> 6)
            let targetPC = UInt64(bitPattern: Int64(bitPattern: pc) &+ (imm26 * 4))
            lastShadowRefreshFAR = 0
            lastShadowRefreshGuarded = nil
            lastForwardedFaultPC = elr
            lastForwardedFaultESR = esr
            lastForwardedFaultFAR = try system(HV_SYS_REG_FAR_EL1)
            guestSyncVectorsForwarded += 1
            try requireHV(hv_vcpu_set_reg(cpu, HV_REG_PC, targetPC), "forward guest sync vector")
            return .resumed
        }
        guard ec == 0x00, let word = fetched.word else {
            let far = try system(HV_SYS_REG_FAR_EL1)
            let faultVA = (ec == 0x24 || ec == 0x25) ? far : elr
            let faultLeaf = try fetchInstruction(va: faultVA, system: system)
            return .stop(reason: "guestVector", faultPC: elr, faultInstruction: fetched.word,
                         faultPTE: faultLeaf.pte, systemRegister: nil)
        }
        switch VPhoneAPGuard.Instruction(word: word) {
        case let .sysReg(register):
            let operand = hv_reg_t(rawValue: HV_REG_X0.rawValue + register.gpr)
            if register.read {
                guard let value = sysRegs.readEL2(register) else {
                    return .stop(reason: "guestVector", faultPC: elr, faultInstruction: word,
                                 faultPTE: fetched.pte, systemRegister: register.name)
                }
                if register.gpr != 31 {
                    try requireHV(hv_vcpu_set_reg(cpu, operand, value), "return emulated EL2 register")
                }
                reads.append(register.name)
            } else {
                var value: UInt64 = 0
                if register.gpr != 31 {
                    try requireHV(hv_vcpu_get_reg(cpu, operand, &value), "read emulated EL2 operand")
                }
                guard sysRegs.writeEL2(register, value: value) else {
                    return .stop(reason: "guestVector", faultPC: elr, faultInstruction: word,
                                 faultPTE: fetched.pte, systemRegister: register.name)
                }
                writes.append(register.name)
            }
            try requireHV(hv_vcpu_set_reg(cpu, HV_REG_CPSR, spsr), "restore pre-UNDEF CPSR")
            try requireHV(hv_vcpu_set_sys_reg(cpu, HV_SYS_REG_ESR_EL1, 0), "clear emulated UNDEF ESR")
            if sysRegs.guarded {
                try requireHV(hv_vcpu_set_sys_reg(cpu, HV_SYS_REG_ELR_EL1, sysRegs.elrGL1), "preserve GL1 ELR_EL1")
                try requireHV(hv_vcpu_set_sys_reg(cpu, HV_SYS_REG_SPSR_EL1, sysRegs.spsrGL1), "preserve GL1 SPSR_EL1")
            } else {
                try requireHV(hv_vcpu_set_sys_reg(cpu, HV_SYS_REG_ELR_EL1, 0), "clear emulated UNDEF ELR")
            }
            try requireHV(hv_vcpu_set_reg(cpu, HV_REG_PC, elr + 4), "advance past emulated EL2 instruction")
            return .resumed

        case let .genter(imm):
            guard sysRegs.profile.gxf, !sysRegs.guarded, let enterTarget = sysRegs.enterGXF(imm: imm, returnPC: elr + 4, savedCPSR: spsr) else {
                return .stop(reason: "guestVector", faultPC: elr, faultInstruction: word,
                             faultPTE: fetched.pte, systemRegister: nil)
            }
            // Save normal EL1 bank (clearing the synthetic UNDEF ESR/ELR that trapped genter).
            savedEL1 = try VPhoneAPGuard.Bank(
                sp: system(HV_SYS_REG_SP_EL1),
                vbar: system(HV_SYS_REG_VBAR_EL1),
                elr: 0,
                spsr: 0,
                esr: 0,
                far: system(HV_SYS_REG_FAR_EL1)
            )
            try requireHV(hv_vcpu_set_sys_reg(cpu, HV_SYS_REG_SP_EL1, savedGL1SP), "load GL1 SP_EL1")
            if sysRegs.vbarGL1 != 0 {
                try requireHV(hv_vcpu_set_sys_reg(cpu, HV_SYS_REG_VBAR_EL1, sysRegs.vbarGL1), "activate VBAR_GL1")
                try updateVBAR(sysRegs.vbarGL1)
            }
            if shadow?.active == true {
                try activateShadow(sprr0: 0, sprr1: sprrEL1, guarded: true, armLowerVector: false, system: system)
            }
            try armSPTMVBARReadIfNeeded()
            lastShadowRefreshFAR = 0
            lastShadowRefreshGuarded = nil
            try requireHV(hv_vcpu_set_sys_reg(cpu, HV_SYS_REG_ESR_EL1, 0), "clear UNDEF ESR on genter")
            try requireHV(hv_vcpu_set_sys_reg(cpu, HV_SYS_REG_ELR_EL1, 0), "clear UNDEF ELR on genter")
            try requireHV(hv_vcpu_set_reg(cpu, HV_REG_CPSR, 0x3C5), "enter GL1 EL1h")
            try requireHV(hv_vcpu_set_reg(cpu, HV_REG_PC, enterTarget), "branch to GXF_ENTER_EL1")
            return .resumed

        case .gexit:
            guard sysRegs.profile.gxf, sysRegs.guarded, let exit = sysRegs.exitGXF() else {
                return .stop(reason: "guestVector", faultPC: elr, faultInstruction: word,
                             faultPTE: fetched.pte, systemRegister: nil)
            }
            if keepShadowOnExit, shadow != nil {
                shadow?.invalidateCache()
                try activateShadow(sprr0: 0, sprr1: sprrEL1, guarded: false, armLowerVector: false, system: system)
            } else {
                try deactivateShadow()
            }
            try disarmERET()
            try setLowerVectorArmed(true)
            savedGL1SP = try system(HV_SYS_REG_SP_EL1)
            try requireHV(hv_vcpu_set_sys_reg(cpu, HV_SYS_REG_SP_EL1, savedEL1.sp), "restore EL1 SP_EL1")
            try requireHV(hv_vcpu_set_sys_reg(cpu, HV_SYS_REG_VBAR_EL1, savedEL1.vbar), "restore EL1 VBAR_EL1")
            try requireHV(hv_vcpu_set_sys_reg(cpu, HV_SYS_REG_ELR_EL1, savedEL1.elr), "restore EL1 ELR_EL1")
            try requireHV(hv_vcpu_set_sys_reg(cpu, HV_SYS_REG_SPSR_EL1, savedEL1.spsr), "restore EL1 SPSR_EL1")
            try requireHV(hv_vcpu_set_sys_reg(cpu, HV_SYS_REG_ESR_EL1, savedEL1.esr), "restore EL1 ESR_EL1")
            try requireHV(hv_vcpu_set_sys_reg(cpu, HV_SYS_REG_FAR_EL1, savedEL1.far), "restore EL1 FAR_EL1")
            if savedEL1.vbar != 0 { try updateVBAR(savedEL1.vbar) }
            if keepShadowOnExit { try armNextVBARWrite(from: exit.pc, system: system) }
            lastShadowRefreshFAR = 0
            lastShadowRefreshGuarded = nil
            try requireHV(hv_vcpu_set_reg(cpu, HV_REG_CPSR, exit.cpsr), "restore pre-genter CPSR")
            try requireHV(hv_vcpu_set_reg(cpu, HV_REG_PC, exit.pc), "return from gexit")
            return .resumed

        case .other:
            var panicMessage: String?
            if word == 0xE7FF_DEFF {
                var x1: UInt64 = 0, x2: UInt64 = 0, x7: UInt64 = 0
                try requireHV(hv_vcpu_get_reg(cpu, HV_REG_X1, &x1), "read XNU panic message")
                try requireHV(hv_vcpu_get_reg(cpu, HV_REG_X2, &x2), "read XNU panic string")
                try requireHV(hv_vcpu_get_reg(cpu, HV_REG_X7, &x7), "read XNU panic caller")
                let str = try readGuestCString(va: x2, system: system) ?? readGuestCString(va: x1, system: system)
                if let str, !str.isEmpty {
                    var summary = x7 != 0 ? "\(str) [caller=0x\(String(x7, radix: 16))]" : str
                    if str.hasPrefix("%s at pc "), lastForwardedFaultPC != 0 {
                        summary += " [faultPC=0x\(String(lastForwardedFaultPC, radix: 16)), esr=0x\(String(lastForwardedFaultESR, radix: 16)), far=0x\(String(lastForwardedFaultFAR, radix: 16))]"
                    }
                    panicMessage = summary
                }
            }
            return .stop(reason: "guestVector", faultPC: elr, faultInstruction: word,
                         faultPTE: fetched.pte, systemRegister: nil, panicMessage: panicMessage)
        }
    }
}
