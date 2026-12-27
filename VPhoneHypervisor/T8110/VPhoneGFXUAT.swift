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

    /// Offsets relative to `VPhoneASCPreload.isolatedBase` (`0x8_0000_0000`),
    /// placed cleanly above `el1ShadowBase` (`+0x20_0000`) and `gl1ShadowBase` (`+0x22_0000`).
    static let gptbatOffset: UInt64 = 0x24_0000
    static let pplOffset: UInt64 = 0x24_4000
    static let sharedDataOffset: UInt64 = 0x24_8000
    static let sharedL2Offset: UInt64 = 0x28_0000
    static let el1SharedShadowOffset: UInt64 = 0x29_0000
    static let gl1SharedShadowOffset: UInt64 = 0x2A_0000

    /// Unmodified `a000` / `b000` UAT/AGX protocol constants.
    static let pplHandoffMagic: UInt64 = 0x4B1D_0000_0000_0002
    static let initDataMagic: UInt64 = 0x0C8A_6052_8392_04C8
    static let initDataMessageTag: UInt64 = 0x0081_0000_0000_0000
    static let badMessageTag: UInt64 = 0x0080_0000_0000_0000
    static let sharedRegionVABase: UInt64 = 0xFFFF_FFA0_0000_0000
    static let fenderVA: UInt64 = 0xFFFF_FFA0_0100_0000
    static let fenderL3Index = 1024
    static let fenderRegionIndex = 31         // kAGFIPIORegionTypeFenderRegsGFenderCfg
    static let gmgifafRegionIndex = 32        // kAGFIPIORegionTypeGMGIFAFRegisters
    static let gcpmsRegionIndex = 34          // kAGFIPIORegionTypeFenderRegsGCPMS
    static let dfenderMGPURegionIndex = 40    // kAGFIPIORegionTypeFenderRegsDFenderMGPUCfg
    static let ioMappingsOffset = 0x640
    static let ioMappingStride = 40
    static let fwctrlDoorbellMessage: UInt64 = 0x0085_0000_0000_0000
    static let fwctrlRingHeaderOffset = 0x80
    static let fwctrlRingEntriesOffset = 0x100
    static let pplFlushSlotBaseOffset = 0x20
    static let pplFlushSlotStride = 24
    static let kernelFlushContext: UInt32 = 0x40
    static let inactiveUserFlushContext: UInt32 = 1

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
        let pplHandoff: PPLHandoff
        let fwStatus: FWStatus
        let sharedDataChangedPages: Int
        let gptbatNonzeroBytes: Int
        let gpuPowerState: UInt32?
        let fwctrlReadPointer: UInt32?
        let fwctrlWritePointer: UInt32?
        let flushSlotContext: UInt32?
        let flushSlotState: UInt32?
    }

    let gptbatBase: UInt64
    let pplBase: UInt64
    let sharedDataBase: UInt64
    let sharedL2Base: UInt64
    let el1SharedShadowBase: UInt64
    let gl1SharedShadowBase: UInt64
    let fenderVA: UInt64
    let fenderPhysical: UInt64
    let variant: InitDataVariant

    let initialPPL: Data
    let initialSharedData: Data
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
        case .badMagic, .hostMapDisabled, .minimal, .fenderPower, .fwctrlFlush:
            return Self.initDataMessageTag | low44
        }
    }

    /// 64-bit `endpoint 0x21` (`gfx_ints`) doorbell sent by AP at the first idle
    /// `WFI` after AGX initialization completes, or `nil` when unused.
    var doorbellMessage: UInt64? {
        if case .fwctrlFlush = variant { return Self.fwctrlDoorbellMessage }
        return nil
    }

    init(physical: UInt64, sgx: VPhoneD16Device?, variant: InitDataVariant) throws {
        let page = UInt64(Self.pageSize)
        let limit: UInt64 = 1 << 36
        guard page == 1 << 14, physical.isMultiple(of: page),
              physical <= limit - (Self.gl1SharedShadowOffset + UInt64(Self.sharedTableBytes)),
              let sgx, sgx.compatible == "gpu,t8110",
              sgx.base.isMultiple(of: page), sgx.size >= page,
              sgx.base < limit, sgx.size <= limit - sgx.base else {
            throw VPhoneT8110Error("Unsupported D16AP GFX UAT or SGX device window")
        }
        let usesGroundedFender: Bool
        switch variant {
        case .fenderPower:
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
        gptbatBase = physical + Self.gptbatOffset
        pplBase = physical + Self.pplOffset
        sharedDataBase = physical + Self.sharedDataOffset
        sharedL2Base = physical + Self.sharedL2Offset
        el1SharedShadowBase = physical + Self.el1SharedShadowOffset
        gl1SharedShadowBase = physical + Self.gl1SharedShadowOffset
        fenderVA = usesGroundedFender ? (Self.fenderVA + page) : Self.fenderVA
        fenderPhysical = usesGroundedFender ? (sgx.base + VPhoneGFXFenderIO.gfenderCfgOffset) : sgx.base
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
        sharedTables = tables

        var data = Data(count: Self.sharedDataBytes)
        func pageVA(_ index: Int) -> UInt64 { Self.sharedRegionVABase + UInt64(index) * page }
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
            if case let .fwctrlFlush(context, _) = variant {
                // Enable GL1 command 0x21 (__rtk_mmu_uat_flush_request) in fwctrl handler (a000 0x292b8).
                let hwdataOffset = 2 * Self.pageSize
                data.putLE(UInt32(1), at: hwdataOffset + 0x1088)
                // RegionD +0x4be0/+0x4be8: fwctrl ring header (rptr=0, wptr=1) and 24-byte entry 0.
                let regionDOffset = 5 * Self.pageSize
                data.putLE(zeroRingsVA + UInt64(Self.fwctrlRingHeaderOffset), at: regionDOffset + 0x4BE0)
                data.putLE(zeroRingsVA + UInt64(Self.fwctrlRingEntriesOffset), at: regionDOffset + 0x4BE8)
                let ringPageOffset = 12 * Self.pageSize
                data.putLE(UInt32(0), at: ringPageOffset + Self.fwctrlRingHeaderOffset)
                data.putLE(UInt32(1), at: ringPageOffset + Self.fwctrlRingHeaderOffset + 0x10)
                data.putLE(context, at: ringPageOffset + Self.fwctrlRingEntriesOffset + 0x0C)
            }
        }
        initialSharedData = data
    }

    func report(gptbat: Data, ppl: Data, sharedData: Data) throws -> Report {
        guard gptbat.count == Self.gptbatSize, ppl.count == Self.pplSize,
              sharedData.count == Self.sharedDataBytes else {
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
        let changedPages = (0 ..< Self.sharedDataPages).filter { index in
            let range = (index * Self.pageSize) ..< ((index + 1) * Self.pageSize)
            return sharedData[range] != initialSharedData[range]
        }.count
        let gptbatNonzero = gptbat.count(where: { $0 != 0 })
        let gpuPowerState: UInt32?
        let fwctrlReadPointer: UInt32?
        let fwctrlWritePointer: UInt32?
        let flushSlotContext: UInt32?
        let flushSlotState: UInt32?
        switch variant {
        case .fenderPower:
            gpuPowerState = sharedData.u32(9 * Self.pageSize + 0x10)
            fwctrlReadPointer = nil
            fwctrlWritePointer = nil
            flushSlotContext = nil
            flushSlotState = nil
        case let .fwctrlFlush(context, _):
            let ringPageOffset = 12 * Self.pageSize
            let slot = Self.pplFlushSlotBaseOffset + Int(context) * Self.pplFlushSlotStride
            gpuPowerState = sharedData.u32(9 * Self.pageSize + 0x10)
            fwctrlReadPointer = sharedData.u32(ringPageOffset + Self.fwctrlRingHeaderOffset)
            fwctrlWritePointer = sharedData.u32(ringPageOffset + Self.fwctrlRingHeaderOffset + 0x10)
            flushSlotContext = context
            flushSlotState = ppl.u32(slot)
        case .bootOnly, .badMessage, .badMagic, .hostMapDisabled, .minimal:
            gpuPowerState = nil
            fwctrlReadPointer = nil
            fwctrlWritePointer = nil
            flushSlotContext = nil
            flushSlotState = nil
        }
        return Report(gptbatBase: hex(gptbatBase),
                      pplBase: hex(pplBase),
                      sharedL2Base: hex(sharedL2Base),
                      initDataVA: hex(Self.sharedRegionVABase),
                      fenderVA: hex(fenderVA),
                      fenderPhysical: hex(fenderPhysical),
                      pplHandoff: handoff,
                      fwStatus: status,
                      sharedDataChangedPages: changedPages,
                      gptbatNonzeroBytes: gptbatNonzero,
                      gpuPowerState: gpuPowerState,
                      fwctrlReadPointer: fwctrlReadPointer,
                      fwctrlWritePointer: fwctrlWritePointer,
                      flushSlotContext: flushSlotContext,
                      flushSlotState: flushSlotState)
    }
}
