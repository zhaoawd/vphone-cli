/// Per-vCPU Arm OS lock state. The lab has no external debug interface.
/// Leave the reset state unknown until the guest writes OSLAR_EL1.
struct VPhoneAPDebug {
    private(set) var locked: Bool?

    mutating func write(_ register: VPhoneARM64SysRegister, value: UInt64) -> Bool {
        guard !register.read, matches(register), register.crm == 0, value <= 1 else { return false }
        locked = value != 0
        return true
    }

    func read(_ register: VPhoneARM64SysRegister) -> UInt64? {
        guard register.read, matches(register), register.crm == 1, let locked else { return nil }
        // OSLSR_EL1: OSLM[1:0] = 10, nTT = 0, OSLK = bit[1].
        return 8 | (locked ? 2 : 0)
    }

    private func matches(_ register: VPhoneARM64SysRegister) -> Bool {
        register.op0 == 2 && register.op1 == 0 && register.crn == 1 && register.op2 == 4
    }
}
