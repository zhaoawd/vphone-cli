/// Identity addresses in the isolated DCP VM. Each AP allocation gets
/// separate pages. RTKit owns the crash buffer in its built-in heap.
struct VPhoneDCPServiceMemory: Encodable {
    enum Layout { case report, syslog, iomfb, smc, afk }
    private let builtInHeap: Range<UInt64>
    let reportBase: UInt64
    let reportSize = VPhoneDeviceRAM.pageSize
    let syslogBase: UInt64?
    let iomfbBase: UInt64?
    let smcBase: UInt64?
    let afkBase: UInt64?
    let mappedSize: Int

    init(image: VPhoneASCPreload, heap: VPhoneDCPHeap?, mapper: VPhoneDARTMapper?, layout: Layout = .report) throws {
        let pages = try VPhoneASCPreload.Mapping(text: image.codeBytes, count: image.memory.count, alignData: true)
        let base = VPhoneASCPreload.isolatedBase
        guard image.tag == "dcp", let heap, heap.base == base + UInt64(pages.mappedBytes),
              let section = image.sections["_rtk_heap"], section.offset >= image.codeBytes,
              section.size > 0, section.offset <= image.memory.count - section.size,
              let mapper, mapper.controller == "dart-dcp", mapper.base <= base,
              mapper.size <= UInt64.max - mapper.base else {
            throw VPhoneT8110Error("No isolated DCP service window")
        }
        let start = base + UInt64(pages.prefix + section.offset)
        builtInHeap = start ..< start + UInt64(section.size)
        reportBase = heap.base + UInt64(heap.size)
        let systemBytes = reportSize + (layout == .report ? 0 : VPhoneDeviceRAM.pageSize)
        let extra = switch layout {
        case .iomfb: VPhoneDCPIOMFB.sharedSize
        case .smc: VPhoneDeviceRAM.pageSize
        case .afk: VPhoneDeviceRAM.pageSize + VPhoneDCPAFK.bufferSize
        case .report, .syslog: 0
        }
        mappedSize = systemBytes + extra
        guard reportBase.isMultiple(of: UInt64(reportSize)), reportBase <= (1 << 44) - UInt64(mappedSize),
              mapper.size >= UInt64(mappedSize), reportBase - mapper.base <= mapper.size - UInt64(mappedSize) else {
            throw VPhoneT8110Error("Service pages outside DCP mapper")
        }
        syslogBase = layout == .report ? nil : reportBase + UInt64(reportSize)
        iomfbBase = layout == .iomfb ? reportBase + UInt64(systemBytes) : nil
        smcBase = layout == .smc || layout == .afk ? reportBase + UInt64(systemBytes) : nil
        afkBase = layout == .afk ? reportBase + UInt64(systemBytes + VPhoneDeviceRAM.pageSize) : nil
    }

    enum Action { case mapped, reply(UInt64) }

    func action(_ message: VPhoneASCMailbox.Message) -> Action? {
        let data = message.data
        guard data >> 52 == 1 else { return nil }
        let bytes = (data >> 44 & 0xFF) << 12
        let address = data & ((1 << 44) - 1)
        switch message.endpoint {
        case 1 where bytes == 64 << 10 && address.isMultiple(of: 4096) &&
            builtInHeap.contains(address) && bytes <= builtInHeap.upperBound - address:
            return .mapped
        case 4 where bytes == reportSize && address == 0:
            return .reply(data | reportBase)
        default: return nil
        }
    }
}

struct VPhoneDCPSyslog: Encodable {
    struct Record: Encodable {
        let index: Int
        let context, message: String
    }

    static let byteCount = 3 * 4096
    let entryCount, messageSize: Int
    var stride: Int { 32 + messageSize }
    private(set) var records: [Record] = []

    init?(setup: UInt64) {
        let fields: UInt64 = 0xFF00_00FF
        guard setup & ~fields == 8 << 52 else { return nil }
        entryCount = Int(setup & 0xFF)
        messageSize = Int(setup >> 24 & 0xFF)
        guard entryCount > 0, messageSize > 0, entryCount * stride <= Self.byteCount else { return nil }
    }

    // Copy fields at notification time, before the ACK releases this
    // slot to the firmware. Do not retain the guest buffer.
    mutating func capture(_ word: UInt64, from bytes: UnsafeRawBufferPointer) -> Bool {
        let index = Int(word & 0xFF)
        let start = index * stride
        guard word >> 8 == 5 << 44, index < entryCount, start + stride <= bytes.count else { return false }
        func field(_ range: Range<Int>) -> String {
            var data = bytes[range].prefix(while: { $0 != 0 })
            while data.last == 10 || data.last == 13 { data = data.dropLast() }
            return String(decoding: data, as: UTF8.self)
        }
        records.append(.init(index: index, context: field(start + 8 ..< start + 32),
                             message: field(start + 32 ..< start + stride)))
        return true
    }
}
