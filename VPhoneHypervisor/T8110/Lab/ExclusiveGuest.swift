import Foundation
import Hypervisor

/// Measure exclusive stores across a counter trap on translated normal RAM.
/// Only self-assembled guest code runs here. Each trial uses a fresh vCPU.
enum VPhoneExclusiveGuest {
    struct Trial: Encodable {
        let mode: String
        let attempts, counterTraps, successful, word: UInt64
        let loadTraps, steps, cleared, conflicts: Int
        let cnthctlReadStatus: String
    }

    struct Report: Encodable {
        let el2Supported: Bool
        let trials: [Trial]
    }

    private static let base: UInt64 = 0x8_0000_0000
    private static let page = VPhoneDeviceRAM.pageSize
    private static let names = ["plain", "virtual", "physical", "clear", "before", "debug", "same", "changed"]
    private static let attempts: UInt64 = 512

    static func run(model: Bool) throws -> Report {
        var el2 = false
        try requireHV(hv_vm_config_get_el2_supported(&el2), "check virtual EL2 support")
        let memory = try VPhoneDeviceRAM(base: base, size: 5 * page)
        guard vphone_d16_exclusive_size() <= page else { throw VPhoneT8110Error("Exclusive guest too large") }
        try memory.store(Data(bytes: vphone_d16_exclusive_code(), count: vphone_d16_exclusive_size()), at: base)
        let data = base + UInt64(page)
        let root = data + UInt64(page)
        let middle = root + UInt64(page)
        let leaf = middle + UInt64(page)
        try memory.storeWord(middle | 3, at: root + (base >> 36 & 7) * 8)
        try memory.storeWord(leaf | 3, at: middle + (base >> 25 & 2047) * 8)
        // AF, inner shareable, AttrIndx zero (normal). RX text and RW/NX data.
        try memory.storeWord(base | 0x783, at: leaf)
        try memory.storeWord(data | 0x0060_0000_0000_0703, at: leaf + 8)
        return try memory.withReadOnlyMapping { bytes in
            let pointer = UnsafeMutableRawPointer(mutating: bytes)
            sys_icache_invalidate(pointer, page)
            try requireHV(hv_vm_create(nil), "create exclusive diagnostic")
            defer { hv_vm_destroy() }
            try requireHV(hv_vm_map(pointer, base, memory.size, UInt64(HV_MEMORY_READ)), "map diagnostic")
            defer { hv_vm_unmap(base, memory.size) }
            try requireHV(hv_vm_protect(base, page, UInt64(HV_MEMORY_READ | HV_MEMORY_EXEC)), "exclusive code")
            try requireHV(hv_vm_protect(data, page, UInt64(HV_MEMORY_READ | HV_MEMORY_WRITE)), "exclusive data")
            var trials = [Trial]()
            for index in names.indices where model ? index != 5 : index <= 5 {
                let address = data + UInt64(index * 64)
                let region = VPhoneExclusiveMonitor.Memory(bytes: pointer + page, start: data, count: page) {
                    guard $0 == address else { throw VPhoneT8110Error("Unexpected exclusive data address") }
                    return address // Fixed identity mapping, all translation tables read-only.
                }
                let result = try execute(index, address, root, model: model ? region : nil)
                try memory.guestWrite(at: address, count: 8)
                let word = try memory.word(at: address)
                guard word == (index == 7 ? attempts : result.success), word <= attempts,
                      (index != 3 && index < 6) || result.success == 0 else {
                    throw VPhoneT8110Error("Exclusive store count disagrees with RAM or CLREX")
                }
                trials.append(Trial(mode: names[index], attempts: attempts, counterTraps: result.traps,
                                    successful: result.success, word: word, loadTraps: result.counts.loads,
                                    steps: result.counts.steps, cleared: result.counts.cleared,
                                    conflicts: result.counts.conflicts, cnthctlReadStatus: result.status))
            }
            return Report(el2Supported: el2, trials: trials)
        }
    }

    private static func execute(_ mode: Int, _ address: UInt64, _ root: UInt64,
                                model: VPhoneExclusiveMonitor.Memory?) throws
        -> (success: UInt64, traps: UInt64, counts: VPhoneExclusiveMonitor.Counts, status: String) {
        var cpu: hv_vcpu_t = 0
        var pointer: UnsafeMutablePointer<hv_vcpu_exit_t>?
        try requireHV(hv_vcpu_create(&cpu, &pointer, nil), "create exclusive CPU")
        defer { hv_vcpu_destroy(cpu) }
        guard let pointer else { throw VPhoneT8110Error("No exclusive CPU state") }
        var value: UInt64 = 0
        let status = hv_vcpu_get_sys_reg(cpu, HV_SYS_REG_CNTHCTL_EL2, &value)
        if mode == 5 {
            try requireHV(hv_vcpu_set_trap_debug_exceptions(cpu, true), "capture exclusive debug event")
            try requireHV(hv_vcpu_set_sys_reg(cpu, HV_SYS_REG_DBGBVR0_EL1, base + UInt64(vphone_exclusive_load_offset())), "exclusive load PC")
            try requireHV(hv_vcpu_set_sys_reg(cpu, HV_SYS_REG_DBGBCR0_EL1, 0x1e3), "enable EL1 load trap")
            try requireHV(hv_vcpu_set_sys_reg(cpu, HV_SYS_REG_MDSCR_EL1, 0xa000), "enable debug events")
        }
        try requireHV(hv_vcpu_set_sys_reg(cpu, HV_SYS_REG_MAIR_EL1, 0xff), "normal memory")
        try requireHV(hv_vcpu_set_sys_reg(cpu, HV_SYS_REG_TCR_EL1, 0x1_4099_B519), "16K stage one")
        try requireHV(hv_vcpu_set_sys_reg(cpu, HV_SYS_REG_TTBR0_EL1, root), "table base")
        try requireHV(hv_vcpu_get_sys_reg(cpu, HV_SYS_REG_SCTLR_EL1, &value), "read control")
        try requireHV(hv_vcpu_set_sys_reg(cpu, HV_SYS_REG_SCTLR_EL1, value | 0x1005), "enable translation")
        try requireHV(hv_vcpu_set_reg(cpu, HV_REG_PC, base), "exclusive PC")
        try requireHV(hv_vcpu_set_reg(cpu, HV_REG_CPSR, 0x3C5), "exclusive EL1h")
        try requireHV(hv_vcpu_set_reg(cpu, HV_REG_X0, address), "exclusive address")
        try requireHV(hv_vcpu_set_reg(cpu, HV_REG_X1, attempts), "exclusive attempts")
        try requireHV(hv_vcpu_set_reg(cpu, HV_REG_X2, UInt64(mode)), "exclusive mode")
        var monitor: VPhoneExclusiveMonitor?
        if let model {
            let load = base + UInt64(vphone_exclusive_load_offset())
            let store = base + UInt64(vphone_exclusive_store_offset())
            func fetch(_ pc: UInt64) throws -> UInt32 {
                guard pc >= load, pc <= store, pc.isMultiple(of: 4) else {
                    throw VPhoneT8110Error("Exclusive PC outside diagnostic")
                }
                return UnsafeRawPointer(vphone_d16_exclusive_code()!).load(fromByteOffset: Int(pc - base), as: UInt32.self)
            }
            guard let pair = try VPhoneExclusiveMonitor.Pair(load: load, store: store,
                                                            first: fetch(load), last: fetch(store)) else {
                throw VPhoneT8110Error("Unsupported exclusive test pair")
            }
            monitor = try VPhoneExclusiveMonitor(cpu: cpu, pair: pair, memory: model, fetch: fetch)
        }
        let queue = DispatchQueue(label: "vphone.exclusive.watchdog")
        let watchdog = DispatchSource.makeTimerSource(queue: queue)
        let start = DispatchTime.now()
        watchdog.schedule(deadline: start + .seconds(model == nil ? 1 : 5), repeating: .milliseconds(20))
        watchdog.setEventHandler { [cpu] in
            var id = cpu
            hv_vcpus_exit(&id, 1)
        }
        watchdog.resume()
        defer { watchdog.cancel(); queue.sync {} }
        var traps: UInt64 = 0
        var loads = 0, steps = 0
        while traps <= attempts {
            try requireHV(hv_vcpu_run(cpu), "run exclusive CPU")
            let event = pointer.pointee
            guard event.reason == HV_EXIT_REASON_EXCEPTION else {
                let ms = (DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds) / 1_000_000
                throw VPhoneT8110Error("Exclusive \(names[mode]) exit \(event.reason.rawValue) after \(ms) ms and \(monitor?.counts.steps ?? steps) steps")
            }
            let esr = event.exception.syndrome
            if let monitor {
                var pc: UInt64 = 0
                try requireHV(hv_vcpu_get_reg(cpu, HV_REG_PC, &pc), "read monitored PC")
                if try monitor.handle(esr: esr, pc: pc, ipa: event.exception.physical_address) { continue }
            }
            if mode == 5, esr >> 26 == 0x30 {
                var pc: UInt64 = 0
                try requireHV(hv_vcpu_get_reg(cpu, HV_REG_PC, &pc), "read exclusive PC")
                guard pc == base + UInt64(vphone_exclusive_load_offset()) else { throw VPhoneT8110Error("Unexpected exclusive PC") }
                try requireHV(hv_vcpu_set_sys_reg(cpu, HV_SYS_REG_DBGBCR0_EL1, 0), "resume load")
                loads += 1
                try requireHV(hv_vcpu_set_sys_reg(cpu, HV_SYS_REG_MDSCR_EL1, 0xa001), "start stepping")
                try requireHV(hv_vcpu_get_reg(cpu, HV_REG_CPSR, &value), "read flags")
                try requireHV(hv_vcpu_set_reg(cpu, HV_REG_CPSR, value | (1 << 21)), "step load")
                continue
            }
            if mode == 5, esr >> 26 == 0x32 {
                var pc: UInt64 = 0
                try requireHV(hv_vcpu_get_reg(cpu, HV_REG_PC, &pc), "read stepped PC")
                guard loads == 1, steps == 0, pc == base + UInt64(vphone_exclusive_load_offset()) + 4 else {
                    throw VPhoneT8110Error("Unexpected exclusive step")
                }
                steps += 1
                try requireHV(hv_vcpu_set_sys_reg(cpu, HV_SYS_REG_MDSCR_EL1, 0), "stop stepping")
                continue
            }
            if esr >> 26 == 0x16, esr & 0xFFFF == 0 {
                try requireHV(hv_vcpu_get_reg(cpu, HV_REG_X3, &value), "read store count")
                try monitor?.close()
                if let monitor, monitor.counts.stores != value {
                    throw VPhoneT8110Error("Exclusive monitor count disagrees with guest")
                }
                let counts = monitor?.counts ?? .init(loads: loads, steps: steps)
                return (value, traps, counts, "0x" + String(UInt32(bitPattern: status), radix: 16))
            }
            var pc: UInt64 = 0
            try requireHV(hv_vcpu_get_reg(cpu, HV_REG_PC, &pc), "read counter PC")
            guard let reg = VPhoneARM64SysRegister(esr: esr), reg.read, reg.gpr == 7,
                  reg.isPhysicalCounter, mode == 2 || mode == 4, pc >= base, pc - base < 2048 else {
                throw VPhoneT8110Error("Unexpected exclusive exit \(String(esr, radix: 16)) at \(String(pc, radix: 16))")
            }
            traps += 1
            try requireHV(hv_vcpu_set_reg(cpu, HV_REG_X7, mach_absolute_time()), "physical counter")
            try requireHV(hv_vcpu_set_reg(cpu, HV_REG_PC, pc + 4), "resume counter")
            try monitor?.afterCounter(pc + 4)
        }
        throw VPhoneT8110Error("Excess counter exits")
    }
}
