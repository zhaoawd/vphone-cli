import Foundation

func testAFKWrap() throws {
    for count in [Int.min, -1, 0, 1, 1025, Int.max] {
        try check(VPhoneDCPAFK.Series(rawValue: count) == nil)
    }
    for count in [2, 8, 27, 64, 84, 260, 1024] {
        let series = VPhoneDCPAFK.Series(rawValue: count)
        try check(series?.rawValue == count && series?.additionalSwaps == max(0, count - 8))
    }
    for sequence: UInt16 in 1 ... 3077 {
        let word: UInt32 = VPhoneDCPAFK.commandHeader(sequence)
        try check(word & 0xFFFF_00FF == 2)
        try check(word >> 8 == UInt32(sequence % 256))
    }
    for block in [64, 128] {
        let offset = block == 64 ? 0 : 16384
        let capacity = 16384 - 3 * block
        var initial = Data(count: 32768)
        initial.putLE(UInt32(capacity), at: offset)
        let word = UInt64(offset / 64) << 32 | 0x0100_0000
        guard let ring = initial.withUnsafeBytes({ VPhoneDCPAFK.Ring(word, $0) }) else {
            throw TestFailure("Missing ring for AFK wrap test")
        }
        func entry(_ count: Int) -> Data {
            var bytes = Data(repeating: 0x69, count: count)
            bytes.putLE(UInt32(0x2050_4F49), at: 0)
            bytes.putLE(UInt32(count - 16), at: 4)
            bytes.putLE(UInt32(31), at: 8)
            bytes.putLE(UInt32(4), at: 12)
            return bytes
        }
        func empty(_ cursor: Int) -> Data {
            var bytes = initial
            bytes.putLE(UInt32(cursor), at: offset + block)
            bytes.putLE(UInt32(cursor), at: offset + 2 * block)
            return bytes
        }
        let last = capacity - block, start = ring.dataOffset
        for size in [block - 1, block, block + 1, 2 * block, 2 * block + 5] {
            var bytes = empty(last)
            let record = entry(size)
            let wraps = size > block
            let stride = (size + block - 1) / block * block
            let next = wraps ? stride : 0
            let result = bytes.withUnsafeMutableBytes { ring.publish(record, at: last, in: $0) }
            try check(result == next, "Missing AFK publication at ring end")
            var expected = empty(last)
            expected.putLE(UInt32(next), at: offset + 2 * block)
            if wraps {
                expected.replaceSubrange(start + last ..< start + last + 16, with: record.prefix(16))
                expected.replaceSubrange(start ..< start + size, with: record)
            } else {
                expected.replaceSubrange(start + last ..< start + last + size, with: record)
            }
            try check(bytes == expected)
            let packet = bytes.withUnsafeBytes { ring.peek($0, cursor: last) }
            try check(packet?.next == next && packet?.type == 4 && packet?.channel == 31)
            try check(packet?.body == record.dropFirst(16))
            try check(bytes.withUnsafeBytes { ring.peek($0, cursor: 0) } == nil)
            try check(bytes.withUnsafeMutableBytes { ring.publish(record, at: last, in: $0) } == nil && bytes == expected)
            if wraps {
                for field in [0, 4, 8, 12] {
                    var broken = bytes
                    broken[start + field] ^= 1
                    try check(broken.withUnsafeBytes { ring.peek($0, cursor: last) } == nil)
                }
                var partial = bytes
                partial.putLE(UInt32(stride - block), at: offset + 2 * block)
                try check(partial.withUnsafeBytes { ring.peek($0, cursor: last) } == nil)
            }
        }
        for cursor in [0, block, last] {
            for size in [capacity - 1, capacity, capacity + 1] {
                var bytes = empty(cursor)
                try check(bytes.withUnsafeMutableBytes { ring.publish(entry(size), at: cursor, in: $0) } == nil)
                try check(bytes == empty(cursor))
            }
        }
        var unsafe = empty(last)
        try check(unsafe.withUnsafeMutableBytes { ring.publish(entry(last), at: last, in: $0) } == nil)
        try check(unsafe == empty(last))
        unsafe.putLE(UInt32(0x2050_4F49), at: start + last)
        unsafe.putLE(UInt32.max, at: start + last + 4)
        unsafe.putLE(UInt32(block), at: offset + 2 * block)
        try check(unsafe.withUnsafeBytes { ring.peek($0, cursor: last) } == nil)
    }
    print("Verified AFK exact-end and repeated headers with 64 and 128 byte blocks")
}
