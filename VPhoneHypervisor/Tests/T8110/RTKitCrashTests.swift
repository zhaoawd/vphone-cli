import Foundation

func testRTKitCrash() throws {
    let text = 0x1000
    let start = text + 32
    let size = 160
    var memory = Data(count: start + size)
    var original = memory
    for offset in [start, start + size - 32] {
        memory.putLE(UInt32(0x434C_4845), at: offset)
        memory.putLE(UInt32(0x303), at: offset + 4)
        memory.putLE(UInt32(size), at: offset + 8)
        memory.putLE(UInt32(0x820), at: offset + 12)
    }
    memory.putLE(UInt32(0x4373_7472), at: start + 32)
    memory.putLE(UInt32(32), at: start + 44)
    memory.putLE(UInt32(1), at: start + 48)
    memory.replaceSubrange(start + 52 ..< start + 55, with: "abc".utf8)
    memory.putLE(UInt32(0x4363_7374), at: start + 64)
    memory.putLE(UInt32(64), at: start + 76)
    memory.putLE(UInt32(6), at: start + 80)
    for (i, pc) in [UInt64(0x40), 0, 0x45, UInt64(text), 0xFF8].enumerated() {
        memory.putLE(pc, at: start + 88 + 8 * i)
    }
    func report(_ data: Data) -> VPhoneRTKitCrash? {
        VPhoneRTKitCrash.find(in: data, original: original, text: text)
    }
    let record = report(memory)
    try check(record?.offset == start && record?.size == size && record?.version == 0x303)
    try check(record?.message == "abc" && record?.messageID == 1)
    try check(record?.stacks.first?.task == 6 && record?.stacks.first?.calls == [0x40, 0xFF8])
    var prefixed = Data(repeating: 10, count: 11)
    prefixed.append(memory)
    try check(report(prefixed.dropFirst(11))?.message == "abc")
    for (offset, field): (Int, UInt32) in [(4, 1), (8, 32), (8, .max), (44, 0), (44, 20),
                                            (76, 16), (76, 63), (76, .max), (128, 0), (136, 32)] {
        var invalid = memory
        invalid.putLE(field, at: start + offset)
        try check(report(invalid) == nil)
    }
    var partial = memory
    partial.replaceSubrange(start + 52 ..< start + 64, with: Data(repeating: 0x41, count: 12))
    try check(report(partial) == nil)
    try check(report(memory.dropLast()) == nil)
    original = memory
    try check(report(memory) == nil)
    print("Verified bounded RTKit crash records, lengths and in-image stack filtering")
}
