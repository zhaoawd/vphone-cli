/// TTBR0 snapshot for the measured DCP profile only. Resolve 25-bit
/// addresses via a 16-entry level-2 table and a 4 KiB level-3 table.
/// The owner must bound descriptor reads to its private table memory.
struct VPhoneDCPWalk: Equatable, Encodable {
    let address, root, parent, leaf, ipa: UInt64
    let attribute: UInt8

    var normalWritable: Bool {
        // No APTable write prohibition, AP[2] clear, AF set. Admit
        // the normal WB or non-cacheable attributes explicitly.
        parent & (1 << 62) == 0 && leaf & 0x480 == 0x400 &&
            (attribute == 0xFF || attribute == 0x44)
    }

    init(address: UInt64, control: UInt64, root: UInt64, mair: UInt64,
         read: (UInt64) throws -> UInt64) throws {
        let error = VPhoneT8110Error("Unsupported DCP translation")
        let mask: UInt64 = 0x0000_FFFF_FFFF_F000
        let limit: UInt64 = 1 << 36
        guard address < 1 << 25, control == 0x1_8120_0127,
              root < limit, root.isMultiple(of: 128) else { throw error }
        self.address = address
        self.root = root
        parent = try read(root + (address >> 21) * 8)
        let table = parent & mask
        guard parent & 3 == 3, table < limit, table != root & ~0xFFF else { throw error }
        leaf = try read(table + ((address >> 12) & 511) * 8)
        let frame = leaf & mask
        guard leaf & 3 == 3, frame < limit else { throw error }
        attribute = UInt8(truncatingIfNeeded: mair >> (((leaf >> 2) & 7) * 8))
        ipa = frame | (address & 0xFFF)
    }
}
