import Foundation
import zlib

/// Match the geometry of a small 512-byte diskutil image, including padding
/// before and after the partition. Only the three NXSB fields are populated.
func testANSMedia() throws {
    let entry = 1024, start = 40 * 512, length = 33 * 4096
    let last = (start + length) / 512 + 35, backup = (last - 32) * 512
    var image = Data(count: (last + 1) * 512)
    image[450] = 0xEE
    image.putLE(UInt32(1), at: 454)
    image.putLE(UInt32(last), at: 458)
    image.putLE(UInt16(0xAA55), at: 510)
    image.replaceSubrange(entry ..< entry + 16, with: [0xEF, 0x57, 0x34, 0x7C, 0, 0, 0xAA, 0x11,
                                                       0xAA, 0x11, 0, 0x30, 0x65, 0x43, 0xEC, 0xAC])
    image[entry + 16] = 2
    image.putLE(UInt64(40), at: entry + 32)
    image.putLE(UInt64(40 + length / 512 - 1), at: entry + 40)
    image[start - 1] = 0xEF
    image.replaceSubrange(start + 32 ..< start + 36, with: "NXSB".utf8)
    image.putLE(UInt32(4096), at: start + 36)
    image.putLE(UInt64(33), at: start + 40)
    image[start + length - 1] = 0xAB
    image[start + length] = 0xCD
    for (lba, other, table) in [(1, last, 2), (last, 1, last - 32)] {
        let h = lba * 512
        image.replaceSubrange(h ..< h + 8, with: "EFI PART".utf8)
        image.putLE(UInt32(0x10000), at: h + 8)
        image.putLE(UInt32(92), at: h + 12)
        image.putLE(UInt64(lba), at: h + 24)
        image.putLE(UInt64(other), at: h + 32)
        image.putLE(UInt64(34), at: h + 40)
        image.putLE(UInt64(last - 33), at: h + 48)
        image[h + 56] = 1
        image.putLE(UInt64(table), at: h + 72)
        image.putLE(UInt32(128), at: h + 80)
        image.putLE(UInt32(128), at: h + 84)
    }
    func seal(_ bytes: inout Data, mirror: Bool = true) {
        func crc(_ range: Range<Int>) -> UInt32 {
            bytes.subdata(in: range).withUnsafeBytes {
                UInt32(zlib.crc32(0, $0.bindMemory(to: UInt8.self).baseAddress, UInt32($0.count)))
            }
        }
        if mirror { bytes.replaceSubrange(backup ..< backup + 16384, with: bytes[entry ..< entry + 16384]) }
        for (h, table) in [(512, entry), (last * 512, backup)] {
            bytes.putLE(crc(table ..< table + 16384), at: h + 88)
            bytes.putLE(UInt32(0), at: h + 16)
            bytes.putLE(crc(h ..< h + 92), at: h + 16)
        }
    }
    seal(&image)
    let disk = try VPhoneANSMedia(image)
    let layout = disk.layout
    try check(layout.sourceBlockBytes == 512 && layout.sourceFirstLBA == 40)
    try check(layout.namespaceBlocks == 44 && layout.firstLBA == 6 && layout.partitionBlocks == 33)
    let expected = image.subdata(in: start ..< start + length)
    try check(disk.image.count == 44 * 4096 && disk.partition == expected)
    try check(disk.image.u64(4096 + 32) == 43 && disk.image.u64(4096 + 40) == 6)
    try check(disk.image.u64(43 * 4096 + 72) == 39 && disk.image.u64(8192 + 40) == 38)
    let again = try VPhoneANSMedia(disk.image)
    try check(again.layout.sourceBlockBytes == 4096 && again.image == disk.image && again.partition == expected)
    try check(again.layout.partitionCRC32 == layout.partitionCRC32)
    for truncated in [Data(), Data(image.prefix(512)), Data(image.dropLast(512)), Data(image.dropLast())] {
        try rejects { _ = try VPhoneANSMedia(truncated) }
    }
    for i in [450, 454, 458, 510, 512, 512 + 16, last * 512 + 16, entry + 64, backup + 64,
              start + 32, start + 36, start + 40] {
        var bad = image
        bad[i] ^= 1
        try rejects("media corruption at \(i)") { _ = try VPhoneANSMedia(bad) }
    }
    // Reseal after edits so that a checksum rejection cannot hide a geometry error.
    for i in [512 + 24, 512 + 32, 512 + 40, 512 + 48, 512 + 56, 512 + 72,
              last * 512 + 72, 512 + 80, 512 + 84, entry, entry + 128, entry + 32, entry + 40, backup + 56] {
        var bad = image
        bad[i] ^= 1
        seal(&bad, mirror: i != backup + 56)
        try rejects("resealed media at \(i)") { _ = try VPhoneANSMedia(bad) }
    }
    for i in [entry + 32, entry + 40, 512 + 72, start + 40] {
        var bad = image
        bad.putLE(UInt64.max, at: i)
        seal(&bad)
        try rejects("invalid extent at \(i)") { _ = try VPhoneANSMedia(bad) }
    }
    var blank = image
    blank.resetBytes(in: start ..< start + length)
    try rejects("partition type without a container") { _ = try VPhoneANSMedia(blank) }
}
