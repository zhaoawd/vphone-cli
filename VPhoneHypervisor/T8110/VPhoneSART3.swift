/// A SART entry grants physical access, without translating the address.
/// Page numbers use 4 KiB units even when the host backs RAM at 16 KiB.
/// Only the public 0xff allow setting is modeled. Start with no grants.
final class VPhoneSART3 {
    private struct Entry {
        var enabled = false
        var start: UInt32 = 0
        var count: UInt32 = 0
        var lower: UInt64 { UInt64(start) << 12 }
        var upper: UInt64 { lower + (UInt64(count) << 12) }
    }

    private var entries = Array(repeating: Entry(), count: 16)
    private var active = false
    private(set) var generation: UInt64 = 0

    func power(active: Bool, reset: Bool = false) {
        if reset { entries = Array(repeating: Entry(), count: 16) }
        if reset || self.active != active { generation &+= 1 }
        self.active = active
    }

    private func index(_ offset: UInt64) throws -> Int {
        guard active, offset < 0xC0, offset.isMultiple(of: 4) else {
            throw VPhoneT8110Error("SART v3 bank unavailable or invalid register")
        }
        return Int(offset % 64) / 4
    }

    func read(_ offset: UInt64) throws -> UInt32 {
        let entry = entries[try index(offset)]
        switch offset {
        case 0 ..< 0x40: return entry.enabled ? 255 : 0
        case 0x40 ..< 0x80: return entry.start
        default: return entry.count
        }
    }

    func write(_ offset: UInt64, _ value: UInt32) throws {
        let slot = try index(offset)
        var entry = entries[slot]
        switch offset {
        case 0 ..< 0x40:
            guard value == 0 || (value == 255 && entry.count > 0 && entry.upper <= 1 << 44) else {
                throw VPhoneT8110Error("Unsupported SART flags or empty range")
            }
            entry.enabled = value == 255
        case 0x40 ..< 0x80:
            guard !entry.enabled else { throw VPhoneT8110Error("Active SART entry") }
            entry.start = value
        default:
            guard !entry.enabled, value < 1 << 30 else { throw VPhoneT8110Error("Invalid SART size update") }
            entry.count = value
        }
        entries[slot] = entry
        generation &+= 1
    }

    func check(_ address: UInt64, length: UInt64) throws {
        guard active, length > 0, length <= UInt64.max - address else {
            throw VPhoneT8110Error("SART unavailable or invalid transfer")
        }
        let end = address + length
        var cursor = address
        while cursor < end {
            var limit = cursor
            for entry in entries where entry.enabled && entry.lower <= cursor {
                limit = max(limit, entry.upper)
            }
            guard limit > cursor else { throw VPhoneT8110Error("SART denied DMA at 0x\(String(cursor, radix: 16))") }
            cursor = limit
        }
    }
}
