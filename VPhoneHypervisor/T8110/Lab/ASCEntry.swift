import Foundation
import Hypervisor

/// Execute one unmodified, digest-checked ASC image in its own VM.
/// The host mapping is non-executable. Any mixed or partial guest pages
/// remain read-only and non-executable.
enum VPhoneASCEntry {
    enum Mode: String {
        case first = "entry", setup, permissions, lock, linked, relocated, mapped, icestorm, aligned, control, timer
        var ascControl: Bool { self == .control || self == .timer }
        var alignData: Bool { self == .aligned || ascControl }
        var useTuning: Bool { self == .icestorm || alignData }
        var linkedBase: Bool { self == .linked || self == .mapped || self == .icestorm }
        var translatedStores: Bool { self == .relocated || self == .mapped || useTuning }
    }

    static func run(_ image: VPhoneASCPreload, mode: Mode, board: VPhoneD16Board? = nil) throws -> VPhoneFirmwareEntry.Observation {
        let base: UInt64 = mode.linkedBase ? image.base : 0x8_0000_0000
        let pages = try VPhoneASCPreload.Mapping(text: image.codeBytes, count: image.memory.count, alignData: mode.alignData)
        let io = try mode.ascControl ? VPhoneASCIOP(board?.devices["dcp"]) : nil
        let size = pages.mappedBytes
        let data = pages.writable
        guard pages.executableBytes > image.entryOffset + pages.prefix, !data.isEmpty,
              let storage = mmap(nil, size, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0),
              storage != MAP_FAILED else { throw VPhoneT8110Error("Unavailable ASC memory") }
        defer { munmap(storage, size) }
        let payload = storage + pages.prefix
        image.memory.copyBytes(to: payload.assumingMemoryBound(to: UInt8.self), count: image.memory.count)
        sys_icache_invalidate(storage, pages.executableBytes)
        let writableStart = mode != .first ? pages.executableBytes : data.lowerBound
        guard mprotect(storage, size, PROT_READ) == 0,
              mprotect(storage + writableStart, data.upperBound - writableStart, PROT_READ | PROT_WRITE) == 0 else {
            throw VPhoneT8110Error("Cannot protect ASC code and data")
        }
        try requireHV(hv_vm_create(nil), "create isolated ASC")
        defer { hv_vm_destroy() }
        try requireHV(hv_vm_map(storage, base, size, UInt64(HV_MEMORY_READ)), "ASC image")
        defer { hv_vm_unmap(base, size) }
        try requireHV(hv_vm_protect(base, pages.executableBytes, UInt64(HV_MEMORY_READ | HV_MEMORY_EXEC)), "ASC text")
        try requireHV(hv_vm_protect(base + UInt64(data.lowerBound), data.count,
                                   UInt64(HV_MEMORY_READ | HV_MEMORY_WRITE)), "ASC data")
        let target = VPhoneFirmwareEntry.Target.asc(mode, image, payload)
        let physical = base + UInt64(pages.prefix)
        return try VPhoneFirmwareEntry.observe(target, member: image.tag,
                                               ipa: physical + UInt64(image.entryOffset), physical: physical,
                                               virtual: image.base, codeEnd: base + UInt64(pages.executableBytes), io: io) {
            let changed = try image.memory.withUnsafeBytes { raw in
                let page = VPhoneDeviceRAM.pageSize
                guard memcmp(payload, raw.baseAddress!, image.codeBytes) == 0 else {
                    throw VPhoneT8110Error("Unexpected ASC code change")
                }
                return stride(from: pages.executableBytes, to: data.upperBound, by: page).filter {
                    memcmp(storage + $0, raw.baseAddress! + ($0 - pages.prefix), page) != 0
                }.count
            }
            return .init(data: changed)
        }
    }
}
