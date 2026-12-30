import Foundation
import Hypervisor

/// Per-run GFX startup observation. The isolated vCPU owns the debug
/// registers. The breakpoint stops before a selected EL1 vector runs.
struct VPhoneH26GFXEntry {
    let window: VPhoneH26GFXTableWindow
    let restriction: VPhoneGFXMappingChange?
    private(set) var setup = VPhoneH26GFXVectorSetup()
    private(set) var breakpoint: UInt64?
    private var savedAddress: UInt64 = 0, savedControl: UInt64 = 0, savedDebug: UInt64 = 0

    init(_ window: VPhoneH26GFXTableWindow, restriction: VPhoneGFXMappingChange?) {
        self.window = window
        self.restriction = restriction
    }

    mutating func record(_ register: VPhoneARM64SysRegister, value: UInt64, config: UInt64,
                         image: VPhoneASCPreload, physical: UInt64, payload: UnsafeRawPointer,
                         system: (hv_sys_reg_t) throws -> UInt64) throws -> Bool {
        let table = window
        return try setup.write(register, value: value, config: config, virtual: image.base,
                               physical: physical, text: image.codeBytes) { address in
            try VPhoneH26GFXWalk(address: address, control: system(HV_SYS_REG_TCR_EL1),
                              root: system(HV_SYS_REG_TTBR1_EL1), base: table.base,
                              tables: Data(bytes: payload + table.offset, count: table.count))
        }
    }

    mutating func observe(cpu: hv_vcpu_t, image: VPhoneASCPreload, nested: Bool,
                          system: (hv_sys_reg_t) throws -> UInt64) throws {
        let vectors = try system(HV_SYS_REG_VBAR_EL1)
        guard setup.complete, breakpoint == nil, vectors >= image.base, vectors.isMultiple(of: 0x800),
              vectors - image.base <= image.codeBytes - 0x800 else {
            throw VPhoneT8110Error("Missing GFX EL1 vectors")
        }
        let address = vectors + (nested ? 0x200 : 0)
        savedAddress = try system(HV_SYS_REG_DBGBVR0_EL1)
        savedControl = try system(HV_SYS_REG_DBGBCR0_EL1)
        savedDebug = try system(HV_SYS_REG_MDSCR_EL1)
        guard savedControl & 1 == 0, savedDebug & 1 == 0 else {
            throw VPhoneT8110Error("GFX needs an available vector breakpoint")
        }
        try requireHV(hv_vcpu_set_trap_debug_exceptions(cpu, true), "observe GFX debug exits")
        try requireHV(hv_vcpu_set_sys_reg(cpu, HV_SYS_REG_DBGBVR0_EL1, address), "watch GFX vector")
        try requireHV(hv_vcpu_set_sys_reg(cpu, HV_SYS_REG_MDSCR_EL1, savedDebug | 0xA000), "enable GFX observer")
        try requireHV(hv_vcpu_set_sys_reg(cpu, HV_SYS_REG_DBGBCR0_EL1, 0x1E3), "watch GFX EL1 sync entry")
        breakpoint = address
    }

    mutating func resetForColdResume() {
        setup = VPhoneH26GFXVectorSetup()
        breakpoint = nil
        savedAddress = 0
        savedControl = 0
        savedDebug = 0
    }

    mutating func observeResume(cpu: hv_vcpu_t, address: UInt64,
                                system: (hv_sys_reg_t) throws -> UInt64) throws {
        guard setup.complete, breakpoint == nil else {
            throw VPhoneT8110Error("Unexpected GFX resume vector observer state")
        }
        savedAddress = try system(HV_SYS_REG_DBGBVR0_EL1)
        savedControl = try system(HV_SYS_REG_DBGBCR0_EL1)
        savedDebug = try system(HV_SYS_REG_MDSCR_EL1)
        guard savedControl & 1 == 0, savedDebug & 1 == 0 else {
            throw VPhoneT8110Error("GFX resume needs an available vector breakpoint")
        }
        try requireHV(hv_vcpu_set_trap_debug_exceptions(cpu, true), "observe GFX resume debug exits")
        try requireHV(hv_vcpu_set_sys_reg(cpu, HV_SYS_REG_DBGBVR0_EL1, address), "watch GFX resume vector")
        try requireHV(hv_vcpu_set_sys_reg(cpu, HV_SYS_REG_MDSCR_EL1, savedDebug | 0xA000), "enable GFX resume observer")
        try requireHV(hv_vcpu_set_sys_reg(cpu, HV_SYS_REG_DBGBCR0_EL1, 0x1E3), "watch GFX resume EL1 sync entry")
        breakpoint = address
    }

    func close(_ cpu: hv_vcpu_t) throws {
        guard breakpoint != nil else { return }
        try requireHV(hv_vcpu_set_sys_reg(cpu, HV_SYS_REG_DBGBCR0_EL1, savedControl), "restore GFX breakpoint")
        try requireHV(hv_vcpu_set_sys_reg(cpu, HV_SYS_REG_DBGBVR0_EL1, savedAddress), "restore GFX address")
        try requireHV(hv_vcpu_set_sys_reg(cpu, HV_SYS_REG_MDSCR_EL1, savedDebug), "restore GFX debug state")
        try requireHV(hv_vcpu_set_trap_debug_exceptions(cpu, false), "release GFX debugger")
    }
}
