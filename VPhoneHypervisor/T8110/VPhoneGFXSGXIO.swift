import Foundation

// MARK: - G14P SGX Core Register Aperture

/// Strictly isolated observation model for the D16AP `sgx` (`gpu,t8110`) core
/// register aperture (`com.apple.AGXG14P` table at `0xfffffff007114e88`,
/// region index `17` / `0x11`: `sgx.base + 0x0`, `0x20000`).
///
/// Profiles:
/// - `.mmuFlush`: models only the 64-bit GPU MMU/TLB cache-invalidate command
///   register (`+0x18030`, 64-bit W) and completion status register (`+0x18038`,
///   64-bit R; bit 1 = busy -> `0` when complete), grounded in unmodified
///   `a000`/`b000` `DeviceControl` command `0x33` (`0x3b14`).
/// - `.powerUp`: models `.mmuFlush` plus the exact 92 unique 64-bit SGX Core
///   offsets empirically executed during unmodified `a000`/`b000`
///   `AGFAPowerHandlePowerUp` (`0x00cdc4`), `AGFACREInit` (`0x008f80`),
///   `0x022df4`, `0x024688`, and `0x02c828` (GPU IRQ enable mask `+0x10a08`).
/// - `.submitKick`: models `.powerUp` plus the exact 32-bit and 64-bit CDM
///   (Compute, opcode 11/12) and VDM (TA, opcode 5/6) hardware submission,
///   kick (`+0x10180` CDM_KICK, `+0x16850` VDM_KICK), fault/status, and GPU
///   IRQ status/ACK registers (`+0x10a10/+0x10a18`, `+0x10ad0/+0x10ad8`,
///   `+0x10a40/+0x10a48`).
/// - `.submit3D`: models `.submitKick` plus the exact 32-bit and 64-bit ISP/3D
///   (Render 3D, opcode 7/8) hardware submission, kick (`+0x10040` ISP_KICK),
///   completion status (`+0x16038`), TA/3D sync reads (`+0x16830`/`+0x16838`),
///   and GPU IRQ bit 10 status/ACK registers (`+0x10aa0/+0x10aa8`).
/// - `.submitG14`: models `.submit3D` plus the 2 empirically hit 64-bit
///   write-only attachment cache-range descriptor registers (`+0x17040` start,
///   `+0x17048` end/release) programmed by `Start3D` (`0x284ac`) and cleared by
///   `Finish3D` (`0x28768`) when a live 3D color attachment is bound.
/// - `.submitG14Fault`: models `.submitG14` plus the exact empirically hit GPU
///   fault-recovery and power-down registers (`+0x1048` cycle counter R64,
///   `+0x1108` active counter R64, `+0x11f8` power-down fence R64, `+0x17030`
///   MMU page-fault info R64, `+0x100e0/+0x100e8/+0x100f0` slot-select R32,
///   and `+0x10200` CDM context RW32) grounded in unmodified `a000`/`b000`
///   `AGFARecoverFromFault` (`0x006b04..0x006f5c`), `AGFAPowerHandlePowerDown`
///   (`0x00c870`), and P-state down (`0x021544..0x021548`).
/// - `.submitG14Preempt`: models `.submitG14` plus the empirically hit hardware
///   preemption, state-save, and resume registers across all three pipes:
///   - CDM: `+0x10088` (`CDM_PREEMPT`, W32), `+0x10188` (`CDM_RESUME_KICK`, W32),
///     and preempted-slot bit 1 on `+0x1a450` (`CDM_CS_STATUS`).
///   - TA/VDM: `+0x16850` (`VDM_KICK`, RW32 probe/resume=5), `+0x168b0`
///     (`VDM_PREEMPT`, W32), `+0x16918` (`VDM_RESUME_SCENE`, W64), `+0x16950`/
///     `+0x16958` (RW64 state save/restore), and preempted-slot bit 1 on
///     `+0x168b8` (`VDM_STATUS`).
///   - 3D/ISP: `+0x10040` (`ISP_KICK`, RW32 probe), `+0x16020` (`ISP_PREEMPT`,
///     W32), `+0x16908`/`+0x168d8` (RO64 state save), `+0x10038` (RW32 resume
///     flag RMW), and bit 0 = 0 on `+0x16038` (`ISP_STATUS`).
/// - `.submitG14NonMMUFault`: models `.submitG14Fault` plus the 4 empirically
///   hit 64-bit non-MMU GPU fault control/info registers (`+0x11100`,
///   `+0x11120`, `+0x11140` RW64 programmed by `AGFACREInit` `0x95bc..0x9868`,
///   and `+0x11108` RO64 read by `AGFARecoverFromFault` `0x6bf0` when
///   `HardwareDataA[+0x1024] == 2` and GPU IRQ bit 34 `0x4_0000_0000` is raised).
///
/// Rejects all unmodeled offsets, wrong widths, unaligned addresses, and
/// disallowed access directions.
struct VPhoneGFXSGXIO {
    enum Profile: Equatable {
        case mmuFlush
        case powerUp
        case submitKick
        case submit3D
        case submitG14
        case submitG14Fault
        case submitG14Preempt
        case submitG14NonMMUFault
    }

    struct KickRecord: Equatable {
        let slot: UInt32
        let registers: [UInt64: UInt64]
    }

    struct Access: Encodable, Equatable {
        let offset: UInt64
        let width: UInt32
        let write: Bool
        let value: UInt64
    }

    struct KickSummary: Encodable, Equatable {
        let cdmKicks: Int
        let vdmKicks: Int
        let render3DKicks: Int?
        let gpuIRQDeliveries: Int
        let pendingGPUIRQStatus: String
        let pendingCDMCompleteMask: String
        let pendingTACompleteMask: String
        let pending3DCompleteMask: String?
        let observedCDMSlots: [UInt32]?
        let maxConcurrentCDMSlots: Int?
        let maxConcurrentPipes: Int?
        let gpuFaultIRQDeliveries: Int?
        let cdmPreempts: Int?
        let cdmResumeKicks: Int?
        let vdmPreempts: Int?
        let vdmResumeKicks: Int?
        let render3DPreempts: Int?
        let render3DResumeKicks: Int?
        let gpuNonMMUFaultIRQDeliveries: Int?

        init(cdmKicks: Int, vdmKicks: Int, render3DKicks: Int? = nil,
             gpuIRQDeliveries: Int, pendingGPUIRQStatus: String,
             pendingCDMCompleteMask: String, pendingTACompleteMask: String,
             pending3DCompleteMask: String? = nil,
             observedCDMSlots: [UInt32]? = nil,
             maxConcurrentCDMSlots: Int? = nil,
             maxConcurrentPipes: Int? = nil,
             gpuFaultIRQDeliveries: Int? = nil,
             cdmPreempts: Int? = nil,
             cdmResumeKicks: Int? = nil,
             vdmPreempts: Int? = nil,
             vdmResumeKicks: Int? = nil,
             render3DPreempts: Int? = nil,
             render3DResumeKicks: Int? = nil,
             gpuNonMMUFaultIRQDeliveries: Int? = nil) {
            self.cdmKicks = cdmKicks
            self.vdmKicks = vdmKicks
            self.render3DKicks = render3DKicks
            self.gpuIRQDeliveries = gpuIRQDeliveries
            self.pendingGPUIRQStatus = pendingGPUIRQStatus
            self.pendingCDMCompleteMask = pendingCDMCompleteMask
            self.pendingTACompleteMask = pendingTACompleteMask
            self.pending3DCompleteMask = pending3DCompleteMask
            self.observedCDMSlots = observedCDMSlots
            self.maxConcurrentCDMSlots = maxConcurrentCDMSlots
            self.maxConcurrentPipes = maxConcurrentPipes
            self.gpuFaultIRQDeliveries = gpuFaultIRQDeliveries
            self.cdmPreempts = cdmPreempts
            self.cdmResumeKicks = cdmResumeKicks
            self.vdmPreempts = vdmPreempts
            self.vdmResumeKicks = vdmResumeKicks
            self.render3DPreempts = render3DPreempts
            self.render3DResumeKicks = render3DResumeKicks
            self.gpuNonMMUFaultIRQDeliveries = gpuNonMMUFaultIRQDeliveries
        }
    }

    static let apertureSize: UInt64 = 0x2_0000
    static let gpuCycleCounterOffset: UInt64 = 0x1048
    static let gpuActiveCounterOffset: UInt64 = 0x1108
    static let powerDownFenceOffset: UInt64 = 0x11F8
    static let mmuFlushCommandOffset: UInt64 = 0x1_8030
    static let mmuFlushStatusOffset: UInt64 = 0x1_8038
    static let uscExecBaseTAOffset: UInt64 = 0x1_0060
    static let uscExecBase3DOffset: UInt64 = 0x1_0068
    static let uscExecBaseCDMOffset: UInt64 = 0x1_0070
    static let cdmPreemptOffset: UInt64 = 0x1_0088
    static let render3DTilesOffset: UInt64 = 0x1_00D8
    static let render3DSlotSelectOffset: UInt64 = 0x1_00E0
    static let taSlotSelectOffset: UInt64 = 0x1_00E8
    static let cdmSlotSelectOffset: UInt64 = 0x1_00F0
    static let taDimensionsOffset: UInt64 = 0x1_0128
    static let taTilesOffset: UInt64 = 0x1_01B8
    static let cdmContextOffset: UInt64 = 0x1_0200
    static let ispControlOffset: UInt64 = 0x1_0038
    static let ispKickOffset: UInt64 = 0x1_0040
    static let cdmKickOffset: UInt64 = 0x1_0180
    static let cdmResumeKickOffset: UInt64 = 0x1_0188
    static let nonMMUFaultControlTAOffset: UInt64 = 0x1_1100
    static let nonMMUFaultInfoOffset: UInt64 = 0x1_1108
    static let nonMMUFaultControl3DOffset: UInt64 = 0x1_1120
    static let nonMMUFaultControlCDMOffset: UInt64 = 0x1_1140
    static let render3DDimensionsOffset: UInt64 = 0x1_5210
    static let ispPreemptOffset: UInt64 = 0x1_6020
    static let render3DStatusOffset: UInt64 = 0x1_6038
    static let tvbTilemapOffset: UInt64 = 0x1_6428
    static let vdmKickOffset: UInt64 = 0x1_6850
    static let vdmControlStreamBaseOffset: UInt64 = 0x1_6880
    static let vdmPreemptOffset: UInt64 = 0x1_68B0
    static let vdmStatusOffset: UInt64 = 0x1_68B8
    static let tvbSceneOffset: UInt64 = 0x1_68C0
    static let ispPreemptSave1Offset: UInt64 = 0x1_68D8
    static let ispPreemptSave0Offset: UInt64 = 0x1_6908
    static let vdmResumeSceneOffset: UInt64 = 0x1_6918
    static let vdmPreemptStateLoOffset: UInt64 = 0x1_6950
    static let vdmPreemptStateHiOffset: UInt64 = 0x1_6958
    static let ispPreemptSave0Token: UInt64 = 0x4832_3133_4400_0001
    static let ispPreemptSave1Token: UInt64 = 0x4832_3133_4400_0002
    static let mmuFaultInfoOffset: UInt64 = 0x1_7030
    static let attachmentRange0StartOffset: UInt64 = 0x1_7040
    static let attachmentRange0EndOffset: UInt64 = 0x1_7048
    static let cdmControlStreamStartOffset: UInt64 = 0x1_A420
    static let cdmStatusOffset: UInt64 = 0x1_A450
    static let gpuIRQStatusOffset: UInt64 = 0x1_0A10
    static let gpuIRQAckOffset: UInt64 = 0x1_0A18
    static let taCompleteStatusOffset: UInt64 = 0x1_0A40
    static let taCompleteAckOffset: UInt64 = 0x1_0A48
    static let render3DCompleteStatusOffset: UInt64 = 0x1_0AA0
    static let render3DCompleteAckOffset: UInt64 = 0x1_0AA8
    static let cdmCompleteStatusOffset: UInt64 = 0x1_0AD0
    static let cdmCompleteAckOffset: UInt64 = 0x1_0AD8
    static let gpuIRQBitTA: UInt64 = 0x0000_0004
    static let gpuIRQBit3D: UInt64 = 0x0000_0400
    static let gpuIRQBitCDM: UInt64 = 0x0002_0000
    static let gpuIRQBitNonMMUFault: UInt64 = 0x0000_0004_0000_0000
    static let gpuIRQBitFault: UInt64 = 0x0000_0008_0000_0000
    /// Grounded G14P MMU page-fault status word for CDM requestor `0xa2`
    /// (`a000 0x4d7cc[0xa2] == 0x8`, `b000 0x597cc[0xa2] == 0x8`, context 0, valid bit 0).
    static let mmuFaultInfoCDMRequestor: UInt64 = (0xA2 << 9) | 1
    /// Grounded G14P non-MMU fault status word for CDM pipe (`a000 0x4dbfc[5] == 2`,
    /// `b000 0x59bfc[5] == 2`, valid bit 0, `bits[4:2] = 5`).
    static let nonMMUFaultInfoCDM: UInt64 = (5 << 2) | 1

    /// Exact 84 unique 64-bit write-only SGX Core offsets grounded in
    /// `AGFACREInit`, `0x022df4`, `0x024688`, and `0x02c828`.
    static let powerUpWriteOnlyOffsets: Set<UInt64> = {
        var offsets: Set<UInt64> = [
            0x0_1118, 0x0_1130, 0x0_1138,
            0x0_4010, 0x0_4018, 0x0_40A0, 0x0_40A8,
            0x1_0010, 0x1_00E0, 0x1_00E8, 0x1_00F0,
            0x1_0198, 0x1_01A0, 0x1_01A8, 0x1_0218, 0x1_0A08,
            0x1_2000, 0x1_3000,
            0x1_4868, 0x1_4870, 0x1_4878,
            0x1_6858,
            0x1_7140, 0x1_7148, 0x1_7150, 0x1_7158, 0x1_7160,
            0x1_7168, 0x1_7170, 0x1_7178, 0x1_7180, 0x1_7188,
            0x1_7608, 0x1_7618, 0x1_7620, 0x1_7628, 0x1_7630,
            0x1_A1A0, 0x1_A1A8, 0x1_A1B0, 0x1_A1B8,
            0x1_C058,
        ]
        // Static context/ring configuration banks from a000 0x4d700 / 0x4d760 (21 × 8 B each).
        for off in stride(from: UInt64(0x1_2100), through: 0x1_21A0, by: 8) { offsets.insert(off) }
        for off in stride(from: UInt64(0x1_3100), through: 0x1_31A0, by: 8) { offsets.insert(off) }
        return offsets
    }()

    /// Exact 64-bit read-only SGX Core offset grounded in `AGFACREInit`.
    static let powerUpReadOnlyOffsets: Set<UInt64> = [
        0x1_3028,
    ]

    /// Exact 64-bit R/W SGX Core offsets grounded in `AGFACREInit` RMW sites.
    static let powerUpReadWriteOffsets: Set<UInt64> = [
        0x0_1900,
        0x1_0190,
        0x1_2020,
        0x1_5200,
        0x1_6068,
        0x1_6420,
        0x1_7028,
    ]

    /// Exact 48 unique 64-bit write-only SGX Core offsets empirically hit across
    /// scheduler (`0x13888`), `StartCompute` (opcode 11), `StartTA` (opcode 5),
    /// and post-completion counter sampling (`0x25498`).
    static let submitKickWriteOnly64Offsets: Set<UInt64> = [
        0x0_1928, 0x0_1930, 0x0_1938,
        0x0_40E0,
        0x1_0060, 0x1_0070, 0x1_0080,
        0x1_0100, 0x1_0108, 0x1_0110, 0x1_0118,
        0x1_0138, 0x1_0140, 0x1_0148, 0x1_0150, 0x1_0178,
        0x1_0240, 0x1_0248,
        0x1_1000,
        0x1_1800, 0x1_1808, 0x1_1840, 0x1_1848, 0x1_1860, 0x1_18E0, 0x1_1F80,
        0x1_2090, 0x1_2098,
        0x1_4820,
        0x1_6880, 0x1_6930, 0x1_6950, 0x1_6958,
        0x1_A420, 0x1_A440, 0x1_A458,
        0x1_A4D0, 0x1_A4D8, 0x1_A4E0, 0x1_A4E8,
        0x1_C050, 0x1_C060, 0x1_C0A0,
        0x1_C198, 0x1_C1A0, 0x1_C1A8, 0x1_C1B0, 0x1_C1B8,
    ]

    /// Exact 2 unique 64-bit read-only SGX Core offsets empirically hit in
    /// post-completion counter sampling (`0x254a0`) and fault status check (`0x1dd84`).
    static let submitKickReadOnly64Offsets: Set<UInt64> = [
        0x0_40E8,
        0x1_7638,
    ]

    /// Exact 64-bit R/W SGX Core offset grounded in `StartCompute` and `StartTA` RMW.
    static let submitKickReadWrite64Offsets: Set<UInt64> = [
        0x1_7610,
    ]

    /// Exact 32-bit write-only SGX Core offsets grounded in `StartCompute` and `StartTA`.
    static let submitKickWriteOnly32Offsets: Set<UInt64> = [
        0x1_0120, 0x1_0128, 0x1_0130, 0x1_0168, 0x1_0170, 0x1_01B0, 0x1_01B8,
        0x1_0200, 0x1_0208,
        0x1_1F70,
        0x1_6830,
        0x1_C068, 0x1_C070, 0x1_C080, 0x1_C0A8,
    ]

    /// Exact 32-bit read-only SGX Core offsets grounded in `FinishCompute` and `FinishTA`.
    static let submitKickReadOnly32Offsets: Set<UInt64> = [
        0x1_68B8, 0x1_6920, 0x1_A450,
    ]

    /// Exact 54 unique 64-bit write-only SGX Core offsets grounded in the
    /// scheduler 3D-active write (`0x138cc`) and `Start3D` (opcode 7, `0x14894..0x15f84`).
    static let submit3DWriteOnly64Offsets: Set<UInt64> = [
        0x0_1920,
        0x1_0008, 0x1_0018, 0x1_0038, 0x1_0068, 0x1_00A0, 0x1_00B8, 0x1_00C0,
        0x1_1820, 0x1_1828, 0x1_18A0,
        0x1_20A0,
        0x1_5020, 0x1_5048, 0x1_5068, 0x1_5070,
        0x1_5100, 0x1_5108,
        0x1_5210, 0x1_5220, 0x1_5228, 0x1_5230, 0x1_5238,
        0x1_5310, 0x1_5318, 0x1_5320, 0x1_5328, 0x1_5330, 0x1_5338, 0x1_5340, 0x1_5348, 0x1_5350,
        0x1_5368, 0x1_5370,
        0x1_53C0, 0x1_53C8, 0x1_53D0, 0x1_53D8,
        0x1_5400, 0x1_5408, 0x1_5410, 0x1_5418, 0x1_5420, 0x1_5428, 0x1_5430, 0x1_5438,
        0x1_6058, 0x1_6060, 0x1_6098,
        0x1_6428, 0x1_6430,
        0x1_68C0, 0x1_68D0, 0x1_6900,
    ]

    /// Exact 15 unique 32-bit write-only SGX Core offsets grounded in `Start3D` (opcode 7).
    static let submit3DWriteOnly32Offsets: Set<UInt64> = [
        0x1_0050, 0x1_00B0, 0x1_00D8, 0x1_0210,
        0x1_1F78,
        0x1_5130, 0x1_5138,
        0x1_5300, 0x1_5308, 0x1_5358, 0x1_5378, 0x1_5380,
        0x1_6090, 0x1_6450, 0x1_68F0,
    ]

    /// Exact 32-bit R/W SGX Core offsets grounded in `Start3D` (`+0x16838` W),
    /// `StartTA` (`+0x16830` W), and `Finish3D` (`+0x16838` R, `+0x16830` R).
    static let submit3DReadWrite32Offsets: Set<UInt64> = [
        0x1_6830, 0x1_6838,
    ]

    /// Exact 2 unique 64-bit write-only SGX Core offsets grounded in `Start3D`
    /// attachment programming (`0x284ac`: `+0x17040` start, `+0x17048` end) and
    /// `Finish3D` attachment release (`0x28768`: `+0x17048 = 0`).
    static let submitG14WriteOnly64Offsets: Set<UInt64> = [
        attachmentRange0StartOffset,
        attachmentRange0EndOffset,
    ]

    let base: UInt64
    let size: UInt64
    let profile: Profile
    let logLimit: Int
    private(set) var lastFlushCommand: UInt64?
    private(set) var cdmKickCount = 0
    private(set) var cdmPreemptCount = 0
    private(set) var cdmResumeKickCount = 0
    private(set) var vdmKickCount = 0
    private(set) var vdmPreemptCount = 0
    private(set) var vdmResumeKickCount = 0
    private(set) var render3DKickCount = 0
    private(set) var render3DPreemptCount = 0
    private(set) var render3DResumeKickCount = 0
    private(set) var lastCDMSlotMask: UInt64 = 1
    private(set) var lastVDMSlotMask: UInt64 = 1
    private(set) var last3DSlotMask: UInt64 = 1
    private(set) var cdmIRQDeliveredCount = 0
    private(set) var vdmIRQDeliveredCount = 0
    private(set) var render3DIRQDeliveredCount = 0
    private(set) var gpuFaultIRQDeliveredCount = 0
    private(set) var gpuNonMMUFaultIRQDeliveredCount = 0
    var gpuIRQDeliveredCount: Int {
        cdmIRQDeliveredCount + vdmIRQDeliveredCount + render3DIRQDeliveredCount + gpuFaultIRQDeliveredCount
    }
    private(set) var gpuIRQStatus: UInt64 = 0
    private(set) var cdmCompleteMask: UInt64 = 0
    private(set) var cdmPreemptedSlotMask: UInt64 = 0
    private(set) var taCompleteMask: UInt64 = 0
    private(set) var taPreemptedSlotMask: UInt64 = 0
    private(set) var render3DCompleteMask: UInt64 = 0
    private(set) var render3DPreemptedSlotMask: UInt64 = 0
    private(set) var render3DStatus: UInt64 = 0
    private(set) var mmuFaultInfo: UInt64 = 0
    private(set) var nonMMUFaultInfo: UInt64 = 0
    private(set) var pendingCDMKicks = [KickRecord]()
    private(set) var pendingCDMPreemptSlots = [UInt32]()
    private(set) var pendingVDMKicks = [KickRecord]()
    private(set) var pendingVDMPreemptSlots = [UInt32]()
    private(set) var pending3DKicks = [KickRecord]()
    private(set) var pending3DPreemptSlots = [UInt32]()
    private(set) var observedCDMSlots = [UInt32]()
    private(set) var maxConcurrentCDMSlots = 0
    private(set) var maxConcurrentPipes = 0
    private(set) var registers = [UInt64: UInt64]()
    private(set) var log = [Access]()

    var hasPendingGPUIRQ: Bool { gpuIRQStatus != 0 }
    var hasPendingCDMKick: Bool { !pendingCDMKicks.isEmpty }
    var hasPendingVDMKick: Bool { !pendingVDMKicks.isEmpty }
    var hasPending3DKick: Bool { !pending3DKicks.isEmpty }
    var hasPendingPreempt: Bool {
        !pendingCDMPreemptSlots.isEmpty || !pendingVDMPreemptSlots.isEmpty || !pending3DPreemptSlots.isEmpty
    }
    var hasPendingKick: Bool { hasPendingCDMKick || hasPendingVDMKick || hasPending3DKick }

    private var isSubmitNonMMUFaultProfile: Bool { profile == .submitG14NonMMUFault }
    private var isSubmitFaultProfile: Bool { profile == .submitG14Fault || isSubmitNonMMUFaultProfile }
    private var isSubmitPreemptProfile: Bool { profile == .submitG14Preempt }
    private var isSubmitG14Profile: Bool { profile == .submitG14 || isSubmitPreemptProfile || isSubmitFaultProfile }
    private var isSubmit3DProfile: Bool { profile == .submit3D || isSubmitG14Profile }
    private var isSubmitProfile: Bool { profile == .submitKick || isSubmit3DProfile }

    var kickSummary: KickSummary? {
        guard isSubmitProfile else { return nil }
        func hex(_ value: UInt64) -> String { "0x" + String(value, radix: 16) }
        let includeExtended = observedCDMSlots.count > 1 || maxConcurrentPipes > 1 ||
            gpuFaultIRQDeliveredCount > 0 || isSubmitFaultProfile || isSubmitPreemptProfile
        let includeCDMPreempt = (isSubmitPreemptProfile && vdmPreemptCount == 0 && render3DPreemptCount == 0) ||
            cdmPreemptCount > 0 || cdmResumeKickCount > 0
        let includeVDMPreempt = vdmPreemptCount > 0 || vdmResumeKickCount > 0
        let include3DPreempt = render3DPreemptCount > 0 || render3DResumeKickCount > 0
        let includeNonMMU = isSubmitNonMMUFaultProfile || gpuNonMMUFaultIRQDeliveredCount > 0
        return KickSummary(cdmKicks: cdmKickCount,
                           vdmKicks: vdmKickCount,
                           render3DKicks: isSubmit3DProfile ? render3DKickCount : nil,
                           gpuIRQDeliveries: gpuIRQDeliveredCount,
                           pendingGPUIRQStatus: hex(gpuIRQStatus),
                           pendingCDMCompleteMask: hex(cdmCompleteMask),
                           pendingTACompleteMask: hex(taCompleteMask),
                           pending3DCompleteMask: isSubmit3DProfile ? hex(render3DCompleteMask) : nil,
                           observedCDMSlots: includeExtended ? observedCDMSlots : nil,
                           maxConcurrentCDMSlots: includeExtended ? maxConcurrentCDMSlots : nil,
                           maxConcurrentPipes: includeExtended ? maxConcurrentPipes : nil,
                           gpuFaultIRQDeliveries: includeExtended ? gpuFaultIRQDeliveredCount : nil,
                           cdmPreempts: includeCDMPreempt ? cdmPreemptCount : nil,
                           cdmResumeKicks: includeCDMPreempt ? cdmResumeKickCount : nil,
                           vdmPreempts: includeVDMPreempt ? vdmPreemptCount : nil,
                           vdmResumeKicks: includeVDMPreempt ? vdmResumeKickCount : nil,
                           render3DPreempts: include3DPreempt ? render3DPreemptCount : nil,
                           render3DResumeKicks: include3DPreempt ? render3DResumeKickCount : nil,
                           gpuNonMMUFaultIRQDeliveries: includeNonMMU ? gpuNonMMUFaultIRQDeliveredCount : nil)
    }

    init(sgx: VPhoneD16Device?, profile: Profile, logLimit customLogLimit: Int? = nil) throws {
        let page = UInt64(VPhoneDeviceRAM.pageSize)
        let limit: UInt64 = 1 << 36
        guard let sgx, sgx.compatible == "gpu,t8110",
              sgx.base.isMultiple(of: page), sgx.size >= Self.apertureSize,
              sgx.base < limit, sgx.size <= limit - sgx.base else {
            throw VPhoneT8110Error("Unsupported D16AP SGX core register aperture")
        }
        base = sgx.base
        size = Self.apertureSize
        self.profile = profile
        let defaultLimit: Int = switch profile {
        case .mmuFlush: 64
        case .powerUp: 256
        case .submitKick: 512
        case .submit3D, .submitG14, .submitG14Preempt: 1024
        case .submitG14Fault, .submitG14NonMMUFault: 2048
        }
        logLimit = customLogLimit ?? defaultLimit
    }

    mutating func takePendingCDMKicks() -> [KickRecord] {
        let kicks = pendingCDMKicks
        pendingCDMKicks.removeAll(keepingCapacity: true)
        return kicks
    }

    mutating func takePendingCDMPreemptSlots() -> [UInt32] {
        let slots = pendingCDMPreemptSlots
        pendingCDMPreemptSlots.removeAll(keepingCapacity: true)
        return slots
    }

    mutating func takePendingVDMPreemptSlots() -> [UInt32] {
        let slots = pendingVDMPreemptSlots
        pendingVDMPreemptSlots.removeAll(keepingCapacity: true)
        return slots
    }

    mutating func takePendingVDMKicks() -> [KickRecord] {
        let kicks = pendingVDMKicks
        pendingVDMKicks.removeAll(keepingCapacity: true)
        return kicks
    }

    mutating func takePending3DPreemptSlots() -> [UInt32] {
        let slots = pending3DPreemptSlots
        pending3DPreemptSlots.removeAll(keepingCapacity: true)
        return slots
    }

    mutating func takePending3DKicks() -> [KickRecord] {
        let kicks = pending3DKicks
        pending3DKicks.removeAll(keepingCapacity: true)
        return kicks
    }

    private mutating func updateConcurrencyHighWater() {
        if pendingCDMKicks.count > maxConcurrentCDMSlots {
            maxConcurrentCDMSlots = pendingCDMKicks.count
        }
        let activePipes = (pendingCDMKicks.isEmpty ? 0 : 1) +
            (pendingVDMKicks.isEmpty ? 0 : 1) +
            (pending3DKicks.isEmpty ? 0 : 1)
        if activePipes > maxConcurrentPipes {
            maxConcurrentPipes = activePipes
        }
    }

    mutating func raiseCDMCompletionIRQ(slotMask: UInt64? = nil) {
        let mask = slotMask ?? lastCDMSlotMask
        guard isSubmitProfile, mask != 0 else { return }
        gpuIRQStatus |= Self.gpuIRQBitCDM
        cdmCompleteMask |= mask
        cdmIRQDeliveredCount += 1
    }

    mutating func raiseTACompletionIRQ(slotMask: UInt64? = nil) {
        let mask = slotMask ?? lastVDMSlotMask
        guard isSubmitProfile, mask != 0 else { return }
        gpuIRQStatus |= Self.gpuIRQBitTA
        taCompleteMask |= mask
        vdmIRQDeliveredCount += 1
    }

    mutating func raise3DCompletionIRQ(slotMask: UInt64? = nil) {
        let mask = slotMask ?? last3DSlotMask
        guard isSubmit3DProfile, mask != 0 else { return }
        gpuIRQStatus |= Self.gpuIRQBit3D
        render3DCompleteMask |= mask
        render3DStatus = 1
        render3DIRQDeliveredCount += 1
    }

    mutating func raiseCDMPreemptCompletionIRQ(slotMask: UInt64) {
        guard isSubmitPreemptProfile, slotMask != 0 else { return }
        cdmPreemptedSlotMask |= slotMask
        gpuIRQStatus |= Self.gpuIRQBitCDM
        cdmCompleteMask |= slotMask
        cdmIRQDeliveredCount += 1
    }

    mutating func raiseTAPreemptCompletionIRQ(slotMask: UInt64) {
        guard isSubmitPreemptProfile, slotMask != 0 else { return }
        taPreemptedSlotMask |= slotMask
        gpuIRQStatus |= Self.gpuIRQBitTA
        taCompleteMask |= slotMask
        vdmIRQDeliveredCount += 1
    }

    mutating func raise3DPreemptCompletionIRQ(slotMask: UInt64) {
        guard isSubmitPreemptProfile, slotMask != 0 else { return }
        render3DPreemptedSlotMask |= slotMask
        render3DStatus = 0
        gpuIRQStatus |= Self.gpuIRQBit3D
        render3DCompleteMask |= slotMask
        render3DIRQDeliveredCount += 1
    }

    mutating func raiseGPUFaultIRQ(mmuFaultInfo: UInt64) {
        guard isSubmitProfile else { return }
        self.mmuFaultInfo = mmuFaultInfo
        gpuIRQStatus |= Self.gpuIRQBitFault
        gpuFaultIRQDeliveredCount += 1
    }

    mutating func raiseNonMMUGPUFaultIRQ(faultInfo: UInt64) {
        guard isSubmitProfile else { return }
        nonMMUFaultInfo = faultInfo
        gpuIRQStatus |= Self.gpuIRQBitNonMMUFault
        gpuFaultIRQDeliveredCount += 1
        gpuNonMMUFaultIRQDeliveredCount += 1
    }

    mutating func access(ipa: UInt64, width: UInt32, write: UInt64?) -> UInt64? {
        guard log.count < logLimit, ipa >= base else { return nil }
        let isSubmit = isSubmitProfile
        let is3D = isSubmit3DProfile
        if width == 4 {
            guard isSubmit, ipa - base <= size - 4, ipa.isMultiple(of: 4) else { return nil }
            let offset = ipa - base
            if offset == Self.cdmKickOffset {
                guard let write else { return nil }
                let value = write & 0xFFFF_FFFF
                let slot = (registers[Self.cdmSlotSelectOffset] ?? 0) & 63
                lastCDMSlotMask = UInt64(1) << slot
                cdmPreemptedSlotMask &= ~lastCDMSlotMask
                cdmKickCount += 1
                registers[offset] = value
                observedCDMSlots.append(UInt32(slot))
                pendingCDMKicks.append(KickRecord(slot: UInt32(slot), registers: registers))
                updateConcurrencyHighWater()
                log.append(.init(offset: offset, width: width, write: true, value: value))
                return value
            }
            if isSubmitPreemptProfile, offset == Self.cdmPreemptOffset {
                guard let write else { return nil }
                let value = write & 0xFFFF_FFFF
                let slot = UInt32((registers[Self.cdmSlotSelectOffset] ?? 0) & 63)
                cdmPreemptCount += 1
                registers[offset] = value
                pendingCDMKicks.removeAll(where: { $0.slot == slot })
                pendingCDMPreemptSlots.append(slot)
                log.append(.init(offset: offset, width: width, write: true, value: value))
                return value
            }
            if isSubmitPreemptProfile, offset == Self.cdmResumeKickOffset {
                guard let write else { return nil }
                let value = write & 0xFFFF_FFFF
                let slot = (registers[Self.cdmSlotSelectOffset] ?? 0) & 63
                lastCDMSlotMask = UInt64(1) << slot
                cdmPreemptedSlotMask &= ~lastCDMSlotMask
                cdmKickCount += 1
                cdmResumeKickCount += 1
                registers[offset] = value
                observedCDMSlots.append(UInt32(slot))
                pendingCDMKicks.append(KickRecord(slot: UInt32(slot), registers: registers))
                updateConcurrencyHighWater()
                log.append(.init(offset: offset, width: width, write: true, value: value))
                return value
            }
            if offset == Self.vdmKickOffset {
                let slot = (registers[Self.taSlotSelectOffset] ?? 0) & 63
                guard let write else {
                    guard isSubmitPreemptProfile else { return nil }
                    let active = pendingVDMKicks.contains(where: { $0.slot == UInt32(slot) })
                    let value: UInt64 = active ? 0x1_0000 : 0
                    log.append(.init(offset: offset, width: width, write: false, value: value))
                    return value
                }
                let value = write & 0xFFFF_FFFF
                if isSubmitPreemptProfile, value == 2 {
                    registers[offset] = value
                    log.append(.init(offset: offset, width: width, write: true, value: value))
                    return value
                }
                lastVDMSlotMask = UInt64(1) << slot
                taPreemptedSlotMask &= ~lastVDMSlotMask
                vdmKickCount += 1
                if isSubmitPreemptProfile, value == 5 {
                    vdmResumeKickCount += 1
                }
                registers[offset] = value
                pendingVDMKicks.append(KickRecord(slot: UInt32(slot), registers: registers))
                updateConcurrencyHighWater()
                log.append(.init(offset: offset, width: width, write: true, value: value))
                return value
            }
            if isSubmitPreemptProfile, offset == Self.vdmPreemptOffset {
                guard let write else { return nil }
                let value = write & 0xFFFF_FFFF
                let slot = UInt32((registers[Self.taSlotSelectOffset] ?? 0) & 63)
                vdmPreemptCount += 1
                registers[offset] = value
                pendingVDMKicks.removeAll(where: { $0.slot == slot })
                pendingVDMPreemptSlots.append(slot)
                log.append(.init(offset: offset, width: width, write: true, value: value))
                return value
            }
            if is3D, offset == Self.ispKickOffset {
                let slot = (registers[Self.render3DSlotSelectOffset] ?? 0) & 63
                guard let write else {
                    guard isSubmitPreemptProfile else { return nil }
                    let active = pending3DKicks.contains(where: { $0.slot == UInt32(slot) })
                    let value: UInt64 = active ? 0x2_0000 : 0
                    log.append(.init(offset: offset, width: width, write: false, value: value))
                    return value
                }
                let value = write & 0xFFFF_FFFF
                if isSubmitPreemptProfile, value == 2 {
                    registers[offset] = value
                    log.append(.init(offset: offset, width: width, write: true, value: value))
                    return value
                }
                last3DSlotMask = UInt64(1) << slot
                render3DPreemptedSlotMask &= ~last3DSlotMask
                render3DKickCount += 1
                if isSubmitPreemptProfile, ((registers[Self.ispControlOffset] ?? 0) & 0x10) != 0 {
                    render3DResumeKickCount += 1
                }
                render3DStatus = 0
                registers[offset] = value
                pending3DKicks.append(KickRecord(slot: UInt32(slot), registers: registers))
                updateConcurrencyHighWater()
                log.append(.init(offset: offset, width: width, write: true, value: value))
                return value
            }
            if isSubmitPreemptProfile, offset == Self.ispPreemptOffset {
                guard let write else { return nil }
                let value = write & 0xFFFF_FFFF
                let slot = UInt32((registers[Self.render3DSlotSelectOffset] ?? 0) & 63)
                render3DPreemptCount += 1
                registers[offset] = value
                pending3DKicks.removeAll(where: { $0.slot == slot })
                pending3DPreemptSlots.append(slot)
                log.append(.init(offset: offset, width: width, write: true, value: value))
                return value
            }
            if isSubmitPreemptProfile, offset == Self.ispControlOffset {
                let value: UInt64
                if let write {
                    value = write & 0xFFFF_FFFF
                    registers[offset] = ((registers[offset] ?? 0) & 0xFFFF_FFFF_0000_0000) | value
                } else {
                    value = (registers[offset] ?? 0) & 0xFFFF_FFFF
                }
                log.append(.init(offset: offset, width: width, write: write != nil, value: value))
                return value
            }
            if isSubmitFaultProfile,
               offset == Self.cdmContextOffset ||
               offset == Self.render3DSlotSelectOffset ||
               offset == Self.taSlotSelectOffset ||
               offset == Self.cdmSlotSelectOffset {
                let value: UInt64
                if let write {
                    guard offset == Self.cdmContextOffset else { return nil }
                    value = write & 0xFFFF_FFFF
                    registers[offset] = value
                } else {
                    value = (registers[offset] ?? 0) & 0xFFFF_FFFF
                }
                log.append(.init(offset: offset, width: width, write: write != nil, value: value))
                return value
            }
            if is3D, Self.submit3DReadWrite32Offsets.contains(offset) {
                let value: UInt64
                if let write {
                    value = write & 0xFFFF_FFFF
                    registers[offset] = value
                } else {
                    value = (registers[offset] ?? 0) & 0xFFFF_FFFF
                }
                log.append(.init(offset: offset, width: width, write: write != nil, value: value))
                return value
            }
            if Self.submitKickWriteOnly32Offsets.contains(offset) ||
                (is3D && Self.submit3DWriteOnly32Offsets.contains(offset)) {
                guard let write else { return nil }
                let value = write & 0xFFFF_FFFF
                registers[offset] = value
                log.append(.init(offset: offset, width: width, write: true, value: value))
                return value
            }
            if Self.submitKickReadOnly32Offsets.contains(offset) {
                guard write == nil else { return nil }
                let value: UInt64
                if isSubmitPreemptProfile, offset == Self.cdmStatusOffset {
                    let slot = (registers[Self.cdmSlotSelectOffset] ?? 0) & 63
                    let preempted = (cdmPreemptedSlotMask & (UInt64(1) << slot)) != 0
                    value = preempted ? 2 : ((registers[offset] ?? 0) & 0xFFFF_FFFF)
                } else if isSubmitPreemptProfile, offset == Self.vdmStatusOffset {
                    let slot = (registers[Self.taSlotSelectOffset] ?? 0) & 63
                    let preempted = (taPreemptedSlotMask & (UInt64(1) << slot)) != 0
                    value = preempted ? 2 : ((registers[offset] ?? 0) & 0xFFFF_FFFF)
                } else {
                    value = (registers[offset] ?? 0) & 0xFFFF_FFFF
                }
                log.append(.init(offset: offset, width: width, write: false, value: value))
                return value
            }
            return nil
        }
        guard width == 8, ipa - base <= size - 8, ipa.isMultiple(of: 8) else { return nil }
        let offset = ipa - base
        switch offset {
        case Self.mmuFlushCommandOffset:
            guard let write else { return nil }
            lastFlushCommand = write
            registers[offset] = write
            log.append(.init(offset: offset, width: width, write: true, value: write))
            return write
        case Self.mmuFlushStatusOffset:
            guard write == nil else { return nil }
            let status: UInt64 = 0
            log.append(.init(offset: offset, width: width, write: false, value: status))
            return status
        default:
            break
        }
        guard profile == .powerUp || isSubmit else { return nil }
        if Self.powerUpWriteOnlyOffsets.contains(offset) {
            guard let write else { return nil }
            registers[offset] = write
            log.append(.init(offset: offset, width: width, write: true, value: write))
            return write
        }
        if Self.powerUpReadOnlyOffsets.contains(offset) {
            guard write == nil else { return nil }
            let value = registers[offset] ?? 0
            log.append(.init(offset: offset, width: width, write: false, value: value))
            return value
        }
        if Self.powerUpReadWriteOffsets.contains(offset) {
            let value: UInt64
            if let write {
                registers[offset] = write
                value = write
            } else {
                value = registers[offset] ?? 0
            }
            log.append(.init(offset: offset, width: width, write: write != nil, value: value))
            return value
        }
        guard isSubmit else { return nil }
        switch offset {
        case Self.gpuIRQStatusOffset:
            guard write == nil else { return nil }
            let value = gpuIRQStatus
            log.append(.init(offset: offset, width: width, write: false, value: value))
            return value
        case Self.gpuIRQAckOffset:
            guard let write else { return nil }
            gpuIRQStatus &= ~write
            log.append(.init(offset: offset, width: width, write: true, value: write))
            return write
        case Self.cdmCompleteStatusOffset:
            guard write == nil else { return nil }
            let value = cdmCompleteMask
            log.append(.init(offset: offset, width: width, write: false, value: value))
            return value
        case Self.cdmCompleteAckOffset:
            guard let write else { return nil }
            cdmCompleteMask &= ~write
            log.append(.init(offset: offset, width: width, write: true, value: write))
            return write
        case Self.taCompleteStatusOffset:
            guard write == nil else { return nil }
            let value = taCompleteMask
            log.append(.init(offset: offset, width: width, write: false, value: value))
            return value
        case Self.taCompleteAckOffset:
            guard let write else { return nil }
            taCompleteMask &= ~write
            log.append(.init(offset: offset, width: width, write: true, value: write))
            return write
        case Self.render3DCompleteStatusOffset where is3D:
            guard write == nil else { return nil }
            let value = render3DCompleteMask
            log.append(.init(offset: offset, width: width, write: false, value: value))
            return value
        case Self.render3DCompleteAckOffset where is3D:
            guard let write else { return nil }
            render3DCompleteMask &= ~write
            log.append(.init(offset: offset, width: width, write: true, value: write))
            return write
        case Self.render3DStatusOffset where is3D:
            guard write == nil else { return nil }
            let value = render3DStatus
            log.append(.init(offset: offset, width: width, write: false, value: value))
            return value
        case Self.vdmResumeSceneOffset where isSubmitPreemptProfile:
            guard let write else { return nil }
            registers[offset] = write
            log.append(.init(offset: offset, width: width, write: true, value: write))
            return write
        case Self.vdmPreemptStateLoOffset where isSubmitPreemptProfile,
             Self.vdmPreemptStateHiOffset where isSubmitPreemptProfile:
            let value: UInt64
            if let write {
                registers[offset] = write
                value = write
            } else {
                value = registers[offset] ?? 0
            }
            log.append(.init(offset: offset, width: width, write: write != nil, value: value))
            return value
        case Self.ispPreemptSave0Offset where isSubmitPreemptProfile:
            guard write == nil else { return nil }
            let value = Self.ispPreemptSave0Token
            log.append(.init(offset: offset, width: width, write: false, value: value))
            return value
        case Self.ispPreemptSave1Offset where isSubmitPreemptProfile:
            guard write == nil else { return nil }
            let value = Self.ispPreemptSave1Token
            log.append(.init(offset: offset, width: width, write: false, value: value))
            return value
        case Self.mmuFaultInfoOffset where isSubmitFaultProfile:
            guard write == nil else { return nil }
            let value = mmuFaultInfo
            log.append(.init(offset: offset, width: width, write: false, value: value))
            return value
        case Self.nonMMUFaultInfoOffset where isSubmitNonMMUFaultProfile:
            guard write == nil else { return nil }
            let value = nonMMUFaultInfo
            log.append(.init(offset: offset, width: width, write: false, value: value))
            return value
        case Self.nonMMUFaultControlTAOffset where isSubmitNonMMUFaultProfile,
             Self.nonMMUFaultControl3DOffset where isSubmitNonMMUFaultProfile,
             Self.nonMMUFaultControlCDMOffset where isSubmitNonMMUFaultProfile:
            let value: UInt64
            if let write {
                registers[offset] = write
                value = write
            } else {
                value = registers[offset] ?? 0
            }
            log.append(.init(offset: offset, width: width, write: write != nil, value: value))
            return value
        case Self.powerDownFenceOffset where isSubmitFaultProfile,
             Self.gpuCycleCounterOffset where isSubmitFaultProfile,
             Self.gpuActiveCounterOffset where isSubmitFaultProfile:
            guard write == nil else { return nil }
            let value: UInt64 = 0
            log.append(.init(offset: offset, width: width, write: false, value: value))
            return value
        default:
            break
        }
        if Self.submitKickWriteOnly64Offsets.contains(offset) ||
            (is3D && Self.submit3DWriteOnly64Offsets.contains(offset)) ||
            (isSubmitG14Profile && Self.submitG14WriteOnly64Offsets.contains(offset)) {
            guard let write else { return nil }
            registers[offset] = write
            log.append(.init(offset: offset, width: width, write: true, value: write))
            return write
        }
        if Self.submitKickReadOnly64Offsets.contains(offset) {
            guard write == nil else { return nil }
            let value = registers[offset] ?? 0
            log.append(.init(offset: offset, width: width, write: false, value: value))
            return value
        }
        if Self.submitKickReadWrite64Offsets.contains(offset) {
            let value: UInt64
            if let write {
                registers[offset] = write
                value = write
            } else {
                value = registers[offset] ?? 0
            }
            log.append(.init(offset: offset, width: width, write: write != nil, value: value))
            return value
        }
        return nil
    }
}
