func testAPDebugRegisters() throws {
    let oslar = VPhoneARM64SysRegister(esr: 0x6228_07e0)!
    let oslsr = VPhoneARM64SysRegister(esr: 0x6228_07e3)!
    try check(oslar.name == "S2_0_C1_C0_4" && !oslar.read && oslar.gpr == 31)
    try check(oslsr.name == "S2_0_C1_C1_4" && oslsr.read)
    var cpu = VPhoneAPDebug()
    try check(cpu.read(oslsr) == nil && cpu.read(oslar) == nil)
    try check(!cpu.write(oslsr, value: 1) && !cpu.write(oslar, value: 2))
    try check(cpu.write(oslar, value: 0) && cpu.read(oslsr) == 8)
    let set = VPhoneARM64SysRegister(esr: 0x6228_0400)!
    try check(cpu.write(set, value: 1) && cpu.read(oslsr) == 10)
    try check(cpu.read(VPhoneARM64SysRegister(esr: 0x6228_0401)!) == nil)
    try check(!cpu.write(VPhoneARM64SysRegister(esr: 0x6228_0402)!, value: 0))
    try check(!cpu.write(VPhoneARM64SysRegister(esr: 0x6231_bc82)!, value: 0))
    try check(cpu.read(oslsr) == 10)
    let counterRead = VPhoneARM64SysRegister(esr: 0x6231_fc09)!
    let counterWrite = VPhoneARM64SysRegister(esr: 0x6231_fc08)!
    var defaultTuning = VPhoneIcestormTuning()
    let contextStore = VPhoneARM64SysRegister(esr: 0x6232_7c00)!
    let contextLoad = VPhoneARM64SysRegister(esr: 0x6232_7c01)!
    var idle = VPhoneIcestormTuning(aon: 0, modelIdle: true)
    try check(contextStore.name == "S3_1_C15_C0_1")
    try check(!defaultTuning.write(contextStore, value: 1) && idle.read(contextLoad) == nil)
    try check(idle.write(contextStore, value: 0x1_0000_4000) && idle.read(contextLoad) == 0x1_0000_4000)
    try check(idle.read(contextStore) == nil && !idle.write(contextLoad, value: 8))
    try check(!idle.write(VPhoneARM64SysRegister(esr: 0x6232_7c02)!, value: 0))
    try check(idle.read(contextLoad) == 0x1_0000_4000 && defaultTuning.read(contextLoad) == nil)
    let sourceIDs = VPhoneARM64SysRegister(esr: 0x6239_7d01)!
    try check(sourceIDs.name == "S3_5_C15_C0_4" && defaultTuning.read(sourceIDs) == nil)
    try check(idle.read(sourceIDs) == 0 && !idle.write(VPhoneARM64SysRegister(esr: 0x6239_7d00)!, value: 0))
    try check(idle.read(VPhoneARM64SysRegister(esr: 0x6239_7d03)!) == nil)
    try check(defaultTuning.read(counterRead) == nil && !defaultTuning.write(counterWrite, value: 1))
    for initial: UInt32 in [0, 1] {
        var counters = VPhoneIcestormTuning(aon: initial)
        try check(counters.read(counterRead) == UInt64(initial))
        try check(!counters.write(counterRead, value: 2) && counters.read(counterWrite) == nil)
        try check(!counters.write(counterWrite, value: 1 << 32))
        try check(counters.write(counterWrite, value: 0xFFFF_FFFF) && counters.read(counterRead) == 0xFFFF_FFFF)
        try check(counters.read(VPhoneARM64SysRegister(esr: 0x6231_fc0b)!) == nil)
        let flushRead = VPhoneARM64SysRegister(esr: 0x6231_7c0f)!
        let flushWrite = VPhoneARM64SysRegister(esr: 0x6231_7c0e)!
        try check(defaultTuning.read(flushRead) == nil && counters.read(flushRead) == 0x100)
        try check(counters.write(flushWrite, value: 1) && counters.read(flushRead) == 1)
        try check(!counters.write(flushWrite, value: .max) && counters.read(counterRead) == 0xFFFF_FFFF)
    }
}

func testASCRegisters() throws {
    try testASCPhysicalTimer()
    guard let control = VPhoneARM64SysRegister(esr: 0x6231BC82) else { throw TestFailure("Missing SPRR register") }
    try check(control.name == "S3_6_C15_C1_0" && control.gpr == 4 && !control.read)
    try check(VPhoneARM64SysRegister(esr: 0x96000021) == nil)
    var sprr = VPhoneSPRR()
    let el1 = VPhoneARM64SysRegister(esr: 0x6231BC82 | (6 << 17))!
    let el0 = VPhoneARM64SysRegister(esr: 0x6231BC82 | (5 << 17))!
    let firstPrivileged = VPhoneARM64SysRegister(esr: 0x6235bc88)!
    try rejects { try sprr.write(firstPrivileged, value: 1) }
    try rejects { try sprr.write(el1, value: 1) }
    try sprr.write(control, value: 1)
    try sprr.write(el0, value: 0)
    try sprr.write(el1, value: 0xFEDC_BA98_7654_3210)
    try sprr.write(firstPrivileged, value: 0x1234)
    try check(sprr.slots[7] == 0x1234 && sprr.slots[0] == nil)
    var sealed = sprr
    try rejects { try sealed.write(control, value: 0xf3) }
    try rejects { try sealed.lockGFX(control, value: 0x73) }
    try rejects { try sealed.lockGFX(el1, value: 0xf3) }
    try sealed.lockGFX(control, value: 0xf3)
    try check(sealed.config == 0xf3 && sealed.slots == sprr.slots)
    try rejects { try sealed.lockGFX(control, value: 0xf3) }
    for reg in [el0, el1, control, firstPrivileged] {
        try rejects { try sealed.write(reg, value: 0) }
    }
    for combined in 26 ... 41 {
        let crm = UInt64(combined / 8), op2 = UInt64(combined % 8)
        let esr: UInt64 = 0x6231bc00 | (crm << 1) | (op2 << 17)
        let register = VPhoneARM64SysRegister(esr: esr)!
        if (27 ... 40).contains(combined) {
            try check(register.permissionSlot == combined - 27)
            try sprr.write(register, value: UInt64(combined))
            try check(sprr.slots[combined - 27] == UInt64(combined))
        } else {
            try check(register.permissionSlot == nil)
            try rejects { try sprr.write(register, value: 1) }
        }
        try rejects { try sprr.write(VPhoneARM64SysRegister(esr: esr | 1)!, value: 1) }
    }
    try check(sprr.el1 == 0xFEDC_BA98_7654_3210)
    let codes = ["---", "r-x", "r--", "rw-", "---", "r-x", "r--", "---",
                 "---", "--x", "r--", "rw-", "---", "r-x", "r--", "rw-"]
    for idx in 0 ..< 16 {
        let pte = (UInt64(idx & 3) << 53) | (UInt64(idx >> 2) << 6) | 3
        try check(try sprr.permission(pte: pte, guarded: false) == codes[idx])
        try check(try sprr.permission(pte: pte, guarded: true) == codes[idx >> 2])
    }
    try rejects { _ = try sprr.permission(pte: 0, guarded: false) }
    try sprr.write(control, value: 0x33)
    try rejects { try sprr.write(control, value: 0) }
    try rejects { try sprr.write(el1, value: 0) }
    try rejects { try sprr.write(el0, value: 1) }
    try rejects { try sprr.write(firstPrivileged, value: 1) }
    try rejects { try sprr.write(VPhoneARM64SysRegister(esr: 0x6231BC83)!, value: 1) }
    try check(sprr.el1 == 0xFEDC_BA98_7654_3210 && sprr.el0 == 0 && sprr.config == 0x33)
}
