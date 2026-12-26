func testDCPWalk() throws {
    let root: UInt64 = 0x8_0000_1F80, table: UInt64 = 0x8_0000_4000
    let frame: UInt64 = 0x8_0000_8000, va: UInt64 = (15 << 21) + (511 << 12) + 0xFF8
    let tcr: UInt64 = 0x1_8120_0127
    func walk(_ parent: UInt64 = 3, _ leaf: UInt64 = 0x407,
              offset: UInt64 = 0, control: UInt64 = 0x1_8120_0127, mair: UInt64 = 0xFF00,
              address: UInt64? = nil) throws -> VPhoneDCPWalk {
        try VPhoneDCPWalk(address: address ?? va, control: control, root: root + offset, mair: mair) { address in
            switch address {
            case root + 120: return table | parent
            case table + 4088: return frame | leaf
            default: throw TestFailure("Unexpected DCP table access")
            }
        }
    }
    let ok = try walk()
    try check(ok.ipa == frame + 0xFF8 && ok.attribute == 0xFF && ok.normalWritable)
    for bit in [0, 7, 14, 15, 32] { try rejects { _ = try walk(control: tcr ^ (1 << bit)) } }
    try rejects { _ = try walk(offset: 8) }
    try rejects { _ = try walk(address: 1 << 25) }
    try rejects { _ = try walk(1) }
    try rejects { _ = try walk(3, 1) }
    try rejects { _ = try walk(3 | (1 << 36)) }
    try rejects { _ = try walk(3, 0x407 | (1 << 36)) }
    for denied in try [walk(mair: 0), walk(3, 0x487), walk(3, 7), walk(3 | (1 << 62))] {
        try check(!denied.normalWritable)
    }
}
