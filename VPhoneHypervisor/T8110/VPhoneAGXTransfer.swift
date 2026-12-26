/// Narrow device_load / device_store form shared by the vertex and
/// compute decoders. Register indices below count 32-bit registers.
struct VPhoneAGXTransfer {
    let register, index, base, lanes: Int
    let store: Bool

    init?(_ word: UInt64) {
        func bits(_ offset: Int, _ width: Int) -> Int {
            Int((word >> offset) & ((1 << width) - 1))
        }
        let target = bits(10, 6) | (bits(40, 2) << 6)
        let offset = bits(20, 4) | (bits(32, 4) << 4)
        let mask = bits(52, 4)
        guard bits(0, 6) == 5, bits(7, 3) == 2, bits(24, 8) == 14, bits(44, 4) == 12,
              bits(48, 4) == 2, bits(56, 8) == 0, target % 2 == 0, offset % 2 == 0,
              (mask == 1 && bits(42, 2) == 0) || (mask == 3 && bits(42, 2) == 1) ||
              (mask == 15 && bits(42, 2) == 2) else { return nil }
        lanes = mask.nonzeroBitCount
        index = offset / 2
        register = target / 2
        guard register + lanes <= 128 else { return nil }
        store = bits(6, 1) != 0
        base = bits(16, 4) | (bits(36, 4) << 4)
    }
}
