import zlib

/// The two uploads to this range use identical offsets. Keep them
/// separate from the initial tunables and from swap-table programming.
struct VPhoneDCPPowerTable: Encodable {
    enum Input: String, CaseIterable, Encodable { case first, last, zero }
    static let base: UInt64 = 0x111000
    static let end: UInt64 = 0x114608
    static let count = Int((end - base) / 4) + 1

    private enum CodingKeys: CodingKey { case input, uploads, differences, reads, firstValue, lastValue, crc32, tailReads }
    struct Upload: Encodable {
        let first, last, crc32: UInt32
    }
    let input: Input
    private var words = [UInt32]()
    private(set) var uploads = [Upload]()
    private(set) var differences = 0
    private(set) var reads = 0
    private(set) var firstValue, lastValue, crc32: UInt32?

    // No preceding window 1 store was recorded for this second range.
    // Its zero inputs never contribute to the upload readback checksum.
    private(set) var tailReads: Int?
    var tailComplete: Bool { tailReads == 228 }
    var accessCount: Int { reads + (tailReads ?? 0) }

    init(_ input: Input, tailZero: Bool = false) {
        self.input = input
        if tailZero { tailReads = 0 }
    }

    func matchesReadback(at index: Int, first: UInt32, last: UInt32) -> Bool {
        guard input == .last, reads == Self.count, tailComplete, uploads.count == 2,
              differences > 0, (0 ..< Self.count).contains(index) else { return false }
        return words[index] == first && words[Self.count + index] == last
    }

    // Called only for aligned window 1 programming stores in this range.
    func expects(_ offset: UInt64) -> Bool {
        words.count < 2 * Self.count && offset == Self.base + UInt64(words.count % Self.count) * 4
    }

    mutating func store(_ offset: UInt64, _ value: UInt32) -> Bool {
        guard expects(offset) else { return false }
        if words.count >= Self.count, words[words.count - Self.count] != value { differences += 1 }
        words.append(value)
        if words.count.isMultiple(of: Self.count) {
            let group = words.suffix(Self.count)
            uploads.append(.init(first: group[group.startIndex], last: value, crc32: Self.checksum(group)))
        }
        return true
    }

    mutating func read(_ offset: UInt64) -> UInt32? {
        if reads == Self.count, let next = tailReads, !tailComplete {
            guard offset == 0x115E6C + UInt64(next * 4) else { return nil }
            tailReads = next + 1
            return 0
        }
        guard uploads.count == 2, reads < Self.count, offset == Self.base + UInt64(reads * 4) else { return nil }
        let value: UInt32 = switch input {
        case .first: words[reads]
        case .last: words[Self.count + reads]
        case .zero: 0
        }
        if reads == 0 { firstValue = value }
        lastValue = value
        reads += 1
        var little = value.littleEndian
        crc32 = withUnsafeBytes(of: &little) { bytes in
            UInt32(zlib.crc32(UInt(crc32 ?? 0), bytes.bindMemory(to: UInt8.self).baseAddress, 4))
        }
        return value
    }

    private static func checksum(_ words: ArraySlice<UInt32>) -> UInt32 {
        words.withUnsafeBytes { raw in
            UInt32(zlib.crc32(0, raw.bindMemory(to: UInt8.self).baseAddress, UInt32(raw.count)))
        }
    }
}
