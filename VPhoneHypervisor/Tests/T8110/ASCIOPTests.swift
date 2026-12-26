func testASCIOP(_ board: VPhoneD16Board) throws {
    try rejects { _ = try VPhoneASCIOP(board.devices["disp0"]) }
    var io = try VPhoneASCIOP(board.devices["dcp"])
    let base = io.window.base
    try check(base == 0x231c00000)
    for offset: UInt64 in [0x40, 0x400, 0x80C] {
        try check(io.access(ipa: base + offset, write: nil) == 0)
        try check(io.access(ipa: base + offset, write: .max) == nil)
    }
    try check(io.access(ipa: base + 0x40, write: 0x10401) == 0x10401)
    try check(io.access(ipa: base + 0x400, write: 0x400) == 0x400)
    try check(io.access(ipa: base + 0x80C, write: 0x60000001) == 0x60000001)
    try check(io.access(ipa: base + 0x40, write: 2) == nil)
    try check(io.access(ipa: base + 0x40, write: nil) == 0x10401)
    for address in [0, base - 1, base + 0x41, base + 0x48, base + io.window.size, UInt64.max] {
        try check(io.access(ipa: address, write: nil) == nil)
    }
    try check(io.log.count == 7)
    for i in 0 ..< 6 {
        let bit: UInt32 = 1 << i
        let addr = base + 0xA00 + UInt64(4 * i)
        try check(io.access(ipa: addr, write: .max) != nil)
        try check(io.access(ipa: addr + 0x80, write: ~bit) != nil)
        try check(io.masks[i] == bit)
    }
    try check(io.access(ipa: base + 0xA00, write: nil) == nil)
    try check(io.access(ipa: base + 0xA02, write: 1) == nil)
    try check(io.access(ipa: base + 0xA18, write: 1) == nil)
    try check(io.access(ipa: base + 0x1010, write: 3) == 3 && io.ipi == 3)
    try check(io.access(ipa: base + 0x1018, write: 2) == 2 && io.ipi == 1)
    try check(io.access(ipa: base + 0x1010, write: 4) == nil && io.ipi == 1)
    try check(io.access(ipa: base + 0x1018, write: nil) == nil)
    var readable = try VPhoneASCIOP(board.devices["dcp"], readIPI: true)
    try check(readable.access(ipa: base + 0x1018, write: nil) == 0)
    try check(readable.access(ipa: base + 0x1010, write: 3) == 3)
    for _ in 0 ..< 2 { try check(readable.access(ipa: base + 0x1018, write: nil) == 3) }
    try check(readable.access(ipa: base + 0x1018, write: 2) == 2)
    try check(readable.access(ipa: base + 0x1018, write: nil) == 1)
    try check(readable.access(ipa: base + 0x1018, write: 4) == nil)
    try check(readable.access(ipa: base + 0x1010, write: nil) == nil)
    try check(readable.access(ipa: base + 0x101C, write: nil) == nil)
    try check(readable.ipi == 1 && readable.log.count == 6)
    try check(readable.log.last?.write == false && readable.log.last?.value == 1)
    print("Verified DCP ASC register widths, fields and address range")
}
