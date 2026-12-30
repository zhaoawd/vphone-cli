import Darwin
import Foundation

// MARK: - Live Three-Process (--gfx-worker + --dcp-worker + AP Coordinator) Firmware Runner

enum VPhoneT8110LabWorkers {
    private struct WorkerCommand: Codable {
        let op: String
        let modeRaw: String?
        let width: Int?
        let height: Int?
        let stride: Int?
        let slot0Offset: Int?
        let slot1Offset: Int?
    }

    private struct GFXFrameMeta: Codable {
        let frameIndex: Int
        let agxAddress: UInt64
        let agxSHA256: String
        let sharedRAMOffset: Int
        let byteCount: Int
        let layerRect: [Int]
    }

    private struct DCPSwapMeta: Codable {
        let swapID: Int
        let sequence: Int
        let writes: Int
        let firstAddress: UInt64
        let secondAddress: UInt64
        let endResult: UInt32
        let txCursor: Int
        let rxCursor: Int
        let checkedBytes: Int
        let cornerPixelBGRA: UInt32
        let centerPixelBGRA: UInt32
        let scanoutSHA256: String
        let dcpStop: String?
        let dcpChangedTextPages: Int?
    }

    /// Thread-safe state box owned by one child worker process (`--gfx-worker` or `--dcp-worker`).
    private final class WorkerSessionState: @unchecked Sendable {
        private let lock = NSLock()

        // GFX worker state
        private let gfxFrame0ReadySem = DispatchSemaphore(value: 0)
        private let gfxFrame1ResumeSem = DispatchSemaphore(value: 0)
        private let gfxFinishedSem = DispatchSemaphore(value: 0)
        private var gfxFrame0Meta: GFXFrameMeta?
        private var gfxFrame1Meta: GFXFrameMeta?
        private var gfxObservationJSON: Data?
        private var gfxError: Error?
        private var gfxVMRunning = false

        // DCP worker state
        private let dcpSwap0ReadySem = DispatchSemaphore(value: 0)
        private let dcpSwap1ResumeSem = DispatchSemaphore(value: 0)
        private let dcpFinishedSem = DispatchSemaphore(value: 0)
        private var dcpSlot1Offset: Int = VPhoneT8110SharedDRAM.slot1Offset
        private var dcpLayerRect: [Int] = []
        private var dcpSwap0Meta: DCPSwapMeta?
        private var dcpSwap1Meta: DCPSwapMeta?
        private var dcpError: Error?
        private var dcpVMRunning = false

        func handleCustomCommand(
            env: vphone_t8110_worker_env_t,
            cmdData: Data
        ) throws -> Data {
            let cmd = try JSONDecoder().decode(WorkerCommand.self, from: cmdData)
            switch cmd.op {
            case "gfx.start_frame0":
                return try startGFXAndRenderFrame0(env: env, cmd: cmd)
            case "gfx.finish_frame1":
                return try resumeGFXAndRenderFrame1()
            case "dcp.swap0":
                return try startDCPAndSwap0(env: env, cmd: cmd)
            case "dcp.swap1":
                return try resumeDCPAndSwap1(cmd: cmd)
            case "vm.is_live":
                let live = lock.withLock { env.role == VPHONE_T8110_WORKER_GFX ? gfxVMRunning : dcpVMRunning }
                return try JSONEncoder().encode(["live": live])
            default:
                throw VPhoneT8110Error("Unknown T8110 worker op \(cmd.op)")
            }
        }

        private func startGFXAndRenderFrame0(env: vphone_t8110_worker_env_t, cmd: WorkerCommand) throws -> Data {
            guard env.role == VPHONE_T8110_WORKER_GFX,
                  let sharedRAM = env.shared_ram,
                  let fwCStr = env.fw_dir,
                  let memberCStr = env.member,
                  let modeRaw = cmd.modeRaw,
                  let mode = VPhoneH26ASCEntry.Mode(rawValue: modeRaw),
                  let width = cmd.width, let height = cmd.height, let stride = cmd.stride,
                  let slot0Offset = cmd.slot0Offset, let slot1Offset = cmd.slot1Offset else {
                throw VPhoneT8110Error("Invalid --gfx-worker start_frame0 arguments")
            }
            let dir = URL(fileURLWithPath: String(cString: fwCStr), isDirectory: true)
            let memberName = String(cString: memberCStr)
            let board = try VPhoneD16Board(directory: dir)
            let images = try VPhoneASCPreload.loadGFX(dir)
            guard let image = images.first(where: { $0.tag == memberName }) else {
                throw VPhoneT8110Error("Missing GFX firmware member \(memberName)")
            }
            let surface0 = VPhoneFrameSurface(address: 0x9_0001_0000, width: width, height: height, stride: stride)
            let surface1 = VPhoneFrameSurface(address: 0x9_0101_0000, width: width, height: height, stride: stride)
            let dramSize = Int(env.dram_size)
            nonisolated(unsafe) let rawDst = sharedRAM

            let thread = Thread { [weak self] in
                guard let self else { return }
                self.lock.withLock { self.gfxVMRunning = true }
                do {
                    let hooks = VPhoneH26ASCEntry.ExternalZeroCopyGFXHooks(
                        onFrame0Ready: { frame0 in
                            let (composited0, rect0) = try VPhoneGFXG14Bridge.compositeForBootDisplay(
                                agxPixels: frame0.pixels, target: surface0, sourceAddress: frame0.address)
                            guard slot0Offset >= 0, composited0.count <= dramSize - slot0Offset else {
                                throw VPhoneT8110Error("--gfx-worker slot0 shared DRAM overflow")
                            }
                            composited0.withUnsafeBytes { src in
                                _ = memcpy(rawDst + slot0Offset, src.baseAddress!, composited0.count)
                            }
                            let meta0 = GFXFrameMeta(
                                frameIndex: 0,
                                agxAddress: frame0.address,
                                agxSHA256: frame0.sha256,
                                sharedRAMOffset: slot0Offset,
                                byteCount: composited0.count,
                                layerRect: rect0
                            )
                            self.lock.withLock { self.gfxFrame0Meta = meta0 }
                            self.gfxFrame0ReadySem.signal()
                            // Park the live --gfx-worker HV VM at post-Frame-0 WFI until AP completes
                            // --dcp-worker Swap #1 + VPhoneDisplaySink Frame 0 + optional cold-reset command!
                            self.gfxFrame1ResumeSem.wait()
                        },
                        onFrame1Ready: { frame1 in
                            let (composited1, rect1) = try VPhoneGFXG14Bridge.compositeForBootDisplay(
                                agxPixels: frame1.pixels, target: surface1, sourceAddress: frame1.address)
                            guard slot1Offset >= 0, composited1.count <= dramSize - slot1Offset else {
                                throw VPhoneT8110Error("--gfx-worker slot1 shared DRAM overflow")
                            }
                            composited1.withUnsafeBytes { src in
                                _ = memcpy(rawDst + slot1Offset, src.baseAddress!, composited1.count)
                            }
                            let meta1 = GFXFrameMeta(
                                frameIndex: 1,
                                agxAddress: frame1.address,
                                agxSHA256: frame1.sha256,
                                sharedRAMOffset: slot1Offset,
                                byteCount: composited1.count,
                                layerRect: rect1
                            )
                            self.lock.withLock { self.gfxFrame1Meta = meta1 }
                        }
                    )
                    let obs = try VPhoneH26ASCEntry.run(
                        image, mode: mode, board: board, directory: dir, externalZeroCopyGFX: hooks)
                    let obsData = try JSONEncoder().encode(obs)
                    self.lock.withLock {
                        self.gfxVMRunning = false
                        self.gfxObservationJSON = obsData
                    }
                    self.gfxFinishedSem.signal()
                } catch {
                    self.lock.withLock {
                        self.gfxVMRunning = false
                        self.gfxError = error
                    }
                    self.gfxFrame0ReadySem.signal()
                    self.gfxFinishedSem.signal()
                }
            }
            thread.name = "vphone.t8110.gfx-worker"
            thread.start()

            guard gfxFrame0ReadySem.wait(timeout: .now() + .seconds(45)) == .success else {
                throw VPhoneT8110Error("--gfx-worker timed out rendering Frame 0")
            }
            let (meta0, err) = lock.withLock { (gfxFrame0Meta, gfxError) }
            if let err { throw err }
            guard let meta0 else { throw VPhoneT8110Error("Missing --gfx-worker Frame 0 metadata") }
            return try JSONEncoder().encode(meta0)
        }

        private func resumeGFXAndRenderFrame1() throws -> Data {
            gfxFrame1ResumeSem.signal()
            guard gfxFinishedSem.wait(timeout: .now() + .seconds(45)) == .success else {
                throw VPhoneT8110Error("--gfx-worker timed out rendering Frame 1")
            }
            let (meta1, obsJSON, err) = lock.withLock { (gfxFrame1Meta, gfxObservationJSON, gfxError) }
            if let err { throw err }
            guard let meta1, let obsJSON else {
                throw VPhoneT8110Error("Missing --gfx-worker Frame 1 metadata or observation JSON")
            }
            let metaData = try JSONEncoder().encode(meta1)
            var packet = Data(count: 4)
            packet.putLE(UInt32(metaData.count), at: 0)
            packet.append(metaData)
            packet.append(obsJSON)
            return packet
        }

        private func startDCPAndSwap0(env: vphone_t8110_worker_env_t, cmd: WorkerCommand) throws -> Data {
            guard env.role == VPHONE_T8110_WORKER_DCP,
                  let roRAM = env.shared_ram_ro,
                  let fwCStr = env.fw_dir,
                  let slot0Offset = cmd.slot0Offset,
                  let rect = cmd.width.flatMap({ w in cmd.height.map { h in [w, h] } }) else {
                throw VPhoneT8110Error("Invalid --dcp-worker swap0 arguments")
            }
            let dir = URL(fileURLWithPath: String(cString: fwCStr), isDirectory: true)
            let board = try VPhoneD16Board(directory: dir)
            let timing = try T8110Lab.bootTiming(dir, board)
            guard let pairSeries = VPhoneDCPAFK.Series(rawValue: 2) else {
                throw VPhoneT8110Error("Invalid 2-frame DCP series")
            }
            let dramSize = Int(env.dram_size)
            // Compute centered layerRect for corner/center pixel sampling matching compositeForBootDisplay.
            let scaledW = VPhoneGFXG14Bridge.renderWidth * 16
            let scaledH = VPhoneGFXG14Bridge.renderHeight * 16
            let originX = (rect[0] - scaledW) / 2
            let originY = (rect[1] - scaledH) / 2
            lock.withLock { dcpLayerRect = [originX, originY, scaledW, scaledH] }
            nonisolated(unsafe) let rawRO = roRAM

            let thread = Thread { [weak self] in
                guard let self else { return }
                self.lock.withLock { self.dcpVMRunning = true }
                do {
                    let trace = try VPhoneFrameTrace.diagnostic(board, timing: timing)
                    let memory = try VPhoneFrameMemory(trace, board: board, reserveDisplayIPC: true, doubleBuffered: true)
                    try memory.configureDisplay()
                    let uat = VPhoneDMA(memory.ram, .uat(contexts: trace.contexts, context: trace.context))
                    let frames = try VPhoneDCPBootFrame.bind(memory, buffers: [0, 1].map { index in
                        let target = memory.buffers[index].target
                        return (index, try uat.mapping(at: target.address, count: target.byteCount()).ranges)
                    })
                    let cycle = try VPhoneDCPBootCycle(memory, frames: frames, first: 0, series: pairSeries)
                    var pending: (frame: VPhoneDCPBootFrame, offset: Int)?
                    var completed = 0

                    let supply: VPhoneASCEntry.Redraw = { index, previous in
                        guard pending == nil, index == completed else {
                            throw VPhoneT8110Error("Overlapping zero-copy --dcp-worker layers")
                        }
                        if index == 1 {
                            // Park the live --dcp-worker HV VM at post-Swap-1 WFI while AP exports Frame 0,
                            // fences any --gfx-worker cold reset, and --gfx-worker renders Frame 1 into slot1!
                            self.dcpSwap1ResumeSem.wait()
                        }
                        let slot = index % 2
                        let offset = index == 0 ? slot0Offset : self.lock.withLock { self.dcpSlot1Offset }
                        let byteCount = try frames[slot].layer.surface.byteCount()
                        guard offset >= 0, byteCount <= dramSize - offset else {
                            throw VPhoneT8110Error("--dcp-worker RO shared DRAM read out of range")
                        }
                        let frame = try cycle.submit(index, buffer: slot, pages: frames[slot].pages, previous: previous) {
                            Data(bytes: rawRO + offset, count: byteCount)
                        }
                        pending = (frame, offset)
                        return frame
                    }

                    let reply: VPhoneASCEntry.SwapObserver = { afk, plane, _ in
                        guard let current = pending,
                              afk.timing == timing, afk.powerResult == 0, afk.modeResult == 0,
                              afk.layer == current.frame.layer, afk.layerResult == 0,
                              let status = afk.endResult, status == 0,
                              let id = afk.swapID, id == completed + 1, afk.priorCount == completed,
                              let firstAddr = plane.firstAddress, let secondAddr = plane.secondAddress,
                              let rx = afk.readCursor else {
                            throw VPhoneT8110Error("Unexpected zero-copy --dcp-worker SWAP_END reply")
                        }
                        let readback = try current.frame.read(plane)
                        let matched = readback.withUnsafeBytes { ptr in
                            memcmp(ptr.baseAddress!, rawRO + current.offset, readback.count) == 0
                        }
                        guard matched else {
                            throw VPhoneT8110Error("DART-DCP readback diverged from RO shared Mach DRAM at offset \(current.offset)")
                        }
                        let surface = current.frame.layer.surface
                        let lrect = self.lock.withLock { self.dcpLayerRect }
                        let cornerX = lrect[0], cornerY = lrect[1]
                        let centerX = cornerX + (VPhoneGFXG14Bridge.renderWidth / 2) * 16 + 8
                        let centerY = cornerY + (VPhoneGFXG14Bridge.renderHeight / 2) * 16 + 8
                        let corner = readback.u32(cornerY * surface.stride + cornerX * 4)
                        let center = readback.u32(centerY * surface.stride + centerX * 4)
                        let sha = VPhoneGFXG14Bridge.sha256Hex(readback)
                        let meta = DCPSwapMeta(
                            swapID: Int(id),
                            sequence: Int(afk.sequence),
                            writes: plane.writes,
                            firstAddress: firstAddr,
                            secondAddress: secondAddr,
                            endResult: status,
                            txCursor: afk.writeCursor,
                            rxCursor: rx,
                            checkedBytes: readback.count,
                            cornerPixelBGRA: corner,
                            centerPixelBGRA: center,
                            scanoutSHA256: sha,
                            dcpStop: nil,
                            dcpChangedTextPages: nil
                        )
                        completed += 1
                        pending = nil
                        if completed == 1 {
                            self.lock.withLock { self.dcpSwap0Meta = meta }
                            self.dcpSwap0ReadySem.signal()
                        } else {
                            self.lock.withLock { self.dcpSwap1Meta = meta }
                        }
                    }

                    let dcpObs = try VPhoneASCEntry.run(
                        VPhoneASCPreload.loadDCP(dir),
                        mode: .displayStream,
                        board: board,
                        directory: dir,
                        bootFrames: frames,
                        redraw: supply,
                        didSwap: reply,
                        stream: pairSeries
                    )
                    _ = try T8110Lab.bootPlanes(dcpObs, frames, displayIRQ: true, cycle: cycle)
                    guard pending == nil, completed == 2 else {
                        throw VPhoneT8110Error("Incomplete zero-copy --dcp-worker 2-swap series")
                    }
                    self.lock.withLock {
                        self.dcpVMRunning = false
                        if let m1 = self.dcpSwap1Meta {
                            self.dcpSwap1Meta = DCPSwapMeta(
                                swapID: m1.swapID,
                                sequence: m1.sequence,
                                writes: m1.writes,
                                firstAddress: m1.firstAddress,
                                secondAddress: m1.secondAddress,
                                endResult: m1.endResult,
                                txCursor: m1.txCursor,
                                rxCursor: m1.rxCursor,
                                checkedBytes: m1.checkedBytes,
                                cornerPixelBGRA: m1.cornerPixelBGRA,
                                centerPixelBGRA: m1.centerPixelBGRA,
                                scanoutSHA256: m1.scanoutSHA256,
                                dcpStop: dcpObs.stop,
                                dcpChangedTextPages: dcpObs.changedTextPages
                            )
                        }
                    }
                    self.dcpFinishedSem.signal()
                } catch {
                    self.lock.withLock {
                        self.dcpVMRunning = false
                        self.dcpError = error
                    }
                    self.dcpSwap0ReadySem.signal()
                    self.dcpFinishedSem.signal()
                }
            }
            thread.name = "vphone.t8110.dcp-worker"
            thread.start()

            guard dcpSwap0ReadySem.wait(timeout: .now() + .seconds(45)) == .success else {
                throw VPhoneT8110Error("--dcp-worker timed out executing Swap #1")
            }
            let (meta0, err) = lock.withLock { (dcpSwap0Meta, dcpError) }
            if let err { throw err }
            guard let meta0 else { throw VPhoneT8110Error("Missing --dcp-worker Swap #1 metadata") }
            return try JSONEncoder().encode(meta0)
        }

        private func resumeDCPAndSwap1(cmd: WorkerCommand) throws -> Data {
            if let off = cmd.slot1Offset {
                lock.withLock { dcpSlot1Offset = off }
            }
            dcpSwap1ResumeSem.signal()
            guard dcpFinishedSem.wait(timeout: .now() + .seconds(45)) == .success else {
                throw VPhoneT8110Error("--dcp-worker timed out executing Swap #2")
            }
            let (meta1, err) = lock.withLock { (dcpSwap1Meta, dcpError) }
            if let err { throw err }
            guard let meta1 else { throw VPhoneT8110Error("Missing --dcp-worker Swap #2 metadata") }
            return try JSONEncoder().encode(meta1)
        }
    }

    static func installFirmwareWorkerHooks() {
        let state = WorkerSessionState()
        let retained = Unmanaged.passRetained(state).toOpaque()
        vphone_t8110_coproc_set_custom_handler({ envPtr, _, _, cmdPtr, cmdLen, repPtr, repCap, outLenPtr, userCtx in
            guard let envPtr, let repPtr, let outLenPtr, let userCtx else { return -EINVAL }
            let box = Unmanaged<WorkerSessionState>.fromOpaque(userCtx).takeUnretainedValue()
            let cmdData = (cmdPtr != nil && cmdLen > 0) ? Data(bytes: cmdPtr!, count: Int(cmdLen)) : Data()
            do {
                let reply = try box.handleCustomCommand(env: envPtr.pointee, cmdData: cmdData)
                guard reply.count <= Int(repCap) else { return -EMSGSIZE }
                reply.withUnsafeBytes { src in
                    if let base = src.baseAddress, reply.count > 0 {
                        memcpy(repPtr, base, reply.count)
                    }
                }
                outLenPtr.pointee = UInt32(reply.count)
                return 0
            } catch {
                FileHandle.standardError.write(Data("vphone-t8110-worker error: \(error)\n".utf8))
                return -EIO
            }
        }, retained)
    }

    // MARK: - AP Main Coordinator Driving Live --gfx-worker + --dcp-worker Subprocesses

    static func runThreeProcessCluster(
        mode: VPhoneH26ASCEntry.Mode,
        board: VPhoneD16Board,
        directory: URL
    ) throws -> Data {
        guard mode.gfxH23MultiprocessWorkersEnabled else {
            throw VPhoneT8110Error("Unsupported H23 cluster mode \(mode.rawValue)")
        }
        let timing = try T8110Lab.bootTiming(directory, board)
        let gfxImages = try VPhoneASCPreload.loadGFX(directory)
        var memberObjects = [[String: Any]]()
        memberObjects.reserveCapacity(gfxImages.count)

        for image in gfxImages {
            let memberDict = try runMemberThreeProcessSession(
                member: image.tag,
                mode: mode,
                board: board,
                timing: timing,
                directory: directory
            )
            memberObjects.append(memberDict)
        }

        return try JSONSerialization.data(
            withJSONObject: memberObjects,
            options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        )
    }

    private static func runMemberThreeProcessSession(
        member: String,
        mode: VPhoneH26ASCEntry.Mode,
        board: VPhoneD16Board,
        timing: VPhoneDCPAFK.Timing,
        directory: URL
    ) throws -> [String: Any] {
        let topology = try VPhoneT8110RuntimeTopology(board: board, bootTiming: timing)
        let apBus = try VPhoneD16Bus(board: board)
        let hostSink = VPhoneDisplaySink(width: UInt32(board.width), height: UInt32(board.height))
        hostSink.setUIVisible(false)
        defer { hostSink.invalidate() }
        let coordinator = VPhoneT8110RuntimeCoordinator(topology: topology, sink: hostSink)

        let layer0 = try VPhoneDCPBootLayer(address: 0x9_0001_0000, width: timing.width, height: timing.height,
                                            dcp: board.dartMappers["mapper-dcp"],
                                            display: board.dartMappers["mapper-disp0"])
        let layer1 = try VPhoneDCPBootLayer(address: 0x9_0101_0000, width: timing.width, height: timing.height,
                                            dcp: board.dartMappers["mapper-dcp"],
                                            display: board.dartMappers["mapper-disp0"])
        let surface0 = layer0.surface
        let surface1 = layer1.surface

        // 1. Allocate single 1x ledger-tagged shared Mach DRAM aperture & spawn both child processes.
        let sharedDRAM = try VPhoneT8110SharedDRAM()
        let gfxWorker = try VPhoneT8110CoprocWorker(
            role: .gfx, sharedDRAM: sharedDRAM, firmwareDirectory: directory.path, member: member)
        let dcpWorker = try VPhoneT8110CoprocWorker(
            role: .dcp, sharedDRAM: sharedDRAM, firmwareDirectory: directory.path, member: "dcp")

        let apPID = getpid()
        let gfxPID = gfxWorker.pid
        let dcpPID = dcpWorker.pid
        let distinctPIDs = (gfxPID > 0 && dcpPID > 0 && apPID != gfxPID && apPID != dcpPID && gfxPID != dcpPID)
        guard distinctPIDs,
              gfxWorker.writableMapped, !dcpWorker.writableMapped, dcpWorker.roUpgradeRejected,
              gfxWorker.hvVMIsolated, dcpWorker.hvVMIsolated else {
            throw VPhoneT8110Error("3-process worker security or Stage-2 HV isolation check failed")
        }

        // 2. Attach both live remote workers to AP's VPhoneD16Bus and verify PMGR + ASCv4 MMIO + AIC2 IRQ lines!
        try apBus.attachRemoteWorker(gfxWorker, for: .graphics)
        try apBus.attachRemoteWorker(dcpWorker, for: .display)
        try coordinator.powerOnAGXPMGR(bus: apBus)
        try coordinator.startAGXRTKit()
        try coordinator.completeAGXRTKitOnline()
        try coordinator.activateAGXWorkloadEngine()
        try coordinator.powerOnDCPPMGR(bus: apBus)
        try coordinator.completeDCPRTKitOnline()
        try coordinator.completeDCPPanelPowerOn()
        try coordinator.lockDCPDisplayMode(width: Int(timing.width), height: Int(timing.height))

        guard let gfxDev = board.devices["gfx-asc"],
              let dcpDev = board.devices["dcp"],
              let gfxLine0 = gfxDev.interrupts.first,
              let dcpLine0 = dcpDev.interrupts.first else {
            throw VPhoneT8110Error("Missing gfx-asc or dcp AIC2 lines on D16AP board")
        }
        // Enable AIC2 (0x14 = 1) and unmask gfx-asc[0] (#610) & dcp[0] (#455).
        try apBus.write(board.aic.base + 0x14, size: 4, value: 1)
        try apBus.write(board.aic.base + VPhoneAIC2.maskClear + UInt64((gfxLine0 / 32) * 4),
                        size: 4, value: UInt64(1 << (gfxLine0 % 32)))
        try apBus.write(board.aic.base + VPhoneAIC2.maskClear + UInt64((dcpLine0 / 32) * 4),
                        size: 4, value: UInt64(1 << (dcpLine0 % 32)))

        // Unmask IOP->AP bit 17 (+0xa80) and set CPU_CONTROL RUN (+0x44 = 0x10) over AF_UNIX via VPhoneD16Bus.
        try apBus.write(dcpDev.base + 0xA80, size: 4, value: 1 << 17)
        try apBus.write(dcpDev.base + 0x44, size: 4, value: 0x10)
        try apBus.write(gfxDev.base + 0xA80, size: 4, value: 1 << 17)
        try apBus.write(gfxDev.base + 0x44, size: 4, value: 0x10)
        guard try apBus.irq else {
            throw VPhoneT8110Error("Expected VPhoneAIC2 pending interrupt from remote --gfx-worker and --dcp-worker")
        }
        var claimedIRQs = [UInt32]()
        for _ in 0 ..< 2 {
            let ev = try apBus.read(board.aic.base + VPhoneAIC2.event, size: 4)
            guard (ev >> 16) == 1 else { throw VPhoneT8110Error("Expected hardware AIC2 IRQ event, got 0x\(String(ev, radix: 16))") }
            claimedIRQs.append(UInt32(ev & 0xFFFF))
        }
        claimedIRQs.sort()
        guard claimedIRQs == [dcpLine0, gfxLine0].sorted() else {
            throw VPhoneT8110Error("Unexpected claimed AIC2 lines \(claimedIRQs)")
        }
        // Drain remote RTKit HELLO messages over VPhoneD16Bus so both ASC IRQ lines deassert cleanly.
        for dev in [dcpDev, gfxDev] {
            let msg = try apBus.read(dev.base + 0x8800, size: 8)
            let ep = try apBus.read(dev.base + 0x8810, size: 8)
            guard msg == ((1 << 52) | 0x000C_000C), ep == 0 else {
                throw VPhoneT8110Error("Unexpected remote worker RTKit HELLO over VPhoneD16Bus")
            }
        }
        guard !(try apBus.irq) else {
            throw VPhoneT8110Error("Expected VPhoneAIC2 idle after draining remote worker RTKit HELLOs")
        }

        // 3. Drive --gfx-worker Frame 0 -> zero-copy shared DRAM slot 0 (while --gfx-worker HV VM stays LIVE!).
        let startGFXCmd = try JSONEncoder().encode(WorkerCommand(
            op: "gfx.start_frame0",
            modeRaw: mode.rawValue,
            width: surface0.width,
            height: surface0.height,
            stride: surface0.stride,
            slot0Offset: VPhoneT8110SharedDRAM.slot0Offset,
            slot1Offset: VPhoneT8110SharedDRAM.slot1Offset
        ))
        let (f0Data, _) = try gfxWorker.customRPC(startGFXCmd)
        let f0Meta = try JSONDecoder().decode(GFXFrameMeta.self, from: f0Data)

        // 4. Drive --dcp-worker Swap #1 reading zero-copy from RO shared DRAM slot 0 (while BOTH child HV VMs are LIVE!).
        let swap0Cmd = try JSONEncoder().encode(WorkerCommand(
            op: "dcp.swap0",
            modeRaw: nil,
            width: surface0.width,
            height: surface0.height,
            stride: surface0.stride,
            slot0Offset: VPhoneT8110SharedDRAM.slot0Offset,
            slot1Offset: nil
        ))
        let (s0Data, _) = try dcpWorker.customRPC(swap0Cmd)
        let s0Meta = try JSONDecoder().decode(DCPSwapMeta.self, from: s0Data)

        // Prove BOTH --gfx-worker and --dcp-worker hold live Hypervisor.framework VMs open simultaneously!
        let liveProbeCmd = try JSONEncoder().encode(WorkerCommand(
            op: "vm.is_live", modeRaw: nil, width: nil, height: nil, stride: nil, slot0Offset: nil, slot1Offset: nil))
        let gfxLive = try JSONDecoder().decode([String: Bool].self, from: gfxWorker.customRPC(liveProbeCmd).reply)["live"] == true
        let dcpLive = try JSONDecoder().decode([String: Bool].self, from: dcpWorker.customRPC(liveProbeCmd).reply)["live"] == true
        guard gfxLive && dcpLive else {
            throw VPhoneT8110Error("Expected concurrent live Hypervisor.framework VMs in --gfx-worker and --dcp-worker")
        }

        let scReq0 = vphone_t8110_scanout_t(
            shared_ram_offset: UInt64(VPhoneT8110SharedDRAM.slot0Offset),
            dcp_layer_iova: surface0.address,
            plane_first_iova: s0Meta.firstAddress,
            plane_second_iova: s0Meta.secondAddress,
            agx_render_iova: f0Meta.agxAddress,
            frame_index: 0,
            swap_id: UInt32(s0Meta.swapID),
            width: UInt32(surface0.width),
            height: UInt32(surface0.height),
            stride: UInt32(surface0.stride),
            pixel_format: UInt32(VPHONE_DISPLAY_PIXEL_BGRA8_UNORM.rawValue),
            reserved: 0
        )
        let (_, sc0Epoch) = try dcpWorker.verifyScanout(scReq0)
        guard sc0Epoch == 1 else { throw VPhoneT8110Error("Expected epoch=1 on Swap #1") }

        _ = try coordinator.publishZeroCopyDCPScanout(
            frameIndex: 0,
            swapID: UInt32(s0Meta.swapID),
            agxRenderTargetAddress: f0Meta.agxAddress,
            dcpLayerAddress: surface0.address,
            planeFirstAddress: s0Meta.firstAddress,
            planeSecondAddress: s0Meta.secondAddress,
            surface: surface0,
            sharedDRAM: sharedDRAM,
            offset: VPhoneT8110SharedDRAM.slot0Offset
        )

        // 5. Optional mid-stream quiesce + cross-process COLD_RESET + double epoch fencing (worker wire + host sink).
        var staleWorkerRejected = false
        if mode == .gfxAGXG14HVWorkersReset {
            try coordinator.beginAGXIdleQuiesce()
            let newGFXEpoch = try gfxWorker.coldReset()
            let newDCPEpoch = try dcpWorker.coldReset()
            try coordinator.completeAGXIdleQuiesce()
            let hostEpochs = try coordinator.beginAGXColdResetWake(fenceDisplaySink: true)
            guard newGFXEpoch == 2, newDCPEpoch == 2,
                  hostEpochs.agxEpoch == 2, hostEpochs.displayEpoch == 2 else {
                throw VPhoneT8110Error("Expected synchronized epoch=2 across AP, --gfx-worker, and --dcp-worker")
            }
            staleWorkerRejected = try dcpWorker.tryVerifyStaleScanout(scReq0, staleEpoch: 1)
            let stalePixels = try sharedDRAM.readBytes(
                at: VPhoneT8110SharedDRAM.slot0Offset, count: surface0.byteCount())
            let acceptedStale = coordinator.trySubmitRawFrameToSink(
                pixels: stalePixels, width: surface0.width, height: surface0.height,
                stride: surface0.stride, epoch: 1)
            guard staleWorkerRejected, !acceptedStale, coordinator.sink.rejectedFrameCount == 1 else {
                throw VPhoneT8110Error("Stale epoch=1 frame was not rejected across worker & VPhoneDisplaySink")
            }
            try coordinator.completeAGXRTKitOnline()
            try coordinator.activateAGXWorkloadEngine()
        }

        // 6. Resume --gfx-worker to render Frame 1 zero-copy into shared DRAM slot 1 and collect its Observation.
        let finishGFXCmd = try JSONEncoder().encode(WorkerCommand(
            op: "gfx.finish_frame1", modeRaw: nil, width: nil, height: nil, stride: nil, slot0Offset: nil, slot1Offset: nil))
        let (f1Packet, _) = try gfxWorker.customRPC(finishGFXCmd)
        guard f1Packet.count > 4 else { throw VPhoneT8110Error("Truncated --gfx-worker Frame 1 packet") }
        let meta1Len = Int(f1Packet.u32(0))
        guard meta1Len > 0, 4 + meta1Len < f1Packet.count else {
            throw VPhoneT8110Error("Malformed --gfx-worker Frame 1 packet header")
        }
        let f1Meta = try JSONDecoder().decode(GFXFrameMeta.self, from: f1Packet.subdata(in: 4 ..< (4 + meta1Len)))
        let gfxObsData = f1Packet.subdata(in: (4 + meta1Len) ..< f1Packet.count)

        // 7. Resume --dcp-worker to execute Swap #2 zero-copy from RO shared DRAM slot 1 -> VPhoneDisplaySink!
        let swap1Cmd = try JSONEncoder().encode(WorkerCommand(
            op: "dcp.swap1", modeRaw: nil, width: nil, height: nil, stride: nil,
            slot0Offset: nil, slot1Offset: VPhoneT8110SharedDRAM.slot1Offset))
        let (s1Data, _) = try dcpWorker.customRPC(swap1Cmd)
        let s1Meta = try JSONDecoder().decode(DCPSwapMeta.self, from: s1Data)

        let scReq1 = vphone_t8110_scanout_t(
            shared_ram_offset: UInt64(VPhoneT8110SharedDRAM.slot1Offset),
            dcp_layer_iova: surface1.address,
            plane_first_iova: s1Meta.firstAddress,
            plane_second_iova: s1Meta.secondAddress,
            agx_render_iova: f1Meta.agxAddress,
            frame_index: 1,
            swap_id: UInt32(s1Meta.swapID),
            width: UInt32(surface1.width),
            height: UInt32(surface1.height),
            stride: UInt32(surface1.stride),
            pixel_format: UInt32(VPHONE_DISPLAY_PIXEL_BGRA8_UNORM.rawValue),
            reserved: 0
        )
        let (_, sc1Epoch) = try dcpWorker.verifyScanout(scReq1)
        guard sc1Epoch == coordinator.displayEpoch else {
            throw VPhoneT8110Error("Mismatched --dcp-worker Swap #2 epoch \(sc1Epoch)")
        }

        _ = try coordinator.publishZeroCopyDCPScanout(
            frameIndex: 1,
            swapID: UInt32(s1Meta.swapID),
            agxRenderTargetAddress: f1Meta.agxAddress,
            dcpLayerAddress: surface1.address,
            planeFirstAddress: s1Meta.firstAddress,
            planeSecondAddress: s1Meta.secondAddress,
            surface: surface1,
            sharedDRAM: sharedDRAM,
            offset: VPhoneT8110SharedDRAM.slot1Offset
        )

        // 8. Shut down both workers cleanly and build deterministic cluster & multi-frame reports.
        try gfxWorker.shutdown()
        try dcpWorker.shutdown()

        let gfxGate = Int(gfxDev.powerGates.first ?? 261)
        let dcpGate = Int(dcpDev.powerGates.first ?? 372)
        let clusterReport = VPhoneT8110MultiprocessClusterReport(
            workerProcessesSpawned: 2,
            distinctWorkerPIDs: distinctPIDs,
            gfxWorkerHVVMIsolated: gfxWorker.hvVMIsolated,
            dcpWorkerHVVMIsolated: dcpWorker.hvVMIsolated,
            concurrentChildVMsVerified: gfxLive && dcpLive,
            usedMachMemoryEntry: gfxWorker.usedMachEntry && dcpWorker.usedMachEntry,
            sharedDRAMBytes: sharedDRAM.byteCount,
            gfxMappedWritable: gfxWorker.writableMapped,
            dcpMappedReadOnly: !dcpWorker.writableMapped,
            dcpROUpgradeRejected: dcpWorker.roUpgradeRejected,
            apBusPMGRGatesActivated: [gfxGate, dcpGate].sorted(),
            apAIC2ClaimedIRQs: claimedIRQs,
            wirePixelBytes: 0,
            sharedDRAMZeroCopyBytes: s0Meta.checkedBytes + s1Meta.checkedBytes,
            staleWorkerScanoutRejected: staleWorkerRejected
        )
        coordinator.attachMultiprocessClusterReport(clusterReport)
        let runtimeReport = coordinator.report()

        func hex(_ v: UInt64) -> String { "0x" + String(v, radix: 16) }
        func hex32(_ v: UInt32) -> String { String(format: "0x%08x", v) }
        let multiScanout = VPhoneGFXG14Bridge.DCPMultiFrameScanout(
            deliveryMode: "zero-copy-workers",
            dcpStop: s1Meta.dcpStop ?? "wait",
            dcpChangedTextPages: s1Meta.dcpChangedTextPages ?? 0,
            afkPhase: "endReply",
            afkSequence: UInt16(s1Meta.sequence),
            txCursor: s1Meta.txCursor,
            rxCursor: s1Meta.rxCursor,
            displayIRQDelivered: true,
            displayIRQInput: "bit10",
            swapEndWord4: 0,
            swapEndWord36: 0,
            programmedPlanes: 2,
            displayWidth: surface0.width,
            displayHeight: surface0.height,
            displayStride: surface0.stride,
            layerRect: f0Meta.layerRect,
            totalCheckedBytes: s0Meta.checkedBytes + s1Meta.checkedBytes,
            distinctScanoutFrames: s0Meta.scanoutSHA256 != s1Meta.scanoutSHA256,
            swaps: [
                VPhoneGFXG14Bridge.DCPFrameSwap(
                    frameIndex: 0,
                    swapID: UInt32(s0Meta.swapID),
                    sequence: UInt16(s0Meta.sequence),
                    agxRenderTargetAddress: hex(f0Meta.agxAddress),
                    agxRenderSHA256: f0Meta.agxSHA256,
                    dcpBufferIndex: 0,
                    dcpLayerAddress: hex(surface0.address),
                    planeProgrammed: true,
                    planeWrites: s0Meta.writes,
                    planeFirstAddress: hex(s0Meta.firstAddress),
                    planeSecondAddress: hex(s0Meta.secondAddress),
                    swapEndResult: s0Meta.endResult,
                    checkedBytes: s0Meta.checkedBytes,
                    scanoutCornerPixelBGRA: hex32(s0Meta.cornerPixelBGRA),
                    scanoutCenterPixelBGRA: hex32(s0Meta.centerPixelBGRA),
                    scanoutSHA256: s0Meta.scanoutSHA256,
                    bytesMatched: true,
                    presentedBeforeNextAGXDoorbell: true
                ),
                VPhoneGFXG14Bridge.DCPFrameSwap(
                    frameIndex: 1,
                    swapID: UInt32(s1Meta.swapID),
                    sequence: UInt16(s1Meta.sequence),
                    agxRenderTargetAddress: hex(f1Meta.agxAddress),
                    agxRenderSHA256: f1Meta.agxSHA256,
                    dcpBufferIndex: 1,
                    dcpLayerAddress: hex(surface1.address),
                    planeProgrammed: true,
                    planeWrites: s1Meta.writes,
                    planeFirstAddress: hex(s1Meta.firstAddress),
                    planeSecondAddress: hex(s1Meta.secondAddress),
                    swapEndResult: s1Meta.endResult,
                    checkedBytes: s1Meta.checkedBytes,
                    scanoutCornerPixelBGRA: hex32(s1Meta.cornerPixelBGRA),
                    scanoutCenterPixelBGRA: hex32(s1Meta.centerPixelBGRA),
                    scanoutSHA256: s1Meta.scanoutSHA256,
                    bytesMatched: true,
                    presentedBeforeNextAGXDoorbell: false
                ),
            ]
        )

        guard var obsObj = try JSONSerialization.jsonObject(with: gfxObsData) as? [String: Any],
              var bridgeObj = obsObj["gfxG14Bridge"] as? [String: Any] else {
            throw VPhoneT8110Error("Failed to decode --gfx-worker Observation JSON dictionary")
        }
        bridgeObj["dcpMultiFrameScanout"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(multiScanout))
        bridgeObj["hvRuntimeIntegration"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(runtimeReport))
        obsObj["gfxG14Bridge"] = bridgeObj
        return obsObj
    }
}
