import CoreGraphics
import CryptoKit
import Foundation
import IOSurface

// MARK: - T8110 Three-Domain Runtime Integration Boundary

/// Grounded D16AP runtime integration topology describing how AP (`vphone-hv`),
/// AGX (`--gfx-worker`), and DCP (`--dcp-worker`) partition Stage-2 IPA spaces,
/// shared ledger-tagged Mach DRAM apertures, AIC2 IRQ lines, and host Metal output.
struct VPhoneT8110RuntimeTopology: Encodable, Equatable {
    static let apDRAMBase: UInt64 = 0x8_0000_0000

    struct DomainBoundary: Encodable, Equatable {
        let domain: String
        let processRole: String
        let privateIPABase: String
        let sharedMemoryMechanism: String
        let iommuClient: String
        let ascDevice: String?
        let aicInterrupts: [UInt32]
        let pmgrGateCount: Int
        let mmioApertures: [String]
    }

    let boardModel: String
    let canvasWidth: Int
    let canvasHeight: Int
    let bootModeWidth: Int
    let bootModeHeight: Int
    let bootRefreshHz: Int
    let requiresIsolatedCoprocessorVMs: Bool
    let usesUserspaceAIC2: Bool
    let sgxSuperApertureContainsGFXASC: Bool
    let dartDisplaySharedFaultIRQ: UInt32
    let mmioWindowsDisjoint: Bool
    let aicInterruptsDisjoint: Bool
    let domains: [DomainBoundary]

    init(board: VPhoneD16Board, bootTiming: VPhoneDCPAFK.Timing? = nil) throws {
        guard let gfxASC = board.devices["gfx-asc"],
              let dcpASC = board.devices["dcp"],
              let sgx = board.devices["sgx"],
              let disp0 = board.devices["disp0"],
              let dartDCP = board.devices["dart-dcp"],
              let dartDisp0 = board.devices["dart-disp0"],
              let pmgr = board.devices["pmgr"],
              let smc = board.devices["smc"],
              board.dartMappers["mapper-dcp"]?.controller == "dart-dcp",
              board.dartMappers["mapper-disp0"]?.controller == "dart-disp0",
              board.dartMappers["mapper-disp0-piodma"]?.controller == "dart-disp0" else {
            throw VPhoneT8110Error("Incomplete D16AP board devices for vphone-hv runtime topology")
        }

        func hex(_ v: UInt64) -> String { "0x" + String(v, radix: 16) }
        func span(_ name: String, _ w: VPhoneD16Device.Window) -> String {
            "\(name)[\(w.index)]:\(hex(w.base))+\(hex(w.size))"
        }

        let gfxPMGR = try board.powerPath("gfx-asc")
        let sgxPMGR = try board.powerPath("sgx")
        let dcpPMGR = try board.powerPath("dcp")
        guard dcpPMGR.last?.name == "DISP0_CPU0", !gfxPMGR.isEmpty, !sgxPMGR.isEmpty else {
            throw VPhoneT8110Error("Unexpected D16AP PMGR hierarchy for GFX or DCP")
        }

        // On D16AP, sgx[0] (0x2_0400_0000 + 0x0400_0000, 64 MiB) is a GPU super-aperture
        // enclosing sgx-core (+0x0..+0x20000), Fender (+0xd00000..+0xd62000), gfx-asc[1] CpAd
        // (0x2_0605_0000), and gfx-asc[0] ASCv4 mailbox (0x2_0640_0000 + 0x6c000). Verify the
        // super-aperture containment AND verify all routed sub-apertures are pairwise disjoint
        // so vphone-hv MMIO routing never shadows gfx-asc behind a blanket sgx[0] handler.
        let sgxSuperRange = sgx.base ..< (sgx.base + sgx.size)
        let sgxCoreWindow = VPhoneD16Device.Window(index: 0, base: sgx.base, size: VPhoneGFXSGXIO.apertureSize)
        let sgxFenderSpanSize = VPhoneGFXFenderIO.gmgifafOffset + 0x1000 - VPhoneGFXFenderIO.dfenderMGPUOffset
        let sgxFenderWindow = VPhoneD16Device.Window(
            index: 1,
            base: sgx.base + VPhoneGFXFenderIO.dfenderMGPUOffset,
            size: sgxFenderSpanSize
        )
        let containsGFXASC = sgxSuperRange.lowerBound <= gfxASC.base &&
            gfxASC.base + gfxASC.size <= sgxSuperRange.upperBound &&
            (gfxASC.windows.count < 2 || (
                sgxSuperRange.lowerBound <= gfxASC.windows[1].base &&
                gfxASC.windows[1].base + gfxASC.windows[1].size <= sgxSuperRange.upperBound
            ))
        guard containsGFXASC else {
            throw VPhoneT8110Error("Unexpected D16AP SGX super-aperture vs gfx-asc layout")
        }

        var routedWindows: [(String, VPhoneD16Device.Window)] = [
            ("aic", board.aic.windows[0]),
            ("uart0", board.uart.windows[0]),
            ("pmgr", pmgr.windows[0]),
            ("smc", smc.windows[0]),
            ("sgx-core", sgxCoreWindow),
            ("sgx-fender", sgxFenderWindow),
            ("gfx-asc", gfxASC.windows[0]),
            ("dcp", dcpASC.windows[0]),
            ("disp0", disp0.windows[0]),
            ("dart-dcp", dartDCP.windows[0]),
            ("dart-disp0", dartDisp0.windows[0]),
        ]
        if gfxASC.windows.count >= 2 {
            routedWindows.append(("gfx-asc-cpad", gfxASC.windows[1]))
        }
        var disjointMMIO = true
        for i in 0 ..< routedWindows.count {
            let a = routedWindows[i].1
            let aRange = a.base ..< (a.base + a.size)
            for j in (i + 1) ..< routedWindows.count {
                let b = routedWindows[j].1
                let bRange = b.base ..< (b.base + b.size)
                if aRange.overlaps(bRange) {
                    disjointMMIO = false
                }
            }
        }
        guard disjointMMIO else {
            throw VPhoneT8110Error("Overlapping D16AP routed MMIO sub-apertures")
        }

        // On D16AP, dart-dcp and dart-disp0 share a single wired-OR AIC2 fault interrupt line (469);
        // verify that shared DART fault line and verify pairwise disjointness across the 3 domains' AIC2 sets.
        guard let sharedDisplayDARTIRQ = dartDCP.interrupts.first,
              dartDCP.interrupts.count == 1,
              dartDisp0.interrupts == [sharedDisplayDARTIRQ] else {
            throw VPhoneT8110Error("Unexpected D16AP dart-dcp / dart-disp0 interrupt layout")
        }
        let apDomainIRQs = Array(board.uart.interrupts.prefix(1)) + [board.storage.irq, sharedDisplayDARTIRQ] + Array(smc.interrupts.prefix(4))
        let agxDomainIRQs = Array(gfxASC.interrupts.prefix(4)) + sgx.interrupts
        let dcpDomainIRQs = Array(dcpASC.interrupts.prefix(4)) + disp0.interrupts
        let domainIRQGroups: [[UInt32]] = [apDomainIRQs, agxDomainIRQs, dcpDomainIRQs]
        var seenIRQs = Set<UInt32>()
        var disjointIRQs = true
        for group in domainIRQGroups {
            for line in group {
                if line >= VPhoneAIC2.lineCount || !seenIRQs.insert(line).inserted {
                    disjointIRQs = false
                }
            }
        }
        guard disjointIRQs else {
            throw VPhoneT8110Error("Conflicting D16AP AIC2 interrupt routing")
        }

        let modeW = Int(bootTiming?.width ?? 1080)
        let modeH = Int(bootTiming?.height ?? 2340)

        boardModel = "iPhone14,4 (D16AP)"
        canvasWidth = board.width
        canvasHeight = board.height
        bootModeWidth = modeW
        bootModeHeight = modeH
        bootRefreshHz = 60
        requiresIsolatedCoprocessorVMs = (Self.apDRAMBase == VPhoneASCPreload.isolatedBase)
        usesUserspaceAIC2 = board.aic.compatible == "aic,2"
        sgxSuperApertureContainsGFXASC = containsGFXASC
        dartDisplaySharedFaultIRQ = sharedDisplayDARTIRQ
        mmioWindowsDisjoint = disjointMMIO
        aicInterruptsDisjoint = disjointIRQs
        domains = [
            DomainBoundary(
                domain: "ap-main-vm",
                processRole: "vphone-hv",
                privateIPABase: hex(Self.apDRAMBase),
                sharedMemoryMechanism: "MAP_MEM_NAMED_CREATE|MAP_MEM_LEDGER_TAGGED (1x phys_footprint)",
                iommuClient: "stage2-ap-dram + shadow-sprr",
                ascDevice: nil,
                aicInterrupts: apDomainIRQs,
                pmgrGateCount: board.pmgr.devices.count,
                mmioApertures: [
                    span("aic", board.aic.windows[0]),
                    span("pmgr", pmgr.windows[0]),
                    span("dart-dcp", dartDCP.windows[0]),
                    span("dart-disp0", dartDisp0.windows[0]),
                ]
            ),
            DomainBoundary(
                domain: "agx-gfx-worker-vm",
                processRole: "vphone-hv --gfx-worker",
                privateIPABase: hex(VPhoneASCPreload.isolatedBase),
                sharedMemoryMechanism: "shared UAT/PPL Mach memory entry + AF_UNIX RTKit/kick channel",
                iommuClient: "mapper-gfx-asc + 3-level pre-G15 UAT (TTBR0/TTBR1)",
                ascDevice: "gfx-asc",
                aicInterrupts: agxDomainIRQs,
                pmgrGateCount: gfxPMGR.count,
                mmioApertures: [
                    span("gfx-asc", gfxASC.windows[0]),
                    span("sgx-core", sgxCoreWindow),
                    span("sgx-fender", sgxFenderWindow),
                ]
            ),
            DomainBoundary(
                domain: "dcp-display-worker-vm",
                processRole: "vphone-hv --dcp-worker",
                privateIPABase: hex(VPhoneASCPreload.isolatedBase),
                sharedMemoryMechanism: "read-only DART Mach memory entry + AF_UNIX AFK/VSync -> VPhoneDisplaySink",
                iommuClient: "mapper-dcp (sid 5) + mapper-disp0 (sid 0/4)",
                ascDevice: "dcp",
                aicInterrupts: dcpDomainIRQs,
                pmgrGateCount: dcpPMGR.count,
                mmioApertures: [
                    span("dcp", dcpASC.windows[0]),
                    span("disp0", disp0.windows[0]),
                    span("smc", smc.windows[0]),
                ]
            ),
        ]
    }
}

// MARK: - Coupled AP + AGX + DCP Power / Reset State Machine & Host Display Sink Bridge

/// Coordinates the coupled AP PMGR / ASCv4 / AGX / DCP power & reset lifecycles
/// and fences every completed DCP scanout frame delivered into `VPhoneDisplaySink`.
final class VPhoneT8110RuntimeCoordinator {
    enum AGXState: String, Encodable, Equatable {
        case poweredOff
        case pmgrPowered
        case rtkitBooting
        case rtkitOnline
        case agxActive
        case agxQuiescing
        case agxQuiesced
        case agxColdResetWaking
        case agxFaultOrHalted
    }

    enum DCPState: String, Encodable, Equatable {
        case poweredOff
        case pmgrPowered
        case rtkitOnline
        case panelPowered
        case modeReady
        case scanningOut
        case panelSleeping
    }

    struct FramePublication: Encodable, Equatable {
        let frameIndex: Int
        let swapID: UInt32
        let agxEpoch: UInt64
        let displayEpoch: UInt64
        let agxRenderTargetAddress: String
        let dcpPlaneAddress: String
        let width: Int
        let height: Int
        let scanoutStride: Int
        let iosurfaceExported: Bool
        let iosurfaceBytesPerRow: Int?
        let cgImageExported: Bool
        let exportedPixelSHA256: String
        let bytesMatchedScanout: Bool
    }

    struct Report: Encodable, Equatable {
        let topology: VPhoneT8110RuntimeTopology?
        let finalAGXState: AGXState
        let finalDCPState: DCPState
        let agxEpoch: UInt64
        let displayEpoch: UInt64
        let agxColdResets: Int
        let agxHardResets: Int
        let dcpResets: Int
        let dcpSleepCycles: Int
        let hostSinkPowered: Bool
        let hostSinkUIVisible: Bool
        let hostSinkWidth: Int
        let hostSinkHeight: Int
        let hostSinkAcceptedFrames: UInt64
        let hostSinkRejectedFrames: UInt64
        let distinctIOSurfaceExportsVerified: Bool
        let agxTransitions: [String]
        let dcpTransitions: [String]
        let publications: [FramePublication]
        let multiprocessCluster: VPhoneT8110MultiprocessClusterReport?
    }

    let topology: VPhoneT8110RuntimeTopology?
    let sink: VPhoneDisplaySink
    private(set) var multiprocessCluster: VPhoneT8110MultiprocessClusterReport?
    private(set) var agxState: AGXState = .poweredOff
    private(set) var dcpState: DCPState = .poweredOff
    private(set) var agxEpoch: UInt64 = 1
    private(set) var displayEpoch: UInt64
    private(set) var agxColdResets = 0
    private(set) var agxHardResets = 0
    private(set) var dcpResets = 0
    private(set) var dcpSleepCycles = 0
    private(set) var modeWidth: Int = 0
    private(set) var modeHeight: Int = 0
    private(set) var agxTransitions: [String] = ["poweredOff"]
    private(set) var dcpTransitions: [String] = ["poweredOff"]
    private(set) var publications: [FramePublication] = []
    private var retainedExportsForPoolCheck: [IOSurfaceRef] = []
    private(set) var distinctIOSurfaceExportsVerified = false

    init(topology: VPhoneT8110RuntimeTopology? = nil, sink: VPhoneDisplaySink) {
        self.topology = topology
        self.sink = sink
        sink.setPowered(false)
        displayEpoch = sink.epoch
    }

    deinit {
        releaseRetainedExports()
    }

    private func releaseRetainedExports() {
        for surf in retainedExportsForPoolCheck {
            // ARC manages IOSurfaceRef in Swift 6 automatically; clearing the array drops retains.
            _ = surf
        }
        retainedExportsForPoolCheck.removeAll()
    }

    private func setAGX(_ next: AGXState) {
        agxState = next
        agxTransitions.append(next.rawValue)
    }

    private func setDCP(_ next: DCPState) {
        dcpState = next
        dcpTransitions.append(next.rawValue)
    }

    // MARK: - AGX Power & Reset Transitions

    func powerOnAGXPMGR(bus: VPhoneD16Bus? = nil) throws {
        guard agxState == .poweredOff else {
            throw VPhoneT8110Error("Cannot power on AGX PMGR from \(agxState.rawValue)")
        }
        try bus?.activate(.graphics)
        setAGX(.pmgrPowered)
    }

    func startAGXRTKit() throws {
        guard agxState == .pmgrPowered else {
            throw VPhoneT8110Error("AGX ASC CPU start requires active PMGR gates (currently \(agxState.rawValue))")
        }
        setAGX(.rtkitBooting)
    }

    func completeAGXRTKitOnline() throws {
        guard agxState == .rtkitBooting || agxState == .agxColdResetWaking else {
            throw VPhoneT8110Error("Unexpected AGX RTKit online transition from \(agxState.rawValue)")
        }
        setAGX(.rtkitOnline)
    }

    func activateAGXWorkloadEngine() throws {
        guard agxState == .rtkitOnline || agxState == .agxFaultOrHalted else {
            throw VPhoneT8110Error("AGX engine activation requires RTKit online or fault recovery (currently \(agxState.rawValue))")
        }
        setAGX(.agxActive)
    }

    func beginAGXIdleQuiesce() throws {
        guard agxState == .agxActive || agxState == .rtkitOnline else {
            throw VPhoneT8110Error("AGX quiesce requires online/active firmware (currently \(agxState.rawValue))")
        }
        setAGX(.agxQuiescing)
    }

    func completeAGXIdleQuiesce() throws {
        guard agxState == .agxQuiescing else {
            throw VPhoneT8110Error("AGX quiesce ACK without pending quiesce request")
        }
        setAGX(.agxQuiesced)
    }

    /// Cold-reset resume (`hv_vcpu` recreated at `resetIPA`, `0xbaadf1ac` -> `0x1a2c GENTER #1`).
    /// Optionally advances the host display sink epoch so pre-reset in-flight frame callbacks are fenced.
    @discardableResult
    func beginAGXColdResetWake(fenceDisplaySink: Bool) throws -> (agxEpoch: UInt64, displayEpoch: UInt64) {
        guard agxState == .agxQuiesced else {
            throw VPhoneT8110Error("AGX cold-reset wake requires quiesced firmware (currently \(agxState.rawValue))")
        }
        agxColdResets += 1
        agxEpoch &+= 1
        if fenceDisplaySink {
            displayEpoch = sink.advanceEpoch(clearFrame: false)
        }
        setAGX(.agxColdResetWaking)
        return (agxEpoch, displayEpoch)
    }

    func enterAGXFaultOrHalt() throws {
        guard agxState == .agxActive else {
            throw VPhoneT8110Error("AGX fault/halt requires active workload state (currently \(agxState.rawValue))")
        }
        setAGX(.agxFaultOrHalted)
    }

    /// Hard ASC stop (`CPU_CONTROL +0x44 = 0`) or PMGR gate power-off (`mode = 0`).
    @discardableResult
    func hardResetAGX(pmgrOff: Bool, fenceDisplaySink: Bool = true) -> UInt64 {
        agxHardResets += 1
        agxEpoch &+= 1
        if fenceDisplaySink {
            displayEpoch = sink.advanceEpoch(clearFrame: false)
        }
        setAGX(pmgrOff ? .poweredOff : .pmgrPowered)
        return agxEpoch
    }

    // MARK: - DCP Power, Mode, Sleep/Wake & Reset Transitions

    func powerOnDCPPMGR(bus: VPhoneD16Bus? = nil) throws {
        guard dcpState == .poweredOff else {
            throw VPhoneT8110Error("Cannot power on DCP PMGR from \(dcpState.rawValue)")
        }
        try bus?.activate(.display)
        setDCP(.pmgrPowered)
    }

    func completeDCPRTKitOnline() throws {
        guard dcpState == .pmgrPowered else {
            throw VPhoneT8110Error("DCP RTKit online requires active DISP0_CPU0 PMGR path (currently \(dcpState.rawValue))")
        }
        setDCP(.rtkitOnline)
    }

    func completeDCPPanelPowerOn() throws {
        guard dcpState == .rtkitOnline || dcpState == .panelSleeping else {
            throw VPhoneT8110Error("DCP PANEL_ON requires RTKit online or sleeping panel (currently \(dcpState.rawValue))")
        }
        setDCP(.panelPowered)
    }

    func lockDCPDisplayMode(width: Int, height: Int) throws {
        guard dcpState == .panelPowered || dcpState == .modeReady || dcpState == .scanningOut else {
            throw VPhoneT8110Error("DCP SET_MODE requires powered panel (currently \(dcpState.rawValue))")
        }
        guard width > 0, height > 0, width <= 16384, height <= 16384 else {
            throw VPhoneT8110Error("Invalid DCP display mode \(width)x\(height)")
        }
        modeWidth = width
        modeHeight = height
        sink.setPowered(true)
        setDCP(.modeReady)
    }

    func sleepDCPPanel() throws {
        guard dcpState == .modeReady || dcpState == .scanningOut || dcpState == .panelPowered else {
            throw VPhoneT8110Error("Cannot sleep DCP panel from \(dcpState.rawValue)")
        }
        dcpSleepCycles += 1
        sink.setPowered(false)
        displayEpoch = sink.advanceEpoch(clearFrame: false)
        setDCP(.panelSleeping)
    }

    @discardableResult
    func hardResetDCP(pmgrOff: Bool, clearSinkFrame: Bool) -> UInt64 {
        dcpResets += 1
        modeWidth = 0
        modeHeight = 0
        sink.setPowered(false)
        displayEpoch = sink.advanceEpoch(clearFrame: clearSinkFrame)
        setDCP(pmgrOff ? .poweredOff : .pmgrPowered)
        return displayEpoch
    }

    // MARK: - Epoch-Fenced DCP -> VPhoneDisplaySink Publication

    /// Attempts to submit a frame using an explicit (potentially stale) epoch,
    /// returning `false` when fenced out by `VPhoneDisplaySink` or state guards.
    func trySubmitRawFrameToSink(pixels: Data, width: Int, height: Int, stride: Int, epoch: UInt64) -> Bool {
        pixels.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return false }
            return sink.submitBGRA8(
                bytes: base,
                length: UInt(pixels.count),
                width: UInt32(width),
                height: UInt32(height),
                stride: UInt32(stride),
                epoch: epoch
            )
        }
    }

    /// Publishes a DART-DCP verified scanout frame into `VPhoneDisplaySink` and
    /// verifies byte-exact host readback across `IOSurface` (when available) and `CGImage`.
    @discardableResult
    func publishDCPScanout(
        frameIndex: Int,
        swapID: UInt32,
        agxRenderTargetAddress: UInt64,
        dcpLayerAddress: UInt64,
        planeFirstAddress: UInt64,
        planeSecondAddress: UInt64,
        surface: VPhoneFrameSurface,
        pixels: Data
    ) throws -> FramePublication {
        guard agxState == .agxActive else {
            throw VPhoneT8110Error("Cannot publish AGX->DCP frame while AGX is \(agxState.rawValue)")
        }
        guard dcpState == .modeReady || dcpState == .scanningOut else {
            throw VPhoneT8110Error("Cannot publish DCP scanout while DCP is \(dcpState.rawValue)")
        }
        guard surface.isBGRA,
              surface.width == modeWidth,
              surface.height == modeHeight,
              dcpLayerAddress == surface.address,
              planeFirstAddress == surface.address,
              planeSecondAddress == surface.address,
              pixels.count == (try surface.byteCount()) else {
            throw VPhoneT8110Error("DCP plane descriptor mismatch during host sink publication")
        }

        let accepted = trySubmitRawFrameToSink(
            pixels: pixels,
            width: surface.width,
            height: surface.height,
            stride: surface.stride,
            epoch: displayEpoch
        )
        guard accepted else {
            throw VPhoneT8110Error("Host VPhoneDisplaySink rejected current epoch \(displayEpoch) frame \(frameIndex)")
        }
        if dcpState != .scanningOut {
            setDCP(.scanningOut)
        }

        let expectedTight = Self.extractTightBGRA8(from: pixels, width: surface.width, height: surface.height, stride: surface.stride)
        let expectedSHA = Self.sha256Hex(expectedTight)

        // 1. Verify IOSurface export & concurrent retention pool isolation when IOSurface is available.
        var iosurfaceExported = false
        var iosurfacePitch: Int?
        var surfaceMatched = true
        if let exportedSurface = sink.copyIOSurface() {
            iosurfaceExported = true
            let pitch = IOSurfaceGetBytesPerRow(exportedSurface)
            iosurfacePitch = pitch
            guard IOSurfaceGetWidth(exportedSurface) == surface.width,
                  IOSurfaceGetHeight(exportedSurface) == surface.height,
                  pitch == ((surface.width * 4 + 63) & ~63),
                  IOSurfaceLock(exportedSurface, .readOnly, nil) == kIOReturnSuccess else {
                throw VPhoneT8110Error("Exported host IOSurface dimensions or lock failed")
            }
            let base = IOSurfaceGetBaseAddress(exportedSurface)
            let exportedData = Data(bytes: base, count: pitch * surface.height)
            IOSurfaceUnlock(exportedSurface, .readOnly, nil)
            let tight = Self.extractTightBGRA8(from: exportedData, width: surface.width, height: surface.height, stride: pitch)
            surfaceMatched = (tight == expectedTight)

            // Hold up to 2 consecutive surfaces simultaneously to prove pool non-overwrite.
            retainedExportsForPoolCheck.append(exportedSurface)
            if retainedExportsForPoolCheck.count >= 2 {
                let ids = Set(retainedExportsForPoolCheck.map { IOSurfaceGetID($0) })
                if ids.count == retainedExportsForPoolCheck.count {
                    distinctIOSurfaceExportsVerified = true
                }
                if retainedExportsForPoolCheck.count > 2 {
                    retainedExportsForPoolCheck.removeFirst()
                }
            }
        }

        // 2. Verify CGImage export (exercises headless screenshot / PNG capture path).
        guard let cgImage = sink.copyCGImage(),
              cgImage.width == surface.width,
              cgImage.height == surface.height else {
            throw VPhoneT8110Error("Host VPhoneDisplaySink copyCGImage failed on frame \(frameIndex)")
        }
        let cgTight = try Self.extractTightBGRA8(from: cgImage)
        let cgSHA = Self.sha256Hex(cgTight)
        let matched = surfaceMatched && (cgSHA == expectedSHA)
        guard matched else {
            throw VPhoneT8110Error("Host VPhoneDisplaySink pixel readback diverged from DART-DCP scanout on frame \(frameIndex)")
        }

        func hex(_ v: UInt64) -> String { "0x" + String(v, radix: 16) }
        let record = FramePublication(
            frameIndex: frameIndex,
            swapID: swapID,
            agxEpoch: agxEpoch,
            displayEpoch: displayEpoch,
            agxRenderTargetAddress: hex(agxRenderTargetAddress),
            dcpPlaneAddress: hex(planeFirstAddress),
            width: surface.width,
            height: surface.height,
            scanoutStride: surface.stride,
            iosurfaceExported: iosurfaceExported,
            iosurfaceBytesPerRow: iosurfacePitch,
            cgImageExported: true,
            exportedPixelSHA256: cgSHA,
            bytesMatchedScanout: matched
        )
        publications.append(record)
        return record
    }

    func attachMultiprocessClusterReport(_ cluster: VPhoneT8110MultiprocessClusterReport) {
        multiprocessCluster = cluster
    }

    @discardableResult
    func publishZeroCopyDCPScanout(
        frameIndex: Int,
        swapID: UInt32,
        agxRenderTargetAddress: UInt64,
        dcpLayerAddress: UInt64,
        planeFirstAddress: UInt64,
        planeSecondAddress: UInt64,
        surface: VPhoneFrameSurface,
        sharedDRAM: VPhoneT8110SharedDRAM,
        offset: Int
    ) throws -> FramePublication {
        let byteCount = try surface.byteCount()
        let zeroCopyPixels = try sharedDRAM.readBytes(at: offset, count: byteCount)
        return try publishDCPScanout(
            frameIndex: frameIndex,
            swapID: swapID,
            agxRenderTargetAddress: agxRenderTargetAddress,
            dcpLayerAddress: dcpLayerAddress,
            planeFirstAddress: planeFirstAddress,
            planeSecondAddress: planeSecondAddress,
            surface: surface,
            pixels: zeroCopyPixels
        )
    }

    func report() -> Report {
        Report(
            topology: topology,
            finalAGXState: agxState,
            finalDCPState: dcpState,
            agxEpoch: agxEpoch,
            displayEpoch: displayEpoch,
            agxColdResets: agxColdResets,
            agxHardResets: agxHardResets,
            dcpResets: dcpResets,
            dcpSleepCycles: dcpSleepCycles,
            hostSinkPowered: sink.isPowered,
            hostSinkUIVisible: sink.isUIVisible,
            hostSinkWidth: Int(sink.width),
            hostSinkHeight: Int(sink.height),
            hostSinkAcceptedFrames: sink.frameCount,
            hostSinkRejectedFrames: sink.rejectedFrameCount,
            distinctIOSurfaceExportsVerified: distinctIOSurfaceExportsVerified,
            agxTransitions: agxTransitions,
            dcpTransitions: dcpTransitions,
            publications: publications,
            multiprocessCluster: multiprocessCluster
        )
    }

    // MARK: - Deterministic Tight-Row Pixel Digest Helpers

    private static func extractTightBGRA8(from data: Data, width: Int, height: Int, stride: Int) -> Data {
        let rowBytes = width * 4
        if stride == rowBytes && data.count == rowBytes * height {
            return data
        }
        var out = Data(count: rowBytes * height)
        data.withUnsafeBytes { src in
            out.withUnsafeMutableBytes { dst in
                guard let s = src.baseAddress, let d = dst.baseAddress else { return }
                for y in 0 ..< height {
                    (d + y * rowBytes).copyMemory(from: s + y * stride, byteCount: rowBytes)
                }
            }
        }
        return out
    }

    private static func extractTightBGRA8(from image: CGImage) throws -> Data {
        let w = image.width, h = image.height
        let rowBytes = w * 4
        var out = Data(count: rowBytes * h)
        guard let cs = CGColorSpace(name: CGColorSpace.sRGB) else {
            throw VPhoneT8110Error("Unavailable sRGB color space")
        }
        let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.noneSkipFirst.rawValue
        let ok = out.withUnsafeMutableBytes { dst -> Bool in
            guard let base = dst.baseAddress,
                  let ctx = CGContext(data: base, width: w, height: h, bitsPerComponent: 8,
                                      bytesPerRow: rowBytes, space: cs, bitmapInfo: bitmapInfo) else {
                return false
            }
            ctx.interpolationQuality = .none
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard ok else { throw VPhoneT8110Error("Failed to read back CGImage pixels") }
        // Normalize alpha byte to 0xFF (kCGImageAlphaNoneSkipFirst stores XRGB in little-endian BGRX).
        out.withUnsafeMutableBytes { dst in
            let bytes = dst.bindMemory(to: UInt8.self)
            for i in stride(from: 3, to: bytes.count, by: 4) {
                bytes[i] = 0xFF
            }
        }
        return out
    }

    private static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}
