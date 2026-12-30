import Foundation
import Hypervisor

/// Isolate the first AP instruction stream. Only the entry text can run.
/// There is no MMIO, persistent storage or external debug interface.
enum VPhoneAPEntry {
    enum Mode: String, CaseIterable {
        case first = "ap-entry"
        case setup = "ap-setup"
        case dram = "ap-dram"
        case sprr = "ap-sprr"
        case pacStall = "ap-pac-stall"
        case pac = "ap-pac"
        case mmuVA41 = "ap-mmu-va41"
        case mmu = "ap-mmu"
        case initNoFP = "ap-init-nofp"
        case sptmInit = "ap-init"
        case dtHandoff = "ap-dt"
        case sprrLock = "ap-sprr-lock"
        case gxf = "ap-gxf"
        case cpuLock = "ap-cpu-lock"
        case sptmReady = "ap-sptm-ready"
        case uatHandoff = "ap-uat-handoff"
        case iommu = "ap-iommu"
        case txm = "ap-txm"
        case txmRun = "ap-txm-run"
        case xnu = "ap-xnu"
        case xnuAMX = "ap-xnu-amx"
        case xnuTopology = "ap-xnu-topology"
        case xnuVM = "ap-xnu-vm"
        case xnuSerial = "ap-xnu-serial"
        case xnuBootstrap = "ap-xnu-bootstrap"
        case xnuIOKit = "ap-xnu-iokit"

        var isXNUOrLater: Bool {
            switch self {
            case .xnu, .xnuAMX, .xnuTopology, .xnuVM, .xnuSerial, .xnuBootstrap, .xnuIOKit: true
            default: false
            }
        }

        var markBootCPURunning: Bool {
            switch self {
            case .xnuTopology, .xnuVM, .xnuSerial, .xnuBootstrap, .xnuIOKit: true
            default: false
            }
        }

        var seedEntropy: Bool {
            switch self {
            case .xnuBootstrap, .xnuIOKit: true
            default: false
            }
        }

        var seedNVRAM: Bool {
            switch self {
            case .xnuIOKit: true
            default: false
            }
        }

        var ramBytes: Int {
            switch self {
            case .xnuBootstrap, .xnuIOKit: 1024 << 20
            default: 256 << 20
            }
        }

        var shadowArenaPages: Int {
            switch self {
            case .xnuBootstrap, .xnuIOKit: 1024
            default: VPhoneAPShadow.arenaPages
            }
        }

        var allowNormalSPRRPerm: Bool {
            switch self {
            case .xnuBootstrap, .xnuIOKit: true
            default: false
            }
        }

        var handleVTimer: Bool {
            switch self {
            case .xnuBootstrap, .xnuIOKit: true
            default: false
            }
        }

        var allowGuestSyncVectors: Bool {
            switch self {
            case .xnuBootstrap, .xnuIOKit: true
            default: false
            }
        }

        var useShadowCache: Bool {
            switch self {
            case .xnuBootstrap, .xnuIOKit: true
            default: false
            }
        }

        var extendedBudget: Bool {
            switch self {
            case .xnuVM, .xnuSerial, .xnuBootstrap, .xnuIOKit: true
            default: false
            }
        }

        var commandLine: String {
            switch self {
            case .xnuSerial: "serial=3 debug=0x8"
            case .xnuBootstrap, .xnuIOKit: "serial=3 debug=0x8 -v"
            default: ""
            }
        }

        var writableEntryText: Bool {
            self != .first && self != .setup
        }

        var writableDRAM: Bool {
            switch self {
            case .dtHandoff, .sprrLock, .gxf, .cpuLock, .sptmReady, .uatHandoff, .iommu, .txm, .txmRun: true
            default: isXNUOrLater
            }
        }

        var sprrEnabled: Bool {
            writableEntryText && self != .dram
        }

        var allowTranslated: Bool {
            switch self {
            case .pac, .mmuVA41, .mmu, .initNoFP, .sptmInit, .dtHandoff, .sprrLock, .gxf,
                 .cpuLock, .sptmReady, .uatHandoff, .iommu, .txm, .txmRun: true
            default: isXNUOrLater
            }
        }

        var useT8110MIDR: Bool {
            switch self {
            case .mmuVA41, .mmu, .initNoFP, .sptmInit, .dtHandoff, .sprrLock, .gxf,
                 .cpuLock, .sptmReady, .uatHandoff, .iommu, .txm, .txmRun: true
            default: isXNUOrLater
            }
        }

        var enableFP: Bool {
            switch self {
            case .sptmInit, .dtHandoff, .sprrLock, .gxf, .cpuLock, .sptmReady, .uatHandoff, .iommu, .txm, .txmRun: true
            default: isXNUOrLater
            }
        }

        var includeBootProperties: Bool {
            switch self {
            case .dtHandoff, .sprrLock, .gxf, .cpuLock, .sptmReady, .uatHandoff, .iommu, .txm, .txmRun: true
            default: isXNUOrLater
            }
        }

        var includeUATCarveouts: Bool {
            switch self {
            case .uatHandoff, .iommu, .txm, .txmRun: true
            default: isXNUOrLater
            }
        }

        var includeDARTIDs: Bool {
            switch self {
            case .iommu, .txm, .txmRun: true
            default: isXNUOrLater
            }
        }

        var executablePayloads: Bool {
            self == .txm || self == .txmRun || isXNUOrLater
        }

        var shadowEnabled: Bool {
            self == .txmRun || isXNUOrLater
        }

        var keepShadowOnExit: Bool {
            isXNUOrLater
        }

        var includeUART: Bool {
            isXNUOrLater
        }

        var observeVectors: Bool {
            switch self {
            case .initNoFP, .dtHandoff, .sprrLock, .gxf, .cpuLock, .sptmReady, .uatHandoff, .iommu, .txm, .txmRun: true
            default: isXNUOrLater
            }
        }

        var apMMIOEnabled: Bool {
            switch self {
            case .sptmReady, .uatHandoff, .iommu, .txm, .txmRun: true
            default: isXNUOrLater
            }
        }

        var virtualBase: UInt64 {
            switch self {
            case .mmu, .initNoFP, .sptmInit, .dtHandoff, .sprrLock, .gxf,
                 .cpuLock, .sptmReady, .uatHandoff, .iommu, .txm, .txmRun: VPhoneAPMemory.d16VirtualBase
            default: isXNUOrLater ? VPhoneAPMemory.d16VirtualBase : VPhoneAPMemory.defaultVirtualBase
            }
        }

        var apSysRegsProfile: VPhoneAPSysRegs.Profile? {
            switch self {
            case .first, .setup, .dram, .sprr: nil
            case .pacStall: .init(apstsReady: false)
            case .pac: .init(apstsReady: true, pac: true)
            case .mmuVA41, .mmu: .init(apstsReady: true, pac: true, hid: true)
            case .initNoFP, .sptmInit, .dtHandoff: .init(apstsReady: true, pac: true, hid: true, counter: true)
            case .sprrLock: .init(apstsReady: true, pac: true, hid: true, counter: true, sprrExtended: true, el2: true)
            case .gxf: .init(apstsReady: true, pac: true, hid: true, counter: true, sprrExtended: true, el2: true, gxf: true)
            case .cpuLock, .sptmReady, .uatHandoff, .iommu:
                .init(apstsReady: true, pac: true, hid: true, counter: true, sprrExtended: true, el2: true, gxf: true, cpuLock: true)
            case .txm, .txmRun:
                .init(apstsReady: true, pac: true, hid: true, counter: true, sprrExtended: true, el2: true, gxf: true, cpuLock: true, txmDispatch: true)
            case .xnu:
                .init(apstsReady: true, pac: true, hid: true, counter: true, sprrExtended: true, el2: true, gxf: true, cpuLock: true, txmDispatch: true, xnuEarly: true)
            case .xnuAMX, .xnuTopology:
                .init(apstsReady: true, pac: true, hid: true, counter: true, sprrExtended: true, el2: true, gxf: true, cpuLock: true, txmDispatch: true, xnuEarly: true, xnuAMX: true)
            case .xnuVM:
                .init(apstsReady: true, pac: true, hid: true, counter: true, sprrExtended: true, el2: true, gxf: true, cpuLock: true, txmDispatch: true, xnuEarly: true, xnuAMX: true, xnuVM: true)
            case .xnuSerial:
                .init(apstsReady: true, pac: true, hid: true, counter: true, sprrExtended: true, el2: true, gxf: true, cpuLock: true, txmDispatch: true, xnuEarly: true, xnuAMX: true, xnuVM: true, xnuSerial: true)
            case .xnuBootstrap:
                .init(apstsReady: true, pac: true, hid: true, counter: true, sprrExtended: true, el2: true, gxf: true, cpuLock: true, txmDispatch: true, xnuEarly: true, xnuAMX: true, xnuVM: true, xnuSerial: true, xnuBootstrap: true)
            case .xnuIOKit:
                .init(apstsReady: true, pac: true, hid: true, counter: true, sprrExtended: true, el2: true, gxf: true, cpuLock: true, txmDispatch: true, xnuEarly: true, xnuAMX: true, xnuVM: true, xnuSerial: true, xnuBootstrap: true, xnuIOKit: true)
            }
        }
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
            let baseFlags = UInt64(mode.writableDRAM ? (HV_MEMORY_READ | HV_MEMORY_WRITE) : HV_MEMORY_READ)
            try requireHV(hv_vm_map(memory, ram.base, ram.size, baseFlags), "AP RAM")
            defer { hv_vm_unmap(ram.base, ram.size) }
            for p in ap.permissions where p.executable || p.writable {
                var flags = HV_MEMORY_READ | (p.executable ? HV_MEMORY_EXEC : HV_MEMORY_WRITE)
                if p.executable {
                    if mode.writableEntryText { flags |= HV_MEMORY_WRITE }
                    sys_icache_invalidate(memory + Int(p.range.lowerBound - ram.base), p.range.count)
                }
                try requireHV(hv_vm_protect(p.range.lowerBound, p.range.count, UInt64(flags)), "protect \(p.name)")
            }
            if mode.executablePayloads {
                let execNames = Set(["TXM-rx", "TXM-bx", "BootKC-rx", "BootKC-bx"])
                for region in ap.report.regions where execNames.contains(region.name) {
                    sys_icache_invalidate(memory + Int(region.address - ram.base), region.length)
                    let flags = UInt64(HV_MEMORY_READ | HV_MEMORY_WRITE | HV_MEMORY_EXEC)
                    try requireHV(hv_vm_protect(region.address, region.length, flags), "protect \(region.name)")
                }
            }
            let apMMIO = mode.apMMIOEnabled ? try VPhoneAPMMIO(deviceTree: ap.deviceTreeTemplate,
                                                               includeUART: mode.includeUART) : nil
            let apShadow: VPhoneAPShadow?
            if mode.shadowEnabled, let arenaBase = ap.shadowArenaBase {
                try requireHV(hv_vm_protect(arenaBase, ap.shadowArenaBytes, UInt64(HV_MEMORY_READ)),
                              "protect AP shadow arena")
                apShadow = try VPhoneAPShadow(arenaBase: arenaBase, arenaSize: ap.shadowArenaBytes)
            } else {
                apShadow = nil
            }
            let virtualBase: UInt64? = mode.allowTranslated ? (ap.virtualBase + (ap.report.monitorBase - ram.base)) : nil
            let target = VPhoneFirmwareEntry.Target.application(bootArgs: ap.report.bootArgs, mode: mode,
                                                                ramBase: ram.base, ramSize: ram.size,
                                                                ramPointer: pointer, mmio: apMMIO, shadow: apShadow)
            var obs = try VPhoneFirmwareEntry.observe(target, member: "SPTM",
                                                      ipa: ap.report.entry, physical: ap.report.monitorBase,
                                                      virtual: virtualBase, codeEnd: code.range.upperBound) {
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
            if mode.apSysRegsProfile != nil {
                // SPTM vpanic formats into static buffer at monitorBase + 0xfe084 when TPIDR_GL1 == 0.
                let panicOffset = Int(ap.report.monitorBase - ram.base) + 0xFE084
                if panicOffset >= 0, panicOffset + 256 <= ram.size {
                    let start = pointer.advanced(by: panicOffset).assumingMemoryBound(to: UInt8.self)
                    var length = 0
                    while length < 256 && start[length] != 0 { length += 1 }
                    if length > 0 {
                        let raw = Data(bytes: start, count: length)
                        if let text = String(data: raw, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
                           !text.isEmpty {
                            obs.apSysRegs?.panicMessage = text
                        }
                    }
                }
            }
            return obs
        }
    }
}
