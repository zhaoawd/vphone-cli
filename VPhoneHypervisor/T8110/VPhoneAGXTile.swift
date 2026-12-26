/// Addressing for one uncompressed, single-sample BGRA8 level.
/// Large GPU tiles are 16 KiB. A narrow or fully twiddled image takes
/// power-of-two dimensions and a tile spanning its padded minor axis.
struct VPhoneAGXTile: Equatable {
    let width, height, side, columns, storageBytes: Int

    init(width: Int, height: Int, fullyTwiddled: Bool) throws {
        guard (1 ... 4096).contains(width), (1 ... 4096).contains(height) else {
            throw VPhoneT8110Error("Invalid tiled texture dimensions")
        }
        func power(_ n: Int) -> Int { 1 << (Int.bitWidth - (n - 1).leadingZeroBitCount) }
        self.width = width
        self.height = height
        let w, h: Int
        if fullyTwiddled || min(width, height) < 64 {
            w = power(width)
            h = power(height)
            side = min(w, h)
        } else {
            w = (width + 63) & ~63
            h = (height + 63) & ~63
            side = 64
        }
        columns = w / side
        storageBytes = w * h * 4
    }

    private static let even: [Int] = (0 ..< 4096).map { coordinate in
        var result = 0
        for bit in 0 ..< 12 { result |= (coordinate & (1 << bit)) << bit }
        return result
    }

    /// Coordinates have already been bounded by the image or the sampler.
    func offset(_ x: Int, _ y: Int) -> Int {
        let index = y / side * columns + x / side
        let inner = Self.even[x % side] | (Self.even[y % side] << 1)
        return (index * side * side + inner) * 4
    }
}
