import Foundation

/// The preload carries packed little-endian tags and lengths. Some
/// entries are a single byte, so even a 64-bit value can be unaligned.
struct VPhoneRTKitParameters {
    private let fields: [String: Data]
    private let offsets: [String: Int]

    init(_ bytes: Data) throws {
        var fields = [String: Data]()
        var offsets = [String: Int]()
        let failure = VPhoneT8110Error("Invalid RTKit parameter entry")
        var cursor = bytes.startIndex
        while cursor < bytes.endIndex {
            guard fields.count < 512, bytes.endIndex - cursor >= 8 else { throw failure }
            let header = Data(bytes[cursor ..< cursor + 8])
            let tag = String(decoding: header.prefix(4).reversed(), as: UTF8.self)
            let count = Int(header.u32(4))
            cursor += 8
            guard header.prefix(4).allSatisfy({ (0x20 ... 0x7e).contains($0) }), fields[tag] == nil,
                  count > 0, count <= bytes.endIndex - cursor else { throw failure }
            fields[tag] = Data(bytes[cursor ..< cursor + count])
            offsets[tag] = cursor - bytes.startIndex
            cursor += count
        }
        guard !fields.isEmpty else { throw failure }
        self.fields = fields
        self.offsets = offsets
    }

    func word(_ tag: String) throws -> UInt64 {
        guard let bytes = fields[tag], bytes.count == 8 else {
            throw VPhoneT8110Error("Missing RTKit word \(tag)")
        }
        return bytes.u64(0)
    }

    func wordOffset(_ tag: String) throws -> Int {
        guard let offset = offsets[tag], fields[tag]?.count == 8 else {
            throw VPhoneT8110Error("Missing RTKit parameter location")
        }
        return offset
    }

    func uint32(_ tag: String) throws -> UInt32 {
        guard let bytes = fields[tag], bytes.count == 4 else {
            throw VPhoneT8110Error("Missing 32-bit RTKit field \(tag)")
        }
        return bytes.u32(0)
    }

    func uint32Offset(_ tag: String) throws -> Int {
        guard let offset = offsets[tag], fields[tag]?.count == 4 else {
            throw VPhoneT8110Error("Missing 32-bit RTKit parameter location")
        }
        return offset
    }

    func emptyField(_ tag: String, count: Int) throws -> Int {
        guard let offset = offsets[tag], let field = fields[tag], field.count == count,
              field.allSatisfy({ $0 == 0 }) else { throw VPhoneT8110Error("Expected empty RTKit field \(tag)") }
        return offset
    }
}

/// Obtain the panel name from the matching Customer board component.
/// Only the fixed-width display name field in private DCP data changes.
struct VPhoneDCPDisplayTarget: Encodable {
    private enum CodingKeys: CodingKey { case tag, offset, initial, value }
    let tag = "dspT"
    let initial = ""
    let offset: Int
    let value: String
    let preload: Data

    static func name(in board: Data) throws -> String {
        let marker = Data("dcp/iop-dcp-nub\0DispTarget".utf8)
        guard let range = board.range(of: marker),
              board.range(of: marker, in: range.upperBound ..< board.endIndex) == nil,
              let end = board[range.upperBound...].prefix(4).firstIndex(of: 0), end > range.upperBound,
              board[range.upperBound ..< end].allSatisfy({ (48 ... 57).contains($0) })
        else { throw VPhoneT8110Error("No unique D16AP display target") }
        return "DispTarget" + String(decoding: board[range.upperBound ..< end], as: UTF8.self)
    }

    init(directory: URL, image: VPhoneASCPreload) throws {
        let firmware = try VPhoneD16Firmware(manifest: Data(contentsOf: directory.appendingPathComponent("BuildManifest.plist")))
        guard image.tag == "dcp", let parameters = image.sections["_rtk_patchbay"],
              parameters.offset >= image.codeBytes, let path = firmware.components["iBoot"],
              path == "Firmware/all_flash/iBoot.d16.RELEASE.im4p"
        else { throw VPhoneT8110Error("Missing D16AP display metadata") }
        let component = try Data(contentsOf: directory.appendingPathComponent(path))
        try firmware.verify(component, component: "iBoot")
        value = try VPhoneD16Firmware.decoded(component) { try Self.name(in: Data($0)) }
        let name = Data(value.utf8) + Data([0])
        guard name.count <= 32, image.memory.range(of: name) != nil else {
            throw VPhoneT8110Error("Board display target not found in DCP")
        }
        let args = try VPhoneRTKitParameters(image.memory[parameters.offset ..< parameters.offset + parameters.size])
        offset = try parameters.offset + args.emptyField(tag, count: 32)
        var data = image.memory
        data.replaceSubrange(offset ..< offset + name.count, with: name)
        preload = data
    }
}

/// The DCP consumes RHB1 and RHS1 together when registering an
/// additional heap. The address is the next aligned private guest page.
struct VPhoneDCPHeap: Encodable {
    let base, initial: UInt64
    let offset, size: Int

    init(image: VPhoneASCPreload, base: UInt64) throws {
        let pages = try VPhoneASCPreload.Mapping(text: image.codeBytes, count: image.memory.count, alignData: true)
        guard image.tag == "dcp", let section = image.sections["_rtk_patchbay"], section.offset >= image.codeBytes,
              base == VPhoneASCPreload.isolatedBase + UInt64(pages.mappedBytes),
              pages.writable.upperBound == pages.mappedBytes else {
            throw VPhoneT8110Error("Invalid isolated DCP heap range")
        }
        let fields = try VPhoneRTKitParameters(image.memory[section.offset ..< section.offset + section.size])
        initial = try fields.word("RHB1")
        size = try Int(fields.uint32("RHS1"))
        guard initial == 0, (1 ... VPhoneDeviceRAM.transferLimit).contains(size),
              size.isMultiple(of: VPhoneDeviceRAM.pageSize), base <= .max - UInt64(size) else {
            throw VPhoneT8110Error("Unsupported DCP heap parameters")
        }
        self.base = base
        offset = try section.offset + fields.wordOffset("RHB1")
    }

    func install(in preload: inout Data) throws {
        guard offset <= preload.count - 8, preload.u64(offset) == initial else {
            throw VPhoneT8110Error("DCP heap base already assigned")
        }
        preload.putLE(base, at: offset)
    }
}

/// Compare the physical alias experiment with a loader-supplied PTPB
/// and PTPS. In both cases the backing is the declared table reservation.
/// Optional platform addresses supply the D16AP iBoot-verified WrAd/CpAd
/// pair (leaving IOBA and IOSZ at zero) strictly for isolated MMIO-map probes.
struct VPhoneGFXTableWindow: Encodable {
    struct Platform: Equatable {
        static let cpuOffset: UInt64 = 0x40_0000
        let wrapperBase: UInt64
        let cpuBase: UInt64

        init(device: VPhoneD16Device) throws {
            let page = UInt64(VPhoneDeviceRAM.pageSize)
            let base = device.base
            guard device.compatible == "iop,ascwrap-v4",
                  base >= Self.cpuOffset,
                  base.isMultiple(of: page),
                  device.size >= page,
                  base < (1 << 36),
                  device.size <= (1 << 36) - base else {
                throw VPhoneT8110Error("Unsupported GFX wrapper device window")
            }
            wrapperBase = base
            cpuBase = base - Self.cpuOffset
        }
    }

    struct UAT: Equatable {
        let gptbatBase: UInt64
        let pplBase: UInt64
        let sharedL2Base: UInt64

        init(gptbatBase: UInt64, pplBase: UInt64, sharedL2Base: UInt64) {
            self.gptbatBase = gptbatBase
            self.pplBase = pplBase
            self.sharedL2Base = sharedL2Base
        }
    }

    struct Parameter: Encodable {
        let tag: String
        let offset: Int
        let initial, value: UInt64
    }

    private enum CodingKeys: CodingKey { case base, declaredSize, offset, count, parameters }
    let base, declaredSize: UInt64
    let offset, count: Int
    let parameters: [Parameter]
    let preload: Data

    init(_ image: VPhoneASCPreload, guestBase: UInt64? = nil, platform: Platform? = nil, uat: UAT? = nil) throws {
        let failure = VPhoneT8110Error("No compatible GFX page table reservation")
        guard ["a000", "b000"].contains(image.tag),
              let config = image.sections["_rtk_patchbay"], let tables = image.sections["_rtk_page_tables"],
              tables.size == 8 * VPhoneDeviceRAM.pageSize, tables.offset.isMultiple(of: VPhoneDeviceRAM.pageSize),
              image.mapping.writable.contains(tables.offset), tables.size <= image.mapping.writable.upperBound - tables.offset
        else { throw failure }
        let args = try VPhoneRTKitParameters(image.memory[config.offset ..< config.offset + config.size])
        guard try args.word("PTPB") == 0, try args.word("PTPS") == 0 else { throw failure }
        offset = tables.offset
        count = tables.size
        guard let guestBase else {
            guard platform == nil, uat == nil else { throw failure }
            base = 0
            declaredSize = 0
            parameters = []
            preload = image.memory
            return
        }
        guard guestBase.isMultiple(of: UInt64(VPhoneDeviceRAM.pageSize)),
              guestBase <= UInt64.max - UInt64(image.memory.count) else { throw failure }
        base = guestBase + UInt64(offset)
        declaredSize = UInt64(count)
        var entries: [(String, UInt64)] = [("PTPB", base), ("PTPS", declaredSize)]
        if let platform {
            guard try args.word("CpAd") == 0, try args.word("WrAd") == 0,
                  try args.word("IOBA") == 0, try args.uint32("IOSZ") == 0 else { throw failure }
            entries.append(("WrAd", platform.wrapperBase))
            entries.append(("CpAd", platform.cpuBase))
        }
        if let uat {
            let page = UInt64(VPhoneDeviceRAM.pageSize)
            let limit: UInt64 = 1 << 36
            guard platform != nil,
                  try args.word("GptB") == 0, try args.word("GptS") == page,
                  try args.word("PplB") == 0, try args.word("Gx2S") == 0,
                  uat.gptbatBase.isMultiple(of: page), uat.pplBase.isMultiple(of: page),
                  uat.sharedL2Base.isMultiple(of: page),
                  uat.gptbatBase < limit, uat.pplBase < limit, uat.sharedL2Base < limit else { throw failure }
            entries.append(("GptB", uat.gptbatBase))
            entries.append(("PplB", uat.pplBase))
            entries.append(("Gx2S", uat.sharedL2Base))
        }
        var input = image.memory, fields = [Parameter]()
        for (tag, value) in entries {
            let position = try config.offset + args.wordOffset(tag)
            let initial = try args.word(tag)
            fields.append(Parameter(tag: tag, offset: position, initial: initial, value: value))
            input.putLE(value, at: position)
        }
        parameters = fields
        preload = input
    }
}
