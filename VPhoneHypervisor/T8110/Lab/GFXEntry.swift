import Foundation
import Hypervisor

/// One isolated, unmodified GFX preload per VM. There is no disk, network,
/// other vCPU, mapped device or automatic response to an unknown operation.
enum VPhoneGFXEntry {
    struct Observation: Encodable {
        let member: String
        let resetIPA: String
        let stop: String
        let pc: String
        let pcOffset: Int?
        let syndrome: String?
        let systemRegister: String?
        let handledWrites: [String]
        let accessIPA: String?
        let guestSyndrome: String
        let guestFaultPC: String
        let mmu: Bool
        let changedDataPages: Int
    }

    static func run(_ image: VPhoneGFXFirmware, setup: Bool) throws -> Observation {
        let base: UInt64 = 0x8_0000_0000
        let size = image.memory.count
        let dataSize = size - image.codeBytes
        let page = VPhoneDeviceRAM.pageSize
        guard dataSize > 0, image.codeBytes > 0, size.isMultiple(of: page), image.codeBytes.isMultiple(of: page),
              let storage = mmap(nil, size, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0),
              storage != MAP_FAILED else { throw VPhoneT8110Error("Unavailable GFX memory") }
        defer { munmap(storage, size) }
        image.memory.copyBytes(to: storage.assumingMemoryBound(to: UInt8.self), count: size)
        sys_icache_invalidate(storage, image.codeBytes)
        guard mprotect(storage, image.codeBytes, PROT_READ) == 0 else { throw VPhoneT8110Error("Cannot protect GFX text") }
        try requireHV(hv_vm_create(nil), "create isolated ASC")
        defer { hv_vm_destroy() }
        try requireHV(hv_vm_map(storage, base, image.codeBytes, UInt64(HV_MEMORY_READ | HV_MEMORY_EXEC)), "ASC text")
        defer { hv_vm_unmap(base, image.codeBytes) }
        let data = base + UInt64(image.codeBytes)
        try requireHV(hv_vm_map(storage + image.codeBytes, data, dataSize, UInt64(HV_MEMORY_READ | HV_MEMORY_WRITE)), "ASC data")
        defer { hv_vm_unmap(data, dataSize) }
        var cpu: hv_vcpu_t = 0
        var pointer: UnsafeMutablePointer<hv_vcpu_exit_t>?
        try requireHV(hv_vcpu_create(&cpu, &pointer, nil), "create ASC CPU")
        defer { hv_vcpu_destroy(cpu) }
        guard let pointer else { throw VPhoneT8110Error("No ASC exit information") }
        func system(_ register: hv_sys_reg_t) throws -> UInt64 {
            var value: UInt64 = 0
            try requireHV(hv_vcpu_get_sys_reg(cpu, register, &value), "read ASC system register")
            return value
        }
        func hex(_ number: UInt64) -> String { "0x" + String(number, radix: 16) }
        try requireHV(hv_vcpu_set_sys_reg(cpu, HV_SYS_REG_SCTLR_EL1, system(HV_SYS_REG_SCTLR_EL1) & ~1), "ASC reset MMU")
        try requireHV(hv_vcpu_set_reg(cpu, HV_REG_PC, base + UInt64(image.entryOffset)), "set ASC PC")
        try requireHV(hv_vcpu_set_reg(cpu, HV_REG_CPSR, 0x3C5), "set ASC EL1h")
        let queue = DispatchQueue(label: "vphone.gfx.entry")
        let timeout = DispatchSource.makeTimerSource(queue: queue)
        timeout.schedule(deadline: .now() + .milliseconds(200), repeating: .milliseconds(10))
        timeout.setEventHandler { [cpu] in
            var id = cpu
            hv_vcpus_exit(&id, 1)
        }
        timeout.resume()
        defer { timeout.cancel(); queue.sync {} }
        var permissions = VPhoneASCPermissions()
        var writes: [String] = []
        var pc: UInt64 = 0
        while true {
            try requireHV(hv_vcpu_run(cpu), "run isolated GFX entry")
            try requireHV(hv_vcpu_get_reg(cpu, HV_REG_PC, &pc), "ASC PC")
            let event = pointer.pointee
            guard setup, writes.count < 3, event.reason == HV_EXIT_REASON_EXCEPTION,
                  let register = VPhoneARM64SysRegister(esr: event.exception.syndrome), register.isPermissionWrite,
                  pc >= base, pc - base < image.codeBytes, try system(HV_SYS_REG_SCTLR_EL1) & 1 == 0 else { break }
            var value: UInt64 = 0
            if register.gpr != 31 {
                let source = hv_reg_t(rawValue: HV_REG_X0.rawValue + register.gpr)
                try requireHV(hv_vcpu_get_reg(cpu, source, &value), "ASC system register operand")
            }
            try permissions.write(register, value: value)
            writes.append(register.name)
            try requireHV(hv_vcpu_set_reg(cpu, HV_REG_PC, pc + 4), "commit ASC register write")
        }
        let exit = pointer.pointee
        let kind: String
        var syndrome: String?
        var systemRegister: String?
        var access: String?
        switch exit.reason {
        case HV_EXIT_REASON_EXCEPTION:
            let esr = exit.exception.syndrome
            syndrome = hex(esr)
            switch esr >> 26 & 63 {
            case 1: kind = "wait"
            case 0x18:
                kind = esr & 1 != 0 ? "systemRead" : "systemWrite"
                systemRegister = VPhoneARM64SysRegister(esr: esr)?.name
            case 0x20:
                kind = "instructionAbort"
                access = hex(exit.exception.physical_address)
            case 0x24:
                kind = esr & 64 != 0 ? "memoryWrite" : "memoryRead"
                access = hex(exit.exception.physical_address)
            default: kind = "exception"
            }
        case HV_EXIT_REASON_CANCELED: kind = "deadline"
        case HV_EXIT_REASON_VTIMER_ACTIVATED: kind = "timer"
        default: kind = "other"
        }
        let offset = [base, image.base].compactMap { start in
            pc >= start && pc - start < image.codeBytes ? Int(pc - start) : nil
        }.first
        let changes = image.memory.withUnsafeBytes { raw in
            stride(from: image.codeBytes, to: size, by: page).filter {
                memcmp(storage + $0, raw.baseAddress! + $0, page) != 0
            }.count
        }
        return try Observation(member: image.tag, resetIPA: hex(base + UInt64(image.entryOffset)),
                               stop: kind, pc: hex(pc), pcOffset: offset, syndrome: syndrome,
                               systemRegister: systemRegister, handledWrites: writes, accessIPA: access,
                               guestSyndrome: hex(system(HV_SYS_REG_ESR_EL1)), guestFaultPC: hex(system(HV_SYS_REG_ELR_EL1)),
                               mmu: system(HV_SYS_REG_SCTLR_EL1) & 1 != 0, changedDataPages: changes)
    }
}
