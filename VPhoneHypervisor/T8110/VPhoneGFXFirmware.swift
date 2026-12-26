import CryptoKit
import Foundation
import MachO

/// Only the two unmodified 24A437 G14P members are eligible for the
/// isolated ASC experiment. No firmware or executable bytes are distributed.
struct VPhoneGFXFirmware: Encodable {
    struct Section: Encodable {
        let offset: Int
        let size: Int
    }

    private static let digests = [
        "a000": "92c09d0260bf33d4a8c7cf2c5397e13284a0bb74351b65851417f3eba40280d9",
        "b000": "665184f282b0e6a588971a27e4c53f17e96e3f2dfe8fd0764bbcfd5f466cacfd",
    ]
    private enum CodingKeys: CodingKey { case tag, uuid, runtime, entryOffset, codeBytes, sections }
    let tag: String
    let uuid: String
    let runtime: String
    let entryOffset: Int
    let codeBytes: Int
    let sections: [String: Section]
    let memory: Data
    let base: UInt64

    static func load(_ directory: URL) throws -> [Self] {
        let release = try VPhoneD16Firmware(manifest: Data(contentsOf: directory.appendingPathComponent("BuildManifest.plist")))
        guard let path = release.components["GFX"] else { throw VPhoneT8110Error("Missing GFX path") }
        let image = try Data(contentsOf: directory.appendingPathComponent(path))
        try release.verify(image, component: "GFX")
        return try VPhoneD16Firmware.decoded(image) { bytes in
            let raw = UnsafeRawBufferPointer(bytes)
            let members = try VPhoneD16Firmware.archive(raw)
            guard Set(members.keys) == Set(digests.keys) else { throw VPhoneT8110Error("Unexpected 24A437 GFX members") }
            return try members.sorted(by: { $0.key < $1.key }).map { try Self(member: Data(raw[$0.value]), tag: $0.key) }
        }
    }

    init(member: Data, tag: String) throws {
        let hash = SHA256.hash(data: member).map { String(format: "%02x", $0) }.joined()
        guard Self.digests[tag] == hash else { throw VPhoneT8110Error("Unknown or altered G14P member \(tag)") }
        let failure = VPhoneT8110Error("Invalid GFX preload layout")
        var text: UInt64?, pc: UInt64?, identifier: String?
        var sections: [String: Section] = [:]
        var loaded = Data()
        var executable = 0
        let page = UInt64(VPhoneDeviceRAM.pageSize)
        try member.withUnsafeBytes { raw in
            let header = raw.loadUnaligned(as: mach_header_64.self)
            guard header.cputype == CPU_TYPE_ARM64, header.filetype == MH_PRELOAD else { throw failure }
            try VPhoneD16Firmware.loadCommands(raw) { command, cursor, length in
                switch command.cmd {
                case UInt32(LC_SEGMENT_64):
                    let size = MemoryLayout<segment_command_64>.size
                    let record = MemoryLayout<section_64>.size
                    guard length >= size else { throw failure }
                    var segment = raw.loadUnaligned(fromByteOffset: cursor, as: segment_command_64.self)
                    if segment.vmsize == 0 && segment.filesize == 0 { return }
                    let name = withUnsafeBytes(of: &segment.segname) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
                    if text == nil {
                        guard name == "__TEXT", segment.initprot == 5 else { throw failure }
                        text = segment.vmaddr
                        executable = Int(segment.vmsize)
                    } else if segment.initprot != 3 { throw failure }
                    guard let base = text, segment.vmaddr >= base, segment.vmaddr - base == loaded.count,
                          segment.vmaddr.isMultiple(of: page), segment.vmsize.isMultiple(of: page),
                          length == size + Int(segment.nsects) * record, segment.filesize == segment.vmsize,
                          segment.fileoff <= raw.count, segment.filesize <= UInt64(raw.count) - segment.fileoff
                    else { throw failure }
                    for i in 0 ..< Int(segment.nsects) {
                        var section = raw.loadUnaligned(fromByteOffset: cursor + size + i * record, as: section_64.self)
                        let key = withUnsafeBytes(of: &section.sectname) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
                        guard key.hasPrefix("_rtk_") else { continue }
                        guard sections[key] == nil, section.addr >= segment.vmaddr, section.size <= segment.vmsize,
                              section.addr - segment.vmaddr <= segment.vmsize - section.size else { throw failure }
                        sections[key] = Section(offset: Int(section.addr - base), size: Int(section.size))
                    }
                    let start = Int(segment.fileoff)
                    loaded.append(contentsOf: raw[start ..< start + Int(segment.filesize)])
                case UInt32(LC_UNIXTHREAD):
                    pc = try VPhoneD16Firmware.threadPC(raw, offset: cursor, length: length, previous: pc)
                case UInt32(LC_UUID):
                    guard length == MemoryLayout<uuid_command>.size, identifier == nil else { throw failure }
                    let command = raw.loadUnaligned(fromByteOffset: cursor, as: uuid_command.self)
                    identifier = UUID(uuid: command.uuid).uuidString
                default: break
                }
            }
        }
        guard let text, let pc, let identifier, pc >= text, pc - text < executable, pc.isMultiple(of: 4),
              let start = loaded.range(of: Data("RTKit_release-".utf8))?.lowerBound,
              let end = loaded[start...].firstIndex(of: 0), end - start < 128,
              let version = String(data: loaded[start ..< end], encoding: .ascii) else { throw failure }
        self.tag = tag
        uuid = identifier
        runtime = version
        entryOffset = Int(pc - text)
        codeBytes = executable
        memory = loaded
        base = text
        self.sections = sections
    }
}
