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
    static let fenderRegionIndex = 31 // kAGFIPIORegionTypeFenderRegsGFenderCfg
    static let ioMappingsOffset = 0x640
    static let ioMappingStride = 40

    /// Shared-region page flags using SPRR index 7 (EL1 rw-, GL1 rw-).
    static let sharedRAMLeafFlags: UInt64 = 0x0060_0000_0000_0743 // AttrIndx=0 (Normal WB), SH=IS, AF=1
    static let sharedMMIOLeafFlags: UInt64 = 0x0060_0000_0000_0447 // AttrIndx=1 (Device-nGnRnE), AF=1

    enum InitDataVariant: Equatable {
        case bootOnly
        case badMessage
        case badMagic
        case hostMapDisabled
        case minimal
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
    }

    let gptbatBase: UInt64
    let pplBase: UInt64
    let sharedDataBase: UInt64
    let sharedL2Base: UInt64
    let el1SharedShadowBase: UInt64
    let gl1SharedShadowBase: UInt64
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
        case .badMagic, .hostMapDisabled, .minimal: return Self.initDataMessageTag | low44
        }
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
        gptbatBase = physical + Self.gptbatOffset
        pplBase = physical + Self.pplOffset
        sharedDataBase = physical + Self.sharedDataOffset
        sharedL2Base = physical + Self.sharedL2Offset
        el1SharedShadowBase = physical + Self.el1SharedShadowOffset
        gl1SharedShadowBase = physical + Self.gl1SharedShadowOffset
        fenderPhysical = sgx.base
        self.variant = variant

        var ppl = Data(count: Self.pplSize)
        ppl.putLE(Self.pplHandoffMagic, at: 0)
        initialPPL = ppl

        var tables = Data(count: Self.sharedTableBytes)
        tables.putLE((sharedL2Base + page) | 0x403, at: 0)
        for i in 0 ..< Self.sharedDataPages {
            let pa = sharedDataBase + UInt64(i) * page
            tables.putLE(pa | Self.sharedRAMLeafFlags, at: Self.pageSize + i * 8)
        }
        tables.putLE(fenderPhysical | Self.sharedMMIOLeafFlags,
                     at: Self.pageSize + Self.fenderL3Index * 8)
        sharedTables = tables

        var data = Data(count: Self.sharedDataBytes)
        func pageVA(_ index: Int) -> UInt64 { Self.sharedRegionVABase + UInt64(index) * page }
        switch variant {
        case .bootOnly, .badMessage, .badMagic:
            break
        case .hostMapDisabled:
            data.putLE(Self.initDataMagic, at: 0)
        case .minimal:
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

            // Page 2: HardwareDataA. Populate io_mappings[31] (kAGFIPIORegionTypeFenderRegsGFenderCfg).
            let hwdataOffset = 2 * Self.pageSize
            let fenderEntry = hwdataOffset + Self.ioMappingsOffset + Self.fenderRegionIndex * Self.ioMappingStride
            data.putLE(fenderPhysical, at: fenderEntry + 0x00)
            data.putLE(Self.fenderVA, at: fenderEntry + 0x08)
            data.putLE(page, at: fenderEntry + 0x10)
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
        return Report(gptbatBase: hex(gptbatBase),
                      pplBase: hex(pplBase),
                      sharedL2Base: hex(sharedL2Base),
                      initDataVA: hex(Self.sharedRegionVABase),
                      fenderVA: hex(Self.fenderVA),
                      fenderPhysical: hex(fenderPhysical),
                      pplHandoff: handoff,
                      fwStatus: status,
                      sharedDataChangedPages: changedPages,
                      gptbatNonzeroBytes: gptbatNonzero)
    }
}
