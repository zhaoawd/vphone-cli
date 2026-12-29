import Foundation

func testT8110RuntimeIntegration() throws {
    // 1. Headless CPU-capable sink works deterministically even in Metal-less sandboxes.
    let sink = VPhoneDisplaySink(device: nil, width: 1125, height: 2436)
    let coordinator = VPhoneT8110RuntimeCoordinator(topology: nil, sink: sink)

    try check(!sink.isPowered && coordinator.agxState == .poweredOff && coordinator.dcpState == .poweredOff)
    try check(coordinator.agxEpoch == 1 && coordinator.displayEpoch == 1)

    // Illegal order checks: cannot start ASC RTKit before PMGR, cannot lock mode before PANEL_ON.
    try rejects { try coordinator.startAGXRTKit() }
    try rejects { try coordinator.completeDCPRTKitOnline() }
    try rejects { try coordinator.lockDCPDisplayMode(width: 64, height: 32) }

    // Legal boot progression for AGX & DCP.
    try coordinator.powerOnAGXPMGR()
    try coordinator.startAGXRTKit()
    try coordinator.completeAGXRTKitOnline()
    try coordinator.activateAGXWorkloadEngine()

    try coordinator.powerOnDCPPMGR()
    try coordinator.completeDCPRTKitOnline()
    try coordinator.completeDCPPanelPowerOn()
    try coordinator.lockDCPDisplayMode(width: 64, height: 32)
    try check(sink.isPowered)

    // Hidden window preserves capture ownership.
    sink.setUIVisible(false)
    try check(!sink.isUIVisible)

    let surface0 = VPhoneFrameSurface(address: 0x9_0001_0000, width: 64, height: 32, stride: 256)
    var pixels0 = Data(count: 256 * 32)
    for i in stride(from: 0, to: pixels0.count, by: 4) {
        pixels0[i + 0] = UInt8((i / 4) & 0xFF)
        pixels0[i + 1] = 0x5A
        pixels0[i + 2] = 0xA5
        pixels0[i + 3] = 0xFF
    }

    // Mismatched plane address must reject before touching sink.
    try rejects {
        try coordinator.publishDCPScanout(
            frameIndex: 0, swapID: 1,
            agxRenderTargetAddress: 0x1_0001_0000,
            dcpLayerAddress: surface0.address,
            planeFirstAddress: surface0.address + 0x4000,
            planeSecondAddress: surface0.address,
            surface: surface0, pixels: pixels0
        )
    }
    try check(sink.frameCount == 0)

    let pub0 = try coordinator.publishDCPScanout(
        frameIndex: 0, swapID: 1,
        agxRenderTargetAddress: 0x1_0001_0000,
        dcpLayerAddress: surface0.address,
        planeFirstAddress: surface0.address,
        planeSecondAddress: surface0.address,
        surface: surface0, pixels: pixels0
    )
    try check(pub0.bytesMatchedScanout && pub0.cgImageExported && sink.frameCount == 1)
    try check(coordinator.dcpState == .scanningOut)

    // AGX idle quiesce -> cold-reset wake with display epoch fencing.
    try coordinator.beginAGXIdleQuiesce()
    try rejects {
        try coordinator.publishDCPScanout(
            frameIndex: 1, swapID: 2,
            agxRenderTargetAddress: 0x1_0002_0000,
            dcpLayerAddress: surface0.address,
            planeFirstAddress: surface0.address,
            planeSecondAddress: surface0.address,
            surface: surface0, pixels: pixels0
        )
    }
    try coordinator.completeAGXIdleQuiesce()
    let epochs = try coordinator.beginAGXColdResetWake(fenceDisplaySink: true)
    try check(epochs.agxEpoch == 2 && epochs.displayEpoch == 2)

    // Stale pre-reset epoch=1 frame callback must be rejected by VPhoneDisplaySink.
    try check(!coordinator.trySubmitRawFrameToSink(pixels: pixels0, width: 64, height: 32, stride: 256, epoch: 1))
    try check(sink.rejectedFrameCount == 1 && sink.frameCount == 1)

    // Complete wake -> fault/halt recovery -> post-reset Frame 1 publication under epoch=2.
    try coordinator.completeAGXRTKitOnline()
    try coordinator.activateAGXWorkloadEngine()
    try coordinator.enterAGXFaultOrHalt()
    try coordinator.activateAGXWorkloadEngine()

    let surface1 = VPhoneFrameSurface(address: 0x9_0101_0000, width: 64, height: 32, stride: 256)
    var pixels1 = Data(count: 256 * 32)
    for i in stride(from: 0, to: pixels1.count, by: 4) {
        pixels1[i + 0] = 0xCC
        pixels1[i + 1] = UInt8((i / 8) & 0xFF)
        pixels1[i + 2] = 0x33
        pixels1[i + 3] = 0xFF
    }
    let pub1 = try coordinator.publishDCPScanout(
        frameIndex: 1, swapID: 2,
        agxRenderTargetAddress: 0x1_0002_0000,
        dcpLayerAddress: surface1.address,
        planeFirstAddress: surface1.address,
        planeSecondAddress: surface1.address,
        surface: surface1, pixels: pixels1
    )
    try check(pub1.bytesMatchedScanout && pub1.exportedPixelSHA256 != pub0.exportedPixelSHA256)
    try check(sink.frameCount == 2 && sink.rejectedFrameCount == 1)

    // DCP panel sleep -> wake cycle & hard reset fencing.
    try coordinator.sleepDCPPanel()
    try check(!sink.isPowered && coordinator.dcpState == .panelSleeping && coordinator.displayEpoch == 3)
    try check(!coordinator.trySubmitRawFrameToSink(pixels: pixels1, width: 64, height: 32, stride: 256, epoch: 3))
    try check(sink.rejectedFrameCount == 2)

    try coordinator.completeDCPPanelPowerOn()
    try coordinator.lockDCPDisplayMode(width: 64, height: 32)
    try check(sink.isPowered && coordinator.dcpState == .modeReady)

    let hardEpoch = coordinator.hardResetDCP(pmgrOff: true, clearSinkFrame: true)
    try check(hardEpoch == 4 && coordinator.dcpState == .poweredOff && !sink.isPowered)
    _ = coordinator.hardResetAGX(pmgrOff: true, fenceDisplaySink: false)
    try check(coordinator.agxState == .poweredOff && coordinator.agxHardResets == 1 && coordinator.agxColdResets == 1)

    let summary = coordinator.report()
    try check(summary.publications.count == 2 && summary.hostSinkAcceptedFrames == 2 && summary.hostSinkRejectedFrames == 2)
    sink.invalidate()
    print("Verified T8110 three-domain power/reset state machine, epoch fencing and host VPhoneDisplaySink bridge")
}

func testT8110BoardRuntimeTopology(_ board: VPhoneD16Board) throws {
    let topology = try VPhoneT8110RuntimeTopology(board: board)
    try check(topology.canvasWidth == 1125 && topology.canvasHeight == 2436)
    try check(topology.bootModeWidth == 1080 && topology.bootModeHeight == 2340 && topology.bootRefreshHz == 60)
    try check(topology.requiresIsolatedCoprocessorVMs && topology.usesUserspaceAIC2)
    try check(topology.sgxSuperApertureContainsGFXASC && topology.dartDisplaySharedFaultIRQ == 469)
    try check(topology.mmioWindowsDisjoint && topology.aicInterruptsDisjoint)
    try check(topology.domains.count == 3)
    try check(topology.domains[0].domain == "ap-main-vm" && topology.domains[1].ascDevice == "gfx-asc" && topology.domains[2].ascDevice == "dcp")

    let bus = try VPhoneD16Bus(board: board)
    let sink = VPhoneDisplaySink(device: nil, width: UInt32(board.width), height: UInt32(board.height))
    let coordinator = VPhoneT8110RuntimeCoordinator(topology: topology, sink: sink)
    try coordinator.powerOnAGXPMGR(bus: bus)
    try coordinator.powerOnDCPPMGR(bus: bus)
    try check(coordinator.agxState == .pmgrPowered && coordinator.dcpState == .pmgrPowered)
    sink.invalidate()
    print("Verified D16AP board runtime topology, PMGR gate activation and disjoint MMIO/AIC2 boundaries")
}

func testT8110MultiprocessBusBridge(_ board: VPhoneD16Board) throws {
    let sharedDRAM = try VPhoneT8110SharedDRAM(byteCount: 2 << 20)
    let gfxWorker = try VPhoneT8110CoprocWorker(role: .gfx, sharedDRAM: sharedDRAM, member: "a000")
    let dcpWorker = try VPhoneT8110CoprocWorker(role: .dcp, sharedDRAM: sharedDRAM, member: "dcp")

    let apPID = getpid()
    try check(gfxWorker.pid > 0 && dcpWorker.pid > 0 &&
              gfxWorker.pid != apPID && dcpWorker.pid != apPID && gfxWorker.pid != dcpWorker.pid)
    try check(gfxWorker.writableMapped && !dcpWorker.writableMapped && dcpWorker.roUpgradeRejected)

    let bus = try VPhoneD16Bus(board: board)
    try bus.attachRemoteWorker(gfxWorker, for: .graphics)
    try bus.attachRemoteWorker(dcpWorker, for: .display)
    try bus.activate(.graphics)
    try bus.activate(.display)

    guard let gfxDev = board.devices["gfx-asc"],
          let dcpDev = board.devices["dcp"],
          let gfxIRQ = gfxDev.interrupts.first,
          let dcpIRQ = dcpDev.interrupts.first else {
        throw TestFailure("Missing D16AP gfx-asc or dcp interrupts")
    }
    try bus.write(board.aic.base + 0x14, size: 4, value: 1)
    try bus.write(board.aic.base + VPhoneAIC2.maskClear + UInt64((gfxIRQ / 32) * 4), size: 4, value: UInt64(1 << (gfxIRQ % 32)))
    try bus.write(board.aic.base + VPhoneAIC2.maskClear + UInt64((dcpIRQ / 32) * 4), size: 4, value: UInt64(1 << (dcpIRQ % 32)))

    try bus.write(gfxDev.base + 0xA80, size: 4, value: 1 << 17)
    try bus.write(gfxDev.base + 0x44, size: 4, value: 0x10)
    try bus.write(dcpDev.base + 0xA80, size: 4, value: 1 << 17)
    try bus.write(dcpDev.base + 0x44, size: 4, value: 0x10)
    try check(bus.irq)

    let ev0 = UInt32(try bus.read(board.aic.base + VPhoneAIC2.event, size: 4) & 0xFFFF)
    let ev1 = UInt32(try bus.read(board.aic.base + VPhoneAIC2.event, size: 4) & 0xFFFF)
    try check([ev0, ev1].sorted() == [dcpIRQ, gfxIRQ].sorted())

    for dev in [gfxDev, dcpDev] {
        let msg = try bus.read(dev.base + 0x8800, size: 8)
        let ep = try bus.read(dev.base + 0x8810, size: 8)
        try check(msg == ((1 << 52) | 0x000C_000C) && ep == 0)
    }
    try check(!(try bus.irq))

    let surface = VPhoneFrameSurface(address: 0x9_0001_0000, width: 64, height: 32, stride: 256)
    var pixels = Data(count: 256 * 32)
    for i in stride(from: 0, to: pixels.count, by: 4) {
        pixels[i + 0] = UInt8((i / 4) & 0xFF)
        pixels[i + 1] = 0x77
        pixels[i + 2] = 0x33
        pixels[i + 3] = 0xFF
    }
    try sharedDRAM.writeBytes(pixels, at: 0x4000)
    var stampCmd = Data(count: 16)
    stampCmd.putLE(UInt64(0x4000), at: 0)
    stampCmd.putLE(UInt64(0xFFAA_5511_FF22_88CC), at: 8)
    _ = try gfxWorker.customRPC(stampCmd)

    let scReq = vphone_t8110_scanout_t(
        shared_ram_offset: 0x4000,
        dcp_layer_iova: surface.address,
        plane_first_iova: surface.address,
        plane_second_iova: surface.address,
        agx_render_iova: 0x1_0001_0000,
        frame_index: 0,
        swap_id: 1,
        width: 64,
        height: 32,
        stride: 256,
        pixel_format: UInt32(VPHONE_DISPLAY_PIXEL_BGRA8_UNORM.rawValue),
        reserved: 0
    )
    let (_, scEpoch) = try dcpWorker.verifyScanout(scReq)
    try check(scEpoch == 1)

    let sink = VPhoneDisplaySink(device: nil, width: 64, height: 32)
    let coordinator = VPhoneT8110RuntimeCoordinator(topology: nil, sink: sink)
    try coordinator.powerOnAGXPMGR()
    try coordinator.startAGXRTKit()
    try coordinator.completeAGXRTKitOnline()
    try coordinator.activateAGXWorkloadEngine()
    try coordinator.powerOnDCPPMGR()
    try coordinator.completeDCPRTKitOnline()
    try coordinator.completeDCPPanelPowerOn()
    try coordinator.lockDCPDisplayMode(width: 64, height: 32)
    let pub = try coordinator.publishZeroCopyDCPScanout(
        frameIndex: 0, swapID: 1,
        agxRenderTargetAddress: 0x1_0001_0000,
        dcpLayerAddress: surface.address,
        planeFirstAddress: surface.address,
        planeSecondAddress: surface.address,
        surface: surface, sharedDRAM: sharedDRAM, offset: 0x4000
    )
    try check(pub.bytesMatchedScanout && sink.frameCount == 1)

    _ = try dcpWorker.coldReset()
    try check(dcpWorker.tryVerifyStaleScanout(scReq, staleEpoch: 1))

    try gfxWorker.shutdown()
    try dcpWorker.shutdown()
    sink.invalidate()
    print("Verified 3-process T8110 VPhoneD16Bus PMGR/ASCv4/AIC2 bridge, RO DRAM enforcement and zero-copy scanout")
}
