import Foundation

/// A completed RTKit v0x303 crash record in an isolated IOP preload.
/// Report short messages and in-image PCs only. No guest data is used
/// as a host pointer. Layout references are in Research/Host/t8110.md.
struct VPhoneRTKitCrash: Encodable {
    struct Stack: Encodable {
        let task: UInt32
        let calls: [UInt64]
    }

    let offset, size: Int
    let version, flags: UInt32
    private(set) var messageID: UInt32?
    private(set) var message: String?
    private(set) var stacks = [Stack]()

    static func find(in bytes: Data, original: Data, text: Int) -> Self? {
        guard text > 0, text < bytes.count, original.count == bytes.count else { return nil }
        var cursor = bytes.startIndex + text
        let marker = Data("EHLC".utf8) // little-endian CLHE
        for _ in 0 ..< 64 {
            guard let range = bytes.range(of: marker, in: cursor ..< bytes.endIndex) else { break }
            cursor = range.upperBound
            let offset = range.lowerBound - bytes.startIndex
            guard offset.isMultiple(of: 4), bytes.count - offset >= 64,
                  bytes.u32(offset + 4) == 0x303 else { continue }
            let size = Int(bytes.u32(offset + 8))
            guard (64 ... 65536).contains(size), size <= bytes.count - offset else { continue }
            let record = bytes[range.lowerBound ..< range.lowerBound + size]
            guard record.prefix(16) == record.suffix(32).prefix(16),
                  !record.elementsEqual(original.dropFirst(offset).prefix(size)),
                  let result = Self(record: record, offset: offset, text: text) else { continue }
            return result
        }
        return nil
    }

    private init?(record: Data, offset: Int, text: Int) {
        self.offset = offset
        size = record.count
        version = record.u32(4)
        flags = record.u32(12)
        let end = size - 32
        var cursor = 32
        var entries = 0
        while cursor < end {
            guard end - cursor >= 16, entries < 128 else { return nil }
            let length = Int(record.u32(cursor + 12))
            guard length >= 16, length.isMultiple(of: 4), length <= end - cursor else { return nil }
            switch record.u32(cursor) {
            case 0x4373_7472: // Cstr
                guard length >= 24 else { return nil }
                let payload = record.dropFirst(cursor + 20).prefix(min(length - 20, 193))
                guard let nul = payload.firstIndex(of: 0), nul > payload.startIndex,
                      payload[..<nul].allSatisfy({ (32 ... 126).contains($0) }) else { return nil }
                if message == nil {
                    messageID = record.u32(cursor + 16)
                    message = String(decoding: payload[..<nul], as: UTF8.self)
                }
            case 0x4363_7374: // Ccst
                guard (32 ... 1048).contains(length), length.isMultiple(of: 8), stacks.count < 16 else { return nil }
                var calls = [UInt64]()
                for pos in stride(from: cursor + 24, to: cursor + length, by: 8) {
                    let pc = record.u64(pos)
                    if pc > 0, pc < text, pc.isMultiple(of: 4) { calls.append(pc) }
                }
                stacks.append(Stack(task: record.u32(cursor + 16), calls: calls))
            case 0x434C_4845: return nil
            default: break
            }
            cursor += length
            entries += 1
        }
        guard message != nil || !stacks.isEmpty else { return nil }
    }
}
