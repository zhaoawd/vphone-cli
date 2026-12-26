import Foundation
import Hypervisor

/// First exits from unmodified firmware. The caller owns the VM mappings.
/// No device is attached and no unknown operation receives a response.
enum VPhoneFirmwareEntry {
    enum Target {
        case gfx(setup: Bool)
        case application(bootArgs: UInt64, mode: VPhoneAPEntry.Mode)
    }

    struct Changes {
        var data = 0
        var text = 0
    }

    struct Observation: Encodable {
        let member: String
        let resetIPA: String
        let stop: String
        let pc: String
        let pcOffset: Int?
        let syndrome: String?
        let systemRegister: String?
        let handledWrites: [String]
        let handledReads: [String]
        let osLocked: Bool?
        let accessIPA: String?
        let guestSyndrome: String
        let guestFaultPC: String
        let mmu: Bool
        let changedDataPages: Int
        let changedTextPages: Int
    }

    static func observe(_ target: Target, member: String, ipa: UInt64, physical: UInt64,
                        virtual: UInt64?, codeEnd: UInt64, changedPages: () throws -> Changes) throws -> Observation {
        var cpu: hv_vcpu_t = 0
        var pointer: UnsafeMutablePointer<hv_vcpu_exit_t>?
        try requireHV(hv_vcpu_create(&cpu, &pointer, nil), "create firmware CPU")
        defer { hv_vcpu_destroy(cpu) }
        guard let pointer else { throw VPhoneT8110Error("No firmware exit information") }
        func system(_ register: hv_sys_reg_t) throws -> UInt64 {
            var value: UInt64 = 0
            try requireHV(hv_vcpu_get_sys_reg(cpu, register, &value), "read firmware system register")
            return value
        }
        func hex(_ number: UInt64) -> String { "0x" + String(number, radix: 16) }
        try requireHV(hv_vcpu_set_sys_reg(cpu, HV_SYS_REG_SCTLR_EL1, system(HV_SYS_REG_SCTLR_EL1) & ~1), "firmware reset MMU")
        try requireHV(hv_vcpu_set_reg(cpu, HV_REG_PC, ipa), "set firmware PC")
        try requireHV(hv_vcpu_set_reg(cpu, HV_REG_CPSR, 0x3C5), "set firmware EL1h")
        let setup: Bool
        switch target {
        case let .gfx(enabled): setup = enabled
        case let .application(bootArgs, mode):
            setup = mode != .first
            try requireHV(hv_vcpu_set_sys_reg(cpu, HV_SYS_REG_MPIDR_EL1, 0x8000_0000), "boot MPIDR")
            try requireHV(hv_vcpu_set_reg(cpu, HV_REG_X0, bootArgs), "boot_args")
        }
        let queue = DispatchQueue(label: "vphone.firmware.entry")
        let timeout = DispatchSource.makeTimerSource(queue: queue)
        timeout.schedule(deadline: .now() + .milliseconds(200), repeating: .milliseconds(10))
        timeout.setEventHandler { [cpu] in
            var id = cpu
            hv_vcpus_exit(&id, 1)
        }
        timeout.resume()
        defer { timeout.cancel(); queue.sync {} }
        var permissions = VPhoneSPRR()
        var debug = VPhoneAPDebug()
        var writes: [String] = []
        var reads: [String] = []
        var pc: UInt64 = 0
        execution: while true {
            try requireHV(hv_vcpu_run(cpu), "run isolated firmware entry")
            try requireHV(hv_vcpu_get_reg(cpu, HV_REG_PC, &pc), "firmware PC")
            let event = pointer.pointee
            guard setup, writes.count + reads.count < 16, event.reason == HV_EXIT_REASON_EXCEPTION,
                  let register = VPhoneARM64SysRegister(esr: event.exception.syndrome),
                  pc >= physical, pc < codeEnd, try system(HV_SYS_REG_SCTLR_EL1) & 1 == 0 else { break }
            let operand = hv_reg_t(rawValue: HV_REG_X0.rawValue + register.gpr)
            if register.read {
                guard case .application = target, let value = debug.read(register) else { break }
                if register.gpr != 31 {
                    try requireHV(hv_vcpu_set_reg(cpu, operand, value), "firmware system register result")
                }
                reads.append(register.name)
            } else {
                var value: UInt64 = 0
                if register.gpr != 31 {
                    try requireHV(hv_vcpu_get_reg(cpu, operand, &value), "firmware system register operand")
                }
                switch target {
                case .gfx:
                    guard writes.count < 3, register.isPermissionWrite else { break execution }
                    try permissions.write(register, value: value)
                case let .application(_, mode):
                    if mode == .sprr && register.isPermissionWrite {
                        try permissions.write(register, value: value)
                    } else if !debug.write(register, value: value) { break execution }
                }
                writes.append(register.name)
            }
            try requireHV(hv_vcpu_set_reg(cpu, HV_REG_PC, pc + 4), "commit firmware register access")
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
        let offset = [physical, virtual].compactMap { $0 }.compactMap { start in
            pc >= start && pc - start < codeEnd - physical ? Int(pc - start) : nil
        }.first
        let changes = try changedPages()
        return try Observation(member: member, resetIPA: hex(ipa),
                               stop: kind, pc: hex(pc), pcOffset: offset, syndrome: syndrome,
                               systemRegister: systemRegister, handledWrites: writes, handledReads: reads,
                               osLocked: debug.locked, accessIPA: access,
                               guestSyndrome: hex(system(HV_SYS_REG_ESR_EL1)), guestFaultPC: hex(system(HV_SYS_REG_ELR_EL1)),
                               mmu: system(HV_SYS_REG_SCTLR_EL1) & 1 != 0, changedDataPages: changes.data,
                               changedTextPages: changes.text)
    }
}
