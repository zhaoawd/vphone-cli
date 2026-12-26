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
    static func main() {
        do {
            try testD16Manifest()
            try testFirmwareInventory()
            try testBootImage()
            try testPMGRLayout()
            try testDCPSwap()
            try testAIC()
            try testSamsungUART()
            try testASC()
            try testASCRegisters()
            try testAPDebugRegisters()
            try testSART()
            try testNVMMU()
            try testPhysicalMemory()
            try testUATRead()
            try testUATWrite()
            try testDART()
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
            if CommandLine.arguments.dropFirst().first == "--metal" {
                try testFrames()
                try testMetalReplay()
                try testTiledMetal()
                let archives = CommandLine.arguments.dropFirst(2)
                let graphics = archives.filter { URL(fileURLWithPath: $0).lastPathComponent.hasPrefix("draw_") }
                let compute = archives.filter { !graphics.contains($0) }
                if !compute.isEmpty { try testAGXMetal(compute) }
                if !graphics.isEmpty { try testAGXRenderMetal(graphics) }
            } else if CommandLine.arguments.dropFirst().first == "--archive" {
                for path in CommandLine.arguments.dropFirst(2) { try testLocalArchive(URL(fileURLWithPath: path)) }
            } else if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--boot" {
                try testTargetBootPlan(URL(fileURLWithPath: CommandLine.arguments[2]))
            } else if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--gfx" {
                try testGFXImages(URL(fileURLWithPath: CommandLine.arguments[2]))
            } else if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--dcp" {
                try testDCPImage(URL(fileURLWithPath: CommandLine.arguments[2]))
            } else if let directory = CommandLine.arguments.dropFirst().first {
                try testTargetTree(URL(fileURLWithPath: directory))
            }
            print("T8110 tests passed")
        } catch {
            FileHandle.standardError.write(Data("T8110 test failure: \(error)\n".utf8))
            exit(1)
        }
    }
}
