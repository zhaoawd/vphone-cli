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

    // A separate optional probe for the two 32-bit controls read by DCP.
    // No counter value is synthesized. Initial values are host profile
    // observations, not known D16AP reset values.
    let initialAON: UInt32?
    private(set) var aon: UInt32?
    private(set) var preLLCFlush: UInt32?
    var ehid10: UInt64? { state[.ehid10] }

    // The idle path stores the guest context address before WFI. Retain
    // it per CPU without dereferencing it or assuming a reset value.
    private let modelIdle: Bool
    private(set) var contextPointer: UInt64?

    init(aon: UInt32? = nil, modelIdle: Bool = false) {
        self.modelIdle = modelIdle
        initialAON = aon
        self.aon = aon
        preLLCFlush = aon == nil ? nil : 0x100
    }

    func read(_ r: VPhoneARM64SysRegister) -> UInt64? {
        if r.read, r.isContextPointer { return contextPointer }
        // Same M1 observation as the tuning profile. No asynchronous
        // hardware error sources are modeled in the idle experiment.
        if r.read, modelIdle, r.isErrorSourceIDs { return 0 }
        if r.read, r.isAONControl { return aon.map(UInt64.init) }
        if r.read, r.isPreLLCFlush { return preLLCFlush.map(UInt64.init) }
        guard r.read, let id = ID(r) else { return nil }
        return state[id]
    }

    mutating func write(_ r: VPhoneARM64SysRegister, value: UInt64) -> Bool {
        if !r.read, modelIdle, r.isContextPointer {
            contextPointer = value
            return true
        }
        if !r.read, r.isAONControl, aon != nil, let word = UInt32(exactly: value) {
            aon = word
            return true
        }
        if !r.read, r.isPreLLCFlush, preLLCFlush != nil, let word = UInt32(exactly: value) {
            preLLCFlush = word
            return true
        }
        guard !r.read, let id = ID(r) else { return false }
        state[id] = value
        return true
    }
}

private extension VPhoneARM64SysRegister {
    var isContextPointer: Bool { op0 == 3 && op1 == 1 && crn == 15 && crm == 0 && op2 == 1 }
    var isErrorSourceIDs: Bool { op0 == 3 && op1 == 5 && crn == 15 && crm == 0 && op2 == 4 }
    var isAONControl: Bool { op0 == 3 && op1 == 7 && crn == 15 && crm == 4 && op2 == 0 }
    var isPreLLCFlush: Bool { op0 == 3 && op1 == 5 && crn == 15 && crm == 7 && op2 == 0 }
}
