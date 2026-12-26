import Foundation
import Hypervisor

/// A bounded monitor for one plain 64-bit LDXR/STXR pair. Only use with a
/// single vCPU, private RAM, no writable aliases and no DMA. Native LDXR
/// performs the actual load. Trap intervening writes even if the value
/// stays the same. The vCPU is stopped at every host access to RAM.
final class VPhoneExclusiveMonitor {
    struct Counts: Encodable {
        var loads = 0, steps = 0, stores = 0, cleared = 0, conflicts = 0
    }

    struct Pair {
        let load, store: UInt64
        let base, destination, source, status: UInt32

        init?(load: UInt64, store: UInt64, first: UInt32, last: UInt32) {
            guard load.isMultiple(of: 4), store.isMultiple(of: 4), store > load, store - load <= 256,
                  first & 0xFFFF_FC00 == 0xC85F_7C00,
                  last & 0xFFE0_FC00 == 0xC800_7C00 else { return nil }
            self.load = load
            self.store = store
            base = (first >> 5) & 31
            destination = first & 31
            source = last & 31
            status = (last >> 16) & 31
            guard (last >> 5) & 31 == base, base != destination, base != 31, destination != 31,
                  source != 31, status != 31, status != base, status != source else { return nil }
        }
    }

    /// Limited to page-aligned stage-2 RW/NX memory. Translation must
    /// reject read-only, non-normal and out-of-scope stage-1 mappings.
    struct Memory {
        let bytes: UnsafeMutableRawPointer
        let start: UInt64
        let count: Int
        let translate: (UInt64) throws -> UInt64

        func locate(_ va: UInt64) throws -> UInt64 {
            let ipa = try translate(va)
            let size = VPhoneDeviceRAM.pageSize
            guard va.isMultiple(of: 8), ipa.isMultiple(of: 8), count >= size,
                  start.isMultiple(of: UInt64(size)), count.isMultiple(of: size),
                  ipa >= start, ipa - start <= UInt64(count - 8) else {
                throw VPhoneT8110Error("Exclusive data outside private RW mapping")
            }
            return ipa
        }

        func read(_ ipa: UInt64) -> UInt64 {
            bytes.load(fromByteOffset: Int(ipa - start), as: UInt64.self)
        }

        func write(_ value: UInt64, to ipa: UInt64) {
            bytes.storeBytes(of: value, toByteOffset: Int(ipa - start), as: UInt64.self)
        }
    }

    private let cpu: hv_vcpu_t
    private let pair: Pair
    private let memory: Memory
    private let fetch: (UInt64) throws -> UInt32
    private let savedControl, savedAddress, savedDebug: UInt64
    private var pending: (va: UInt64, ipa: UInt64)?
    private var observed: UInt64?
    private var startStep = 0
    private(set) var counts = Counts()
    private var stepping: Bool { pending != nil }
    private static let step: UInt64 = 1 << 21
    private static let pageMask = ~UInt64(VPhoneDeviceRAM.pageSize - 1)

    init(cpu: hv_vcpu_t, pair: Pair, memory: Memory,
         fetch: @escaping (UInt64) throws -> UInt32) throws {
        self.cpu = cpu
        self.pair = pair
        self.memory = memory
        self.fetch = fetch
        func read(_ register: hv_sys_reg_t) throws -> UInt64 {
            var value: UInt64 = 0
            try requireHV(hv_vcpu_get_sys_reg(cpu, register, &value), "read debug register")
            return value
        }
        savedControl = try read(HV_SYS_REG_DBGBCR0_EL1)
        savedAddress = try read(HV_SYS_REG_DBGBVR0_EL1)
        savedDebug = try read(HV_SYS_REG_MDSCR_EL1)
        guard savedControl & 1 == 0, savedDebug & 1 == 0 else {
            throw VPhoneT8110Error("Exclusive diagnostic needs a free breakpoint")
        }
        try requireHV(hv_vcpu_set_trap_debug_exceptions(cpu, true), "trap single steps")
        try requireHV(hv_vcpu_set_sys_reg(cpu, HV_SYS_REG_DBGBVR0_EL1, pair.load), "monitor exclusive load")
        try arm()
    }

    private func arm() throws {
        try requireHV(hv_vcpu_set_sys_reg(cpu, HV_SYS_REG_MDSCR_EL1, savedDebug | 0xA000), "enable monitor")
        try requireHV(hv_vcpu_set_sys_reg(cpu, HV_SYS_REG_DBGBCR0_EL1, 0x1E3), "set load breakpoint")
    }

    private func register(_ field: UInt32) -> hv_reg_t {
        hv_reg_t(rawValue: HV_REG_X0.rawValue + field)
    }

    private func read(_ reg: hv_reg_t) throws -> UInt64 {
        var value: UInt64 = 0
        try requireHV(hv_vcpu_get_reg(cpu, reg, &value), "read exclusive register")
        return value
    }

    private func step() throws {
        let flags = try read(HV_REG_CPSR)
        guard flags & 0x1F == 5, counts.steps - startStep <= 512 else {
            throw VPhoneT8110Error("Exclusive step outside EL1h or over budget")
        }
        try requireHV(hv_vcpu_set_reg(cpu, HV_REG_CPSR, flags | Self.step), "step exclusive operation")
    }

    private func protect(_ ipa: UInt64, writable: Bool) throws {
        let flags = writable ? HV_MEMORY_READ | HV_MEMORY_WRITE : HV_MEMORY_READ
        try requireHV(hv_vm_protect(ipa & Self.pageMask, VPhoneDeviceRAM.pageSize, UInt64(flags)),
                      "update exclusive page permissions")
    }

    private func release() throws {
        if let pending, observed != nil { try protect(pending.ipa, writable: true) }
        pending = nil
        observed = nil
        let flags = try read(HV_REG_CPSR)
        try requireHV(hv_vcpu_set_reg(cpu, HV_REG_CPSR, flags & ~Self.step), "end exclusive step")
        try arm()
    }

    func close() throws {
        if stepping { try release() }
        try requireHV(hv_vcpu_set_sys_reg(cpu, HV_SYS_REG_DBGBCR0_EL1, savedControl), "restore breakpoint")
        try requireHV(hv_vcpu_set_sys_reg(cpu, HV_SYS_REG_DBGBVR0_EL1, savedAddress), "restore debug address")
        try requireHV(hv_vcpu_set_sys_reg(cpu, HV_SYS_REG_MDSCR_EL1, savedDebug), "restore debug state")
        try requireHV(hv_vcpu_set_trap_debug_exceptions(cpu, false), "release debugger")
    }

    func handle(esr: UInt64, pc: UInt64, ipa: UInt64) throws -> Bool {
        if !stepping {
            guard esr >> 26 == 0x30, pc == pair.load else { return false }
            guard counts.loads < 4096 else { throw VPhoneT8110Error("Exclusive load budget exceeded") }
            let va = try read(register(pair.base))
            pending = (va, try memory.locate(va))
            counts.loads += 1
            startStep = counts.steps
            try requireHV(hv_vcpu_set_sys_reg(cpu, HV_SYS_REG_DBGBCR0_EL1, 0), "release load breakpoint")
            try requireHV(hv_vcpu_set_sys_reg(cpu, HV_SYS_REG_MDSCR_EL1, savedDebug | 0xA001), "enable step")
            try step()
            return true
        }

        if esr >> 26 == 0x32, let pending {
            counts.steps += 1
            if observed == nil {
                let value = try read(register(pair.destination))
                guard pc == pair.load + 4, value == memory.read(pending.ipa) else {
                    throw VPhoneT8110Error("Native exclusive load differs from the translated word")
                }
                try protect(pending.ipa, writable: false)
                observed = value
            }
            try next(pc)
            return true
        }
        if esr >> 26 == 0x24, esr & 0x7C == 0x4C, let pending, observed != nil,
           ipa & Self.pageMask == pending.ipa & Self.pageMask {
            // Retry the conflicting guest store natively. The monitor
            // has already been lost. Do not skip the guest's next STXR.
            counts.conflicts += 1
            try release()
            return true
        }
        if let reg = VPhoneARM64SysRegister(esr: esr), reg.isPhysicalCounter, reg.read, observed != nil {
            return false
        }
        throw VPhoneT8110Error("Unexpected exclusive event 0x\(String(esr, radix: 16)) at 0x\(String(pc, radix: 16))")
    }

    func afterCounter(_ pc: UInt64) throws {
        if stepping { try next(pc) }
    }

    private func next(_ pc: UInt64) throws {
        let word = try fetch(pc)
        if pc == pair.store {
            guard let pending, let observed, try read(register(pair.base)) == pending.va,
                  try memory.locate(pending.va) == pending.ipa, memory.read(pending.ipa) == observed else {
                throw VPhoneT8110Error("Exclusive target changed before store")
            }
            let value = try read(register(pair.source))
            try release()
            memory.write(value, to: pending.ipa)
            try requireHV(hv_vcpu_set_reg(cpu, register(pair.status), 0), "report committed exclusive store")
            try requireHV(hv_vcpu_set_reg(cpu, HV_REG_PC, pc + 4), "complete exclusive store")
            counts.stores += 1
        } else if word & 0xFFFF_F0FF == 0xD503_305F {
            counts.cleared += 1
            try release() // Run the CLREX itself on the vCPU.
        } else {
            guard word & 0x3F00_0000 != 0x0800_0000 else {
                throw VPhoneT8110Error("Unexpected exclusive instruction in monitored pair")
            }
            try step()
        }
    }
}
