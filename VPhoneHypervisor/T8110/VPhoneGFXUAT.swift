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
    static let h14DataPages = 2
    static let h14DataBytes = h14DataPages * pageSize
    static let h16DataPages = 1
    static let h16DataBytes = h16DataPages * pageSize
    static let h17DataPages = 3
    static let h17DataBytes = h17DataPages * pageSize

    /// Offsets relative to `VPhoneASCPreload.isolatedBase` (`0x8_0000_0000`),
    /// placed cleanly above `el1ShadowBase` (`+0x20_0000`) and `gl1ShadowBase` (`+0x22_0000`).
    static let gptbatOffset: UInt64 = 0x24_0000
    static let pplOffset: UInt64 = 0x24_4000
    static let sharedDataOffset: UInt64 = 0x24_8000
    static let sharedL2Offset: UInt64 = 0x28_0000
    static let el1SharedShadowOffset: UInt64 = 0x29_0000
    static let gl1SharedShadowOffset: UInt64 = 0x2A_0000
    static let h11DataOffset: UInt64 = 0x2C_0000
    static let h14DataOffset: UInt64 = 0x2E_0000
    static let h16DataOffset: UInt64 = 0x2E_8000
    static let h17DataOffset: UInt64 = 0x2E_C000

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
    static let ptdRegionIndex = 9             // kAGFIPIORegionTypePTD (Power Telemetry Data SRAM)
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
    static let compute2EventTag: UInt64 = 0x4831_3743_4C00_0002
    static let computeStampValue: UInt64 = 0x0000_0000_0000_0100
    static let compute2StampValue: UInt64 = 0x0000_0000_0000_0200
    static let computeControlStreamBase: UInt64 = 0x0000_0001_0000_4000
    static let taWorkEventTag: UInt64 = 0x4831_3354_4100_0001
    static let taWorkStampValue: UInt64 = 0x0000_0000_0000_0200
    static let taFrame2StampValue: UInt64 = 0x0000_0000_0000_0300
    static let taControlStreamBase: UInt64 = 0x0000_0001_0000_8000
    static let render3DEventTag: UInt64 = 0x4831_3433_4400_0001
    static let render3DStampValue: UInt64 = 0x0000_0000_0000_0300
    static let render3DFrame2StampValue: UInt64 = 0x0000_0000_0000_0400
    static let faultGuiltyChannelID: UInt32 = 0x42
    static let render3DRegionBase: UInt64 = 0x0000_0001_0000_C000
    static let render3DShaderBase: UInt64 = 0x0000_0001_0001_0000
    static let render3DTVBBase: UInt64 = 0x0000_0001_0001_4000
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
    /// H14 dedicated 3D render & TA->3D barrier scratch offsets inside opt-in
    /// `h14Data` (2 pages = 32 KB, L3[21..22]), keeping H1–H13 layouts untouched.
    static let h14Render3DWorkQueueSlotsOffset = 0x0000
    static let h14Render3DRingReadPtrOffset = 0x2C00
    static let h14Render3DRingCachedWritePtrOffset = 0x2C40
    static let h14Render3DRingWritePtrOffset = 0x2C80
    static let h14Render3DRingEntriesOffset = 0x2CC0
    static let h14Render3DChannelOffset = 0x3400
    static let h14Render3DChannelStateOffset = 0x3500
    static let h14Render3DChannelCmdRingOffset = 0x3600
    static let h14Render3DChannelAuxOffset = 0x3700
    static let h14Render3DStampListHeadOffset = 0x3800
    static let h14Render3DStampNodeOffset = 0x3840
    static let h14Render3DAuxStructOffset = 0x3940
    static let h14Render3DAuxStatsOffset = 0x3980
    static let h14Render3DZeroFlagOffset = 0x39C0
    static let h14Render3DStamp64Offset = 0x39E0
    static let h14Render3DFWStamp32Offset = 0x3A00
    static let h14Render3DScratchOffset = 0x3A40
    static let h14Render3DRegs32Offset = 0x3B40
    static let h14Render3DRegs64Offset = 0x3BC0
    static let h14Render3DSceneOffset = 0x3DC0
    static let h14Render3DStatusSlotsOffset = 0x3E80
    static let h14Render3DMicroOpOffset = pageSize + 0x0000
    static let h14BarrierMicroOpOffset = pageSize + 0x0A00
    static let h14Render3DMicroseqOffset = pageSize + 0x0B00
    /// H15 attachment cache-range tracking scratch inside unused tail of `h14Data` page 1
    /// (`RegionB[+0x2c8/+0x2d0/+0x2d8]` read/written by unmodified `0x284ac`/`0x28768`).
    static let h15AttachBanksOffset = pageSize + 0x0E00
    static let h15AttachSlotsOffset = pageSize + 0x0F00
    static let h15AttachMasksOffset = pageSize + 0x1200
    /// H16 dedicated Compute work-queue/stamp/microseq & TA barrier scratch inside opt-in
    /// `h16Data` (1 page = 16 KB, L3[23]) so Compute (slot 0), TA (slot 1), and 3D (slot 2)
    /// chain cleanly in a single `ep 0x21: 0x83` doorbell with zero overlapping memory.
    static let h16ComputeWorkQueueSlotsOffset = 0x0000
    static let h16ComputeStampListHeadOffset = 0x2C00
    static let h16ComputeStampNodeOffset = 0x2C40
    static let h16ComputeZeroFlagOffset = 0x2D40
    static let h16ComputeStamp64Offset = 0x2D60
    static let h16ComputeFWStamp32Offset = 0x2D80
    static let h16ComputeScratchOffset = 0x2DC0
    static let h16ComputeRegs64Offset = 0x2EC0
    static let h16ComputeStatusSlotsOffset = 0x3000
    static let h16ComputeMicroseqOffset = 0x3400
    static let h16TABarrierMicroOpOffset = 0x3800
    /// H17 opt-in 3-page shared-data extension (`h17Data`, 48 KB, L3[24..26]):
    /// - page 0: secondary Compute channel 1 (multi-slot concurrent slot 1 / post-fault recovery)
    /// - page 1: 4 KB-spaced RegionB[+0x254/+0x25c/+0x264/+0x26c] fault/recovery status buffers
    /// - page 2: Frame 2 Compute/TA/3D micro-ops, barriers, stamp nodes, and microsequences
    static let h17Compute2WorkQueueSlotsOffset = 0x0000
    static let h17Compute2ChannelOffset = 0x2C00
    static let h17Compute2ChannelStateOffset = 0x2D00
    static let h17Compute2ChannelCmdRingOffset = 0x2E00
    static let h17Compute2ChannelAuxOffset = 0x2F00
    static let h17Compute2StampListHeadOffset = 0x2F40
    static let h17Compute2StampNodeOffset = 0x2F80
    static let h17Compute2ZeroFlagOffset = 0x3080
    static let h17Compute2Stamp64Offset = 0x30A0
    static let h17Compute2FWStamp32Offset = 0x30C0
    static let h17Compute2ScratchOffset = 0x3100
    static let h17Compute2Regs64Offset = 0x3200
    static let h17Compute2StatusSlotsOffset = 0x3340
    static let h17Compute2MicroseqOffset = 0x3540
    static let h17Compute2MicroOpOffset = 0x3800
    static let h17StatusBuf0Offset = pageSize + 0x0000
    static let h17StatusBuf1Offset = pageSize + 0x1000
    static let h17StatusBuf2Offset = pageSize + 0x2000
    static let h17FaultStatusBlockOffset = pageSize + 0x3000
    static let h17StatsRingHeaderOffset = pageSize + 0x3400
    static let h17StatsRingEntriesOffset = pageSize + 0x3500
    static let h17F2ComputeStampNodeOffset = 2 * pageSize + 0x0000
    static let h17F2ComputeRegs64Offset = 2 * pageSize + 0x0100
    static let h17F2ComputeMicroOpOffset = 2 * pageSize + 0x0300
    static let h17F2ComputeMicroseqOffset = 2 * pageSize + 0x0700
    static let h17F2TABarrierMicroOpOffset = 2 * pageSize + 0x0A00
    static let h17F2TAStampNodeOffset = 2 * pageSize + 0x0B00
    static let h17F2TAMicroOpOffset = 2 * pageSize + 0x0C00
    static let h17F2TAMicroseqOffset = 2 * pageSize + 0x1300
    static let h17F23DBarrierMicroOpOffset = 2 * pageSize + 0x1600
    static let h17F23DStampNodeOffset = 2 * pageSize + 0x1700
    static let h17F23DMicroOpOffset = 2 * pageSize + 0x1800
    static let h17F23DMicroseqOffset = 2 * pageSize + 0x2200
    /// H19 opt-in sub-offsets in unused tail of `h17Data` page 2 (`+0x2800..+0x2fff`)
    /// for Priority-1 TX ring and preemption resume flag/state (zero impact on H1-H18).
    static let h19LoComputeRingReadPtrOffset = 2 * pageSize + 0x2800
    static let h19LoComputeRingCachedWritePtrOffset = 2 * pageSize + 0x2840
    static let h19LoComputeRingWritePtrOffset = 2 * pageSize + 0x2880
    static let h19LoComputeRingEntriesOffset = 2 * pageSize + 0x28C0
    static let h19PreemptResumeFlagOffset = 2 * pageSize + 0x2940
    /// H21 opt-in offsets reusing unused pages/tails in `h16Data` and `h17Data` (zero new UAT pages):
    /// - 64-frame wraparound stream: full 256-entry (`0x1800` B) Compute & 3D TX rings in `h17Data` page 0,
    ///   starting at TX slot 224 (`0xE0`) and Event RX slot 128 (`0x80`) to cross every ring wrap boundary.
    /// - 3D cross-priority preemption: Priority-0 3D channel in `h16Data` + TA1/3D1 regs64 in `h17Data` page 2 tail.
    static let h21LongStreamTXStart: UInt32 = 224
    static let h21LongStreamEventStart: UInt32 = 128
    static let h21LongComputeTXRingEntriesOffset = 0x0000
    static let h21Long3DTXRingEntriesOffset = 0x1800
    static let h21TA2Regs64Offset = 2 * pageSize + 0x2B00
    static let h213D2Regs64Offset = 2 * pageSize + 0x2D00
    static let h21TAPreemptSave0Token: UInt64 = 0x4832_3154_4100_0001
    static let h21TAPreemptSave1Token: UInt64 = 0x4832_3154_4100_0002
    static let h213D2WorkQueueSlotsOffset = 0x0000
    static let h213D2ChannelOffset = 0x2C00
    static let h213D2ChannelStateOffset = 0x2D00
    static let h213D2ChannelCmdRingOffset = 0x2E00
    static let h213D2ChannelAuxOffset = 0x2F00
    static let h213D2StampListHeadOffset = 0x2F40
    static let h213D2AuxStructOffset = 0x2F80
    static let h213D2AuxStatsOffset = 0x2FC0
    static let h213D2ZeroFlagOffset = 0x3080
    static let h213D2Stamp64Offset = 0x30A0
    static let h213D2FWStamp32Offset = 0x30C0
    static let h213D2ScratchOffset = 0x3100
    static let h213D2SceneOffset = 0x3200
    static let h213D2Regs32Offset = 0x3300
    static let h11RegionDFaultCountOffset = 0x4B20
    static let h11RegionDFaultChannelIDOffset = 0x4B28
    static let h11RegionDFaultReasonOffset = 0x4B2C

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
        case submit3D
        case submitTA3D
        case submitG14Compute
        case submitG14Draw(attachmentCacheLines: UInt32)
        case submitG14Chain
        case submitG14ConcurrentPipes
        case submitG14MultiSlot
        case submitG14MultiFrame
        case submitG14MultiFrameDoubleBuffered
        case submitG14Fault(recover: Bool)
        case submitG14Preempt
        case submitG14NonMMUFault(recover: Bool)
        case submitG14QueueLifecycle
        case submitG14Stream(frames: Int)
        case submitG14TAPreempt
        case submitG143DPreempt

        var isStream: Bool {
            if case .submitG14Stream = self { return true }
            return false
        }

        var isLongStream: Bool {
            if case let .submitG14Stream(frames) = self { return frames > 16 }
            return false
        }

        var streamFrameCount: Int {
            if case let .submitG14Stream(frames) = self { return frames }
            return isMultiFrame ? 2 : 1
        }

        var isMultiFrame: Bool {
            self == .submitG14MultiFrame || self == .submitG14MultiFrameDoubleBuffered || isStream
        }

        var isFaultVariant: Bool {
            if case .submitG14Fault = self { return true }
            if case .submitG14NonMMUFault = self { return true }
            return false
        }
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
        let render3DRingReadPointer: UInt32?
        let render3DRingCachedWritePointer: UInt32?
        let render3DRingWritePointer: UInt32?
        let render3DChannelReadPointer: UInt32?
        let render3DChannelCachedWritePointer: UInt32?
        let render3DChannelWritePointer: UInt32?
        let render3DStamp64: String?
        let render3DFWStamp32: UInt32?
        let thirdEventType: UInt32?
        let thirdEventPayload: String?
        let thirdEventStamp64: String?
        let fourthEventType: UInt32?
        let fourthEventMask: String?
        let computeStamp64: String?
        let computeFWStamp32: UInt32?
        let fifthEventType: UInt32?
        let fifthEventPayload: String?
        let fifthEventStamp64: String?
        let sixthEventType: UInt32?
        let sixthEventMask: String?
        let secondComputeChannelReadPointer: UInt32?
        let secondComputeStamp64: String?
        let secondComputeFWStamp32: UInt32?
        let faultReason: UInt32?
        let faultCount: UInt32?
        let faultChannelID: UInt32?
        let faultReportReason: UInt32?
        let faultEventStamp32: UInt32?
        let lastEventType: UInt32?
        let lastEventPayload: String?
        let lastEventStamp64: String?
        let lowPriorityComputeRingReadPointer: UInt32?
        let lowPriorityComputeRingWritePointer: UInt32?
        let preemptResumeFlag: UInt32?
        let preemptTimestampNonzero: Bool?
        let nonMMUFaultValid: UInt32?
        let nonMMUFaultPipe: UInt32?
        let queue1Index: UInt8?
        let queue1DestroyedFlag: UInt32?
        let queue1RegisteredSlots: String?
        let queue2Index: UInt8?
        let queue2DestroyedFlag: UInt32?
        let destroyedEventType: UInt32?
        let destroyedEventPayload: String?
        let lowPriorityTARingReadPointer: UInt32?
        let lowPriorityTARingWritePointer: UInt32?
        let secondTAChannelReadPointer: UInt32?
        let secondTAFWStamp32: UInt32?
        let lowPriority3DRingReadPointer: UInt32?
        let lowPriority3DRingWritePointer: UInt32?
        let second3DChannelReadPointer: UInt32?
        let second3DFWStamp32: UInt32?
        let preemptSavedState0: String?
        let preemptSavedState1: String?
    }

    let gptbatBase: UInt64
    let pplBase: UInt64
    let sharedDataBase: UInt64
    let sharedL2Base: UInt64
    let el1SharedShadowBase: UInt64
    let gl1SharedShadowBase: UInt64
    let h11DataBase: UInt64?
    let h14DataBase: UInt64?
    let h16DataBase: UInt64?
    let h17DataBase: UInt64?
    let fenderVA: UInt64
    let fenderPhysical: UInt64
    let sgxCoreVA: UInt64?
    let sgxCorePhysical: UInt64?
    let variant: InitDataVariant

    let initialPPL: Data
    let initialSharedData: Data
    let initialH11Data: Data?
    let initialH14Data: Data?
    let initialH16Data: Data?
    let initialH17Data: Data?
    let sharedTables: Data

    var patchbayUAT: VPhoneH26GFXTableWindow.UAT {
        .init(gptbatBase: gptbatBase, pplBase: pplBase, sharedL2Base: sharedL2Base)
    }

    var shadowSharedRegion: VPhoneH26GFXShadowTables.SharedRegion {
        .init(guestL2Base: sharedL2Base, el1ShadowL2Base: el1SharedShadowBase,
              gl1ShadowL2Base: gl1SharedShadowBase, guestTables: sharedTables)
    }

    var externalWalkTable: VPhoneH26GFXWalk.ExternalTable {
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
             .submitCompute, .submitTAWork, .submit3D, .submitTA3D,
             .submitG14Compute, .submitG14Draw, .submitG14Chain,
             .submitG14ConcurrentPipes, .submitG14MultiSlot, .submitG14MultiFrame,
             .submitG14MultiFrameDoubleBuffered, .submitG14Fault,
             .submitG14Preempt, .submitG14NonMMUFault, .submitG14QueueLifecycle,
             .submitG14Stream, .submitG14TAPreempt, .submitG143DPreempt:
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
        case .submitTA, .submitCompute, .submitTAWork, .submit3D, .submitTA3D,
             .submitG14Compute, .submitG14Draw, .submitG14Chain,
             .submitG14ConcurrentPipes, .submitG14MultiSlot: [Self.taDoorbellMessage]
        case .submitG14MultiFrame, .submitG14MultiFrameDoubleBuffered,
             .submitG14Preempt, .submitG14TAPreempt, .submitG143DPreempt:
            [Self.taDoorbellMessage, Self.taDoorbellMessage]
        case let .submitG14Stream(frames):
            Array(repeating: Self.taDoorbellMessage, count: frames)
        case let .submitG14Fault(recover), let .submitG14NonMMUFault(recover):
            recover ? [Self.taDoorbellMessage, Self.taDoorbellMessage] : [Self.taDoorbellMessage]
        case .submitG14QueueLifecycle:
            [Self.taDoorbellMessage, Self.deviceControlDoorbellMessage, Self.taDoorbellMessage]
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
        case .hostHaltWait, .hostHaltRecover,
             .submitG14Fault(recover: true), .submitG14NonMMUFault(recover: true):
            Self.sharedRegionVABase + UInt64(Self.sharedDataPages * Self.pageSize + Self.h11RegionDHaltStateOffset)
        default:
            nil
        }
    }

    init(physical: UInt64, sgx: VPhoneD16Device?, variant: InitDataVariant) throws {
        let page = UInt64(Self.pageSize)
        let limit: UInt64 = 1 << 36
        let usesExtendedH11: Bool
        let usesExtendedH14: Bool
        let usesExtendedH16: Bool
        let usesExtendedH17: Bool
        let mapsSGXCore: Bool
        switch variant {
        case .badDoorbell, .deviceControlEvent, .deviceControlBadCommand,
             .hostHaltBadCookie, .hostHaltWait:
            usesExtendedH11 = true
            usesExtendedH14 = false
            usesExtendedH16 = false
            usesExtendedH17 = false
            mapsSGXCore = false
        case .submitTA, .deviceControlMMUFlush, .earlyWakeGated, .earlyWake, .hostHaltRecover,
             .submitCompute, .submitTAWork, .submitG14Compute:
            usesExtendedH11 = true
            usesExtendedH14 = false
            usesExtendedH16 = false
            usesExtendedH17 = false
            mapsSGXCore = true
        case .submit3D, .submitTA3D, .submitG14Draw:
            usesExtendedH11 = true
            usesExtendedH14 = true
            usesExtendedH16 = false
            usesExtendedH17 = false
            mapsSGXCore = true
        case .submitG14Chain, .submitG14ConcurrentPipes:
            usesExtendedH11 = true
            usesExtendedH14 = true
            usesExtendedH16 = true
            usesExtendedH17 = false
            mapsSGXCore = true
        case .submitG14MultiSlot, .submitG14MultiFrame, .submitG14MultiFrameDoubleBuffered,
             .submitG14Fault, .submitG14Preempt, .submitG14NonMMUFault, .submitG14QueueLifecycle,
             .submitG14Stream, .submitG14TAPreempt, .submitG143DPreempt:
            usesExtendedH11 = true
            usesExtendedH14 = true
            usesExtendedH16 = true
            usesExtendedH17 = true
            mapsSGXCore = true
        case .bootOnly, .badMessage, .badMagic, .hostMapDisabled, .minimal, .fenderPower, .fwctrlFlush:
            usesExtendedH11 = false
            usesExtendedH14 = false
            usesExtendedH16 = false
            usesExtendedH17 = false
            mapsSGXCore = false
        }
        let requiredEnd = usesExtendedH17
            ? (Self.h17DataOffset + UInt64(Self.h17DataBytes))
            : (usesExtendedH16
                ? (Self.h16DataOffset + UInt64(Self.h16DataBytes))
                : (usesExtendedH14
                    ? (Self.h14DataOffset + UInt64(Self.h14DataBytes))
                    : (usesExtendedH11
                        ? (Self.h11DataOffset + UInt64(Self.h11DataBytes))
                        : (Self.gl1SharedShadowOffset + UInt64(Self.sharedTableBytes)))))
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
             .submitCompute, .submitTAWork, .submit3D, .submitTA3D,
             .submitG14Compute, .submitG14Draw, .submitG14Chain,
             .submitG14ConcurrentPipes, .submitG14MultiSlot, .submitG14MultiFrame,
             .submitG14MultiFrameDoubleBuffered, .submitG14Fault,
             .submitG14Preempt, .submitG14NonMMUFault, .submitG14QueueLifecycle,
             .submitG14Stream, .submitG14TAPreempt, .submitG143DPreempt:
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
        h14DataBase = usesExtendedH14 ? (physical + Self.h14DataOffset) : nil
        h16DataBase = usesExtendedH16 ? (physical + Self.h16DataOffset) : nil
        h17DataBase = usesExtendedH17 ? (physical + Self.h17DataOffset) : nil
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
        if let h14Base = h14DataBase {
            for i in 0 ..< Self.h14DataPages {
                let pa = h14Base + UInt64(i) * page
                tables.putLE(pa | Self.sharedRAMLeafFlags,
                             at: Self.pageSize + (Self.sharedDataPages + Self.h11DataPages + i) * 8)
            }
        }
        if let h16Base = h16DataBase {
            for i in 0 ..< Self.h16DataPages {
                let pa = h16Base + UInt64(i) * page
                tables.putLE(pa | Self.sharedRAMLeafFlags,
                             at: Self.pageSize + (Self.sharedDataPages + Self.h11DataPages + Self.h14DataPages + i) * 8)
            }
        }
        if let h17Base = h17DataBase {
            for i in 0 ..< Self.h17DataPages {
                let pa = h17Base + UInt64(i) * page
                tables.putLE(pa | Self.sharedRAMLeafFlags,
                             at: Self.pageSize + (Self.sharedDataPages + Self.h11DataPages + Self.h14DataPages + Self.h16DataPages + i) * 8)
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
        var h14Data = usesExtendedH14 ? Data(count: Self.h14DataBytes) : nil
        var h16Data = usesExtendedH16 ? Data(count: Self.h16DataBytes) : nil
        var h17Data = usesExtendedH17 ? Data(count: Self.h17DataBytes) : nil
        func pageVA(_ index: Int) -> UInt64 { Self.sharedRegionVABase + UInt64(index) * page }
        func h11VA(_ byteOffset: Int) -> UInt64 { pageVA(Self.sharedDataPages) + UInt64(byteOffset) }
        func h14VA(_ byteOffset: Int) -> UInt64 { pageVA(Self.sharedDataPages + Self.h11DataPages) + UInt64(byteOffset) }
        func h16VA(_ byteOffset: Int) -> UInt64 {
            pageVA(Self.sharedDataPages + Self.h11DataPages + Self.h14DataPages) + UInt64(byteOffset)
        }
        func h17VA(_ byteOffset: Int) -> UInt64 {
            pageVA(Self.sharedDataPages + Self.h11DataPages + Self.h14DataPages + Self.h16DataPages) + UInt64(byteOffset)
        }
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
             .submitCompute, .submitTAWork, .submit3D, .submitTA3D,
             .submitG14Compute, .submitG14Draw, .submitG14Chain,
             .submitG14ConcurrentPipes, .submitG14MultiSlot, .submitG14MultiFrame,
             .submitG14MultiFrameDoubleBuffered, .submitG14Fault,
             .submitG14Preempt, .submitG14NonMMUFault, .submitG14QueueLifecycle,
             .submitG14Stream, .submitG14TAPreempt, .submitG143DPreempt:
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
            case .submitCompute, .submitG14Compute:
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
                // Distinct CDM hardware registers: cdmRegs64[+0x40] -> SGX +0x11840;
                // H15 G14 bridge also programs CDM_CTRL_STREAM_START (+0x08 -> +0x1a420) and USC_EXEC_BASE_CDM (+0x30 -> +0x10070).
                h11Data?.putLE(Self.computeControlStreamBase, at: Self.h13Regs64Offset + 0x40)
                if variant == .submitG14Compute {
                    h11Data?.putLE(VPhoneGFXG14Bridge.cdmStreamVA, at: Self.h13Regs64Offset + 0x08)
                    h11Data?.putLE(VPhoneGFXG14Bridge.shaderHeapVA, at: Self.h13Regs64Offset + 0x30)
                }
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
            case .submit3D, .submitTA3D, .submitG14Draw, .submitG14Chain, .submitG14ConcurrentPipes,
                 .submitG14MultiFrame, .submitG14MultiFrameDoubleBuffered, .submitG14Stream:
                let isG14Chain = variant == .submitG14Chain || variant.isMultiFrame
                let isConcurrentPipes = variant == .submitG14ConcurrentPipes
                let isMultiFrame = variant.isMultiFrame
                let isStream = variant.isStream
                let isLongStream = variant.isLongStream
                let streamFrames = variant.streamFrameCount
                let cmdRingCapacity: UInt32 = isStream ? 32 : 16
                let includeCompute = isG14Chain || isConcurrentPipes
                let g14DrawCacheLines: UInt32?
                if case let .submitG14Draw(lines) = variant {
                    g14DrawCacheLines = lines
                } else if includeCompute {
                    g14DrawCacheLines = VPhoneGFXG14Bridge.renderCacheLines
                } else {
                    g14DrawCacheLines = nil
                }
                let includeTA = variant == .submitTA3D || g14DrawCacheLines != nil
                let taDAGSlot: UInt8 = includeCompute ? 1 : 0
                let render3DDAGSlot: UInt8 = includeCompute ? 2 : (includeTA ? 1 : 0)
                // Enable G14P TA/3D/CL hardware slot masks in HardwareDataA (+0x2668/+0x266c/+0x2670 -> 0xed3fc..0xed404).
                let hwdataOffset = 2 * Self.pageSize
                data.putLE(UInt32(0x3), at: hwdataOffset + 0x2668)
                data.putLE(UInt32(0x5), at: hwdataOffset + 0x266C)
                data.putLE(UInt32(0x7), at: hwdataOffset + 0x2670)
                // Set RegionD[+0x4c24] = 1 for DAG/PreProcessingCallback init on power-up.
                h11Data?.putLE(UInt32(1), at: Self.h11RegionDDAGInitFlagOffset)
                if includeCompute {
                    // Priority-0 Compute TX ring at RegionB +0x60..+0x78 (DAG slot 0, stamp 0x100),
                    // with isolated workQueueSlots/stamp/regs64/microseq in h16Data (L3[23]).
                    data.putLE(h11VA(Self.h13ComputeRingReadPtrOffset), at: regionBOffset + 0x60)
                    data.putLE(h11VA(Self.h13ComputeRingCachedWritePtrOffset), at: regionBOffset + 0x68)
                    data.putLE(h11VA(Self.h13ComputeRingWritePtrOffset), at: regionBOffset + 0x70)
                    data.putLE(isLongStream ? h17VA(Self.h21LongComputeTXRingEntriesOffset) : h11VA(Self.h13ComputeRingEntriesOffset),
                               at: regionBOffset + 0x78)
                    if !isLongStream {
                        h11Data?.putLE(h11VA(Self.h13ComputeChannelOffset), at: Self.h13ComputeRingEntriesOffset + 0x08)
                        h11Data?.putLE(UInt32(2), at: Self.h13ComputeRingEntriesOffset + 0x10)
                        h11Data?.putLE(UInt16(1), at: Self.h13ComputeRingEntriesOffset + 0x14)
                        h11Data?[Self.h13ComputeRingEntriesOffset + 0x16] = 0
                        h11Data?[Self.h13ComputeRingEntriesOffset + 0x17] = 1
                    }
                    h16Data?.putLE(h16VA(Self.h16ComputeStampListHeadOffset), at: Self.h16ComputeStampListHeadOffset + 0x08)
                    h16Data?.putLE(UInt32(1), at: Self.h16ComputeScratchOffset + 0x40)
                    h16Data?.putLE(h16VA(Self.h16ComputeScratchOffset + 0x40), at: Self.h16ComputeStampNodeOffset + 0x00)
                    h16Data?.putLE(UInt32(0), at: Self.h16ComputeStampNodeOffset + 0x0C)
                    h11Data?.putLE(h11VA(Self.h13ComputeChannelStateOffset), at: Self.h13ComputeChannelOffset + 0x00)
                    h11Data?.putLE(h11VA(Self.h13ComputeChannelCmdRingOffset), at: Self.h13ComputeChannelOffset + 0x08)
                    h11Data?.putLE(h16VA(Self.h16ComputeStampListHeadOffset), at: Self.h13ComputeChannelOffset + 0x10)
                    h11Data?.putLE(h16VA(Self.h16ComputeWorkQueueSlotsOffset), at: Self.h13ComputeChannelOffset + 0x18)
                    h11Data?.putLE(UInt32(0), at: Self.h13ComputeChannelOffset + 0x30)
                    h11Data?.putLE(UInt32(1), at: Self.h13ComputeChannelOffset + 0x44)
                    h11Data?.putLE(UInt32(0), at: Self.h13ComputeChannelOffset + 0x48)
                    h11Data?.putLE(UInt32(0xFFFF_FFFF), at: Self.h13ComputeChannelOffset + 0x50)
                    h11Data?.putLE(h11VA(Self.h13ComputeChannelAuxOffset), at: Self.h13ComputeChannelOffset + 0x7C)
                    h11Data?[Self.h13ComputeChannelAuxOffset + 0x00] = 0xFF
                    h11Data?[Self.h13ComputeChannelAuxOffset + 0x01] = 0xFF
                    h11Data?.putLE(cmdRingCapacity, at: Self.h13ComputeChannelStateOffset + 0x50)
                    h11Data?.putLE(h11VA(Self.h13ComputeMicroOpOffset), at: Self.h13ComputeChannelCmdRingOffset + 0x00)
                    let clOp = Self.h13ComputeMicroOpOffset
                    let clMicroseqLen: UInt32 = 0x16C + 0x04 + 0x84 + (isMultiFrame ? 0x04 : 0x4C)
                    h11Data?.putLE(UInt32(3), at: clOp + 0x00)
                    h11Data?.putLE(UInt32(0), at: clOp + 0x0C)
                    h11Data?.putLE(h16VA(Self.h16ComputeStampNodeOffset), at: clOp + 0x10)
                    h11Data?.putLE(h16VA(Self.h16ComputeMicroseqOffset), at: clOp + 0x1E8)
                    h11Data?.putLE(clMicroseqLen, at: clOp + 0x1F0)
                    h11Data?.putLE(h16VA(Self.h16ComputeFWStamp32Offset), at: clOp + 0x298)
                    h11Data?.putLE(UInt32(Self.computeStampValue), at: clOp + 0x2A8)
                    h11Data?[clOp + 0x2AC] = 0
                    h11Data?.putLE(h16VA(Self.h16ComputeScratchOffset), at: clOp + 0x2B8)
                    h11Data?.putLE(h16VA(Self.h16ComputeScratchOffset), at: clOp + 0x2CC)
                    h11Data?.putLE(h16VA(Self.h16ComputeScratchOffset), at: clOp + 0x2D4)
                    h16Data?.putLE(VPhoneGFXG14Bridge.cdmStreamVA, at: Self.h16ComputeRegs64Offset + 0x08)
                    h16Data?.putLE(VPhoneGFXG14Bridge.shaderHeapVA, at: Self.h16ComputeRegs64Offset + 0x30)
                    h16Data?.putLE(Self.computeControlStreamBase, at: Self.h16ComputeRegs64Offset + 0x40)
                    let msCL = Self.h16ComputeMicroseqOffset
                    h16Data?.putLE(UInt32(11), at: msCL + 0x000)
                    h16Data?.putLE(h16VA(Self.h16ComputeScratchOffset), at: msCL + 0x004)
                    h16Data?.putLE(h16VA(Self.h16ComputeRegs64Offset), at: msCL + 0x00C)
                    h16Data?.putLE(h16VA(Self.h16ComputeStatusSlotsOffset), at: msCL + 0x014)
                    h16Data?.putLE(h11VA(Self.h13ComputeChannelOffset), at: msCL + 0x01C)
                    h16Data?.putLE(h16VA(Self.h16ComputeZeroFlagOffset), at: msCL + 0x03C)
                    h16Data?.putLE(h16VA(Self.h16ComputeZeroFlagOffset), at: msCL + 0x158)
                    h16Data?.putLE(UInt32(0x0080_0000), at: msCL + 0x16C)
                    let fc = msCL + 0x170
                    h16Data?.putLE(UInt32(12), at: fc + 0x00)
                    h16Data?.putLE(h16VA(Self.h16ComputeStatusSlotsOffset), at: fc + 0x04)
                    h16Data?.putLE(h11VA(Self.h13ComputeChannelOffset), at: fc + 0x0C)
                    h16Data?.putLE(h16VA(Self.h16ComputeScratchOffset), at: fc + 0x18)
                    h16Data?.putLE(h16VA(Self.h16ComputeFWStamp32Offset), at: fc + 0x2C)
                    h16Data?.putLE(UInt32(Self.computeStampValue), at: fc + 0x34)
                    h16Data?.putLE(h16VA(Self.h16ComputeZeroFlagOffset), at: fc + 0x71)
                    let rsCL = msCL + 0x1F4
                    if isMultiFrame {
                        // Frame 1 ends with Opcode 2 (End / ReleaseSlot, 4 B -> 0x17884 -> 0x11fe4)
                        // which releases CDM slot 0 and retires fwStamp32 (0x100) via 0x1a12c to wake TA.
                        h16Data?.putLE(UInt32(2), at: rsCL + 0x00)
                    } else {
                        h16Data?.putLE(UInt32(14), at: rsCL + 0x00)
                        h16Data?.putLE(UInt32(0), at: rsCL + 0x04)
                        h16Data?.putLE(Self.computeEventTag, at: rsCL + 0x10)
                        h16Data?.putLE(Self.computeStampValue, at: rsCL + 0x18)
                        h16Data?.putLE(UInt64(0), at: rsCL + 0x20)
                        h16Data?.putLE(h16VA(Self.h16ComputeStamp64Offset), at: rsCL + 0x28)
                        h16Data?.putLE(h16VA(Self.h16ComputeFWStamp32Offset), at: rsCL + 0x30)
                        h16Data?.putLE(UInt32(Self.computeStampValue), at: rsCL + 0x38)
                    }
                }
                if includeTA {
                    // Dedicated Priority-0 TA TX ring at RegionB +0x20..+0x38 (DAG slot 0 or 1, stamp 0x200).
                    data.putLE(h11VA(Self.h11TARingReadPtrOffset), at: regionBOffset + 0x20)
                    data.putLE(h11VA(Self.h11TARingCachedWritePtrOffset), at: regionBOffset + 0x28)
                    data.putLE(h11VA(Self.h11TARingWritePtrOffset), at: regionBOffset + 0x30)
                    data.putLE(h11VA(Self.h11TARingEntriesOffset), at: regionBOffset + 0x38)
                    if !isLongStream {
                        h11Data?.putLE(h11VA(Self.h11TAChannelOffset), at: Self.h11TARingEntriesOffset + 0x08)
                        h11Data?.putLE(UInt32(0), at: Self.h11TARingEntriesOffset + 0x10)
                        h11Data?.putLE(UInt16(isG14Chain ? 2 : 1), at: Self.h11TARingEntriesOffset + 0x14)
                        h11Data?[Self.h11TARingEntriesOffset + 0x16] = taDAGSlot
                        h11Data?[Self.h11TARingEntriesOffset + 0x17] = 1
                    }
                    h11Data?.putLE(h11VA(Self.h13StampListHeadOffset), at: Self.h13StampListHeadOffset + 0x08)
                    h11Data?.putLE(UInt32(1), at: Self.h13ScratchOffset + 0x40)
                    h11Data?.putLE(h11VA(Self.h13ScratchOffset + 0x40), at: Self.h13StampNodeOffset + 0x00)
                    h11Data?.putLE(UInt32(0), at: Self.h13StampNodeOffset + 0x0C)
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
                    h11Data?.putLE(cmdRingCapacity, at: Self.h11TAChannelStateOffset + 0x50)
                    if isG14Chain {
                        // cmdRing[0] = micro-op 4 (Barrier waiting on Compute DAG slot 0 stamp 0x100 -> TA stamp 0x200),
                        // cmdRing[1] = micro-op 0 (TA).
                        h11Data?.putLE(h16VA(Self.h16TABarrierMicroOpOffset), at: Self.h11TAChannelCmdRingOffset + 0x00)
                        h11Data?.putLE(h11VA(Self.h11TAMicroOpOffset), at: Self.h11TAChannelCmdRingOffset + 0x08)
                        let taBarrier = Self.h16TABarrierMicroOpOffset
                        h16Data?.putLE(UInt32(4), at: taBarrier + 0x00)
                        h16Data?.putLE(h16VA(Self.h16ComputeFWStamp32Offset), at: taBarrier + 0x04)
                        h16Data?.putLE(UInt64(0), at: taBarrier + 0x0C)
                        h16Data?.putLE(UInt32(Self.computeStampValue), at: taBarrier + 0x14)
                        h16Data?.putLE(UInt32(0), at: taBarrier + 0x20)
                        h16Data?.putLE(UInt32(Self.taWorkStampValue), at: taBarrier + 0x24)
                        h16Data?.putLE(UInt32(0), at: taBarrier + 0x30)
                    } else {
                        h11Data?.putLE(h11VA(Self.h11TAMicroOpOffset), at: Self.h11TAChannelCmdRingOffset + 0x00)
                    }
                    let taOp = Self.h11TAMicroOpOffset
                    let taMicroseqLen: UInt32 = 0x19C + 0x04 + 0x9C + (isMultiFrame ? 0x04 : 0x4C)
                    h11Data?.putLE(UInt32(0), at: taOp + 0x00)
                    h11Data?.putLE(UInt32(0), at: taOp + 0x0C)
                    h11Data?.putLE(h11VA(Self.h13StampNodeOffset), at: taOp + 0x10)
                    h11Data?.putLE(h11VA(Self.h13AuxStructOffset), at: taOp + 0x20)
                    h11Data?.putLE(h11VA(Self.h13SceneOffset), at: taOp + 0x28)
                    h11Data?.putLE(h11VA(Self.h13MicroseqOffset), at: taOp + 0x46C)
                    h11Data?.putLE(taMicroseqLen, at: taOp + 0x474)
                    h11Data?.putLE(h11VA(Self.h13WorkFWStamp32Offset), at: taOp + 0x584)
                    h11Data?.putLE(UInt32(Self.taWorkStampValue), at: taOp + 0x594)
                    h11Data?[taOp + 0x598] = taDAGSlot
                    h11Data?.putLE(h11VA(Self.h13ScratchOffset), at: taOp + 0x5A4)
                    h11Data?.putLE(h11VA(Self.h13ScratchOffset), at: taOp + 0x5D4)
                    h11Data?.putLE(h11VA(Self.h13ScratchOffset), at: taOp + 0x5DC)
                    h11Data?.putLE(Self.taControlStreamBase, at: Self.h13Regs64Offset + 0xB8)
                    if g14DrawCacheLines != nil {
                        // Grounded StartTA G14 geometry registers:
                        // taRegs32[+0x0c] -> +0x10128 ((height-1)<<16 | (width-1))
                        // taRegs32[+0x10] -> +0x101b8 (tiles)
                        // taRegs64[+0x70] -> +0x16880 (VDM_CTRL_STREAM_BASE)
                        // taRegs64[+0xa8] -> +0x10060 (USC_EXEC_BASE_TA)
                        let dimWord = UInt32(((VPhoneGFXG14Bridge.renderHeight - 1) << 16) |
                                             (VPhoneGFXG14Bridge.renderWidth - 1))
                        h11Data?.putLE(dimWord, at: Self.h13Regs32Offset + 0x0C)
                        h11Data?.putLE(VPhoneGFXG14Bridge.renderTilesWord, at: Self.h13Regs32Offset + 0x10)
                        h11Data?.putLE(VPhoneGFXG14Bridge.vdmStreamVA, at: Self.h13Regs64Offset + 0x70)
                        h11Data?.putLE(VPhoneGFXG14Bridge.shaderHeapVA, at: Self.h13Regs64Offset + 0xA8)
                    }
                    let ms = Self.h13MicroseqOffset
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
                    h11Data?.putLE(UInt32(0x0000_0100), at: ms + 0x19C)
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
                    let rs = ms + 0x23C
                    if isMultiFrame {
                        // Frame 1 ends with Opcode 2 (End / ReleaseSlot, 4 B -> 0x17884 -> 0x11fe4)
                        // which releases TA slot 0 and retires fwStamp32 (0x200) via 0x1a12c to wake 3D.
                        h11Data?.putLE(UInt32(2), at: rs + 0x00)
                    } else {
                        h11Data?.putLE(UInt32(14), at: rs + 0x00)
                        h11Data?.putLE(UInt32(0), at: rs + 0x04)
                        h11Data?.putLE(Self.taWorkEventTag, at: rs + 0x10)
                        h11Data?.putLE(Self.taWorkStampValue, at: rs + 0x18)
                        h11Data?.putLE(UInt64(0), at: rs + 0x20)
                        h11Data?.putLE(h11VA(Self.h13WorkStamp64Offset), at: rs + 0x28)
                        h11Data?.putLE(h11VA(Self.h13WorkFWStamp32Offset), at: rs + 0x30)
                        h11Data?.putLE(UInt32(Self.taWorkStampValue), at: rs + 0x38)
                    }
                }
                // Dedicated Priority-0 3D TX ring at RegionB +0x40..+0x58 (pipeType = 1, stamp 0x300).
                data.putLE(h14VA(Self.h14Render3DRingReadPtrOffset), at: regionBOffset + 0x40)
                data.putLE(h14VA(Self.h14Render3DRingCachedWritePtrOffset), at: regionBOffset + 0x48)
                data.putLE(h14VA(Self.h14Render3DRingWritePtrOffset), at: regionBOffset + 0x50)
                data.putLE(isLongStream ? h17VA(Self.h21Long3DTXRingEntriesOffset) : h14VA(Self.h14Render3DRingEntriesOffset),
                           at: regionBOffset + 0x58)
                if !isLongStream {
                    // 24-byte TX entry 0: channelPtr (+0x08), pipeType=1 (3D) (+0x10), wptr=1 or 2 (+0x14), dagSlot (+0x16), inv=1.
                    h14Data?.putLE(h14VA(Self.h14Render3DChannelOffset), at: Self.h14Render3DRingEntriesOffset + 0x08)
                    h14Data?.putLE(UInt32(1), at: Self.h14Render3DRingEntriesOffset + 0x10)
                    h14Data?.putLE(UInt16(includeTA ? 2 : 1), at: Self.h14Render3DRingEntriesOffset + 0x14)
                    h14Data?[Self.h14Render3DRingEntriesOffset + 0x16] = render3DDAGSlot
                    h14Data?[Self.h14Render3DRingEntriesOffset + 0x17] = 1
                }
                // Empty BSD TAILQ_HEAD at stampListHead: first=0, last=&first (self).
                h14Data?.putLE(h14VA(Self.h14Render3DStampListHeadOffset), at: Self.h14Render3DStampListHeadOffset + 0x08)
                // Stamp node (+0x00 = &expectedCount (=1), +0x0c = completedCount (0->1)) for post-RetireStamp unlink (0x1e150).
                h14Data?.putLE(UInt32(1), at: Self.h14Render3DScratchOffset + 0x40)
                h14Data?.putLE(h14VA(Self.h14Render3DScratchOffset + 0x40), at: Self.h14Render3DStampNodeOffset + 0x00)
                h14Data?.putLE(UInt32(0), at: Self.h14Render3DStampNodeOffset + 0x0C)
                // 3D auxStruct (+0x30 = &auxStats) and scene (+0x00 = 1, +0x18 = TVB base, +0x5c = &zeroFlag).
                h14Data?.putLE(h14VA(Self.h14Render3DAuxStatsOffset), at: Self.h14Render3DAuxStructOffset + 0x30)
                h14Data?.putLE(UInt32(1), at: Self.h14Render3DSceneOffset + 0x00)
                h14Data?.putLE(Self.render3DTVBBase, at: Self.h14Render3DSceneOffset + 0x18)
                h14Data?.putLE(h14VA(Self.h14Render3DZeroFlagOffset), at: Self.h14Render3DSceneOffset + 0x5C)
                // 3D channel header (0x90 B), state (+0x50 capacity=16), aux (0xff/0xff), cmd ring.
                h14Data?.putLE(h14VA(Self.h14Render3DChannelStateOffset), at: Self.h14Render3DChannelOffset + 0x00)
                h14Data?.putLE(h14VA(Self.h14Render3DChannelCmdRingOffset), at: Self.h14Render3DChannelOffset + 0x08)
                h14Data?.putLE(h14VA(Self.h14Render3DStampListHeadOffset), at: Self.h14Render3DChannelOffset + 0x10)
                h14Data?.putLE(h14VA(Self.h14Render3DWorkQueueSlotsOffset), at: Self.h14Render3DChannelOffset + 0x18)
                h14Data?.putLE(UInt32(0), at: Self.h14Render3DChannelOffset + 0x30)
                h14Data?.putLE(UInt32(1), at: Self.h14Render3DChannelOffset + 0x44)
                h14Data?.putLE(UInt32(0xFFFF_FFFF), at: Self.h14Render3DChannelOffset + 0x48)
                h14Data?.putLE(UInt32(0xFFFF_FFFF), at: Self.h14Render3DChannelOffset + 0x50)
                h14Data?.putLE(h14VA(Self.h14Render3DChannelAuxOffset), at: Self.h14Render3DChannelOffset + 0x7C)
                h14Data?[Self.h14Render3DChannelAuxOffset + 0x00] = 0xFF
                h14Data?[Self.h14Render3DChannelAuxOffset + 0x01] = 0xFF
                h14Data?.putLE(cmdRingCapacity, at: Self.h14Render3DChannelStateOffset + 0x50)
                if includeTA {
                    // cmdRing[0] = micro-op 4 (Barrier waiting on TA DAG slot 0 stamp 0x200 -> 3D stamp 0x300),
                    // cmdRing[1] = micro-op 1 (Render3D).
                    h14Data?.putLE(h14VA(Self.h14BarrierMicroOpOffset), at: Self.h14Render3DChannelCmdRingOffset + 0x00)
                    h14Data?.putLE(h14VA(Self.h14Render3DMicroOpOffset), at: Self.h14Render3DChannelCmdRingOffset + 0x08)
                    let barrier = Self.h14BarrierMicroOpOffset
                    h14Data?.putLE(UInt32(4), at: barrier + 0x00)
                    h14Data?.putLE(h11VA(Self.h13WorkFWStamp32Offset), at: barrier + 0x04)
                    h14Data?.putLE(UInt64(0), at: barrier + 0x0C)
                    h14Data?.putLE(UInt32(Self.taWorkStampValue), at: barrier + 0x14)
                    h14Data?.putLE(UInt32(taDAGSlot), at: barrier + 0x20)
                    h14Data?.putLE(UInt32(Self.render3DStampValue), at: barrier + 0x24)
                    h14Data?.putLE(UInt32(0), at: barrier + 0x30)
                } else {
                    h14Data?.putLE(h14VA(Self.h14Render3DMicroOpOffset), at: Self.h14Render3DChannelCmdRingOffset + 0x00)
                }
                // Micro-op 1 (3D Render, 0x9b0 B, 32-byte aligned).
                let r3dOp = Self.h14Render3DMicroOpOffset
                let r3dMicroseqLen: UInt32 = 0x1B4 + 0x04 + 0xBC + (isMultiFrame ? 0x04 : 0x4C)
                h14Data?.putLE(UInt32(1), at: r3dOp + 0x00)
                h14Data?.putLE(UInt32(0), at: r3dOp + 0x0C)
                h14Data?.putLE(h14VA(Self.h14Render3DMicroseqOffset), at: r3dOp + 0x14)
                h14Data?.putLE(r3dMicroseqLen, at: r3dOp + 0x1C)
                h14Data?.putLE(h14VA(Self.h14Render3DStampNodeOffset), at: r3dOp + 0x20)
                h14Data?.putLE(h14VA(Self.h14Render3DSceneOffset), at: r3dOp + 0x28)
                h14Data?.putLE(h14VA(Self.h14Render3DAuxStructOffset), at: r3dOp + 0x30)
                // 32-byte completion stamp entry at r3dOp+0x8e8: +0x00 = &fwStamp32, +0x10 = stampValue, +0x14 = eventSlot.
                h14Data?.putLE(h14VA(Self.h14Render3DFWStamp32Offset), at: r3dOp + 0x8E8)
                h14Data?.putLE(UInt32(Self.render3DStampValue), at: r3dOp + 0x8F8)
                h14Data?[r3dOp + 0x8FC] = render3DDAGSlot
                h14Data?.putLE(h14VA(Self.h14Render3DScratchOffset), at: r3dOp + 0x908)
                h14Data?.putLE(h14VA(Self.h14Render3DScratchOffset), at: r3dOp + 0x938)
                h14Data?.putLE(h14VA(Self.h14Render3DScratchOffset), at: r3dOp + 0x940)
                // Distinct 3D hardware base addresses: ISP_RGN_BASE (+0x15020 from regs64+0x30) and USC_EXEC_BASE_ISP (+0x11820 from regs64+0x180).
                h14Data?.putLE(Self.render3DRegionBase, at: Self.h14Render3DRegs64Offset + 0x30)
                h14Data?.putLE(Self.render3DShaderBase, at: Self.h14Render3DRegs64Offset + 0x180)
                if let g14DrawCacheLines {
                    // Grounded Start3D G14 render registers & attachment cache-range tables (`0x284ac` / `0x28768`):
                    // dRegs32[+0x28] -> +0x100d8 (tiles)
                    // dRegs64[+0x38] -> +0x15210 (width | height<<32)
                    // dRegs64[+0x110] -> +0x16428 (TVB_TILEMAP)
                    // dRegs64[+0x170] -> +0x10068 (USC_EXEC_BASE_3D)
                    h14Data?.putLE(VPhoneGFXG14Bridge.renderTilesWord, at: Self.h14Render3DRegs32Offset + 0x28)
                    let dim64 = UInt64(VPhoneGFXG14Bridge.renderWidth) | (UInt64(VPhoneGFXG14Bridge.renderHeight) << 32)
                    h14Data?.putLE(dim64, at: Self.h14Render3DRegs64Offset + 0x38)
                    h14Data?.putLE(Self.render3DRegionBase, at: Self.h14Render3DRegs64Offset + 0x110)
                    h14Data?.putLE(VPhoneGFXG14Bridge.shaderHeapVA, at: Self.h14Render3DRegs64Offset + 0x170)
                    // RegionB[+0x2c8/+0x2d0/+0x2d8]: attachment bank/slot/mask tables for a000/b000 0x284ac & 0x28768.
                    data.putLE(h14VA(Self.h15AttachBanksOffset), at: regionBOffset + 0x2C8)
                    data.putLE(h14VA(Self.h15AttachSlotsOffset), at: regionBOffset + 0x2D0)
                    data.putLE(h14VA(Self.h15AttachMasksOffset), at: regionBOffset + 0x2D8)
                    // Start3D attachments[0] at ms3d + 0xA0 (x27 + 0x9c) and num_attachments = 1 at ms3d + 0x1A0.
                    let ms3dAttach = Self.h14Render3DMicroseqOffset + 0x0A0
                    h14Data?.putLE(VPhoneGFXG14Bridge.outputBufferVA, at: ms3dAttach + 0x00)
                    h14Data?.putLE(g14DrawCacheLines, at: ms3dAttach + 0x08)
                    h14Data?[ms3dAttach + 0x0C] = 0
                    h14Data?.putLE(UInt16(1), at: ms3dAttach + 0x0E)
                    h14Data?.putLE(UInt32(1), at: ms3dAttach + 0x100)
                }
                // Packed 3D microsequence: Start3D (0x1b4) -> WaitForIdle (0x04) -> Finish3D (0xbc) -> RetireStamp (0x4c).
                let ms3d = Self.h14Render3DMicroseqOffset
                // 1) Opcode 7 (Start3D, 4-byte header + 0x1b0 body = 0x1b4 B, pre-indexed x27 = ms3d + 0x04)
                h14Data?.putLE(UInt32(7), at: ms3d + 0x000)
                h14Data?.putLE(h14VA(Self.h14Render3DRegs32Offset), at: ms3d + 0x004)
                h14Data?.putLE(h14VA(Self.h14Render3DRegs64Offset), at: ms3d + 0x00C)
                h14Data?.putLE(h14VA(Self.h14Render3DSceneOffset), at: ms3d + 0x014)
                h14Data?.putLE(h14VA(Self.h14Render3DStatusSlotsOffset), at: ms3d + 0x01C)
                h14Data?.putLE(h14VA(Self.h14Render3DZeroFlagOffset), at: ms3d + 0x024)
                h14Data?.putLE(h14VA(Self.h14Render3DZeroFlagOffset), at: ms3d + 0x02C)
                h14Data?.putLE(h14VA(Self.h14Render3DZeroFlagOffset), at: ms3d + 0x034)
                h14Data?.putLE(h14VA(Self.h14Render3DZeroFlagOffset), at: ms3d + 0x03C)
                h14Data?.putLE(h14VA(Self.h14Render3DChannelOffset), at: ms3d + 0x044)
                h14Data?.putLE(h14VA(Self.h14Render3DZeroFlagOffset), at: ms3d + 0x074)
                h14Data?.putLE(h14VA(Self.h14Render3DZeroFlagOffset), at: ms3d + 0x07C)
                // 2) Opcode 0 (WaitForIdle, 0x04 B: 3D finished IRQ bit 10 = 0x400 << 6 = 0x0001_0000)
                h14Data?.putLE(UInt32(0x0001_0000), at: ms3d + 0x1B4)
                // 3) Opcode 8 (Finish3D, 0xbc B, x19 = f3d + 0x04)
                let f3d = ms3d + 0x1B8
                h14Data?.putLE(UInt32(8), at: f3d + 0x00)
                h14Data?.putLE(h14VA(Self.h14Render3DFWStamp32Offset), at: f3d + 0x0C)
                h14Data?.putLE(UInt32(Self.render3DStampValue), at: f3d + 0x14)
                h14Data?.putLE(h14VA(Self.h14Render3DSceneOffset), at: f3d + 0x1C)
                h14Data?.putLE(h14VA(Self.h14Render3DAuxStructOffset), at: f3d + 0x24)
                h14Data?.putLE(h14VA(Self.h14Render3DStatusSlotsOffset), at: f3d + 0x30)
                h14Data?.putLE(h14VA(Self.h14Render3DZeroFlagOffset), at: f3d + 0x38)
                h14Data?.putLE(h14VA(Self.h14Render3DZeroFlagOffset), at: f3d + 0x40)
                h14Data?.putLE(h14VA(Self.h14Render3DScratchOffset), at: f3d + 0x48)
                h14Data?.putLE(h14VA(Self.h14Render3DChannelOffset), at: f3d + 0x50)
                h14Data?.putLE(h14VA(Self.h14Render3DMicroOpOffset), at: f3d + 0x58)
                h14Data?.putLE(h14VA(Self.h14Render3DScratchOffset), at: f3d + 0x64)
                if g14DrawCacheLines != nil {
                    // Finish3D attachment-release flag (x19 + 0x98 == f3d + 0x9c) -> invokes 0x28768 to clear SGX +0x17048.
                    h14Data?[f3d + 0x9C] = 1
                }
                h14Data?.putLE(h14VA(Self.h14Render3DScratchOffset), at: f3d + 0xAD)
                // 4) Opcode 14 (RetireStamp, 0x4c B)
                let rs3d = ms3d + 0x274
                if isMultiFrame {
                    // Frame 1 ends with Opcode 2 (End / ReleaseSlot, 4 B -> 0x17884 -> 0x11fe4)
                    // which releases 3D slot 0 and retires fwStamp32 (0x300) via 0x1a12c.
                    h14Data?.putLE(UInt32(2), at: rs3d + 0x00)
                } else {
                    h14Data?.putLE(UInt32(14), at: rs3d + 0x00)
                    h14Data?.putLE(UInt32(0), at: rs3d + 0x04)
                    h14Data?.putLE(Self.render3DEventTag, at: rs3d + 0x10)
                    h14Data?.putLE(Self.render3DStampValue, at: rs3d + 0x18)
                    h14Data?.putLE(UInt64(0), at: rs3d + 0x20)
                    h14Data?.putLE(h14VA(Self.h14Render3DStamp64Offset), at: rs3d + 0x28)
                    h14Data?.putLE(h14VA(Self.h14Render3DFWStamp32Offset), at: rs3d + 0x30)
                    h14Data?.putLE(UInt32(Self.render3DStampValue), at: rs3d + 0x38)
                }
                if isMultiFrame {
                    // Frame 2 sequential submission on Doorbell 1 (TX ring[1] on all 3 pipes,
                    // contiguous +0x100 stamps: Compute 0x200 -> TA 0x300 -> 3D 0x400).
                    // Compute TX[1] & cmdRing[1] (cdmStream2VA, stamp 0x200):
                    if !isLongStream {
                        h11Data?.putLE(h11VA(Self.h13ComputeChannelOffset), at: Self.h13ComputeRingEntriesOffset + 0x18 + 0x08)
                        h11Data?.putLE(UInt32(2), at: Self.h13ComputeRingEntriesOffset + 0x18 + 0x10)
                        h11Data?.putLE(UInt16(2), at: Self.h13ComputeRingEntriesOffset + 0x18 + 0x14)
                        h11Data?[Self.h13ComputeRingEntriesOffset + 0x18 + 0x16] = 0
                        h11Data?[Self.h13ComputeRingEntriesOffset + 0x18 + 0x17] = 0
                    }
                    h11Data?.putLE(h17VA(Self.h17F2ComputeMicroOpOffset), at: Self.h13ComputeChannelCmdRingOffset + 0x08)
                    h17Data?.putLE(h16VA(Self.h16ComputeScratchOffset + 0x40), at: Self.h17F2ComputeStampNodeOffset + 0x00)
                    h17Data?.putLE(UInt32(0), at: Self.h17F2ComputeStampNodeOffset + 0x0C)
                    let cl2Op = Self.h17F2ComputeMicroOpOffset
                    let clMicroseqLen: UInt32 = 0x16C + 0x04 + 0x84 + 0x4C
                    h17Data?.putLE(UInt32(3), at: cl2Op + 0x00)
                    h17Data?.putLE(UInt32(0), at: cl2Op + 0x0C)
                    h17Data?.putLE(h17VA(Self.h17F2ComputeStampNodeOffset), at: cl2Op + 0x10)
                    h17Data?.putLE(h17VA(Self.h17F2ComputeMicroseqOffset), at: cl2Op + 0x1E8)
                    h17Data?.putLE(clMicroseqLen, at: cl2Op + 0x1F0)
                    h17Data?.putLE(h16VA(Self.h16ComputeFWStamp32Offset), at: cl2Op + 0x298)
                    h17Data?.putLE(UInt32(Self.compute2StampValue), at: cl2Op + 0x2A8)
                    h17Data?[cl2Op + 0x2AC] = 0
                    h17Data?.putLE(h16VA(Self.h16ComputeScratchOffset), at: cl2Op + 0x2B8)
                    h17Data?.putLE(h16VA(Self.h16ComputeScratchOffset), at: cl2Op + 0x2CC)
                    h17Data?.putLE(h16VA(Self.h16ComputeScratchOffset), at: cl2Op + 0x2D4)
                    h17Data?.putLE(VPhoneGFXG14Bridge.cdmStream2VA, at: Self.h17F2ComputeRegs64Offset + 0x08)
                    h17Data?.putLE(VPhoneGFXG14Bridge.shaderHeapVA, at: Self.h17F2ComputeRegs64Offset + 0x30)
                    h17Data?.putLE(Self.computeControlStreamBase, at: Self.h17F2ComputeRegs64Offset + 0x40)
                    let msCL2 = Self.h17F2ComputeMicroseqOffset
                    h17Data?.putLE(UInt32(11), at: msCL2 + 0x000)
                    h17Data?.putLE(h16VA(Self.h16ComputeScratchOffset), at: msCL2 + 0x004)
                    h17Data?.putLE(h17VA(Self.h17F2ComputeRegs64Offset), at: msCL2 + 0x00C)
                    h17Data?.putLE(h16VA(Self.h16ComputeStatusSlotsOffset), at: msCL2 + 0x014)
                    h17Data?.putLE(h11VA(Self.h13ComputeChannelOffset), at: msCL2 + 0x01C)
                    h17Data?.putLE(h16VA(Self.h16ComputeZeroFlagOffset), at: msCL2 + 0x03C)
                    h17Data?.putLE(h16VA(Self.h16ComputeZeroFlagOffset), at: msCL2 + 0x158)
                    h17Data?.putLE(UInt32(0x0080_0000), at: msCL2 + 0x16C)
                    let fc2 = msCL2 + 0x170
                    h17Data?.putLE(UInt32(12), at: fc2 + 0x00)
                    h17Data?.putLE(h16VA(Self.h16ComputeStatusSlotsOffset), at: fc2 + 0x04)
                    h17Data?.putLE(h11VA(Self.h13ComputeChannelOffset), at: fc2 + 0x0C)
                    h17Data?.putLE(h16VA(Self.h16ComputeScratchOffset), at: fc2 + 0x18)
                    h17Data?.putLE(h16VA(Self.h16ComputeFWStamp32Offset), at: fc2 + 0x2C)
                    h17Data?.putLE(UInt32(Self.compute2StampValue), at: fc2 + 0x34)
                    h17Data?.putLE(h16VA(Self.h16ComputeZeroFlagOffset), at: fc2 + 0x71)
                    let rsCL2 = msCL2 + 0x1F4
                    h17Data?.putLE(UInt32(14), at: rsCL2 + 0x00)
                    h17Data?.putLE(UInt32(0), at: rsCL2 + 0x04)
                    h17Data?.putLE(Self.computeEventTag, at: rsCL2 + 0x10)
                    h17Data?.putLE(Self.compute2StampValue, at: rsCL2 + 0x18)
                    h17Data?.putLE(UInt64(0), at: rsCL2 + 0x20)
                    h17Data?.putLE(h16VA(Self.h16ComputeStamp64Offset), at: rsCL2 + 0x28)
                    h17Data?.putLE(h16VA(Self.h16ComputeFWStamp32Offset), at: rsCL2 + 0x30)
                    h17Data?.putLE(UInt32(Self.compute2StampValue), at: rsCL2 + 0x38)

                    // TA TX[1] & cmdRing[2..3] (Barrier waiting on Compute 0x200 -> TA 0x300):
                    if !isLongStream {
                        h11Data?.putLE(h11VA(Self.h11TAChannelOffset), at: Self.h11TARingEntriesOffset + 0x18 + 0x08)
                        h11Data?.putLE(UInt32(0), at: Self.h11TARingEntriesOffset + 0x18 + 0x10)
                        h11Data?.putLE(UInt16(4), at: Self.h11TARingEntriesOffset + 0x18 + 0x14)
                        h11Data?[Self.h11TARingEntriesOffset + 0x18 + 0x16] = 1
                        h11Data?[Self.h11TARingEntriesOffset + 0x18 + 0x17] = 0
                    }
                    h11Data?.putLE(h17VA(Self.h17F2TABarrierMicroOpOffset), at: Self.h11TAChannelCmdRingOffset + 0x10)
                    h11Data?.putLE(h17VA(Self.h17F2TAMicroOpOffset), at: Self.h11TAChannelCmdRingOffset + 0x18)
                    let taB2 = Self.h17F2TABarrierMicroOpOffset
                    h17Data?.putLE(UInt32(4), at: taB2 + 0x00)
                    h17Data?.putLE(h16VA(Self.h16ComputeFWStamp32Offset), at: taB2 + 0x04)
                    h17Data?.putLE(UInt64(0), at: taB2 + 0x0C)
                    h17Data?.putLE(UInt32(Self.compute2StampValue), at: taB2 + 0x14)
                    h17Data?.putLE(UInt32(0), at: taB2 + 0x20)
                    h17Data?.putLE(UInt32(Self.taFrame2StampValue), at: taB2 + 0x24)
                    h17Data?.putLE(UInt32(0), at: taB2 + 0x30)
                    h17Data?.putLE(h11VA(Self.h13ScratchOffset + 0x40), at: Self.h17F2TAStampNodeOffset + 0x00)
                    h17Data?.putLE(UInt32(0), at: Self.h17F2TAStampNodeOffset + 0x0C)
                    let ta2Op = Self.h17F2TAMicroOpOffset
                    let taMicroseqLen: UInt32 = 0x19C + 0x04 + 0x9C + 0x4C
                    h17Data?.putLE(UInt32(0), at: ta2Op + 0x00)
                    h17Data?.putLE(UInt32(0), at: ta2Op + 0x0C)
                    h17Data?.putLE(h17VA(Self.h17F2TAStampNodeOffset), at: ta2Op + 0x10)
                    h17Data?.putLE(h11VA(Self.h13AuxStructOffset), at: ta2Op + 0x20)
                    h17Data?.putLE(h11VA(Self.h13SceneOffset), at: ta2Op + 0x28)
                    h17Data?.putLE(h17VA(Self.h17F2TAMicroseqOffset), at: ta2Op + 0x46C)
                    h17Data?.putLE(taMicroseqLen, at: ta2Op + 0x474)
                    h17Data?.putLE(h11VA(Self.h13WorkFWStamp32Offset), at: ta2Op + 0x584)
                    h17Data?.putLE(UInt32(Self.taFrame2StampValue), at: ta2Op + 0x594)
                    h17Data?[ta2Op + 0x598] = 1
                    h17Data?.putLE(h11VA(Self.h13ScratchOffset), at: ta2Op + 0x5A4)
                    h17Data?.putLE(h11VA(Self.h13ScratchOffset), at: ta2Op + 0x5D4)
                    h17Data?.putLE(h11VA(Self.h13ScratchOffset), at: ta2Op + 0x5DC)
                    let msTA2 = Self.h17F2TAMicroseqOffset
                    h17Data?.putLE(UInt32(5), at: msTA2 + 0x000)
                    h17Data?.putLE(h11VA(Self.h13Regs32Offset), at: msTA2 + 0x004)
                    h17Data?.putLE(h11VA(Self.h13Regs64Offset), at: msTA2 + 0x00C)
                    h17Data?.putLE(h11VA(Self.h13ZeroFlagOffset), at: msTA2 + 0x014)
                    h17Data?.putLE(h11VA(Self.h13SceneOffset), at: msTA2 + 0x01C)
                    h17Data?.putLE(h11VA(Self.h13StatusSlotsOffset), at: msTA2 + 0x024)
                    h17Data?.putLE(h11VA(Self.h11TAChannelOffset), at: msTA2 + 0x02C)
                    h17Data?.putLE(h11VA(Self.h13ZeroFlagOffset), at: msTA2 + 0x034)
                    h17Data?.putLE(h11VA(Self.h13ZeroFlagOffset), at: msTA2 + 0x05C)
                    h17Data?.putLE(h11VA(Self.h13ScratchOffset), at: msTA2 + 0x064)
                    h17Data?.putLE(UInt32(0x0000_0100), at: msTA2 + 0x19C)
                    let ft2 = msTA2 + 0x1A0
                    h17Data?.putLE(UInt32(6), at: ft2 + 0x00)
                    h17Data?.putLE(h11VA(Self.h13SceneOffset), at: ft2 + 0x04)
                    h17Data?.putLE(h11VA(Self.h13AuxStructOffset), at: ft2 + 0x0C)
                    h17Data?.putLE(h11VA(Self.h13StatusSlotsOffset), at: ft2 + 0x14)
                    h17Data?.putLE(h11VA(Self.h11TAChannelOffset), at: ft2 + 0x1C)
                    h17Data?.putLE(h11VA(Self.h13ZeroFlagOffset), at: ft2 + 0x24)
                    h17Data?.putLE(h11VA(Self.h13ScratchOffset), at: ft2 + 0x34)
                    h17Data?.putLE(h11VA(Self.h13WorkFWStamp32Offset), at: ft2 + 0x48)
                    h17Data?.putLE(UInt32(Self.taFrame2StampValue), at: ft2 + 0x50)
                    let rsTA2 = msTA2 + 0x23C
                    h17Data?.putLE(UInt32(14), at: rsTA2 + 0x00)
                    h17Data?.putLE(UInt32(0), at: rsTA2 + 0x04)
                    h17Data?.putLE(Self.taWorkEventTag, at: rsTA2 + 0x10)
                    h17Data?.putLE(Self.taFrame2StampValue, at: rsTA2 + 0x18)
                    h17Data?.putLE(UInt64(0), at: rsTA2 + 0x20)
                    h17Data?.putLE(h11VA(Self.h13WorkStamp64Offset), at: rsTA2 + 0x28)
                    h17Data?.putLE(h11VA(Self.h13WorkFWStamp32Offset), at: rsTA2 + 0x30)
                    h17Data?.putLE(UInt32(Self.taFrame2StampValue), at: rsTA2 + 0x38)

                    // 3D TX[1] & cmdRing[2..3] (Barrier waiting on TA 0x300 -> 3D 0x400):
                    if !isLongStream {
                        h14Data?.putLE(h14VA(Self.h14Render3DChannelOffset), at: Self.h14Render3DRingEntriesOffset + 0x18 + 0x08)
                        h14Data?.putLE(UInt32(1), at: Self.h14Render3DRingEntriesOffset + 0x18 + 0x10)
                        h14Data?.putLE(UInt16(4), at: Self.h14Render3DRingEntriesOffset + 0x18 + 0x14)
                        h14Data?[Self.h14Render3DRingEntriesOffset + 0x18 + 0x16] = 2
                        h14Data?[Self.h14Render3DRingEntriesOffset + 0x18 + 0x17] = 0
                    }
                    h14Data?.putLE(h17VA(Self.h17F23DBarrierMicroOpOffset), at: Self.h14Render3DChannelCmdRingOffset + 0x10)
                    h14Data?.putLE(h17VA(Self.h17F23DMicroOpOffset), at: Self.h14Render3DChannelCmdRingOffset + 0x18)
                    let r3dB2 = Self.h17F23DBarrierMicroOpOffset
                    h17Data?.putLE(UInt32(4), at: r3dB2 + 0x00)
                    h17Data?.putLE(h11VA(Self.h13WorkFWStamp32Offset), at: r3dB2 + 0x04)
                    h17Data?.putLE(UInt64(0), at: r3dB2 + 0x0C)
                    h17Data?.putLE(UInt32(Self.taFrame2StampValue), at: r3dB2 + 0x14)
                    h17Data?.putLE(UInt32(1), at: r3dB2 + 0x20)
                    h17Data?.putLE(UInt32(Self.render3DFrame2StampValue), at: r3dB2 + 0x24)
                    h17Data?.putLE(UInt32(0), at: r3dB2 + 0x30)
                    h17Data?.putLE(h14VA(Self.h14Render3DScratchOffset + 0x40), at: Self.h17F23DStampNodeOffset + 0x00)
                    h17Data?.putLE(UInt32(0), at: Self.h17F23DStampNodeOffset + 0x0C)
                    let r3d2Op = Self.h17F23DMicroOpOffset
                    let r3dMicroseqLen: UInt32 = 0x1B4 + 0x04 + 0xBC + 0x4C
                    h17Data?.putLE(UInt32(1), at: r3d2Op + 0x00)
                    h17Data?.putLE(UInt32(0), at: r3d2Op + 0x0C)
                    h17Data?.putLE(h17VA(Self.h17F23DMicroseqOffset), at: r3d2Op + 0x14)
                    h17Data?.putLE(r3dMicroseqLen, at: r3d2Op + 0x1C)
                    h17Data?.putLE(h17VA(Self.h17F23DStampNodeOffset), at: r3d2Op + 0x20)
                    h17Data?.putLE(h14VA(Self.h14Render3DSceneOffset), at: r3d2Op + 0x28)
                    h17Data?.putLE(h14VA(Self.h14Render3DAuxStructOffset), at: r3d2Op + 0x30)
                    h17Data?.putLE(h14VA(Self.h14Render3DFWStamp32Offset), at: r3d2Op + 0x8E8)
                    h17Data?.putLE(UInt32(Self.render3DFrame2StampValue), at: r3d2Op + 0x8F8)
                    h17Data?[r3d2Op + 0x8FC] = 2
                    h17Data?.putLE(h14VA(Self.h14Render3DScratchOffset), at: r3d2Op + 0x908)
                    h17Data?.putLE(h14VA(Self.h14Render3DScratchOffset), at: r3d2Op + 0x938)
                    h17Data?.putLE(h14VA(Self.h14Render3DScratchOffset), at: r3d2Op + 0x940)
                    let ms3d2 = Self.h17F23DMicroseqOffset
                    h17Data?.putLE(UInt32(7), at: ms3d2 + 0x000)
                    h17Data?.putLE(h14VA(Self.h14Render3DRegs32Offset), at: ms3d2 + 0x004)
                    h17Data?.putLE(h14VA(Self.h14Render3DRegs64Offset), at: ms3d2 + 0x00C)
                    h17Data?.putLE(h14VA(Self.h14Render3DSceneOffset), at: ms3d2 + 0x014)
                    h17Data?.putLE(h14VA(Self.h14Render3DStatusSlotsOffset), at: ms3d2 + 0x01C)
                    h17Data?.putLE(h14VA(Self.h14Render3DZeroFlagOffset), at: ms3d2 + 0x024)
                    h17Data?.putLE(h14VA(Self.h14Render3DZeroFlagOffset), at: ms3d2 + 0x02C)
                    h17Data?.putLE(h14VA(Self.h14Render3DZeroFlagOffset), at: ms3d2 + 0x034)
                    h17Data?.putLE(h14VA(Self.h14Render3DZeroFlagOffset), at: ms3d2 + 0x03C)
                    h17Data?.putLE(h14VA(Self.h14Render3DChannelOffset), at: ms3d2 + 0x044)
                    h17Data?.putLE(h14VA(Self.h14Render3DZeroFlagOffset), at: ms3d2 + 0x074)
                    h17Data?.putLE(h14VA(Self.h14Render3DZeroFlagOffset), at: ms3d2 + 0x07C)
                    let ms3d2Attach = ms3d2 + 0x0A0
                    let frame2OutputVA = (variant == .submitG14MultiFrameDoubleBuffered || isStream)
                        ? VPhoneGFXG14Bridge.outputBuffer2VA
                        : VPhoneGFXG14Bridge.outputBufferVA
                    h17Data?.putLE(frame2OutputVA, at: ms3d2Attach + 0x00)
                    h17Data?.putLE(VPhoneGFXG14Bridge.renderCacheLines, at: ms3d2Attach + 0x08)
                    h17Data?[ms3d2Attach + 0x0C] = 0
                    h17Data?.putLE(UInt16(1), at: ms3d2Attach + 0x0E)
                    h17Data?.putLE(UInt32(1), at: ms3d2Attach + 0x100)
                    h17Data?.putLE(UInt32(0x0001_0000), at: ms3d2 + 0x1B4)
                    let f3d2 = ms3d2 + 0x1B8
                    h17Data?.putLE(UInt32(8), at: f3d2 + 0x00)
                    h17Data?.putLE(h14VA(Self.h14Render3DFWStamp32Offset), at: f3d2 + 0x0C)
                    h17Data?.putLE(UInt32(Self.render3DFrame2StampValue), at: f3d2 + 0x14)
                    h17Data?.putLE(h14VA(Self.h14Render3DSceneOffset), at: f3d2 + 0x1C)
                    h17Data?.putLE(h14VA(Self.h14Render3DAuxStructOffset), at: f3d2 + 0x24)
                    h17Data?.putLE(h14VA(Self.h14Render3DStatusSlotsOffset), at: f3d2 + 0x30)
                    h17Data?.putLE(h14VA(Self.h14Render3DZeroFlagOffset), at: f3d2 + 0x38)
                    h17Data?.putLE(h14VA(Self.h14Render3DZeroFlagOffset), at: f3d2 + 0x40)
                    h17Data?.putLE(h14VA(Self.h14Render3DScratchOffset), at: f3d2 + 0x48)
                    h17Data?.putLE(h14VA(Self.h14Render3DChannelOffset), at: f3d2 + 0x50)
                    h17Data?.putLE(h17VA(Self.h17F23DMicroOpOffset), at: f3d2 + 0x58)
                    h17Data?.putLE(h14VA(Self.h14Render3DScratchOffset), at: f3d2 + 0x64)
                    h17Data?[f3d2 + 0x9C] = 1
                    h17Data?.putLE(h14VA(Self.h14Render3DScratchOffset), at: f3d2 + 0xAD)
                    let rs3d2 = ms3d2 + 0x274
                    h17Data?.putLE(UInt32(14), at: rs3d2 + 0x00)
                    h17Data?.putLE(UInt32(0), at: rs3d2 + 0x04)
                    h17Data?.putLE(Self.render3DEventTag, at: rs3d2 + 0x10)
                    h17Data?.putLE(Self.render3DFrame2StampValue, at: rs3d2 + 0x18)
                    h17Data?.putLE(UInt64(0), at: rs3d2 + 0x20)
                    h17Data?.putLE(h14VA(Self.h14Render3DStamp64Offset), at: rs3d2 + 0x28)
                    h17Data?.putLE(h14VA(Self.h14Render3DFWStamp32Offset), at: rs3d2 + 0x30)
                    h17Data?.putLE(UInt32(Self.render3DFrame2StampValue), at: rs3d2 + 0x38)

                    if isLongStream {
                        guard streamFrames <= 255 else {
                            throw VPhoneT8110Error("Long stream frame count exceeds 256-entry TX ring")
                        }
                        // Pre-seed all 3 TX rings at index 224 (`0xE0`) and Event RX ring at 128 (`0x80`)
                        // so 64 continuous frames cross the 256-entry TX ring wrap (`255 -> 0`), the 32-entry
                        // channel cmdRing wrap (2× Compute, 4× TA, 4× 3D), and the 256-entry Event RX ring wrap.
                        let txStart = Self.h21LongStreamTXStart
                        h11Data?.putLE(txStart, at: Self.h13ComputeRingReadPtrOffset)
                        h11Data?.putLE(txStart, at: Self.h13ComputeRingCachedWritePtrOffset)
                        h11Data?.putLE(txStart, at: Self.h13ComputeRingWritePtrOffset)
                        h11Data?.putLE(txStart, at: Self.h11TARingReadPtrOffset)
                        h11Data?.putLE(txStart, at: Self.h11TARingCachedWritePtrOffset)
                        h11Data?.putLE(txStart, at: Self.h11TARingWritePtrOffset)
                        h14Data?.putLE(txStart, at: Self.h14Render3DRingReadPtrOffset)
                        h14Data?.putLE(txStart, at: Self.h14Render3DRingCachedWritePtrOffset)
                        h14Data?.putLE(txStart, at: Self.h14Render3DRingWritePtrOffset)
                        h11Data?.putLE(Self.h21LongStreamEventStart, at: Self.h11EventHeaderOffset + 0x00)
                        h11Data?.putLE(Self.h21LongStreamEventStart, at: Self.h11EventHeaderOffset + 0x20)
                        // Fill all 32 slots of each channel's cmdRing with alternating ping-pong micro-ops.
                        for slot in 0 ..< Int(cmdRingCapacity) {
                            let even = slot.isMultiple(of: 2)
                            h11Data?.putLE(even ? h11VA(Self.h13ComputeMicroOpOffset) : h17VA(Self.h17F2ComputeMicroOpOffset),
                                           at: Self.h13ComputeChannelCmdRingOffset + slot * 8)
                        }
                        for pair in 0 ..< (Int(cmdRingCapacity) / 2) {
                            let even = pair.isMultiple(of: 2)
                            h11Data?.putLE(even ? h16VA(Self.h16TABarrierMicroOpOffset) : h17VA(Self.h17F2TABarrierMicroOpOffset),
                                           at: Self.h11TAChannelCmdRingOffset + (pair * 2) * 8)
                            h11Data?.putLE(even ? h11VA(Self.h11TAMicroOpOffset) : h17VA(Self.h17F2TAMicroOpOffset),
                                           at: Self.h11TAChannelCmdRingOffset + (pair * 2 + 1) * 8)
                            h14Data?.putLE(even ? h14VA(Self.h14BarrierMicroOpOffset) : h17VA(Self.h17F23DBarrierMicroOpOffset),
                                           at: Self.h14Render3DChannelCmdRingOffset + (pair * 2) * 8)
                            h14Data?.putLE(even ? h14VA(Self.h14Render3DMicroOpOffset) : h17VA(Self.h17F23DMicroOpOffset),
                                           at: Self.h14Render3DChannelCmdRingOffset + (pair * 2 + 1) * 8)
                        }
                        // Populate all 64 TX ring entries wrapping from 224..255 into 0..31.
                        for frame in 0 ..< streamFrames {
                            let txSlot = (Int(txStart) + frame) & 0xFF
                            let txOff = txSlot * 0x18
                            let inv: UInt8 = frame == 0 ? 1 : 0
                            let clWptr = UInt16((frame + 1) % Int(cmdRingCapacity))
                            let ta3DWptr = UInt16(((frame + 1) * 2) % Int(cmdRingCapacity))
                            h17Data?.putLE(h11VA(Self.h13ComputeChannelOffset), at: Self.h21LongComputeTXRingEntriesOffset + txOff + 0x08)
                            h17Data?.putLE(UInt32(2), at: Self.h21LongComputeTXRingEntriesOffset + txOff + 0x10)
                            h17Data?.putLE(clWptr, at: Self.h21LongComputeTXRingEntriesOffset + txOff + 0x14)
                            h17Data?[Self.h21LongComputeTXRingEntriesOffset + txOff + 0x16] = 0
                            h17Data?[Self.h21LongComputeTXRingEntriesOffset + txOff + 0x17] = inv

                            h11Data?.putLE(h11VA(Self.h11TAChannelOffset), at: Self.h11TARingEntriesOffset + txOff + 0x08)
                            h11Data?.putLE(UInt32(0), at: Self.h11TARingEntriesOffset + txOff + 0x10)
                            h11Data?.putLE(ta3DWptr, at: Self.h11TARingEntriesOffset + txOff + 0x14)
                            h11Data?[Self.h11TARingEntriesOffset + txOff + 0x16] = 1
                            h11Data?[Self.h11TARingEntriesOffset + txOff + 0x17] = inv

                            h17Data?.putLE(h14VA(Self.h14Render3DChannelOffset), at: Self.h21Long3DTXRingEntriesOffset + txOff + 0x08)
                            h17Data?.putLE(UInt32(1), at: Self.h21Long3DTXRingEntriesOffset + txOff + 0x10)
                            h17Data?.putLE(ta3DWptr, at: Self.h21Long3DTXRingEntriesOffset + txOff + 0x14)
                            h17Data?[Self.h21Long3DTXRingEntriesOffset + txOff + 0x16] = 2
                            h17Data?[Self.h21Long3DTXRingEntriesOffset + txOff + 0x17] = inv
                        }
                    } else if isStream, streamFrames > 2 {
                        guard streamFrames <= 16 else {
                            throw VPhoneT8110Error("Stream frame count exceeds cmdRing capacity")
                        }
                        for frame in 2 ..< streamFrames {
                            let even = frame.isMultiple(of: 2)
                            let txOff = frame * 0x18
                            // Compute TX[frame] & cmdRing[frame]:
                            h11Data?.putLE(h11VA(Self.h13ComputeChannelOffset), at: Self.h13ComputeRingEntriesOffset + txOff + 0x08)
                            h11Data?.putLE(UInt32(2), at: Self.h13ComputeRingEntriesOffset + txOff + 0x10)
                            h11Data?.putLE(UInt16(frame + 1), at: Self.h13ComputeRingEntriesOffset + txOff + 0x14)
                            h11Data?[Self.h13ComputeRingEntriesOffset + txOff + 0x16] = 0
                            h11Data?[Self.h13ComputeRingEntriesOffset + txOff + 0x17] = 0
                            h11Data?.putLE(even ? h11VA(Self.h13ComputeMicroOpOffset) : h17VA(Self.h17F2ComputeMicroOpOffset),
                                           at: Self.h13ComputeChannelCmdRingOffset + frame * 8)
                            // TA TX[frame] & cmdRing[2*frame ..< 2*frame+2]:
                            h11Data?.putLE(h11VA(Self.h11TAChannelOffset), at: Self.h11TARingEntriesOffset + txOff + 0x08)
                            h11Data?.putLE(UInt32(0), at: Self.h11TARingEntriesOffset + txOff + 0x10)
                            h11Data?.putLE(UInt16((frame + 1) * 2), at: Self.h11TARingEntriesOffset + txOff + 0x14)
                            h11Data?[Self.h11TARingEntriesOffset + txOff + 0x16] = 1
                            h11Data?[Self.h11TARingEntriesOffset + txOff + 0x17] = 0
                            h11Data?.putLE(even ? h16VA(Self.h16TABarrierMicroOpOffset) : h17VA(Self.h17F2TABarrierMicroOpOffset),
                                           at: Self.h11TAChannelCmdRingOffset + (frame * 2) * 8)
                            h11Data?.putLE(even ? h11VA(Self.h11TAMicroOpOffset) : h17VA(Self.h17F2TAMicroOpOffset),
                                           at: Self.h11TAChannelCmdRingOffset + (frame * 2 + 1) * 8)
                            // 3D TX[frame] & cmdRing[2*frame ..< 2*frame+2]:
                            h14Data?.putLE(h14VA(Self.h14Render3DChannelOffset), at: Self.h14Render3DRingEntriesOffset + txOff + 0x08)
                            h14Data?.putLE(UInt32(1), at: Self.h14Render3DRingEntriesOffset + txOff + 0x10)
                            h14Data?.putLE(UInt16((frame + 1) * 2), at: Self.h14Render3DRingEntriesOffset + txOff + 0x14)
                            h14Data?[Self.h14Render3DRingEntriesOffset + txOff + 0x16] = 2
                            h14Data?[Self.h14Render3DRingEntriesOffset + txOff + 0x17] = 0
                            h14Data?.putLE(even ? h14VA(Self.h14BarrierMicroOpOffset) : h17VA(Self.h17F23DBarrierMicroOpOffset),
                                           at: Self.h14Render3DChannelCmdRingOffset + (frame * 2) * 8)
                            h14Data?.putLE(even ? h14VA(Self.h14Render3DMicroOpOffset) : h17VA(Self.h17F23DMicroOpOffset),
                                           at: Self.h14Render3DChannelCmdRingOffset + (frame * 2 + 1) * 8)
                        }
                    }
                }
            case .submitG14MultiSlot, .submitG14Fault,
                 .submitG14Preempt, .submitG14NonMMUFault, .submitG14QueueLifecycle:
                let isFault = variant.isFaultVariant
                let isPreempt = variant == .submitG14Preempt
                let isNonMMUFault: Bool
                if case .submitG14NonMMUFault = variant { isNonMMUFault = true } else { isNonMMUFault = false }
                let isQueueLifecycle = variant == .submitG14QueueLifecycle
                let includeSecondChannel: Bool
                if case let .submitG14Fault(recover) = variant {
                    includeSecondChannel = recover
                } else if case let .submitG14NonMMUFault(recover) = variant {
                    includeSecondChannel = recover
                } else {
                    includeSecondChannel = true
                }
                let hwdataOffset = 2 * Self.pageSize
                data.putLE(UInt32(0x3), at: hwdataOffset + 0x2668)
                data.putLE(UInt32(0x5), at: hwdataOffset + 0x266C)
                // Restrict CDM to 1 HW slot (slot 0) on preemption so Priority-0 hiChannel must
                // preempt in-flight Priority-1 loChannel via a000/b000 0x1b298 -> 0x12264.
                data.putLE(UInt32(isPreempt ? 0x1 : 0x7), at: hwdataOffset + 0x2670)
                if isNonMMUFault {
                    // HardwareDataA[+0x1024] -> [0xed034] = 2 enables GPU IRQ bit 34 (0x4_0000_0000)
                    // in SGX +0x10a08 (0xE_0002_0C3C) and AGFARecoverFromFault +0x11108 decode.
                    data.putLE(UInt32(2), at: hwdataOffset + 0x1024)
                }
                h11Data?.putLE(UInt32(1), at: Self.h11RegionDDAGInitFlagOffset)
                if isFault || isPreempt || isQueueLifecycle {
                    // Isolated 4 KB-spaced status buffers so AGFARecoverFromFault's memset(..., 0, 0x600)
                    // at a000 0x7590..0x75e0 cannot overlap adjacent structures, and 0x12264's global
                    // RegionB[+0x264] CDM status buffer matches StartCompute/FinishCompute's statusSlotsVA.
                    data.putLE(h17VA(Self.h17StatsRingHeaderOffset), at: regionBOffset + 0x1F0)
                    data.putLE(h17VA(Self.h17StatsRingEntriesOffset), at: regionBOffset + 0x1F8)
                    data.putLE(h17VA(Self.h17StatusBuf0Offset), at: regionBOffset + 0x254)
                    data.putLE(h17VA(Self.h17StatusBuf1Offset), at: regionBOffset + 0x25C)
                    data.putLE(h17VA(Self.h17StatusBuf2Offset), at: regionBOffset + 0x264)
                    data.putLE(h17VA(Self.h17FaultStatusBlockOffset), at: regionBOffset + 0x26C)
                }
                if isFault {
                    // RegionE[+0x3b80]: telemetry counter pointer dereferenced by 0x293d4 during AGFAPowerHandlePowerDown.
                    data.putLE(zeroRingsVA, at: 9 * Self.pageSize + 0x3B80)
                    if includeSecondChannel, let h17Base = h17DataBase {
                        // IOMapping[9] (kAGFIPIORegionTypePTD): Power Telemetry Data scratch page for 0x25ba4 -> 0x46f2c -> 0x22b9c.
                        setIOMapping(index: Self.ptdRegionIndex,
                                     phys: h17Base + 2 * page,
                                     virt: h17VA(2 * Self.pageSize),
                                     size: page)
                    }
                    h11Data?.putLE(Self.hostHaltCookie, at: Self.h11RegionDHaltCookieOffset)
                }
                if isQueueLifecycle {
                    // Stage live DeviceControl 0x29 (DestroyQueue) targeting Queue 1's real runtime
                    // queueAux (h13ComputeChannelAuxOffset, dynamically populated by 0x108a8 on Doorbell 0).
                    let dcEntriesOffset = 3 * Self.pageSize
                    h11Data?.putLE(Self.deviceControlDestroyQueueCommand, at: dcEntriesOffset + 0x00)
                    h11Data?.putLE(h11VA(Self.h13ComputeChannelAuxOffset), at: dcEntriesOffset + 0x04)
                    h11Data?.putLE(Self.destroyQueueEventTag, at: dcEntriesOffset + 0x0C)
                }
                // Priority-0 Compute TX ring at RegionB +0x60..+0x78.
                data.putLE(h11VA(Self.h13ComputeRingReadPtrOffset), at: regionBOffset + 0x60)
                data.putLE(h11VA(Self.h13ComputeRingCachedWritePtrOffset), at: regionBOffset + 0x68)
                data.putLE(h11VA(Self.h13ComputeRingWritePtrOffset), at: regionBOffset + 0x70)
                data.putLE(h11VA(Self.h13ComputeRingEntriesOffset), at: regionBOffset + 0x78)
                if isPreempt {
                    // Priority-1 Compute TX ring at RegionB +0xc0..+0xd8 for low-priority victim loChannel.
                    // RegionB[+0x388] stays zero-initialized because Compute PreProcessingCallback (a000 0x1d3b4)
                    // maintains uint16_t[4] active-work counters per priority level there; channel[+0x38] holds
                    // the 64-bit priority-lane mask (~0 << (priority * 16)) checked by 0x1b320..0x1b334.
                    data.putLE(h17VA(Self.h19LoComputeRingReadPtrOffset), at: regionBOffset + 0xC0)
                    data.putLE(h17VA(Self.h19LoComputeRingCachedWritePtrOffset), at: regionBOffset + 0xC8)
                    data.putLE(h17VA(Self.h19LoComputeRingWritePtrOffset), at: regionBOffset + 0xD0)
                    data.putLE(h17VA(Self.h19LoComputeRingEntriesOffset), at: regionBOffset + 0xD8)
                    h17Data?.putLE(h11VA(Self.h13ComputeChannelOffset), at: Self.h19LoComputeRingEntriesOffset + 0x08)
                    h17Data?.putLE(UInt32(2), at: Self.h19LoComputeRingEntriesOffset + 0x10)
                    h17Data?.putLE(UInt16(1), at: Self.h19LoComputeRingEntriesOffset + 0x14)
                    h17Data?[Self.h19LoComputeRingEntriesOffset + 0x16] = 0
                    h17Data?[Self.h19LoComputeRingEntriesOffset + 0x17] = 1
                } else {
                    // Compute Channel 0 (TX[0], DAG slot 0, stamp 0x100, cdmStreamVA) using h16Data.
                    h11Data?.putLE(h11VA(Self.h13ComputeChannelOffset), at: Self.h13ComputeRingEntriesOffset + 0x08)
                    h11Data?.putLE(UInt32(2), at: Self.h13ComputeRingEntriesOffset + 0x10)
                    h11Data?.putLE(UInt16(1), at: Self.h13ComputeRingEntriesOffset + 0x14)
                    h11Data?[Self.h13ComputeRingEntriesOffset + 0x16] = 0
                    h11Data?[Self.h13ComputeRingEntriesOffset + 0x17] = 1
                }
                h16Data?.putLE(h16VA(Self.h16ComputeStampListHeadOffset), at: Self.h16ComputeStampListHeadOffset + 0x08)
                h16Data?.putLE(UInt32(1), at: Self.h16ComputeScratchOffset + 0x40)
                h16Data?.putLE(h16VA(Self.h16ComputeScratchOffset + 0x40), at: Self.h16ComputeStampNodeOffset + 0x00)
                h16Data?.putLE(UInt32(0), at: Self.h16ComputeStampNodeOffset + 0x0C)
                h11Data?.putLE(h11VA(Self.h13ComputeChannelStateOffset), at: Self.h13ComputeChannelOffset + 0x00)
                h11Data?.putLE(h11VA(Self.h13ComputeChannelCmdRingOffset), at: Self.h13ComputeChannelOffset + 0x08)
                h11Data?.putLE(h16VA(Self.h16ComputeStampListHeadOffset), at: Self.h13ComputeChannelOffset + 0x10)
                h11Data?.putLE(h16VA(Self.h16ComputeWorkQueueSlotsOffset), at: Self.h13ComputeChannelOffset + 0x18)
                h11Data?.putLE(UInt32(isPreempt ? 1 : 0), at: Self.h13ComputeChannelOffset + 0x30)
                if isPreempt {
                    h11Data?.putLE(UInt64(0xFFFF_FFFF_FFFF_0000), at: Self.h13ComputeChannelOffset + 0x38)
                }
                h11Data?.putLE(UInt32(1), at: Self.h13ComputeChannelOffset + 0x44)
                h11Data?.putLE(UInt32(0), at: Self.h13ComputeChannelOffset + 0x48)
                if isFault {
                    h11Data?.putLE(Self.faultGuiltyChannelID, at: Self.h13ComputeChannelOffset + 0x4C)
                }
                h11Data?.putLE(UInt32(0xFFFF_FFFF), at: Self.h13ComputeChannelOffset + 0x50)
                h11Data?.putLE(h11VA(Self.h13ComputeChannelAuxOffset), at: Self.h13ComputeChannelOffset + 0x7C)
                h11Data?[Self.h13ComputeChannelAuxOffset + 0x00] = 0xFF
                h11Data?[Self.h13ComputeChannelAuxOffset + 0x01] = 0xFF
                h11Data?.putLE(UInt32(16), at: Self.h13ComputeChannelStateOffset + 0x50)
                h11Data?.putLE(h11VA(Self.h13ComputeMicroOpOffset), at: Self.h13ComputeChannelCmdRingOffset + 0x00)
                let clOp = Self.h13ComputeMicroOpOffset
                let cl0ReleasesSlot = isFault && includeSecondChannel
                let clMicroseqLen: UInt32 = 0x16C + 0x04 + 0x84 + (cl0ReleasesSlot ? 0x04 : 0x4C)
                let cl2MicroseqLen: UInt32 = 0x16C + 0x04 + 0x84 + (isPreempt ? 0x04 : 0x4C)
                h11Data?.putLE(UInt32(3), at: clOp + 0x00)
                h11Data?.putLE(UInt32(0), at: clOp + 0x0C)
                h11Data?.putLE(h16VA(Self.h16ComputeStampNodeOffset), at: clOp + 0x10)
                h11Data?.putLE(h16VA(Self.h16ComputeMicroseqOffset), at: clOp + 0x1E8)
                h11Data?.putLE(clMicroseqLen, at: clOp + 0x1F0)
                h11Data?.putLE(h16VA(Self.h16ComputeFWStamp32Offset), at: clOp + 0x298)
                h11Data?.putLE(UInt32(Self.computeStampValue), at: clOp + 0x2A8)
                h11Data?[clOp + 0x2AC] = 0
                h11Data?.putLE(h16VA(Self.h16ComputeScratchOffset), at: clOp + 0x2B8)
                h11Data?.putLE(h16VA(Self.h16ComputeScratchOffset), at: clOp + 0x2CC)
                h11Data?.putLE(h16VA(Self.h16ComputeScratchOffset), at: clOp + 0x2D4)
                h16Data?.putLE(VPhoneGFXG14Bridge.cdmStreamVA, at: Self.h16ComputeRegs64Offset + 0x08)
                h16Data?.putLE(VPhoneGFXG14Bridge.shaderHeapVA, at: Self.h16ComputeRegs64Offset + 0x30)
                h16Data?.putLE(Self.computeControlStreamBase, at: Self.h16ComputeRegs64Offset + 0x40)
                let clStatusSlotsVA = (isFault || isPreempt || isQueueLifecycle)
                    ? h17VA(Self.h17StatusBuf2Offset)
                    : h16VA(Self.h16ComputeStatusSlotsOffset)
                let msCL = Self.h16ComputeMicroseqOffset
                h16Data?.putLE(UInt32(11), at: msCL + 0x000)
                h16Data?.putLE(h16VA(Self.h16ComputeScratchOffset), at: msCL + 0x004)
                h16Data?.putLE(h16VA(Self.h16ComputeRegs64Offset), at: msCL + 0x00C)
                h16Data?.putLE(clStatusSlotsVA, at: msCL + 0x014)
                h16Data?.putLE(h11VA(Self.h13ComputeChannelOffset), at: msCL + 0x01C)
                h16Data?.putLE(isPreempt ? h17VA(Self.h19PreemptResumeFlagOffset) : h16VA(Self.h16ComputeZeroFlagOffset),
                               at: msCL + 0x03C)
                h16Data?.putLE(h16VA(Self.h16ComputeZeroFlagOffset), at: msCL + 0x158)
                h16Data?.putLE(UInt32(0x0080_0000), at: msCL + 0x16C)
                let fc = msCL + 0x170
                h16Data?.putLE(UInt32(12), at: fc + 0x00)
                h16Data?.putLE(clStatusSlotsVA, at: fc + 0x04)
                h16Data?.putLE(h11VA(Self.h13ComputeChannelOffset), at: fc + 0x0C)
                h16Data?.putLE(isPreempt ? h17VA(Self.h19PreemptResumeFlagOffset) : h16VA(Self.h16ComputeScratchOffset),
                               at: fc + 0x18)
                h16Data?.putLE(h16VA(Self.h16ComputeFWStamp32Offset), at: fc + 0x2C)
                h16Data?.putLE(UInt32(Self.computeStampValue), at: fc + 0x34)
                if isPreempt {
                    // Signed microsequence PC rewind offset at FinishCompute[+0x5c] (a000 0x17498)
                    // rewinds x27 from FinishCompute (msCL+0x170) back to StartCompute (msCL+0x000),
                    // and [fc+0x79] supplies the scratch struct copied at 0x17550 on preemption.
                    h16Data?.putLE(UInt32(bitPattern: Int32(-0x170)), at: fc + 0x5C)
                    h16Data?.putLE(h16VA(Self.h16ComputeScratchOffset), at: fc + 0x79)
                }
                h16Data?.putLE(h16VA(Self.h16ComputeZeroFlagOffset), at: fc + 0x71)
                let rsCL = msCL + 0x1F4
                if cl0ReleasesSlot {
                    // Faulted Channel 0 ends with Opcode 2 (End / ReleaseSlot) so AGFARecoverFromFault's
                    // post-reset abort-skip retires fwStamp32 (0x100) and releases CDM slot 0 for Channel 1.
                    h16Data?.putLE(UInt32(2), at: rsCL + 0x00)
                } else {
                    h16Data?.putLE(UInt32(14), at: rsCL + 0x00)
                    h16Data?.putLE(UInt32(0), at: rsCL + 0x04)
                    h16Data?.putLE(Self.computeEventTag, at: rsCL + 0x10)
                    h16Data?.putLE(Self.computeStampValue, at: rsCL + 0x18)
                    h16Data?.putLE(UInt64(0), at: rsCL + 0x20)
                    h16Data?.putLE(h16VA(Self.h16ComputeStamp64Offset), at: rsCL + 0x28)
                    h16Data?.putLE(h16VA(Self.h16ComputeFWStamp32Offset), at: rsCL + 0x30)
                    h16Data?.putLE(UInt32(Self.computeStampValue), at: rsCL + 0x38)
                }

                if includeSecondChannel {
                    // Secondary Compute Channel 1 (TX[0] for Priority-0 preempt winner, TX[1] otherwise;
                    // DAG slot 1, stamp 0x200, cdmStream2VA) in h17Data page 0.
                    let tx2EntryOffset = Self.h13ComputeRingEntriesOffset + (isPreempt ? 0x00 : 0x18)
                    h11Data?.putLE(h17VA(Self.h17Compute2ChannelOffset), at: tx2EntryOffset + 0x08)
                    h11Data?.putLE(UInt32(2), at: tx2EntryOffset + 0x10)
                    h11Data?.putLE(UInt16(1), at: tx2EntryOffset + 0x14)
                    h11Data?[tx2EntryOffset + 0x16] = 1
                    h11Data?[tx2EntryOffset + 0x17] = 1
                    h17Data?.putLE(h17VA(Self.h17Compute2StampListHeadOffset), at: Self.h17Compute2StampListHeadOffset + 0x08)
                    h17Data?.putLE(UInt32(1), at: Self.h17Compute2ScratchOffset + 0x40)
                    h17Data?.putLE(h17VA(Self.h17Compute2ScratchOffset + 0x40), at: Self.h17Compute2StampNodeOffset + 0x00)
                    h17Data?.putLE(UInt32(0), at: Self.h17Compute2StampNodeOffset + 0x0C)
                    h17Data?.putLE(h17VA(Self.h17Compute2ChannelStateOffset), at: Self.h17Compute2ChannelOffset + 0x00)
                    h17Data?.putLE(h17VA(Self.h17Compute2ChannelCmdRingOffset), at: Self.h17Compute2ChannelOffset + 0x08)
                    h17Data?.putLE(h17VA(Self.h17Compute2StampListHeadOffset), at: Self.h17Compute2ChannelOffset + 0x10)
                    h17Data?.putLE(h17VA(Self.h17Compute2WorkQueueSlotsOffset), at: Self.h17Compute2ChannelOffset + 0x18)
                    h17Data?.putLE(UInt32(0), at: Self.h17Compute2ChannelOffset + 0x30)
                    if isPreempt {
                        h17Data?.putLE(UInt64.max, at: Self.h17Compute2ChannelOffset + 0x38)
                    }
                    h17Data?.putLE(UInt32(1), at: Self.h17Compute2ChannelOffset + 0x44)
                    h17Data?.putLE(UInt32(isPreempt ? 0 : 1), at: Self.h17Compute2ChannelOffset + 0x48)
                    h17Data?.putLE(UInt32(0xFFFF_FFFF), at: Self.h17Compute2ChannelOffset + 0x50)
                    h17Data?.putLE(h17VA(Self.h17Compute2ChannelAuxOffset), at: Self.h17Compute2ChannelOffset + 0x7C)
                    h17Data?[Self.h17Compute2ChannelAuxOffset + 0x00] = 0xFF
                    h17Data?[Self.h17Compute2ChannelAuxOffset + 0x01] = 0xFF
                    h17Data?.putLE(UInt32(16), at: Self.h17Compute2ChannelStateOffset + 0x50)
                    h17Data?.putLE(h17VA(Self.h17Compute2MicroOpOffset), at: Self.h17Compute2ChannelCmdRingOffset + 0x00)
                    let cl2Op = Self.h17Compute2MicroOpOffset
                    h17Data?.putLE(UInt32(3), at: cl2Op + 0x00)
                    h17Data?.putLE(UInt32(0), at: cl2Op + 0x0C)
                    h17Data?.putLE(h17VA(Self.h17Compute2StampNodeOffset), at: cl2Op + 0x10)
                    h17Data?.putLE(h17VA(Self.h17Compute2MicroseqOffset), at: cl2Op + 0x1E8)
                    h17Data?.putLE(cl2MicroseqLen, at: cl2Op + 0x1F0)
                    h17Data?.putLE(h17VA(Self.h17Compute2FWStamp32Offset), at: cl2Op + 0x298)
                    h17Data?.putLE(UInt32(Self.compute2StampValue), at: cl2Op + 0x2A8)
                    h17Data?[cl2Op + 0x2AC] = 1
                    h17Data?.putLE(h17VA(Self.h17Compute2ScratchOffset), at: cl2Op + 0x2B8)
                    h17Data?.putLE(h17VA(Self.h17Compute2ScratchOffset), at: cl2Op + 0x2CC)
                    h17Data?.putLE(h17VA(Self.h17Compute2ScratchOffset), at: cl2Op + 0x2D4)
                    h17Data?.putLE(VPhoneGFXG14Bridge.cdmStream2VA, at: Self.h17Compute2Regs64Offset + 0x08)
                    h17Data?.putLE(VPhoneGFXG14Bridge.shaderHeapVA, at: Self.h17Compute2Regs64Offset + 0x30)
                    h17Data?.putLE(VPhoneGFXG14Bridge.cdmStream2VA, at: Self.h17Compute2Regs64Offset + 0x40)
                    let cl2StatusSlotsVA = (isFault || isPreempt || isQueueLifecycle)
                        ? h17VA(Self.h17StatusBuf2Offset)
                        : h17VA(Self.h17Compute2StatusSlotsOffset)
                    let msCL2 = Self.h17Compute2MicroseqOffset
                    h17Data?.putLE(UInt32(11), at: msCL2 + 0x000)
                    h17Data?.putLE(h17VA(Self.h17Compute2ScratchOffset), at: msCL2 + 0x004)
                    h17Data?.putLE(h17VA(Self.h17Compute2Regs64Offset), at: msCL2 + 0x00C)
                    h17Data?.putLE(cl2StatusSlotsVA, at: msCL2 + 0x014)
                    h17Data?.putLE(h17VA(Self.h17Compute2ChannelOffset), at: msCL2 + 0x01C)
                    h17Data?.putLE(h17VA(Self.h17Compute2ZeroFlagOffset), at: msCL2 + 0x03C)
                    h17Data?.putLE(h17VA(Self.h17Compute2ZeroFlagOffset), at: msCL2 + 0x158)
                    if isFault || isQueueLifecycle {
                        // Healthy post-recovery/rebuilt queue/context index 1 (distinct from Queue 0 at 0x9cb70).
                        h17Data?[msCL2 + 0x168] = 1
                    }
                    h17Data?.putLE(UInt32(0x0080_0000), at: msCL2 + 0x16C)
                    let fc2 = msCL2 + 0x170
                    h17Data?.putLE(UInt32(12), at: fc2 + 0x00)
                    h17Data?.putLE(cl2StatusSlotsVA, at: fc2 + 0x04)
                    h17Data?.putLE(h17VA(Self.h17Compute2ChannelOffset), at: fc2 + 0x0C)
                    h17Data?.putLE(h17VA(Self.h17Compute2ScratchOffset), at: fc2 + 0x18)
                    h17Data?.putLE(h17VA(Self.h17Compute2FWStamp32Offset), at: fc2 + 0x2C)
                    h17Data?.putLE(UInt32(Self.compute2StampValue), at: fc2 + 0x34)
                    h17Data?.putLE(h17VA(Self.h17Compute2ZeroFlagOffset), at: fc2 + 0x71)
                    let rsCL2 = msCL2 + 0x1F4
                    if isPreempt {
                        // Priority-0 hiChannel finishes FIRST and ends with Opcode 2 (End / ReleaseSlot)
                        // so CDM slot 0 is immediately released for preempted Priority-1 loChannel to resume.
                        h17Data?.putLE(UInt32(2), at: rsCL2 + 0x00)
                    } else {
                        h17Data?.putLE(UInt32(14), at: rsCL2 + 0x00)
                        h17Data?.putLE(UInt32(0), at: rsCL2 + 0x04)
                        h17Data?.putLE(Self.compute2EventTag, at: rsCL2 + 0x10)
                        h17Data?.putLE(Self.compute2StampValue, at: rsCL2 + 0x18)
                        h17Data?.putLE(UInt64(0), at: rsCL2 + 0x20)
                        h17Data?.putLE(h17VA(Self.h17Compute2Stamp64Offset), at: rsCL2 + 0x28)
                        h17Data?.putLE(h17VA(Self.h17Compute2FWStamp32Offset), at: rsCL2 + 0x30)
                        h17Data?.putLE(UInt32(Self.compute2StampValue), at: rsCL2 + 0x38)
                    }
                }
            case .submitG14TAPreempt:
                // Cross-priority TA (pipe 0) preemption:
                // - Restrict TA to 1 HW slot (HardwareDataA[+0x2668] = 1) so Priority-0 hiTA
                //   preempts in-flight Priority-1 loTA via a000/b000 0x1b298 -> 0x12264(pipe=0).
                // - RegionB[+0x254] points to h17StatusBuf0; 0x1b410 passes RegionB[+0x254] + 4
                //   to 0x12264, so both StartTA[+0x24] and FinishTA[+0x14] use h17StatusBuf0 + 4.
                let hwdataOffset = 2 * Self.pageSize
                data.putLE(UInt32(0x1), at: hwdataOffset + 0x2668)
                data.putLE(UInt32(0x5), at: hwdataOffset + 0x266C)
                data.putLE(UInt32(0x7), at: hwdataOffset + 0x2670)
                h11Data?.putLE(UInt32(1), at: Self.h11RegionDDAGInitFlagOffset)
                data.putLE(h17VA(Self.h17StatsRingHeaderOffset), at: regionBOffset + 0x1F0)
                data.putLE(h17VA(Self.h17StatsRingEntriesOffset), at: regionBOffset + 0x1F8)
                data.putLE(h17VA(Self.h17StatusBuf0Offset), at: regionBOffset + 0x254)
                data.putLE(h17VA(Self.h17StatusBuf1Offset), at: regionBOffset + 0x25C)
                data.putLE(h17VA(Self.h17StatusBuf2Offset), at: regionBOffset + 0x264)
                data.putLE(h17VA(Self.h17FaultStatusBlockOffset), at: regionBOffset + 0x26C)
                let taStatusSlotsVA = h17VA(Self.h17StatusBuf0Offset) + 4
                let dimWord = UInt32(((VPhoneGFXG14Bridge.renderHeight - 1) << 16) |
                                     (VPhoneGFXG14Bridge.renderWidth - 1))

                // Priority-1 TA TX ring at RegionB +0x80..+0x98 -> loTA (h11Data, prio 1, vdmStreamVA, stamp 0x200).
                data.putLE(h17VA(Self.h19LoComputeRingReadPtrOffset), at: regionBOffset + 0x80)
                data.putLE(h17VA(Self.h19LoComputeRingCachedWritePtrOffset), at: regionBOffset + 0x88)
                data.putLE(h17VA(Self.h19LoComputeRingWritePtrOffset), at: regionBOffset + 0x90)
                data.putLE(h17VA(Self.h19LoComputeRingEntriesOffset), at: regionBOffset + 0x98)
                h17Data?.putLE(h11VA(Self.h11TAChannelOffset), at: Self.h19LoComputeRingEntriesOffset + 0x08)
                h17Data?.putLE(UInt32(0), at: Self.h19LoComputeRingEntriesOffset + 0x10)
                h17Data?.putLE(UInt16(1), at: Self.h19LoComputeRingEntriesOffset + 0x14)
                h17Data?[Self.h19LoComputeRingEntriesOffset + 0x16] = 0
                h17Data?[Self.h19LoComputeRingEntriesOffset + 0x17] = 1
                h11Data?.putLE(h11VA(Self.h13StampListHeadOffset), at: Self.h13StampListHeadOffset + 0x08)
                h11Data?.putLE(UInt32(1), at: Self.h13ScratchOffset + 0x40)
                h11Data?.putLE(h11VA(Self.h13ScratchOffset + 0x40), at: Self.h13StampNodeOffset + 0x00)
                h11Data?.putLE(UInt32(0), at: Self.h13StampNodeOffset + 0x0C)
                h11Data?.putLE(UInt32(1), at: Self.h13SceneOffset + 0x00)
                h11Data?.putLE(Self.render3DTVBBase, at: Self.h13SceneOffset + 0x18)
                h11Data?.putLE(h11VA(Self.h11TAChannelStateOffset), at: Self.h11TAChannelOffset + 0x00)
                h11Data?.putLE(h11VA(Self.h11TAChannelCmdRingOffset), at: Self.h11TAChannelOffset + 0x08)
                h11Data?.putLE(h11VA(Self.h13StampListHeadOffset), at: Self.h11TAChannelOffset + 0x10)
                h11Data?.putLE(h11VA(7 * Self.pageSize), at: Self.h11TAChannelOffset + 0x18)
                h11Data?.putLE(UInt32(1), at: Self.h11TAChannelOffset + 0x30)
                h11Data?.putLE(UInt64(0xFFFF_FFFF_FFFF_0000), at: Self.h11TAChannelOffset + 0x38)
                h11Data?.putLE(UInt32(1), at: Self.h11TAChannelOffset + 0x44)
                h11Data?.putLE(UInt32(0), at: Self.h11TAChannelOffset + 0x48)
                h11Data?.putLE(UInt32(0xFFFF_FFFF), at: Self.h11TAChannelOffset + 0x50)
                h11Data?.putLE(h11VA(Self.h11TAChannelAuxOffset), at: Self.h11TAChannelOffset + 0x7C)
                h11Data?[Self.h11TAChannelAuxOffset + 0x00] = 0xFF
                h11Data?[Self.h11TAChannelAuxOffset + 0x01] = 0xFF
                h11Data?.putLE(UInt32(16), at: Self.h11TAChannelStateOffset + 0x50)
                h11Data?.putLE(h11VA(Self.h11TAMicroOpOffset), at: Self.h11TAChannelCmdRingOffset + 0x00)
                let loTAOp = Self.h11TAMicroOpOffset
                let loTAMicroseqLen: UInt32 = 0x19C + 0x04 + 0x9C + 0x4C
                h11Data?.putLE(UInt32(0), at: loTAOp + 0x00)
                h11Data?.putLE(UInt32(0), at: loTAOp + 0x0C)
                h11Data?.putLE(h11VA(Self.h13StampNodeOffset), at: loTAOp + 0x10)
                h11Data?.putLE(h11VA(Self.h13AuxStructOffset), at: loTAOp + 0x20)
                h11Data?.putLE(h11VA(Self.h13SceneOffset), at: loTAOp + 0x28)
                h11Data?.putLE(h11VA(Self.h13MicroseqOffset), at: loTAOp + 0x46C)
                h11Data?.putLE(loTAMicroseqLen, at: loTAOp + 0x474)
                h11Data?.putLE(h11VA(Self.h13WorkFWStamp32Offset), at: loTAOp + 0x584)
                h11Data?.putLE(UInt32(Self.taWorkStampValue), at: loTAOp + 0x594)
                h11Data?[loTAOp + 0x598] = 0
                h11Data?.putLE(h11VA(Self.h13ScratchOffset), at: loTAOp + 0x5A4)
                h11Data?.putLE(h11VA(Self.h13ScratchOffset), at: loTAOp + 0x5D4)
                h11Data?.putLE(h11VA(Self.h13ScratchOffset), at: loTAOp + 0x5DC)
                h11Data?.putLE(dimWord, at: Self.h13Regs32Offset + 0x0C)
                h11Data?.putLE(VPhoneGFXG14Bridge.renderTilesWord, at: Self.h13Regs32Offset + 0x10)
                h11Data?.putLE(Self.h21TAPreemptSave0Token, at: Self.h13Regs64Offset + 0x60)
                h11Data?.putLE(Self.h21TAPreemptSave1Token, at: Self.h13Regs64Offset + 0x68)
                h11Data?.putLE(VPhoneGFXG14Bridge.vdmStreamVA, at: Self.h13Regs64Offset + 0x70)
                h11Data?.putLE(VPhoneGFXG14Bridge.shaderHeapVA, at: Self.h13Regs64Offset + 0xA8)
                h11Data?.putLE(VPhoneGFXG14Bridge.vdmStreamVA, at: Self.h13Regs64Offset + 0xB8)
                // Pre-seed taResumeState[+0x24] = vdmStreamVA so StartTA resume (0x17d14) restores +0x16880 cleanly.
                h17Data?.putLE(VPhoneGFXG14Bridge.vdmStreamVA, at: Self.h19PreemptResumeFlagOffset + 0x24)
                let msTA = Self.h13MicroseqOffset
                h11Data?.putLE(UInt32(5), at: msTA + 0x000)
                h11Data?.putLE(h11VA(Self.h13Regs32Offset), at: msTA + 0x004)
                h11Data?.putLE(h11VA(Self.h13Regs64Offset), at: msTA + 0x00C)
                h11Data?.putLE(h11VA(Self.h13ZeroFlagOffset), at: msTA + 0x014)
                h11Data?.putLE(h11VA(Self.h13SceneOffset), at: msTA + 0x01C)
                h11Data?.putLE(taStatusSlotsVA, at: msTA + 0x024)
                h11Data?.putLE(h11VA(Self.h11TAChannelOffset), at: msTA + 0x02C)
                h11Data?.putLE(h11VA(Self.h13ZeroFlagOffset), at: msTA + 0x034)
                h11Data?.putLE(h17VA(Self.h19PreemptResumeFlagOffset), at: msTA + 0x05C)
                h11Data?.putLE(h11VA(Self.h13ScratchOffset), at: msTA + 0x064)
                h11Data?.putLE(UInt32(0x0000_0100), at: msTA + 0x19C)
                let ft = msTA + 0x1A0
                h11Data?.putLE(UInt32(6), at: ft + 0x00)
                h11Data?.putLE(h11VA(Self.h13SceneOffset), at: ft + 0x04)
                h11Data?.putLE(h11VA(Self.h13AuxStructOffset), at: ft + 0x0C)
                h11Data?.putLE(taStatusSlotsVA, at: ft + 0x14)
                h11Data?.putLE(h11VA(Self.h11TAChannelOffset), at: ft + 0x1C)
                h11Data?.putLE(h11VA(Self.h13ZeroFlagOffset), at: ft + 0x24)
                h11Data?.putLE(h17VA(Self.h19PreemptResumeFlagOffset), at: ft + 0x34)
                h11Data?.putLE(h11VA(Self.h13WorkFWStamp32Offset), at: ft + 0x48)
                h11Data?.putLE(UInt32(Self.taWorkStampValue), at: ft + 0x50)
                // Signed microsequence PC rewind offset at FinishTA[+0x78] (a000 0x17190)
                // rewinds x27 from FinishTA (msTA+0x1a0) back to StartTA (msTA+0x000),
                // and [ft+0x8d] supplies the scratch struct copied at 0x17418 on preemption.
                h11Data?.putLE(UInt32(bitPattern: Int32(-0x1A0)), at: ft + 0x78)
                h11Data?.putLE(h11VA(Self.h13ScratchOffset), at: ft + 0x8D)
                let rsTA = msTA + 0x23C
                h11Data?.putLE(UInt32(14), at: rsTA + 0x00)
                h11Data?.putLE(UInt32(0), at: rsTA + 0x04)
                h11Data?.putLE(Self.taWorkEventTag, at: rsTA + 0x10)
                h11Data?.putLE(Self.taWorkStampValue, at: rsTA + 0x18)
                h11Data?.putLE(UInt64(0), at: rsTA + 0x20)
                h11Data?.putLE(h11VA(Self.h13WorkStamp64Offset), at: rsTA + 0x28)
                h11Data?.putLE(h11VA(Self.h13WorkFWStamp32Offset), at: rsTA + 0x30)
                h11Data?.putLE(UInt32(Self.taWorkStampValue), at: rsTA + 0x38)

                // Priority-0 TA TX ring at RegionB +0x20..+0x38 -> hiTA (h14Data, prio 0, vdmStream2VA, stamp 0x300, Opcode 2).
                data.putLE(h11VA(Self.h11TARingReadPtrOffset), at: regionBOffset + 0x20)
                data.putLE(h11VA(Self.h11TARingCachedWritePtrOffset), at: regionBOffset + 0x28)
                data.putLE(h11VA(Self.h11TARingWritePtrOffset), at: regionBOffset + 0x30)
                data.putLE(h11VA(Self.h11TARingEntriesOffset), at: regionBOffset + 0x38)
                h11Data?.putLE(h14VA(Self.h14Render3DChannelOffset), at: Self.h11TARingEntriesOffset + 0x08)
                h11Data?.putLE(UInt32(0), at: Self.h11TARingEntriesOffset + 0x10)
                h11Data?.putLE(UInt16(1), at: Self.h11TARingEntriesOffset + 0x14)
                h11Data?[Self.h11TARingEntriesOffset + 0x16] = 1
                h11Data?[Self.h11TARingEntriesOffset + 0x17] = 1
                h14Data?.putLE(h14VA(Self.h14Render3DStampListHeadOffset), at: Self.h14Render3DStampListHeadOffset + 0x08)
                h14Data?.putLE(UInt32(1), at: Self.h14Render3DScratchOffset + 0x40)
                h14Data?.putLE(h14VA(Self.h14Render3DScratchOffset + 0x40), at: Self.h14Render3DStampNodeOffset + 0x00)
                h14Data?.putLE(UInt32(0), at: Self.h14Render3DStampNodeOffset + 0x0C)
                h14Data?.putLE(UInt32(1), at: Self.h14Render3DSceneOffset + 0x00)
                h14Data?.putLE(Self.render3DTVBBase, at: Self.h14Render3DSceneOffset + 0x18)
                h14Data?.putLE(h14VA(Self.h14Render3DChannelStateOffset), at: Self.h14Render3DChannelOffset + 0x00)
                h14Data?.putLE(h14VA(Self.h14Render3DChannelCmdRingOffset), at: Self.h14Render3DChannelOffset + 0x08)
                h14Data?.putLE(h14VA(Self.h14Render3DStampListHeadOffset), at: Self.h14Render3DChannelOffset + 0x10)
                h14Data?.putLE(h14VA(Self.h14Render3DWorkQueueSlotsOffset), at: Self.h14Render3DChannelOffset + 0x18)
                h14Data?.putLE(UInt32(0), at: Self.h14Render3DChannelOffset + 0x30)
                h14Data?.putLE(UInt64.max, at: Self.h14Render3DChannelOffset + 0x38)
                h14Data?.putLE(UInt32(1), at: Self.h14Render3DChannelOffset + 0x44)
                h14Data?.putLE(UInt32(0), at: Self.h14Render3DChannelOffset + 0x48)
                h14Data?.putLE(UInt32(0xFFFF_FFFF), at: Self.h14Render3DChannelOffset + 0x50)
                h14Data?.putLE(h14VA(Self.h14Render3DChannelAuxOffset), at: Self.h14Render3DChannelOffset + 0x7C)
                h14Data?[Self.h14Render3DChannelAuxOffset + 0x00] = 0xFF
                h14Data?[Self.h14Render3DChannelAuxOffset + 0x01] = 0xFF
                h14Data?.putLE(UInt32(16), at: Self.h14Render3DChannelStateOffset + 0x50)
                h14Data?.putLE(h14VA(Self.h14Render3DMicroOpOffset), at: Self.h14Render3DChannelCmdRingOffset + 0x00)
                let hiTAOp = Self.h14Render3DMicroOpOffset
                let hiTAMicroseqLen: UInt32 = 0x19C + 0x04 + 0x9C + 0x04
                h14Data?.putLE(UInt32(0), at: hiTAOp + 0x00)
                h14Data?.putLE(UInt32(0), at: hiTAOp + 0x0C)
                h14Data?.putLE(h14VA(Self.h14Render3DStampNodeOffset), at: hiTAOp + 0x10)
                h14Data?.putLE(h14VA(Self.h14Render3DAuxStructOffset), at: hiTAOp + 0x20)
                h14Data?.putLE(h14VA(Self.h14Render3DSceneOffset), at: hiTAOp + 0x28)
                h14Data?.putLE(h14VA(Self.h14Render3DMicroseqOffset), at: hiTAOp + 0x46C)
                h14Data?.putLE(hiTAMicroseqLen, at: hiTAOp + 0x474)
                h14Data?.putLE(h14VA(Self.h14Render3DFWStamp32Offset), at: hiTAOp + 0x584)
                h14Data?.putLE(UInt32(Self.taFrame2StampValue), at: hiTAOp + 0x594)
                h14Data?[hiTAOp + 0x598] = 1
                h14Data?.putLE(h14VA(Self.h14Render3DScratchOffset), at: hiTAOp + 0x5A4)
                h14Data?.putLE(h14VA(Self.h14Render3DScratchOffset), at: hiTAOp + 0x5D4)
                h14Data?.putLE(h14VA(Self.h14Render3DScratchOffset), at: hiTAOp + 0x5DC)
                h14Data?.putLE(dimWord, at: Self.h14Render3DRegs32Offset + 0x0C)
                h14Data?.putLE(VPhoneGFXG14Bridge.renderTilesWord, at: Self.h14Render3DRegs32Offset + 0x10)
                h14Data?.putLE(VPhoneGFXG14Bridge.vdmStream2VA, at: Self.h14Render3DRegs64Offset + 0x70)
                h14Data?.putLE(VPhoneGFXG14Bridge.shaderHeapVA, at: Self.h14Render3DRegs64Offset + 0xA8)
                h14Data?.putLE(VPhoneGFXG14Bridge.vdmStream2VA, at: Self.h14Render3DRegs64Offset + 0xB8)
                let msTA2 = Self.h14Render3DMicroseqOffset
                h14Data?.putLE(UInt32(5), at: msTA2 + 0x000)
                h14Data?.putLE(h14VA(Self.h14Render3DRegs32Offset), at: msTA2 + 0x004)
                h14Data?.putLE(h14VA(Self.h14Render3DRegs64Offset), at: msTA2 + 0x00C)
                h14Data?.putLE(h14VA(Self.h14Render3DZeroFlagOffset), at: msTA2 + 0x014)
                h14Data?.putLE(h14VA(Self.h14Render3DSceneOffset), at: msTA2 + 0x01C)
                h14Data?.putLE(taStatusSlotsVA, at: msTA2 + 0x024)
                h14Data?.putLE(h14VA(Self.h14Render3DChannelOffset), at: msTA2 + 0x02C)
                h14Data?.putLE(h14VA(Self.h14Render3DZeroFlagOffset), at: msTA2 + 0x034)
                h14Data?.putLE(h14VA(Self.h14Render3DZeroFlagOffset), at: msTA2 + 0x05C)
                h14Data?.putLE(h14VA(Self.h14Render3DScratchOffset), at: msTA2 + 0x064)
                h14Data?.putLE(UInt32(0x0000_0100), at: msTA2 + 0x19C)
                let ft2 = msTA2 + 0x1A0
                h14Data?.putLE(UInt32(6), at: ft2 + 0x00)
                h14Data?.putLE(h14VA(Self.h14Render3DSceneOffset), at: ft2 + 0x04)
                h14Data?.putLE(h14VA(Self.h14Render3DAuxStructOffset), at: ft2 + 0x0C)
                h14Data?.putLE(taStatusSlotsVA, at: ft2 + 0x14)
                h14Data?.putLE(h14VA(Self.h14Render3DChannelOffset), at: ft2 + 0x1C)
                h14Data?.putLE(h14VA(Self.h14Render3DZeroFlagOffset), at: ft2 + 0x24)
                h14Data?.putLE(h14VA(Self.h14Render3DScratchOffset), at: ft2 + 0x34)
                h14Data?.putLE(h14VA(Self.h14Render3DFWStamp32Offset), at: ft2 + 0x48)
                h14Data?.putLE(UInt32(Self.taFrame2StampValue), at: ft2 + 0x50)
                h14Data?.putLE(UInt32(2), at: msTA2 + 0x23C)
            case .submitG143DPreempt:
                // Cross-priority 3D (pipe 1) preemption:
                // - Doorbell 0 stages TA0 (vdmStreamVA, stamp 0x100) + TA1 (vdmStream2VA, stamp 0x200)
                //   on Priority-0 TA TX ring, plus Barrier(TA 0x200 -> 3D 0x300) + lo3D (outputBufferVA,
                //   prio 1) on Priority-1 3D TX ring (RegionB[+0xa0..+0xb8]).
                // - Once lo3D kicks ISP slot 0 (sole 3D HW slot via HardwareDataA[+0x266c] = 1),
                //   Doorbell 1 submits Priority-0 hi3D (outputBuffer2VA, stamp 0x400, Opcode 2) on
                //   RegionB[+0x40..+0x58], forcing a000/b000 0x1b298 -> 0x12264(pipe=1) -> +0x16020.
                // - 0x1b3fc passes RegionB[+0x25c] + 8 to 0x12264, so Start3D[+0x1c] and Finish3D[+0x30]
                //   use h17StatusBuf1 + 8.
                let hwdataOffset = 2 * Self.pageSize
                data.putLE(UInt32(0x1), at: hwdataOffset + 0x2668)
                data.putLE(UInt32(0x1), at: hwdataOffset + 0x266C)
                data.putLE(UInt32(0x7), at: hwdataOffset + 0x2670)
                h11Data?.putLE(UInt32(1), at: Self.h11RegionDDAGInitFlagOffset)
                data.putLE(h17VA(Self.h17StatsRingHeaderOffset), at: regionBOffset + 0x1F0)
                data.putLE(h17VA(Self.h17StatsRingEntriesOffset), at: regionBOffset + 0x1F8)
                data.putLE(h17VA(Self.h17StatusBuf0Offset), at: regionBOffset + 0x254)
                data.putLE(h17VA(Self.h17StatusBuf1Offset), at: regionBOffset + 0x25C)
                data.putLE(h17VA(Self.h17StatusBuf2Offset), at: regionBOffset + 0x264)
                data.putLE(h17VA(Self.h17FaultStatusBlockOffset), at: regionBOffset + 0x26C)
                data.putLE(h14VA(Self.h15AttachBanksOffset), at: regionBOffset + 0x2C8)
                data.putLE(h14VA(Self.h15AttachSlotsOffset), at: regionBOffset + 0x2D0)
                data.putLE(h14VA(Self.h15AttachMasksOffset), at: regionBOffset + 0x2D8)
                let taStatusSlotsVA = h17VA(Self.h17StatusBuf0Offset) + 4
                let r3dStatusSlotsVA = h17VA(Self.h17StatusBuf1Offset) + 8
                let dimWord = UInt32(((VPhoneGFXG14Bridge.renderHeight - 1) << 16) |
                                     (VPhoneGFXG14Bridge.renderWidth - 1))
                let dim64 = UInt64(VPhoneGFXG14Bridge.renderWidth) | (UInt64(VPhoneGFXG14Bridge.renderHeight) << 32)

                // 1) Priority-0 TA TX ring (RegionB +0x20..+0x38, DAG slot 0): TA0 (0x100) then TA1 (0x200).
                data.putLE(h11VA(Self.h11TARingReadPtrOffset), at: regionBOffset + 0x20)
                data.putLE(h11VA(Self.h11TARingCachedWritePtrOffset), at: regionBOffset + 0x28)
                data.putLE(h11VA(Self.h11TARingWritePtrOffset), at: regionBOffset + 0x30)
                data.putLE(h11VA(Self.h11TARingEntriesOffset), at: regionBOffset + 0x38)
                h11Data?.putLE(h11VA(Self.h11TAChannelOffset), at: Self.h11TARingEntriesOffset + 0x08)
                h11Data?.putLE(UInt32(0), at: Self.h11TARingEntriesOffset + 0x10)
                h11Data?.putLE(UInt16(2), at: Self.h11TARingEntriesOffset + 0x14)
                h11Data?[Self.h11TARingEntriesOffset + 0x16] = 0
                h11Data?[Self.h11TARingEntriesOffset + 0x17] = 1
                h11Data?.putLE(h11VA(Self.h13StampListHeadOffset), at: Self.h13StampListHeadOffset + 0x08)
                h11Data?.putLE(UInt32(1), at: Self.h13ScratchOffset + 0x40)
                h11Data?.putLE(h11VA(Self.h13ScratchOffset + 0x40), at: Self.h13StampNodeOffset + 0x00)
                h11Data?.putLE(UInt32(0), at: Self.h13StampNodeOffset + 0x0C)
                h11Data?.putLE(h11VA(Self.h11TAChannelStateOffset), at: Self.h11TAChannelOffset + 0x00)
                h11Data?.putLE(h11VA(Self.h11TAChannelCmdRingOffset), at: Self.h11TAChannelOffset + 0x08)
                h11Data?.putLE(h11VA(Self.h13StampListHeadOffset), at: Self.h11TAChannelOffset + 0x10)
                h11Data?.putLE(h11VA(7 * Self.pageSize), at: Self.h11TAChannelOffset + 0x18)
                h11Data?.putLE(UInt32(0), at: Self.h11TAChannelOffset + 0x30)
                h11Data?.putLE(UInt64.max, at: Self.h11TAChannelOffset + 0x38)
                h11Data?.putLE(UInt32(1), at: Self.h11TAChannelOffset + 0x44)
                h11Data?.putLE(UInt32(0xFFFF_FFFF), at: Self.h11TAChannelOffset + 0x48)
                h11Data?.putLE(UInt32(0xFFFF_FFFF), at: Self.h11TAChannelOffset + 0x50)
                h11Data?.putLE(h11VA(Self.h11TAChannelAuxOffset), at: Self.h11TAChannelOffset + 0x7C)
                h11Data?[Self.h11TAChannelAuxOffset + 0x00] = 0xFF
                h11Data?[Self.h11TAChannelAuxOffset + 0x01] = 0xFF
                h11Data?.putLE(UInt32(16), at: Self.h11TAChannelStateOffset + 0x50)
                h11Data?.putLE(h11VA(Self.h11TAMicroOpOffset), at: Self.h11TAChannelCmdRingOffset + 0x00)
                h11Data?.putLE(h17VA(Self.h17F2TAMicroOpOffset), at: Self.h11TAChannelCmdRingOffset + 0x08)
                // TA0 (vdmStreamVA, stamp 0x100, Opcode 2):
                let ta0MicroseqLen: UInt32 = 0x19C + 0x04 + 0x9C + 0x04
                let ta0Op = Self.h11TAMicroOpOffset
                h11Data?.putLE(UInt32(0), at: ta0Op + 0x00)
                h11Data?.putLE(UInt32(0), at: ta0Op + 0x0C)
                h11Data?.putLE(h11VA(Self.h13StampNodeOffset), at: ta0Op + 0x10)
                h11Data?.putLE(h11VA(Self.h13AuxStructOffset), at: ta0Op + 0x20)
                h11Data?.putLE(h11VA(Self.h13SceneOffset), at: ta0Op + 0x28)
                h11Data?.putLE(h11VA(Self.h13MicroseqOffset), at: ta0Op + 0x46C)
                h11Data?.putLE(ta0MicroseqLen, at: ta0Op + 0x474)
                h11Data?.putLE(h11VA(Self.h13WorkFWStamp32Offset), at: ta0Op + 0x584)
                h11Data?.putLE(UInt32(Self.computeStampValue), at: ta0Op + 0x594)
                h11Data?[ta0Op + 0x598] = 0
                h11Data?.putLE(h11VA(Self.h13ScratchOffset), at: ta0Op + 0x5A4)
                h11Data?.putLE(h11VA(Self.h13ScratchOffset), at: ta0Op + 0x5D4)
                h11Data?.putLE(h11VA(Self.h13ScratchOffset), at: ta0Op + 0x5DC)
                h11Data?.putLE(dimWord, at: Self.h13Regs32Offset + 0x0C)
                h11Data?.putLE(VPhoneGFXG14Bridge.renderTilesWord, at: Self.h13Regs32Offset + 0x10)
                h11Data?.putLE(VPhoneGFXG14Bridge.vdmStreamVA, at: Self.h13Regs64Offset + 0x70)
                h11Data?.putLE(VPhoneGFXG14Bridge.shaderHeapVA, at: Self.h13Regs64Offset + 0xA8)
                h11Data?.putLE(VPhoneGFXG14Bridge.vdmStreamVA, at: Self.h13Regs64Offset + 0xB8)
                let msTA0 = Self.h13MicroseqOffset
                h11Data?.putLE(UInt32(5), at: msTA0 + 0x000)
                h11Data?.putLE(h11VA(Self.h13Regs32Offset), at: msTA0 + 0x004)
                h11Data?.putLE(h11VA(Self.h13Regs64Offset), at: msTA0 + 0x00C)
                h11Data?.putLE(h11VA(Self.h13ZeroFlagOffset), at: msTA0 + 0x014)
                h11Data?.putLE(h11VA(Self.h13SceneOffset), at: msTA0 + 0x01C)
                h11Data?.putLE(taStatusSlotsVA, at: msTA0 + 0x024)
                h11Data?.putLE(h11VA(Self.h11TAChannelOffset), at: msTA0 + 0x02C)
                h11Data?.putLE(h11VA(Self.h13ZeroFlagOffset), at: msTA0 + 0x034)
                h11Data?.putLE(h11VA(Self.h13ZeroFlagOffset), at: msTA0 + 0x05C)
                h11Data?.putLE(h11VA(Self.h13ScratchOffset), at: msTA0 + 0x064)
                h11Data?.putLE(UInt32(0x0000_0100), at: msTA0 + 0x19C)
                let ft0 = msTA0 + 0x1A0
                h11Data?.putLE(UInt32(6), at: ft0 + 0x00)
                h11Data?.putLE(h11VA(Self.h13SceneOffset), at: ft0 + 0x04)
                h11Data?.putLE(h11VA(Self.h13AuxStructOffset), at: ft0 + 0x0C)
                h11Data?.putLE(taStatusSlotsVA, at: ft0 + 0x14)
                h11Data?.putLE(h11VA(Self.h11TAChannelOffset), at: ft0 + 0x1C)
                h11Data?.putLE(h11VA(Self.h13ZeroFlagOffset), at: ft0 + 0x24)
                h11Data?.putLE(h11VA(Self.h13ScratchOffset), at: ft0 + 0x34)
                h11Data?.putLE(h11VA(Self.h13WorkFWStamp32Offset), at: ft0 + 0x48)
                h11Data?.putLE(UInt32(Self.computeStampValue), at: ft0 + 0x50)
                h11Data?.putLE(UInt32(2), at: msTA0 + 0x23C)
                // TA1 (vdmStream2VA, stamp 0x200, Opcode 2 -> wakes lo3D barrier):
                h17Data?.putLE(h11VA(Self.h13ScratchOffset + 0x40), at: Self.h17F2TAStampNodeOffset + 0x00)
                h17Data?.putLE(UInt32(0), at: Self.h17F2TAStampNodeOffset + 0x0C)
                let ta1Op = Self.h17F2TAMicroOpOffset
                h17Data?.putLE(UInt32(0), at: ta1Op + 0x00)
                h17Data?.putLE(UInt32(0), at: ta1Op + 0x0C)
                h17Data?.putLE(h17VA(Self.h17F2TAStampNodeOffset), at: ta1Op + 0x10)
                h17Data?.putLE(h11VA(Self.h13AuxStructOffset), at: ta1Op + 0x20)
                h17Data?.putLE(h11VA(Self.h13SceneOffset), at: ta1Op + 0x28)
                h17Data?.putLE(h17VA(Self.h17F2TAMicroseqOffset), at: ta1Op + 0x46C)
                h17Data?.putLE(ta0MicroseqLen, at: ta1Op + 0x474)
                h17Data?.putLE(h11VA(Self.h13WorkFWStamp32Offset), at: ta1Op + 0x584)
                h17Data?.putLE(UInt32(Self.taWorkStampValue), at: ta1Op + 0x594)
                h17Data?[ta1Op + 0x598] = 0
                h17Data?.putLE(h11VA(Self.h13ScratchOffset), at: ta1Op + 0x5A4)
                h17Data?.putLE(h11VA(Self.h13ScratchOffset), at: ta1Op + 0x5D4)
                h17Data?.putLE(h11VA(Self.h13ScratchOffset), at: ta1Op + 0x5DC)
                h17Data?.putLE(VPhoneGFXG14Bridge.vdmStream2VA, at: Self.h21TA2Regs64Offset + 0x70)
                h17Data?.putLE(VPhoneGFXG14Bridge.shaderHeapVA, at: Self.h21TA2Regs64Offset + 0xA8)
                h17Data?.putLE(VPhoneGFXG14Bridge.vdmStream2VA, at: Self.h21TA2Regs64Offset + 0xB8)
                let msTA1 = Self.h17F2TAMicroseqOffset
                h17Data?.putLE(UInt32(5), at: msTA1 + 0x000)
                h17Data?.putLE(h11VA(Self.h13Regs32Offset), at: msTA1 + 0x004)
                h17Data?.putLE(h17VA(Self.h21TA2Regs64Offset), at: msTA1 + 0x00C)
                h17Data?.putLE(h11VA(Self.h13ZeroFlagOffset), at: msTA1 + 0x014)
                h17Data?.putLE(h11VA(Self.h13SceneOffset), at: msTA1 + 0x01C)
                h17Data?.putLE(taStatusSlotsVA, at: msTA1 + 0x024)
                h17Data?.putLE(h11VA(Self.h11TAChannelOffset), at: msTA1 + 0x02C)
                h17Data?.putLE(h11VA(Self.h13ZeroFlagOffset), at: msTA1 + 0x034)
                h17Data?.putLE(h11VA(Self.h13ZeroFlagOffset), at: msTA1 + 0x05C)
                h17Data?.putLE(h11VA(Self.h13ScratchOffset), at: msTA1 + 0x064)
                h17Data?.putLE(UInt32(0x0000_0100), at: msTA1 + 0x19C)
                let ft1 = msTA1 + 0x1A0
                h17Data?.putLE(UInt32(6), at: ft1 + 0x00)
                h17Data?.putLE(h11VA(Self.h13SceneOffset), at: ft1 + 0x04)
                h17Data?.putLE(h11VA(Self.h13AuxStructOffset), at: ft1 + 0x0C)
                h17Data?.putLE(taStatusSlotsVA, at: ft1 + 0x14)
                h17Data?.putLE(h11VA(Self.h11TAChannelOffset), at: ft1 + 0x1C)
                h17Data?.putLE(h11VA(Self.h13ZeroFlagOffset), at: ft1 + 0x24)
                h17Data?.putLE(h11VA(Self.h13ScratchOffset), at: ft1 + 0x34)
                h17Data?.putLE(h11VA(Self.h13WorkFWStamp32Offset), at: ft1 + 0x48)
                h17Data?.putLE(UInt32(Self.taWorkStampValue), at: ft1 + 0x50)
                h17Data?.putLE(UInt32(2), at: msTA1 + 0x23C)

                // 2) Priority-1 3D TX ring (RegionB +0xa0..+0xb8, DAG slot 1) -> lo3D (outputBufferVA, vdmStreamVA, stamp 0x300, Opcode 14).
                data.putLE(h17VA(Self.h19LoComputeRingReadPtrOffset), at: regionBOffset + 0xA0)
                data.putLE(h17VA(Self.h19LoComputeRingCachedWritePtrOffset), at: regionBOffset + 0xA8)
                data.putLE(h17VA(Self.h19LoComputeRingWritePtrOffset), at: regionBOffset + 0xB0)
                data.putLE(h17VA(Self.h19LoComputeRingEntriesOffset), at: regionBOffset + 0xB8)
                h17Data?.putLE(h14VA(Self.h14Render3DChannelOffset), at: Self.h19LoComputeRingEntriesOffset + 0x08)
                h17Data?.putLE(UInt32(1), at: Self.h19LoComputeRingEntriesOffset + 0x10)
                h17Data?.putLE(UInt16(2), at: Self.h19LoComputeRingEntriesOffset + 0x14)
                h17Data?[Self.h19LoComputeRingEntriesOffset + 0x16] = 1
                h17Data?[Self.h19LoComputeRingEntriesOffset + 0x17] = 1
                h14Data?.putLE(h14VA(Self.h14Render3DStampListHeadOffset), at: Self.h14Render3DStampListHeadOffset + 0x08)
                h14Data?.putLE(UInt32(1), at: Self.h14Render3DScratchOffset + 0x40)
                h14Data?.putLE(h14VA(Self.h14Render3DScratchOffset + 0x40), at: Self.h14Render3DStampNodeOffset + 0x00)
                h14Data?.putLE(UInt32(0), at: Self.h14Render3DStampNodeOffset + 0x0C)
                h14Data?.putLE(h14VA(Self.h14Render3DAuxStatsOffset), at: Self.h14Render3DAuxStructOffset + 0x30)
                h14Data?.putLE(UInt32(1), at: Self.h14Render3DSceneOffset + 0x00)
                h14Data?.putLE(Self.render3DTVBBase, at: Self.h14Render3DSceneOffset + 0x18)
                h14Data?.putLE(h14VA(Self.h14Render3DZeroFlagOffset), at: Self.h14Render3DSceneOffset + 0x5C)
                h14Data?.putLE(h14VA(Self.h14Render3DChannelStateOffset), at: Self.h14Render3DChannelOffset + 0x00)
                h14Data?.putLE(h14VA(Self.h14Render3DChannelCmdRingOffset), at: Self.h14Render3DChannelOffset + 0x08)
                h14Data?.putLE(h14VA(Self.h14Render3DStampListHeadOffset), at: Self.h14Render3DChannelOffset + 0x10)
                h14Data?.putLE(h14VA(Self.h14Render3DWorkQueueSlotsOffset), at: Self.h14Render3DChannelOffset + 0x18)
                h14Data?.putLE(UInt32(1), at: Self.h14Render3DChannelOffset + 0x30)
                h14Data?.putLE(UInt64(0xFFFF_FFFF_FFFF_0000), at: Self.h14Render3DChannelOffset + 0x38)
                h14Data?.putLE(UInt32(1), at: Self.h14Render3DChannelOffset + 0x44)
                h14Data?.putLE(UInt32(0), at: Self.h14Render3DChannelOffset + 0x48)
                h14Data?.putLE(UInt32(0xFFFF_FFFF), at: Self.h14Render3DChannelOffset + 0x50)
                h14Data?.putLE(h14VA(Self.h14Render3DChannelAuxOffset), at: Self.h14Render3DChannelOffset + 0x7C)
                h14Data?[Self.h14Render3DChannelAuxOffset + 0x00] = 0xFF
                h14Data?[Self.h14Render3DChannelAuxOffset + 0x01] = 0xFF
                h14Data?.putLE(UInt32(16), at: Self.h14Render3DChannelStateOffset + 0x50)
                h14Data?.putLE(h14VA(Self.h14BarrierMicroOpOffset), at: Self.h14Render3DChannelCmdRingOffset + 0x00)
                h14Data?.putLE(h14VA(Self.h14Render3DMicroOpOffset), at: Self.h14Render3DChannelCmdRingOffset + 0x08)
                let lo3DBarrier = Self.h14BarrierMicroOpOffset
                h14Data?.putLE(UInt32(4), at: lo3DBarrier + 0x00)
                h14Data?.putLE(h11VA(Self.h13WorkFWStamp32Offset), at: lo3DBarrier + 0x04)
                h14Data?.putLE(UInt64(0), at: lo3DBarrier + 0x0C)
                h14Data?.putLE(UInt32(Self.taWorkStampValue), at: lo3DBarrier + 0x14)
                h14Data?.putLE(UInt32(0), at: lo3DBarrier + 0x20)
                h14Data?.putLE(UInt32(Self.render3DStampValue), at: lo3DBarrier + 0x24)
                h14Data?.putLE(UInt32(0), at: lo3DBarrier + 0x30)
                let lo3DOp = Self.h14Render3DMicroOpOffset
                let lo3DMicroseqLen: UInt32 = 0x1B4 + 0x04 + 0xBC + 0x4C
                h14Data?.putLE(UInt32(1), at: lo3DOp + 0x00)
                h14Data?.putLE(UInt32(0), at: lo3DOp + 0x0C)
                h14Data?.putLE(h14VA(Self.h14Render3DMicroseqOffset), at: lo3DOp + 0x14)
                h14Data?.putLE(lo3DMicroseqLen, at: lo3DOp + 0x1C)
                h14Data?.putLE(h14VA(Self.h14Render3DStampNodeOffset), at: lo3DOp + 0x20)
                h14Data?.putLE(h14VA(Self.h14Render3DSceneOffset), at: lo3DOp + 0x28)
                h14Data?.putLE(h14VA(Self.h14Render3DAuxStructOffset), at: lo3DOp + 0x30)
                h14Data?.putLE(h14VA(Self.h14Render3DFWStamp32Offset), at: lo3DOp + 0x8E8)
                h14Data?.putLE(UInt32(Self.render3DStampValue), at: lo3DOp + 0x8F8)
                h14Data?[lo3DOp + 0x8FC] = 1
                h14Data?.putLE(h14VA(Self.h14Render3DScratchOffset), at: lo3DOp + 0x908)
                h14Data?.putLE(h14VA(Self.h14Render3DScratchOffset), at: lo3DOp + 0x938)
                h14Data?.putLE(h14VA(Self.h14Render3DScratchOffset), at: lo3DOp + 0x940)
                h14Data?.putLE(VPhoneGFXG14Bridge.renderTilesWord, at: Self.h14Render3DRegs32Offset + 0x28)
                h14Data?.putLE(Self.render3DRegionBase, at: Self.h14Render3DRegs64Offset + 0x30)
                h14Data?.putLE(dim64, at: Self.h14Render3DRegs64Offset + 0x38)
                h14Data?.putLE(VPhoneGFXG14Bridge.vdmStreamVA, at: Self.h14Render3DRegs64Offset + 0x110)
                h14Data?.putLE(VPhoneGFXG14Bridge.shaderHeapVA, at: Self.h14Render3DRegs64Offset + 0x170)
                h14Data?.putLE(Self.render3DShaderBase, at: Self.h14Render3DRegs64Offset + 0x180)
                let loMs3D = Self.h14Render3DMicroseqOffset
                let loAttach = loMs3D + 0x0A0
                h14Data?.putLE(VPhoneGFXG14Bridge.outputBufferVA, at: loAttach + 0x00)
                h14Data?.putLE(VPhoneGFXG14Bridge.renderCacheLines, at: loAttach + 0x08)
                h14Data?[loAttach + 0x0C] = 0
                h14Data?.putLE(UInt16(1), at: loAttach + 0x0E)
                h14Data?.putLE(UInt32(1), at: loAttach + 0x100)
                h14Data?.putLE(UInt32(7), at: loMs3D + 0x000)
                h14Data?.putLE(h14VA(Self.h14Render3DRegs32Offset), at: loMs3D + 0x004)
                h14Data?.putLE(h14VA(Self.h14Render3DRegs64Offset), at: loMs3D + 0x00C)
                h14Data?.putLE(h14VA(Self.h14Render3DSceneOffset), at: loMs3D + 0x014)
                h14Data?.putLE(r3dStatusSlotsVA, at: loMs3D + 0x01C)
                h14Data?.putLE(h14VA(Self.h14Render3DZeroFlagOffset), at: loMs3D + 0x024)
                h14Data?.putLE(h14VA(Self.h14Render3DZeroFlagOffset), at: loMs3D + 0x02C)
                h14Data?.putLE(h14VA(Self.h14Render3DZeroFlagOffset), at: loMs3D + 0x034)
                h14Data?.putLE(h14VA(Self.h14Render3DZeroFlagOffset), at: loMs3D + 0x03C)
                h14Data?.putLE(h14VA(Self.h14Render3DChannelOffset), at: loMs3D + 0x044)
                h14Data?.putLE(h17VA(Self.h19PreemptResumeFlagOffset), at: loMs3D + 0x074)
                h14Data?.putLE(h14VA(Self.h14Render3DZeroFlagOffset), at: loMs3D + 0x07C)
                h14Data?.putLE(UInt32(0x0001_0000), at: loMs3D + 0x1B4)
                let loF3D = loMs3D + 0x1B8
                h14Data?.putLE(UInt32(8), at: loF3D + 0x00)
                h14Data?.putLE(h14VA(Self.h14Render3DFWStamp32Offset), at: loF3D + 0x0C)
                h14Data?.putLE(UInt32(Self.render3DStampValue), at: loF3D + 0x14)
                h14Data?.putLE(h14VA(Self.h14Render3DSceneOffset), at: loF3D + 0x1C)
                h14Data?.putLE(h14VA(Self.h14Render3DAuxStructOffset), at: loF3D + 0x24)
                h14Data?.putLE(r3dStatusSlotsVA, at: loF3D + 0x30)
                h14Data?.putLE(h14VA(Self.h14Render3DZeroFlagOffset), at: loF3D + 0x38)
                h14Data?.putLE(h14VA(Self.h14Render3DZeroFlagOffset), at: loF3D + 0x40)
                h14Data?.putLE(h14VA(Self.h14Render3DScratchOffset), at: loF3D + 0x48)
                h14Data?.putLE(h14VA(Self.h14Render3DChannelOffset), at: loF3D + 0x50)
                h14Data?.putLE(h14VA(Self.h14Render3DMicroOpOffset), at: loF3D + 0x58)
                h14Data?.putLE(h17VA(Self.h19PreemptResumeFlagOffset), at: loF3D + 0x64)
                // Signed microsequence PC rewind offset at Finish3D[+0x98] (a000 0x16f68)
                // rewinds x27 from Finish3D (loMs3D+0x1b8) back to Start3D (loMs3D+0x000).
                h14Data?.putLE(UInt32(bitPattern: Int32(-0x1B8)), at: loF3D + 0x98)
                h14Data?[loF3D + 0x9C] = 1
                h14Data?.putLE(h14VA(Self.h14Render3DScratchOffset), at: loF3D + 0xAD)
                let loRs3D = loMs3D + 0x274
                h14Data?.putLE(UInt32(14), at: loRs3D + 0x00)
                h14Data?.putLE(UInt32(0), at: loRs3D + 0x04)
                h14Data?.putLE(Self.render3DEventTag, at: loRs3D + 0x10)
                h14Data?.putLE(Self.render3DStampValue, at: loRs3D + 0x18)
                h14Data?.putLE(UInt64(0), at: loRs3D + 0x20)
                h14Data?.putLE(h14VA(Self.h14Render3DStamp64Offset), at: loRs3D + 0x28)
                h14Data?.putLE(h14VA(Self.h14Render3DFWStamp32Offset), at: loRs3D + 0x30)
                h14Data?.putLE(UInt32(Self.render3DStampValue), at: loRs3D + 0x38)

                // 3) Priority-0 3D TX ring (RegionB +0x40..+0x58, DAG slot 2) -> hi3D (outputBuffer2VA, vdmStream2VA, stamp 0x400, Opcode 2).
                data.putLE(h14VA(Self.h14Render3DRingReadPtrOffset), at: regionBOffset + 0x40)
                data.putLE(h14VA(Self.h14Render3DRingCachedWritePtrOffset), at: regionBOffset + 0x48)
                data.putLE(h14VA(Self.h14Render3DRingWritePtrOffset), at: regionBOffset + 0x50)
                data.putLE(h14VA(Self.h14Render3DRingEntriesOffset), at: regionBOffset + 0x58)
                h14Data?.putLE(h16VA(Self.h213D2ChannelOffset), at: Self.h14Render3DRingEntriesOffset + 0x08)
                h14Data?.putLE(UInt32(1), at: Self.h14Render3DRingEntriesOffset + 0x10)
                h14Data?.putLE(UInt16(1), at: Self.h14Render3DRingEntriesOffset + 0x14)
                h14Data?[Self.h14Render3DRingEntriesOffset + 0x16] = 2
                h14Data?[Self.h14Render3DRingEntriesOffset + 0x17] = 1
                h16Data?.putLE(h16VA(Self.h213D2StampListHeadOffset), at: Self.h213D2StampListHeadOffset + 0x08)
                h16Data?.putLE(UInt32(1), at: Self.h213D2ScratchOffset + 0x40)
                h17Data?.putLE(h16VA(Self.h213D2ScratchOffset + 0x40), at: Self.h17F23DStampNodeOffset + 0x00)
                h17Data?.putLE(UInt32(0), at: Self.h17F23DStampNodeOffset + 0x0C)
                h16Data?.putLE(h16VA(Self.h213D2AuxStatsOffset), at: Self.h213D2AuxStructOffset + 0x30)
                h16Data?.putLE(UInt32(1), at: Self.h213D2SceneOffset + 0x00)
                h16Data?.putLE(Self.render3DTVBBase, at: Self.h213D2SceneOffset + 0x18)
                h16Data?.putLE(h16VA(Self.h213D2ZeroFlagOffset), at: Self.h213D2SceneOffset + 0x5C)
                h16Data?.putLE(h16VA(Self.h213D2ChannelStateOffset), at: Self.h213D2ChannelOffset + 0x00)
                h16Data?.putLE(h16VA(Self.h213D2ChannelCmdRingOffset), at: Self.h213D2ChannelOffset + 0x08)
                h16Data?.putLE(h16VA(Self.h213D2StampListHeadOffset), at: Self.h213D2ChannelOffset + 0x10)
                h16Data?.putLE(h16VA(Self.h213D2WorkQueueSlotsOffset), at: Self.h213D2ChannelOffset + 0x18)
                h16Data?.putLE(UInt32(0), at: Self.h213D2ChannelOffset + 0x30)
                h16Data?.putLE(UInt64.max, at: Self.h213D2ChannelOffset + 0x38)
                h16Data?.putLE(UInt32(1), at: Self.h213D2ChannelOffset + 0x44)
                h16Data?.putLE(UInt32(0), at: Self.h213D2ChannelOffset + 0x48)
                h16Data?.putLE(UInt32(0xFFFF_FFFF), at: Self.h213D2ChannelOffset + 0x50)
                h16Data?.putLE(h16VA(Self.h213D2ChannelAuxOffset), at: Self.h213D2ChannelOffset + 0x7C)
                h16Data?[Self.h213D2ChannelAuxOffset + 0x00] = 0xFF
                h16Data?[Self.h213D2ChannelAuxOffset + 0x01] = 0xFF
                h16Data?.putLE(UInt32(16), at: Self.h213D2ChannelStateOffset + 0x50)
                h16Data?.putLE(h17VA(Self.h17F23DMicroOpOffset), at: Self.h213D2ChannelCmdRingOffset + 0x00)
                let hi3DOp = Self.h17F23DMicroOpOffset
                let hi3DMicroseqLen: UInt32 = 0x1B4 + 0x04 + 0xBC + 0x04
                h17Data?.putLE(UInt32(1), at: hi3DOp + 0x00)
                h17Data?.putLE(UInt32(0), at: hi3DOp + 0x0C)
                h17Data?.putLE(h17VA(Self.h17F23DMicroseqOffset), at: hi3DOp + 0x14)
                h17Data?.putLE(hi3DMicroseqLen, at: hi3DOp + 0x1C)
                h17Data?.putLE(h17VA(Self.h17F23DStampNodeOffset), at: hi3DOp + 0x20)
                h17Data?.putLE(h16VA(Self.h213D2SceneOffset), at: hi3DOp + 0x28)
                h17Data?.putLE(h16VA(Self.h213D2AuxStructOffset), at: hi3DOp + 0x30)
                h17Data?.putLE(h16VA(Self.h213D2FWStamp32Offset), at: hi3DOp + 0x8E8)
                h17Data?.putLE(UInt32(Self.render3DFrame2StampValue), at: hi3DOp + 0x8F8)
                h17Data?[hi3DOp + 0x8FC] = 2
                h17Data?.putLE(h16VA(Self.h213D2ScratchOffset), at: hi3DOp + 0x908)
                h17Data?.putLE(h16VA(Self.h213D2ScratchOffset), at: hi3DOp + 0x938)
                h17Data?.putLE(h16VA(Self.h213D2ScratchOffset), at: hi3DOp + 0x940)
                h16Data?.putLE(VPhoneGFXG14Bridge.renderTilesWord, at: Self.h213D2Regs32Offset + 0x28)
                h17Data?.putLE(Self.render3DRegionBase, at: Self.h213D2Regs64Offset + 0x30)
                h17Data?.putLE(dim64, at: Self.h213D2Regs64Offset + 0x38)
                h17Data?.putLE(VPhoneGFXG14Bridge.vdmStream2VA, at: Self.h213D2Regs64Offset + 0x110)
                h17Data?.putLE(VPhoneGFXG14Bridge.shaderHeapVA, at: Self.h213D2Regs64Offset + 0x170)
                h17Data?.putLE(Self.render3DShaderBase, at: Self.h213D2Regs64Offset + 0x180)
                let hiMs3D = Self.h17F23DMicroseqOffset
                let hiAttach = hiMs3D + 0x0A0
                h17Data?.putLE(VPhoneGFXG14Bridge.outputBuffer2VA, at: hiAttach + 0x00)
                h17Data?.putLE(VPhoneGFXG14Bridge.renderCacheLines, at: hiAttach + 0x08)
                h17Data?[hiAttach + 0x0C] = 0
                h17Data?.putLE(UInt16(1), at: hiAttach + 0x0E)
                h17Data?.putLE(UInt32(1), at: hiAttach + 0x100)
                h17Data?.putLE(UInt32(7), at: hiMs3D + 0x000)
                h17Data?.putLE(h16VA(Self.h213D2Regs32Offset), at: hiMs3D + 0x004)
                h17Data?.putLE(h17VA(Self.h213D2Regs64Offset), at: hiMs3D + 0x00C)
                h17Data?.putLE(h16VA(Self.h213D2SceneOffset), at: hiMs3D + 0x014)
                h17Data?.putLE(r3dStatusSlotsVA, at: hiMs3D + 0x01C)
                h17Data?.putLE(h16VA(Self.h213D2ZeroFlagOffset), at: hiMs3D + 0x024)
                h17Data?.putLE(h16VA(Self.h213D2ZeroFlagOffset), at: hiMs3D + 0x02C)
                h17Data?.putLE(h16VA(Self.h213D2ZeroFlagOffset), at: hiMs3D + 0x034)
                h17Data?.putLE(h16VA(Self.h213D2ZeroFlagOffset), at: hiMs3D + 0x03C)
                h17Data?.putLE(h16VA(Self.h213D2ChannelOffset), at: hiMs3D + 0x044)
                h17Data?.putLE(h16VA(Self.h213D2ZeroFlagOffset), at: hiMs3D + 0x074)
                h17Data?.putLE(h16VA(Self.h213D2ZeroFlagOffset), at: hiMs3D + 0x07C)
                h17Data?.putLE(UInt32(0x0001_0000), at: hiMs3D + 0x1B4)
                let hiF3D = hiMs3D + 0x1B8
                h17Data?.putLE(UInt32(8), at: hiF3D + 0x00)
                h17Data?.putLE(h16VA(Self.h213D2FWStamp32Offset), at: hiF3D + 0x0C)
                h17Data?.putLE(UInt32(Self.render3DFrame2StampValue), at: hiF3D + 0x14)
                h17Data?.putLE(h16VA(Self.h213D2SceneOffset), at: hiF3D + 0x1C)
                h17Data?.putLE(h16VA(Self.h213D2AuxStructOffset), at: hiF3D + 0x24)
                h17Data?.putLE(r3dStatusSlotsVA, at: hiF3D + 0x30)
                h17Data?.putLE(h16VA(Self.h213D2ZeroFlagOffset), at: hiF3D + 0x38)
                h17Data?.putLE(h16VA(Self.h213D2ZeroFlagOffset), at: hiF3D + 0x40)
                h17Data?.putLE(h16VA(Self.h213D2ScratchOffset), at: hiF3D + 0x48)
                h17Data?.putLE(h16VA(Self.h213D2ChannelOffset), at: hiF3D + 0x50)
                h17Data?.putLE(h17VA(Self.h17F23DMicroOpOffset), at: hiF3D + 0x58)
                h17Data?.putLE(h16VA(Self.h213D2ScratchOffset), at: hiF3D + 0x64)
                h17Data?[hiF3D + 0x9C] = 1
                h17Data?.putLE(h16VA(Self.h213D2ScratchOffset), at: hiF3D + 0xAD)
                h17Data?.putLE(UInt32(2), at: hiMs3D + 0x274)
            case .badDoorbell:
                break
            default:
                break
            }
        }
        initialSharedData = data
        initialH11Data = h11Data
        initialH14Data = h14Data
        initialH16Data = h16Data
        initialH17Data = h17Data
    }

    /// 32-bit write pointer value AP writes before ringing `doorbellMessages[step]`.
    func doorbellWritePointerValue(step: Int) -> UInt32 {
        switch variant {
        case .submitG14MultiSlot:
            return step == 0 ? 2 : 0
        case .submitG14Stream where variant.isLongStream:
            return UInt32((Int(Self.h21LongStreamTXStart) + step + 1) & 0xFF)
        case .submitG14MultiFrame, .submitG14MultiFrameDoubleBuffered, .submitG14Stream,
             .submitG14Fault(recover: true), .submitG14NonMMUFault(recover: true):
            return UInt32(step + 1)
        case .submitG14Preempt, .submitG14TAPreempt, .submitG143DPreempt:
            return 1
        case .submitG14QueueLifecycle:
            return step == 2 ? 2 : 1
        default:
            return 1
        }
    }

    /// Byte offsets inside `h11Data` whose 32-bit write pointers AP advances
    /// immediately before ringing `doorbellMessages[step]` at an online idle `WFI`.
    func doorbellWritePointerOffsets(step: Int) -> [Int] {
        if variant == .hostHaltRecover {
            return step == 1 ? [Self.h11DeviceControlWritePtrOffset] : []
        }
        if variant.isMultiFrame {
            return (0 ..< variant.streamFrameCount).contains(step)
                ? [Self.h13ComputeRingWritePtrOffset, Self.h11TARingWritePtrOffset] : []
        }
        if variant == .submitG14Fault(recover: true) || variant == .submitG14NonMMUFault(recover: true) {
            return (step == 0 || step == 1) ? [Self.h13ComputeRingWritePtrOffset] : []
        }
        if variant == .submitG14Preempt {
            // Step 0 advances Priority-1 Compute TX ring in h17Data; Step 1 advances Priority-0 Compute TX ring in h11Data.
            return step == 1 ? [Self.h13ComputeRingWritePtrOffset] : []
        }
        if variant == .submitG14TAPreempt {
            // Step 0 advances Priority-1 TA TX ring in h17Data; Step 1 advances Priority-0 TA TX ring in h11Data.
            return step == 1 ? [Self.h11TARingWritePtrOffset] : []
        }
        if variant == .submitG143DPreempt {
            // Step 0 advances Priority-0 TA TX ring (TA0+TA1) in h11Data alongside Priority-1 3D TX ring in h17Data.
            return step == 0 ? [Self.h11TARingWritePtrOffset] : []
        }
        if variant == .submitG14QueueLifecycle {
            switch step {
            case 0, 2: return [Self.h13ComputeRingWritePtrOffset]
            case 1: return [Self.h11DeviceControlWritePtrOffset]
            default: return []
            }
        }
        guard step == 0 else { return [] }
        switch variant {
        case .deviceControlEvent, .deviceControlBadCommand, .deviceControlMMUFlush, .earlyWake:
            return [Self.h11DeviceControlWritePtrOffset]
        case .submitTA, .submitTAWork, .submitTA3D, .submitG14Draw:
            return [Self.h11TARingWritePtrOffset]
        case .submitCompute, .submitG14Compute, .submitG14MultiSlot, .submitG14Fault, .submitG14NonMMUFault:
            return [Self.h13ComputeRingWritePtrOffset]
        case .submitG14Chain, .submitG14ConcurrentPipes:
            return [Self.h13ComputeRingWritePtrOffset, Self.h11TARingWritePtrOffset]
        default:
            return []
        }
    }

    func doorbellWritePointerOffset(step: Int) -> Int? {
        doorbellWritePointerOffsets(step: step).first
    }

    /// Byte offset inside `h17Data` whose 32-bit write pointer AP advances
    /// immediately before ringing `doorbellMessages[step]`.
    func doorbellH17WritePointerOffset(step: Int) -> Int? {
        if (variant == .submitG14Preempt || variant == .submitG14TAPreempt || variant == .submitG143DPreempt),
           step == 0 {
            return Self.h19LoComputeRingWritePtrOffset
        }
        return nil
    }

    /// Byte offset inside `h14Data` whose 32-bit write pointer AP advances
    /// immediately before ringing `doorbellMessages[step]`.
    func doorbellH14WritePointerOffset(step: Int) -> Int? {
        if variant.isMultiFrame {
            return (0 ..< variant.streamFrameCount).contains(step) ? Self.h14Render3DRingWritePtrOffset : nil
        }
        if variant == .submitG143DPreempt {
            return step == 1 ? Self.h14Render3DRingWritePtrOffset : nil
        }
        guard step == 0 else { return nil }
        switch variant {
        case .submit3D, .submitTA3D, .submitG14Draw, .submitG14Chain, .submitG14ConcurrentPipes:
            return Self.h14Render3DRingWritePtrOffset
        default:
            return nil
        }
    }

    /// Dynamically restages the active ping-pong micro-op / barrier / microsequence
    /// slot for `step` (`0 ..< frames`) in `.submitG14Stream`, advancing contiguous
    /// monotonic stamps (`+0x100` per frame across Compute/TA/3D), clearing the
    /// reused 200-byte stamp nodes, and terminating frames `0 ..< frames - 1` with
    /// `Opcode 2` (slot-0 release) and the final frame with `Opcode 14` (`RetireStamp`).
    func stageStreamFrame(step: Int,
                          h11: UnsafeMutableRawBufferPointer,
                          h14: UnsafeMutableRawBufferPointer,
                          h16: UnsafeMutableRawBufferPointer,
                          h17: UnsafeMutableRawBufferPointer) {
        guard case let .submitG14Stream(frames) = variant, (0 ..< frames).contains(step) else { return }
        func h11VA(_ offset: Int) -> UInt64 { Self.sharedRegionVABase + UInt64(Self.sharedDataBytes + offset) }
        func h14VA(_ offset: Int) -> UInt64 { Self.sharedRegionVABase + UInt64(Self.sharedDataBytes + Self.h11DataBytes + offset) }
        func h16VA(_ offset: Int) -> UInt64 { Self.sharedRegionVABase + UInt64(Self.sharedDataBytes + Self.h11DataBytes + Self.h14DataBytes + offset) }
        func put32(_ buf: UnsafeMutableRawBufferPointer, _ value: UInt32, at offset: Int) {
            buf.storeBytes(of: value.littleEndian, toByteOffset: offset, as: UInt32.self)
        }
        func put64(_ buf: UnsafeMutableRawBufferPointer, _ value: UInt64, at offset: Int) {
            buf.storeBytes(of: value.littleEndian, toByteOffset: offset, as: UInt64.self)
        }
        func resetStampNode(_ buf: UnsafeMutableRawBufferPointer, at offset: Int, expectedPtrVA: UInt64) {
            for i in 0 ..< 0xC8 { buf[offset + i] = 0 }
            put64(buf, expectedPtrVA, at: offset + 0x00)
        }
        func writeTerminator(_ buf: UnsafeMutableRawBufferPointer, at offset: Int, final: Bool,
                             tag: UInt64, stamp: UInt32, stamp64VA: UInt64, fwStamp32VA: UInt64) {
            if final {
                put32(buf, 14, at: offset + 0x00)
                put32(buf, 0, at: offset + 0x04)
                put64(buf, tag, at: offset + 0x10)
                put64(buf, UInt64(stamp), at: offset + 0x18)
                put64(buf, 0, at: offset + 0x20)
                put64(buf, stamp64VA, at: offset + 0x28)
                put64(buf, fwStamp32VA, at: offset + 0x30)
                put32(buf, stamp, at: offset + 0x38)
            } else {
                put32(buf, 2, at: offset + 0x00)
            }
        }
        let cStamp = UInt32((step + 1) * 0x100)
        let tStamp = UInt32((step + 2) * 0x100)
        let rStamp = UInt32((step + 3) * 0x100)
        let isFinal = (step + 1 == frames)
        let tailBytes: UInt32 = isFinal ? 0x4C : 0x04
        let clLen: UInt32 = 0x16C + 0x04 + 0x84 + tailBytes
        let taLen: UInt32 = 0x19C + 0x04 + 0x9C + tailBytes
        let r3dLen: UInt32 = 0x1B4 + 0x04 + 0xBC + tailBytes
        if step.isMultiple(of: 2) {
            // Even ping-pong slot (h11/h14/h16 -> outputBufferVA):
            resetStampNode(h16, at: Self.h16ComputeStampNodeOffset, expectedPtrVA: h16VA(Self.h16ComputeScratchOffset + 0x40))
            put32(h11, clLen, at: Self.h13ComputeMicroOpOffset + 0x1F0)
            put32(h11, cStamp, at: Self.h13ComputeMicroOpOffset + 0x2A8)
            put32(h16, cStamp, at: Self.h16ComputeMicroseqOffset + 0x170 + 0x34)
            writeTerminator(h16, at: Self.h16ComputeMicroseqOffset + 0x1F4, final: isFinal,
                            tag: Self.computeEventTag, stamp: cStamp,
                            stamp64VA: h16VA(Self.h16ComputeStamp64Offset),
                            fwStamp32VA: h16VA(Self.h16ComputeFWStamp32Offset))

            put32(h16, cStamp, at: Self.h16TABarrierMicroOpOffset + 0x14)
            put32(h16, tStamp, at: Self.h16TABarrierMicroOpOffset + 0x24)
            resetStampNode(h11, at: Self.h13StampNodeOffset, expectedPtrVA: h11VA(Self.h13ScratchOffset + 0x40))
            put32(h11, taLen, at: Self.h11TAMicroOpOffset + 0x474)
            put32(h11, tStamp, at: Self.h11TAMicroOpOffset + 0x594)
            put32(h11, tStamp, at: Self.h13MicroseqOffset + 0x1A0 + 0x50)
            writeTerminator(h11, at: Self.h13MicroseqOffset + 0x23C, final: isFinal,
                            tag: Self.taWorkEventTag, stamp: tStamp,
                            stamp64VA: h11VA(Self.h13WorkStamp64Offset),
                            fwStamp32VA: h11VA(Self.h13WorkFWStamp32Offset))

            put32(h14, tStamp, at: Self.h14BarrierMicroOpOffset + 0x14)
            put32(h14, rStamp, at: Self.h14BarrierMicroOpOffset + 0x24)
            resetStampNode(h14, at: Self.h14Render3DStampNodeOffset, expectedPtrVA: h14VA(Self.h14Render3DScratchOffset + 0x40))
            put32(h14, r3dLen, at: Self.h14Render3DMicroOpOffset + 0x1C)
            put32(h14, rStamp, at: Self.h14Render3DMicroOpOffset + 0x8F8)
            put32(h14, rStamp, at: Self.h14Render3DMicroseqOffset + 0x1B8 + 0x14)
            writeTerminator(h14, at: Self.h14Render3DMicroseqOffset + 0x274, final: isFinal,
                            tag: Self.render3DEventTag, stamp: rStamp,
                            stamp64VA: h14VA(Self.h14Render3DStamp64Offset),
                            fwStamp32VA: h14VA(Self.h14Render3DFWStamp32Offset))
        } else {
            // Odd ping-pong slot (h17 -> outputBuffer2VA):
            resetStampNode(h17, at: Self.h17F2ComputeStampNodeOffset, expectedPtrVA: h16VA(Self.h16ComputeScratchOffset + 0x40))
            put32(h17, clLen, at: Self.h17F2ComputeMicroOpOffset + 0x1F0)
            put32(h17, cStamp, at: Self.h17F2ComputeMicroOpOffset + 0x2A8)
            put32(h17, cStamp, at: Self.h17F2ComputeMicroseqOffset + 0x170 + 0x34)
            writeTerminator(h17, at: Self.h17F2ComputeMicroseqOffset + 0x1F4, final: isFinal,
                            tag: Self.computeEventTag, stamp: cStamp,
                            stamp64VA: h16VA(Self.h16ComputeStamp64Offset),
                            fwStamp32VA: h16VA(Self.h16ComputeFWStamp32Offset))

            put32(h17, cStamp, at: Self.h17F2TABarrierMicroOpOffset + 0x14)
            put32(h17, tStamp, at: Self.h17F2TABarrierMicroOpOffset + 0x24)
            resetStampNode(h17, at: Self.h17F2TAStampNodeOffset, expectedPtrVA: h11VA(Self.h13ScratchOffset + 0x40))
            put32(h17, taLen, at: Self.h17F2TAMicroOpOffset + 0x474)
            put32(h17, tStamp, at: Self.h17F2TAMicroOpOffset + 0x594)
            put32(h17, tStamp, at: Self.h17F2TAMicroseqOffset + 0x1A0 + 0x50)
            writeTerminator(h17, at: Self.h17F2TAMicroseqOffset + 0x23C, final: isFinal,
                            tag: Self.taWorkEventTag, stamp: tStamp,
                            stamp64VA: h11VA(Self.h13WorkStamp64Offset),
                            fwStamp32VA: h11VA(Self.h13WorkFWStamp32Offset))

            put32(h17, tStamp, at: Self.h17F23DBarrierMicroOpOffset + 0x14)
            put32(h17, rStamp, at: Self.h17F23DBarrierMicroOpOffset + 0x24)
            resetStampNode(h17, at: Self.h17F23DStampNodeOffset, expectedPtrVA: h14VA(Self.h14Render3DScratchOffset + 0x40))
            put32(h17, r3dLen, at: Self.h17F23DMicroOpOffset + 0x1C)
            put32(h17, rStamp, at: Self.h17F23DMicroOpOffset + 0x8F8)
            put32(h17, rStamp, at: Self.h17F23DMicroseqOffset + 0x1B8 + 0x14)
            writeTerminator(h17, at: Self.h17F23DMicroseqOffset + 0x274, final: isFinal,
                            tag: Self.render3DEventTag, stamp: rStamp,
                            stamp64VA: h14VA(Self.h14Render3DStamp64Offset),
                            fwStamp32VA: h14VA(Self.h14Render3DFWStamp32Offset))
        }
    }

    func report(gptbat: Data, ppl: Data, sharedData: Data, h11Data: Data? = nil,
                h14Data: Data? = nil, h16Data: Data? = nil, h17Data: Data? = nil,
                observedHaltStates: [UInt32]? = nil) throws -> Report {
        guard gptbat.count == Self.gptbatSize, ppl.count == Self.pplSize,
              sharedData.count == Self.sharedDataBytes,
              (h11Data == nil) == (initialH11Data == nil),
              h11Data.map({ $0.count == Self.h11DataBytes }) ?? true,
              (h14Data == nil) == (initialH14Data == nil),
              h14Data.map({ $0.count == Self.h14DataBytes }) ?? true,
              (h16Data == nil) == (initialH16Data == nil),
              h16Data.map({ $0.count == Self.h16DataBytes }) ?? true,
              (h17Data == nil) == (initialH17Data == nil),
              h17Data.map({ $0.count == Self.h17DataBytes }) ?? true else {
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
        if let h14Data, let initialH14Data {
            changedPages += (0 ..< Self.h14DataPages).filter { index in
                let range = (index * Self.pageSize) ..< ((index + 1) * Self.pageSize)
                return h14Data[range] != initialH14Data[range]
            }.count
        }
        if let h16Data, let initialH16Data {
            changedPages += (0 ..< Self.h16DataPages).filter { index in
                let range = (index * Self.pageSize) ..< ((index + 1) * Self.pageSize)
                return h16Data[range] != initialH16Data[range]
            }.count
        }
        if let h17Data, let initialH17Data {
            changedPages += (0 ..< Self.h17DataPages).filter { index in
                let range = (index * Self.pageSize) ..< ((index + 1) * Self.pageSize)
                return h17Data[range] != initialH17Data[range]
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
        var render3DRingReadPointer: UInt32?
        var render3DRingCachedWritePointer: UInt32?
        var render3DRingWritePointer: UInt32?
        var render3DChannelReadPointer: UInt32?
        var render3DChannelCachedWritePointer: UInt32?
        var render3DChannelWritePointer: UInt32?
        var render3DStamp64: String?
        var render3DFWStamp32: UInt32?
        var thirdEventType: UInt32?
        var thirdEventPayload: String?
        var thirdEventStamp64: String?
        var fourthEventType: UInt32?
        var fourthEventMask: String?
        var computeStamp64: String?
        var computeFWStamp32: UInt32?
        var fifthEventType: UInt32?
        var fifthEventPayload: String?
        var fifthEventStamp64: String?
        var sixthEventType: UInt32?
        var sixthEventMask: String?
        var secondComputeChannelReadPointer: UInt32?
        var secondComputeStamp64: String?
        var secondComputeFWStamp32: UInt32?
        var faultReason: UInt32?
        var faultCount: UInt32?
        var faultChannelID: UInt32?
        var faultReportReason: UInt32?
        var faultEventStamp32: UInt32?
        var lastEventType: UInt32?
        var lastEventPayload: String?
        var lastEventStamp64: String?
        var lowPriorityComputeRingReadPointer: UInt32?
        var lowPriorityComputeRingWritePointer: UInt32?
        var preemptResumeFlag: UInt32?
        var preemptTimestampNonzero: Bool?
        var nonMMUFaultValid: UInt32?
        var nonMMUFaultPipe: UInt32?
        var queue1Index: UInt8?
        var queue1DestroyedFlag: UInt32?
        var queue1RegisteredSlots: String?
        var queue2Index: UInt8?
        var queue2DestroyedFlag: UInt32?
        var destroyedEventType: UInt32?
        var destroyedEventPayload: String?
        var lowPriorityTARingReadPointer: UInt32?
        var lowPriorityTARingWritePointer: UInt32?
        var secondTAChannelReadPointer: UInt32?
        var secondTAFWStamp32: UInt32?
        var lowPriority3DRingReadPointer: UInt32?
        var lowPriority3DRingWritePointer: UInt32?
        var second3DChannelReadPointer: UInt32?
        var second3DFWStamp32: UInt32?
        var preemptSavedState0: String?
        var preemptSavedState1: String?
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
        case .submitCompute, .submitG14Compute:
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
        case .submit3D, .submitTA3D, .submitG14Draw, .submitG14Chain, .submitG14ConcurrentPipes,
             .submitG14MultiFrame, .submitG14MultiFrameDoubleBuffered, .submitG14Stream:
            let hasCompute = variant == .submitG14Chain || variant == .submitG14ConcurrentPipes || variant.isMultiFrame
            let hasTA: Bool
            if case .submitG14Draw = variant { hasTA = true } else { hasTA = variant == .submitTA3D || hasCompute }
            gpuPowerState = sharedData.u32(9 * Self.pageSize + 0x10)
            if let h11Data, let h14Data {
                dagInitFlag = h11Data.u32(Self.h11RegionDDAGInitFlagOffset)
                if hasCompute, let h16Data {
                    computeRingReadPointer = h11Data.u32(Self.h13ComputeRingReadPtrOffset)
                    computeRingCachedWritePointer = h11Data.u32(Self.h13ComputeRingCachedWritePtrOffset)
                    computeRingWritePointer = h11Data.u32(Self.h13ComputeRingWritePtrOffset)
                    computeChannelReadPointer = h11Data.u32(Self.h13ComputeChannelOffset + 0x20)
                    computeChannelCachedWritePointer = h11Data.u32(Self.h13ComputeChannelOffset + 0x24)
                    computeChannelWritePointer = h11Data.u32(Self.h13ComputeChannelOffset + 0x28)
                    computeStamp64 = hex(h16Data.u64(Self.h16ComputeStamp64Offset))
                    computeFWStamp32 = h16Data.u32(Self.h16ComputeFWStamp32Offset)
                }
                if hasTA {
                    taRingReadPointer = h11Data.u32(Self.h11TARingReadPtrOffset)
                    taRingCachedWritePointer = h11Data.u32(Self.h11TARingCachedWritePtrOffset)
                    taRingWritePointer = h11Data.u32(Self.h11TARingWritePtrOffset)
                    taChannelReadPointer = h11Data.u32(Self.h11TAChannelOffset + 0x20)
                    taChannelCachedWritePointer = h11Data.u32(Self.h11TAChannelOffset + 0x24)
                    taChannelWritePointer = h11Data.u32(Self.h11TAChannelOffset + 0x28)
                    workStamp64 = hex(h11Data.u64(Self.h13WorkStamp64Offset))
                    workFWStamp32 = h11Data.u32(Self.h13WorkFWStamp32Offset)
                }
                render3DRingReadPointer = h14Data.u32(Self.h14Render3DRingReadPtrOffset)
                render3DRingCachedWritePointer = h14Data.u32(Self.h14Render3DRingCachedWritePtrOffset)
                render3DRingWritePointer = h14Data.u32(Self.h14Render3DRingWritePtrOffset)
                render3DChannelReadPointer = h14Data.u32(Self.h14Render3DChannelOffset + 0x20)
                render3DChannelCachedWritePointer = h14Data.u32(Self.h14Render3DChannelOffset + 0x24)
                render3DChannelWritePointer = h14Data.u32(Self.h14Render3DChannelOffset + 0x28)
                render3DStamp64 = hex(h14Data.u64(Self.h14Render3DStamp64Offset))
                render3DFWStamp32 = h14Data.u32(Self.h14Render3DFWStamp32Offset)
                eventRingReadPointer = h11Data.u32(Self.h11EventHeaderOffset)
                eventRingWritePointer = h11Data.u32(Self.h11EventHeaderOffset + 0x20)
                let evCount = eventRingWritePointer ?? 0
                if evCount > 0 {
                    eventType = h11Data.u32(Self.h11EventEntriesOffset + 0x00)
                    eventPayload = hex(h11Data.u64(Self.h11EventEntriesOffset + 0x04))
                    eventStamp64 = hex(h11Data.u64(Self.h11EventEntriesOffset + 0x0C))
                }
                if evCount > 1 {
                    let secondOffset = Self.h11EventEntriesOffset + 72
                    secondEventType = h11Data.u32(secondOffset + 0x00)
                    secondEventMask = hex(h11Data.u64(secondOffset + 0x04))
                }
                if evCount > 2 {
                    let thirdOffset = Self.h11EventEntriesOffset + 2 * 72
                    thirdEventType = h11Data.u32(thirdOffset + 0x00)
                    thirdEventPayload = hex(h11Data.u64(thirdOffset + 0x04))
                    thirdEventStamp64 = hex(h11Data.u64(thirdOffset + 0x0C))
                }
                if evCount > 3 {
                    let fourthOffset = Self.h11EventEntriesOffset + 3 * 72
                    fourthEventType = h11Data.u32(fourthOffset + 0x00)
                    fourthEventMask = hex(h11Data.u64(fourthOffset + 0x04))
                }
                if evCount > 4 {
                    let fifthOffset = Self.h11EventEntriesOffset + 4 * 72
                    fifthEventType = h11Data.u32(fifthOffset + 0x00)
                    fifthEventPayload = hex(h11Data.u64(fifthOffset + 0x04))
                    fifthEventStamp64 = hex(h11Data.u64(fifthOffset + 0x0C))
                }
                if evCount > 5 {
                    let sixthOffset = Self.h11EventEntriesOffset + 5 * 72
                    sixthEventType = h11Data.u32(sixthOffset + 0x00)
                    sixthEventMask = hex(h11Data.u64(sixthOffset + 0x04))
                }
                if variant.isMultiFrame, evCount >= 2 || variant.isLongStream {
                    let lastRetireSlot = (Int(evCount) + 256 - 2) & 0xFF
                    let lastRetireOffset = Self.h11EventEntriesOffset + lastRetireSlot * 72
                    lastEventType = h11Data.u32(lastRetireOffset + 0x00)
                    lastEventPayload = hex(h11Data.u64(lastRetireOffset + 0x04))
                    lastEventStamp64 = hex(h11Data.u64(lastRetireOffset + 0x0C))
                }
            }
        case .submitG14MultiSlot, .submitG14Fault,
             .submitG14Preempt, .submitG14NonMMUFault, .submitG14QueueLifecycle:
            gpuPowerState = sharedData.u32(9 * Self.pageSize + 0x10)
            if let h11Data, let h16Data, let h17Data {
                let isFault = variant.isFaultVariant
                let isPreempt = variant == .submitG14Preempt
                let isNonMMUFault: Bool
                if case .submitG14NonMMUFault = variant { isNonMMUFault = true } else { isNonMMUFault = false }
                let isQueueLifecycle = variant == .submitG14QueueLifecycle
                dagInitFlag = h11Data.u32(Self.h11RegionDDAGInitFlagOffset)
                computeRingReadPointer = h11Data.u32(Self.h13ComputeRingReadPtrOffset)
                computeRingCachedWritePointer = h11Data.u32(Self.h13ComputeRingCachedWritePtrOffset)
                computeRingWritePointer = h11Data.u32(Self.h13ComputeRingWritePtrOffset)
                computeChannelReadPointer = h11Data.u32(Self.h13ComputeChannelOffset + 0x20)
                computeChannelCachedWritePointer = h11Data.u32(Self.h13ComputeChannelOffset + 0x24)
                computeChannelWritePointer = h11Data.u32(Self.h13ComputeChannelOffset + 0x28)
                computeStamp64 = hex(h16Data.u64(Self.h16ComputeStamp64Offset))
                computeFWStamp32 = h16Data.u32(Self.h16ComputeFWStamp32Offset)
                let hasSecond: Bool
                switch variant {
                case .submitG14MultiSlot, .submitG14Preempt, .submitG14QueueLifecycle,
                     .submitG14Fault(recover: true), .submitG14NonMMUFault(recover: true):
                    hasSecond = true
                default:
                    hasSecond = false
                }
                if hasSecond {
                    secondComputeChannelReadPointer = h17Data.u32(Self.h17Compute2ChannelOffset + 0x20)
                    secondComputeStamp64 = hex(h17Data.u64(Self.h17Compute2Stamp64Offset))
                    secondComputeFWStamp32 = h17Data.u32(Self.h17Compute2FWStamp32Offset)
                }
                if isPreempt {
                    lowPriorityComputeRingReadPointer = h17Data.u32(Self.h19LoComputeRingReadPtrOffset)
                    lowPriorityComputeRingWritePointer = h17Data.u32(Self.h19LoComputeRingWritePtrOffset)
                    preemptResumeFlag = h17Data.u32(Self.h19PreemptResumeFlagOffset)
                    preemptTimestampNonzero = h11Data.u64(Self.h13ComputeMicroOpOffset + 0x304) != 0
                }
                if isFault {
                    haltCookie = hex(h11Data.u64(Self.h11RegionDHaltCookieOffset))
                    haltState = h11Data.u32(Self.h11RegionDHaltStateOffset)
                    haltFlag = h11Data.u32(Self.h11RegionDHaltFlagOffset)
                    haltStatusState = h17Data.u32(Self.h17FaultStatusBlockOffset + 0x00)
                    faultReason = h17Data.u32(Self.h17FaultStatusBlockOffset + 0x40)
                    faultCount = h11Data.u32(Self.h11RegionDFaultCountOffset)
                    faultChannelID = h11Data.u32(Self.h11RegionDFaultChannelIDOffset)
                    faultReportReason = h11Data.u32(Self.h11RegionDFaultReasonOffset)
                    haltStates = observedHaltStates
                    if isNonMMUFault {
                        nonMMUFaultValid = h17Data.u32(Self.h17FaultStatusBlockOffset + 0x28)
                        nonMMUFaultPipe = h17Data.u32(Self.h17FaultStatusBlockOffset + 0x2C)
                    }
                }
                if isQueueLifecycle {
                    deviceControlReadPointer = h11Data.u32(Self.h11DeviceControlReadPtrOffset)
                    deviceControlCachedWritePointer = h11Data.u32(Self.h11DeviceControlCachedWritePtrOffset)
                    deviceControlWritePointer = h11Data.u32(Self.h11DeviceControlWritePtrOffset)
                    deviceControlProcessedCount = h11Data.u32(0x8A38)
                    queue1Index = h11Data[Self.h13ComputeChannelAuxOffset + 0x01]
                    queue1DestroyedFlag = h11Data.u32(Self.h13ComputeChannelAuxOffset + 0x28)
                    queue1RegisteredSlots = hex(h11Data.u64(Self.h13ComputeChannelAuxOffset + 0x12))
                    queue2Index = h17Data[Self.h17Compute2ChannelAuxOffset + 0x01]
                    queue2DestroyedFlag = h17Data.u32(Self.h17Compute2ChannelAuxOffset + 0x28)
                }
                eventRingReadPointer = h11Data.u32(Self.h11EventHeaderOffset)
                eventRingWritePointer = h11Data.u32(Self.h11EventHeaderOffset + 0x20)
                let evCount = eventRingWritePointer ?? 0
                if evCount > 0 {
                    eventType = h11Data.u32(Self.h11EventEntriesOffset + 0x00)
                    eventPayload = hex(h11Data.u64(Self.h11EventEntriesOffset + 0x04))
                    if eventType == 4 {
                        faultEventStamp32 = h11Data.u32(Self.h11EventEntriesOffset + 0x0C)
                    } else {
                        eventStamp64 = hex(h11Data.u64(Self.h11EventEntriesOffset + 0x0C))
                    }
                }
                if evCount > 1 {
                    let secondOffset = Self.h11EventEntriesOffset + 72
                    secondEventType = h11Data.u32(secondOffset + 0x00)
                    if secondEventType == 10 {
                        lastEventType = secondEventType
                        lastEventPayload = hex(h11Data.u64(secondOffset + 0x04))
                        lastEventStamp64 = hex(h11Data.u64(secondOffset + 0x0C))
                    } else {
                        secondEventMask = hex(h11Data.u64(secondOffset + 0x04))
                    }
                }
                if evCount > 2 {
                    let thirdOffset = Self.h11EventEntriesOffset + 2 * 72
                    thirdEventType = h11Data.u32(thirdOffset + 0x00)
                    if thirdEventType == 1 {
                        fourthEventType = thirdEventType
                        fourthEventMask = hex(h11Data.u64(thirdOffset + 0x04))
                    } else if thirdEventType == 12 {
                        destroyedEventType = thirdEventType
                        destroyedEventPayload = hex(h11Data.u64(thirdOffset + 0x04))
                    } else {
                        thirdEventPayload = hex(h11Data.u64(thirdOffset + 0x04))
                        thirdEventStamp64 = hex(h11Data.u64(thirdOffset + 0x0C))
                        if thirdEventType == 10 {
                            lastEventType = thirdEventType
                            lastEventPayload = thirdEventPayload
                            lastEventStamp64 = thirdEventStamp64
                        }
                    }
                }
                if evCount > 3 {
                    let fourthOffset = Self.h11EventEntriesOffset + 3 * 72
                    let evType = h11Data.u32(fourthOffset + 0x00)
                    if isQueueLifecycle, evType == 10 {
                        lastEventType = evType
                        lastEventPayload = hex(h11Data.u64(fourthOffset + 0x04))
                        lastEventStamp64 = hex(h11Data.u64(fourthOffset + 0x0C))
                    } else {
                        fourthEventType = evType
                        fourthEventMask = hex(h11Data.u64(fourthOffset + 0x04))
                    }
                }
                if isQueueLifecycle, evCount > 4 {
                    let fifthOffset = Self.h11EventEntriesOffset + 4 * 72
                    fourthEventType = h11Data.u32(fifthOffset + 0x00)
                    fourthEventMask = hex(h11Data.u64(fifthOffset + 0x04))
                }
            }
        case .submitG14TAPreempt:
            gpuPowerState = sharedData.u32(9 * Self.pageSize + 0x10)
            if let h11Data, let h14Data, let h17Data {
                dagInitFlag = h11Data.u32(Self.h11RegionDDAGInitFlagOffset)
                taRingReadPointer = h11Data.u32(Self.h11TARingReadPtrOffset)
                taRingCachedWritePointer = h11Data.u32(Self.h11TARingCachedWritePtrOffset)
                taRingWritePointer = h11Data.u32(Self.h11TARingWritePtrOffset)
                taChannelReadPointer = h11Data.u32(Self.h11TAChannelOffset + 0x20)
                taChannelCachedWritePointer = h11Data.u32(Self.h11TAChannelOffset + 0x24)
                taChannelWritePointer = h11Data.u32(Self.h11TAChannelOffset + 0x28)
                workStamp64 = hex(h11Data.u64(Self.h13WorkStamp64Offset))
                workFWStamp32 = h11Data.u32(Self.h13WorkFWStamp32Offset)
                lowPriorityTARingReadPointer = h17Data.u32(Self.h19LoComputeRingReadPtrOffset)
                lowPriorityTARingWritePointer = h17Data.u32(Self.h19LoComputeRingWritePtrOffset)
                secondTAChannelReadPointer = h14Data.u32(Self.h14Render3DChannelOffset + 0x20)
                secondTAFWStamp32 = h14Data.u32(Self.h14Render3DFWStamp32Offset)
                preemptResumeFlag = h17Data.u32(Self.h19PreemptResumeFlagOffset)
                preemptTimestampNonzero = h11Data.u64(Self.h11TAMicroOpOffset + 0x60C) != 0
                preemptSavedState0 = hex(h17Data.u64(Self.h19PreemptResumeFlagOffset + 0x2C))
                preemptSavedState1 = hex(h17Data.u64(Self.h19PreemptResumeFlagOffset + 0x34))
                eventRingReadPointer = h11Data.u32(Self.h11EventHeaderOffset)
                eventRingWritePointer = h11Data.u32(Self.h11EventHeaderOffset + 0x20)
                let evCount = eventRingWritePointer ?? 0
                if evCount > 0 {
                    eventType = h11Data.u32(Self.h11EventEntriesOffset + 0x00)
                    eventPayload = hex(h11Data.u64(Self.h11EventEntriesOffset + 0x04))
                    eventStamp64 = hex(h11Data.u64(Self.h11EventEntriesOffset + 0x0C))
                }
                if evCount > 1 {
                    let secondOffset = Self.h11EventEntriesOffset + 72
                    secondEventType = h11Data.u32(secondOffset + 0x00)
                    if secondEventType == 10 {
                        lastEventType = secondEventType
                        lastEventPayload = hex(h11Data.u64(secondOffset + 0x04))
                        lastEventStamp64 = hex(h11Data.u64(secondOffset + 0x0C))
                    } else {
                        secondEventMask = hex(h11Data.u64(secondOffset + 0x04))
                    }
                }
                if evCount > 2 {
                    let thirdOffset = Self.h11EventEntriesOffset + 2 * 72
                    thirdEventType = h11Data.u32(thirdOffset + 0x00)
                    if thirdEventType == 1 {
                        fourthEventType = thirdEventType
                        fourthEventMask = hex(h11Data.u64(thirdOffset + 0x04))
                    }
                }
            }
        case .submitG143DPreempt:
            gpuPowerState = sharedData.u32(9 * Self.pageSize + 0x10)
            if let h11Data, let h14Data, let h16Data, let h17Data {
                dagInitFlag = h11Data.u32(Self.h11RegionDDAGInitFlagOffset)
                taRingReadPointer = h11Data.u32(Self.h11TARingReadPtrOffset)
                taRingCachedWritePointer = h11Data.u32(Self.h11TARingCachedWritePtrOffset)
                taRingWritePointer = h11Data.u32(Self.h11TARingWritePtrOffset)
                taChannelReadPointer = h11Data.u32(Self.h11TAChannelOffset + 0x20)
                taChannelCachedWritePointer = h11Data.u32(Self.h11TAChannelOffset + 0x24)
                taChannelWritePointer = h11Data.u32(Self.h11TAChannelOffset + 0x28)
                workFWStamp32 = h11Data.u32(Self.h13WorkFWStamp32Offset)
                render3DRingReadPointer = h14Data.u32(Self.h14Render3DRingReadPtrOffset)
                render3DRingCachedWritePointer = h14Data.u32(Self.h14Render3DRingCachedWritePtrOffset)
                render3DRingWritePointer = h14Data.u32(Self.h14Render3DRingWritePtrOffset)
                render3DChannelReadPointer = h14Data.u32(Self.h14Render3DChannelOffset + 0x20)
                render3DChannelCachedWritePointer = h14Data.u32(Self.h14Render3DChannelOffset + 0x24)
                render3DChannelWritePointer = h14Data.u32(Self.h14Render3DChannelOffset + 0x28)
                render3DStamp64 = hex(h14Data.u64(Self.h14Render3DStamp64Offset))
                render3DFWStamp32 = h14Data.u32(Self.h14Render3DFWStamp32Offset)
                lowPriority3DRingReadPointer = h17Data.u32(Self.h19LoComputeRingReadPtrOffset)
                lowPriority3DRingWritePointer = h17Data.u32(Self.h19LoComputeRingWritePtrOffset)
                second3DChannelReadPointer = h16Data.u32(Self.h213D2ChannelOffset + 0x20)
                second3DFWStamp32 = h16Data.u32(Self.h213D2FWStamp32Offset)
                preemptResumeFlag = h17Data.u32(Self.h19PreemptResumeFlagOffset)
                preemptTimestampNonzero = h14Data.u64(Self.h14Render3DMicroOpOffset + 0x970) != 0
                preemptSavedState0 = hex(h17Data.u64(Self.h19PreemptResumeFlagOffset + 0x108))
                preemptSavedState1 = hex(h17Data.u64(Self.h19PreemptResumeFlagOffset + 0x110))
                eventRingReadPointer = h11Data.u32(Self.h11EventHeaderOffset)
                eventRingWritePointer = h11Data.u32(Self.h11EventHeaderOffset + 0x20)
                let evCount = eventRingWritePointer ?? 0
                if evCount > 0 {
                    eventType = h11Data.u32(Self.h11EventEntriesOffset + 0x00)
                    eventPayload = hex(h11Data.u64(Self.h11EventEntriesOffset + 0x04))
                    eventStamp64 = hex(h11Data.u64(Self.h11EventEntriesOffset + 0x0C))
                }
                if evCount >= 2 {
                    let lastRetireOffset = Self.h11EventEntriesOffset + Int(evCount - 2) * 72
                    lastEventType = h11Data.u32(lastRetireOffset + 0x00)
                    lastEventPayload = hex(h11Data.u64(lastRetireOffset + 0x04))
                    lastEventStamp64 = hex(h11Data.u64(lastRetireOffset + 0x0C))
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
                      secondEventMask: secondEventMask,
                      render3DRingReadPointer: render3DRingReadPointer,
                      render3DRingCachedWritePointer: render3DRingCachedWritePointer,
                      render3DRingWritePointer: render3DRingWritePointer,
                      render3DChannelReadPointer: render3DChannelReadPointer,
                      render3DChannelCachedWritePointer: render3DChannelCachedWritePointer,
                      render3DChannelWritePointer: render3DChannelWritePointer,
                      render3DStamp64: render3DStamp64,
                      render3DFWStamp32: render3DFWStamp32,
                      thirdEventType: thirdEventType,
                      thirdEventPayload: thirdEventPayload,
                      thirdEventStamp64: thirdEventStamp64,
                      fourthEventType: fourthEventType,
                      fourthEventMask: fourthEventMask,
                      computeStamp64: computeStamp64,
                      computeFWStamp32: computeFWStamp32,
                      fifthEventType: fifthEventType,
                      fifthEventPayload: fifthEventPayload,
                      fifthEventStamp64: fifthEventStamp64,
                      sixthEventType: sixthEventType,
                      sixthEventMask: sixthEventMask,
                      secondComputeChannelReadPointer: secondComputeChannelReadPointer,
                      secondComputeStamp64: secondComputeStamp64,
                      secondComputeFWStamp32: secondComputeFWStamp32,
                      faultReason: faultReason,
                      faultCount: faultCount,
                      faultChannelID: faultChannelID,
                      faultReportReason: faultReportReason,
                      faultEventStamp32: faultEventStamp32,
                      lastEventType: lastEventType,
                      lastEventPayload: lastEventPayload,
                      lastEventStamp64: lastEventStamp64,
                      lowPriorityComputeRingReadPointer: lowPriorityComputeRingReadPointer,
                      lowPriorityComputeRingWritePointer: lowPriorityComputeRingWritePointer,
                      preemptResumeFlag: preemptResumeFlag,
                      preemptTimestampNonzero: preemptTimestampNonzero,
                      nonMMUFaultValid: nonMMUFaultValid,
                      nonMMUFaultPipe: nonMMUFaultPipe,
                      queue1Index: queue1Index,
                      queue1DestroyedFlag: queue1DestroyedFlag,
                      queue1RegisteredSlots: queue1RegisteredSlots,
                      queue2Index: queue2Index,
                      queue2DestroyedFlag: queue2DestroyedFlag,
                      destroyedEventType: destroyedEventType,
                      destroyedEventPayload: destroyedEventPayload,
                      lowPriorityTARingReadPointer: lowPriorityTARingReadPointer,
                      lowPriorityTARingWritePointer: lowPriorityTARingWritePointer,
                      secondTAChannelReadPointer: secondTAChannelReadPointer,
                      secondTAFWStamp32: secondTAFWStamp32,
                      lowPriority3DRingReadPointer: lowPriority3DRingReadPointer,
                      lowPriority3DRingWritePointer: lowPriority3DRingWritePointer,
                      second3DChannelReadPointer: second3DChannelReadPointer,
                      second3DFWStamp32: second3DFWStamp32,
                      preemptSavedState0: preemptSavedState0,
                      preemptSavedState1: preemptSavedState1)
    }
}
