import Foundation

struct TestFailure: Error, CustomStringConvertible {
    let description: String
    init(_ message: String) { description = message }
}

func check(_ condition: @autoclosure () throws -> Bool, _ message: String = #function,
           file: StaticString = #fileID, line: UInt = #line) throws {
    guard try condition() else { throw TestFailure("\(file):\(line) \(message)") }
}

func rejects(_ message: String = #function, _ body: () throws -> Void) throws {
    do {
        try body()
    } catch let error as TestFailure {
        throw error
    } catch {
        return
    }
    throw TestFailure("unexpected success in \(message)")
}

@main
struct T8110Tests {
    private static func graphicsCore() throws {
        try testG14Queue()
        try testReferenceFrame()
        try testMetalArchive()
        try testAGXDecoderErrors()
        try testAGXCommands()
        try testDrawDecoder()
        try testAGXLayerDecoder()
        try testFragmentMath()
        try testAGXLayerReference()
        try testG14TextureDescriptor()
        try testG14Tiles()
    }

    private static func graphicsMetal(_ archives: [String]) throws {
        try testFrames()
        try testMetalReplay()
        try testTiledMetal()
        let graphics = archives.filter { URL(fileURLWithPath: $0).lastPathComponent.hasPrefix("draw_") }
        let compute = archives.filter { !graphics.contains($0) }
        if !compute.isEmpty { try testAGXMetal(compute) }
        if !graphics.isEmpty { try testAGXRenderMetal(graphics) }
    }

    /// Only use the board description, our synthetic submissions and
    /// optionally the archives built from Tests/T8110/Shaders.
    private static func graphics(_ arguments: ArraySlice<String>) throws {
        guard let directory = arguments.first else { throw TestFailure("Missing board directory") }
        let board = try VPhoneD16Board(directory: URL(fileURLWithPath: directory))
        try graphicsCore()
        try testReplayMemory(board)
        try testG14Submission(board)
        try testG14VDM(board)
        try testG14Loop(board)
        try testDCPLiveLink()
        try testG14Graphics(board)
        let archives = Array(arguments.dropFirst())
        if !archives.isEmpty {
            for path in archives { try testLocalArchive(URL(fileURLWithPath: path)) }
            let renderer = try VPhoneAGXRenderer()
            try testG14Viewports(board, renderer: renderer)
            if let path = archives.first(where: { URL(fileURLWithPath: $0).lastPathComponent == "draw_fill.gpulib" }) {
                try testG14ViewportColors(board, renderer, loadDrawArchive(URL(fileURLWithPath: path)))
            }
            try graphicsMetal(archives)
        }
    }

    static func main() {
        do {
            if CommandLine.arguments.count == 4, CommandLine.arguments[1] == "--dcp-wake-set",
               let count = Int(CommandLine.arguments[3]) {
                try testDCPWakeSet(CommandLine.arguments[2], count: count, data: FileHandle.standardInput.readDataToEndOfFile())
                return
            }
            if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--gfx-observation" {
                let mode = CommandLine.arguments[2]
                try testGFXObservation(mode, data: FileHandle.standardInput.readDataToEndOfFile())
                print("\(mode) checked both GFX reports")
                return
            }
            if CommandLine.arguments.dropFirst().contains("--gfx-worker") {
                exit(vphone_hv_gfx_worker_main(CommandLine.argc, CommandLine.unsafeArgv))
            }
            if CommandLine.arguments.dropFirst().contains("--dcp-worker") {
                exit(vphone_hv_dcp_worker_main(CommandLine.argc, CommandLine.unsafeArgv))
            }
            if CommandLine.arguments.dropFirst().first == "--graphics" {
                try graphics(CommandLine.arguments.dropFirst(2))
                print("T8110 graphics tests passed")
                return
            }
            try testD16Manifest()
            try testFirmwareInventory()
            try testBootImage()
            try testPMGRLayout()
            try testDCPSwap()
            try testDCPWakeSequence()
            try testAIC()
            try testSamsungUART()
            try testASC()
            try testASCRegisters()
            try testGFXWalk()
            try testGFXVectorSetup()
            try testGFXMappingChange()
            try testGFXGuardModel()
            try testGFXShadowTables()
            try testGFXSyncFault()
            try testGFXPlatform()
            try testH26GFXWalk()
            try testH26GFXVectorSetup()
            try testH26GFXGuardModel()
            try testH26GFXShadowTables()
            try testH26GFXSyncFault()
            try testAPDebugRegisters()
            try testAPBringUp()
            try testSART()
            try testNVMMU()
            try testANSMedia()
            try testPhysicalMemory()
            try testUATRead()
            try testUATWrite()
            try testDART()
            try testT8110RuntimeIntegration()
            try graphicsCore()
            if CommandLine.arguments.dropFirst().first == "--metal" {
                try graphicsMetal(Array(CommandLine.arguments.dropFirst(2)))
            } else if CommandLine.arguments.dropFirst().first == "--archive" {
                for path in CommandLine.arguments.dropFirst(2) { try testLocalArchive(URL(fileURLWithPath: path)) }
            } else if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--boot" {
                try testTargetBootPlan(URL(fileURLWithPath: CommandLine.arguments[2]))
            } else if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--gfx" {
                try testGFXImages(URL(fileURLWithPath: CommandLine.arguments[2]))
                try testH26GFXImages(URL(fileURLWithPath: CommandLine.arguments[2]))
            } else if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--dcp" {
                try testDCPImage(URL(fileURLWithPath: CommandLine.arguments[2]))
            } else if let directory = CommandLine.arguments.dropFirst().first {
                let url = URL(fileURLWithPath: directory)
                let board = try VPhoneD16Board(directory: url)
                try testTargetTree(url)
                try testT8110BoardRuntimeTopology(board)
                try testT8110MultiprocessBusBridge(board)
            }
            print("T8110 tests passed")
        } catch {
            FileHandle.standardError.write(Data("T8110 test failure: \(error)\n".utf8))
            exit(1)
        }
    }
}
