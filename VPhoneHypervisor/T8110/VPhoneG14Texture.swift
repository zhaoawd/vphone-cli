import Foundation

/// Mesa's uncompressed, single-level 2D descriptor. Words 4 and 5
/// are absent without the extended bit. Linear pitch has a 16-byte bias.
struct VPhoneG14Texture {
    enum Layout: UInt64 { case linear, twiddled, gpu }
    let surface: VPhoneFrameSurface
    let tile: VPhoneAGXTile?
    let storageBytes: Int
    let swizzle: VPhoneAGXTexture.Swizzle

    init(_ data: Data) throws {
        guard data.count == 16 else { throw VPhoneT8110Error("Expected a short G14 texture descriptor") }
        let shape = data.u64(0), storage = data.u64(8)
        // 2D R8G8B8A8 UNORM. Four three-bit channel selectors start
        // at bit 16. The fourth selector is A (3) or constant one (4).
        let format: UInt64 = 2 | (0x28 << 6)
        switch (shape >> 16) & 0xFFF {
        case 0x60A: swizzle = .bgra
        case 0x688: swizzle = .rgba
        case 0x80A: swizzle = .bgr1
        case 0x888: swizzle = .rgb1
        default: throw VPhoneT8110Error("Unsupported G14 channel selection")
        }
        let addressBits: UInt64 = ((1 << 36) - 1) << 2
        guard let layout = Layout(rawValue: (shape >> 4) & 3), shape & 0xFFCF == format,
              shape >> 56 == 0, storage >> 63 == 0,
              storage & ((1 << 46) - 1) & ~addressBits == 0 else {
            throw VPhoneT8110Error("Unsupported G14 texture format, layout or mip level")
        }
        let width = Int((shape >> 28) & 0x3fff) + 1
        let height = Int((shape >> 42) & 0x3fff) + 1
        let stride: Int
        if layout == .linear {
            stride = (Int(storage >> 46) + 1) * 16
            tile = nil
        } else {
            guard storage >> 46 == 0 else { throw VPhoneT8110Error("Unexpected tiled depth or array fields") }
            tile = try VPhoneAGXTile(width: width, height: height, fullyTwiddled: layout == .twiddled)
            stride = width * 4
        }
        let address = (storage & addressBits) << 2
        surface = VPhoneFrameSurface(address: address, width: width, height: height, stride: stride)
        let linearBytes = try surface.byteCount()
        storageBytes = tile?.storageBytes ?? linearBytes
        guard storageBytes <= (1 << 40) - address else {
            throw VPhoneT8110Error("Texture crosses the UAT address limit")
        }
    }

    func bind(_ data: Data) throws -> VPhoneAGXTexture {
        try VPhoneAGXTexture(surface, data, tile: tile, swizzle: swizzle)
    }

    /// One compact t0 or s0 descriptor. Count one, no auxiliary bits.
    static func reference(_ record: UInt64, sampler: Bool) throws -> UInt64 {
        let expected: UInt64 = (sampler ? 0x9D : 0xDD) | (1 << 20)
        guard record >> 63 == 0, record & ((1 << 27) - 1) == expected else {
            throw VPhoneT8110Error("Invalid USC texture or sampler record")
        }
        return (record >> 27) << 3
    }

    static func sampler(_ word: UInt64) throws -> VPhoneAGXTexture.Sampler {
        guard let s = VPhoneAGXTexture.AddressMode(rawValue: (word >> 29) & 7),
              let t = VPhoneAGXTexture.AddressMode(rawValue: (word >> 32) & 7) else {
            throw VPhoneT8110Error("Unsupported G14 sampler address mode")
        }
        return try .init(filter: filter(word & ~(0x3F << 29)), s: s, t: t)
    }

    static func filter(_ sampler: UInt64) throws -> VPhoneAGXTexture.Filter {
        // After extracting S and T, require normalized coordinates,
        // identical min/mag filters, no mipmaps and no comparison.
        switch sampler {
        case 0: return .nearest
        case (1 << 23) | (1 << 25): return .linear
        default: throw VPhoneT8110Error("Unsupported G14 sampler state")
        }
    }
}
