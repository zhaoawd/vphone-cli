import Foundation

// MARK: - Isolated G14P UAT / PPL / AGX InitData Layout

/// Physical and virtual shared-region layout for isolated G14P UAT boot
/// (`GptB`, `PplB`, `Gx2S`) and AGX `endpoint 0x20` `InitData` probes.
/// All offsets, magics, and structures are derived directly from unmodified
/// D16AP `a000` / `b000` disassembly and the DeviceTree `sgx` window.
struct VPhoneGFXUATLayout {
    static let pageSize = VPhoneDeviceRAM.pageSize
    static let gptbatSize = pageSize
    static let pplSize = pageSize
    static let sharedDataPages = 13
    static let sharedDataBytes = sharedDataPages * pageSize
    static let sharedTablePages = 2
    static let sharedTableBytes = sharedTablePages * pageSize
    static let h11DataPages = 8
    static let h11DataBytes = h11DataPages * pageSize

    /// Offsets relative to `VPhoneASCPreload.isolatedBase` (`0x8_0000_0000`),
    /// placed cleanly above `el1ShadowBase` (`+0x20_0000`) and `gl1ShadowBase` (`+0x22_0000`).
    static let gptbatOffset: UInt64 = 0x24_0000
    static let pplOffset: UInt64 = 0x24_4000
    static let sharedDataOffset: UInt64 = 0x24_8000
    static let sharedL2Offset: UInt64 = 0x28_0000
    static let el1SharedShadowOffset: UInt64 = 0x29_0000
    static let gl1SharedShadowOffset: UInt64 = 0x2A_0000
    static let h11DataOffset: UInt64 = 0x2C_0000

    /// Unmodified `a000` / `b000` UAT/AGX protocol constants.
    static let pplHandoffMagic: UInt64 = 0x4B1D_0000_0000_0002
    static let initDataMagic: UInt64 = 0x0C8A_6052_8392_04C8
    static let initDataMessageTag: UInt64 = 0x0081_0000_0000_0000
    static let badMessageTag: UInt64 = 0x0080_0000_0000_0000
    static let sharedRegionVABase: UInt64 = 0xFFFF_FFA0_0000_0000
    static let fenderVA: UInt64 = 0xFFFF_FFA0_0100_0000
    static let sgxCoreVA: UInt64 = 0xFFFF_FFA0_0102_0000
    static let fenderL3Index = 1024
    static let sgxCoreL3Index = 1032
    static let sgxCoreRegionIndex = 17        // com.apple.AGXG14P core SGX register aperture (0x204000000, 0x20000)
    static let fenderRegionIndex = 31         // kAGFIPIORegionTypeFenderRegsGFenderCfg
    static let gmgifafRegionIndex = 32        // kAGFIPIORegionTypeGMGIFAFRegisters
    static let gcpmsRegionIndex = 34          // kAGFIPIORegionTypeFenderRegsGCPMS
    static let dfenderMGPURegionIndex = 40    // kAGFIPIORegionTypeFenderRegsDFenderMGPUCfg
    static let ioMappingsOffset = 0x640
    static let ioMappingStride = 40
    static let taDoorbellMessage: UInt64 = 0x0083_0000_0000_0000
    static let deviceControlDoorbellMessage: UInt64 = 0x0084_0000_0000_0000
    static let fwctrlDoorbellMessage: UInt64 = 0x0085_0000_0000_0000
    static let hostHaltDoorbellTag: UInt64 = 0x0086_0000_0000_0000
    static let hostHaltCookie: UInt64 = 0x0000_0481_2C00_4B1D
    static let hostHaltWrongCookie: UInt64 = 0x0000_0481_2C00_4B1E
    static let earlyWakeDoorbellMessage: UInt64 = 0x0087_0000_0000_0000
    static let badDoorbellMessage: UInt64 = 0x0088_0000_0000_0000
    static let deviceControlEarlyWakeCommand: UInt32 = 0x0A
    static let deviceControlDestroyQueueCommand: UInt32 = 0x29
    static let deviceControlBadCommand: UInt32 = 0x2C
    static let deviceControlMMUFlushCommand: UInt32 = 0x33
    static let destroyQueueEventTag: UInt64 = 0x4831_3154_4147_0001
    static let computeEventTag: UInt64 = 0x4831_3343_4C00_0001
    static let computeStampValue: UInt64 = 0x0000_0000_0000_0100
    static let computeControlStreamBase: UInt64 = 0x0000_0001_0000_4000
    static let taWorkEventTag: UInt64 = 0x4831_3354_4100_0001
    static let taWorkStampValue: UInt64 = 0x0000_0000_0000_0200
    static let taControlStreamBase: UInt64 = 0x0000_0001_0000_8000
    static let mmuFlushArgument: UInt32 = 0x11
    static let fwctrlRingHeaderOffset = 0x80
    static let fwctrlRingEntriesOffset = 0x100
    static let pplFlushSlotBaseOffset = 0x20
    static let pplFlushSlotStride = 24
    static let kernelFlushContext: UInt32 = 0x40
    static let inactiveUserFlushContext: UInt32 = 1

    /// H11 extended shared-data sub-page offsets (relative to `h11DataBase`, pages 13..20):
    /// - pages 0..2 (L3[13..15]): RegionD (48 KB, covering `+0x4be0`, `+0x6c44`, `+0x8a38`)
    /// - page 3 (L3[16]): DeviceControl TX ring entries (256 × 64 B)
    /// - page 4 (L3[17]): Control pointers, Event RX header, DestroyQueue struct, TA TX ring & TA channel
    /// - pages 5..6 (L3[18..19]): Event RX ring entries (256 × 72 B)
    /// - page 7 (L3[20]): TA work-queue slots & status scratch
    static let h11ControlPageOffset = 4 * pageSize
    static let h11DeviceControlReadPtrOffset = h11ControlPageOffset + 0x000
    static let h11DeviceControlCachedWritePtrOffset = h11ControlPageOffset + 0x040
    static let h11DeviceControlWritePtrOffset = h11ControlPageOffset + 0x080
    static let h11EventHeaderOffset = h11ControlPageOffset + 0x100
    static let h11DestroyQueueStructOffset = h11ControlPageOffset + 0x200
    static let h11TARingReadPtrOffset = h11ControlPageOffset + 0x300
    static let h11TARingCachedWritePtrOffset = h11ControlPageOffset + 0x340
    static let h11TARingWritePtrOffset = h11ControlPageOffset + 0x380
    static let h11TARingEntriesOffset = h11ControlPageOffset + 0x400
    static let h11TAChannelOffset = h11ControlPageOffset + 0x2000
    static let h11TAChannelStateOffset = h11ControlPageOffset + 0x2100
    static let h11TAChannelCmdRingOffset = h11ControlPageOffset + 0x2200
    static let h11TAChannelAuxOffset = h11ControlPageOffset + 0x2300
    static let h11TAMicroOpOffset = h11ControlPageOffset + 0x2400
    static let h11EventEntriesOffset = 5 * pageSize
    static let h11RegionDHaltCookieOffset = 0x4BF0
    static let h11RegionDHaltStateOffset = 0x4C00
    static let h11RegionDHaltFlagOffset = 0x4C10
    static let h11RegionDDAGInitFlagOffset = 0x4C24
    static let h11HaltStatusBlockOffset = 7 * pageSize + 0x3300
    /// H13 Compute/TA microsequence & stamp scratch sub-offsets in page 4 (`+0x2c00..+0x3fff`)
    /// and page 7 (`+0x2000..+0x2fff`), keeping H11/H12 offsets untouched.
    static let h13StampListHeadOffset = h11ControlPageOffset + 0x2C00
    static let h13StampNodeOffset = h11ControlPageOffset + 0x2C40
    static let h13AuxStructOffset = h11ControlPageOffset + 0x2D40
    static let h13ZeroFlagOffset = h11ControlPageOffset + 0x2E00
    static let h13WorkStamp64Offset = h11ControlPageOffset + 0x2E20
    static let h13WorkFWStamp32Offset = h11ControlPageOffset + 0x2E40
    static let h13ScratchOffset = h11ControlPageOffset + 0x2E80
    static let h13Regs32Offset = h11ControlPageOffset + 0x2F00
    static let h13Regs64Offset = h11ControlPageOffset + 0x2F80
    static let h13SceneOffset = h11ControlPageOffset + 0x3100
    static let h13StatusSlotsOffset = h11ControlPageOffset + 0x3200
    static let h13MicroseqOffset = h11ControlPageOffset + 0x3600
    static let h13ComputeRingReadPtrOffset = 7 * pageSize + 0x2C00
    static let h13ComputeRingCachedWritePtrOffset = 7 * pageSize + 0x2C40
    static let h13ComputeRingWritePtrOffset = 7 * pageSize + 0x2C80
    static let h13ComputeRingEntriesOffset = 7 * pageSize + 0x2CC0
    static let h13ComputeChannelOffset = 7 * pageSize + 0x3400
    static let h13ComputeChannelStateOffset = 7 * pageSize + 0x3500
    static let h13ComputeChannelCmdRingOffset = 7 * pageSize + 0x3600
    static let h13ComputeChannelAuxOffset = 7 * pageSize + 0x3700
    static let h13ComputeMicroOpOffset = 7 * pageSize + 0x3800

    /// Shared-region page flags using SPRR index 7 (EL1 rw-, GL1 rw-).
    static let sharedRAMLeafFlags: UInt64 = 0x0060_0000_0000_0743 // AttrIndx=0 (Normal WB), SH=IS, AF=1
    static let sharedMMIOLeafFlags: UInt64 = 0x0060_0000_0000_0447 // AttrIndx=1 (Device-nGnRnE), AF=1

    enum InitDataVariant: Equatable {
        case bootOnly
        case badMessage
        case badMagic
        case hostMapDisabled
        case minimal
        case fenderPower
        case fwctrlFlush(context: UInt32, pending: Bool)
        case badDoorbell
        case deviceControlEvent
        case deviceControlBadCommand
        case submitTA
        case deviceControlMMUFlush
        case earlyWakeGated
        case earlyWake
        case hostHaltBadCookie
        case hostHaltWait
        case hostHaltRecover
        case submitCompute
        case submitTAWork
    }

    struct PPLHandoff: Encodable, Equatable {
        let hostMagic: String
        let iopMagic: String
        let magicMatched: Bool
        let dekkerHostFlag: UInt8
        let dekkerIOPFlag: UInt8
        let dekkerTurn: UInt32
        let activeContext: UInt32
        let sleeping: UInt8
    }

    struct FWStatus: Encodable, Equatable {
        let bannerPrinted: UInt32
        let initStarted: UInt32
        let initComplete: UInt32
        let halted: UInt32
    }

    struct Report: Encodable, Equatable {
        let gptbatBase: String
        let pplBase: String
        let sharedL2Base: String
        let initDataVA: String
        let fenderVA: String
        let fenderPhysical: String
        let sgxCoreVA: String?
        let sgxCorePhysical: String?
        let pplHandoff: PPLHandoff
        let fwStatus: FWStatus
        let sharedDataChangedPages: Int
        let gptbatNonzeroBytes: Int
        let gpuPowerState: UInt32?
        let fwctrlReadPointer: UInt32?
        let fwctrlWritePointer: UInt32?
        let flushSlotContext: UInt32?
        let flushSlotState: UInt32?
        let deviceControlReadPointer: UInt32?
        let deviceControlCachedWritePointer: UInt32?
        let deviceControlWritePointer: UInt32?
        let deviceControlProcessedCount: UInt32?
        let eventRingReadPointer: UInt32?
        let eventRingWritePointer: UInt32?
        let eventType: UInt32?
        let eventPayload: String?
        let taRingReadPointer: UInt32?
        let taRingCachedWritePointer: UInt32?
        let taRingWritePointer: UInt32?
        let taChannelReadPointer: UInt32?
        let taChannelCachedWritePointer: UInt32?
        let taChannelWritePointer: UInt32?
        let haltCookie: String?
        let haltState: UInt32?
        let haltFlag: UInt32?
        let haltStatusState: UInt32?
        let haltStatusRequested: UInt32?
        let haltStatusAck: UInt32?
        let haltStatusCount: UInt32?
        let observedHaltStates: [UInt32]?
        let dagInitFlag: UInt32?
        let computeRingReadPointer: UInt32?
        let computeRingCachedWritePointer: UInt32?
        let computeRingWritePointer: UInt32?
        let computeChannelReadPointer: UInt32?
        let computeChannelCachedWritePointer: UInt32?
        let computeChannelWritePointer: UInt32?
        let workStamp64: String?
        let workFWStamp32: UInt32?
        let eventStamp64: String?
        let secondEventType: UInt32?
        let secondEventMask: String?
    }

    let gptbatBase: UInt64
    let pplBase: UInt64
    let sharedDataBase: UInt64
    let sharedL2Base: UInt64
    let el1SharedShadowBase: UInt64
    let gl1SharedShadowBase: UInt64
    let h11DataBase: UInt64?
    let fenderVA: UInt64
    let fenderPhysical: UInt64
    let sgxCoreVA: UInt64?
    let sgxCorePhysical: UInt64?
    let variant: InitDataVariant

    let initialPPL: Data
    let initialSharedData: Data
    let initialH11Data: Data?
    let sharedTables: Data

    var patchbayUAT: VPhoneGFXTableWindow.UAT {
        .init(gptbatBase: gptbatBase, pplBase: pplBase, sharedL2Base: sharedL2Base)
    }

    var shadowSharedRegion: VPhoneGFXShadowTables.SharedRegion {
        .init(guestL2Base: sharedL2Base, el1ShadowL2Base: el1SharedShadowBase,
              gl1ShadowL2Base: gl1SharedShadowBase, guestTables: sharedTables)
    }

    var externalWalkTable: VPhoneGFXWalk.ExternalTable {
        .init(l1Index: 2, base: sharedL2Base, tables: sharedTables)
    }

    /// 64-bit `endpoint 0x20` (`gfx_msgs`) payload sent by AP after `power == .online`
    /// and `STARTEP(32)`/`STARTEP(33)` are consumed, or `nil` for boot-only probes.
    var initMessage: UInt64? {
        let low44 = Self.sharedRegionVABase & ((UInt64(1) << 44) - 1)
        switch variant {
        case .bootOnly: return nil
        case .badMessage: return Self.badMessageTag | low44
        case .badMagic, .hostMapDisabled, .minimal, .fenderPower, .fwctrlFlush,
             .badDoorbell, .deviceControlEvent, .deviceControlBadCommand,
             .submitTA, .deviceControlMMUFlush, .earlyWakeGated, .earlyWake,
             .hostHaltBadCookie, .hostHaltWait, .hostHaltRecover,
             .submitCompute, .submitTAWork:
            return Self.initDataMessageTag | low44
        }
    }

    /// First `endpoint 0x21` doorbell sent by AP, or `nil` when unused.
    var doorbellMessage: UInt64? { doorbellMessages.first }

    /// Ordered `endpoint 0x21` (`gfx_ints`) doorbells sent by AP at successive
    /// online idle `WFI` points after AGX initialization completes.
    var doorbellMessages: [UInt64] {
        switch variant {
        case .fwctrlFlush: [Self.fwctrlDoorbellMessage]
        case .badDoorbell: [Self.badDoorbellMessage]
        case .deviceControlEvent, .deviceControlBadCommand, .deviceControlMMUFlush:
            [Self.deviceControlDoorbellMessage]
        case .submitTA, .submitCompute, .submitTAWork: [Self.taDoorbellMessage]
        case .earlyWakeGated: [Self.earlyWakeDoorbellMessage]
        case .earlyWake: [Self.deviceControlDoorbellMessage, Self.earlyWakeDoorbellMessage]
        case .hostHaltBadCookie: [Self.hostHaltDoorbellTag | Self.hostHaltWrongCookie]
        case .hostHaltWait: [Self.hostHaltDoorbellTag | Self.hostHaltCookie]
        case .hostHaltRecover: [Self.hostHaltDoorbellTag | Self.hostHaltCookie, Self.deviceControlDoorbellMessage]
        case .bootOnly, .badMessage, .badMagic, .hostMapDisabled, .minimal, .fenderPower:
            []
        }
    }

    /// Guest virtual address of `RegionD[+0x4c00]` (`haltState`) watched during
    /// `0x86` Host Halt observation/recovery probes, or `nil` when unused.
    var hostHaltStateVA: UInt64? {
        switch variant {
        case .hostHaltWait, .hostHaltRecover:
            Self.sharedRegionVABase + UInt64(Self.sharedDataPages * Self.pageSize + Self.h11RegionDHaltStateOffset)
        default:
            nil
        }
    }

    init(physical: UInt64, sgx: VPhoneD16Device?, variant: InitDataVariant) throws {
        let page = UInt64(Self.pageSize)
        let limit: UInt64 = 1 << 36
        let usesExtendedH11: Bool
        let mapsSGXCore: Bool
        switch variant {
        case .badDoorbell, .deviceControlEvent, .deviceControlBadCommand,
             .hostHaltBadCookie, .hostHaltWait:
            usesExtendedH11 = true
            mapsSGXCore = false
        case .submitTA, .deviceControlMMUFlush, .earlyWakeGated, .earlyWake, .hostHaltRecover,
             .submitCompute, .submitTAWork:
            usesExtendedH11 = true
            mapsSGXCore = true
        case .bootOnly, .badMessage, .badMagic, .hostMapDisabled, .minimal, .fenderPower, .fwctrlFlush:
            usesExtendedH11 = false
            mapsSGXCore = false
        }
        let requiredEnd = usesExtendedH11
            ? (Self.h11DataOffset + UInt64(Self.h11DataBytes))
            : (Self.gl1SharedShadowOffset + UInt64(Self.sharedTableBytes))
        guard page == 1 << 14, physical.isMultiple(of: page),
              physical <= limit - requiredEnd,
              let sgx, sgx.compatible == "gpu,t8110",
              sgx.base.isMultiple(of: page), sgx.size >= page,
              sgx.base < limit, sgx.size <= limit - sgx.base else {
            throw VPhoneT8110Error("Unsupported D16AP GFX UAT or SGX device window")
        }
        let usesGroundedFender: Bool
        switch variant {
        case .fenderPower, .badDoorbell, .deviceControlEvent, .deviceControlBadCommand,
             .submitTA, .deviceControlMMUFlush, .earlyWakeGated, .earlyWake,
             .hostHaltBadCookie, .hostHaltWait, .hostHaltRecover,
             .submitCompute, .submitTAWork:
            usesGroundedFender = true
        case let .fwctrlFlush(context, _):
            guard context <= Self.kernelFlushContext else {
                throw VPhoneT8110Error("Unsupported GFX UAT flush context")
            }
            usesGroundedFender = true
        case .bootOnly, .badMessage, .badMagic, .hostMapDisabled, .minimal:
            usesGroundedFender = false
        }
        if usesGroundedFender {
            guard sgx.windows.count >= 2,
                  sgx.windows[1].base == sgx.base + VPhoneGFXFenderIO.dfenderMGPUOffset,
                  sgx.windows[1].size >= 0x1_4000,
                  sgx.size >= VPhoneGFXFenderIO.gmgifafOffset + 0x1000 else {
                throw VPhoneT8110Error("Unsupported D16AP SGX Fender sub-region windows")
            }
        }
        if mapsSGXCore {
            guard sgx.size >= VPhoneGFXSGXIO.apertureSize else {
                throw VPhoneT8110Error("Unsupported D16AP SGX core aperture size")
            }
        }
        gptbatBase = physical + Self.gptbatOffset
        pplBase = physical + Self.pplOffset
        sharedDataBase = physical + Self.sharedDataOffset
        sharedL2Base = physical + Self.sharedL2Offset
        el1SharedShadowBase = physical + Self.el1SharedShadowOffset
        gl1SharedShadowBase = physical + Self.gl1SharedShadowOffset
        h11DataBase = usesExtendedH11 ? (physical + Self.h11DataOffset) : nil
        fenderVA = usesGroundedFender ? (Self.fenderVA + page) : Self.fenderVA
        fenderPhysical = usesGroundedFender ? (sgx.base + VPhoneGFXFenderIO.gfenderCfgOffset) : sgx.base
        sgxCoreVA = mapsSGXCore ? Self.sgxCoreVA : nil
        sgxCorePhysical = mapsSGXCore ? sgx.base : nil
        self.variant = variant

        var ppl = Data(count: Self.pplSize)
        ppl.putLE(Self.pplHandoffMagic, at: 0)
        if case let .fwctrlFlush(context, pending) = variant {
            let slot = Self.pplFlushSlotBaseOffset + Int(context) * Self.pplFlushSlotStride
            ppl.putLE(pending ? UInt32(1) : UInt32(0), at: slot)
            ppl.putLE(Self.sharedRegionVABase, at: slot + 0x08)
            ppl.putLE(page, at: slot + 0x10)
        }
        initialPPL = ppl

        var tables = Data(count: Self.sharedTableBytes)
        tables.putLE((sharedL2Base + page) | 0x403, at: 0)
        for i in 0 ..< Self.sharedDataPages {
            let pa = sharedDataBase + UInt64(i) * page
            tables.putLE(pa | Self.sharedRAMLeafFlags, at: Self.pageSize + i * 8)
        }
        if let h11Base = h11DataBase {
            for i in 0 ..< Self.h11DataPages {
                let pa = h11Base + UInt64(i) * page
                tables.putLE(pa | Self.sharedRAMLeafFlags,
                             at: Self.pageSize + (Self.sharedDataPages + i) * 8)
            }
        }
        if usesGroundedFender {
            // Exact com.apple.AGXG14P Fender sub-regions (0xfffffff007114e88):
            // L3[1024]: DFenderMGPUCfg (0x204d00000, 0x4000)
            // L3[1025..1027]: GFenderCfg (0x204d04000, 0xc000)
            // L3[1028]: GCPMS (0x204d10000, 0x4000)
            // L3[1029]: GMGIFAFRegisters 16KB granule (0x204d60000; VA +0x1000 -> 0x204d61000, 0x1000)
            let dfenderPA = sgx.base + VPhoneGFXFenderIO.dfenderMGPUOffset
            let gfenderPA = sgx.base + VPhoneGFXFenderIO.gfenderCfgOffset
            let gcpmsPA = sgx.base + VPhoneGFXFenderIO.gcpmsOffset
            let gmgifafPagePA = (sgx.base + VPhoneGFXFenderIO.gmgifafOffset) & ~(page - 1)
            tables.putLE(dfenderPA | Self.sharedMMIOLeafFlags, at: Self.pageSize + (Self.fenderL3Index + 0) * 8)
            for i in 0 ..< 3 {
                tables.putLE((gfenderPA + UInt64(i) * page) | Self.sharedMMIOLeafFlags,
                             at: Self.pageSize + (Self.fenderL3Index + 1 + i) * 8)
            }
            tables.putLE(gcpmsPA | Self.sharedMMIOLeafFlags, at: Self.pageSize + (Self.fenderL3Index + 4) * 8)
            tables.putLE(gmgifafPagePA | Self.sharedMMIOLeafFlags, at: Self.pageSize + (Self.fenderL3Index + 5) * 8)
        } else {
            tables.putLE(fenderPhysical | Self.sharedMMIOLeafFlags,
                         at: Self.pageSize + Self.fenderL3Index * 8)
        }
        if mapsSGXCore {
            // com.apple.AGXG14P region 17 (0x11): SGX core aperture (0x204000000, 0x20000 = 8 pages).
            let sgxPages = Int(VPhoneGFXSGXIO.apertureSize / page)
            for i in 0 ..< sgxPages {
                tables.putLE((sgx.base + UInt64(i) * page) | Self.sharedMMIOLeafFlags,
                             at: Self.pageSize + (Self.sgxCoreL3Index + i) * 8)
            }
        }
        sharedTables = tables

        var data = Data(count: Self.sharedDataBytes)
        var h11Data = usesExtendedH11 ? Data(count: Self.h11DataBytes) : nil
        func pageVA(_ index: Int) -> UInt64 { Self.sharedRegionVABase + UInt64(index) * page }
        func h11VA(_ byteOffset: Int) -> UInt64 { pageVA(Self.sharedDataPages) + UInt64(byteOffset) }
        func populateCoreInitData() {
            // Page 0: InitData header (0xc8 bytes copied by AGX main at a000 0x28ab8 / b000 0x28ab4).
            data.putLE(Self.initDataMagic, at: 0x00)
            data.putLE(pageVA(1), at: 0x18)      // RegionB (RuntimePointers)
            data.putLE(pageVA(3), at: 0x20)      // RegionC (FWConfig / TraceConfig)
            data.putLE(UInt32(1), at: 0x2C)      // host_mapped_fw_allocs_enabled
            data.putLE(pageVA(4), at: 0xA8)      // fwStatus (AGXFWStatus)
            data.putLE(pageVA(5), at: 0xB0)      // RegionD (2 pages: +0x0..+0x6c48)
            data.putLE(pageVA(7), at: 0xB8)      // RegionE
            data.putLE(pageVA(8), at: 0xC0)      // RegionF

            // Page 1: RegionB (RuntimePointers).
            let regionBOffset = 1 * Self.pageSize
            data.putLE(pageVA(2), at: regionBOffset + 0x00)  // HardwareDataA
            data.putLE(pageVA(11), at: regionBOffset + 0x10) // Stats
            // 13 TX/RX ring pointer pairs (+0x20..+0x1b0) pointing to mapped zero page.
            let zeroRingsVA = pageVA(12)
            for off in stride(from: 0x20, through: 0x1B0, by: 0x10) {
                data.putLE(zeroRingsVA, at: regionBOffset + off)
            }
            // Unaligned pointer at RegionB + 0x485 cleared at +0x6be0 during AGX init (a000 0x037a4).
            data.putLE(pageVA(9), at: regionBOffset + 0x485)
        }
        func setIOMapping(index: Int, phys: UInt64, virt: UInt64, size: UInt64) {
            let entry = 2 * Self.pageSize + Self.ioMappingsOffset + index * Self.ioMappingStride
            data.putLE(phys, at: entry + 0x00)
            data.putLE(virt, at: entry + 0x08)
            data.putLE(size, at: entry + 0x10)
        }
        func populateGroundedFender() {
            let regionBOffset = 1 * Self.pageSize
            let zeroRingsVA = pageVA(12)
            // Mapped status pointer dereferenced by AGX main post-handler check (a000 0x2ddcc).
            data.putLE(zeroRingsVA, at: regionBOffset + 0x26C)
            setIOMapping(index: Self.dfenderMGPURegionIndex,
                         phys: sgx.base + VPhoneGFXFenderIO.dfenderMGPUOffset,
                         virt: Self.fenderVA, size: page)
            setIOMapping(index: Self.fenderRegionIndex,
                         phys: sgx.base + VPhoneGFXFenderIO.gfenderCfgOffset,
                         virt: Self.fenderVA + page, size: 3 * page)
            setIOMapping(index: Self.gcpmsRegionIndex,
                         phys: sgx.base + VPhoneGFXFenderIO.gcpmsOffset,
                         virt: Self.fenderVA + 4 * page, size: page)
            let gmgifafSubPage = (sgx.base + VPhoneGFXFenderIO.gmgifafOffset) & (page - 1)
            setIOMapping(index: Self.gmgifafRegionIndex,
                         phys: sgx.base + VPhoneGFXFenderIO.gmgifafOffset,
                         virt: Self.fenderVA + 5 * page + gmgifafSubPage, size: 0x1000)
        }
        switch variant {
        case .bootOnly, .badMessage, .badMagic:
            break
        case .hostMapDisabled:
            data.putLE(Self.initDataMagic, at: 0)
        case .minimal:
            populateCoreInitData()
            setIOMapping(index: Self.fenderRegionIndex, phys: fenderPhysical, virt: Self.fenderVA, size: page)
        case .fenderPower, .fwctrlFlush:
            populateCoreInitData()
            populateGroundedFender()
            if case let .fwctrlFlush(context, _) = variant {
                // Enable GL1 command 0x21 (__rtk_mmu_uat_flush_request) in fwctrl handler (a000 0x292b8).
                let hwdataOffset = 2 * Self.pageSize
                data.putLE(UInt32(1), at: hwdataOffset + 0x1088)
                // RegionD +0x4be0/+0x4be8: fwctrl ring header (rptr=0, wptr=1) and 24-byte entry 0.
                let regionDOffset = 5 * Self.pageSize
                let zeroRingsVA = pageVA(12)
                data.putLE(zeroRingsVA + UInt64(Self.fwctrlRingHeaderOffset), at: regionDOffset + 0x4BE0)
                data.putLE(zeroRingsVA + UInt64(Self.fwctrlRingEntriesOffset), at: regionDOffset + 0x4BE8)
                let ringPageOffset = 12 * Self.pageSize
                data.putLE(UInt32(0), at: ringPageOffset + Self.fwctrlRingHeaderOffset)
                data.putLE(UInt32(1), at: ringPageOffset + Self.fwctrlRingHeaderOffset + 0x10)
                data.putLE(context, at: ringPageOffset + Self.fwctrlRingEntriesOffset + 0x0C)
            }
        case .badDoorbell, .deviceControlEvent, .deviceControlBadCommand,
             .submitTA, .deviceControlMMUFlush, .earlyWakeGated, .earlyWake,
             .hostHaltBadCookie, .hostHaltWait, .hostHaltRecover,
             .submitCompute, .submitTAWork:
            populateCoreInitData()
            populateGroundedFender()
            // Map InitData +0x08 (RegionA) to zero page so AGFAPowerHandlePowerUp's 0x8d9c sees count=0.
            data.putLE(pageVA(12), at: 0x08)
            // Dedicated 48 KB RegionD in H11 pages 0..2 (L3[13..15]) covering +0x4be0, +0x6c44, and +0x8a38.
            data.putLE(pageVA(Self.sharedDataPages), at: 0xB0)
            let regionBOffset = 1 * Self.pageSize
            let zeroRingsVA = pageVA(12)
            // Populate all 8-byte ring slots (+0x20..+0x1b8: rptr, cached_wptr, wptr, entries) so every ring is valid.
            for off in stride(from: 0x20, through: 0x1B8, by: 0x08) {
                data.putLE(zeroRingsVA, at: regionBOffset + off)
            }
            // Dedicated DeviceControl TX ring (+0x1a0..+0x1b8) and Event RX ring (+0x1c0/+0x1c8).
            data.putLE(h11VA(Self.h11DeviceControlReadPtrOffset), at: regionBOffset + 0x1A0)
            data.putLE(h11VA(Self.h11DeviceControlCachedWritePtrOffset), at: regionBOffset + 0x1A8)
            data.putLE(h11VA(Self.h11DeviceControlWritePtrOffset), at: regionBOffset + 0x1B0)
            data.putLE(h11VA(3 * Self.pageSize), at: regionBOffset + 0x1B8)
            data.putLE(h11VA(Self.h11EventHeaderOffset), at: regionBOffset + 0x1C0)
            data.putLE(h11VA(Self.h11EventEntriesOffset), at: regionBOffset + 0x1C8)
            // Safe mapped buffers for RegionB status pointers (+0x254, +0x25c, +0x264) and RegionD fwctrl (+0x4be0/+0x4be8).
            let scratchStatusVA = h11VA(7 * Self.pageSize + 0x3000)
            data.putLE(scratchStatusVA, at: regionBOffset + 0x254)
            data.putLE(scratchStatusVA + 0x100, at: regionBOffset + 0x25C)
            data.putLE(scratchStatusVA + 0x200, at: regionBOffset + 0x264)
            h11Data?.putLE(zeroRingsVA + UInt64(Self.fwctrlRingHeaderOffset), at: 0x4BE0)
            h11Data?.putLE(zeroRingsVA + UInt64(Self.fwctrlRingEntriesOffset), at: 0x4BE8)
            if mapsSGXCore {
                setIOMapping(index: Self.sgxCoreRegionIndex,
                             phys: sgx.base, virt: Self.sgxCoreVA, size: VPhoneGFXSGXIO.apertureSize)
            }
            switch variant {
            case .deviceControlEvent:
                let dcEntriesOffset = 3 * Self.pageSize
                h11Data?.putLE(Self.deviceControlDestroyQueueCommand, at: dcEntriesOffset + 0x00)
                h11Data?.putLE(h11VA(Self.h11DestroyQueueStructOffset), at: dcEntriesOffset + 0x04)
                h11Data?.putLE(Self.destroyQueueEventTag, at: dcEntriesOffset + 0x0C)
                // Fast-path DestroyQueue flag (queue[+1] == 0xff) emits Event RX type 0x0c + ep 0x20 0x0042_0000_0000_0000.
                h11Data?[Self.h11DestroyQueueStructOffset + 0x01] = 0xFF
            case .deviceControlBadCommand:
                let dcEntriesOffset = 3 * Self.pageSize
                h11Data?.putLE(Self.deviceControlBadCommand, at: dcEntriesOffset + 0x00)
            case .deviceControlMMUFlush:
                let dcEntriesOffset = 3 * Self.pageSize
                h11Data?.putLE(Self.deviceControlMMUFlushCommand, at: dcEntriesOffset + 0x00)
                h11Data?.putLE(Self.mmuFlushArgument, at: dcEntriesOffset + 0x08)
            case .submitTA:
                // Dedicated TA priority-0 TX ring at RegionB +0x20..+0x38.
                data.putLE(h11VA(Self.h11TARingReadPtrOffset), at: regionBOffset + 0x20)
                data.putLE(h11VA(Self.h11TARingCachedWritePtrOffset), at: regionBOffset + 0x28)
                data.putLE(h11VA(Self.h11TARingWritePtrOffset), at: regionBOffset + 0x30)
                data.putLE(h11VA(Self.h11TARingEntriesOffset), at: regionBOffset + 0x38)
                // 24-byte TX entry 0: channelPtr (+0x08), valid=0 (+0x10), wptr=1 (+0x14), slot=0 (+0x16), invalidate=1 (+0x17).
                h11Data?.putLE(h11VA(Self.h11TAChannelOffset), at: Self.h11TARingEntriesOffset + 0x08)
                h11Data?.putLE(UInt32(0), at: Self.h11TARingEntriesOffset + 0x10)
                h11Data?.putLE(UInt16(1), at: Self.h11TARingEntriesOffset + 0x14)
                h11Data?[Self.h11TARingEntriesOffset + 0x16] = 0
                h11Data?[Self.h11TARingEntriesOffset + 0x17] = 1
                // TA channel header (0x90 bytes), state (+0x50 capacity=16), aux scheduler state
                // (queue/pid indices 0xff/0xff so 0x108a8 allocates slots dynamically), command pointer
                // ring, and 8-byte micro-op 10 (0x0a: registers queue via 0x19144 -> 0x108a8).
                h11Data?.putLE(h11VA(Self.h11TAChannelStateOffset), at: Self.h11TAChannelOffset + 0x00)
                h11Data?.putLE(h11VA(Self.h11TAChannelCmdRingOffset), at: Self.h11TAChannelOffset + 0x08)
                h11Data?.putLE(h11VA(7 * Self.pageSize), at: Self.h11TAChannelOffset + 0x18)
                h11Data?.putLE(UInt32(1), at: Self.h11TAChannelOffset + 0x44)
                h11Data?.putLE(UInt32(0xFFFF_FFFF), at: Self.h11TAChannelOffset + 0x48)
                h11Data?.putLE(UInt32(0xFFFF_FFFF), at: Self.h11TAChannelOffset + 0x50)
                h11Data?.putLE(h11VA(Self.h11TAChannelAuxOffset), at: Self.h11TAChannelOffset + 0x7C)
                h11Data?[Self.h11TAChannelAuxOffset + 0x00] = 0xFF
                h11Data?[Self.h11TAChannelAuxOffset + 0x01] = 0xFF
                h11Data?.putLE(UInt32(16), at: Self.h11TAChannelStateOffset + 0x50)
                h11Data?.putLE(h11VA(Self.h11TAMicroOpOffset), at: Self.h11TAChannelCmdRingOffset + 0x00)
                h11Data?.putLE(UInt32(10), at: Self.h11TAMicroOpOffset + 0x00)
                h11Data?.putLE(UInt32(0), at: Self.h11TAMicroOpOffset + 0x04)
            case .earlyWakeGated:
                // Enable RegionC +0x78=1 and RegionE +0x684=1 while leaving firmware's internal
                // early-wake gate [0xec178] == 0 so doorbell 0x87 is gated off cleanly at 0x348d8.
                data.putLE(UInt32(1), at: 3 * Self.pageSize + 0x78)
                data.putLE(UInt32(1), at: 7 * Self.pageSize + 0x684)
                data.putLE(UInt32(1), at: 9 * Self.pageSize + 0xA4)
            case .earlyWake:
                // Two-step early-wake activation:
                // 1) DeviceControl cmd 0x0a (arg=1, a000/b000 0x43dc) sets [0xec178] = 1 on doorbell 0x84.
                // 2) Early-wake doorbell 0x87 passes 0x348d8 -> 0x35568 -> 0xdc7c -> 0xcdc4 -> AGFACREInit.
                data.putLE(UInt32(1), at: 3 * Self.pageSize + 0x78)
                data.putLE(UInt32(1), at: 7 * Self.pageSize + 0x684)
                data.putLE(UInt32(1), at: 9 * Self.pageSize + 0xA4)
                let dcEntriesOffset = 3 * Self.pageSize
                h11Data?.putLE(Self.deviceControlEarlyWakeCommand, at: dcEntriesOffset + 0x00)
                h11Data?.putLE(UInt32(1), at: dcEntriesOffset + 0x04)
            case .hostHaltBadCookie, .hostHaltWait, .hostHaltRecover:
                // Dedicated [RegionB+0x26c] host-halt status block and 44-bit RegionD[+0x4bf0] cookie.
                data.putLE(h11VA(Self.h11HaltStatusBlockOffset), at: regionBOffset + 0x26C)
                h11Data?.putLE(Self.hostHaltCookie, at: Self.h11RegionDHaltCookieOffset)
                if variant == .hostHaltRecover {
                    // Prepare post-recovery DeviceControl cmd 0x29 (DestroyQueue) to verify ep 0x21 re-registration.
                    let dcEntriesOffset = 3 * Self.pageSize
                    h11Data?.putLE(Self.deviceControlDestroyQueueCommand, at: dcEntriesOffset + 0x00)
                    h11Data?.putLE(h11VA(Self.h11DestroyQueueStructOffset), at: dcEntriesOffset + 0x04)
                    h11Data?.putLE(Self.destroyQueueEventTag, at: dcEntriesOffset + 0x0C)
                    h11Data?[Self.h11DestroyQueueStructOffset + 0x01] = 0xFF
                }
            case .submitCompute:
                // Enable G14P TA/3D/CL hardware slot masks in HardwareDataA (+0x2668/+0x266c/+0x2670 -> 0xed3fc..0xed404)
                // so 0x11bf8 preserves non-zero available_hw_slots in 0x9cfb8 + i*0xd0.
                let hwdataOffset = 2 * Self.pageSize
                data.putLE(UInt32(0x3), at: hwdataOffset + 0x2668)
                data.putLE(UInt32(0x5), at: hwdataOffset + 0x266C)
                data.putLE(UInt32(0x7), at: hwdataOffset + 0x2670)
                // Set RegionD[+0x4c24] = 1 so AGX power-up (0x2c650) executes 0x17fb4 to initialize
                // DAG queues and populate the 0xa91c0 PreProcessingCallback table, then clears it to 0.
                h11Data?.putLE(UInt32(1), at: Self.h11RegionDDAGInitFlagOffset)
                // Dedicated Priority-0 Compute TX ring at RegionB +0x60..+0x78.
                data.putLE(h11VA(Self.h13ComputeRingReadPtrOffset), at: regionBOffset + 0x60)
                data.putLE(h11VA(Self.h13ComputeRingCachedWritePtrOffset), at: regionBOffset + 0x68)
                data.putLE(h11VA(Self.h13ComputeRingWritePtrOffset), at: regionBOffset + 0x70)
                data.putLE(h11VA(Self.h13ComputeRingEntriesOffset), at: regionBOffset + 0x78)
                // 24-byte TX entry 0: channelPtr (+0x08), pipeType=2 (Compute) (+0x10), wptr=1 (+0x14), slot=0, inv=1.
                h11Data?.putLE(h11VA(Self.h13ComputeChannelOffset), at: Self.h13ComputeRingEntriesOffset + 0x08)
                h11Data?.putLE(UInt32(2), at: Self.h13ComputeRingEntriesOffset + 0x10)
                h11Data?.putLE(UInt16(1), at: Self.h13ComputeRingEntriesOffset + 0x14)
                h11Data?[Self.h13ComputeRingEntriesOffset + 0x16] = 0
                h11Data?[Self.h13ComputeRingEntriesOffset + 0x17] = 1
                // Empty BSD TAILQ_HEAD at stampListHead: first=0, last=&first (self).
                h11Data?.putLE(h11VA(Self.h13StampListHeadOffset), at: Self.h13StampListHeadOffset + 0x08)
                // Stamp node (+0x00 = &expectedCount (=1), +0x0c = completedCount (0->1)) for post-RetireStamp unlink (0x1e150).
                h11Data?.putLE(UInt32(1), at: Self.h13ScratchOffset + 0x40)
                h11Data?.putLE(h11VA(Self.h13ScratchOffset + 0x40), at: Self.h13StampNodeOffset + 0x00)
                h11Data?.putLE(UInt32(0), at: Self.h13StampNodeOffset + 0x0C)
                // Compute channel header (0x90 B), state (+0x50 capacity=16), aux (0xff/0xff), cmd ring -> micro-op 3.
                h11Data?.putLE(h11VA(Self.h13ComputeChannelStateOffset), at: Self.h13ComputeChannelOffset + 0x00)
                h11Data?.putLE(h11VA(Self.h13ComputeChannelCmdRingOffset), at: Self.h13ComputeChannelOffset + 0x08)
                h11Data?.putLE(h11VA(Self.h13StampListHeadOffset), at: Self.h13ComputeChannelOffset + 0x10)
                h11Data?.putLE(h11VA(7 * Self.pageSize), at: Self.h13ComputeChannelOffset + 0x18)
                h11Data?.putLE(UInt32(0), at: Self.h13ComputeChannelOffset + 0x30)
                h11Data?.putLE(UInt32(1), at: Self.h13ComputeChannelOffset + 0x44)
                h11Data?.putLE(UInt32(0), at: Self.h13ComputeChannelOffset + 0x48)
                h11Data?.putLE(UInt32(0xFFFF_FFFF), at: Self.h13ComputeChannelOffset + 0x50)
                h11Data?.putLE(h11VA(Self.h13ComputeChannelAuxOffset), at: Self.h13ComputeChannelOffset + 0x7C)
                h11Data?[Self.h13ComputeChannelAuxOffset + 0x00] = 0xFF
                h11Data?[Self.h13ComputeChannelAuxOffset + 0x01] = 0xFF
                h11Data?.putLE(UInt32(16), at: Self.h13ComputeChannelStateOffset + 0x50)
                h11Data?.putLE(h11VA(Self.h13ComputeMicroOpOffset), at: Self.h13ComputeChannelCmdRingOffset + 0x00)
                // Micro-op 3 (Compute, 0x358 B, 32-byte aligned).
                let clOp = Self.h13ComputeMicroOpOffset
                let clMicroseqLen: UInt32 = 0x16C + 0x04 + 0x84 + 0x4C
                h11Data?.putLE(UInt32(3), at: clOp + 0x00)
                h11Data?.putLE(UInt32(0), at: clOp + 0x0C)
                h11Data?.putLE(h11VA(Self.h13StampNodeOffset), at: clOp + 0x10)
                h11Data?.putLE(h11VA(Self.h13MicroseqOffset), at: clOp + 0x1E8)
                h11Data?.putLE(clMicroseqLen, at: clOp + 0x1F0)
                // 32-byte completion stamp entry at clOp+0x298: +0x00 = &fwStamp32, +0x10 = stampValue, +0x14 = eventSlot 0.
                h11Data?.putLE(h11VA(Self.h13WorkFWStamp32Offset), at: clOp + 0x298)
                h11Data?.putLE(UInt32(Self.computeStampValue), at: clOp + 0x2A8)
                h11Data?[clOp + 0x2AC] = 0
                h11Data?.putLE(h11VA(Self.h13ScratchOffset), at: clOp + 0x2B8)
                h11Data?.putLE(h11VA(Self.h13ScratchOffset), at: clOp + 0x2CC)
                h11Data?.putLE(h11VA(Self.h13ScratchOffset), at: clOp + 0x2D4)
                // Distinct CDM_CTRL_STREAM_START value at cdmRegs[+0x40] -> SGX +0x11840.
                h11Data?.putLE(Self.computeControlStreamBase, at: Self.h13Regs64Offset + 0x40)
                // Packed microsequence: StartCompute (0x16c) -> WaitForIdle (0x04) -> FinishCompute (0x84) -> RetireStamp (0x4c).
                let ms = Self.h13MicroseqOffset
                // 1) Opcode 11 (StartCompute, 0x16c B, x20 = ms + 0x04)
                h11Data?.putLE(UInt32(11), at: ms + 0x000)
                h11Data?.putLE(h11VA(Self.h13ScratchOffset), at: ms + 0x004)
                h11Data?.putLE(h11VA(Self.h13Regs64Offset), at: ms + 0x00C)
                h11Data?.putLE(h11VA(Self.h13StatusSlotsOffset), at: ms + 0x014)
                h11Data?.putLE(h11VA(Self.h13ComputeChannelOffset), at: ms + 0x01C)
                h11Data?.putLE(h11VA(Self.h13ZeroFlagOffset), at: ms + 0x03C)
                h11Data?.putLE(h11VA(Self.h13ZeroFlagOffset), at: ms + 0x158)
                // 2) Opcode 0 (WaitForIdle, 0x04 B: CDM IRQ bit 17 = 0x20000 << 6 = 0x0080_0000)
                h11Data?.putLE(UInt32(0x0080_0000), at: ms + 0x16C)
                // 3) Opcode 12 (FinishCompute, 0x84 B, x20 = ms + 0x174)
                let fc = ms + 0x170
                h11Data?.putLE(UInt32(12), at: fc + 0x00)
                h11Data?.putLE(h11VA(Self.h13StatusSlotsOffset), at: fc + 0x04)
                h11Data?.putLE(h11VA(Self.h13ComputeChannelOffset), at: fc + 0x0C)
                h11Data?.putLE(h11VA(Self.h13ScratchOffset), at: fc + 0x18)
                h11Data?.putLE(h11VA(Self.h13WorkFWStamp32Offset), at: fc + 0x2C)
                h11Data?.putLE(UInt32(Self.computeStampValue), at: fc + 0x34)
                h11Data?.putLE(h11VA(Self.h13ZeroFlagOffset), at: fc + 0x71)
                // 4) Opcode 14 (RetireStamp, 0x4c B)
                let rs = ms + 0x1F4
                h11Data?.putLE(UInt32(14), at: rs + 0x00)
                h11Data?.putLE(UInt32(0), at: rs + 0x04)
                h11Data?.putLE(Self.computeEventTag, at: rs + 0x10)
                h11Data?.putLE(Self.computeStampValue, at: rs + 0x18)
                h11Data?.putLE(UInt64(0), at: rs + 0x20)
                h11Data?.putLE(h11VA(Self.h13WorkStamp64Offset), at: rs + 0x28)
                h11Data?.putLE(h11VA(Self.h13WorkFWStamp32Offset), at: rs + 0x30)
                h11Data?.putLE(UInt32(Self.computeStampValue), at: rs + 0x38)
            case .submitTAWork:
                // Enable G14P TA/3D/CL hardware slot masks in HardwareDataA (+0x2668/+0x266c/+0x2670 -> 0xed3fc..0xed404).
                let hwdataOffset = 2 * Self.pageSize
                data.putLE(UInt32(0x3), at: hwdataOffset + 0x2668)
                data.putLE(UInt32(0x5), at: hwdataOffset + 0x266C)
                data.putLE(UInt32(0x7), at: hwdataOffset + 0x2670)
                // Set RegionD[+0x4c24] = 1 for DAG/PreProcessingCallback init on power-up.
                h11Data?.putLE(UInt32(1), at: Self.h11RegionDDAGInitFlagOffset)
                // Dedicated Priority-0 TA TX ring at RegionB +0x20..+0x38.
                data.putLE(h11VA(Self.h11TARingReadPtrOffset), at: regionBOffset + 0x20)
                data.putLE(h11VA(Self.h11TARingCachedWritePtrOffset), at: regionBOffset + 0x28)
                data.putLE(h11VA(Self.h11TARingWritePtrOffset), at: regionBOffset + 0x30)
                data.putLE(h11VA(Self.h11TARingEntriesOffset), at: regionBOffset + 0x38)
                // 24-byte TX entry 0: channelPtr (+0x08), pipeType=0 (TA) (+0x10), wptr=1 (+0x14), slot=0, inv=1.
                h11Data?.putLE(h11VA(Self.h11TAChannelOffset), at: Self.h11TARingEntriesOffset + 0x08)
                h11Data?.putLE(UInt32(0), at: Self.h11TARingEntriesOffset + 0x10)
                h11Data?.putLE(UInt16(1), at: Self.h11TARingEntriesOffset + 0x14)
                h11Data?[Self.h11TARingEntriesOffset + 0x16] = 0
                h11Data?[Self.h11TARingEntriesOffset + 0x17] = 1
                // Empty BSD TAILQ_HEAD at stampListHead: first=0, last=&first (self).
                h11Data?.putLE(h11VA(Self.h13StampListHeadOffset), at: Self.h13StampListHeadOffset + 0x08)
                // Stamp node (+0x00 = &expectedCount (=1), +0x0c = completedCount (0->1)) for post-RetireStamp unlink (0x1e150).
                h11Data?.putLE(UInt32(1), at: Self.h13ScratchOffset + 0x40)
                h11Data?.putLE(h11VA(Self.h13ScratchOffset + 0x40), at: Self.h13StampNodeOffset + 0x00)
                h11Data?.putLE(UInt32(0), at: Self.h13StampNodeOffset + 0x0C)
                // TA channel header (0x90 B), state (+0x50 capacity=16), aux (0xff/0xff), cmd ring -> micro-op 0.
                h11Data?.putLE(h11VA(Self.h11TAChannelStateOffset), at: Self.h11TAChannelOffset + 0x00)
                h11Data?.putLE(h11VA(Self.h11TAChannelCmdRingOffset), at: Self.h11TAChannelOffset + 0x08)
                h11Data?.putLE(h11VA(Self.h13StampListHeadOffset), at: Self.h11TAChannelOffset + 0x10)
                h11Data?.putLE(h11VA(7 * Self.pageSize), at: Self.h11TAChannelOffset + 0x18)
                h11Data?.putLE(UInt32(0), at: Self.h11TAChannelOffset + 0x30)
                h11Data?.putLE(UInt32(1), at: Self.h11TAChannelOffset + 0x44)
                h11Data?.putLE(UInt32(0xFFFF_FFFF), at: Self.h11TAChannelOffset + 0x48)
                h11Data?.putLE(UInt32(0xFFFF_FFFF), at: Self.h11TAChannelOffset + 0x50)
                h11Data?.putLE(h11VA(Self.h11TAChannelAuxOffset), at: Self.h11TAChannelOffset + 0x7C)
                h11Data?[Self.h11TAChannelAuxOffset + 0x00] = 0xFF
                h11Data?[Self.h11TAChannelAuxOffset + 0x01] = 0xFF
                h11Data?.putLE(UInt32(16), at: Self.h11TAChannelStateOffset + 0x50)
                h11Data?.putLE(h11VA(Self.h11TAMicroOpOffset), at: Self.h11TAChannelCmdRingOffset + 0x00)
                // Micro-op 0 (TA, 0x648 B, 32-byte aligned at h11TAMicroOpOffset = +0x2400).
                let taOp = Self.h11TAMicroOpOffset
                let taMicroseqLen: UInt32 = 0x19C + 0x04 + 0x9C + 0x4C
                h11Data?.putLE(UInt32(0), at: taOp + 0x00)
                h11Data?.putLE(UInt32(0), at: taOp + 0x0C)
                h11Data?.putLE(h11VA(Self.h13StampNodeOffset), at: taOp + 0x10)
                h11Data?.putLE(h11VA(Self.h13AuxStructOffset), at: taOp + 0x20)
                h11Data?.putLE(h11VA(Self.h13SceneOffset), at: taOp + 0x28)
                h11Data?.putLE(h11VA(Self.h13MicroseqOffset), at: taOp + 0x46C)
                h11Data?.putLE(taMicroseqLen, at: taOp + 0x474)
                // 32-byte completion stamp entry at taOp+0x584: +0x00 = &fwStamp32, +0x10 = stampValue, +0x14 = eventSlot 0.
                h11Data?.putLE(h11VA(Self.h13WorkFWStamp32Offset), at: taOp + 0x584)
                h11Data?.putLE(UInt32(Self.taWorkStampValue), at: taOp + 0x594)
                h11Data?[taOp + 0x598] = 0
                h11Data?.putLE(h11VA(Self.h13ScratchOffset), at: taOp + 0x5A4)
                h11Data?.putLE(h11VA(Self.h13ScratchOffset), at: taOp + 0x5D4)
                h11Data?.putLE(h11VA(Self.h13ScratchOffset), at: taOp + 0x5DC)
                // Distinct VDM_CTRL_STREAM_BASE value at taRegs64[+0xb8] -> SGX +0x11800.
                h11Data?.putLE(Self.taControlStreamBase, at: Self.h13Regs64Offset + 0xB8)
                // Packed microsequence: StartTA (0x19c) -> WaitForIdle (0x04) -> FinishTA (0x9c) -> RetireStamp (0x4c).
                let ms = Self.h13MicroseqOffset
                // 1) Opcode 5 (StartTA, 0x19c B, body = ms + 0x04)
                h11Data?.putLE(UInt32(5), at: ms + 0x000)
                h11Data?.putLE(h11VA(Self.h13Regs32Offset), at: ms + 0x004)
                h11Data?.putLE(h11VA(Self.h13Regs64Offset), at: ms + 0x00C)
                h11Data?.putLE(h11VA(Self.h13ZeroFlagOffset), at: ms + 0x014)
                h11Data?.putLE(h11VA(Self.h13SceneOffset), at: ms + 0x01C)
                h11Data?.putLE(h11VA(Self.h13StatusSlotsOffset), at: ms + 0x024)
                h11Data?.putLE(h11VA(Self.h11TAChannelOffset), at: ms + 0x02C)
                h11Data?.putLE(h11VA(Self.h13ZeroFlagOffset), at: ms + 0x034)
                h11Data?.putLE(h11VA(Self.h13ZeroFlagOffset), at: ms + 0x05C)
                h11Data?.putLE(h11VA(Self.h13ScratchOffset), at: ms + 0x064)
                // 2) Opcode 0 (WaitForIdle, 0x04 B: TA finished IRQ bit 2 = 0x04 << 6 = 0x0000_0100)
                h11Data?.putLE(UInt32(0x0000_0100), at: ms + 0x19C)
                // 3) Opcode 6 (FinishTA, 0x9c B, x21 = ms + 0x1a4)
                let ft = ms + 0x1A0
                h11Data?.putLE(UInt32(6), at: ft + 0x00)
                h11Data?.putLE(h11VA(Self.h13SceneOffset), at: ft + 0x04)
                h11Data?.putLE(h11VA(Self.h13AuxStructOffset), at: ft + 0x0C)
                h11Data?.putLE(h11VA(Self.h13StatusSlotsOffset), at: ft + 0x14)
                h11Data?.putLE(h11VA(Self.h11TAChannelOffset), at: ft + 0x1C)
                h11Data?.putLE(h11VA(Self.h13ZeroFlagOffset), at: ft + 0x24)
                h11Data?.putLE(h11VA(Self.h13ScratchOffset), at: ft + 0x34)
                h11Data?.putLE(h11VA(Self.h13WorkFWStamp32Offset), at: ft + 0x48)
                h11Data?.putLE(UInt32(Self.taWorkStampValue), at: ft + 0x50)
                // 4) Opcode 14 (RetireStamp, 0x4c B)
                let rs = ms + 0x23C
                h11Data?.putLE(UInt32(14), at: rs + 0x00)
                h11Data?.putLE(UInt32(0), at: rs + 0x04)
                h11Data?.putLE(Self.taWorkEventTag, at: rs + 0x10)
                h11Data?.putLE(Self.taWorkStampValue, at: rs + 0x18)
                h11Data?.putLE(UInt64(0), at: rs + 0x20)
                h11Data?.putLE(h11VA(Self.h13WorkStamp64Offset), at: rs + 0x28)
                h11Data?.putLE(h11VA(Self.h13WorkFWStamp32Offset), at: rs + 0x30)
                h11Data?.putLE(UInt32(Self.taWorkStampValue), at: rs + 0x38)
            case .badDoorbell:
                break
            default:
                break
            }
        }
        initialSharedData = data
        initialH11Data = h11Data
    }

    /// Byte offset inside `h11Data` whose 32-bit write pointer AP advances
    /// from `0` to `1` immediately before ringing `doorbellMessages[step]`
    /// at an online idle `WFI`, mirroring live AP driver ordering.
    func doorbellWritePointerOffset(step: Int) -> Int? {
        if variant == .hostHaltRecover {
            return step == 1 ? Self.h11DeviceControlWritePtrOffset : nil
        }
        guard step == 0 else { return nil }
        switch variant {
        case .deviceControlEvent, .deviceControlBadCommand, .deviceControlMMUFlush, .earlyWake:
            return Self.h11DeviceControlWritePtrOffset
        case .submitTA, .submitTAWork:
            return Self.h11TARingWritePtrOffset
        case .submitCompute:
            return Self.h13ComputeRingWritePtrOffset
        default:
            return nil
        }
    }

    func report(gptbat: Data, ppl: Data, sharedData: Data, h11Data: Data? = nil,
                observedHaltStates: [UInt32]? = nil) throws -> Report {
        guard gptbat.count == Self.gptbatSize, ppl.count == Self.pplSize,
              sharedData.count == Self.sharedDataBytes,
              (h11Data == nil) == (initialH11Data == nil),
              h11Data.map({ $0.count == Self.h11DataBytes }) ?? true else {
            throw VPhoneT8110Error("Invalid GFX UAT snapshot size")
        }
        func hex(_ value: UInt64) -> String { "0x" + String(value, radix: 16) }
        let hostMagic = ppl.u64(0x00)
        let iopMagic = ppl.u64(0x08)
        let handoff = PPLHandoff(hostMagic: hex(hostMagic),
                                 iopMagic: hex(iopMagic),
                                 magicMatched: hostMagic == Self.pplHandoffMagic && iopMagic == Self.pplHandoffMagic,
                                 dekkerHostFlag: ppl[0x10],
                                 dekkerIOPFlag: ppl[0x11],
                                 dekkerTurn: ppl.u32(0x14),
                                 activeContext: ppl.u32(0x18),
                                 sleeping: ppl[0x638])
        let statusOffset = 4 * Self.pageSize
        let status = FWStatus(bannerPrinted: sharedData.u32(statusOffset + 0x04),
                              initStarted: sharedData.u32(statusOffset + 0x10),
                              initComplete: sharedData.u32(statusOffset + 0x14),
                              halted: sharedData.u32(statusOffset + 0x1C))
        var changedPages = (0 ..< Self.sharedDataPages).filter { index in
            let range = (index * Self.pageSize) ..< ((index + 1) * Self.pageSize)
            return sharedData[range] != initialSharedData[range]
        }.count
        if let h11Data, let initialH11Data {
            changedPages += (0 ..< Self.h11DataPages).filter { index in
                let range = (index * Self.pageSize) ..< ((index + 1) * Self.pageSize)
                return h11Data[range] != initialH11Data[range]
            }.count
        }
        let gptbatNonzero = gptbat.count(where: { $0 != 0 })
        var gpuPowerState: UInt32?
        var fwctrlReadPointer: UInt32?
        var fwctrlWritePointer: UInt32?
        var flushSlotContext: UInt32?
        var flushSlotState: UInt32?
        var deviceControlReadPointer: UInt32?
        var deviceControlCachedWritePointer: UInt32?
        var deviceControlWritePointer: UInt32?
        var deviceControlProcessedCount: UInt32?
        var eventRingReadPointer: UInt32?
        var eventRingWritePointer: UInt32?
        var eventType: UInt32?
        var eventPayload: String?
        var taRingReadPointer: UInt32?
        var taRingCachedWritePointer: UInt32?
        var taRingWritePointer: UInt32?
        var taChannelReadPointer: UInt32?
        var taChannelCachedWritePointer: UInt32?
        var taChannelWritePointer: UInt32?
        var haltCookie: String?
        var haltState: UInt32?
        var haltFlag: UInt32?
        var haltStatusState: UInt32?
        var haltStatusRequested: UInt32?
        var haltStatusAck: UInt32?
        var haltStatusCount: UInt32?
        var haltStates: [UInt32]?
        var dagInitFlag: UInt32?
        var computeRingReadPointer: UInt32?
        var computeRingCachedWritePointer: UInt32?
        var computeRingWritePointer: UInt32?
        var computeChannelReadPointer: UInt32?
        var computeChannelCachedWritePointer: UInt32?
        var computeChannelWritePointer: UInt32?
        var workStamp64: String?
        var workFWStamp32: UInt32?
        var eventStamp64: String?
        var secondEventType: UInt32?
        var secondEventMask: String?
        switch variant {
        case .fenderPower, .badDoorbell, .earlyWakeGated:
            gpuPowerState = sharedData.u32(9 * Self.pageSize + 0x10)
        case let .fwctrlFlush(context, _):
            let ringPageOffset = 12 * Self.pageSize
            let slot = Self.pplFlushSlotBaseOffset + Int(context) * Self.pplFlushSlotStride
            gpuPowerState = sharedData.u32(9 * Self.pageSize + 0x10)
            fwctrlReadPointer = sharedData.u32(ringPageOffset + Self.fwctrlRingHeaderOffset)
            fwctrlWritePointer = sharedData.u32(ringPageOffset + Self.fwctrlRingHeaderOffset + 0x10)
            flushSlotContext = context
            flushSlotState = ppl.u32(slot)
        case .deviceControlEvent, .deviceControlBadCommand, .deviceControlMMUFlush, .earlyWake:
            gpuPowerState = sharedData.u32(9 * Self.pageSize + 0x10)
            if let h11Data {
                deviceControlReadPointer = h11Data.u32(Self.h11DeviceControlReadPtrOffset)
                deviceControlCachedWritePointer = h11Data.u32(Self.h11DeviceControlCachedWritePtrOffset)
                deviceControlWritePointer = h11Data.u32(Self.h11DeviceControlWritePtrOffset)
                deviceControlProcessedCount = h11Data.u32(0x8A38)
                if variant != .earlyWake {
                    eventRingReadPointer = h11Data.u32(Self.h11EventHeaderOffset)
                    eventRingWritePointer = h11Data.u32(Self.h11EventHeaderOffset + 0x20)
                    if (eventRingWritePointer ?? 0) > 0 {
                        eventType = h11Data.u32(Self.h11EventEntriesOffset + 0x00)
                        eventPayload = hex(h11Data.u64(Self.h11EventEntriesOffset + 0x04))
                    }
                }
            }
        case .submitTA:
            gpuPowerState = sharedData.u32(9 * Self.pageSize + 0x10)
            if let h11Data {
                taRingReadPointer = h11Data.u32(Self.h11TARingReadPtrOffset)
                taRingCachedWritePointer = h11Data.u32(Self.h11TARingCachedWritePtrOffset)
                taRingWritePointer = h11Data.u32(Self.h11TARingWritePtrOffset)
                taChannelReadPointer = h11Data.u32(Self.h11TAChannelOffset + 0x20)
                taChannelCachedWritePointer = h11Data.u32(Self.h11TAChannelOffset + 0x24)
                taChannelWritePointer = h11Data.u32(Self.h11TAChannelOffset + 0x28)
            }
        case .hostHaltBadCookie, .hostHaltWait, .hostHaltRecover:
            gpuPowerState = sharedData.u32(9 * Self.pageSize + 0x10)
            if let h11Data {
                haltCookie = hex(h11Data.u64(Self.h11RegionDHaltCookieOffset))
                haltState = h11Data.u32(Self.h11RegionDHaltStateOffset)
                haltFlag = h11Data.u32(Self.h11RegionDHaltFlagOffset)
                haltStatusState = h11Data.u32(Self.h11HaltStatusBlockOffset + 0x00)
                haltStatusRequested = h11Data.u32(Self.h11HaltStatusBlockOffset + 0x04)
                haltStatusAck = h11Data.u32(Self.h11HaltStatusBlockOffset + 0x08)
                haltStatusCount = h11Data.u32(Self.h11HaltStatusBlockOffset + 0x1C)
                haltStates = observedHaltStates
                if variant == .hostHaltRecover {
                    deviceControlReadPointer = h11Data.u32(Self.h11DeviceControlReadPtrOffset)
                    deviceControlCachedWritePointer = h11Data.u32(Self.h11DeviceControlCachedWritePtrOffset)
                    deviceControlWritePointer = h11Data.u32(Self.h11DeviceControlWritePtrOffset)
                    deviceControlProcessedCount = h11Data.u32(0x8A38)
                    eventRingReadPointer = h11Data.u32(Self.h11EventHeaderOffset)
                    eventRingWritePointer = h11Data.u32(Self.h11EventHeaderOffset + 0x20)
                    if (eventRingWritePointer ?? 0) > 0 {
                        eventType = h11Data.u32(Self.h11EventEntriesOffset + 0x00)
                        eventPayload = hex(h11Data.u64(Self.h11EventEntriesOffset + 0x04))
                    }
                }
            }
        case .submitCompute:
            gpuPowerState = sharedData.u32(9 * Self.pageSize + 0x10)
            if let h11Data {
                dagInitFlag = h11Data.u32(Self.h11RegionDDAGInitFlagOffset)
                computeRingReadPointer = h11Data.u32(Self.h13ComputeRingReadPtrOffset)
                computeRingCachedWritePointer = h11Data.u32(Self.h13ComputeRingCachedWritePtrOffset)
                computeRingWritePointer = h11Data.u32(Self.h13ComputeRingWritePtrOffset)
                computeChannelReadPointer = h11Data.u32(Self.h13ComputeChannelOffset + 0x20)
                computeChannelCachedWritePointer = h11Data.u32(Self.h13ComputeChannelOffset + 0x24)
                computeChannelWritePointer = h11Data.u32(Self.h13ComputeChannelOffset + 0x28)
                workStamp64 = hex(h11Data.u64(Self.h13WorkStamp64Offset))
                workFWStamp32 = h11Data.u32(Self.h13WorkFWStamp32Offset)
                eventRingReadPointer = h11Data.u32(Self.h11EventHeaderOffset)
                eventRingWritePointer = h11Data.u32(Self.h11EventHeaderOffset + 0x20)
                if (eventRingWritePointer ?? 0) > 0 {
                    eventType = h11Data.u32(Self.h11EventEntriesOffset + 0x00)
                    eventPayload = hex(h11Data.u64(Self.h11EventEntriesOffset + 0x04))
                    eventStamp64 = hex(h11Data.u64(Self.h11EventEntriesOffset + 0x0C))
                }
                if (eventRingWritePointer ?? 0) > 1 {
                    let secondOffset = Self.h11EventEntriesOffset + 72
                    secondEventType = h11Data.u32(secondOffset + 0x00)
                    secondEventMask = hex(h11Data.u64(secondOffset + 0x04))
                }
            }
        case .submitTAWork:
            gpuPowerState = sharedData.u32(9 * Self.pageSize + 0x10)
            if let h11Data {
                dagInitFlag = h11Data.u32(Self.h11RegionDDAGInitFlagOffset)
                taRingReadPointer = h11Data.u32(Self.h11TARingReadPtrOffset)
                taRingCachedWritePointer = h11Data.u32(Self.h11TARingCachedWritePtrOffset)
                taRingWritePointer = h11Data.u32(Self.h11TARingWritePtrOffset)
                taChannelReadPointer = h11Data.u32(Self.h11TAChannelOffset + 0x20)
                taChannelCachedWritePointer = h11Data.u32(Self.h11TAChannelOffset + 0x24)
                taChannelWritePointer = h11Data.u32(Self.h11TAChannelOffset + 0x28)
                workStamp64 = hex(h11Data.u64(Self.h13WorkStamp64Offset))
                workFWStamp32 = h11Data.u32(Self.h13WorkFWStamp32Offset)
                eventRingReadPointer = h11Data.u32(Self.h11EventHeaderOffset)
                eventRingWritePointer = h11Data.u32(Self.h11EventHeaderOffset + 0x20)
                if (eventRingWritePointer ?? 0) > 0 {
                    eventType = h11Data.u32(Self.h11EventEntriesOffset + 0x00)
                    eventPayload = hex(h11Data.u64(Self.h11EventEntriesOffset + 0x04))
                    eventStamp64 = hex(h11Data.u64(Self.h11EventEntriesOffset + 0x0C))
                }
                if (eventRingWritePointer ?? 0) > 1 {
                    let secondOffset = Self.h11EventEntriesOffset + 72
                    secondEventType = h11Data.u32(secondOffset + 0x00)
                    secondEventMask = hex(h11Data.u64(secondOffset + 0x04))
                }
            }
        case .bootOnly, .badMessage, .badMagic, .hostMapDisabled, .minimal:
            break
        }
        return Report(gptbatBase: hex(gptbatBase),
                      pplBase: hex(pplBase),
                      sharedL2Base: hex(sharedL2Base),
                      initDataVA: hex(Self.sharedRegionVABase),
                      fenderVA: hex(fenderVA),
                      fenderPhysical: hex(fenderPhysical),
                      sgxCoreVA: sgxCoreVA.map(hex),
                      sgxCorePhysical: sgxCorePhysical.map(hex),
                      pplHandoff: handoff,
                      fwStatus: status,
                      sharedDataChangedPages: changedPages,
                      gptbatNonzeroBytes: gptbatNonzero,
                      gpuPowerState: gpuPowerState,
                      fwctrlReadPointer: fwctrlReadPointer,
                      fwctrlWritePointer: fwctrlWritePointer,
                      flushSlotContext: flushSlotContext,
                      flushSlotState: flushSlotState,
                      deviceControlReadPointer: deviceControlReadPointer,
                      deviceControlCachedWritePointer: deviceControlCachedWritePointer,
                      deviceControlWritePointer: deviceControlWritePointer,
                      deviceControlProcessedCount: deviceControlProcessedCount,
                      eventRingReadPointer: eventRingReadPointer,
                      eventRingWritePointer: eventRingWritePointer,
                      eventType: eventType,
                      eventPayload: eventPayload,
                      taRingReadPointer: taRingReadPointer,
                      taRingCachedWritePointer: taRingCachedWritePointer,
                      taRingWritePointer: taRingWritePointer,
                      taChannelReadPointer: taChannelReadPointer,
                      taChannelCachedWritePointer: taChannelCachedWritePointer,
                      taChannelWritePointer: taChannelWritePointer,
                      haltCookie: haltCookie,
                      haltState: haltState,
                      haltFlag: haltFlag,
                      haltStatusState: haltStatusState,
                      haltStatusRequested: haltStatusRequested,
                      haltStatusAck: haltStatusAck,
                      haltStatusCount: haltStatusCount,
                      observedHaltStates: haltStates,
                      dagInitFlag: dagInitFlag,
                      computeRingReadPointer: computeRingReadPointer,
                      computeRingCachedWritePointer: computeRingCachedWritePointer,
                      computeRingWritePointer: computeRingWritePointer,
                      computeChannelReadPointer: computeChannelReadPointer,
                      computeChannelCachedWritePointer: computeChannelCachedWritePointer,
                      computeChannelWritePointer: computeChannelWritePointer,
                      workStamp64: workStamp64,
                      workFWStamp32: workFWStamp32,
                      eventStamp64: eventStamp64,
                      secondEventType: secondEventType,
                      secondEventMask: secondEventMask)
    }
}
