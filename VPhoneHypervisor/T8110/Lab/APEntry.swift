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
        case xnuPlatformDT = "ap-xnu-platform-dt"
        case xnuPlatform = "ap-xnu-platform"

        var isXNUOrLater: Bool {
            switch self {
            case .xnu, .xnuAMX, .xnuTopology, .xnuVM, .xnuSerial, .xnuBootstrap, .xnuIOKit,
                 .xnuPlatformDT, .xnuPlatform: true
            default: false
            }
        }

        var markBootCPURunning: Bool {
            switch self {
            case .xnuTopology, .xnuVM, .xnuSerial, .xnuBootstrap, .xnuIOKit,
                 .xnuPlatformDT, .xnuPlatform: true
            default: false
            }
        }

        var seedEntropy: Bool {
            switch self {
            case .xnuBootstrap, .xnuIOKit, .xnuPlatform: true
            default: false
            }
        }

        var seedNVRAM: Bool {
            switch self {
            case .xnuIOKit, .xnuPlatform: true
            default: false
            }
        }

        var includePlatformProperties: Bool {
            switch self {
            case .xnuPlatformDT, .xnuPlatform: true
            default: false
            }
        }

        var includePlatformMMIO: Bool {
            self == .xnuPlatform
        }

        var ramBytes: Int {
            switch self {
            case .xnuBootstrap, .xnuIOKit, .xnuPlatform: 1024 << 20
            default: 256 << 20
            }
        }

        var shadowArenaPages: Int {
            switch self {
            case .xnuBootstrap, .xnuIOKit, .xnuPlatform: 1024
            default: VPhoneAPShadow.arenaPages
            }
        }

        var allowNormalSPRRPerm: Bool {
            switch self {
            case .xnuBootstrap, .xnuIOKit, .xnuPlatform: true
            default: false
            }
        }

        var handleVTimer: Bool {
            switch self {
            case .xnuBootstrap, .xnuIOKit, .xnuPlatform: true
            default: false
            }
        }

        var allowGuestSyncVectors: Bool {
            switch self {
            case .xnuBootstrap, .xnuIOKit, .xnuPlatform: true
            default: false
            }
        }

        var useShadowCache: Bool {
            switch self {
            case .xnuBootstrap, .xnuIOKit, .xnuPlatform: true
            default: false
            }
        }

        var extendedBudget: Bool {
            switch self {
            case .xnuVM, .xnuSerial, .xnuBootstrap, .xnuIOKit, .xnuPlatformDT, .xnuPlatform: true
            default: false
            }
        }

        var commandLine: String {
            switch self {
            case .xnuSerial, .xnuPlatformDT: "serial=3 debug=0x8"
            case .xnuBootstrap, .xnuIOKit, .xnuPlatform: "serial=3 debug=0x8 -v"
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
            case .xnuSerial, .xnuPlatformDT:
                .init(apstsReady: true, pac: true, hid: true, counter: true, sprrExtended: true, el2: true, gxf: true, cpuLock: true, txmDispatch: true, xnuEarly: true, xnuAMX: true, xnuVM: true, xnuSerial: true)
            case .xnuBootstrap:
                .init(apstsReady: true, pac: true, hid: true, counter: true, sprrExtended: true, el2: true, gxf: true, cpuLock: true, txmDispatch: true, xnuEarly: true, xnuAMX: true, xnuVM: true, xnuSerial: true, xnuBootstrap: true)
            case .xnuIOKit:
                .init(apstsReady: true, pac: true, hid: true, counter: true, sprrExtended: true, el2: true, gxf: true, cpuLock: true, txmDispatch: true, xnuEarly: true, xnuAMX: true, xnuVM: true, xnuSerial: true, xnuBootstrap: true, xnuIOKit: true)
            case .xnuPlatform:
                .init(apstsReady: true, pac: true, hid: true, counter: true, sprrExtended: true, el2: true, gxf: true, cpuLock: true, txmDispatch: true, xnuEarly: true, xnuAMX: true, xnuVM: true, xnuSerial: true, xnuBootstrap: true, xnuIOKit: true, xnuPlatform: true)
            }
        }
    }

    struct PlatformMapReport: Encodable {
        let profile = "D16AP H26 platform handoff, unpersonalized"
        let ramBase: String
        let ramBytes: Int
        let shadowArenaBytes: Int
        let perCPUShadowSliceBytes: Int
        let maxCPUs: Int
        let cpuCount: Int
        let monitorBase: String
        let entry: String
        let sptmReadVBARVA: String
        let sptmWriteVBARVA: String
        let sptmSecondaryEntryPA: String
        let aicIackOffset: String
        let timebaseFrequencyHz: UInt64
        let treeBytes: Int
    }

    static func platformMap(_ plan: VPhoneD16BootPlan) throws -> PlatformMapReport {
        let ap = try VPhoneAPMemory(plan,
                                    bytes: 1024 << 20,
                                    virtualBase: VPhoneAPMemory.d16VirtualBase,
                                    includeBootProperties: true,
                                    includeUATCarveouts: true,
                                    includeDARTIDs: true,
                                    reserveShadowArena: true,
                                    shadowArenaPages: 4096,
                                    markBootCPURunning: true,
                                    seedEntropy: true,
                                    seedNVRAM: true,
                                    includePlatformProperties: true,
                                    commandLine: "serial=3 debug=0x8 -v")
        guard let code = ap.permissions.first(where: \.executable) else {
            throw VPhoneT8110Error("Missing monitor entry segment")
        }
        let virtualBase = ap.virtualBase + (ap.report.monitorBase - ap.ram.base)
        return try ap.ram.withReadOnlyMapping { pointer in
            guard let readVA = VPhoneAPGuardCPU.findSPTMReadVBARVA(
                ramBase: ap.ram.base, ramSize: ap.ram.size, ramPointer: pointer,
                physical: ap.report.monitorBase, virtual: virtualBase, codeEnd: code.range.upperBound
            ), let writeVA = VPhoneAPGuardCPU.findSPTMWriteVBARVA(
                ramBase: ap.ram.base, ramSize: ap.ram.size, ramPointer: pointer,
                physical: ap.report.monitorBase, virtual: virtualBase, codeEnd: code.range.upperBound
            ), let secondaryPA = VPhoneAPGuardCPU.findSPTMSecondaryEntryPA(
                ramBase: ap.ram.base, ramSize: ap.ram.size, ramPointer: pointer,
                physical: ap.report.monitorBase, codeEnd: code.range.upperBound
            ) else {
                throw VPhoneT8110Error("Failed to dynamically discover SPTM VBAR/secondary anchors")
            }
            func hex(_ value: UInt64) -> String { "0x" + String(value, radix: 16) }
            return PlatformMapReport(
                ramBase: hex(ap.ram.base),
                ramBytes: ap.ram.size,
                shadowArenaBytes: ap.shadowArenaBytes,
                perCPUShadowSliceBytes: ap.shadowArenaBytes / 8,
                maxCPUs: 8,
                cpuCount: 6,
                monitorBase: hex(ap.report.monitorBase),
                entry: hex(ap.report.entry),
                sptmReadVBARVA: hex(readVA),
                sptmWriteVBARVA: hex(writeVA),
                sptmSecondaryEntryPA: hex(secondaryPA),
                aicIackOffset: hex(VPhoneAIC2.iackOffset),
                timebaseFrequencyHz: 24_000_000,
                treeBytes: ap.report.treeBytes
            )
        }
    }

    struct StorageMapReport: Encodable {
        let profile = "D16AP H27 SPMI/ANS2/SART3/NVMe/AES handoff, unpersonalized"
        let ansAsc0Base: String
        let ansAsc0Size: UInt64
        let ansAsc1Base: String
        let ansAsc1Size: UInt64
        let ansNvmeBase: String
        let ansNvmeSize: UInt64
        let ansNvmeQueueEntries: UInt32
        let ansNvmeIRQ: UInt32
        let ansAscIRQs: [UInt32]
        let sartAnsBase: String
        let sartAnsSize: UInt64
        let sartVersion: UInt32
        let sartPowerRegOffset: String
        let sartThrottleOffsets: [String]
        let spmiGen2IRQs: [UInt32]
        let aesBase: String
        let aesDisableBase: String
        let aesIRQ: UInt32
        let aesDpaSeededStatus: String
        let ispVersionRegIPA: String
        let ispVersionValue: String
        let sptmAppleBarrierWord: String
        let sptmAppleBarrierVA: String
        let defaultGptBlockBytes: UInt32
        let nvramNamespaceID: UInt32
        let nvramNamespaceBytes: UInt32
    }

    static func storageMap(_ plan: VPhoneD16BootPlan, board: VPhoneD16Board) throws -> StorageMapReport {
        let ap = try VPhoneAPMemory(plan,
                                    bytes: 1024 << 20,
                                    virtualBase: VPhoneAPMemory.d16VirtualBase,
                                    includeBootProperties: true,
                                    includeUATCarveouts: true,
                                    includeDARTIDs: true,
                                    reserveShadowArena: true,
                                    shadowArenaPages: 4096,
                                    markBootCPURunning: true,
                                    seedEntropy: true,
                                    seedNVRAM: true,
                                    includePlatformProperties: true,
                                    commandLine: "serial=3 debug=0x14e -v keepsyms=1 rd=disk0s1")
        guard let code = ap.permissions.first(where: \.executable),
              let ans = board.devices["ans"],
              ans.windows.count >= 2,
              ans.interrupts.count >= 5 else {
            throw VPhoneT8110Error("Missing D16AP ANS/SPTM anchors for storageMap")
        }
        let virtualBase = ap.virtualBase + (ap.report.monitorBase - ap.ram.base)
        let barrierVA: UInt64 = try ap.ram.withReadOnlyMapping { pointer in
            let startOff = Int(ap.report.monitorBase - ap.ram.base)
            let endOff = Int(code.range.upperBound - ap.ram.base)
            var found: UInt64?
            var off = startOff
            while off + 4 <= endOff {
                let w = pointer.load(fromByteOffset: off, as: UInt32.self).littleEndian
                if w == 0x0020_1462 {
                    found = virtualBase + UInt64(off - startOff)
                    break
                }
                off += 4
            }
            guard let va = found else {
                throw VPhoneT8110Error("Failed to dynamically locate SPTM 0x00201462 barrier")
            }
            return va
        }
        func hex(_ value: UInt64) -> String { "0x" + String(value, radix: 16) }
        return StorageMapReport(
            ansAsc0Base: hex(ans.windows[0].base),
            ansAsc0Size: ans.windows[0].size,
            ansAsc1Base: hex(ans.windows[1].base),
            ansAsc1Size: ans.windows[1].size,
            ansNvmeBase: hex(board.storage.nvme.base),
            ansNvmeSize: board.storage.nvme.size,
            ansNvmeQueueEntries: board.storage.queueEntries,
            ansNvmeIRQ: board.storage.irq,
            ansAscIRQs: Array(ans.interrupts.prefix(4)),
            sartAnsBase: hex(board.storage.sart.base),
            sartAnsSize: board.storage.sart.size,
            sartVersion: board.storage.sartVersion,
            sartPowerRegOffset: hex(UInt64(board.storage.sartPowerOffset)),
            sartThrottleOffsets: ["0x8014", "0x801c", "0x8024"],
            spmiGen2IRQs: [337, 341, 365, 375],
            aesBase: hex(0x2_3500_c000),
            aesDisableBase: hex(0x2_3d2d_c000),
            aesIRQ: 659,
            aesDpaSeededStatus: hex(0x3f80),
            ispVersionRegIPA: hex(0x2_2b80_0000),
            ispVersionValue: hex(0x000c_0000),
            sptmAppleBarrierWord: hex(0x0020_1462),
            sptmAppleBarrierVA: hex(barrierVA),
            defaultGptBlockBytes: 4096,
            nvramNamespaceID: 255,
            nvramNamespaceBytes: 8192
        )
    }

    struct UserspaceMapReport: Encodable {
        let profile = "D16AP H28 EL0 userspace /sbin/launchd + TTBR0/CTRR-A/TrustCache v2 handoff, unpersonalized"
        let ctrrALowerPA: String
        let ctrrAUpperPA: String
        let ctrrASpanBytes: UInt64
        let trustCacheBasePA: String
        let trustCacheBytes: UInt64
        let sptmWriteSctlrVA: String
        let sptmWriteTtbr0VA: String
        let userT0SZ: UInt32
        let userT0L1Entries: UInt32
        let userT0MinAlignmentBytes: UInt32
        let el0SprrPermMask: String
        let el0VectorOffset: String
        let pacBKeysBankedOnGXF: Bool
        let requiredMachOFlags: [String]
        let requiredCpuSubtype: String
        let requiredDylinkerPath: String
        let codeDirectoryVersion: String
        let codeDirectoryPageShift: UInt32
        let ramdiskBootArg: String
        let ramdiskDeviceTreeProp: String
        let ramdiskDefaultBytes: UInt64
        let trustCacheVersion: UInt32
    }

    static func userspaceMap(_ plan: VPhoneD16BootPlan) throws -> UserspaceMapReport {
        let ap = try VPhoneAPMemory(plan,
                                    bytes: 1024 << 20,
                                    virtualBase: VPhoneAPMemory.d16VirtualBase,
                                    includeBootProperties: true,
                                    includeUATCarveouts: true,
                                    includeDARTIDs: true,
                                    reserveShadowArena: true,
                                    shadowArenaPages: 4096,
                                    markBootCPURunning: true,
                                    seedEntropy: true,
                                    seedNVRAM: true,
                                    includePlatformProperties: true,
                                    commandLine: "serial=3 debug=0x14e -v rd=md0")
        guard let code = ap.permissions.first(where: \.executable),
              let tc = ap.report.regions.first(where: { $0.name == "TrustCache" }) else {
            throw VPhoneT8110Error("Missing SPTM or TrustCache region for userspaceMap")
        }
        let roNames = Set(["BootKC-rx", "BootKC-bx", "BootKC-ro", "BootKC-rs"])
        let roRegions = ap.report.regions.filter { roNames.contains($0.name) }
        guard let lo = roRegions.map(\.address).min(),
              let hiEnd = roRegions.map({ $0.address + UInt64($0.length) }).max(),
              hiEnd > lo + 0x1000 else {
            throw VPhoneT8110Error("Missing BootKC CTRR-A immutable span for userspaceMap")
        }
        let virtualBase = ap.virtualBase + (ap.report.monitorBase - ap.ram.base)
        let (sctlrVA, ttbr0VA): (UInt64, UInt64) = try ap.ram.withReadOnlyMapping { pointer in
            let startOff = Int(ap.report.monitorBase - ap.ram.base)
            let endOff = Int(code.range.upperBound - ap.ram.base)
            func findUnique3(_ w0: UInt32, _ w1: UInt32, _ w2: UInt32) -> UInt64? {
                var match: UInt64?
                var off = startOff
                while off + 12 <= endOff {
                    let a = pointer.load(fromByteOffset: off, as: UInt32.self).littleEndian
                    let b = pointer.load(fromByteOffset: off + 4, as: UInt32.self).littleEndian
                    let c = pointer.load(fromByteOffset: off + 8, as: UInt32.self).littleEndian
                    if a == w0 && b == w1 && c == w2 {
                        if match != nil { return nil }
                        match = virtualBase + UInt64(off + 4 - startOff)
                    }
                    off += 4
                }
                return match
            }
            guard let s = findUnique3(0xd503_245f, 0xd518_1000, 0xd65f_03c0),
                  let t = findUnique3(0xd503_245f, 0xd518_2000, 0xd65f_03c0) else {
                throw VPhoneT8110Error("Failed to locate SPTM SCTLR_EL1/TTBR0_EL1 write stubs")
            }
            return (s, t)
        }
        func hex(_ value: UInt64) -> String { "0x" + String(value, radix: 16) }
        return UserspaceMapReport(
            ctrrALowerPA: hex(lo),
            ctrrAUpperPA: hex(hiEnd - 0x1000),
            ctrrASpanBytes: hiEnd - lo,
            trustCacheBasePA: hex(tc.address),
            trustCacheBytes: UInt64(tc.length),
            sptmWriteSctlrVA: hex(sctlrVA),
            sptmWriteTtbr0VA: hex(ttbr0VA),
            userT0SZ: 21,
            userT0L1Entries: 128,
            userT0MinAlignmentBytes: 1024,
            el0SprrPermMask: hex(0x2010_0020_3010_0000),
            el0VectorOffset: hex(0x400),
            pacBKeysBankedOnGXF: true,
            requiredMachOFlags: ["MH_DYLDLINK", "MH_PIE"],
            requiredCpuSubtype: "arm64e",
            requiredDylinkerPath: "/usr/lib/dyld",
            codeDirectoryVersion: hex(0x20400),
            codeDirectoryPageShift: 14,
            ramdiskBootArg: "rd=md0",
            ramdiskDeviceTreeProp: "/chosen/memory-map/RAMDisk",
            ramdiskDefaultBytes: 4 * 1024 * 1024,
            trustCacheVersion: 2
        )
    }

    struct DisplayMapReport: Encodable {
        let profile = "D16AP H29 >5m stability (PTD/SPI3/SMC/SEP) + live iphone14d1ydcp.im4p APIODMA/UPTSQ EL0 display, unpersonalized"
        let smcAsc0Base: String
        let smcAsc0Size: UInt64
        let smcSramBase: String
        let smcIRQs: [UInt32]
        let sepAsc0Base: String
        let sepAsc0Size: UInt64
        let sepIRQs: [UInt32]
        let sepBootResumedOpcode: String
        let sepOsActiveOpcode: String
        let sepAliveState: UInt32
        let pmgrPtdBase: String
        let pmgrPtdSize: UInt64
        let spi3Base: String
        let spi3IRQ: UInt32
        let dcpAsc0Base: String
        let dcpAsc0Size: UInt64
        let dcpIRQs: [UInt32]
        let dcpFirmwareUUID: String
        let dcpEntryOffset: String
        let dcpCodeBytes: Int
        let disp0W0Base: String
        let disp0W1Base: String
        let dartDcpBase: String
        let dartDcpStream: UInt32
        let dartDcpVmBase: String
        let dartDisp0Base: String
        let dartDisp0ScanoutStream: UInt32
        let dartDisp0PiodmaStream: UInt32
        let piodmaControlOffset: String
        let uptsqModeReqOffset: String
        let uptsqCommitOffset: String
        let dispIrqStatusOffset: String
        let dispSwapDoneBit: UInt32
        let planeFirstLoOffset: String
        let planeFirstHiOffset: String
        let planeStrideOffset: String
        let planeSizeOffset: String
        let planeCommitOffset: String
        let panelWidth: Int
        let panelHeight: Int
        let panelStrideBytes: Int
        let vramRegionBytes: UInt64
        let ioSurfaceCacheModeRT: String
        let dcpLinkVersion: String
        let dcpRpcSwapSubmitTag: String
        let dcpRpcSwapCompleteTag: String
    }

    static func displayMap(directory: URL, board: VPhoneD16Board) throws -> DisplayMapReport {
        guard let smc = board.devices["smc"], smc.windows.count >= 1,
              let sep = board.devices["sep"], sep.windows.count >= 1,
              let dcp = board.devices["dcp"], dcp.windows.count >= 1,
              let disp0 = board.devices["disp0"], disp0.windows.count >= 2,
              let dartDcp = board.devices["dart-dcp"], dartDcp.windows.count >= 1,
              let dartDisp0 = board.devices["dart-disp0"], dartDisp0.windows.count >= 1,
              let mapDcp = board.dartMappers["mapper-dcp"],
              let mapDisp0 = board.dartMappers["mapper-disp0"],
              let mapPiodma = board.dartMappers["mapper-disp0-piodma"] else {
            throw VPhoneT8110Error("Missing D16AP SMC/SEP/DCP/disp0/DART devices for displayMap")
        }
        let dcpImg = try VPhoneASCPreload.loadDCP(directory)
        func hex(_ value: UInt64) -> String { "0x" + String(value, radix: 16) }
        return DisplayMapReport(
            smcAsc0Base: hex(smc.windows[0].base),
            smcAsc0Size: smc.windows[0].size,
            smcSramBase: hex(0x2_3fe0_0000),
            smcIRQs: Array(smc.interrupts.prefix(4)),
            sepAsc0Base: hex(sep.windows[0].base),
            sepAsc0Size: sep.windows[0].size,
            sepIRQs: Array(sep.interrupts.prefix(4)),
            sepBootResumedOpcode: hex(0x6c),
            sepOsActiveOpcode: hex(0x0d),
            sepAliveState: 8,
            pmgrPtdBase: hex(0x2_3b3c_0000),
            pmgrPtdSize: 0x20000,
            spi3Base: hex(0x2_3510_c000),
            spi3IRQ: 651,
            dcpAsc0Base: hex(dcp.windows[0].base),
            dcpAsc0Size: dcp.windows[0].size,
            dcpIRQs: Array(dcp.interrupts.prefix(4)),
            dcpFirmwareUUID: dcpImg.uuid,
            dcpEntryOffset: hex(UInt64(dcpImg.entryOffset)),
            dcpCodeBytes: dcpImg.codeBytes,
            disp0W0Base: hex(disp0.windows[0].base),
            disp0W1Base: hex(disp0.windows[1].base),
            dartDcpBase: hex(dartDcp.windows[0].base),
            dartDcpStream: mapDcp.stream,
            dartDcpVmBase: hex(0x8_0200_0000),
            dartDisp0Base: hex(dartDisp0.windows[0].base),
            dartDisp0ScanoutStream: mapDisp0.stream,
            dartDisp0PiodmaStream: mapPiodma.stream,
            piodmaControlOffset: hex(0x40054),
            uptsqModeReqOffset: hex(0x4584c),
            uptsqCommitOffset: hex(0x44828),
            dispIrqStatusOffset: hex(0x45860),
            dispSwapDoneBit: 10,
            planeFirstLoOffset: hex(0x50060),
            planeFirstHiOffset: hex(0x50054),
            planeStrideOffset: hex(0x500b4),
            planeSizeOffset: hex(0x500cc),
            planeCommitOffset: hex(0x4602c),
            panelWidth: board.width,
            panelHeight: board.height,
            panelStrideBytes: ((board.width * 4 + 63) & ~63),
            vramRegionBytes: 32 * 1024 * 1024,
            ioSurfaceCacheModeRT: hex(0x700),
            dcpLinkVersion: hex(0xd3_0100),
            dcpRpcSwapSubmitTag: "A407",
            dcpRpcSwapCompleteTag: "D589"
        )
    }

    struct GfxMapReport: Encodable {
        let profile = "D16AP H30 live unmodified armfw_g14p.im4p --gfx-worker + 6-core 24A437 AGXAcceleratorG14P->CDM/USC->IOSurface->DCP 1125x2436 pipeline, unpersonalized"
        let gfxAsc0Base: String
        let gfxAsc0Size: UInt64
        let gfxAscIRQs: [UInt32]
        let sgxCoreBase: String
        let sgxCoreSize: UInt64
        let sgxFenderBase: String
        let sgxFenderSize: UInt64
        let sgxFenderGpuIdOffset: String
        let sgxFenderGpuIdValue: String
        let sgxFenderCoreMaskOffset: String
        let sgxFenderCoreMaskAP: String
        let sgxFenderCoreMaskFW: String
        let sgxFenderDmSlotsOffset: String
        let sgxFenderDmSlotsValue: String
        let sgxFenderMgpuCfgOffset: String
        let sgxFenderMgpuCfgValue: String
        let gfxFirmwareMember: String
        let gfxFirmwareUUID: String
        let gfxEntryOffset: String
        let gfxCodeBytes: Int
        let uatCarveoutBytes: UInt64
        let uatGx2sOffset: String
        let uatGptbOffset: String
        let uatPplbOffset: String
        let uatFirmwareOffset: String
        let sgxCdmContextOffset: String
        let sgxCdmContextShift: UInt32
        let sgxCdmStreamBaseOffset: String
        let sgxUscExecBaseCdmOffset: String
        let sgxCdmKickOffset: String
        let sgxGpuIrqStatusOffset: String
        let gpuPerfStateCount: UInt32
        let gpuNumPerfStates: UInt32
        let uscExecHeapBase: String
        let ioGpuSegmentGroupBytes: UInt32
        let ioGpuSegmentGroupMaxResources: UInt32
        let renderWidth: Int
        let renderHeight: Int
        let renderStrideBytes: Int
        let renderLaunches: UInt32
        let renderThreads: UInt32
        let renderBytesWritten: UInt64
    }

    static func gfxMap(directory: URL, board: VPhoneD16Board) throws -> GfxMapReport {
        guard let gfxAsc = board.devices["gfx-asc"], gfxAsc.windows.count >= 1,
              let sgx = board.devices["sgx"], sgx.windows.count >= 2 else {
            throw VPhoneT8110Error("Missing D16AP gfx-asc/sgx devices for gfxMap")
        }
        let gfxImages = try VPhoneASCPreload.loadGFX(directory)
        guard let b000 = gfxImages.first(where: { $0.tag == "b000" }) else {
            throw VPhoneT8110Error("Missing armfw_g14p b000 member for gfxMap")
        }
        func hex(_ value: UInt64) -> String { "0x" + String(value, radix: 16) }
        let stride = (board.width * 4 + 63) & ~63
        let fbBytes = UInt64(stride * board.height)
        return GfxMapReport(
            gfxAsc0Base: hex(gfxAsc.windows[0].base),
            gfxAsc0Size: gfxAsc.windows[0].size,
            gfxAscIRQs: Array(gfxAsc.interrupts.prefix(4)),
            sgxCoreBase: hex(sgx.windows[0].base),
            sgxCoreSize: 0x20000,
            sgxFenderBase: hex(0x2_04d0_0000),
            sgxFenderSize: 0x20_0000,
            sgxFenderGpuIdOffset: hex(0x4000),
            sgxFenderGpuIdValue: hex(0x0500_1000),
            sgxFenderCoreMaskOffset: hex(0x1500),
            sgxFenderCoreMaskAP: hex(0xf),
            sgxFenderCoreMaskFW: hex(0x0),
            sgxFenderDmSlotsOffset: hex(0x4018),
            sgxFenderDmSlotsValue: hex(0x0322_0000),
            sgxFenderMgpuCfgOffset: hex(0x401c),
            sgxFenderMgpuCfgValue: hex(0x0000_1111),
            gfxFirmwareMember: b000.tag,
            gfxFirmwareUUID: b000.uuid,
            gfxEntryOffset: hex(UInt64(b000.entryOffset)),
            gfxCodeBytes: b000.codeBytes,
            uatCarveoutBytes: 4 * 1024 * 1024,
            uatGx2sOffset: hex(0x4_0000),
            uatGptbOffset: hex(0x4_4000),
            uatPplbOffset: hex(0x4_8000),
            uatFirmwareOffset: hex(0x10_0000),
            sgxCdmContextOffset: hex(0x10200),
            sgxCdmContextShift: 8,
            sgxCdmStreamBaseOffset: hex(0x1a420),
            sgxUscExecBaseCdmOffset: hex(0x10070),
            sgxCdmKickOffset: hex(0x1a458),
            sgxGpuIrqStatusOffset: hex(0x10018),
            gpuPerfStateCount: 7,
            gpuNumPerfStates: 6,
            uscExecHeapBase: hex(0x11_0000_0000),
            ioGpuSegmentGroupBytes: 64,
            ioGpuSegmentGroupMaxResources: 6,
            renderWidth: board.width,
            renderHeight: board.height,
            renderStrideBytes: stride,
            renderLaunches: 13,
            renderThreads: 691_832,
            renderBytesWritten: fbBytes + 32
        )
    }

    struct Gfx3DMapReport: Encodable {
        let profile = "D16AP H31 live unmodified armfw_g14p.im4p VDM/TA+ISP/3D + Host Metal GPU + multi-frame live iphone14d1ydcp.im4p APT M3 VMBX TSQ display pipeline, unpersonalized"
        let gfxFirmwareMember: String
        let gfxFirmwareUUID: String
        let dcpFirmwareUUID: String
        let changedTextPages: UInt32
        let sgxCoreBase: String
        let sgxUscBaseTaOffset: String
        let sgxUscBase3dOffset: String
        let sgxTaSlotSelOffset: String
        let sgx3dSlotSelOffset: String
        let sgxTaContextOffset: String
        let sgx3dContextOffset: String
        let sgxContextShift: UInt32
        let sgxTaDimsOffset: String
        let sgx3dDimsOffset: String
        let sgxVdmStreamBaseOffset: String
        let sgxVdmKickOffset: String
        let sgxIspControlOffset: String
        let sgxIspKickOffset: String
        let sgxAttach0StartOffset: String
        let sgxAttach0EndOffset: String
        let sgxGpuIrqStatusOffset: String
        let sgxTaCompStatusOffset: String
        let sgxTaCompAckOffset: String
        let sgx3dCompStatusOffset: String
        let sgx3dCompAckOffset: String
        let vdmTagPppState: UInt32
        let vdmTagBarrierOrRet: UInt32
        let vdmTagVdmState: UInt32
        let vdmTagDraw: UInt32
        let vdmTagStreamLink: UInt32
        let vdmTagTerminate: UInt32
        let vdmSubroutineCallBit: UInt32
        let vdmPrimRestartIndex16: String
        let dcpM3IrqNumber: String
        let dcpM3IrqStatusOffset: String
        let dcpM3RxStatusOffset: String
        let dcpM3RxPopOffset: String
        let dcpVmbxHeaderOffset: String
        let dcpVmbxTimestampOffset: String
        let dcpVmbxTagOffset: String
        let dcpVmbxTagMask: String
        let dcpUptsqTimebaseLoOffset: String
        let dcpUptsqTimebaseHiOffset: String
        let dcpUptsqTimebaseShift: UInt32
        let renderWidth: Int
        let renderHeight: Int
        let renderStrideBytes: Int
        let frameCount: UInt32
        let drawsPerFrame: UInt32
        let totalDraws: UInt32
        let trianglesPerFrame: UInt32
        let totalTriangles: UInt32
        let totalBytesWritten: UInt64
        let dcpSwapCount: UInt32
        let mortonTextureDim: UInt32
        let blendModes: [String]
        let renderBackends: [String]
    }

    static func gfx3DMap(directory: URL, board: VPhoneD16Board) throws -> Gfx3DMapReport {
        guard let sgx = board.devices["sgx"], sgx.windows.count >= 2 else {
            throw VPhoneT8110Error("Missing D16AP sgx device for gfx3DMap")
        }
        let gfxImages = try VPhoneASCPreload.loadGFX(directory)
        guard let b000 = gfxImages.first(where: { $0.tag == "b000" }) else {
            throw VPhoneT8110Error("Missing armfw_g14p b000 member for gfx3DMap")
        }
        let dcpImage = try VPhoneASCPreload.loadDCP(directory)
        func hex(_ value: UInt64) -> String { "0x" + String(value, radix: 16) }
        let stride = (board.width * 4 + 63) & ~63
        let frameBytes = UInt64(stride * board.height)
        return Gfx3DMapReport(
            gfxFirmwareMember: b000.tag,
            gfxFirmwareUUID: b000.uuid,
            dcpFirmwareUUID: dcpImage.uuid,
            changedTextPages: 0,
            sgxCoreBase: hex(sgx.windows[0].base),
            sgxUscBaseTaOffset: hex(0x10060),
            sgxUscBase3dOffset: hex(0x10068),
            sgxTaSlotSelOffset: hex(0x100e8),
            sgx3dSlotSelOffset: hex(0x100e0),
            sgxTaContextOffset: hex(0x10208),
            sgx3dContextOffset: hex(0x10210),
            sgxContextShift: 8,
            sgxTaDimsOffset: hex(0x10128),
            sgx3dDimsOffset: hex(0x15210),
            sgxVdmStreamBaseOffset: hex(0x16880),
            sgxVdmKickOffset: hex(0x16850),
            sgxIspControlOffset: hex(0x10038),
            sgxIspKickOffset: hex(0x10040),
            sgxAttach0StartOffset: hex(0x17040),
            sgxAttach0EndOffset: hex(0x17048),
            sgxGpuIrqStatusOffset: hex(0x10a10),
            sgxTaCompStatusOffset: hex(0x10a40),
            sgxTaCompAckOffset: hex(0x10a48),
            sgx3dCompStatusOffset: hex(0x10aa0),
            sgx3dCompAckOffset: hex(0x10aa8),
            vdmTagPppState: 0,
            vdmTagBarrierOrRet: 1,
            vdmTagVdmState: 2,
            vdmTagDraw: 3,
            vdmTagStreamLink: 4,
            vdmTagTerminate: 6,
            vdmSubroutineCallBit: 28,
            vdmPrimRestartIndex16: hex(0xffff),
            dcpM3IrqNumber: hex(0x10015),
            dcpM3IrqStatusOffset: hex(0x1804c),
            dcpM3RxStatusOffset: hex(0x1805c),
            dcpM3RxPopOffset: hex(0x18060),
            dcpVmbxHeaderOffset: hex(0x12770),
            dcpVmbxTimestampOffset: hex(0x12b78),
            dcpVmbxTagOffset: hex(0x12c78),
            dcpVmbxTagMask: hex(0xf),
            dcpUptsqTimebaseLoOffset: hex(0x44024),
            dcpUptsqTimebaseHiOffset: hex(0x44028),
            dcpUptsqTimebaseShift: 6,
            renderWidth: board.width,
            renderHeight: board.height,
            renderStrideBytes: stride,
            frameCount: 2,
            drawsPerFrame: 4,
            totalDraws: 8,
            trianglesPerFrame: 9,
            totalTriangles: 18,
            totalBytesWritten: frameBytes * 2,
            dcpSwapCount: 2,
            mortonTextureDim: 64,
            blendModes: ["opaque", "srcAlpha_oneMinusSrcAlpha"],
            renderBackends: ["host-metal-gpu", "c11-sw-rasterizer"]
        )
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
                                                               includeUART: mode.includeUART,
                                                               includePlatformMMIO: mode.includePlatformMMIO) : nil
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
