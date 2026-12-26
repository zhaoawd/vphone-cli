import Foundation

/// The G14P setup experiment requires the same RX or RW/NX permission
/// under all three interpretations of each page (ordinary EL1, SPRR
/// EL1, SPRR GL1). Do not change a descriptor or grant an additional
/// mapping. The high bits of configuration 0xf3 remain opaque.
struct VPhoneGFXGuardLayout: Encodable, Equatable {
    let textPages, dataPages: Int
    let enters, exits: [Int]

    init(image: VPhoneASCPreload, physical: UInt64, permissions: VPhoneSPRR,
         control: UInt64, root: UInt64, tables: Data) throws {
        let page = VPhoneDeviceRAM.pageSize
        let invalid = VPhoneT8110Error("Unsupported GFX guarded mapping")
        guard image.tag != "dcp", image.mapping.executableBytes == image.codeBytes,
              image.mapping.writable == image.codeBytes ..< image.memory.count,
              physical == VPhoneASCPreload.isolatedBase,
              let window = image.sections["_rtk_page_tables"], window.size == tables.count,
              root == physical + UInt64(window.offset), control == 0x1_4019_8080,
              permissions.config == 0xF3, permissions.slots[7] == 0xF6D8,
              permissions.slots.compactMap({ $0 }).count == 1 else { throw invalid }
        textPages = image.codeBytes / page
        dataPages = (image.memory.count - image.codeBytes) / page
        for offset in stride(from: 0, to: image.memory.count, by: page) {
            let walk = try VPhoneGFXWalk(address: image.base + UInt64(offset), control: control,
                                         root: root, base: root, tables: tables)
            let text = offset < image.codeBytes
            let flags: UInt64 = text ? 0x4C3 : 0x0060_0000_0000_0443
            // SPRR index 12 selects 0101 (RX/RX), index 7 selects 1111 (RW/RW).
            let entry = (permissions.el1 >> (text ? 48 : 28)) & 15
            guard walk.plainTables, walk.physical == physical + UInt64(offset), walk.leaf == walk.physical | flags,
                  entry == (text ? 5 : 15) else { throw invalid }
        }

        // Only consider the original, digest-checked G14P executable range.
        // Unknown GENTER selectors are outside this experiment.
        var starts = [Int](), ends = [Int]()
        for offset in stride(from: 0, to: image.codeBytes, by: 4) {
            let word = image.memory.u32(offset)
            if word & 0xFFFF_FFF0 == 0x0020_1420 {
                guard word & 15 == 1 else { throw invalid }
                starts.append(offset)
            }
            if word == 0x0020_1400 { ends.append(offset) }
        }
        guard !starts.isEmpty, !ends.isEmpty, starts.count + ends.count <= 5 else { throw invalid }
        enters = starts
        exits = ends
    }
}
