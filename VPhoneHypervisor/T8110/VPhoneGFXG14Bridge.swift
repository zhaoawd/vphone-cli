import CryptoKit
import Foundation

// MARK: - Live AGX Firmware Kick to Host G14 Execution Bridge

/// Bridges unmodified D16AP AGX firmware hardware kicks (`CDM_KICK`, `VDM_KICK`,
/// `ISP_KICK`) to the host G14 command decoders (`VPhoneG14CDM`, `VPhoneG14VDM`)
/// and G14P AGX ISA compute/render executors over a real 3-level UAT-mapped
/// guest GPU address space (`VPhoneDeviceRAM` + `VPhoneDMA` + `VPhoneAGXCommandMemory`).
///
/// Every stream pointer, shader heap base, tile/dimension setting, and render
/// target cache-line range is read strictly from the SGX Core MMIO registers
/// programmed by unmodified `a000`/`b000` firmware before kick. Invalid streams
/// or mismatched hardware state reject cleanly and withhold the GPU completion IRQ.
final class VPhoneGFXG14Bridge {
    enum Workload: String, Equatable {
        case compute = "compute"
        case computeBadStream = "compute-bad-stream"
        case draw = "draw"
        case drawBadVDM = "draw-bad-vdm"
        case drawBadTarget = "draw-bad-target"
        case chain = "chain"
        case chainBlocked = "chain-blocked"
        case chainDCP = "chain-dcp"
        case concurrentPipes = "concurrent-pipes"
        case multiSlot = "multi-slot"
        case multiFrame = "multi-frame"
        case multiFrameDCPNoIRQ = "multi-frame-dcp-no-irq"
        case multiFrameDCP = "multi-frame-dcp"
        case multiFrameDCPLive = "multi-frame-dcp-live"
        case faultPage = "fault-page"
        case faultRecover = "fault-recover"
        case preemptTrap = "preempt-trap"
        case preemptResume = "preempt-resume"
        case nonMMUFaultTrap = "nonmmu-fault-trap"
        case nonMMUFaultRecover = "nonmmu-fault-recover"
        case queueLifecycle = "queue-lifecycle"
        case streamCycle = "stream-cycle"
        case streamCycleDCP = "stream-cycle-dcp"
        case streamLiveDCP = "stream-live-dcp"
        case streamWrap = "stream-wrap"
        case streamWrapDCP = "stream-wrap-dcp"
        case streamWrapLiveDCP = "stream-wrap-live-dcp"
        case taPreemptTrap = "ta-preempt-trap"
        case taPreemptResume = "ta-preempt-resume"
        case render3DPreemptTrap = "3d-preempt-trap"
        case render3DPreemptResume = "3d-preempt-resume"
        case hvSink = "hv-sink"
        case hvPowerReset = "hv-power-reset"
        case hvWorkers = "hv-workers"
        case hvWorkersReset = "hv-workers-reset"

        var isH23MultiprocessWorkers: Bool {
            self == .hvWorkers || self == .hvWorkersReset
        }

        var isH22RuntimeIntegration: Bool {
            self == .hvSink || self == .hvPowerReset || isH23MultiprocessWorkers
        }

        var isLongStreamMultiFrame: Bool {
            self == .streamWrap || self == .streamWrapDCP || self == .streamWrapLiveDCP
        }

        var isStreamMultiFrame: Bool {
            self == .streamCycle || self == .streamCycleDCP || self == .streamLiveDCP ||
                isLongStreamMultiFrame
        }

        var isDoubleBufferedMultiFrame: Bool {
            self == .multiFrameDCPNoIRQ || self == .multiFrameDCP || self == .multiFrameDCPLive ||
                isStreamMultiFrame || isH22RuntimeIntegration
        }

        var isMultiFrame: Bool {
            self == .multiFrame || isDoubleBufferedMultiFrame
        }

        var isH19: Bool {
            self == .preemptTrap || self == .preemptResume ||
                self == .nonMMUFaultTrap || self == .nonMMUFaultRecover ||
                self == .queueLifecycle
        }

        var isH21Preempt: Bool {
            self == .taPreemptTrap || self == .taPreemptResume ||
                self == .render3DPreemptTrap || self == .render3DPreemptResume
        }

        var mapsSecondaryOutputBuffer: Bool {
            isDoubleBufferedMultiFrame || self == .render3DPreemptTrap || self == .render3DPreemptResume
        }
    }

    enum KickOutcome: Equatable {
        case completed
        case rejected
        case pageFault(mmuFaultInfo: UInt64, faultVA: UInt64)
        case nonMMUFault(faultInfo: UInt64, faultVA: UInt64)
    }

    struct DCPScanout: Encodable, Equatable {
        let dcpStop: String
        let dcpChangedTextPages: Int
        let afkPhase: String
        let swapEndResult: UInt32
        let planeWrites: Int
        let planeFirstAddress: String
        let planeSecondAddress: String
        let displayWidth: Int
        let displayHeight: Int
        let displayStride: Int
        let checkedBytes: Int
        let layerRect: [Int]
        let scanoutCornerPixelBGRA: String
        let scanoutCenterPixelBGRA: String
        let scanoutSHA256: String
        let bytesMatched: Bool
    }

    struct DCPFrameSwap: Encodable, Equatable {
        let frameIndex: Int
        let swapID: UInt32
        let sequence: UInt16
        let agxRenderTargetAddress: String
        let agxRenderSHA256: String
        let dcpBufferIndex: Int
        let dcpLayerAddress: String
        let planeProgrammed: Bool
        let planeWrites: Int?
        let planeFirstAddress: String?
        let planeSecondAddress: String?
        let swapEndResult: UInt32
        let checkedBytes: Int
        let scanoutCornerPixelBGRA: String
        let scanoutCenterPixelBGRA: String
        let scanoutSHA256: String
        let bytesMatched: Bool
        let presentedBeforeNextAGXDoorbell: Bool?
    }

    struct DCPMultiFrameScanout: Encodable, Equatable {
        let deliveryMode: String
        let dcpStop: String
        let dcpChangedTextPages: Int
        let afkPhase: String
        let afkSequence: UInt16
        let txCursor: Int
        let rxCursor: Int
        let afkTXWraps: Int?
        let afkRXWraps: Int?
        let displayIRQDelivered: Bool
        let displayIRQInput: String?
        let swapEndWord4: UInt32
        let swapEndWord36: UInt32
        let programmedPlanes: Int
        let displayWidth: Int
        let displayHeight: Int
        let displayStride: Int
        let layerRect: [Int]
        let totalCheckedBytes: Int
        let distinctScanoutFrames: Bool
        let swaps: [DCPFrameSwap]

        init(deliveryMode: String, dcpStop: String, dcpChangedTextPages: Int,
             afkPhase: String, afkSequence: UInt16, txCursor: Int, rxCursor: Int,
             afkTXWraps: Int? = nil, afkRXWraps: Int? = nil,
             displayIRQDelivered: Bool, displayIRQInput: String?,
             swapEndWord4: UInt32, swapEndWord36: UInt32, programmedPlanes: Int,
             displayWidth: Int, displayHeight: Int, displayStride: Int,
             layerRect: [Int], totalCheckedBytes: Int, distinctScanoutFrames: Bool,
             swaps: [DCPFrameSwap]) {
            self.deliveryMode = deliveryMode
            self.dcpStop = dcpStop
            self.dcpChangedTextPages = dcpChangedTextPages
            self.afkPhase = afkPhase
            self.afkSequence = afkSequence
            self.txCursor = txCursor
            self.rxCursor = rxCursor
            self.afkTXWraps = afkTXWraps
            self.afkRXWraps = afkRXWraps
            self.displayIRQDelivered = displayIRQDelivered
            self.displayIRQInput = displayIRQInput
            self.swapEndWord4 = swapEndWord4
            self.swapEndWord36 = swapEndWord36
            self.programmedPlanes = programmedPlanes
            self.displayWidth = displayWidth
            self.displayHeight = displayHeight
            self.displayStride = displayStride
            self.layerRect = layerRect
            self.totalCheckedBytes = totalCheckedBytes
            self.distinctScanoutFrames = distinctScanoutFrames
            self.swaps = swaps
        }
    }

    struct RenderedFrame: Equatable {
        let address: UInt64
        let bytes: Int
        let sha256: String
        let cornerPixelBGRA: UInt32
        let centerPixelBGRA: UInt32
        let pixels: Data
    }

    struct Report: Encodable, Equatable {
        let workload: String
        let status: String
        let rejectionStage: String?
        let rejectionReason: String?
        let cdmStreamBase: String?
        let cdmStreamLength: Int?
        let cdmShaderBase: String?
        let computeLaunches: Int?
        let computeBarriers: Int?
        let computeThreads: Int?
        let computeOutputAddress: String?
        let computeOutputBytes: Int?
        let computeOutputSHA256: String?
        let computeSampleOutputs: [Float]?
        let vdmStreamBase: String?
        let vdmStreamLength: Int?
        let taShaderBase: String?
        let taWidth: Int?
        let taHeight: Int?
        let taTiles: String?
        let render3DShaderBase: String?
        let render3DWidth: Int?
        let render3DHeight: Int?
        let render3DTiles: String?
        let renderTargetAddress: String?
        let renderTargetBytes: Int?
        let meshCount: Int?
        let triangleCount: Int?
        let nonzeroPixels: Int?
        let cornerPixelBGRA: String?
        let centerPixelBGRA: String?
        let renderOutputSHA256: String?
        let attachmentRangeReleased: Bool?
        let dcpScanout: DCPScanout?
        let computeDispatches: Int?
        let computeDispatchSHA256s: [String]?
        let vdmDispatches: Int?
        let vdmDispatchAddresses: [String]?
        let vdmDispatchSHA256s: [String]?
        let renderFrames: Int?
        let renderFrameSHA256s: [String]?
        let renderTargetAddresses: [String]?
        let faultedVA: String?
        let faultInterruptCount: Int?
        let dcpMultiFrameScanout: DCPMultiFrameScanout?
        let hvRuntimeIntegration: VPhoneT8110RuntimeCoordinator.Report?

        init(workload: String, status: String, rejectionStage: String?, rejectionReason: String?,
             cdmStreamBase: String?, cdmStreamLength: Int?, cdmShaderBase: String?,
             computeLaunches: Int?, computeBarriers: Int?, computeThreads: Int?,
             computeOutputAddress: String?, computeOutputBytes: Int?, computeOutputSHA256: String?,
             computeSampleOutputs: [Float]?, vdmStreamBase: String?, vdmStreamLength: Int?,
             taShaderBase: String?, taWidth: Int?, taHeight: Int?, taTiles: String?,
             render3DShaderBase: String?, render3DWidth: Int?, render3DHeight: Int?, render3DTiles: String?,
             renderTargetAddress: String?, renderTargetBytes: Int?, meshCount: Int?, triangleCount: Int?,
             nonzeroPixels: Int?, cornerPixelBGRA: String?, centerPixelBGRA: String?,
             renderOutputSHA256: String?, attachmentRangeReleased: Bool?, dcpScanout: DCPScanout?,
             computeDispatches: Int? = nil, computeDispatchSHA256s: [String]? = nil,
             vdmDispatches: Int? = nil, vdmDispatchAddresses: [String]? = nil,
             vdmDispatchSHA256s: [String]? = nil,
             renderFrames: Int? = nil, renderFrameSHA256s: [String]? = nil,
             renderTargetAddresses: [String]? = nil,
             faultedVA: String? = nil, faultInterruptCount: Int? = nil,
             dcpMultiFrameScanout: DCPMultiFrameScanout? = nil,
             hvRuntimeIntegration: VPhoneT8110RuntimeCoordinator.Report? = nil) {
            self.workload = workload
            self.status = status
            self.rejectionStage = rejectionStage
            self.rejectionReason = rejectionReason
            self.cdmStreamBase = cdmStreamBase
            self.cdmStreamLength = cdmStreamLength
            self.cdmShaderBase = cdmShaderBase
            self.computeLaunches = computeLaunches
            self.computeBarriers = computeBarriers
            self.computeThreads = computeThreads
            self.computeOutputAddress = computeOutputAddress
            self.computeOutputBytes = computeOutputBytes
            self.computeOutputSHA256 = computeOutputSHA256
            self.computeSampleOutputs = computeSampleOutputs
            self.vdmStreamBase = vdmStreamBase
            self.vdmStreamLength = vdmStreamLength
            self.taShaderBase = taShaderBase
            self.taWidth = taWidth
            self.taHeight = taHeight
            self.taTiles = taTiles
            self.render3DShaderBase = render3DShaderBase
            self.render3DWidth = render3DWidth
            self.render3DHeight = render3DHeight
            self.render3DTiles = render3DTiles
            self.renderTargetAddress = renderTargetAddress
            self.renderTargetBytes = renderTargetBytes
            self.meshCount = meshCount
            self.triangleCount = triangleCount
            self.nonzeroPixels = nonzeroPixels
            self.cornerPixelBGRA = cornerPixelBGRA
            self.centerPixelBGRA = centerPixelBGRA
            self.renderOutputSHA256 = renderOutputSHA256
            self.attachmentRangeReleased = attachmentRangeReleased
            self.dcpScanout = dcpScanout
            self.computeDispatches = computeDispatches
            self.computeDispatchSHA256s = computeDispatchSHA256s
            self.vdmDispatches = vdmDispatches
            self.vdmDispatchAddresses = vdmDispatchAddresses
            self.vdmDispatchSHA256s = vdmDispatchSHA256s
            self.renderFrames = renderFrames
            self.renderFrameSHA256s = renderFrameSHA256s
            self.renderTargetAddresses = renderTargetAddresses
            self.faultedVA = faultedVA
            self.faultInterruptCount = faultInterruptCount
            self.dcpMultiFrameScanout = dcpMultiFrameScanout
            self.hvRuntimeIntegration = hvRuntimeIntegration
        }

        func with(dcpScanout: DCPScanout? = nil,
                  dcpMultiFrameScanout: DCPMultiFrameScanout? = nil,
                  hvRuntimeIntegration: VPhoneT8110RuntimeCoordinator.Report? = nil) -> Report {
            Report(workload: workload, status: status,
                   rejectionStage: rejectionStage, rejectionReason: rejectionReason,
                   cdmStreamBase: cdmStreamBase, cdmStreamLength: cdmStreamLength,
                   cdmShaderBase: cdmShaderBase, computeLaunches: computeLaunches,
                   computeBarriers: computeBarriers, computeThreads: computeThreads,
                   computeOutputAddress: computeOutputAddress, computeOutputBytes: computeOutputBytes,
                   computeOutputSHA256: computeOutputSHA256, computeSampleOutputs: computeSampleOutputs,
                   vdmStreamBase: vdmStreamBase, vdmStreamLength: vdmStreamLength,
                   taShaderBase: taShaderBase, taWidth: taWidth,
                   taHeight: taHeight, taTiles: taTiles,
                   render3DShaderBase: render3DShaderBase, render3DWidth: render3DWidth,
                   render3DHeight: render3DHeight, render3DTiles: render3DTiles,
                   renderTargetAddress: renderTargetAddress, renderTargetBytes: renderTargetBytes,
                   meshCount: meshCount, triangleCount: triangleCount,
                   nonzeroPixels: nonzeroPixels, cornerPixelBGRA: cornerPixelBGRA,
                   centerPixelBGRA: centerPixelBGRA, renderOutputSHA256: renderOutputSHA256,
                   attachmentRangeReleased: attachmentRangeReleased,
                   dcpScanout: dcpScanout ?? self.dcpScanout,
                   computeDispatches: computeDispatches, computeDispatchSHA256s: computeDispatchSHA256s,
                   vdmDispatches: vdmDispatches, vdmDispatchAddresses: vdmDispatchAddresses,
                   vdmDispatchSHA256s: vdmDispatchSHA256s,
                   renderFrames: renderFrames, renderFrameSHA256s: renderFrameSHA256s,
                   renderTargetAddresses: renderTargetAddresses,
                   faultedVA: faultedVA, faultInterruptCount: faultInterruptCount,
                   dcpMultiFrameScanout: dcpMultiFrameScanout ?? self.dcpMultiFrameScanout,
                   hvRuntimeIntegration: hvRuntimeIntegration ?? self.hvRuntimeIntegration)
        }
    }

    // Guest GPU virtual addresses mapped in UAT context 1 (`0x1_0000_0000+`).
    static let gpuRAMBase: UInt64 = 0x8_1000_0000
    static let uatContext: UInt16 = 1
    static let shaderHeapVA: UInt64 = 0x0000_0001_0000_0000
    static let cdmStreamVA: UInt64 = 0x0000_0001_0000_4000
    static let vdmStreamVA: UInt64 = 0x0000_0001_0000_8000
    static let computeInputVA: UInt64 = 0x0000_0001_0000_C000
    static let outputBufferVA: UInt64 = 0x0000_0001_0001_0000
    static let vertexBufferVA: UInt64 = 0x0000_0001_0001_4000
    static let cdmStream2VA: UInt64 = 0x0000_0001_0001_8000
    /// Secondary RO VDM stream page reusing UAT context-1 `L3[6]` for H21 TA/3D
    /// cross-priority preemption workloads (no CDM stream runs on those workloads).
    static let vdmStream2VA: UInt64 = cdmStream2VA
    static let computeInput2VA: UInt64 = 0x0000_0001_0001_C000
    /// Secondary RW render target mapped exclusively at UAT context-1 `L3[8]`
    /// for H18 double-buffered multi-frame AGX -> DCP workloads so Frame 1
    /// (`outputBufferVA`) and Frame 2 (`outputBuffer2VA`) remain simultaneously
    /// resident in guest GPU memory without overwriting each other.
    static let outputBuffer2VA: UInt64 = 0x0000_0001_0002_0000
    /// Intentionally unmapped guest GPU virtual address used to trigger a genuine
    /// UAT page-fault translation error and GPU page-fault IRQ bit 35.
    static let unmappedFaultVA: UInt64 = 0x0000_0001_000F_0000
    static let renderWidth = 64
    static let renderHeight = 64
    static let renderStride = renderWidth * 4
    static let renderByteCount = renderHeight * renderStride
    static let renderCacheLines = UInt32((renderByteCount + 127) / 128)
    static let badRenderCacheLines: UInt32 = 16
    static let renderTilesX = (renderWidth + 31) / 32
    static let renderTilesY = (renderHeight + 31) / 32
    static let renderTilesWord = UInt32(((renderTilesY - 1) << 12) | (renderTilesX - 1))
    static let computeThreadsPerLaunch = 16
    static let chainVertexCount = 7

    // Real Apple `metal-tt` compiled G14P AGX ISA binaries from Tests/T8110/Shaders.
    static let computeSumCode = Data(base64Encoded: "chEQBAUBgA4AyPIAOAC6gcJCLMACADqBxsICwAIARQGEDgDAEgCIAA==")!
    static let computeLimitCode = Data(base64Encoded: "chEQBAUBgA4AyPIAOAD6gcJCLMACADqBxsICwAIARQGEDgDAEgCIAA==")!
    static let computeScaleCode = Data(base64Encoded: "chkQBAURwA4AyPIAOAA6AcgCAhAahcYCAQAaicSCAgB+DcoKgABFAcQOAMjyAIgA")!
    static let clipVertexCode = Data(base64Encoded: "BQGgDgDI8gA4ABEAgIARBIGAEQiCgJEMg4CIAA==")!
    static let amberFragmentCode = Data(base64Encoded: "YoEAAIA/AEBiDQAAgD9iBQAAAD9iCQAAAD5IAMIASAwAAAkBAATw/IADiAA=")!
    static let colorVertexCode = Data(base64Encoded: "BTGgDgDI8gAFAaQOAMjyADgAERiAgBEcgYARIIKAESSDgBEAhIARBIWAEQiGgJEMh4CIAA==")!
    static let colorFragmentCode = Data(base64Encoded: "IYEAAABAEABIAMIASAwAAAkBAATw/AADiAA=")!

    private struct StagedTA {
        let vdmStreamBase: UInt64
        let vdmStreamLength: Int
        let shaderBase: UInt64
        let width: Int
        let height: Int
        let tiles: UInt32
    }

    let workload: Workload
    let ram: VPhoneDeviceRAM
    let dma: VPhoneDMA

    private var status = "idle"
    private var rejectionStage: String?
    private var rejectionReason: String?

    private var cdmStreamBase: UInt64?
    private var cdmStreamLength: Int?
    private var cdmShaderBase: UInt64?
    private var computeLaunches: Int?
    private var computeBarriers: Int?
    private var computeThreads: Int?
    private var computeOutputAddress: UInt64?
    private var computeOutputBytes: Int?
    private var computeOutputSHA256: String?
    private var computeSampleOutputs: [Float]?

    private var stagedTA: StagedTA?
    private var stagedTAsByVDM = [UInt64: StagedTA]()
    private var vdmDispatches = 0
    private var vdmDispatchAddresses = [UInt64]()
    private var vdmDispatchSHA256s = [String]()
    private var render3DShaderBase: UInt64?
    private var render3DWidth: Int?
    private var render3DHeight: Int?
    private var render3DTiles: UInt32?
    private var renderTargetAddress: UInt64?
    private var renderTargetBytes: Int?
    private var meshCount: Int?
    private var triangleCount: Int?
    private var nonzeroPixels: Int?
    private var cornerPixelBGRA: UInt32?
    private var centerPixelBGRA: UInt32?
    private var renderOutputSHA256: String?
    private var saw3DAttachmentProgrammed = false
    private var dcpScanout: DCPScanout?
    private var dcpMultiFrameScanout: DCPMultiFrameScanout?
    private var computeDispatches = 0
    private var computeDispatchSHA256s = [String]()
    private var renderFrames = 0
    private var renderFrameSHA256s = [String]()
    private var renderedFrames = [RenderedFrame]()
    private var faultedVA: UInt64?
    private var faultInterruptCount = 0

    init(workload: Workload) throws {
        self.workload = workload
        let page = UInt64(VPhoneDeviceRAM.pageSize)
        let pageCount = workload.mapsSecondaryOutputBuffer ? 13 : 12
        let ram = try VPhoneDeviceRAM(base: Self.gpuRAMBase, size: pageCount * Int(page))

        // Build real 3-level Apple UAT page tables for context 1 at pages 0..3:
        // page 0: GPTBAT (context 1 TTBR0 -> page 1)
        // page 1: L1 (slot 0 -> page 2)
        // page 2: L2 (slot 128 for 0x1_0000_0000 -> page 3)
        // page 3: L3 (slots 0..7 -> backing pages 4..11; slots 4..5 RW; opt-in slot 8 RW -> page 12)
        let contextsPA = Self.gpuRAMBase
        let l1PA = contextsPA + page
        let l2PA = contextsPA + 2 * page
        let l3PA = contextsPA + 3 * page
        let shaderPagePA = contextsPA + 4 * page
        let cdmPagePA = contextsPA + 5 * page
        let vdmPagePA = contextsPA + 6 * page
        let inputPagePA = contextsPA + 7 * page
        let outputPagePA = contextsPA + 8 * page
        let vertexPagePA = contextsPA + 9 * page
        let cdm2PagePA = contextsPA + 10 * page
        let input2PagePA = contextsPA + 11 * page
        let output2PagePA = contextsPA + 12 * page

        let roFlags: UInt64 = 0x00E0_0000_0000_0443
        let rwFlags: UInt64 = 0x00E0_0000_0000_0403
        let l2Slot = Int((Self.shaderHeapVA >> 25) & 2047)

        try ram.storeWord(l1PA | 1, at: contextsPA + UInt64(Self.uatContext) * 16)
        try ram.storeWord(l2PA | 3, at: l1PA)
        try ram.storeWord(l3PA | 3, at: l2PA + UInt64(l2Slot) * 8)
        try ram.storeWord(shaderPagePA | roFlags, at: l3PA + 0 * 8)
        try ram.storeWord(cdmPagePA | roFlags, at: l3PA + 1 * 8)
        try ram.storeWord(vdmPagePA | roFlags, at: l3PA + 2 * 8)
        try ram.storeWord(inputPagePA | roFlags, at: l3PA + 3 * 8)
        try ram.storeWord(outputPagePA | rwFlags, at: l3PA + 4 * 8)
        try ram.storeWord(vertexPagePA | rwFlags, at: l3PA + 5 * 8)
        try ram.storeWord(cdm2PagePA | roFlags, at: l3PA + 6 * 8)
        try ram.storeWord(input2PagePA | roFlags, at: l3PA + 7 * 8)
        if workload.mapsSecondaryOutputBuffer {
            try ram.storeWord(output2PagePA | rwFlags, at: l3PA + 8 * 8)
        }

        switch workload {
        case .compute, .computeBadStream:
            let (shaderPage, cdmPage, inputPage) = Self.buildComputePages(malformed: workload == .computeBadStream)
            try ram.store(shaderPage, at: shaderPagePA)
            try ram.store(cdmPage, at: cdmPagePA)
            try ram.store(inputPage, at: inputPagePA)
        case .draw, .drawBadVDM, .drawBadTarget:
            let (shaderPage, vdmPage) = Self.buildDrawPages(malformedVDM: workload == .drawBadVDM, computedVertices: false)
            try ram.store(shaderPage, at: shaderPagePA)
            try ram.store(vdmPage, at: vdmPagePA)
        case .chain, .chainBlocked, .chainDCP:
            let (shaderPage, cdmPage, vdmPage, inputPage) = Self.buildChainPages(malformedCDM: workload == .chainBlocked)
            try ram.store(shaderPage, at: shaderPagePA)
            try ram.store(cdmPage, at: cdmPagePA)
            try ram.store(vdmPage, at: vdmPagePA)
            try ram.store(inputPage, at: inputPagePA)
        case .concurrentPipes:
            let (shaderPage, cdmPage, vdmPage, inputPage) = Self.buildConcurrentPipePages()
            try ram.store(shaderPage, at: shaderPagePA)
            try ram.store(cdmPage, at: cdmPagePA)
            try ram.store(vdmPage, at: vdmPagePA)
            try ram.store(inputPage, at: inputPagePA)
        case .multiSlot, .preemptTrap, .preemptResume, .queueLifecycle:
            let (shaderPage, cdmPage, cdm2Page, inputPage) = Self.buildMultiSlotPages()
            try ram.store(shaderPage, at: shaderPagePA)
            try ram.store(cdmPage, at: cdmPagePA)
            try ram.store(cdm2Page, at: cdm2PagePA)
            try ram.store(inputPage, at: inputPagePA)
        case .multiFrame, .multiFrameDCPNoIRQ, .multiFrameDCP, .multiFrameDCPLive,
             .streamCycle, .streamCycleDCP, .streamLiveDCP,
             .streamWrap, .streamWrapDCP, .streamWrapLiveDCP,
             .hvSink, .hvPowerReset, .hvWorkers, .hvWorkersReset:
            let (shaderPage, cdmPage, cdm2Page, vdmPage, inputPage, input2Page) = Self.buildMultiFramePages()
            try ram.store(shaderPage, at: shaderPagePA)
            try ram.store(cdmPage, at: cdmPagePA)
            try ram.store(cdm2Page, at: cdm2PagePA)
            try ram.store(vdmPage, at: vdmPagePA)
            try ram.store(inputPage, at: inputPagePA)
            try ram.store(input2Page, at: input2PagePA)
        case .taPreemptTrap, .taPreemptResume, .render3DPreemptTrap, .render3DPreemptResume:
            let (shaderPage, vdmPage, vdm2Page) = Self.buildDualVDMPages()
            try ram.store(shaderPage, at: shaderPagePA)
            try ram.store(vdmPage, at: vdmPagePA)
            try ram.store(vdm2Page, at: cdm2PagePA)
        case .faultPage, .faultRecover, .nonMMUFaultTrap, .nonMMUFaultRecover:
            let (shaderPage, cdmPage, cdm2Page, inputPage) = Self.buildFaultPages()
            try ram.store(shaderPage, at: shaderPagePA)
            try ram.store(cdmPage, at: cdmPagePA)
            try ram.store(cdm2Page, at: cdm2PagePA)
            try ram.store(inputPage, at: inputPagePA)
        }

        self.ram = ram
        self.dma = VPhoneDMA(ram, .uat(contexts: contextsPA, context: Self.uatContext))
    }

    // MARK: - Kick Execution Entry Points

    /// Executes a live CDM hardware kick using only SGX Core registers written
    /// by unmodified `StartCompute` (`+0x1a420` stream start, `+0x10070` USC base).
    /// Returns `true` only after real G14P AGX ISA execution and atomic UAT
    /// writeback succeed; returns `false` on rejection so the caller withholds
    /// the GPU completion IRQ.
    func handleCDMKick(registers: [UInt64: UInt64]) -> Bool {
        executeCDMKick(registers: registers) == .completed
    }

    func executeCDMKick(registers: [UInt64: UInt64]) -> KickOutcome {
        guard rejectionStage == nil else { return .rejected }
        let streamStart = registers[VPhoneGFXSGXIO.cdmControlStreamStartOffset] ?? 0
        let shaderBase = registers[VPhoneGFXSGXIO.uscExecBaseCDMOffset] ?? 0
        cdmStreamBase = streamStart
        cdmShaderBase = shaderBase
        var attemptedOutputVA: UInt64?
        do {
            guard streamStart != 0 else { throw VPhoneT8110Error("Zero CDM_CTRL_STREAM_START register") }
            let memory = VPhoneAGXCommandMemory(dma)
            let streamLength = try Self.scanCDMLength(at: streamStart, read: memory.read)
            cdmStreamLength = streamLength
            let cdm = VPhoneG14CDM(layout: .g14, address: streamStart, length: streamLength, shaderBase: shaderBase)
            let launches = try cdm.decode(memory.read)
            var totalThreads = 0
            var barrierCount = 0
            var firstOutputAddress: UInt64?
            var totalOutputBytes = 0
            var sampleOutputs = [Float]()
            var writes = [(VPhoneDMA.Destination, Data)]()

            for launch in launches {
                let dispatch = launch.dispatch
                let code = try memory.read(dispatch.programAddress, dispatch.byteCount)
                let program = try VPhoneAGXComputeProgram(code: code)
                var inputFloats = [Float]()
                var inputMappings = memory.mappings
                if let inputAddress = dispatch.inputAddress {
                    let countBytes = dispatch.threads * program.inputWidth * 4
                    let snapshot = try dma.capture(at: inputAddress, count: countBytes)
                    inputMappings.append(snapshot.mapping)
                    inputFloats.reserveCapacity(dispatch.threads * program.inputWidth)
                    snapshot.data.withUnsafeBytes { raw in
                        for i in 0 ..< dispatch.threads * program.inputWidth {
                            inputFloats.append(Float(bitPattern: UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: i * 4, as: UInt32.self))))
                        }
                    }
                }
                let outputFloats = try program.evaluate(inputFloats, threads: dispatch.threads)
                let outputData = outputFloats.withUnsafeBytes { Data($0) }
                attemptedOutputVA = dispatch.outputAddress
                let dest = try dma.destination(at: dispatch.outputAddress, count: outputData.count,
                                               protecting: inputMappings)
                writes.append((dest, outputData))
                if firstOutputAddress == nil { firstOutputAddress = dispatch.outputAddress }
                totalOutputBytes += outputData.count
                totalThreads += dispatch.threads
                if launch.barrierAfter { barrierCount += 1 }
                sampleOutputs.append(contentsOf: outputFloats.prefix(4))
            }

            try VPhoneDMA.commit(writes)
            guard let outputBase = firstOutputAddress else { throw VPhoneT8110Error("No CDM output written") }
            let verified = try dma.capture(at: outputBase, count: totalOutputBytes).data
            let digest = Self.sha256Hex(verified)
            computeLaunches = launches.count
            computeBarriers = barrierCount
            computeThreads = totalThreads
            computeOutputAddress = outputBase
            computeOutputBytes = totalOutputBytes
            computeOutputSHA256 = digest
            computeSampleOutputs = sampleOutputs
            computeDispatches += 1
            computeDispatchSHA256s.append(digest)
            let hasSubsequentRender = workload == .chain || workload == .chainDCP ||
                workload == .concurrentPipes || workload.isMultiFrame
            status = hasSubsequentRender ? "compute-completed" : "completed"
            return .completed
        } catch {
            if (workload == .faultPage || workload == .faultRecover),
               let va = attemptedOutputVA, va == Self.unmappedFaultVA {
                faultedVA = va
                faultInterruptCount += 1
                status = "faulted"
                return .pageFault(mmuFaultInfo: VPhoneGFXSGXIO.mmuFaultInfoCDMRequestor, faultVA: va)
            }
            if (workload == .nonMMUFaultTrap || workload == .nonMMUFaultRecover),
               let va = attemptedOutputVA, va == Self.unmappedFaultVA {
                faultedVA = va
                faultInterruptCount += 1
                status = "faulted"
                return .nonMMUFault(faultInfo: VPhoneGFXSGXIO.nonMMUFaultInfoCDM, faultVA: va)
            }
            status = "rejected"
            rejectionStage = "cdm"
            rejectionReason = String(describing: error)
            return .rejected
        }
    }

    /// Captures and validates a live VDM/TA hardware kick from unmodified
    /// `StartTA` registers (`+0x16880` VDM base, `+0x10060` USC base,
    /// `+0x10128` dimensions, `+0x101b8` tiles). Returns `false` on malformed
    /// VDM so TA completion IRQ is withheld and the firmware DAG keeps 3D blocked.
    func handleVDMKick(registers: [UInt64: UInt64]) -> Bool {
        guard rejectionStage == nil else { return false }
        let vdmBase = registers[VPhoneGFXSGXIO.vdmControlStreamBaseOffset] ?? 0
        let shaderBase = registers[VPhoneGFXSGXIO.uscExecBaseTAOffset] ?? 0
        let dimWord = UInt32(truncatingIfNeeded: registers[VPhoneGFXSGXIO.taDimensionsOffset] ?? 0)
        let tilesWord = UInt32(truncatingIfNeeded: registers[VPhoneGFXSGXIO.taTilesOffset] ?? 0)
        let width = Int(dimWord & 0xFFFF) + 1
        let height = Int((dimWord >> 16) & 0xFFFF) + 1
        do {
            guard vdmBase != 0, shaderBase < 1 << 40, shaderBase.isMultiple(of: 1 << 32) else {
                throw VPhoneT8110Error("Invalid VDM stream or TA shader base register")
            }
            let expectedTiles = UInt32((((height + 31) / 32 - 1) << 12) | ((width + 31) / 32 - 1))
            guard dimWord != 0, tilesWord == expectedTiles else {
                throw VPhoneT8110Error("Mismatched TA dimension and tile registers")
            }
            let memory = VPhoneAGXCommandMemory(dma)
            let command = try VPhoneG14VDM.command(at: vdmBase, read: memory.read)
            let vdm = VPhoneG14VDM(layout: .g14, address: vdmBase, length: command.count,
                                   shaderBase: shaderBase, layer: 0)
            let draws = try vdm.records(in: command)
            guard !draws.isEmpty else { throw VPhoneT8110Error("Empty VDM draw stream") }
            let staged = StagedTA(vdmStreamBase: vdmBase, vdmStreamLength: command.count,
                                  shaderBase: shaderBase, width: width, height: height, tiles: tilesWord)
            stagedTA = staged
            stagedTAsByVDM[vdmBase] = staged
            vdmDispatches += 1
            vdmDispatchAddresses.append(vdmBase)
            vdmDispatchSHA256s.append(Self.sha256Hex(command))
            status = (workload == .taPreemptTrap || workload == .taPreemptResume) ? "completed" : "ta-staged"
            return true
        } catch {
            stagedTA = StagedTA(vdmStreamBase: vdmBase, vdmStreamLength: 0,
                                shaderBase: shaderBase, width: width, height: height, tiles: tilesWord)
            status = "rejected"
            rejectionStage = "vdm"
            rejectionReason = String(describing: error)
            return false
        }
    }

    /// Executes a live 3D/ISP hardware kick using only SGX Core registers written
    /// by unmodified `Start3D` (`+0x15210` dimensions, `+0x100d8` tiles,
    /// `+0x10068` USC base, `+0x17040/+0x17048` attachment cache-line range)
    /// paired with the TA-captured VDM stream. Writes BGRA8 pixels atomically
    /// to guest GPU memory via UAT before returning `true` to raise 3D IRQ bit 10.
    func handle3DKick(registers: [UInt64: UInt64]) -> Bool {
        guard rejectionStage == nil else { return false }
        let dimWord = registers[VPhoneGFXSGXIO.render3DDimensionsOffset] ?? 0
        let width = Int(dimWord & 0xFFFF_FFFF)
        let height = Int((dimWord >> 32) & 0xFFFF_FFFF)
        let tilesWord = UInt32(truncatingIfNeeded: registers[VPhoneGFXSGXIO.render3DTilesOffset] ?? 0)
        let shaderBase = registers[VPhoneGFXSGXIO.uscExecBase3DOffset] ?? 0
        let attachStartReg = registers[VPhoneGFXSGXIO.attachmentRange0StartOffset] ?? 0
        let attachEndReg = registers[VPhoneGFXSGXIO.attachmentRange0EndOffset] ?? 0
        render3DShaderBase = shaderBase
        render3DWidth = width
        render3DHeight = height
        render3DTiles = tilesWord
        do {
            let tvbTilemap = registers[VPhoneGFXSGXIO.tvbTilemapOffset] ?? 0
            guard let ta = (stagedTAsByVDM[tvbTilemap] ?? stagedTA), ta.vdmStreamLength > 0 else {
                throw VPhoneT8110Error("3D kick without staged TA VDM stream")
            }
            guard width == ta.width, height == ta.height, tilesWord == ta.tiles, shaderBase == ta.shaderBase else {
                throw VPhoneT8110Error("3D hardware registers do not match staged TA geometry")
            }
            // Decode hardware cache-line attachment descriptor written by a000/b000 0x284ac:
            // +0x17040: bit 47 = valid, bits [32:0] = address >> 7
            // +0x17048: bit 33 = active, bits [32:0] = (address >> 7) + cacheLines
            guard (attachStartReg & (1 << 47)) != 0, (attachEndReg & (1 << 33)) != 0 else {
                throw VPhoneT8110Error("Missing active 3D attachment cache-range descriptor")
            }
            saw3DAttachmentProgrammed = true
            let startLine = attachStartReg & 0x1_FFFF_FFFF
            let endLine = attachEndReg & 0x1_FFFF_FFFF
            guard endLine > startLine else {
                throw VPhoneT8110Error("Invalid 3D attachment cache-line extent")
            }
            let targetAddress = startLine << 7
            let targetBytes = Int((endLine - startLine) << 7)
            renderTargetAddress = targetAddress
            renderTargetBytes = targetBytes
            let surface = VPhoneFrameSurface(address: targetAddress, width: width, height: height, stride: width * 4)
            let requiredBytes = try surface.byteCount()
            guard targetBytes >= requiredBytes else {
                throw VPhoneT8110Error("3D attachment size \(targetBytes) smaller than surface \(requiredBytes)")
            }
            let memory = VPhoneAGXCommandMemory(dma)
            let vdm = VPhoneG14VDM(layout: .g14, address: ta.vdmStreamBase, length: ta.vdmStreamLength,
                                   shaderBase: shaderBase, layer: 0)
            let pass = try vdm.decode(target: surface, resource: memory.resource, read: memory.read)
            let pixels = pass.reference()
            let dest = try dma.destination(at: targetAddress, count: pixels.count, protecting: memory.mappings)
            try dest.commit(pixels)
            let verified = try dma.capture(at: targetAddress, count: pixels.count).data
            meshCount = pass.meshes.count
            triangleCount = pass.triangleCount
            var lit = 0
            verified.withUnsafeBytes { raw in
                for y in 0 ..< height {
                    for x in 0 ..< width {
                        let px = UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: y * surface.stride + x * 4, as: UInt32.self))
                        if px != 0 { lit += 1 }
                    }
                }
            }
            nonzeroPixels = lit
            let corner = verified.u32(0)
            let center = verified.u32((height / 2) * surface.stride + (width / 2) * 4)
            cornerPixelBGRA = corner
            centerPixelBGRA = center
            let renderDigest = Self.sha256Hex(verified)
            renderOutputSHA256 = renderDigest
            renderFrames += 1
            renderFrameSHA256s.append(renderDigest)
            renderedFrames.append(RenderedFrame(address: targetAddress, bytes: verified.count,
                                                sha256: renderDigest, cornerPixelBGRA: corner,
                                                centerPixelBGRA: center, pixels: verified))
            status = "completed"
            return true
        } catch {
            status = "rejected"
            rejectionStage = "3d"
            rejectionReason = String(describing: error)
            return false
        }
    }

    var renderedFrameCount: Int { renderedFrames.count }

    func renderedPixels() throws -> Data {
        guard status == "completed", let targetAddress = renderTargetAddress, let targetBytes = renderTargetBytes else {
            throw VPhoneT8110Error("No completed AGX 3D render target available for display scanout")
        }
        return try dma.capture(at: targetAddress, count: targetBytes).data
    }

    /// Reads back a completed frame by index and, for double-buffered workloads,
    /// verifies that its UAT backing page still holds the exact live render output
    /// without overwrite from sibling frames (checking the two currently resident
    /// ping-pong buffers on multi-frame streams of length > 2).
    func renderedFrame(at index: Int) throws -> RenderedFrame {
        guard renderedFrames.indices.contains(index) else {
            throw VPhoneT8110Error("Missing rendered AGX frame \(index)")
        }
        let frame = renderedFrames[index]
        let isResidentInUAT = workload.mapsSecondaryOutputBuffer &&
            (!workload.isStreamMultiFrame || index >= renderedFrames.count - 2)
        if isResidentInUAT {
            let live = try dma.capture(at: frame.address, count: frame.bytes).data
            guard live == frame.pixels, Self.sha256Hex(live) == frame.sha256 else {
                throw VPhoneT8110Error("Double-buffered AGX UAT frame \(index) at 0x\(String(frame.address, radix: 16)) changed")
            }
        }
        return frame
    }

    /// Stages the clip-space vertex preimages for `frameIndex` (`0 ..< 8`) into the
    /// active ping-pong compute input UAT page (`computeInputVA` for even frames,
    /// `computeInput2VA` for odd frames) before ringing the next AGX doorbell.
    func stageStreamFrame(_ frameIndex: Int) throws {
        guard workload.isStreamMultiFrame else { return }
        let page = UInt64(VPhoneDeviceRAM.pageSize)
        let pagePA = Self.gpuRAMBase + UInt64(frameIndex.isMultiple(of: 2) ? 7 : 11) * page
        var input = Data(count: VPhoneDeviceRAM.pageSize)
        let preimages = Self.streamVertexPreimages(frameIndex: frameIndex).withUnsafeBytes { Data($0) }
        input.replaceSubrange(0 ..< preimages.count, with: preimages)
        try ram.store(input, at: pagePA)
    }

    func attachDCPScanout(_ scanout: DCPScanout) {
        dcpScanout = scanout
    }

    func attachDCPMultiFrameScanout(_ scanout: DCPMultiFrameScanout) {
        dcpMultiFrameScanout = scanout
    }

    /// Composites a live AGX-rendered `64×64` BGRA8 frame centered at 16× integer
    /// scale (`1024×1024` at `(28, 658)`) onto the D16AP boot-display target surface.
    static func compositeForBootDisplay(agxPixels: Data, target: VPhoneFrameSurface,
                                        sourceAddress: UInt64 = outputBufferVA) throws -> (pixels: Data, layerRect: [Int]) {
        let source = VPhoneFrameSurface(address: sourceAddress, width: renderWidth, height: renderHeight,
                                        stride: renderStride, format: .bgra8)
        guard agxPixels.count == (try source.byteCount()),
              target.width >= 1024, target.height >= 1024 else {
            throw VPhoneT8110Error("Invalid AGX or DCP display surface geometry")
        }
        let scaleWidth = renderWidth * 16
        let scaleHeight = renderHeight * 16
        let originX = (target.width - scaleWidth) / 2
        let originY = (target.height - scaleHeight) / 2
        let layer = VPhoneRenderLayer(source: source, x: originX, y: originY,
                                      width: scaleWidth, height: scaleHeight,
                                      opacity: 255, operation: .copy)
        let input = try VPhoneRenderInput(target: target, layers: [layer], pixels: [agxPixels])
        return (input.reference(), [originX, originY, scaleWidth, scaleHeight])
    }

    func report(registers: [UInt64: UInt64]) -> Report {
        func hex(_ value: UInt64) -> String { "0x" + String(value, radix: 16) }
        func hex32(_ value: UInt32) -> String { String(format: "0x%08x", value) }
        let released: Bool? = saw3DAttachmentProgrammed
            ? ((registers[VPhoneGFXSGXIO.attachmentRange0EndOffset] ?? 1) == 0)
            : nil
        let isH18 = workload.isDoubleBufferedMultiFrame
        let isH21 = workload.isH21Preempt
        let isH17 = workload == .concurrentPipes || workload == .multiSlot ||
            workload == .multiFrame || workload == .faultPage || workload == .faultRecover ||
            isH18 || workload.isH19 || isH21
        return Report(workload: workload.rawValue,
                      status: status,
                      rejectionStage: rejectionStage,
                      rejectionReason: rejectionReason,
                      cdmStreamBase: cdmStreamBase.map(hex),
                      cdmStreamLength: cdmStreamLength,
                      cdmShaderBase: cdmShaderBase.map(hex),
                      computeLaunches: computeLaunches,
                      computeBarriers: computeBarriers,
                      computeThreads: computeThreads,
                      computeOutputAddress: computeOutputAddress.map(hex),
                      computeOutputBytes: computeOutputBytes,
                      computeOutputSHA256: computeOutputSHA256,
                      computeSampleOutputs: computeSampleOutputs,
                      vdmStreamBase: stagedTA.map { hex($0.vdmStreamBase) },
                      vdmStreamLength: stagedTA.flatMap { $0.vdmStreamLength > 0 ? $0.vdmStreamLength : nil },
                      taShaderBase: stagedTA.map { hex($0.shaderBase) },
                      taWidth: stagedTA?.width,
                      taHeight: stagedTA?.height,
                      taTiles: stagedTA.map { hex(UInt64($0.tiles)) },
                      render3DShaderBase: render3DShaderBase.map(hex),
                      render3DWidth: render3DWidth,
                      render3DHeight: render3DHeight,
                      render3DTiles: render3DTiles.map { hex(UInt64($0)) },
                      renderTargetAddress: renderTargetAddress.map(hex),
                      renderTargetBytes: renderTargetBytes,
                      meshCount: meshCount,
                      triangleCount: triangleCount,
                      nonzeroPixels: nonzeroPixels,
                      cornerPixelBGRA: cornerPixelBGRA.map(hex32),
                      centerPixelBGRA: centerPixelBGRA.map(hex32),
                      renderOutputSHA256: renderOutputSHA256,
                      attachmentRangeReleased: released,
                      dcpScanout: dcpScanout,
                      computeDispatches: isH17 && computeDispatches > 0 ? computeDispatches : nil,
                      computeDispatchSHA256s: isH17 && !computeDispatchSHA256s.isEmpty ? computeDispatchSHA256s : nil,
                      vdmDispatches: isH21 && vdmDispatches > 0 ? vdmDispatches : nil,
                      vdmDispatchAddresses: isH21 && !vdmDispatchAddresses.isEmpty ? vdmDispatchAddresses.map(hex) : nil,
                      vdmDispatchSHA256s: isH21 && !vdmDispatchSHA256s.isEmpty ? vdmDispatchSHA256s : nil,
                      renderFrames: isH17 && renderFrames > 0 ? renderFrames : nil,
                      renderFrameSHA256s: isH17 && !renderFrameSHA256s.isEmpty ? renderFrameSHA256s : nil,
                      renderTargetAddresses: (isH18 || isH21) && !renderedFrames.isEmpty ? renderedFrames.map { hex($0.address) } : nil,
                      faultedVA: faultedVA.map(hex),
                      faultInterruptCount: isH17 && faultInterruptCount > 0 ? faultInterruptCount : nil,
                      dcpMultiFrameScanout: isH18 ? dcpMultiFrameScanout : nil)
    }

    // MARK: - Stream Scanning & Deterministic Workload Construction

    /// Scans a G14 CDM root stream starting at `address` until `CDM_STREAM_TERMINATE`
    /// (`2 << 29`, `0`) without hardcoding stream length, bounded to 4096 bytes.
    static func scanCDMLength(at address: UInt64, read: VPhoneG14Queue.Reader) throws -> Int {
        guard address < 1 << 40, address.isMultiple(of: 4) else {
            throw VPhoneT8110Error("Invalid CDM stream base")
        }
        var offset = 0
        while offset <= 4096 - 4 {
            let word = try read(address + UInt64(offset), 4).u32(0)
            if word == 2 << 29 {
                guard offset + 8 <= 4096, try read(address + UInt64(offset + 4), 4).u32(0) == 0 else {
                    throw VPhoneT8110Error("Invalid CDM terminator")
                }
                return offset + 8
            }
            if word == (3 << 29 | 0xF_FFFF) {
                offset += 4
                continue
            }
            if word & ~0xFF == (1 << 29 | 1 << 28) {
                offset += 8
                continue
            }
            guard word & ~(3 << 27) == 2, let mode = VPhoneG14CDM.Mode(rawValue: word >> 27) else {
                throw VPhoneT8110Error("Unsupported CDM block header 0x\(String(word, radix: 16))")
            }
            offset += 8 + mode.sizeBytes
        }
        throw VPhoneT8110Error("Unterminated CDM stream")
    }

    static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    static func chainVertexPreimages() -> [Float] {
        // Preimages of the 4 background quad vertices + 3 RGB triangle vertices
        // under `vphone_scale`: out = (p.b*0.5 + 0.25, p.g*0.25, p.r*0.75, p.a).
        let targets: [(Float, Float)] = [
            (-1.0, 1.0), (1.0, 1.0), (-1.0, -1.0), (1.0, -1.0),
            (-0.5, -0.5), (0.0, 0.5), (0.5, -0.5),
        ]
        var values = [Float]()
        values.reserveCapacity(targets.count * 4)
        for (x, y) in targets {
            values += [0, y * 4, (x - 0.25) * 2, 1]
        }
        return values
    }

    static func computeInputs() -> [Float] {
        var values = [Float]()
        values.reserveCapacity(computeThreadsPerLaunch * 4)
        for i in 0 ..< computeThreadsPerLaunch {
            let x = Float(i - 4) * 0.25
            let y = Float((i % 4) + 1) * 0.25
            let z = Float((i / 4) - 1) * 0.5
            let w = Float(i % 5) * 0.25
            values += [x, y, z, w]
        }
        return values
    }

    private static func buildComputePages(malformed: Bool) -> (shader: Data, cdm: Data, input: Data) {
        let pageSize = VPhoneDeviceRAM.pageSize
        var shader = Data(count: pageSize)
        var cdm = Data(count: pageSize)
        var input = Data(count: pageSize)

        func writePipeline(at offset: Int, bindingsVA: UInt64, codeOffset: UInt32) {
            shader.putLE((bindingsVA << 24) | (8 << 20) | 0x1D, at: offset + 0)
            shader.putLE(UInt32(0x904D), at: offset + 8)
            shader.putLE(UInt16(0x0C0D), at: offset + 12)
            shader.putLE(codeOffset, at: offset + 14)
            shader.putLE(UInt32(0x0100_108D), at: offset + 18)
            shader.putLE(UInt16(0x88), at: offset + 22)
        }

        // Launch 0 (`vphone_sum`): pipeline +0x000, bindings +0x040, code +0x100 -> output +0x00.
        writePipeline(at: 0x000, bindingsVA: shaderHeapVA + 0x040, codeOffset: 0x100)
        shader.putLE(computeInputVA, at: 0x040)
        shader.putLE(outputBufferVA, at: 0x048)
        shader.replaceSubrange(0x100 ..< 0x100 + computeSumCode.count, with: computeSumCode)

        // Launch 1 (`vphone_limit`): pipeline +0x080, bindings +0x0c0, code +0x180 -> output +0x40.
        writePipeline(at: 0x080, bindingsVA: shaderHeapVA + 0x0C0, codeOffset: 0x180)
        shader.putLE(computeInputVA, at: 0x0C0)
        shader.putLE(outputBufferVA + UInt64(computeThreadsPerLaunch * 4), at: 0x0C8)
        shader.replaceSubrange(0x180 ..< 0x180 + computeLimitCode.count, with: computeLimitCode)

        let inputBytes = computeInputs().withUnsafeBytes { Data($0) }
        input.replaceSubrange(0 ..< inputBytes.count, with: inputBytes)

        if malformed {
            cdm.putLE(UInt32(0xFFFF_FFFF), at: 0)
        } else {
            let threads = UInt32(computeThreadsPerLaunch)
            let words: [UInt32] = [
                2, 0x000, threads, 1, 1, 4, 1, 1,
                3 << 29 | 0xF_FFFF,
                2, 0x080, threads, 1, 1, 4, 1, 1,
                2 << 29, 0,
            ]
            for (index, word) in words.enumerated() {
                cdm.putLE(word, at: index * 4)
            }
        }
        return (shader, cdm, input)
    }

    private static func buildDrawPages(malformedVDM: Bool, computedVertices: Bool) -> (shader: Data, vdm: Data) {
        let pageSize = VPhoneDeviceRAM.pageSize
        var shader = Data(count: pageSize)
        var vdm = Data(count: pageSize)

        // Mesh 0 (`vphone_clip` + `vphone_amber`, constant background quad):
        // VS USC +0x200, FS USC +0x300, uniform table +0x400, VS code +0x500, FS code +0x600.
        shader.putLE(((shaderHeapVA + 0x400) << 24) | 0x40_001D, at: 0x200)
        shader.putLE(UInt32(0x904D), at: 0x208)
        shader.putLE(UInt16(0x0C0D), at: 0x20C)
        shader.putLE(UInt32(0x500), at: 0x20E)
        shader.putLE(UInt32(0x0100_028D), at: 0x212)
        shader.putLE(UInt16(0x88), at: 0x216)

        shader.putLE(UInt32(0x0010_BC4D), at: 0x300)
        shader.putLE(UInt16(0x080D), at: 0x304)
        shader.putLE(UInt32(0x600), at: 0x306)
        shader.putLE(UInt32(0x0100_228D), at: 0x30A)
        shader.putLE(UInt32(0x0002_F358), at: 0x30E)
        shader.putLE(UInt16(0x88), at: 0x312)

        shader.putLE(computedVertices ? vertexBufferVA : (vdmStreamVA + 0x800), at: 0x400)
        shader.replaceSubrange(0x500 ..< 0x500 + clipVertexCode.count, with: clipVertexCode)
        shader.replaceSubrange(0x600 ..< 0x600 + amberFragmentCode.count, with: amberFragmentCode)

        // Mesh 1 (`vphone_color` + `vphone_fill`, 4-channel interpolated RGB triangle):
        // VS USC +0x240, FS USC +0x340, uniform table +0x420, VS code +0x540, FS code +0x640, CF +0x700.
        shader.putLE(((shaderHeapVA + 0x420) << 24) | 0x80_001D, at: 0x240)
        shader.putLE(UInt32(0x904D), at: 0x248)
        shader.putLE(UInt16(0x0C0D), at: 0x24C)
        shader.putLE(UInt32(0x540), at: 0x24E)
        shader.putLE(UInt32(0x0100_028D), at: 0x252)
        shader.putLE(UInt16(0x88), at: 0x256)

        shader.putLE(UInt32(0x0010_BC4D), at: 0x340)
        shader.putLE(UInt16(0x080D), at: 0x344)
        shader.putLE(UInt32(0x640), at: 0x346)
        shader.putLE(UInt32(0x0100_228D), at: 0x34A)
        shader.putLE(UInt32(0x0002_F358), at: 0x34E)
        shader.putLE(UInt16(0x88), at: 0x352)

        shader.putLE(computedVertices ? (vertexBufferVA + 0x40) : (vdmStreamVA + 0x840), at: 0x420)
        shader.putLE(vdmStreamVA + 0x900, at: 0x428)
        shader.replaceSubrange(0x540 ..< 0x540 + colorVertexCode.count, with: colorVertexCode)
        shader.replaceSubrange(0x640 ..< 0x640 + colorFragmentCode.count, with: colorFragmentCode)
        shader.putLE(UInt32((4 << 8) | 5), at: 0x700)
        shader.putLE(UInt32((1 << 8) | (3 << 2) | 3), at: 0x704)

        // PPP states at vdm + 0x100 (mesh 0, 48 B) and vdm + 0x140 (mesh 1, 56 B).
        let halfW = Float(renderWidth) / 2
        let halfH = Float(renderHeight) / 2
        let viewport: [Float] = [halfW, halfW, halfH, -halfH, 0, 1]

        vdm.putLE(UInt32((1 << 23) | (1 << 11)), at: 0x100)
        for (i, value) in viewport.enumerated() { vdm.putLE(value.bitPattern, at: 0x108 + i * 4) }
        vdm.putLE(UInt32(0), at: 0x120)
        vdm.putLE(UInt32(0x300), at: 0x124)

        vdm.putLE(UInt32((1 << 23) | (1 << 11) | (1 << 17) | (1 << 18)), at: 0x140)
        for (i, value) in viewport.enumerated() { vdm.putLE(value.bitPattern, at: 0x148 + i * 4) }
        vdm.putLE(UInt32(1 << 16), at: 0x160)
        vdm.putLE(UInt32(4 << 16), at: 0x164)
        vdm.putLE(UInt32(0x1_0000), at: 0x168)
        vdm.putLE(UInt32(0x340), at: 0x16C)
        vdm.putLE(UInt32(0x700), at: 0x170)

        if !computedVertices {
            // Static vertex positions (quad at +0x800, triangle at +0x840) for draw-only probes.
            let quadVertices: [Float] = [
                -1, 1, 0, 1,
                 1, 1, 0, 1,
                -1, -1, 0, 1,
                 1, -1, 0, 1,
            ]
            for (i, v) in quadVertices.enumerated() { vdm.putLE(v.bitPattern, at: 0x800 + i * 4) }

            let triVertices: [Float] = [
                -0.5, -0.5, 0, 1,
                 0.0,  0.5, 0, 1,
                 0.5, -0.5, 0, 1,
            ]
            for (i, v) in triVertices.enumerated() { vdm.putLE(v.bitPattern, at: 0x840 + i * 4) }
        }

        let triColors: [Float] = [
            1, 0, 0, 1,
            0, 1, 0, 1,
            0, 0, 1, 1,
        ]
        for (i, v) in triColors.enumerated() { vdm.putLE(v.bitPattern, at: 0x900 + i * 4) }

        if malformedVDM {
            // Invalid VDM header: unsupported PPP word count triggers VPhoneG14VDM.scan rejection.
            vdm.putLE(UInt32(0xDEAD_BEEF), at: 0)
        } else {
            let ppp0VA = vdmStreamVA + 0x100
            let ppp1VA = vdmStreamVA + 0x140
            let stripDraw = UInt32((3 << 29) | (7 << 22)) | (VPhoneAGXMesh.Primitive.triangleStrip.rawValue << 8)
            let triDraw = UInt32((3 << 29) | (7 << 22)) | (VPhoneAGXMesh.Primitive.triangles.rawValue << 8)
            let words: [UInt32] = [
                UInt32(12 << 8) | UInt32((ppp0VA >> 32) & 0xFF), UInt32(truncatingIfNeeded: ppp0VA),
                2 << 29 | 14, 2, 0x200, 0x0404,
                stripDraw, 4, 1, 0,
                UInt32(14 << 8) | UInt32((ppp1VA >> 32) & 0xFF), UInt32(truncatingIfNeeded: ppp1VA),
                2 << 29 | 14, 2, 0x240, 0x0808,
                triDraw, 3, 1, 0,
                6 << 29,
            ]
            for (index, word) in words.enumerated() {
                vdm.putLE(word, at: index * 4)
            }
        }
        return (shader, vdm)
    }

    private static func buildChainPages(malformedCDM: Bool) -> (shader: Data, cdm: Data, vdm: Data, input: Data) {
        let pageSize = VPhoneDeviceRAM.pageSize
        var (shader, vdm) = buildDrawPages(malformedVDM: false, computedVertices: true)
        var cdm = Data(count: pageSize)
        var input = Data(count: pageSize)

        // Compute pipeline at shaderHeap + 0x000 (`vphone_scale`, 7 threads -> vertexBufferVA).
        shader.putLE(((shaderHeapVA + 0x040) << 24) | (8 << 20) | 0x1D, at: 0x000)
        shader.putLE(UInt32(0x904D), at: 0x008)
        shader.putLE(UInt16(0x0C0D), at: 0x00C)
        shader.putLE(UInt32(0x100), at: 0x00E)
        shader.putLE(UInt32(0x0100_108D), at: 0x012)
        shader.putLE(UInt16(0x88), at: 0x016)
        shader.putLE(computeInputVA, at: 0x040)
        shader.putLE(vertexBufferVA, at: 0x048)
        shader.replaceSubrange(0x100 ..< 0x100 + computeScaleCode.count, with: computeScaleCode)

        let preimages = chainVertexPreimages().withUnsafeBytes { Data($0) }
        input.replaceSubrange(0 ..< preimages.count, with: preimages)

        if malformedCDM {
            cdm.putLE(UInt32(0xFFFF_FFFF), at: 0)
        } else {
            let words: [UInt32] = [
                2, 0x000, UInt32(chainVertexCount), 1, 1, UInt32(chainVertexCount), 1, 1,
                2 << 29, 0,
            ]
            for (index, word) in words.enumerated() {
                cdm.putLE(word, at: index * 4)
            }
        }
        return (shader, cdm, vdm, input)
    }

    /// Sixty-four geometrically distinct animated clip-space triangles on the exact
    /// integral `64×64` viewport grid (exact binary floats in multiples of `0.125`)
    /// for H20 8-frame (`Series.cycle`) and H21 64-frame (`Series.stream`) streaming.
    /// Frames `0 ..< 8` match H20 verbatim (with frames 0 and 1 matching H16/H18
    /// `7affec9e...` and `a08aa8dd...`), while frames `8 ..< 64` span 56 unique
    /// grid-aligned triangles so all 64 Compute/3D/DCP scanout digests are distinct.
    static let streamFrameCount = VPhoneDCPAFK.Series.cycle.rawValue
    static let streamWrapFrameCount = VPhoneDCPAFK.Series.stream.rawValue

    static func streamVertexPreimages(frameIndex: Int) -> [Float] {
        let baseTriangles: [[(Float, Float)]] = [
            [(-0.5, -0.5), (0.0, 0.5), (0.5, -0.5)],
            [(-0.75, 0.5), (0.0, -0.5), (0.75, 0.5)],
            [(-0.5, -0.75), (-0.5, 0.75), (0.75, 0.0)],
            [(0.5, -0.75), (0.5, 0.75), (-0.75, 0.0)],
            [(-0.75, -0.75), (0.25, 0.75), (0.75, -0.25)],
            [(-0.75, 0.25), (-0.25, -0.75), (0.75, 0.75)],
            [(-0.625, -0.375), (0.125, 0.75), (0.625, -0.625)],
            [(-0.625, 0.625), (-0.125, -0.75), (0.625, 0.375)],
        ]
        let idx = ((frameIndex % streamWrapFrameCount) + streamWrapFrameCount) % streamWrapFrameCount
        let tri: [(Float, Float)]
        if idx < baseTriangles.count {
            tri = baseTriangles[idx]
        } else {
            let k = idx - baseTriangles.count
            let a = k % 7
            let b = k / 7
            let x0: Float = -0.875 + Float(a % 4) * 0.125
            let y0: Float = -0.875 + Float(b % 4) * 0.125
            let x1: Float = -0.375 + Float(a) * 0.125
            let y1: Float = 0.5 + Float(b / 4) * 0.25
            let x2: Float = 0.875 - Float((a + b) % 4) * 0.125
            let y2: Float = -0.75 + Float((b / 2) % 4) * 0.125
            tri = [(x0, y0), (x1, y1), (x2, y2)]
        }
        let targets: [(Float, Float)] = [
            (-1.0, 1.0), (1.0, 1.0), (-1.0, -1.0), (1.0, -1.0),
            tri[0], tri[1], tri[2],
        ]
        var preimages = [Float]()
        preimages.reserveCapacity(targets.count * 4)
        for (tx, ty) in targets {
            preimages += [0, ty * 4.0, (tx - 0.25) * 2.0, 1.0]
        }
        return preimages
    }

    /// Two independent static-vertex VDM streams for H21 TA and 3D cross-priority
    /// preemption probes:
    /// - `vdmStreamVA` (`0x1_0000_8000`): Frame 1 quad + upright RGB triangle (`7affec9e...`)
    /// - `vdmStream2VA` (`0x1_0001_8000`): Frame 2 quad + inverted RGB triangle (`a08aa8dd...`)
    private static func buildDualVDMPages() -> (shader: Data, vdm0: Data, vdm1: Data) {
        let pageSize = VPhoneDeviceRAM.pageSize
        var (shader, vdm0) = buildDrawPages(malformedVDM: false, computedVertices: false)
        var vdm1 = Data(count: pageSize)

        // Secondary Mesh 1 VS USC at shader + 0x280 with uniform table at shader + 0x440
        // reading the inverted Frame 2 triangle vertices from vdmStream2VA + 0x840.
        shader.putLE(((shaderHeapVA + 0x440) << 24) | 0x80_001D, at: 0x280)
        shader.putLE(UInt32(0x904D), at: 0x288)
        shader.putLE(UInt16(0x0C0D), at: 0x28C)
        shader.putLE(UInt32(0x540), at: 0x28E)
        shader.putLE(UInt32(0x0100_028D), at: 0x292)
        shader.putLE(UInt16(0x88), at: 0x296)
        shader.putLE(vdmStream2VA + 0x840, at: 0x440)
        shader.putLE(vdmStreamVA + 0x900, at: 0x448)

        let halfW = Float(renderWidth) / 2
        let halfH = Float(renderHeight) / 2
        let viewport: [Float] = [halfW, halfW, halfH, -halfH, 0, 1]

        vdm1.putLE(UInt32((1 << 23) | (1 << 11)), at: 0x100)
        for (i, value) in viewport.enumerated() { vdm1.putLE(value.bitPattern, at: 0x108 + i * 4) }
        vdm1.putLE(UInt32(0), at: 0x120)
        vdm1.putLE(UInt32(0x300), at: 0x124)

        vdm1.putLE(UInt32((1 << 23) | (1 << 11) | (1 << 17) | (1 << 18)), at: 0x140)
        for (i, value) in viewport.enumerated() { vdm1.putLE(value.bitPattern, at: 0x148 + i * 4) }
        vdm1.putLE(UInt32(1 << 16), at: 0x160)
        vdm1.putLE(UInt32(4 << 16), at: 0x164)
        vdm1.putLE(UInt32(0x1_0000), at: 0x168)
        vdm1.putLE(UInt32(0x340), at: 0x16C)
        vdm1.putLE(UInt32(0x700), at: 0x170)

        let tri2Vertices: [Float] = [
            -0.75,  0.5, 0, 1,
             0.0,  -0.5, 0, 1,
             0.75,  0.5, 0, 1,
        ]
        for (i, v) in tri2Vertices.enumerated() { vdm1.putLE(v.bitPattern, at: 0x840 + i * 4) }

        let ppp0VA = vdmStream2VA + 0x100
        let ppp1VA = vdmStream2VA + 0x140
        let stripDraw = UInt32((3 << 29) | (7 << 22)) | (VPhoneAGXMesh.Primitive.triangleStrip.rawValue << 8)
        let triDraw = UInt32((3 << 29) | (7 << 22)) | (VPhoneAGXMesh.Primitive.triangles.rawValue << 8)
        let words: [UInt32] = [
            UInt32(12 << 8) | UInt32((ppp0VA >> 32) & 0xFF), UInt32(truncatingIfNeeded: ppp0VA),
            2 << 29 | 14, 2, 0x200, 0x0404,
            stripDraw, 4, 1, 0,
            UInt32(14 << 8) | UInt32((ppp1VA >> 32) & 0xFF), UInt32(truncatingIfNeeded: ppp1VA),
            2 << 29 | 14, 2, 0x280, 0x0808,
            triDraw, 3, 1, 0,
            6 << 29,
        ]
        for (index, word) in words.enumerated() {
            vdm1.putLE(word, at: index * 4)
        }
        return (shader, vdm0, vdm1)
    }

    /// Second-frame clip-space preimages for `vphone_scale` producing an inverted
    /// triangle `(-0.75, 0.5) / (0.0, -0.5) / (0.75, 0.5)` on the exact integral
    /// `64×64` viewport grid (`x = 8, 32, 56`, `y = 16, 48`) so Frame 2 renders a
    /// distinct verified `64×64` BGRA8 frame from Frame 1.
    static func frame2VertexPreimages() -> [Float] {
        let targets: [(Float, Float, Float, Float)] = [
            (-1.0,  1.0, 0.0, 1.0),
            ( 1.0,  1.0, 0.0, 1.0),
            (-1.0, -1.0, 0.0, 1.0),
            ( 1.0, -1.0, 0.0, 1.0),
            (-0.75,  0.5, 0.0, 1.0),
            ( 0.0,  -0.5, 0.0, 1.0),
            ( 0.75,  0.5, 0.0, 1.0),
        ]
        var preimages = [Float]()
        preimages.reserveCapacity(targets.count * 4)
        for (tx, ty, tz, tw) in targets {
            preimages.append(tz / 0.75)
            preimages.append(ty * 4.0)
            preimages.append((tx - 0.25) * 2.0)
            preimages.append(tw)
        }
        return preimages
    }

    /// Independent concurrent Compute (`vphone_sum + barrier + vphone_limit` -> `vertexBufferVA`, 128 B)
    /// alongside static-vertex TA+3D (`64×64` BGRA8 -> `outputBufferVA`, 16,384 B).
    private static func buildConcurrentPipePages() -> (shader: Data, cdm: Data, vdm: Data, input: Data) {
        let pageSize = VPhoneDeviceRAM.pageSize
        var (shader, vdm) = buildDrawPages(malformedVDM: false, computedVertices: false)
        var cdm = Data(count: pageSize)
        var input = Data(count: pageSize)

        // Compute pipeline 0 (`vphone_sum`) at +0x000 -> vertexBufferVA + 0x00 (64 B).
        shader.putLE(((shaderHeapVA + 0x040) << 24) | (8 << 20) | 0x1D, at: 0x000)
        shader.putLE(UInt32(0x904D), at: 0x008)
        shader.putLE(UInt16(0x0C0D), at: 0x00C)
        shader.putLE(UInt32(0x100), at: 0x00E)
        shader.putLE(UInt32(0x0100_108D), at: 0x012)
        shader.putLE(UInt16(0x88), at: 0x016)
        shader.putLE(computeInputVA, at: 0x040)
        shader.putLE(vertexBufferVA, at: 0x048)
        shader.replaceSubrange(0x100 ..< 0x100 + computeSumCode.count, with: computeSumCode)

        // Compute pipeline 1 (`vphone_limit`) at +0x080 -> vertexBufferVA + 0x40 (64 B).
        shader.putLE(((shaderHeapVA + 0x0C0) << 24) | (8 << 20) | 0x1D, at: 0x080)
        shader.putLE(UInt32(0x904D), at: 0x088)
        shader.putLE(UInt16(0x0C0D), at: 0x08C)
        shader.putLE(UInt32(0x180), at: 0x08E)
        shader.putLE(UInt32(0x0100_108D), at: 0x092)
        shader.putLE(UInt16(0x88), at: 0x096)
        shader.putLE(computeInputVA, at: 0x0C0)
        shader.putLE(vertexBufferVA + 0x40, at: 0x0C8)
        shader.replaceSubrange(0x180 ..< 0x180 + computeLimitCode.count, with: computeLimitCode)

        let inputBytes = computeInputs().withUnsafeBytes { Data($0) }
        input.replaceSubrange(0 ..< inputBytes.count, with: inputBytes)

        let threads = UInt32(computeThreadsPerLaunch)
        let words: [UInt32] = [
            2, 0x000, threads, 1, 1, 4, 1, 1,
            3 << 29 | 0xF_FFFF,
            2, 0x080, threads, 1, 1, 4, 1, 1,
            2 << 29, 0,
        ]
        for (index, word) in words.enumerated() { cdm.putLE(word, at: index * 4) }
        return (shader, cdm, vdm, input)
    }

    /// Two independent CDM streams for concurrent multi-slot Compute execution:
    /// - `cdmStreamVA` (Slot 0): `vphone_sum` (16 threads -> `outputBufferVA`, 64 B)
    /// - `cdmStream2VA` (Slot 1): `vphone_limit` (16 threads -> `vertexBufferVA`, 64 B)
    private static func buildMultiSlotPages() -> (shader: Data, cdm0: Data, cdm1: Data, input: Data) {
        let pageSize = VPhoneDeviceRAM.pageSize
        var shader = Data(count: pageSize)
        var cdm0 = Data(count: pageSize)
        var cdm1 = Data(count: pageSize)
        var input = Data(count: pageSize)

        shader.putLE(((shaderHeapVA + 0x040) << 24) | (8 << 20) | 0x1D, at: 0x000)
        shader.putLE(UInt32(0x904D), at: 0x008)
        shader.putLE(UInt16(0x0C0D), at: 0x00C)
        shader.putLE(UInt32(0x100), at: 0x00E)
        shader.putLE(UInt32(0x0100_108D), at: 0x012)
        shader.putLE(UInt16(0x88), at: 0x016)
        shader.putLE(computeInputVA, at: 0x040)
        shader.putLE(outputBufferVA, at: 0x048)
        shader.replaceSubrange(0x100 ..< 0x100 + computeSumCode.count, with: computeSumCode)

        shader.putLE(((shaderHeapVA + 0x0C0) << 24) | (8 << 20) | 0x1D, at: 0x080)
        shader.putLE(UInt32(0x904D), at: 0x088)
        shader.putLE(UInt16(0x0C0D), at: 0x08C)
        shader.putLE(UInt32(0x180), at: 0x08E)
        shader.putLE(UInt32(0x0100_108D), at: 0x092)
        shader.putLE(UInt16(0x88), at: 0x096)
        shader.putLE(computeInputVA, at: 0x0C0)
        shader.putLE(vertexBufferVA, at: 0x0C8)
        shader.replaceSubrange(0x180 ..< 0x180 + computeLimitCode.count, with: computeLimitCode)

        let inputBytes = computeInputs().withUnsafeBytes { Data($0) }
        input.replaceSubrange(0 ..< inputBytes.count, with: inputBytes)

        let threads = UInt32(computeThreadsPerLaunch)
        let words0: [UInt32] = [2, 0x000, threads, 1, 1, 4, 1, 1, 2 << 29, 0]
        let words1: [UInt32] = [2, 0x080, threads, 1, 1, 4, 1, 1, 2 << 29, 0]
        for (i, w) in words0.enumerated() { cdm0.putLE(w, at: i * 4) }
        for (i, w) in words1.enumerated() { cdm1.putLE(w, at: i * 4) }
        return (shader, cdm0, cdm1, input)
    }

    /// Two sequential Compute->TA->3D frames sharing the same UAT vertex & render target buffers:
    /// - Frame 1 (`cdmStreamVA`, `computeInputVA`): `chainVertexPreimages()` -> `7affec9e...`
    /// - Frame 2 (`cdmStream2VA`, `computeInput2VA`): `frame2VertexPreimages()` -> distinct inverted triangle
    private static func buildMultiFramePages() -> (shader: Data, cdm1: Data, cdm2: Data, vdm: Data, input1: Data, input2: Data) {
        let pageSize = VPhoneDeviceRAM.pageSize
        var (shader, cdm1, vdm, input1) = buildChainPages(malformedCDM: false)
        var cdm2 = Data(count: pageSize)
        var input2 = Data(count: pageSize)

        // Second compute pipeline at shader + 0x080 reading computeInput2VA -> writing vertexBufferVA.
        shader.putLE(((shaderHeapVA + 0x0C0) << 24) | (8 << 20) | 0x1D, at: 0x080)
        shader.putLE(UInt32(0x904D), at: 0x088)
        shader.putLE(UInt16(0x0C0D), at: 0x08C)
        shader.putLE(UInt32(0x100), at: 0x08E)
        shader.putLE(UInt32(0x0100_108D), at: 0x092)
        shader.putLE(UInt16(0x88), at: 0x096)
        shader.putLE(computeInput2VA, at: 0x0C0)
        shader.putLE(vertexBufferVA, at: 0x0C8)

        let preimages2 = frame2VertexPreimages().withUnsafeBytes { Data($0) }
        input2.replaceSubrange(0 ..< preimages2.count, with: preimages2)

        let words2: [UInt32] = [
            2, 0x080, UInt32(chainVertexCount), 1, 1, UInt32(chainVertexCount), 1, 1,
            2 << 29, 0,
        ]
        for (i, w) in words2.enumerated() { cdm2.putLE(w, at: i * 4) }
        return (shader, cdm1, cdm2, vdm, input1, input2)
    }

    /// Fault-and-recovery CDM pages:
    /// - `cdmStreamVA` (Doorbell 0): `vphone_sum` targeting intentionally unmapped `unmappedFaultVA` -> UAT fault -> GPU IRQ bit 35
    /// - `cdmStream2VA` (Doorbell 1 post-recovery): valid `vphone_sum + barrier + vphone_limit` -> `outputBufferVA` (128 B)
    private static func buildFaultPages() -> (shader: Data, faultCDM: Data, recoverCDM: Data, input: Data) {
        let pageSize = VPhoneDeviceRAM.pageSize
        var (shader, recoverCDM, input) = buildComputePages(malformed: false)
        var faultCDM = Data(count: pageSize)

        // Faulting compute pipeline at shader + 0x200 pointing output at unmappedFaultVA (0x1_000F_0000).
        shader.putLE(((shaderHeapVA + 0x240) << 24) | (8 << 20) | 0x1D, at: 0x200)
        shader.putLE(UInt32(0x904D), at: 0x208)
        shader.putLE(UInt16(0x0C0D), at: 0x20C)
        shader.putLE(UInt32(0x100), at: 0x20E)
        shader.putLE(UInt32(0x0100_108D), at: 0x212)
        shader.putLE(UInt16(0x88), at: 0x216)
        shader.putLE(computeInputVA, at: 0x240)
        shader.putLE(unmappedFaultVA, at: 0x248)

        let threads = UInt32(computeThreadsPerLaunch)
        let faultWords: [UInt32] = [2, 0x200, threads, 1, 1, 4, 1, 1, 2 << 29, 0]
        for (i, w) in faultWords.enumerated() { faultCDM.putLE(w, at: i * 4) }
        return (shader, faultCDM, recoverCDM, input)
    }
}
