import Foundation
import Hypervisor

/// One read-only mapping contains both projections. The caller owns
/// this allocation until the isolated VM has been destroyed.
struct VPhoneGFXShadowMemory {
    private static let extent = VPhoneGFXShadowTables.tableBytes
    private static let base = VPhoneASCPreload.isolatedBase + VPhoneGFXShadowTables.el1ShadowOffset
    private let pages: VPhoneDeviceRAM

    init() throws {
        guard Self.base + UInt64(Self.extent) == VPhoneASCPreload.isolatedBase + VPhoneGFXShadowTables.gl1ShadowOffset else {
            throw VPhoneT8110Error("Noncontiguous GFX shadow reservations")
        }
        pages = try VPhoneDeviceRAM(base: Self.base, size: 2 * Self.extent)
    }

    func map() throws {
        try pages.withReadOnlyMapping { bytes in
            try requireHV(hv_vm_map(UnsafeMutableRawPointer(mutating: bytes), pages.base, pages.size,
                                    UInt64(HV_MEMORY_READ)), "map read-only GFX projections")
        }
    }

    func unmap() { _ = hv_vm_unmap(pages.base, pages.size) }

    func install(_ model: VPhoneGFXShadowTables) throws {
        try requireHV(hv_vm_protect(model.guestRoot, Self.extent, UInt64(HV_MEMORY_READ)), "protect GFX table reservation")
        try pages.store(model.el1Shadow, at: model.el1ShadowBase)
        try pages.store(model.gl1Shadow, at: model.gl1ShadowBase)
        try validate(model)
    }

    func update(_ model: VPhoneGFXShadowTables) throws {
        guard let offset = model.updates.last?.offset else { throw VPhoneT8110Error("Missing GFX table update") }
        try pages.storeWord(model.el1Shadow.u64(offset), at: model.el1ShadowBase + UInt64(offset))
        try pages.storeWord(model.gl1Shadow.u64(offset), at: model.gl1ShadowBase + UInt64(offset))
        try validate(model)
    }

    func validate(_ model: VPhoneGFXShadowTables) throws {
        try validate(el1: model.el1Shadow, gl1: model.gl1Shadow)
    }

    func validate(el1: Data, gl1: Data) throws {
        guard el1.count == Self.extent, gl1.count == Self.extent else {
            throw VPhoneT8110Error("Invalid GFX shadow extent")
        }
        let matches = pages.withReadOnlyMapping { pointer in
            el1.withUnsafeBytes { memcmp(pointer, $0.baseAddress!, Self.extent) == 0 } &&
                gl1.withUnsafeBytes { memcmp(pointer + Self.extent, $0.baseAddress!, Self.extent) == 0 }
        }
        guard matches else { throw VPhoneT8110Error("Inconsistent GFX shadow bytes") }
    }

    func checkSlot(_ map: VPhoneGFXDeviceMap, at offset: Int) throws {
        guard offset >= 0, offset <= Self.extent - 8, offset.isMultiple(of: 8) else {
            throw VPhoneT8110Error("Invalid GFX device slot")
        }
        let matches = pages.withReadOnlyMapping { pointer in
            pointer.load(fromByteOffset: offset, as: UInt64.self) == map.el1Shadow.u64(offset) &&
                pointer.load(fromByteOffset: Self.extent + offset, as: UInt64.self) == map.gl1Shadow.u64(offset)
        }
        guard matches else { throw VPhoneT8110Error("Inconsistent GFX device slot") }
    }

    func update(_ map: VPhoneGFXDeviceMap, at offset: Int) throws {
        guard offset >= 0, offset <= Self.extent - 8, offset.isMultiple(of: 8) else {
            throw VPhoneT8110Error("Invalid GFX projection offset")
        }
        let el1 = pages.base + UInt64(offset)
        try pages.storeWord(map.el1Shadow.u64(offset), at: el1)
        try pages.storeWord(map.gl1Shadow.u64(offset), at: el1 + UInt64(Self.extent))
        try checkSlot(map, at: offset)
    }

    // EPD0=1, A1=0. TTBR0 contributes only the ASID in this TCR profile.
    static func select(_ model: VPhoneGFXShadowTables, guarded: Bool, cpu: hv_vcpu_t) throws {
        let root = guarded ? model.gl1ShadowBase : model.el1ShadowBase
        let asid = guarded ? VPhoneGFXShadowTables.gl1ASID : VPhoneGFXShadowTables.el1ASID
        try requireHV(hv_vcpu_set_sys_reg(cpu, HV_SYS_REG_TTBR1_EL1, root), "select GFX stage-1 root")
        try requireHV(hv_vcpu_set_sys_reg(cpu, HV_SYS_REG_TTBR0_EL1, asid << 48), "select GFX ASID")
        try checkSelection(model, guarded: guarded, cpu: cpu)
    }

    static func checkSelection(_ model: VPhoneGFXShadowTables, guarded: Bool, cpu: hv_vcpu_t) throws {
        let root = guarded ? model.gl1ShadowBase : model.el1ShadowBase
        let asid = guarded ? VPhoneGFXShadowTables.gl1ASID : VPhoneGFXShadowTables.el1ASID
        var rootValue: UInt64 = 0, asidValue: UInt64 = 0, control: UInt64 = 0
        try requireHV(hv_vcpu_get_sys_reg(cpu, HV_SYS_REG_TTBR1_EL1, &rootValue), "read GFX table root")
        try requireHV(hv_vcpu_get_sys_reg(cpu, HV_SYS_REG_TTBR0_EL1, &asidValue), "read GFX ASID")
        try requireHV(hv_vcpu_get_sys_reg(cpu, HV_SYS_REG_TCR_EL1, &control), "read GFX translation control")
        guard rootValue == root, asidValue == asid << 48, control == model.control else {
            throw VPhoneT8110Error("GFX address space selection did not persist")
        }
    }
}
