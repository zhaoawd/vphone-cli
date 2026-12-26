/// Per-instance T8110 DART registers. Only explicitly declared clients
/// with translated 36-bit IOVAs are supported by the bring-up model.
final class VPhoneDART {
    final class Stream {
        let mapper: VPhoneDARTMapper
        fileprivate var control: UInt32 = 0
        fileprivate var enabled = false
        fileprivate var ttbr: UInt32 = 0
        fileprivate(set) var generation: UInt64 = 0

        fileprivate init(_ mapper: VPhoneDARTMapper) { self.mapper = mapper }

        func root(for address: UInt64, length: UInt64) throws -> UInt64 {
            guard enabled, control == 1, ttbr & 3 == 1 else {
                throw VPhoneT8110Error("Inactive DART stream \(mapper.controller)/\(mapper.stream)")
            }
            guard address >= mapper.base, length <= mapper.size,
                  address - mapper.base <= mapper.size - length else {
                throw VPhoneT8110Error("IOVA outside \(mapper.controller)/\(mapper.stream)")
            }
            return UInt64(ttbr >> 2) << 14
        }
    }

    private let count: UInt32
    private var streams: [UInt32: Stream] = [:]

    init(controller: String, mappers: [VPhoneDARTMapper]) throws {
        guard let first = mappers.first, (1 ... 32).contains(first.streamCount) else {
            throw VPhoneT8110Error("Invalid DART stream count")
        }
        count = first.streamCount
        for mapper in mappers {
            guard mapper.controller == controller, mapper.streamCount == count, mapper.stream < count,
                  mapper.base < 1 << 36, mapper.size > 0, mapper.size <= (1 << 36) - mapper.base,
                  streams[mapper.stream] == nil else { throw VPhoneT8110Error("Invalid \(controller) stream") }
            streams[mapper.stream] = Stream(mapper)
        }
    }

    private func stream(_ id: UInt32) throws -> Stream {
        guard let stream = streams[id] else { throw VPhoneT8110Error("Unsupported DART stream \(id)") }
        return stream
    }

    func client(stream id: UInt32, ram: VPhoneDeviceRAM) throws -> VPhoneDMA {
        try VPhoneDMA(ram, .dart(stream(id)))
    }

    func read(_ offset: UInt64) throws -> UInt32 {
        guard offset % 4 == 0 else { throw VPhoneT8110Error("Unaligned DART read") }
        switch offset {
        case 8: return (42 << 24) | (36 << 16) | (1 << 8)
        case 12: return count | (count << 16)
        case 0x80: return 0 // Each invalidation completes synchronously.
        case 0xC00, 0xC20:
            return streams.values.reduce(0) { $1.enabled ? $0 | (1 << $1.mapper.stream) : $0 }
        case 0x1000 ..< 0x1400: return try stream(UInt32((offset - 0x1000) / 4)).control
        case 0x1400 ..< 0x1800: return try stream(UInt32((offset - 0x1400) / 4)).ttbr
        default: throw VPhoneT8110Error("Unsupported DART read at 0x\(String(offset, radix: 16))")
        }
    }

    func write(_ offset: UInt64, _ value: UInt32) throws {
        guard offset % 4 == 0 else { throw VPhoneT8110Error("Unaligned DART write") }
        switch offset {
        case 0x80:
            switch value >> 8 {
            case 0: for item in streams.values { item.generation &+= 1 }
            case 1: try stream(value & 255).generation &+= 1
            default: throw VPhoneT8110Error("Unsupported DART flush")
            }
        case 0xC00, 0xC20:
            let known = streams.keys.reduce(UInt32(0)) { $0 | (1 << $1) }
            guard offset == 0xC20 || value & ~known == 0 else { throw VPhoneT8110Error("Unknown DART client") }
            for (id, item) in streams where value & (1 << id) != 0 {
                item.enabled = offset == 0xC00
                item.generation &+= 1
            }
        case 0x1000 ..< 0x1400:
            let item = try stream(UInt32((offset - 0x1000) / 4))
            guard value <= 1 else { throw VPhoneT8110Error("Unsupported DART translation mode") }
            item.control = value
            item.generation &+= 1
        case 0x1400 ..< 0x1800:
            let item = try stream(UInt32((offset - 0x1400) / 4))
            guard value & 0xC000_0002 == 0 else { throw VPhoneT8110Error("Invalid DART TTBR") }
            item.ttbr = value
            item.generation &+= 1
        default: throw VPhoneT8110Error("Unsupported DART write at 0x\(String(offset, radix: 16))")
        }
    }
}
