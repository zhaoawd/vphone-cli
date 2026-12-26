import Foundation
import Hypervisor

/// Isolate the first AP instruction stream. Only the entry text can run,
/// only monitor data can change. No MMIO or external debug interface.
enum VPhoneAPEntry {
    static func run(_ ap: VPhoneAPMemory, setup: Bool) throws -> VPhoneFirmwareEntry.Observation {
        let ram = ap.ram
        let page = VPhoneDeviceRAM.pageSize
        guard let code = ap.permissions.first(where: \.executable) else {
            throw VPhoneT8110Error("Missing monitor entry segment")
        }
        let writable = try ap.permissions.filter(\.writable).map { p in
            (p.range.lowerBound, try ram.copy(at: p.range.lowerBound, count: p.range.count))
        }
        return try ram.withReadOnlyMapping { pointer in
            let memory = UnsafeMutableRawPointer(mutating: pointer)
            try requireHV(hv_vm_create(nil), "create isolated AP")
            defer { hv_vm_destroy() }
            try requireHV(hv_vm_map(memory, ram.base, ram.size, UInt64(HV_MEMORY_READ)), "AP RAM")
            defer { hv_vm_unmap(ram.base, ram.size) }
            for p in ap.permissions where p.executable || p.writable {
                let flags = HV_MEMORY_READ | (p.executable ? HV_MEMORY_EXEC : HV_MEMORY_WRITE)
                if p.executable {
                    sys_icache_invalidate(memory + Int(p.range.lowerBound - ram.base), p.range.count)
                }
                try requireHV(hv_vm_protect(p.range.lowerBound, p.range.count, UInt64(flags)), "protect \(p.name)")
            }
            let target = VPhoneFirmwareEntry.Target.application(bootArgs: ap.report.bootArgs, setup: setup)
            return try VPhoneFirmwareEntry.observe(target, member: "SPTM",
                                                   ipa: ap.report.entry, physical: ap.report.monitorBase,
                                                   virtual: nil, codeEnd: code.range.upperBound) {
                var changed = 0
                for (start, snapshot) in writable {
                    let bytes = pointer + Int(start - ram.base)
                    try snapshot.withUnsafeBytes { original in
                        for offset in stride(from: 0, to: snapshot.count, by: page) {
                            if memcmp(bytes + offset, original.baseAddress! + offset, page) != 0 {
                                try ram.guestWrite(at: start + UInt64(offset), count: page)
                                changed += 1
                            }
                        }
                    }
                }
                return changed
            }
        }
    }
}
