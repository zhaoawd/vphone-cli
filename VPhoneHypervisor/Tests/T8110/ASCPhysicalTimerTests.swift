func testASCPhysicalTimer() throws {
    try testDCPReadBudget()
    var timer = VPhoneASCPhysicalTimer()
    let write = VPhoneARM64SysRegister(esr: 0x6232f904)!
    let read = VPhoneARM64SysRegister(esr: 0x6232f905)!
    let counter = VPhoneARM64SysRegister(esr: 0x6232f901)!
    try check(counter.read && counter.isPhysicalCounter && counter.gpr == 8)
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
    var delivery = VPhoneDCPTimerDelivery(.event)
    var image = [UInt32](repeating: 0, count: 16)
    image[13] = 0x70000
    try image.withUnsafeBytes { bytes in
        for object: UInt64 in [0xff8, 0x1000, 0x1011, 0x1020, .max] {
            try check(!delivery.register(object, base: 0x1000, image: bytes))
        }
        try check(delivery.register(0x1010, base: 0x1000, image: bytes))
        try check(!delivery.register(0x1010, base: 0x1000, image: bytes))
    }
    try check(delivery.event == 0x70000 && delivery.deadline(timer, now: 1000) == nil)
    // The long sample is available only once, after a local port stop.
    for delta: UInt64 in [1_200_000, 1_200_001, 2_860_000, 3_000_000, 3_000_001] {
        var active = delivery, control = delivery, wait = timer
        try check(wait.write(tval, value: delta, now: 1000) && wait.write(write, value: 1, now: 1000))
        let early = delta <= 1_200_000 ? delta + 1000 : nil
        let expected = delta <= 3_000_000 ? delta + 1000 : nil
        try check(active.idleDeadline(wait, now: 1000, stopped: false, extend: true) == early)
        try check(active.portWaitTicks == nil)
        try check(control.idleDeadline(wait, now: 1000, stopped: true, extend: false) == early)
        try check(active.idleDeadline(wait, now: 1000, stopped: true, extend: true) == expected)
        try check(control.portWaitTicks == delta && active.portWaitTicks == delta)
        try check(active.idleDeadline(wait, now: 1000, stopped: true, extend: true) == early)
        try check(!active.resume(wait, now: 999 + delta))
        try check(active.resume(wait, now: 1000 + delta) && active.wakes == 1)
    }
    print("Verified DCP timer wait limits before and after the PMGR port stop")
    try check(timer.write(write, value: 3, now: 1000) && delivery.deadline(timer, now: 1000) == nil)
    try check(timer.write(write, value: 1, now: 1000) && timer.write(tval, value: 1_200_001, now: 1000))
    try check(delivery.deadline(timer, now: 1000) == nil && !delivery.resume(timer, now: 1001))
    try check(timer.write(tval, value: 20, now: 1000) && delivery.deadline(timer, now: 1000) == 1020)
    try check(!delivery.resume(timer, now: 1019) && !delivery.pending(timer, now: 1020))
    try check(delivery.resume(timer, now: 1020) && delivery.pending(timer, now: 1020))
    try check(delivery.claim() && !delivery.claim() && !delivery.pending(timer, now: 1021))
    try check(!delivery.waitAfterOff() && delivery.offStart == nil)
    try check(timer.write(write, value: 0, now: 1022))
    delivery.disabled()
    try check(delivery.claims == 1 && delivery.disables == 1 && !delivery.pending(timer, now: 1022))
    try check(timer.write(tval, value: 1, now: 1023) && timer.write(write, value: 1, now: 1023))
    try check(!delivery.pending(timer, now: 1023) && delivery.pending(timer, now: 1024))
    var wake = VPhoneDCPTimerDelivery(.wake)
    try check(!wake.resume(timer, now: 1024))
    try image.withUnsafeBytes { try check(wake.register(0x1010, base: 0x1000, image: $0)) }
    try check(wake.deadline(timer, now: 1025) == 1025 && wake.resume(timer, now: 1025))
    try check(!wake.pending(timer, now: 1025) && !wake.claim() && wake.deadline(timer, now: 1025) == nil)
    var off = delivery
    let wakeKey = VPhoneDCPSMC.DisplayWrite(value: 0x0300_0002, status: 0, consumed: true, notification: 0x80)
    let nextKey = VPhoneDCPSMC.DisplayWrite(value: 0x0080_0001, status: 0, consumed: true, notification: 0x80)
    try check(!off.waitForWakePanel(nextKey))
    try check(!off.waitAfterWakeKey(wakeKey) && off.wakeStart == nil)
    try check(!wake.waitAfterOff() && off.offTicks == nil && off.waitAfterOff() && off.offStart == 1)
    try check(!delivery.canSleep && !off.canSleep && !off.recordSleep() && off.sleepTicks == nil)
    try check(!off.waitAfterOff() && !off.waitAfterSwap(sequence: 8))
    for tick in 1 ..< VPhoneDCPTimerDelivery.limit {
        try check(off.resume(timer, now: 1025) && off.claim() && off.offTicks == tick - 1)
        try check(!off.canSleep && !off.recordSleep() && off.sleepTicks == nil)
        off.disabled()
        try check(off.offTicks == tick && off.budget == VPhoneDCPTimerDelivery.limit)
        var sample = off
        let observed = tick == 1 || tick == 2
        try check(sample.canSleep == observed && sample.recordSleep() == observed)
        try check(!sample.canSleep && !sample.recordSleep())
        try check(sample.sleepTicks == (observed ? tick : nil))
        var restart = sample
        for rejected in [
            VPhoneDCPSMC.DisplayWrite(value: 0x0300_0001, status: 0, consumed: true, notification: 0x80),
            .init(value: 0x0300_0002, status: 1, consumed: true, notification: 0x80),
            .init(value: 0x0300_0002, status: 0, consumed: false, notification: 0x80),
            .init(value: 0x0300_0002, status: 0, consumed: true, notification: nil),
        ] {
            try check(!restart.waitAfterWakeKey(rejected) && restart.wakeStart == nil)
        }
        try check(restart.waitAfterWakeKey(wakeKey) == observed && !restart.waitAfterWakeKey(wakeKey))
        try check(restart.wakeStart == (observed ? sample.claims : nil) && restart.budget == sample.budget)
        try check(!restart.completedWakeEvent)
        if observed {
            try check(restart.resume(timer, now: 1025) && restart.claim() && !restart.completedWakeEvent)
            try check(!restart.waitForWakePanel(nextKey))
            restart.disabled()
            try check(restart.completedWakeEvent && restart.budget == sample.budget)
            try check(!restart.waitForWakePanel(wakeKey))
            try check(restart.waitForWakePanel(nextKey) && !restart.waitForWakePanel(nextKey))
            try check(restart.budget == sample.budget + 8 && restart.wakePanelStart == restart.claims)
        }
        if observed {
            try check(sample.resume(timer, now: 1025) && sample.claim())
            sample.disabled()
            try check(sample.sleepTicks == tick && sample.offTicks == tick + 1)
        }
    }
    print("Verified DCP sleep only after one or two completed link timer events")
    try check(!off.resume(timer, now: 1025) && !off.claim() && !off.waitAfterOff())
    for _ in 1 ..< VPhoneDCPTimerDelivery.limit {
        try check(delivery.resume(timer, now: 1025) && delivery.claim())
        delivery.disabled()
    }
    try check(!delivery.resume(timer, now: 1025) && !delivery.pending(timer, now: 1025))
    try check(!wake.waitAfterSwap(sequence: 8))
    try check(!delivery.waitAfterSwap(sequence: 11) && !delivery.waitAfterSwap(sequence: 7))
    let initial = delivery.claims
    for (index, sequence) in [UInt16(8), 11].enumerated() {
        let start = initial + index * 3
        try check(delivery.waitAfterSwap(sequence: sequence) && delivery.waitingForSwapTimer)
        try check(!delivery.waitAfterOff() && delivery.offTicks == nil)
        try check(delivery.swapStarts?.last == start && delivery.budget == start + 3)
        for i in 1 ... 3 {
            try check(delivery.pending(timer, now: 1025) && delivery.claim())
            try check(delivery.waitingForSwapTimer && !delivery.claim())
            try check(!delivery.waitAfterSwap(sequence: 11))
            delivery.disabled()
            try check(delivery.waitAfterSwap(sequence: sequence) && delivery.budget == start + 3)
            try check(delivery.waitingForSwapTimer == (i < 3))
        }
        try check(!delivery.resume(timer, now: 1025) && !delivery.pending(timer, now: 1025))
    }
    try check(delivery.swapStarts == [initial, initial + 3] && delivery.disables == initial + 6)
    try check(!delivery.waitAfterSwap(sequence: 8) && !delivery.waitAfterSwap(sequence: 14))
}

private func testDCPReadBudget() throws {
    func budget(_ count: Int, _ off: VPhoneDCPPerformance.Swap?) -> VPhoneDCPCounterBudget {
        .init(swaps: count, series: .init(rawValue: max(2, count))!, shutdown: off)
    }
    for var control in [budget(1, nil), budget(2, nil), budget(2, .select)] {
        control.recordPort(.portZero, sleepTicks: 1, reads: 3851)
        try check(control.offPortReads == nil && control.limit == 4096)
    }
    var short = budget(2, .notify)
    for command: VPhoneDCPDSIPanel.OffCommand? in [nil, .issued, .linkEmpty, .sleepIssued, .sleepEmpty] {
        short.recordPort(command, sleepTicks: 1, reads: 3851)
    }
    for ticks: Int? in [nil, 0, 3] { short.recordPort(.portZero, sleepTicks: ticks, reads: 3851) }
    for count in [0, 4097] { short.recordPort(.portZero, sleepTicks: 1, reads: count) }
    try check(short.offPortReads == nil && short.limit == 4096)
    for ticks in 1 ... 2 {
        var notified = short
        notified.recordPort(.portZero, sleepTicks: ticks, reads: 3851)
        notified.recordPort(.portZero, sleepTicks: ticks, reads: 4096)
        try check(notified.offPortReads == 3851 && notified.limit == 8192)
        try check(notified.permits(4096) && notified.permits(8191) && !notified.permits(8192))
    }
    try check(short.permits(4095) && !short.permits(4096))
    short.recordPort(.portZero, sleepTicks: 1, reads: 4096)
    try check(short.offPortReads == 4096 && short.permits(4096))
    for count in [3, 8, 9, 83, 1024] {
        var longer = budget(count, .notify)
        let limit = 8192 + 256 * max(0, count - 8)
        try check(longer.permits(limit - 1) && !longer.permits(limit))
        longer.recordPort(.portZero, sleepTicks: 2, reads: 4000)
        try check(longer.offPortReads == nil && longer.limit == limit)
    }
    print("Verified DCP counter limits before and after the two-swap DSI port stop")
}
