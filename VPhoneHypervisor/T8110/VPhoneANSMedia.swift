import Foundation
import zlib

/// One disposable, single-partition GPT image. Translate only the GPT to
/// the ANS namespace block size. The APFS container remains byte-for-byte
/// identical. Checking the NXSB geometry cannot establish mountability.
struct VPhoneANSMedia {
    struct Layout: Encodable {
        let sourceBlockBytes: Int
        let sourceFirstLBA: Int
        let namespaceBlocks: Int
        let firstLBA: Int
        let partitionBlocks: Int
        let partitionCRC32: UInt32
    }

    static let limit = 32 << 20
    private static let headerBytes = 92
    private static let tableBytes = 128 * 128
    private static let signature = Data("EFI PART".utf8)
    private static let apfs = Data([0xEF, 0x57, 0x34, 0x7C, 0, 0, 0xAA, 0x11,
                                    0xAA, 0x11, 0, 0x30, 0x65, 0x43, 0xEC, 0xAC])
    let layout: Layout
    let image: Data
    let partition: Data

    init(_ bytes: Data) throws {
        let page = VPhoneNVMMU.page
        guard bytes.count >= 2 * Self.tableBytes + 4 * page, bytes.count <= Self.limit else {
            throw VPhoneT8110Error("Invalid ANS test image size")
        }
        let source = Data(bytes)
        let sector = source[512 ..< 520] == Self.signature ? 512 : page
        let last = source.count / sector - 1
        let tableBlocks = Self.tableBytes / sector
        guard source.count.isMultiple(of: sector), source[450] == 0xEE,
              source.u32(454) == 1, source.u32(458) == last, source.u16(510) == 0xAA55,
              source[462 ..< 510].allSatisfy({ $0 == 0 }) else {
            throw VPhoneT8110Error("Invalid ANS protective MBR")
        }

        // The only accepted tables occupy fixed positions. Never address
        // the input using an unchecked LBA, entry count or header length.
        func header(_ lba: Int, alternate: Int, table: Int) throws -> Data {
            let offset = lba * sector
            var h = source.subdata(in: offset ..< offset + Self.headerBytes)
            let stored = h.u32(16)
            h.putLE(UInt32(0), at: 16)
            guard h.prefix(8) == Self.signature, h.u32(8) == 0x10000, h.u32(12) == Self.headerBytes,
                  Self.crc(h) == stored, h.u32(20) == 0, h.u64(24) == lba, h.u64(32) == alternate,
                  h.u64(40) == 2 + tableBlocks, h.u64(48) == last - tableBlocks - 1,
                  h[56 ..< 72].contains(where: { $0 != 0 }), h.u64(72) == table,
                  h.u32(80) == 128, h.u32(84) == 128 else {
                throw VPhoneT8110Error("Invalid ANS GPT header at LBA \(lba)")
            }
            return h
        }
        let primary = try header(1, alternate: last, table: 2)
        let backup = try header(last, alternate: 1, table: last - tableBlocks)
        var entries = source.subdata(in: 2 * sector ..< 2 * sector + Self.tableBytes)
        guard primary[56 ..< 72] == backup[56 ..< 72], primary.u32(88) == backup.u32(88),
              Self.crc(entries) == primary.u32(88),
              entries == source[(last - tableBlocks) * sector ..< last * sector],
              entries.prefix(16) == Self.apfs, entries[16 ..< 32].contains(where: { $0 != 0 }),
              entries.dropFirst(128).allSatisfy({ $0 == 0 }) else {
            throw VPhoneT8110Error("Expected matching GPT tables with one ANS test partition")
        }
        let first = entries.u64(32), end = entries.u64(40)
        guard first >= primary.u64(40), first <= end, end <= primary.u64(48) else {
            throw VPhoneT8110Error("ANS partition exceeds usable GPT range")
        }
        let begin = Int(first) * sector, size = (Int(end - first) + 1) * sector
        guard begin.isMultiple(of: page), size.isMultiple(of: page),
              source[begin + 32 ..< begin + 36] == Data("NXSB".utf8),
              source.u32(begin + 36) == page, source.u64(begin + 40) == size / page else {
            throw VPhoneT8110Error("ANS partition has no matching APFS container geometry")
        }
        partition = source.subdata(in: begin ..< begin + size)
        let tables = Self.tableBytes / page, start = 2 + tables, blocks = size / page
        let tail = start + blocks + tables
        layout = Layout(sourceBlockBytes: sector, sourceFirstLBA: Int(first), namespaceBlocks: tail + 1,
                        firstLBA: start, partitionBlocks: blocks, partitionCRC32: Self.crc(partition))
        var result = Data(count: (tail + 1) * page)
        result.replaceSubrange(0 ..< 512, with: source.prefix(512))
        result.putLE(UInt32(tail), at: 458)
        entries.putLE(UInt64(start), at: 32)
        entries.putLE(UInt64(start + blocks - 1), at: 40)
        let tableCRC = Self.crc(entries)
        for (lba, other, table) in [(1, tail, 2), (tail, 1, tail - tables)] {
            var h = primary
            h.putLE(UInt64(lba), at: 24)
            h.putLE(UInt64(other), at: 32)
            h.putLE(UInt64(start), at: 40)
            h.putLE(UInt64(start + blocks - 1), at: 48)
            h.putLE(UInt64(table), at: 72)
            h.putLE(tableCRC, at: 88)
            h.putLE(Self.crc(h), at: 16)
            result.replaceSubrange(lba * page ..< lba * page + h.count, with: h)
            result.replaceSubrange(table * page ..< table * page + entries.count, with: entries)
        }
        result.replaceSubrange(start * page ..< start * page + size, with: partition)
        image = result
    }

    static func crc(_ bytes: Data) -> UInt32 {
        bytes.withUnsafeBytes {
            UInt32(zlib.crc32(0, $0.bindMemory(to: UInt8.self).baseAddress, UInt32($0.count)))
        }
    }
}
