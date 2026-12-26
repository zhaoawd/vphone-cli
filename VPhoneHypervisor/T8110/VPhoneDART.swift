/// Per-instance T8110 DART registers. Only explicitly declared clients
/// with translated 36-bit IOVAs are supported by the bring-up model.
final class VPhoneDART {
    enum Fault: UInt32 {
        case missingRoot = 1, missingDirectory = 4, missingPage = 8, writeDenied = 16, readDenied = 32
    }

    // A bank latches the first error. Later faults set the secondary
    // stream bitmap until the guest acknowledges the status registers.
    fileprivate final class Faults {
        var status: UInt32 = 0
        var disabled: UInt32 = 0
        var secondary: UInt32 = 0
        var address: UInt64 = 0
    }

    final class Stream {
        let mapper: VPhoneDARTMapper
        private let faults: Faults
        fileprivate var control: UInt32 = 0
        fileprivate var enabled = false
        fileprivate var ttbr: UInt32 = 0
        fileprivate(set) var generation: UInt64 = 0

        fileprivate init(_ mapper: VPhoneDARTMapper, faults: Faults) {
            self.mapper = mapper
            self.faults = faults
        }

        func fault(_ cause: Fault, at address: UInt64, write: Bool) -> VPhoneT8110Error {
            if faults.status == 0 {
                let flags: UInt32 = write ? 0x9000_0000 : 0x8000_0000
                faults.status = flags | (mapper.stream << 20) | cause.rawValue
                faults.address = address
            } else {
                faults.secondary |= 1 << mapper.stream
            }
            return VPhoneT8110Error("\(mapper.controller)/\(mapper.stream) \(cause) at 0x\(String(address, radix: 16))")
        }

        func root(for address: UInt64, length: UInt64, write: Bool) throws -> UInt64 {
            guard enabled, control == 1 else {
                throw VPhoneT8110Error("Inactive DART stream \(mapper.controller)/\(mapper.stream)")
            }
            guard address >= mapper.base, length <= mapper.size,
                  address - mapper.base <= mapper.size - length else {
                throw VPhoneT8110Error("IOVA outside \(mapper.controller)/\(mapper.stream)")
            }
            guard ttbr & 3 == 1 else { throw fault(.missingRoot, at: address, write: write) }
            return UInt64(ttbr >> 2) << 14
        }
    }

    private let count: UInt32
    private let faults = Faults()
    var pending: Bool { faults.status & 0x7FFF & ~faults.disabled != 0 }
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
            streams[mapper.stream] = Stream(mapper, faults: faults)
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
        case 0x100: return faults.status
        case 0x104: return faults.disabled
        case 0x170: return UInt32(truncatingIfNeeded: faults.address)
        case 0x174: return UInt32(faults.address >> 32)
        case 0x1C0: return faults.secondary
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
        case 0x100:
            if value & 0x8000_0000 != 0 { faults.status = 0 }
        case 0x104: faults.disabled = value & 0x7FFF
        case 0x1C0: faults.secondary &= ~value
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
