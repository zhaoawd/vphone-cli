import Foundation
import Hypervisor

/// One isolated, unmodified GFX preload per VM. There is no disk, network,
/// other vCPU, mapped device or automatic response to an unknown operation.
enum VPhoneGFXEntry {
    static func run(_ image: VPhoneGFXFirmware, setup: Bool) throws -> VPhoneFirmwareEntry.Observation {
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
        return try VPhoneFirmwareEntry.observe(.gfx(setup: setup), member: image.tag,
                                               ipa: base + UInt64(image.entryOffset), physical: base,
                                               virtual: image.base, codeEnd: data) {
            let changed = image.memory.withUnsafeBytes { raw in
                stride(from: image.codeBytes, to: size, by: page).filter {
                    memcmp(storage + $0, raw.baseAddress! + $0, page) != 0
                }.count
            }
            return .init(data: changed)
        }
    }
}
