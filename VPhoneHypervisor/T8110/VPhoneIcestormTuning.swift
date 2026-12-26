/// Five R/W tuning registers observed on an M1 Icestorm after m1n1
/// initialization. See Research/Host/t8110.md. This profile models local
/// readback only. It neither accesses host registers nor models the
/// microarchitectural effect of the flags.
struct VPhoneIcestormTuning {
    private enum ID {
        case ehid3, ehid4, ehid10, hid8, ehid20

        init?(_ r: VPhoneARM64SysRegister) {
            guard r.op0 == 3, r.op1 == 0, r.crn == 15 else { return nil }
            switch (r.crm, r.op2) {
            case (3, 1): self = .ehid3
            case (4, 1): self = .ehid4
            case (10, 1): self = .ehid10
            case (8, 0): self = .hid8
            case (1, 2): self = .ehid20
            default: return nil
            }
        }
    }

    private var state: [ID: UInt64] = [
        .ehid3: 0x2030001fe0, .ehid4: 0x100000000800, .ehid10: 0x3000528002788,
        .hid8: 0x381c109438000135, .ehid20: 0x618100,
    ]

    func read(_ r: VPhoneARM64SysRegister) -> UInt64? {
        guard r.read, let id = ID(r) else { return nil }
        return state[id]
    }

    mutating func write(_ r: VPhoneARM64SysRegister, value: UInt64) -> Bool {
        guard !r.read, let id = ID(r) else { return false }
        state[id] = value
        return true
    }
}
