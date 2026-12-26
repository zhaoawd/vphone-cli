func testASCPhysicalTimer() throws {
    var timer = VPhoneASCPhysicalTimer()
    let write = VPhoneARM64SysRegister(esr: 0x6232f904)!
    let read = VPhoneARM64SysRegister(esr: 0x6232f905)!
    let counter = VPhoneARM64SysRegister(esr: 0x6232f901)!
    let invalid = VPhoneARM64SysRegister(esr: 0x6232f900)!
    try check(timer.read(counter, now: 0x1_FFFF_FFFF) == 0x1_FFFF_FFFF)
    try check(timer.read(counter, now: .max) == .max)
    try check(!timer.write(invalid, value: 1, now: 0) && timer.read(invalid, now: 0) == nil)
    try check(timer.read(VPhoneARM64SysRegister(esr: 0x6234f901)!, now: 1) == nil)
    let cval = VPhoneARM64SysRegister(esr: 0x6234f904)!
    let tval = VPhoneARM64SysRegister(esr: 0x6230f904)!
    let remaining = VPhoneARM64SysRegister(esr: 0x6230f905)!
    try check(timer.read(read, now: 1) == 0 && timer.read(remaining, now: 1) == nil)
    try check(!timer.write(write, value: 1, now: 5))
    try check(timer.write(cval, value: 2000, now: 10))
    try check(timer.write(write, value: 3, now: 10))
    try check(timer.read(read, now: 1999) == 3 && timer.read(remaining, now: 1999) == 1)
    try check(timer.read(read, now: 2000) == 7 && !timer.pending(now: 2001))
    try check(timer.write(write, value: 1, now: 2001) && timer.pending(now: 2001))
    try check(timer.read(remaining, now: 2001) == 0xffffffff)
    try check(timer.write(tval, value: 42, now: 1000) && timer.compare == 1042)
    try check(timer.write(tval, value: 0xfffffffe, now: 1000) && timer.compare == 998)
    try check(timer.write(write, value: 0, now: 1000) && !timer.pending(now: 1000))
    try check(!timer.write(write, value: 8, now: 0))
    try check(!timer.write(read, value: 0, now: 0) && timer.read(write, now: 0) == nil)
    try check(timer.read(VPhoneARM64SysRegister(esr: 0x6232f907)!, now: 0) == nil)
}
