/// Per-vCPU physical timer. The owner provides counter ticks and routing.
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

/// Counts physical counter reads for the diagnostic. This never changes
/// the counter value, timer claims or the independent wall deadline.
struct VPhoneDCPCounterBudget {
    private let observesPort: Bool
    private(set) var limit: Int
    private(set) var offPortReads: Int?

    init(swaps: Int, series: VPhoneDCPAFK.Series, shutdown: VPhoneDCPPerformance.Swap?) {
        observesPort = swaps == 2 && shutdown == .notify
        limit = swaps > 2 ? 8192 + 256 * series.additionalSwaps : 4096
    }

    func permits(_ completed: Int) -> Bool { completed < limit }

    // Grant the existing 8192-read allowance at the last validated port
    // write. The notification itself can arrive after read 4096.
    mutating func recordPort(_ command: VPhoneDCPDSIPanel.OffCommand?, sleepTicks: Int?, reads: Int) {
        guard observesPort, offPortReads == nil, command == .portZero,
              let sleepTicks, (1 ... 2).contains(sleepTicks), (1 ... limit).contains(reads) else { return }
        offPortReads = reads
        limit = 8192
    }
}

/// DCP-only WFI experiments. Check the two fields used at timer
/// registration before offering a type-7 event on the ASC IRQ.
struct VPhoneDCPTimerDelivery: Encodable {
    enum Mode: String, Encodable { case wake, event }
    static let limit = 8
    let mode: Mode
    private(set) var budget: Int
    private(set) var event: UInt32?
    private(set) var wakes = 0
    private(set) var claims = 0
    private(set) var disables = 0
    private(set) var swapStarts: [Int]?
    private(set) var offStart: Int?
    private(set) var wakeStart: Int?
    private(set) var wakePanelStart: Int?
    private(set) var sleepTicks: Int?
    private(set) var portWaitTicks: UInt64?

    init(_ mode: Mode, panel: Bool = false) {
        self.mode = mode
        budget = panel ? 16 : Self.limit
    }

    var waitingForSwapTimer: Bool { swapStarts != nil && disables < budget }
    var offTicks: Int? { offStart.map { disables - $0 } }

    // The isolated link test reached 0x1005 after one complete event.
    // The long live stream also reached it after two. A claimed event
    // is still outstanding until the guest disables it.
    var canSleep: Bool {
        guard let offTicks else { return false }
        return sleepTicks == nil && claims == disables && (1 ... 2).contains(offTicks)
    }

    mutating func recordSleep() -> Bool {
        guard canSleep else { return false }
        sleepTicks = offTicks
        return true
    }

    // Record the first idle WFI after the selected status read. Keep the
    // original budget shared with the initial power request.
    mutating func waitAfterOff() -> Bool {
        guard mode == .event, event != nil, claims > 0, claims == disables, claims < budget,
              swapStarts == nil, offStart == nil else { return false }
        offStart = claims
        return true
    }

    // A second gP12 notification can resume the already registered
    // timer. This transition never allocates another event or resets it.
    mutating func waitAfterWakeKey(_ key: VPhoneDCPSMC.DisplayWrite?) -> Bool {
        guard mode == .event, event != nil, offStart != nil, sleepTicks != nil, wakeStart == nil,
              claims == disables, claims < budget, key?.value == 0x0300_0002,
              key?.status == 0, key?.consumed == true, key?.notification == 0x80 else { return false }
        wakeStart = claims
        return true
    }

    var completedWakeEvent: Bool {
        guard let wakeStart else { return false }
        return claims > wakeStart && claims == disables
    }

    // Only the explicit panel-on experiment can allocate a second
    // eight-event allowance. Keep all counters and per-wait deadlines.
    mutating func waitForWakePanel(_ key: VPhoneDCPSMC.DisplayWrite?) -> Bool {
        guard completedWakeEvent, wakePanelStart == nil, key?.value == 0x0080_0001,
              key?.status == 0, key?.consumed == true, key?.notification == 0x80 else { return false }
        wakePanelStart = claims
        budget += Self.limit
        return true
    }

    // At the first idle WFI after each successful SWAP_END, give the
    // firmware three more timer claims. Revisiting that WFI cannot extend
    // the wait, and the final claim must be disabled before the next swap.
    mutating func waitAfterSwap(sequence: UInt16) -> Bool {
        guard mode == .event, event != nil, claims > 0, claims == disables, offStart == nil else { return false }
        switch (sequence, swapStarts?.count ?? 0) {
        case (8, 1), (11, 2): return true
        case (8, 0), (11, 1):
            guard !waitingForSwapTimer else { return false }
            swapStarts = (swapStarts ?? []) + [claims]
            budget = claims + 3
            return true
        default: return false
        }
    }

    mutating func register(_ object: UInt64, base: UInt64, image: UnsafeRawBufferPointer) -> Bool {
        guard event == nil, object.isMultiple(of: 8), object >= base,
              let offset = Int(exactly: object - base), offset <= image.count - 0x28 else { return false }
        let first = UInt32(littleEndian: image.loadUnaligned(fromByteOffset: offset + 0x20, as: UInt32.self))
        let second = UInt32(littleEndian: image.loadUnaligned(fromByteOffset: offset + 0x24, as: UInt32.self))
        guard first == 0, second == VPhoneASCIOP.InboxLine.timer.rawValue else { return false }
        event = second
        return true
    }

    // Sample only the first idle wait after the local PMGR target
    // returned to zero. A separate run can wait up to 125 ms for that
    // one deadline. Both still use the hardware counter and claim budget.
    mutating func idleDeadline(_ timer: VPhoneASCPhysicalTimer, now: UInt64, stopped: Bool, extend: Bool) -> UInt64? {
        guard stopped, mode == .event, portWaitTicks == nil, let compare = timer.compare,
              event != nil, timer.control == 1, claims == disables, wakes < budget, claims < budget
        else { return deadline(timer, now: now) }
        let ticks = timer.pending(now: now) ? 0 : compare &- now
        portWaitTicks = ticks
        if extend, ticks > 1_200_000, ticks <= 3_000_000 { return compare }
        return deadline(timer, now: now)
    }

    func deadline(_ timer: VPhoneASCPhysicalTimer, now: UInt64) -> UInt64? {
        guard event != nil, wakes < (mode == .wake ? 1 : budget), claims < budget,
              claims == disables, timer.control == 1, let compare = timer.compare else { return nil }
        if timer.pending(now: now) { return now }
        // At 24 MHz wait at most 50 ms. Do not advance past a long
        // timeout for a missing device response.
        return compare &- now <= 1_200_000 ? compare : nil
    }

    mutating func resume(_ timer: VPhoneASCPhysicalTimer, now: UInt64) -> Bool {
        guard deadline(timer, now: now) == now else { return false }
        wakes += 1
        return true
    }

    func pending(_ timer: VPhoneASCPhysicalTimer, now: UInt64) -> Bool {
        mode == .event && wakes > 0 && claims < budget && claims == disables && timer.pending(now: now)
    }

    mutating func claim() -> Bool {
        guard mode == .event, wakes > 0, claims < budget, claims == disables else { return false }
        claims += 1
        return true
    }

    mutating func disabled() {
        if disables < claims { disables += 1 }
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
