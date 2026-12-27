import Foundation

/// The first stage-2 read is observed before attaching a wrapper
/// model. No value is supplied and no instruction is advanced.
struct VPhoneGFXMMIOAccess: Encodable {
    let pc: String
    let pcOffset: Int
    let syndrome, virtualAddress, physicalAddress: String
    let write: Bool
    let width, register: Int
    let instructionWord: String
    let attrIndex: Int
    let leafDescriptor, el1ShadowLeaf: String
    let el1Permission, gl1Permission: VPhoneGFXShadowTables.Permission
    let walk: VPhoneGFXWalk

    init(map: VPhoneGFXDeviceMap, pc: UInt64, instruction: UInt32, base: UInt64,
         syndrome: UInt64, far: UInt64, ipa: UInt64) throws {
        let high = UInt64.max << 39
        let invalid = VPhoneT8110Error("Unexpected first GFX wrapper access")
        let delta = UInt64((instruction >> 10) & 0xFFF) << 2
        let rn = (instruction >> 5) & 31, rt = instruction & 31
        guard map.leaves.count == 8, pc >= high, pc - high < map.textBytes, pc.isMultiple(of: 4),
              instruction & 0xFFC0_0000 == 0xB940_0000, rn == 8, rt == 10, delta == 64,
              base == VPhoneGFXPlatform.Region.wrapper.virtualBase, far == base + delta,
              syndrome == 0x938A_0006 else { throw invalid }
        let access = vphone_mmio_access(syndrome)
        guard access.valid, !access.store, access.width == 4, access.reg == rt,
              !access.sse, !access.sf else { throw invalid }
        let result = try map.translate(region: .wrapper, far: far, ipa: ipa)
        func hex(_ value: UInt64) -> String { "0x" + String(value, radix: 16) }
        self.pc = hex(pc)
        pcOffset = Int(pc - high)
        self.syndrome = hex(syndrome)
        virtualAddress = hex(far)
        physicalAddress = hex(ipa)
        write = access.store
        width = Int(access.width)
        register = Int(access.reg)
        instructionWord = hex(UInt64(instruction))
        walk = result.walk
        attrIndex = Int((walk.leaf >> 2) & 7)
        leafDescriptor = hex(walk.leaf)
        el1ShadowLeaf = hex(result.projected)
        el1Permission = result.el1
        gl1Permission = result.gl1
    }
}
