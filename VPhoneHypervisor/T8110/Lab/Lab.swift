import Foundation

@main
struct T8110Lab {
    static func main() {
        do {
            var arguments = CommandLine.arguments
            if (3 ... 4).contains(arguments.count), arguments[1] == "storage-media" {
                let media = try readMedia(arguments[2])
                if arguments.count == 4 {
                    guard media.image.count <= VPhoneANSMedia.limit else {
                        throw VPhoneT8110Error("Normalized ANS namespace exceeds the test image limit")
                    }
                    do {
                        try media.image.write(to: URL(fileURLWithPath: arguments[3]), options: .withoutOverwriting)
                    } catch CocoaError.fileWriteFileExists {
                        throw VPhoneT8110Error("ANS namespace already exists")
                    }
                }
                try report(media.layout)
                return
            }
            if (5 ... 9).contains(arguments.count), let mode = VPhoneANSGuest.Mode(rawValue: arguments[1]), mode.usesVolume {
                let nativeMode = VPhoneANSBoard.Mode.allCases.first { option in
                    arguments.count >= 6 && arguments.last?.hasPrefix(option.rawValue) == true
                }
                let guestIO = nativeMode?.guestIO == true
                var nativeImage: String?
                if let nativeMode {
                    guard mode.storageProfile == .endpoint1 else {
                        throw VPhoneT8110Error("Native ANS comparison requires the two-page endpoint map")
                    }
                    nativeImage = String(arguments.removeLast().dropFirst(nativeMode.rawValue.count))
                }
                let mountOptions = try takeMount(&arguments, direct: guestIO)
                var metadataName: String?
                if mountOptions == nil, arguments.count >= 6, arguments.last?.hasPrefix("--metadata=") == true {
                    let name = String(arguments.removeLast().dropFirst("--metadata=".count))
                    guard !name.isEmpty else { throw VPhoneT8110Error("Missing APFS metadata volume name") }
                    metadataName = name
                }
                guard arguments.count <= 6 else { throw VPhoneT8110Error("Unexpected ANS volume argument") }
                var delays = arguments.count == 6 ? try VPhoneANS2.Delays(volumeOption: arguments[5]) : nil
                if guestIO && nativeMode != .stepped {
                    let requested = delays ?? .init()
                    guard requested.boot == 0, requested.enable == 0, requested.firstRead == 0 else {
                        throw VPhoneT8110Error("Direct native ANS I/O requires zero delay")
                    }
                    delays = requested
                }
                let directory = URL(fileURLWithPath: arguments[2], isDirectory: true)
                let media = try readMedia(arguments[3])
                let metadata = try metadataName.map { try VPhoneANSMetadata(media: media, name: $0) }
                let mount = mountOptions.map { VPhoneANSMount(bytes: media.partition.count, session: $0.path, rootName: $0.name) }
                let volume = VPhoneANSVolume(media, metadata: metadata, mount: mount)
                let board = try VPhoneD16Board(directory: directory)
                let storage = try VPhoneANSGuest(directory: directory, board: board, mode: mode, volume: volume, delays: delays)
                if let nativeMode, let nativeImage {
                    volume.native = try VPhoneANSBoard(board: board, ram: storage.memory.dma, mode: nativeMode,
                                                       path: nativeImage, delays: nativeMode == .stepped ? storage.delays : nil)
                }
                let result = try VPhoneD16Diagnostic.run(board, storage: storage)
                try volume.save(arguments[4])
                try report(result)
                return
            }
            if arguments.dropFirst().contains("--gfx-worker") {
                VPhoneT8110LabWorkers.installFirmwareWorkerHooks()
                exit(vphone_hv_gfx_worker_main(CommandLine.argc, CommandLine.unsafeArgv))
            }
            if arguments.dropFirst().contains("--dcp-worker") {
                VPhoneT8110LabWorkers.installFirmwareWorkerHooks()
                exit(vphone_hv_dcp_worker_main(CommandLine.argc, CommandLine.unsafeArgv))
            }
            typealias Queries = VPhoneDCPLiveDisplay.Queries
            if arguments.count == 5 || (arguments.count == 6 && Queries(rawValue: arguments[5]) != nil),
               arguments[1] == "dcp-live-worker", let first = Int(arguments[3]),
               let count = Int(arguments[4]), let series = VPhoneDCPAFK.Series(rawValue: count) {
                try VPhoneDCPLiveDisplay.serve(URL(fileURLWithPath: arguments[2], isDirectory: true),
                                               first: first, series: series, queries: arguments.last.flatMap(Queries.init))
                return
            }
            let sequences = ["frames", "frames-metal", "dcp-frames", "dcp-frames-metal"]
            var computedVertices = false, doubleBuffered = false, displayIRQ = false
            var vdmPlacement = VPhoneG14VDMPlacement.contiguous
            var insetViewport = false
            var indirectCDM = false, chainedCDM = false
            var displayCycle = false, displayLive = false, displayStream = false, frameCompute = false
            var queries: Queries?
            var storageMode: VPhoneANSGuest.Mode?
            var volumePath: String?
            var namespace: (mode: VPhoneANSBoard.Mode, path: String)?
            let frameControllers: [VPhoneANSBoard.Mode] = [.startup, .stepped]
            if arguments.count >= 7, sequences.contains(arguments[1]), arguments[1].hasPrefix("dcp-"),
               let option = arguments.last, let mode = frameControllers.first(where: { option.hasPrefix($0.rawValue) }) {
                namespace = (mode, String(arguments.removeLast().dropFirst(mode.rawValue.count)))
            }
            let frameMount = namespace != nil ? try takeMount(&arguments, direct: true) : nil
            var frameDelays: VPhoneANS2.Delays?
            if namespace?.mode == .startup {
                frameDelays = .init()
            } else if namespace?.mode == .stepped, arguments.last?.hasPrefix("--steps=") == true {
                frameDelays = try .init(volumeOption: arguments.removeLast())
            }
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
                } else if option.hasPrefix("--storage-"), storageMode == nil, sequence, arguments[1].hasPrefix("dcp-") {
                    let parts = option.dropFirst(2).split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                    guard let requested = VPhoneANSGuest.Mode(rawValue: String(parts[0])), requested.supportsFrames,
                          requested.usesVolume ? (parts.count == 2 && !parts[1].isEmpty) : parts.count == 1 else {
                        throw VPhoneT8110Error("Invalid frame option \(option)")
                    }
                    if requested.usesVolume { volumePath = String(parts[1]) }
                    storageMode = requested
                } else if option == "--display-stream" || Queries(rawValue: option) != nil,
                          !displayStream, sequence, arguments[1].hasPrefix("dcp-") {
                    displayStream = true
                    queries = Queries(rawValue: option)
                } else if option == "--linked-vdm" || option == "--called-vdm", vdmPlacement == .contiguous,
                          sequence || arguments[1] == "geometry-sample" || arguments[1] == "dcp-frame-sample" {
                    vdmPlacement = option == "--called-vdm" ? .called : .linked
                } else if option == "--inset-viewport", !insetViewport, arguments[1] == "dcp-frame-sample" {
                    insetViewport = true
                } else if option == "--indirect-cdm", !indirectCDM, supportsCDM {
                    indirectCDM = true
                } else if option == "--chained-cdm", !chainedCDM, supportsCDM {
                    chainedCDM = true
                } else { throw VPhoneT8110Error("Invalid frame option \(option)") }
                arguments.removeLast()
            }
            let displayModes = [displayCycle, displayLive, displayStream].filter { $0 }.count
            if let namespace {
                guard !namespace.path.isEmpty, volumePath != nil, storageMode?.storageProfile == .endpoint1 else {
                    throw VPhoneT8110Error("Native ANS display requires an endpoint volume and a namespace file")
                }
            }
            guard displayModes <= 1 else { throw VPhoneT8110Error("Choose one DCP cycle mode") }
            guard storageMode == nil || displayStream else {
                throw VPhoneT8110Error("Storage requires --display-stream, --display-modes, --display-resume, --display-off, --display-wake, --display-redraw or --display-redraw-modes")
            }
            if displayModes == 1 { displayIRQ = true; doubleBuffered = true }
            guard !frameCompute || !computedVertices else {
                throw VPhoneT8110Error("Choose one vertex generation mode")
            }
            guard !displayIRQ || doubleBuffered else {
                throw VPhoneT8110Error("--display-irq requires --double-buffer and a DCP frame sequence")
            }
            if arguments.count == 2, arguments[1] == "gfx-isolation" {
                try report(VPhoneGFXPermissionGuest.run())
                return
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
                          "graphics-sample": 5, "graphics": 4, "smp": 3,
                          "frames": 6, "frames-metal": 6, "dcp-frame-sample": 6, "dcp-frame": 5, "dcp-frame-reference": 5,
                          "dcp-frames": 6, "dcp-frames-metal": 6,
                          "display": 4, "present": 5, "gfx-images": 3, "dcp-image": 3, "dcp-callers": 3,
                          "ap-map": 3, "ap-readback": 3, "ap-readback-short": 3, "ap-tree": 3, "ap-tree-order": 3,
                          "ap-platform-map": 3, "ap-storage-map": 3, "ap-userspace-map": 3,
                          "ap-display-map": 3, "ap-gfx-map": 3, "ap-gfx3d-map": 3, "ap-rootfs-map": 3]
            let gfx = VPhoneASCEntry.Mode.gfx.map { "gfx-" + $0.rawValue }
            let dcp = VPhoneASCEntry.Mode.dcp.map { "dcp-" + $0.rawValue }
            let apModes = VPhoneAPEntry.Mode.allCases.map(\.rawValue)
            var stream: VPhoneDCPAFK.Series?
            if arguments.count == 4, arguments[1].hasPrefix("dcp-"),
               VPhoneASCEntry.Mode(rawValue: String(arguments[1].dropFirst(4)))?.isStream == true {
                guard let count = Int(arguments.removeLast()), let series = VPhoneDCPAFK.Series(rawValue: count) else {
                    throw VPhoneT8110Error("Expected 2...1024 DCP swaps")
                }
                stream = series
            }
            let asc = arguments.count == 3 && (gfx.contains(arguments[1]) || dcp.contains(arguments[1]))
            // The two GFX suites share command names but compare different reports.
            // Keep the original controls as the default for overlapping names.
            let h26Command = arguments.count == 3 && !asc ? VPhoneH26ASCEntry.Mode.gfx.first {
                arguments[1] == "h26-gfx-" + $0.rawValue || arguments[1] == "gfx-" + $0.rawValue
            } : nil
            let apCommand = arguments.count == 3 && apModes.contains(arguments[1])
            let geometryOptions = (7 ... 8).contains(arguments.count) && arguments[1] == "geometry-sample"
            let twoPrograms = arguments.count == 7 && (arguments[1] == "dcp-frame-sample" || sequences.contains(arguments[1]))
            let storageCommand = arguments.count == 3 ? VPhoneANSGuest.Mode(rawValue: arguments[1]) : nil
            guard arguments.count >= 3, counts[arguments[1]] == arguments.count || geometryOptions ||
                twoPrograms || asc || apCommand || h26Command != nil || storageCommand != nil else {
                let fixed = VPhoneASCEntry.Mode.dcp.filter { !$0.isStream }.map { "dcp-" + $0.rawValue }
                let streams = VPhoneASCEntry.Mode.dcp.filter(\.isStream).map { "dcp-" + $0.rawValue }
                let standalone = VPhoneANSGuest.Mode.allCases.filter { !$0.requiresFrame && !$0.usesVolume }.map(\.rawValue)
                let storageFlags = VPhoneANSGuest.Mode.allCases.filter(\.supportsFrames).map {
                    "--" + $0.rawValue + ($0.usesVolume ? "=<test.img>" : "")
                }
                throw VPhoneT8110Error("""
                Usage: vphone-t8110-lab inspect|verify|boot-plan|stage|\(standalone.joined(separator: "|"))|smoke|rtkit|smp <firmware directory>
                       vphone-t8110-lab storage-media <test.img> [new namespace.img]
                       vphone-t8110-lab \(VPhoneANSGuest.Mode.allCases.filter(\.usesVolume).map(\.rawValue).joined(separator: "|")) <firmware directory> <test.img> <new readback.img> [--steps=boot,enable,read] [--metadata=<volume name>|--mount=<new session file> [--verify-root=<volume name>]] [--native=<second test.img>|--native-io=<second test.img>|--native-file=<namespace.img>|--native-startup=<namespace.img>|--native-stepped=<namespace.img>]
                       vphone-t8110-lab gfx-images|\(gfx.joined(separator: "|")) <firmware directory>
                       vphone-t8110-lab h26-gfx-<mode> <firmware directory>
                       vphone-t8110-lab gfx-isolation
                       vphone-t8110-lab dcp-image|dcp-callers|\(fixed.joined(separator: "|")) <firmware directory>
                       vphone-t8110-lab \(streams.joined(separator: "|")) <firmware directory> [swap count]
                       vphone-t8110-lab ap-map|ap-readback|ap-readback-short|ap-tree|ap-tree-order <firmware directory>
                       vphone-t8110-lab ap-platform-map|ap-storage-map|ap-userspace-map|ap-display-map|ap-gfx-map|ap-gfx3d-map|ap-rootfs-map|\(apModes.joined(separator: "|")) <firmware directory>
                       vphone-t8110-lab exclusive|exclusive-model
                       vphone-t8110-lab queues <G14 capture.json>
                       vphone-t8110-lab archive <Metal binary archive>
                       vphone-t8110-lab sample <firmware directory> <trace.json>
                       vphone-t8110-lab shader-sample <firmware directory> <G14P compute.gpulib> <trace.json>
                       vphone-t8110-lab cdm-sample|submission-sample <firmware directory> <G14P compute.gpulib> <trace.json> [--indirect-cdm] [--chained-cdm]
                       vphone-t8110-lab cdm|submission|graphics|submit|display <firmware directory> <trace.json>
                       vphone-t8110-lab geometry-sample <firmware directory> <input.json> <G14P render.gpulib> <trace.json> [linear|gpu|twiddled [triangles|quads|u8|u16|u32|strip|strip8|strip16|strip32|restart8|restart16|restart32|indirect|indirect16|indirectRestart|multi|rebind]] [--linked-vdm | --called-vdm]
                       vphone-t8110-lab graphics-sample <firmware directory> <queued-geometry.json> <trace.json>
                       vphone-t8110-lab dcp-frame-sample <firmware directory> <compute.gpulib> <render.gpulib> <trace.json> [overlay.gpulib] [--inset-viewport] [--computed-vertices] [--linked-vdm | --called-vdm] [--indirect-cdm] [--chained-cdm]
                       vphone-t8110-lab dcp-frame|dcp-frame-reference <firmware directory> <trace.json> <frame.png>
                       vphone-t8110-lab frames|frames-metal <firmware directory> <compute.gpulib> <render.gpulib> <count> [background.gpulib] [--double-buffer] [--computed-vertices | --frame-compute] [--linked-vdm | --called-vdm] [--indirect-cdm] [--chained-cdm]
                       vphone-t8110-lab dcp-frames|dcp-frames-metal <firmware directory> <compute.gpulib> <render.gpulib> <count> [background.gpulib] [--double-buffer [--display-irq] | --display-cycle | --display-live | (--display-stream | --display-modes | --display-resume | --display-off | --display-wake | --display-redraw | --display-redraw-modes) [\(storageFlags.joined(separator: " | "))]] [--computed-vertices | --frame-compute] [--linked-vdm | --called-vdm] [--indirect-cdm] [--chained-cdm] [[--mount=<new session file> [--verify-root=<volume name>]] --native-startup=<namespace.img> | [--steps=boot,enable,read] [--mount=<new session file> [--verify-root=<volume name>]] --native-stepped=<namespace.img>]
                       vphone-t8110-lab reference|replay|present <firmware directory> <trace.json> <frame.png>
                """)
            }
            let directory = URL(fileURLWithPath: arguments[2], isDirectory: true)
            let board = try VPhoneD16Board(directory: directory)
            if let storageCommand {
                let storage = try VPhoneANSGuest(directory: directory, board: board, mode: storageCommand)
                try report(VPhoneD16Diagnostic.run(board, storage: storage))
                return
            }
            if let mode = h26Command {
                if mode.gfxH23MultiprocessWorkersEnabled {
                    let json = try VPhoneT8110LabWorkers.runThreeProcessCluster(
                        mode: mode, board: board, directory: directory)
                    FileHandle.standardOutput.write(json)
                    FileHandle.standardOutput.write(Data([10]))
                    return
                }
                try report(VPhoneASCPreload.loadGFX(directory).map {
                    try VPhoneH26ASCEntry.run($0, mode: mode, board: board, directory: directory)
                })
                return
            }
            if asc, let mode = VPhoneASCEntry.Mode(rawValue: String(arguments[1].dropFirst(4))) {
                if gfx.contains(arguments[1]) {
                    try report(VPhoneASCPreload.loadGFX(directory).map {
                        try VPhoneASCEntry.run($0, mode: mode, board: mode.gfxInputs == nil ? nil : board)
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
                                  vertices: vertices, vdmPlacement: vdmPlacement, insetViewport: insetViewport)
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
                                             indirectCDM: indirectCDM, chainedCDM: chainedCDM, frameCompute: frameCompute,
                                             storageProfile: storageMode?.storageProfile ?? .management)
                let volume = try volumePath.map { path in
                    let media = try readMedia(path)
                    let mount = frameMount.map { VPhoneANSMount(bytes: media.partition.count, session: $0.path, rootName: $0.name) }
                    return VPhoneANSVolume(media, mount: mount)
                }
                let storage = try storageMode.map {
                    try VPhoneANSGuest(directory: directory, board: board, mode: $0, after: loop.memory.ram,
                                       volume: volume, delays: frameDelays)
                }
                if let namespace, let volume, let storage {
                    volume.native = try VPhoneANSBoard(board: board, ram: storage.memory.dma, mode: namespace.mode,
                                                       path: namespace.path, delays: namespace.mode == .stepped ? storage.delays : nil)
                }
                try report(runLoop(loop, metal: arguments[1].hasSuffix("-metal"), boot: boot, storage: storage,
                                   displayIRQ: displayIRQ, displayCycle: displayCycle, liveSeries: liveSeries, queries: queries))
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
            case "ap-readback", "ap-readback-short", "ap-tree", "ap-tree-order":
                let tree: VPhoneD16BootStaging.Tree = switch arguments[1] {
                case "ap-tree": .verify
                case "ap-tree-order": .reordered
                default: .none
                }
                let staging = try VPhoneD16BootStaging(readback: VPhoneD16BootPlan(directory: directory), tree: tree)
                try report(VPhoneD16Diagnostic.run(board, staging: staging, shortHandoff: arguments[1] == "ap-readback-short"))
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
                                           board: board, directory: directory, replaySetup: true)
        setup.reportFrameTiming()
        guard setup.stop == "wait", setup.displayTiming?.withinBudget == true,
              setup.changedTextPages == 0, setup.logPaddingChanged == false,
              let afk = setup.afk, afk.phase == .modeReply, afk.powerResult == 0, afk.modeResult == 0,
              afk.hpd?.connected == true, afk.color?.bpp == 32, let timing = afk.timing else {
            throw VPhoneT8110Error("Missing DCP boot display mode \(setup.displayStop)")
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

    private static func takeMount(_ arguments: inout [String], direct: Bool) throws -> (path: String, name: String?)? {
        var rootName: String?
        if arguments.count >= 6, arguments.last?.hasPrefix("--verify-root=") == true {
            let name = String(arguments.removeLast().dropFirst("--verify-root=".count))
            guard arguments.count >= 6, !name.isEmpty, arguments.last?.hasPrefix("--mount=") == true else {
                throw VPhoneT8110Error("ANS root verification requires a mount and a volume name")
            }
            rootName = name
        }
        guard arguments.count >= 6, arguments.last?.hasPrefix("--mount=") == true else { return nil }
        let file = String(arguments.removeLast().dropFirst("--mount=".count))
        guard direct, !file.isEmpty else {
            throw VPhoneT8110Error("ANS mount requires a new session file and direct native I/O")
        }
        return (file, rootName)
    }

    static func readMedia(_ path: String, requireNamespace: Bool = false) throws -> VPhoneANSMedia {
        let url = URL(fileURLWithPath: path)
        guard try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
            throw VPhoneT8110Error("Expected a disposable ANS disk image file")
        }
        let data = try readBytes(path, limit: VPhoneANSMedia.limit)
        let media = try VPhoneANSMedia(data)
        if requireNamespace, data != media.image {
            throw VPhoneT8110Error("Native ANS file requires a normalized 4 KiB namespace")
        }
        return media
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
