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
}

/// Compare the physical alias experiment with a loader-supplied PTPB
/// and PTPS. In both cases the backing is the declared table reservation.
struct VPhoneGFXTableWindow: Encodable {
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

    init(_ image: VPhoneASCPreload, guestBase: UInt64? = nil) throws {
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
        var input = image.memory, fields = [Parameter]()
        for (tag, value) in [("PTPB", base), ("PTPS", declaredSize)] {
            let position = try config.offset + args.wordOffset(tag)
            let initial = try args.word(tag)
            fields.append(Parameter(tag: tag, offset: position, initial: initial, value: value))
            input.putLE(value, at: position)
        }
        parameters = fields
        preload = input
    }
}
