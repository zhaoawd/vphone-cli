import Foundation

func testMetalArchive() throws {
    try rejects { _ = try VPhoneMetalArchive(Data()) }
    let header = Data([0xCB, 0xFE, 0xBA, 0xBE, 0, 0, 0, 1, 1, 0, 0, 0x13, 0, 0, 1, 0x42,
                       0, 0, 0, 32, 0, 0, 0, 32, 0, 0, 0, 4, 0, 0, 0, 0])
    try rejects { _ = try VPhoneMetalArchive(header) }
    try rejects { _ = try VPhoneMetalArchive(header + Data(repeating: 0, count: 32)) }
    var malformed = header
    malformed[4] = 255
    try rejects { _ = try VPhoneMetalArchive(malformed) }
}

func testLocalArchive(_ url: URL) throws {
    if url.lastPathComponent.hasPrefix("draw_") {
        let program = try loadDrawArchive(url)
        print("\(url.lastPathComponent) vertex \(program.vertex.count) bytes, fragment \(program.fragment.count) bytes")
        return
    }
    let bytes = try Data(contentsOf: url)
    let archive = try VPhoneMetalArchive(bytes)
    try check(!archive.programs.isEmpty)
    for program in archive.programs {
        try check(program.stage == "compute" && !program.code.isEmpty)
        try check(program.code.count.isMultiple(of: 2))
        try check(program.code == bytes[program.offset ..< (program.offset + program.code.count)])
        try testAGXArithmetic(program.code, name: url.deletingPathExtension().lastPathComponent)
        print("GPU subtype \(program.subtype), \(program.stage) main, \(program.code.count) bytes")
    }
    try rejects { _ = try VPhoneMetalArchive(bytes.prefix(bytes.count / 2)) }
}
