import Foundation

func testG14TextureDescriptor() throws {
    var bytes = Data(count: 16)
    // A 375x812 linear BGRA8 view at 0x4000, 1536-byte row stride.
    let extent = UInt64(374) << 28 | UInt64(811) << 42
    bytes.putLE(extent | UInt64(0x060A_0A02), at: 0)
    bytes.putLE(UInt64(0x1000) | UInt64(95) << 46, at: 8)
    let descriptor = try VPhoneG14Texture(bytes)
    let expected = VPhoneFrameSurface(address: 0x4000, width: 375, height: 812, stride: 1536)
    try check(descriptor.surface == expected)
    try rejects { _ = try VPhoneG14Texture(bytes.dropLast()) }
    for bit in [0, 4, 5, 6, 13, 16, 25, 56, 60, 64, 65, 102, 103, 104, 106, 108, 109, 127] {
        var bad = bytes
        bad[bit / 8] ^= 1 << (bit & 7)
        try rejects("texture descriptor bit \(bit)") { _ = try VPhoneG14Texture(bad) }
    }
    var short = bytes
    short.putLE(UInt64(0x1000) | UInt64(92) << 46, at: 8)
    try rejects { _ = try VPhoneG14Texture(short) }
    var overflow = bytes
    overflow.putLE(UInt64(0x3f_ffff_fffc) | UInt64(95) << 46, at: 8)
    try rejects { _ = try VPhoneG14Texture(overflow) }
    try check(try VPhoneG14Texture.filter(0) == .nearest)
    try check(try VPhoneG14Texture.filter(0x2800000) == .linear)
    for bit in [0, 20, 23, 25, 27, 29, 32, 38, 42, 63] {
        try rejects { _ = try VPhoneG14Texture.filter(1 << bit) }
    }
    try check(try VPhoneG14Texture.reference(0x0000_0010_0010_00DD, sampler: false) == 0x1000)
    try check(try VPhoneG14Texture.reference(0x0000_0010_0010_009D, sampler: true) == 0x1000)
    try rejects { _ = try VPhoneG14Texture.reference(0x0000_0010_0010_009D, sampler: false) }
    try rejects { _ = try VPhoneG14Texture.reference(0x8000_0010_0010_00DD, sampler: false) }
    try rejects { _ = try VPhoneG14Texture.reference(0x0000_0010_0030_00DD, sampler: false) }
}
