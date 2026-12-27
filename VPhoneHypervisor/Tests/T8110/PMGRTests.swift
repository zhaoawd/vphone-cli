import Foundation

func testPMGRLayout() throws {
    let windows: [VPhoneD16Device.Window] = [.init(index: 2, base: 0x10000, size: 0x4000)]
    func record(_ id: UInt8, _ parent: UInt8 = 0, virtual: Bool = false, slot: UInt8 = 1) -> Data {
        var data = Data(repeating: 0, count: 48)
        data[0] = virtual ? 16 : 0
        data[4] = parent
        data[10] = slot
        data[26] = id
        data[32] = 65 + id
        return data
    }
    func topology(_ input: Data, _ banks: [UInt32] = [2, 8, 0]) throws -> VPhonePMGRLayout {
        try VPhonePMGRLayout(records: input, registers: banks, windows: windows)
    }
    let root = record(1), child = record(2, 1, slot: 2), alias = record(3, 2, virtual: true)
    let layout = try topology(root + child + alias)
    try check(try layout.path([3, 2, 3]).map(\.address) == [0x10010, 0x10018])
    try rejects { _ = try layout.path([4]) }
    try rejects { _ = try topology(root.dropLast()) }
    try rejects { _ = try topology(root, [1, 0, 0]) }
    try rejects { _ = try topology(root, [2, 0x4000, 0]) }
    try rejects { _ = try topology(root, [2, 1, 0]) }
    try rejects { _ = try topology(root + root) }
    try rejects { _ = try topology(root + record(2)) }
    try rejects { _ = try topology(child) }
    try rejects { _ = try topology(record(1, 2) + child) }
    try rejects { _ = try topology(root, [2, 0]) }
    var pmgr = try VPhonePMGR(layout)
    try check(try pmgr.read(0x10010) == 0)
    try rejects { try pmgr.write(0x10018, 15) }
    try pmgr.write(0x10010, 15)
    try pmgr.write(0x10018, 15)
    try check(try pmgr.read(0x10018) == 0xFF)
    try rejects { try pmgr.write(0x10010, 0) }
    try rejects { try pmgr.write(0x10018, 0x8000_000F) }
    try rejects { try pmgr.write(0x10018, 3) }
    try rejects { try pmgr.write(0x10020, 15) }
    try check(try pmgr.read(0x10018) == 0xFF)
    try pmgr.write(0x10018, 0xF4)
    try check(try pmgr.read(0x10018) == 0x44)
    try pmgr.write(0x10018, 0)
    try pmgr.write(0x10010, 0)
    try check(try pmgr.read(0x10010) == 0)
}

private func testDisplayReset(_ board: VPhoneD16Board) throws {
    let baseline = try VPhoneDCPPMGR(board, avSlot: true)
    let address = baseline.base + 0x10
    var ap = try VPhonePMGR(board.pmgr)
    let gate = baseline.base
    try check(ap.contains(gate) && !ap.contains(address))
    try rejects { try ap.write(address, 0x4FF) }
    try rejects { try ap.write(gate, 0x8000_04FF) }
    var prepared = baseline
    try check(prepared.access(ipa: address, write: 0x4FF, afterPorts: .cycle) == nil)
    try check(prepared.access(ipa: address, write: 15) == 15)
    try check(prepared.access(ipa: address, write: 0x4FF, afterPorts: .cycle) == nil)
    try check(prepared.access(ipa: address, write: 0x1000_00FF) == 0x1000_00FF)
    for _ in 0 ..< 3 { try check(prepared.access(ipa: address, write: nil) == 0x1000_00FF) }
    try check(prepared.access(ipa: address, write: 0xFF) == 0xFF)
    try check(prepared.access(ipa: address, write: 0x4FF, afterPorts: .cycle) == nil)
    try check(prepared.access(ipa: address, write: nil) == 0xFF)
    try check(prepared.access(ipa: address, write: 0x4FF) == nil)
    try check(prepared.access(ipa: address + 0x10, write: 0x4FF, afterPorts: .cycle) == nil)
    try check(prepared.access(ipa: address, write: 0x8000_04FF, afterPorts: .cycle) == nil)
    try check(prepared.reset == nil && !prepared.portStopped)
    for input: VPhoneDCPPMGR.Off in [.disable, .reset, .pulse, .cycle] {
        var pmgr = prepared
        func access(_ value: UInt32?) -> UInt32? { pmgr.access(ipa: address, write: value, afterPorts: input) }
        try check(access(0x4FF) == 0x4FF && access(0x4FF) == nil)
        let first = pmgr.log.count
        try check(access(0x8000_04FF) == nil && pmgr.access(ipa: address, write: nil) == nil)
        try check(pmgr.access(ipa: address + 0x10, write: nil, afterPorts: input) == nil)
        let other: VPhoneDCPPMGR.Off = input == .cycle ? .reset : .cycle
        try check(pmgr.access(ipa: address, write: nil, afterPorts: other) == nil)
        try check(pmgr.log.count == first && pmgr.reset?.steps == 1)
        try check(access(nil) == 0x4FF && access(nil) == 0x4FF && access(nil) == nil)
        if input == .disable {
            try check(access(0x8000_04FF) == nil && pmgr.reset?.steps == 3)
            continue
        }
        try check(access(0x8000_04FE) == nil && access(0x8000_04FF) == 0x8000_04FF)
        let sample: UInt32 = input == .pulse ? 0x4FF : 0x8000_04FF
        try check(access(nil) == sample && access(0x4FF) == nil && access(nil) == sample)
        try check(access(nil) == nil && pmgr.reset?.steps == 6)
        if input != .cycle {
            try check(access(0x4FF) == nil && !pmgr.portStopped)
            continue
        }
        try check(access(0x4FF) == 0x4FF && access(nil) == 0x4FF && access(nil) == 0x4FF)
        try check(access(0xF0) == nil && access(0xFF) == 0xFF && pmgr.reset?.complete == true)
        try check(access(0x4FF) == nil && access(nil) == 0xFF)
        try check(access(0xF0) == 0xF0 && !pmgr.portStopped)
        try check(access(nil) == 0 && pmgr.portStopped)
        try check(!pmgr.beginWake())
        try check(pmgr.access(ipa: address + 0x10, write: nil) == 0)
        try testDisplayWakeLog(pmgr, prepared, address)
    }
    try check(prepared.reset == nil && prepared.access(ipa: address, write: nil) == 0xFF)
    try check(try ap.read(gate) == 0)
    print("Verified DCP-local PMGR reset, two bit 31 readbacks and isolation from AP and other slots")
}

private func testDisplayWakeLog(_ stopped: VPhoneDCPPMGR, _ prepared: VPhoneDCPPMGR, _ address: UInt64) throws {
    var pmgr = stopped
    let first = pmgr.base + 8
    var before = prepared
    try check(before.access(ipa: first, write: nil) == 0 && !before.beginWake())
    var active = pmgr
    try check(active.access(ipa: address + 0x10, write: 15) == 15)
    try check(active.access(ipa: first, write: nil) == 0 && !active.beginWake())
    try check(pmgr.access(ipa: first, write: nil) == 0)
    let start = pmgr.log.count
    try check(pmgr.beginWake() && pmgr.wakeStart == start && !pmgr.beginWake())
    try check(pmgr.access(ipa: address, write: 0x4FF, afterPorts: .cycle) == nil)
    try check(pmgr.access(ipa: first, write: 0x8000_00FF) == nil)
    for _ in 0 ..< 256 { try check(pmgr.access(ipa: first, write: nil) == 0) }
    try check(pmgr.access(ipa: first, write: nil) == nil && pmgr.log.count == start + 256)
    try check(!pmgr.beginWake() && pmgr.reset?.steps == 10)
}

func testDisplayPMGR(_ board: VPhoneD16Board) throws {
    try testDisplayReset(board)
    try testDisplayPerformance(board)
    var local = try VPhoneDCPPMGR(board)
    let slot = local.base + 0x38
    let apPower = try VPhonePMGR(board.pmgr)
    let avSlot = local.base + 0x10
    var av = try VPhoneDCPPMGR(board, avSlot: true)
    try check(!apPower.contains(avSlot) && local.access(ipa: avSlot, write: nil) == nil)
    try check(av.access(ipa: avSlot, write: nil) == 0)
    try check(av.access(ipa: avSlot, write: 1) == nil && av.access(ipa: avSlot + 8, write: nil) == nil)
    try check(av.access(ipa: avSlot, write: 15) == 15 && av.access(ipa: avSlot, write: nil) == 255)
    try check(av.access(ipa: avSlot, write: 0x1000_00FF) == 0x1000_00FF)
    try check(av.access(ipa: avSlot, write: nil) == 0x1000_00FF && local.log.isEmpty)
    try check(slot == 0x2_3B71_0038 && !apPower.contains(slot))
    try check(local.access(ipa: slot, write: nil) == 0)
    try check(local.log.count == 1 && local.log[0].offset == 0x38 && !local.log[0].write)
    for ipa in [local.base, slot - 1, slot + 4, .max] {
        try check(local.access(ipa: ipa, write: nil) == nil)
    }
    try check(local.access(ipa: slot, write: 3) == nil && local.pending?.store == 3)
    try check(local.log.count == 1)
    try check(local.access(ipa: local.base + 0x20, write: nil) == 0)
    try check(local.pending == nil && local.log.last?.offset == 0x20)
    try check(local.access(ipa: local.base + 0x08, write: nil) == 0)
    let first = local.base + 0x08
    for mode: UInt32 in [0, 15, 4, 0] {
        try check(local.access(ipa: first, write: mode) == mode)
        try check(local.access(ipa: first, write: nil) == mode | (mode << 4))
        try check(local.access(ipa: slot, write: nil) == 0)
    }
    try check(local.access(ipa: first, write: 0x8000_000F) == nil)
    try check(local.access(ipa: first, write: nil) == 0)
    try check(local.access(ipa: first, write: 15) == 15)
    try check(local.access(ipa: first, write: 0x1000_00FF) == 0x1000_00FF)
    try check(local.access(ipa: first, write: 3) == nil)
    try check(local.access(ipa: first, write: nil) == 0x1000_00FF)
    try check(local.access(ipa: slot, write: nil) == 0)
    try check(local.access(ipa: first, write: 0xFF) == 0xFF)
    try check(local.access(ipa: first, write: nil) == 0xFF)
    let field = local.controls.base + 0x244
    try check(field == 0x2_3B72_4244 && !apPower.contains(field))
    try check(local.access(ipa: field, write: nil) == 0)
    try check(local.access(ipa: field, write: 0x2000_0000) == 0x2000_0000)
    try check(local.access(ipa: field, write: 0x4000_0000) == nil)
    try check(local.access(ipa: field, write: nil) == 0x2000_0000)
    try check(local.access(ipa: field + 1, write: 0) == nil)
    try check(local.access(ipa: first, write: nil) == 0xFF)
    for offset: UInt64 in [0x28, 0x30, 0x38, 0x40, 0x48] {
        try check(local.access(ipa: local.base + offset, write: nil) == 0)
    }
    for offset: UInt64 in [0x260, 0x27C, 0x298, 0x2B4] {
        try check(local.access(ipa: local.controls.base + offset, write: nil) == 0)
    }
    let count = local.log.count
    for _ in count ..< 256 { try check(local.access(ipa: slot, write: nil) == 0) }
    try check(local.access(ipa: slot, write: 15) == nil && local.pending?.store == 15 && local.log.count == 256)
    try rejects { _ = try VPhoneDCPPMGR(nil) }
}

private func testOffPerformance(_ current: VPhoneDCPPerformance) throws {
    let control = current.control, port = current.port, value: UInt64 = 1 << 61
    var wrong = current
    try check(wrong.access(ipa: control, width: 4, write: 1, afterSleep: .notify) == nil)
    for offset: UInt64 in [0, 0, 4] {
        try check(wrong.access(ipa: control + offset, width: 4, write: nil) == (offset == 4 ? 0 : 1))
    }
    try check(wrong.access(ipa: control, width: 4, write: 1, afterSleep: .notify) == nil)
    try check(wrong.offSelection == nil && wrong.offNotification == nil)
    var ready = current
    for offset: UInt64 in [4, 0, 0] {
        try check(ready.access(ipa: control + offset, width: 4, write: nil) == (offset == 4 ? 0 : 1))
    }
    try check(ready.access(ipa: control, width: 4, write: 1) == nil)
    try check(ready.access(ipa: control, width: 8, write: 1, afterSleep: .notify) == nil)
    try check(ready.access(ipa: control, width: 4, write: 3, afterSleep: .notify) == nil)
    try check(ready.access(ipa: control + 4, width: 4, write: 1, afterSleep: .notify) == nil)
    try check(ready.access(ipa: port, width: 8, write: value, afterSleep: .notify) == nil)
    for step: VPhoneDCPPerformance.Swap in [.select, .notify] {
        var trial = ready
        try check(trial.access(ipa: control, width: 4, write: 1, afterSleep: step) == 1)
        try check(trial.offSelection == 1 && !trial.beginFollowingSwap(after: 2))
        try check(trial.access(ipa: control, width: 4, write: 1, afterSleep: step) == nil)
        try check(trial.access(ipa: port, width: 8, write: value, afterSleep: step) == nil)
        try check(trial.access(ipa: control, width: 4, write: nil) == 1)
        try check(trial.access(ipa: port, width: 8, write: value, afterSleep: step) == nil)
        try check(trial.access(ipa: control + 4, width: 4, write: nil) == 0)
        try check(trial.access(ipa: port, width: 4, write: value, afterSleep: step) == nil)
        try check(trial.access(ipa: port, width: 8, write: value | 2, afterSleep: step) == nil)
        let expected = step == .notify ? value : nil
        try check(trial.access(ipa: port, width: 8, write: value, afterSleep: step) == expected)
        try check(trial.access(ipa: port, width: 8, write: value, afterSleep: step) == nil)
        try check(trial.offNotification == expected && trial.returnNotification == value && trial.notification == value)
        try check(trial.swapNotification == value | 2 && trial.priorCount == 1 && !trial.beginFollowingSwap(after: 2))
        try testWakePerformance(trial, notified: step == .notify)
    }
}

private func testWakePerformance(_ initial: VPhoneDCPPerformance, notified: Bool) throws {
    let control = initial.control, port = initial.port
    var trial = initial
    for offset: UInt64 in [4, 0, 0] {
        try check(trial.access(ipa: control, width: 4, write: 1, afterWake: .select) == nil)
        try check(trial.access(ipa: control + offset, width: 4, write: nil) == (offset == 0 ? 1 : 0))
    }
    let count = trial.log.count
    try check(trial.access(ipa: control, width: 4, write: 1) == nil)
    try check(trial.access(ipa: control, width: 4, write: 1, afterSleep: .notify, afterWake: .select) == nil)
    try check(trial.access(ipa: control, width: 4, write: 3, afterWake: .select) == nil)
    try check(trial.access(ipa: control + 4, width: 4, write: 1, afterWake: .select) == nil)
    try check(trial.access(ipa: port, width: 8, write: 1 << 61, afterWake: .select) == nil)
    try check(trial.wakeSelection == nil && trial.log.count == count)
    let value = trial.access(ipa: control, width: 4, write: 1, afterWake: .select)
    try check(value == (notified ? 1 : nil))
    try check(trial.access(ipa: control, width: 4, write: 1, afterWake: .select) == nil)
    try check(trial.wakeSelection == (notified ? 1 : nil) && trial.offNotification == initial.offNotification)
    guard notified else { return }
    let signal: UInt64 = 1 << 61
    var reversed = trial
    try check(reversed.access(ipa: control + 4, width: 4, write: nil, afterWake: .notify) == 0)
    try check(reversed.access(ipa: control, width: 4, write: nil, afterWake: .notify) == 1)
    try check(reversed.access(ipa: port, width: 8, write: signal, afterWake: .notify) == nil)
    try check(trial.access(ipa: port, width: 8, write: signal, afterWake: .notify) == nil)
    try check(trial.access(ipa: control, width: 4, write: nil, afterWake: .notify) == 1)
    try check(trial.access(ipa: port, width: 8, write: signal, afterWake: .notify) == nil)
    try check(trial.access(ipa: control + 4, width: 4, write: nil, afterWake: .notify) == 0)
    try check(trial.access(ipa: port, width: 8, write: signal, afterWake: .select) == nil)
    try check(trial.access(ipa: port, width: 8, write: signal, afterSleep: .notify) == nil)
    try check(trial.access(ipa: port, width: 8, write: signal | 2, afterWake: .notify) == nil)
    try check(trial.access(ipa: port, width: 4, write: signal, afterWake: .notify) == nil)
    try check(trial.wakeNotification == nil && trial.offNotification == signal)
    try check(VPhoneDCPPerformance(restarting: trial, after: 2, total: .cycle) == nil)
    try check(trial.access(ipa: port, width: 8, write: signal, afterWake: .notify) == signal)
    try check(trial.wakeNotification == signal && trial.offNotification == signal && trial.returnNotification == signal)
    try check(VPhoneDCPPerformance(restarting: trial, after: 3, total: .cycle) == nil)
    try check(VPhoneDCPPerformance(restarting: trial, after: 2, total: .init(rawValue: 2)!) == nil)
    guard var redraw = VPhoneDCPPerformance(restarting: trial, after: 2, total: .init(rawValue: 3)!) else {
        throw TestFailure("Missing wake performance state")
    }
    try check(redraw.log.isEmpty && redraw.selection == 1 && redraw.notification == signal && redraw.previous == nil)
    try check(redraw.swapNotification == nil && redraw.returnNotification == nil && redraw.offNotification == nil)
    try check(redraw.wakeNotification == nil && !redraw.beginSwap(.notify) && !redraw.beginReturn(.notify))
    for value: UInt64 in [3, 1] {
        try check(redraw.access(ipa: control, width: 4, write: value) == nil)
        try check(redraw.access(ipa: control, width: 4, write: nil) == nil)
        try check(redraw.access(ipa: control + 4, width: 4, write: nil) == 0)
        try check(redraw.access(ipa: control + 4, width: 4, write: nil) == nil)
        for _ in 0 ..< 2 { try check(redraw.access(ipa: control, width: 4, write: nil) == 4 - value) }
        try check(redraw.access(ipa: control, width: 4, write: 4 - value) == nil)
        try check(redraw.access(ipa: control, width: 4, write: value) == value)
        try check(redraw.access(ipa: port, width: 8, write: value == 3 ? signal : signal | 2) == nil)
        let notification = value == 3 ? signal | 2 : signal
        try check(redraw.access(ipa: port, width: 8, write: notification) == notification)
        try check(redraw.access(ipa: port, width: 8, write: notification) == nil)
        if value == 3 {
            try check(redraw.swapNotification == signal | 2 && redraw.returnNotification == nil)
            try check(redraw.access(ipa: control + 4, width: 4, write: nil) == nil)
            try check(redraw.beginReturn(.notify) && !redraw.beginReturn(.notify))
        }
    }
    try check(redraw.log.count == 8 && redraw.returnNotification == signal && !redraw.beginFollowingSwap(after: 1))
    try check(redraw.access(ipa: control + 4, width: 4, write: nil) == nil)
    try check(trial.wakeNotification == signal && trial.offNotification == signal && trial.previous != nil)
    try check(trial.access(ipa: port, width: 8, write: signal, afterWake: .notify) == nil)
}

private func testDisplayPerformance(_ board: VPhoneD16Board) throws {
    var perf = try VPhoneDCPPerformance(board, notify: true)
    let control = perf.control, port = perf.port
    try check(control == 0x2_3B06_0000 && port == 0x2_3B3D_0568)
    for invalid: UInt64 in [0, control - 4, control + 1, control + 8, port - 8, port + 8, .max] {
        try check(perf.access(ipa: invalid, width: 4, write: nil) == nil)
        try check(perf.access(ipa: invalid, width: 8, write: 1 << 61) == nil)
    }
    try check(perf.access(ipa: control, width: 8, write: nil) == nil)
    try check(perf.access(ipa: control + 4, width: 4, write: 0) == nil)
    try check(perf.access(ipa: control, width: 4, write: 2) == nil)
    try check(!perf.beginSwap(.notify))
    try check(!perf.beginSecondSwap())
    try check(perf.pending?.offset == 0 && perf.pending?.width == 4 && perf.pending?.store == 2)
    try check(perf.access(ipa: port, width: 8, write: 1 << 61) == nil)
    try check(perf.pending?.offset == 0x568 && perf.pending?.width == 8 && perf.pending?.store == 1 << 61)
    try check(perf.log.isEmpty && perf.notification == nil)
    try check(perf.access(ipa: control + 4, width: 4, write: nil) == 0)
    try check(perf.pending == nil)
    try check(perf.access(ipa: control, width: 4, write: nil) == 0)
    try check(perf.access(ipa: control, width: 4, write: 1) == 1)
    try check(perf.access(ipa: control, width: 4, write: nil) == 1)
    try check(perf.access(ipa: port, width: 4, write: 1 << 61) == nil)
    try check(perf.access(ipa: port, width: 8, write: 1) == nil)
    try check(perf.access(ipa: port, width: 8, write: nil) == nil)
    try check(perf.access(ipa: port, width: 8, write: 1 << 61) == 1 << 61)
    try check(perf.access(ipa: port, width: 8, write: 1 << 61) == nil)
    try check(perf.notification == 1 << 61 && perf.log.count == 4)
    for input: VPhoneDCPPerformance.Swap in [.select, .notify] {
        var active = perf
        let second: UInt64 = 1 << 61 | 2
        try check(active.access(ipa: control, width: 4, write: 3) == nil)
        try check(active.beginSwap(input) && !active.beginSwap(input))
        try check(!active.beginReturn(.select))
        try check(active.access(ipa: port, width: 8, write: second) == nil)
        try check(active.access(ipa: control + 4, width: 4, write: 3) == nil)
        try check(active.access(ipa: control, width: 8, write: 3) == nil)
        try check(active.access(ipa: control, width: 4, write: 3) == 3 && active.selection == 3)
        try check(active.access(ipa: control, width: 4, write: 3) == nil)
        try check(active.access(ipa: port, width: 4, write: second) == nil)
        try check(active.access(ipa: port, width: 8, write: second ^ 1) == nil)
        try check(active.access(ipa: port, width: 8, write: second) == (input == .notify ? second : nil))
        try check(active.notification == 1 << 61 && active.swapNotification == (input == .notify ? second : nil))
        try check(active.access(ipa: port, width: 8, write: second) == nil)
        try check(active.access(ipa: control, width: 4, write: 1) == nil)
        for step: VPhoneDCPPerformance.Swap in [.select, .notify] {
            var finish = active
            try check(finish.beginReturn(step) == (input == .notify))
            guard input == .notify else { continue }
            try check(!finish.beginReturn(step))
            try check(finish.access(ipa: port, width: 8, write: 1 << 61) == nil)
            try check(finish.access(ipa: control, width: 4, write: 3) == nil)
            try check(finish.access(ipa: control, width: 4, write: 1) == 1 && finish.selection == 1)
            try check(finish.access(ipa: control, width: 4, write: 1) == nil)
            try check(finish.access(ipa: control, width: 4, write: 3) == nil)
            try check(finish.access(ipa: port, width: 4, write: 1 << 61) == nil)
            try check(finish.access(ipa: port, width: 8, write: second) == nil)
            let expected: UInt64? = step == .notify ? 1 << 61 : nil
            try check(finish.access(ipa: port, width: 8, write: 1 << 61) == expected)
            try check(finish.returnNotification == expected && finish.swapNotification == second && finish.notification == 1 << 61)
            try check(finish.access(ipa: port, width: 8, write: 1 << 61) == nil)
            try check(finish.beginSecondSwap() == (step == .notify))
            guard step == .notify else { continue }
            try check(!finish.beginSecondSwap() && finish.previous?.swapNotification == second)
            try check(finish.previous?.returnNotification == 1 << 61 && finish.swapNotification == nil && finish.returnNotification == nil)
            try check(!finish.beginReturn(.notify) && finish.access(ipa: port, width: 8, write: second) == nil)
            try check(finish.access(ipa: control, width: 4, write: 3) == 3 && !finish.beginReturn(.notify))
            try check(finish.access(ipa: port, width: 8, write: second) == second && finish.beginReturn(.notify))
            try check(finish.access(ipa: control, width: 4, write: 1) == 1)
            try check(finish.access(ipa: port, width: 8, write: 1 << 61) == 1 << 61 && !finish.beginSecondSwap())
            try testOffPerformance(finish)
            for count in 2 ..< 8 {
                try check(!finish.beginFollowingSwap(after: count + 1) && finish.beginFollowingSwap(after: count))
                try check(finish.priorCount == count && !finish.beginFollowingSwap(after: count))
                try check(finish.access(ipa: control, width: 4, write: 3) == 3)
                try check(!finish.beginReturn(.notify) && finish.access(ipa: port, width: 8, write: second) == second)
                try check(finish.beginReturn(.notify) && !finish.beginFollowingSwap(after: count + 1))
                try check(finish.access(ipa: control, width: 4, write: 1) == 1)
                try check(finish.access(ipa: port, width: 8, write: 1 << 61) == 1 << 61)
            }
            try check(!finish.beginFollowingSwap(after: 8) && finish.priorCount == 7)
        }
    }
    var passive = try VPhoneDCPPerformance(board, notify: false)
    try check(passive.access(ipa: control, width: 4, write: 1) == 1)
    try check(passive.access(ipa: port, width: 8, write: 1 << 61) == nil)
    for _ in 1 ..< 32 { try check(passive.access(ipa: control, width: 4, write: nil) == 1) }
    try check(passive.access(ipa: control, width: 4, write: nil) == nil && passive.log.count == 32)
}

func testTargetPMGR(_ board: VPhoneD16Board) throws {
    let layout = board.pmgr
    try check(layout.devices.count == 223)
    try check(layout.devices.filter { $0.address != nil }.count == 117)
    try check(board.devices["sgx"]?.clockGates == [259, 260])
    try check(board.devices["gfx-asc"]?.powerGates == [261])
    try check(board.devices["disp0"]?.clockGates == [369, 369, 370, 371])
    let gfx = try board.powerPath("gfx-asc")
    try check(gfx.map(\.name) == ["GFX"])
    try check(gfx[0].address == 0x23B70_03C8)
    try check(try board.powerPath("sgx").map(\.id) == gfx.map(\.id))
    try check(try board.powerPath("dcp").map(\.name) == ["RMX", "DISP0_SYS", "DISP0_FE", "DISP0_CPU0"])
    try check(try board.powerPath("ans").map(\.name) == ["IMX", "APCIE", "ANS", "APCIE_ST"])
    try check(try board.powerPath("uart0").last?.name == "UART0")
    try check(try board.powerPath("disp0").isEmpty)
    try testDisplayPMGR(board)
    let bus = try VPhoneD16Bus(board: board)
    let power = gfx[0].address!, base = board.devices["gfx-asc"]!.base
    try rejects { try bus.write(base + 0x44, size: 4, value: 16) }
    try rejects { _ = try bus.read(power, size: 8) }
    try bus.write(power, size: 4, value: 15)
    try bus.write(base + 0x44, size: 4, value: 16)
    let asc = try bus.coprocessor(.graphics)
    let epoch = asc.epoch
    try check(asc.irqLevels[2])
    try bus.write(power, size: 4, value: 4)
    try rejects { _ = try bus.read(base + 0x48, size: 4) }
    try bus.write(power, size: 4, value: 15)
    try check(asc.epoch == epoch)
    try bus.write(power, size: 4, value: 0)
    try check(asc.epoch != epoch && !asc.irqLevels[2])
    try bus.write(power, size: 4, value: 15)
    try check(try bus.read(base + 0x48, size: 4) == 2)
    let ap = try VPhoneRTKitDiagnostic(bus, .graphics)
    _ = try ap.start()
    try ap.send(0x0081_0080_0000_4000, endpoint: 32)
    try ap.send(0x0083_0000_0000_0002, endpoint: 33)
    try check(asc.hasSubmission)
    try bus.write(power, size: 4, value: 0)
    try check(!asc.hasSubmission && asc.pop() == nil && !asc.service.ready)
}
