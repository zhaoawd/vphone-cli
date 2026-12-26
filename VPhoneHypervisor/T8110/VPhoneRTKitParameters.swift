import Foundation

/// The preload carries packed little-endian tags and lengths. Some
/// entries are a single byte, so even a 64-bit value can be unaligned.
struct VPhoneRTKitParameters {
    private let fields: [String: Data]

    init(_ bytes: Data) throws {
        var fields = [String: Data]()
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
            cursor += count
        }
        guard !fields.isEmpty else { throw failure }
        self.fields = fields
    }

    func word(_ tag: String) throws -> UInt64 {
        guard let bytes = fields[tag], bytes.count == 8 else {
            throw VPhoneT8110Error("Missing RTKit word \(tag)")
        }
        return bytes.u64(0)
    }
}

/// Test whether an uninitialized PTPB can be used as a physical alias
/// of the firmware's own page-table reservation. No image bytes change.
struct VPhoneGFXTableWindow: Encodable {
    let base, declaredSize: UInt64
    let offset, count: Int

    init(_ image: VPhoneASCPreload) throws {
        let failure = VPhoneT8110Error("No compatible GFX page table reservation")
        guard ["a000", "b000"].contains(image.tag),
              let config = image.sections["_rtk_patchbay"], let tables = image.sections["_rtk_page_tables"],
              tables.size == 8 * VPhoneDeviceRAM.pageSize, tables.offset.isMultiple(of: VPhoneDeviceRAM.pageSize),
              image.mapping.writable.contains(tables.offset), tables.size <= image.mapping.writable.upperBound - tables.offset
        else { throw failure }
        let args = try VPhoneRTKitParameters(image.memory[config.offset ..< config.offset + config.size])
        base = try args.word("PTPB")
        declaredSize = try args.word("PTPS")
        guard base == 0, declaredSize == 0 else { throw failure }
        offset = tables.offset
        count = tables.size
    }
}
