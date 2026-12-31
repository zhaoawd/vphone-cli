import Foundation

@main
struct T8110Lab {
    static func main() {
        do {
            var arguments = CommandLine.arguments
            if arguments.dropFirst().contains("--gfx-worker") {
                VPhoneT8110LabWorkers.installFirmwareWorkerHooks()
                exit(vphone_hv_gfx_worker_main(CommandLine.argc, CommandLine.unsafeArgv))
            }
            if arguments.dropFirst().contains("--dcp-worker") {
                VPhoneT8110LabWorkers.installFirmwareWorkerHooks()
                exit(vphone_hv_dcp_worker_main(CommandLine.argc, CommandLine.unsafeArgv))
            }
            if arguments.count == 5, arguments[1] == "dcp-live-worker", let first = Int(arguments[3]),
               let count = Int(arguments[4]), let series = VPhoneDCPAFK.Series(rawValue: count) {
                try VPhoneDCPLiveDisplay.serve(URL(fileURLWithPath: arguments[2], isDirectory: true), first: first, series: series)
                return
            }
            let sequences = ["frames", "frames-metal", "dcp-frames", "dcp-frames-metal"]
            var computedVertices = false, doubleBuffered = false, displayIRQ = false
            var vdmPlacement = VPhoneG14VDMPlacement.contiguous
            var indirectCDM = false, chainedCDM = false
            var displayCycle = false, displayLive = false, displayStream = false, frameCompute = false
            while arguments.count >= 6, let option = arguments.last, option.hasPrefix("--") {
                let sequence = sequences.contains(arguments[1])
                let supportsCDM = sequence || ["cdm-sample", "submission-sample", "dcp-frame-sample"].contains(arguments[1])
                if option == "--computed-vertices", !computedVertices, sequence || arguments[1] == "dcp-frame-sample" {
                    computedVertices = true
                } else if option == "--frame-compute", !frameCompute, sequence {
                    frameCompute = true
                } else if option == "--double-buffer", !doubleBuffered, sequence {
                    doubleBuffered = true
                } else if option == "--display-irq", !displayIRQ, sequence, arguments[1].hasPrefix("dcp-") {
                    displayIRQ = true
                } else if option == "--display-cycle", !displayCycle, sequence, arguments[1].hasPrefix("dcp-") {
                    displayCycle = true
                } else if option == "--display-live", !displayLive, sequence, arguments[1].hasPrefix("dcp-") {
                    displayLive = true
                } else if option == "--display-stream", !displayStream, sequence, arguments[1].hasPrefix("dcp-") {
                    displayStream = true
                } else if option == "--linked-vdm" || option == "--called-vdm", vdmPlacement == .contiguous,
                          sequence || arguments[1] == "geometry-sample" || arguments[1] == "dcp-frame-sample" {
                    vdmPlacement = option == "--called-vdm" ? .called : .linked
                } else if option == "--indirect-cdm", !indirectCDM, supportsCDM {
                    indirectCDM = true
                } else if option == "--chained-cdm", !chainedCDM, supportsCDM {
                    chainedCDM = true
                } else { throw VPhoneT8110Error("Invalid frame option \(option)") }
                arguments.removeLast()
            }
            let displayModes = [displayCycle, displayLive, displayStream].filter { $0 }.count
            guard displayModes <= 1 else { throw VPhoneT8110Error("Choose one DCP cycle mode") }
            if displayModes == 1 { displayIRQ = true; doubleBuffered = true }
            guard !frameCompute || !computedVertices else {
                throw VPhoneT8110Error("Choose one vertex generation mode")
            }
            guard !displayIRQ || doubleBuffered else {
                throw VPhoneT8110Error("--display-irq requires --double-buffer and a DCP frame sequence")
            }
            if arguments.count == 2, ["exclusive", "exclusive-model"].contains(arguments[1]) {
                try report(VPhoneExclusiveGuest.run(model: arguments[1] == "exclusive-model"))
                return
            }
            if arguments.count == 3, arguments[1] == "archive" {
                let data = try readBytes(arguments[2], limit: VPhoneDeviceRAM.transferLimit)
                try report(VPhoneMetalArchive(data).programs)
                return
            }
            if arguments.count == 3, arguments[1] == "queues" {
                let capture: VPhoneG14Capture = try readCapture(arguments[2])
                try report(capture.decode())
                return
            }
            let counts = ["inspect": 3, "verify": 3, "smoke": 3, "rtkit": 3, "sample": 4, "shader-sample": 5,
                          "cdm-sample": 5, "submission-sample": 5, "submission": 4, "cdm": 4, "submit": 4,
                          "geometry-sample": 6, "reference": 5, "replay": 5, "boot-plan": 3, "stage": 3,
                          "graphics-sample": 5, "graphics": 4, "storage": 3, "smp": 3,
                          "frames": 6, "frames-metal": 6, "dcp-frame-sample": 6, "dcp-frame": 5, "dcp-frame-reference": 5,
                          "dcp-frames": 6, "dcp-frames-metal": 6,
                          "display": 4, "present": 5, "gfx-images": 3, "dcp-image": 3, "dcp-callers": 3,
                          "ap-map": 3, "ap-platform-map": 3, "ap-storage-map": 3, "ap-userspace-map": 3,
                          "ap-display-map": 3, "ap-gfx-map": 3, "ap-gfx3d-map": 3, "ap-rootfs-map": 3]
            let gfx = VPhoneASCEntry.Mode.gfx.map { "gfx-" + $0.rawValue }
            let dcp = VPhoneASCEntry.Mode.dcp.map { "dcp-" + $0.rawValue }
            let apModes = VPhoneAPEntry.Mode.allCases.map(\.rawValue)
            var stream: VPhoneDCPAFK.Series?
            if arguments.count == 4, arguments[1] == "dcp-display-stream" {
                guard let count = Int(arguments.removeLast()), let series = VPhoneDCPAFK.Series(rawValue: count) else {
                    throw VPhoneT8110Error("Expected 2...1024 DCP swaps")
                }
                stream = series
            }
            let asc = arguments.count == 3 && (gfx.contains(arguments[1]) || dcp.contains(arguments[1]))
            let apCommand = arguments.count == 3 && apModes.contains(arguments[1])
            let geometryOptions = (7 ... 8).contains(arguments.count) && arguments[1] == "geometry-sample"
            let twoPrograms = arguments.count == 7 && (arguments[1] == "dcp-frame-sample" || sequences.contains(arguments[1]))
            guard arguments.count >= 3, counts[arguments[1]] == arguments.count || geometryOptions || twoPrograms || asc || apCommand else {
                throw VPhoneT8110Error("""
                Usage: vphone-t8110-lab inspect|verify|boot-plan|stage|storage|smoke|rtkit|smp <firmware directory>
                       vphone-t8110-lab gfx-images|\(gfx.joined(separator: "|")) <firmware directory>
                       vphone-t8110-lab dcp-image|dcp-callers|\(dcp.joined(separator: "|")) <firmware directory>
                       vphone-t8110-lab dcp-display-stream <firmware directory> [swap count]
                       vphone-t8110-lab ap-map|ap-rootfs-map|\(apModes.joined(separator: "|")) <firmware directory>
                       vphone-t8110-lab exclusive|exclusive-model
                       vphone-t8110-lab queues <G14 capture.json>
                       vphone-t8110-lab archive <Metal binary archive>
                       vphone-t8110-lab sample <firmware directory> <trace.json>
                       vphone-t8110-lab shader-sample <firmware directory> <G14P compute.gpulib> <trace.json>
                       vphone-t8110-lab cdm-sample|submission-sample <firmware directory> <G14P compute.gpulib> <trace.json> [--indirect-cdm] [--chained-cdm]
                       vphone-t8110-lab cdm|submission|graphics|submit|display <firmware directory> <trace.json>
                       vphone-t8110-lab geometry-sample <firmware directory> <input.json> <G14P render.gpulib> <trace.json> [linear|gpu|twiddled [triangles|quads|u8|u16|u32|strip|strip8|strip16|strip32|restart8|restart16|restart32|indirect|indirect16|indirectRestart|multi|rebind]] [--linked-vdm | --called-vdm]
                       vphone-t8110-lab graphics-sample <firmware directory> <queued-geometry.json> <trace.json>
                       vphone-t8110-lab dcp-frame-sample <firmware directory> <compute.gpulib> <render.gpulib> <trace.json> [overlay.gpulib] [--computed-vertices] [--linked-vdm | --called-vdm] [--indirect-cdm] [--chained-cdm]
                       vphone-t8110-lab dcp-frame|dcp-frame-reference <firmware directory> <trace.json> <frame.png>
                       vphone-t8110-lab frames|frames-metal <firmware directory> <compute.gpulib> <render.gpulib> <count> [background.gpulib] [--double-buffer] [--computed-vertices | --frame-compute] [--linked-vdm | --called-vdm] [--indirect-cdm] [--chained-cdm]
                       vphone-t8110-lab dcp-frames|dcp-frames-metal <firmware directory> <compute.gpulib> <render.gpulib> <count> [background.gpulib] [--double-buffer [--display-irq] | --display-cycle | --display-live | --display-stream] [--computed-vertices | --frame-compute] [--linked-vdm | --called-vdm] [--indirect-cdm] [--chained-cdm]
                       vphone-t8110-lab reference|replay|present <firmware directory> <trace.json> <frame.png>
                """)
            }
            let directory = URL(fileURLWithPath: arguments[2], isDirectory: true)
            let board = try VPhoneD16Board(directory: directory)
            if asc, let mode = VPhoneASCEntry.Mode(rawValue: String(arguments[1].dropFirst(4))) {
                if mode.gfxH23MultiprocessWorkersEnabled {
                    let json = try VPhoneT8110LabWorkers.runThreeProcessCluster(
                        mode: mode, board: board, directory: directory)
                    FileHandle.standardOutput.write(json)
                    FileHandle.standardOutput.write(Data([10]))
                    return
                }
                if gfx.contains(arguments[1]) {
                    try report(VPhoneASCPreload.loadGFX(directory).map {
                        try VPhoneASCEntry.run($0, mode: mode, board: board, directory: directory)
                    })
                } else {
                    try report(VPhoneASCEntry.run(VPhoneASCPreload.loadDCP(directory), mode: mode, board: board,
                                                  directory: directory, stream: stream))
                }
                return
            }
            switch arguments[1] {
            case "dcp-frame-sample":
                let timing = try bootTiming(directory, board)
                let program = try renderShader(arguments[4])
                let overlay = twoPrograms ? try renderShader(arguments[6]) : nil
                let tiled = program.operation == .sample || overlay?.operation == .sample
                let vertices = computedVertices ? VPhoneG14VertexDispatch() : nil
                let trace = try VPhoneFrameTrace.diagnostic(board, shader: computeShader(arguments[3]), useCDM: true,
                                                            timing: timing, vertices: vertices, indirectCDM: indirectCDM,
                                                            chainedCDM: chainedCDM)
                    .withFirmwareQueue()
                    .withGeometry(program, textureLayout: tiled ? .gpu : .linear, shape: .rebind, overlay: overlay,
                                  vertices: vertices, vdmPlacement: vdmPlacement)
                    .withGraphicsQueues()
                _ = try VPhoneFrameMemory(trace, board: board).inspectGraphics(reservingComputeSlot: true)
                try save(trace, path: arguments[5])
            case "frames", "frames-metal", "dcp-frames", "dcp-frames-metal":
                guard let count = Int(arguments[5]) else { throw VPhoneT8110Error("Invalid frame count") }
                if displayCycle || displayLive, count < VPhoneDCPAFK.swapLimit {
                    throw VPhoneT8110Error("DCP cycles require at least \(VPhoneDCPAFK.swapLimit) frames")
                }
                var liveSeries: VPhoneDCPAFK.Series? = displayLive ? .cycle : nil
                if displayStream {
                    guard let series = VPhoneDCPAFK.Series(rawValue: count) else { throw VPhoneT8110Error("Invalid DCP stream count") }
                    liveSeries = series
                }
                let boot = arguments[1].hasPrefix("dcp-") ? directory : nil
                let loop = try VPhoneG14Loop(board: board, compute: computeShader(arguments[3]),
                                             draw: renderShader(arguments[4]), count: count,
                                             background: twoPrograms ? renderShader(arguments[6]) : nil,
                                             timing: boot.map { try bootTiming($0, board) }, doubleBuffered: doubleBuffered,
                                             computedVertices: computedVertices, vdmPlacement: vdmPlacement,
                                             indirectCDM: indirectCDM, chainedCDM: chainedCDM, frameCompute: frameCompute)
                try report(runLoop(loop, metal: arguments[1].hasSuffix("-metal"), boot: boot,
                                   displayIRQ: displayIRQ, displayCycle: displayCycle, liveSeries: liveSeries))
            case "replay", "present", "dcp-frame":
                let trace: VPhoneFrameTrace = try readCapture(arguments[3])
                try report(replay(board, trace: trace, png: URL(fileURLWithPath: arguments[4]), present: arguments[1] == "present",
                                  boot: arguments[1] == "dcp-frame" ? directory : nil))
            case "reference", "dcp-frame-reference":
                let trace: VPhoneFrameTrace = try readCapture(arguments[3])
                try report(reference(board, trace: trace, png: URL(fileURLWithPath: arguments[4]),
                                     boot: arguments[1] == "dcp-frame-reference" ? directory : nil))
            case "cdm":
                let trace: VPhoneFrameTrace = try readCapture(arguments[3])
                try report(VPhoneFrameMemory(trace, board: board).decodeCommands())
            case "submission":
                let trace: VPhoneFrameTrace = try readCapture(arguments[3])
                try report(VPhoneFrameMemory(trace, board: board).inspectSubmission())
            case "graphics":
                let trace: VPhoneFrameTrace = try readCapture(arguments[3])
                try report(VPhoneFrameMemory(trace, board: board).inspectGraphics(reservingComputeSlot: true))
            case "graphics-sample":
                let trace: VPhoneFrameTrace = try readCapture(arguments[3])
                let updated = try trace.withGraphicsQueues()
                _ = try VPhoneFrameMemory(updated, board: board).inspectGraphics(reservingComputeSlot: true)
                try save(updated, path: arguments[4])
            case "submit", "display":
                let trace: VPhoneFrameTrace = try readCapture(arguments[3])
                guard trace.submission != nil else { throw VPhoneT8110Error("Expected a queued compute frame") }
                let display = arguments[1] == "display"
                let memory = try VPhoneFrameMemory(trace, board: board, reserveDisplayIPC: display)
                var expected: Data?
                func render() throws {
                    let work = try memory.prepare()
                    let bytes = work.input.reference()
                    try memory.commit(work, bytes: bytes)
                    expected = bytes
                }
                let dcp = try display ? VPhoneDCPGuest(memory, render: render, sink: { shape, bytes in
                    guard shape.address == trace.displayAddress, bytes == expected else {
                        throw VPhoneT8110Error("Unexpected DCP scanout")
                    }
                }) : nil
                try report(VPhoneD16Diagnostic.run(board, frame: memory, display: dcp, render: render) { code, input, threads in
                    (try VPhoneAGXComputeProgram(code: code).evaluate(input, threads: threads), false)
                })
            case "geometry-sample":
                let trace: VPhoneFrameTrace = try readCapture(arguments[3])
                let program = try renderShader(arguments[4])
                let layout: VPhoneG14Texture.Layout
                switch geometryOptions ? arguments[6] : "linear" {
                case "linear": layout = .linear
                case "gpu": layout = .gpu
                case "twiddled": layout = .twiddled
                default: throw VPhoneT8110Error("Unknown source texture layout")
                }
                guard let shape = VPhoneG14Geometry(rawValue: arguments.count == 8 ? arguments[7] : "triangles") else {
                    throw VPhoneT8110Error("Unknown geometry fixture")
                }
                let updated = try trace.withGeometry(program, textureLayout: layout, shape: shape, vdmPlacement: vdmPlacement)
                _ = try VPhoneFrameMemory(updated, board: board)
                try save(updated, path: arguments[5])
            case "sample", "shader-sample", "cdm-sample", "submission-sample":
                var shader: Data?
                if arguments[1] != "sample" {
                    shader = try computeShader(arguments[3])
                }
                let queued = arguments[1] == "submission-sample"
                var trace = try VPhoneFrameTrace.diagnostic(board, shader: shader, useCDM: queued || arguments[1] == "cdm-sample",
                                                           indirectCDM: indirectCDM, chainedCDM: chainedCDM)
                if queued { trace = try trace.withFirmwareQueue() }
                try save(trace, path: arguments[arguments.count - 1])
            case "verify": try report(VPhoneD16Firmware.inventory(directory))
            case "boot-plan": try report(VPhoneD16BootPlan(directory: directory))
            case "ap-map":
                let ap = try VPhoneAPMemory(VPhoneD16BootPlan(directory: directory))
                try report(ap.report)
            case "ap-platform-map":
                try report(VPhoneAPEntry.platformMap(VPhoneD16BootPlan(directory: directory)))
            case "ap-storage-map":
                try report(VPhoneAPEntry.storageMap(VPhoneD16BootPlan(directory: directory), board: board))
            case "ap-userspace-map":
                try report(VPhoneAPEntry.userspaceMap(VPhoneD16BootPlan(directory: directory)))
            case "ap-display-map":
                try report(VPhoneAPEntry.displayMap(directory: directory, board: board))
            case "ap-gfx-map":
                try report(VPhoneAPEntry.gfxMap(directory: directory, board: board))
            case "ap-gfx3d-map":
                try report(VPhoneAPEntry.gfx3DMap(directory: directory, board: board))
            case "ap-rootfs-map":
                try report(VPhoneAPRootFSMap(directory: directory, board: board))
            case _ where apCommand:
                guard let mode = VPhoneAPEntry.Mode(rawValue: arguments[1]) else { throw VPhoneT8110Error("Unknown AP mode") }
                let ap = try VPhoneAPMemory(VPhoneD16BootPlan(directory: directory),
                                            bytes: mode.ramBytes,
                                            virtualBase: mode.virtualBase,
                                            includeBootProperties: mode.includeBootProperties,
                                            includeUATCarveouts: mode.includeUATCarveouts,
                                            includeDARTIDs: mode.includeDARTIDs,
                                            reserveShadowArena: mode.shadowEnabled,
                                            shadowArenaPages: mode.shadowArenaPages,
                                            markBootCPURunning: mode.markBootCPURunning,
                                            seedEntropy: mode.seedEntropy,
                                            seedNVRAM: mode.seedNVRAM,
                                            includePlatformProperties: mode.includePlatformProperties,
                                            commandLine: mode.commandLine)
                try report(VPhoneAPEntry.run(ap, mode: mode))
            case "gfx-images": try report(VPhoneASCPreload.loadGFX(directory))
            case "dcp-image": try report(VPhoneASCPreload.loadDCP(directory))
            case "dcp-callers": try report(VPhoneDCPVectorObserver.replay(VPhoneASCPreload.loadDCP(directory), board: board))
            case "stage":
                let staging = try VPhoneD16BootStaging(VPhoneD16BootPlan(directory: directory))
                try report(VPhoneD16Diagnostic.run(board, staging: staging))
            case "storage":
                let storage = try VPhoneANSGuest(directory: directory, board: board)
                try report(VPhoneD16Diagnostic.run(board, storage: storage))
            case "rtkit":
                let bus = try VPhoneD16Bus(board: board)
                try report(VPhoneRTKit.Role.allCases.map { try VPhoneRTKitDiagnostic(bus, $0).start() })
            case "smoke": try report(VPhoneD16Diagnostic.run(board))
            case "smp": try report(VPhoneClusterGuest.run(board))
            case "inspect": try report(board)
            default: throw VPhoneT8110Error("Unknown command")
            }
        } catch {
            FileHandle.standardError.write(Data("vphone-t8110-lab: \(error)\n".utf8))
            exit(1)
        }
    }

    static func bootTiming(_ directory: URL, _ board: VPhoneD16Board) throws -> VPhoneDCPAFK.Timing {
        let setup = try VPhoneASCEntry.run(VPhoneASCPreload.loadDCP(directory), mode: .modeReady,
                                           board: board, directory: directory)
        guard setup.stop == "wait", setup.changedTextPages == 0, setup.logPaddingChanged == false,
              let afk = setup.afk, afk.phase == .modeReply, afk.powerResult == 0, afk.modeResult == 0,
              afk.hpd?.connected == true, afk.color?.bpp == 32, let timing = afk.timing else {
            throw VPhoneT8110Error("Missing DCP boot display mode")
        }
        return timing
    }

    static func renderShader(_ path: String) throws -> VPhoneAGXRenderProgram {
        try VPhoneAGXRenderProgram(VPhoneMetalArchive(readBytes(path, limit: VPhoneDeviceRAM.transferLimit)))
    }

    static func computeShader(_ path: String) throws -> Data {
        let archive = try VPhoneMetalArchive(readBytes(path, limit: VPhoneDeviceRAM.transferLimit))
        let matches = archive.programs.filter { $0.subtype == 0x172 && $0.stage == "compute" }
        guard matches.count == 1 else { throw VPhoneT8110Error("Expected one G14P compute program") }
        return matches[0].code
    }

    static func readCapture<T: Decodable>(_ path: String) throws -> T {
        try JSONDecoder().decode(T.self, from: readBytes(path, limit: 96 << 20))
    }

    static func save(_ trace: VPhoneFrameTrace, path: String) throws {
        let data = try JSONEncoder().encode(trace)
        try data.write(to: URL(fileURLWithPath: path), options: .withoutOverwriting)
        try report(["sampleBytes": data.count])
    }

    static func readBytes(_ path: String, limit: Int) throws -> Data {
        let file = try FileHandle(forReadingFrom: URL(fileURLWithPath: path))
        defer { try? file.close() }
        guard let data = try file.read(upToCount: limit + 1), !data.isEmpty, data.count <= limit else {
            throw VPhoneT8110Error("Empty or oversized capture")
        }
        return data
    }

    static func report(_ result: some Encodable) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let json = try encoder.encode(result)
        FileHandle.standardOutput.write(json)
        FileHandle.standardOutput.write(Data([10]))
    }
}
