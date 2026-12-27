import CryptoKit
import Foundation
import MachO

/// Only the unmodified 24A437 G14P and DCP images are eligible for this
/// isolated ASC experiment. No firmware or executable bytes are distributed.
struct VPhoneASCPreload: Encodable {
    static let isolatedBase: UInt64 = 0x8_0000_0000
    struct Section: Encodable {
        let offset: Int
        let size: Int
    }

    private static let gfx = [
        "a000": "92c09d0260bf33d4a8c7cf2c5397e13284a0bb74351b65851417f3eba40280d9",
        "b000": "665184f282b0e6a588971a27e4c53f17e96e3f2dfe8fd0764bbcfd5f466cacfd",
    ]
    private static let dcp = "5e5ff2a1fc48b48e9b13078a09df19111b77ef4d0c328897a638400a226d672c"
    private enum CodingKeys: CodingKey { case tag, uuid, runtime, entryOffset, codeBytes, sections, mapping }
    struct Mapping: Encodable {
        let prefix, mappedBytes, executableBytes: Int
        let writable: Range<Int>

        init(text: Int, count: Int, alignData: Bool = false) throws {
            let mask = VPhoneDeviceRAM.pageSize - 1
            prefix = alignData ? (-text & mask) : 0
            let start = (prefix + text + mask) & ~mask, end = (prefix + count) & ~mask
            guard text > 0, start < end else { throw VPhoneT8110Error("Invalid ASC page boundaries") }
            executableBytes = (prefix + text) & ~mask
            mappedBytes = (prefix + count + mask) & ~mask
            writable = start ..< end
        }
    }
    let mapping: Mapping
    struct DataStore: Encodable {
        let offset, width: Int
        let reg: UInt32
    }

    /// Only a decoded, aligned scalar store into the data portion of
    /// the page shared by __TEXT and __DATA is eligible for emulation.
    func dataStore(offset: UInt64, syndrome: UInt64) -> DataStore? {
        let access = vphone_mmio_access(syndrome)
        let width = Int(access.width)
        guard syndrome >> 32 == 0, syndrome >> 26 == 0x24, syndrome & (1 << 25) != 0,
              syndrome & 0x7fff == 0x4f, access.valid, access.store, !access.sse, access.sf == (width == 8),
              offset >= codeBytes, offset <= mapping.writable.lowerBound - width,
              offset.isMultiple(of: UInt64(width)) else { return nil }
        return .init(offset: Int(offset), width: width, reg: access.reg)
    }
    let tag: String
    let uuid: String
    let runtime: String
    let entryOffset: Int
    let codeBytes: Int
    let sections: [String: Section]
    let sharedData: Section?
    let memory: Data
    let base: UInt64

    private static func container(_ directory: URL, _ component: String) throws -> Data {
        let release = try VPhoneD16Firmware(manifest: Data(contentsOf: directory.appendingPathComponent("BuildManifest.plist")))
        guard let path = release.components[component] else { throw VPhoneT8110Error("Missing \(component) path") }
        let image = try Data(contentsOf: directory.appendingPathComponent(path))
        try release.verify(image, component: component)
        return image
    }

    static func loadDCP(_ directory: URL) throws -> Self {
        try VPhoneD16Firmware.decoded(container(directory, "DCP")) { try Self(member: Data($0), tag: "dcp") }
    }

    static func loadGFX(_ directory: URL) throws -> [Self] {
        try VPhoneD16Firmware.decoded(container(directory, "GFX")) { bytes in
            let raw = UnsafeRawBufferPointer(bytes)
            let members = try VPhoneD16Firmware.archive(raw)
            guard Set(members.keys) == Set(gfx.keys) else { throw VPhoneT8110Error("Unexpected 24A437 GFX members") }
            return try members.sorted(by: { $0.key < $1.key }).map { try Self(member: Data(raw[$0.value]), tag: $0.key) }
        }
    }

    init(member: Data, tag: String) throws {
        let hash = SHA256.hash(data: member).map { String(format: "%02x", $0) }.joined()
        guard (tag == "dcp" ? Self.dcp : Self.gfx[tag]) == hash else {
            throw VPhoneT8110Error("Unknown or altered ASC image \(tag)")
        }
        let failure = VPhoneT8110Error("Invalid ASC preload layout")
        var text: UInt64?, pc: UInt64?, identifier: String?
        var sections: [String: Section] = [:]
        var sharedData: Section?
        var loaded = Data()
        var executable = 0
        let page: UInt64 = tag == "dcp" ? 4096 : UInt64(VPhoneDeviceRAM.pageSize)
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
                        if key == "_RTK_EXT_SHD_DTA" && name == "__DATA_SHARED_RO" {
                            guard sharedData == nil, section.addr >= segment.vmaddr, section.size <= segment.vmsize,
                                  section.addr - segment.vmaddr <= segment.vmsize - section.size else { throw failure }
                            sharedData = Section(offset: Int(section.addr - base), size: Int(section.size))
                            continue
                        }
                        guard key.hasPrefix("_rtk_") || (key == "__lcxx_override" && name == "__TEXT") else { continue }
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
        self.sharedData = sharedData
        mapping = try .init(text: executable, count: loaded.count)
        guard entryOffset < mapping.executableBytes else { throw failure }
    }
}
