import Foundation

func testNVMMU() throws {
    let ram = try VPhoneDeviceRAM(base: 0x8_0000_0000, size: 0x20000)
    let list = ram.base, first = ram.base + 0x2F00
    let reserved = [ram.base + 0x1000 ..< ram.base + 0x2000]
    var entry = Data(count: 64), tcb = Data(count: 128)
    entry[0] = 2
    entry[2] = 37
    entry[4] = 1
    entry.putLE(first, at: 24)
    entry.putLE(list, at: 32)
    entry.putLE(UInt16(2), at: 48)
    tcb[1] = 1
    tcb[2] = 37
    tcb.putLE(first, at: 24)
    tcb.putLE(list, at: 32)
    tcb.putLE(UInt16(2), at: 4)
    try ram.storeWord(ram.base + 0xF000, at: list)
    try ram.storeWord(ram.base + 0x7000, at: list + 8)
    try ram.storeWord(ram.base + 0x3000, at: list + 16)
    let request = try VPhoneNVMMU(command: entry, control: tcb, tag: 37)
    let data = Data((0 ..< 12288).map { UInt8(truncatingIfNeeded: $0 / 254) })
    let parts = try request.transfers(data, ram: ram, excluding: reserved)
    try check(parts.map(\.address) == [first, ram.base + 0xF000, ram.base + 0x7000, ram.base + 0x3000])
    try check(parts.map(\.data.count) == [256, 4096, 4096, 3840])
    try check(parts.reduce(Data()) { $0 + $1.data } == data)
    for offset in [0, 1, 2, 3, 4, 7, 24, 32, 56, 127] {
        var changed = tcb
        changed[offset] ^= 1
        try rejects { _ = try VPhoneNVMMU(command: entry, control: changed, tag: 37) }
    }
    try rejects { _ = try VPhoneNVMMU(command: entry, control: tcb, tag: 9) }
    try rejects { _ = try VPhoneNVMMU(command: entry.dropLast(), control: tcb, tag: 37) }
    try rejects { _ = try VPhoneNVMMU(command: entry, control: tcb.dropLast(), tag: 37) }
    for invalid in [ram.base, ram.base + 0x1000, ram.base + 0xF000, ram.base + 1, ram.base + 0x20000, 0, .max] {
        try ram.storeWord(invalid, at: list + 16)
        try rejects { _ = try request.transfers(data, ram: ram, excluding: reserved) }
    }
    try rejects { _ = try request.transfers(Data(count: 1 << 18), ram: ram, excluding: []) }
    entry.putLE(UInt64.max, at: 24)
    tcb.putLE(UInt64.max, at: 24)
    try rejects {
        let bad = try VPhoneNVMMU(command: entry, control: tcb, tag: 37)
        _ = try bad.transfers(data, ram: ram, excluding: [])
    }
    try check(try ram.copy(at: first, count: 256) == Data(count: 256))
}
