/// Identity addresses in the isolated DCP VM. Only the IOReport page
/// extends the mapping. The crash buffer is owned by RTKit's built-in heap.
struct VPhoneDCPServiceMemory: Encodable {
    private let builtInHeap: Range<UInt64>
    let reportBase: UInt64
    let reportSize = VPhoneDeviceRAM.pageSize

    init(image: VPhoneASCPreload, heap: VPhoneDCPHeap?, mapper: VPhoneDARTMapper?) throws {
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
        guard reportBase.isMultiple(of: UInt64(reportSize)), reportBase < 1 << 44,
              mapper.size >= UInt64(reportSize), reportBase - mapper.base <= mapper.size - UInt64(reportSize) else {
            throw VPhoneT8110Error("IOReport page outside DCP mapper")
        }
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
