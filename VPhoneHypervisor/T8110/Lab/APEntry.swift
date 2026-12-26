import Foundation
import Hypervisor

/// Isolate the first AP instruction stream. Only the entry text can run.
/// There is no MMIO, persistent storage or external debug interface.
enum VPhoneAPEntry {
    enum Mode: String {
        case first = "ap-entry"
        case setup = "ap-setup"
        case dram = "ap-dram"
        case sprr = "ap-sprr"
    }

    static func run(_ ap: VPhoneAPMemory, mode: Mode) throws -> VPhoneFirmwareEntry.Observation {
        let ram = ap.ram
        let page = VPhoneDeviceRAM.pageSize
        guard let code = ap.permissions.first(where: \.executable) else {
            throw VPhoneT8110Error("Missing monitor entry segment")
        }
        // Mach-O initprot describes a virtual mapping. With the MMU off,
        // compare it to the VMM's anonymous guest DRAM model for the entry
        // segment. The host mapping never has execute permission.
        let snapshots = try ap.permissions.filter { $0.writable || $0.executable }.map { p in
            (p, try ram.copy(at: p.range.lowerBound, count: p.range.count))
        }
        return try ram.withReadOnlyMapping { pointer in
            let memory = UnsafeMutableRawPointer(mutating: pointer)
            try requireHV(hv_vm_create(nil), "create isolated AP")
            defer { hv_vm_destroy() }
            try requireHV(hv_vm_map(memory, ram.base, ram.size, UInt64(HV_MEMORY_READ)), "AP RAM")
            defer { hv_vm_unmap(ram.base, ram.size) }
            for p in ap.permissions where p.executable || p.writable {
                var flags = HV_MEMORY_READ | (p.executable ? HV_MEMORY_EXEC : HV_MEMORY_WRITE)
                if p.executable {
                    if mode == .dram || mode == .sprr { flags |= HV_MEMORY_WRITE }
                    sys_icache_invalidate(memory + Int(p.range.lowerBound - ram.base), p.range.count)
                }
                try requireHV(hv_vm_protect(p.range.lowerBound, p.range.count, UInt64(flags)), "protect \(p.name)")
            }
            let target = VPhoneFirmwareEntry.Target.application(bootArgs: ap.report.bootArgs, mode: mode)
            return try VPhoneFirmwareEntry.observe(target, member: "SPTM",
                                                   ipa: ap.report.entry, physical: ap.report.monitorBase,
                                                   virtual: nil, codeEnd: code.range.upperBound) {
                var changed = VPhoneFirmwareEntry.Changes()
                for (segment, snapshot) in snapshots {
                    let start = segment.range.lowerBound
                    let bytes = pointer + Int(start - ram.base)
                    try snapshot.withUnsafeBytes { original in
                        for offset in stride(from: 0, to: snapshot.count, by: page) {
                            if memcmp(bytes + offset, original.baseAddress! + offset, page) != 0 {
                                try ram.guestWrite(at: start + UInt64(offset), count: page)
                                if segment.executable { changed.text += 1 }
                                else { changed.data += 1 }
                            }
                        }
                    }
                }
                return changed
            }
        }
    }
}
