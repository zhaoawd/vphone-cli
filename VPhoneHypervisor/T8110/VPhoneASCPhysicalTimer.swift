/// Per-vCPU physical timer. The owner provides counter ticks. No
/// interrupt line is selected until the board routing has been verified.
struct VPhoneASCPhysicalTimer {
    private(set) var compare: UInt64?
    private(set) var accessed = false
    private(set) var control: UInt64 = 0

    private func active(now: UInt64) -> Bool {
        guard control & 1 != 0, let compare else { return false }
        return Int64(bitPattern: now &- compare) >= 0
    }

    func pending(now: UInt64) -> Bool { control & 2 == 0 && active(now: now) }

    func read(_ register: VPhoneARM64SysRegister, now: UInt64) -> UInt64? {
        if register.read && register.isPhysicalCounter { return now }
        guard register.read, register.isPhysicalTimer else { return nil }
        switch register.op2 {
        case 0: return compare.map { ($0 &- now) & 0xffffffff }
        case 1: return control | (active(now: now) ? 4 : 0)
        case 2: return compare
        default: return nil
        }
    }

    mutating func write(_ register: VPhoneARM64SysRegister, value: UInt64, now: UInt64) -> Bool {
        guard !register.read, register.isPhysicalTimer else { return false }
        switch register.op2 {
        case 0:
            let delta = Int64(Int32(truncatingIfNeeded: value))
            compare = now &+ UInt64(bitPattern: delta)
        case 1:
            guard value & ~7 == 0, value & 1 == 0 || compare != nil else { return false }
            control = value & 3
        case 2: compare = value
        default: return false
        }
        accessed = true
        return true
    }
}

extension VPhoneARM64SysRegister {
    var isPhysicalCounter: Bool {
        op0 == 3 && op1 == 3 && crn == 14 && crm == 0 && op2 == 1
    }

    var isPhysicalTimer: Bool {
        op0 == 3 && op1 == 3 && crn == 14 && crm == 2 && op2 <= 2
    }
}
