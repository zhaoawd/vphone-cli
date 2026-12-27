/// EL1 sees one contiguous IPA range. Only the second allocation is
/// available to the ANS controller for queues, PRP lists and payloads.
struct VPhoneANSMemory {
    static let queueBytes = 0xC000
    static let payloadBytes = 0x40000
    let parameters: VPhoneDeviceRAM
    let dma: VPhoneDeviceRAM

    init(after frame: VPhoneDeviceRAM? = nil) throws {
        let start: UInt64 = 0x8_0000_0000
        let limit = start + (256 << 20)
        let base = frame.map { $0.base + UInt64($0.size) } ?? (start + (32 << 20))
        let page = VPhoneDeviceRAM.pageSize
        let data = Self.queueBytes + Self.payloadBytes
        guard (frame?.base ?? start) == start, base <= limit - UInt64(page + data) else {
            throw VPhoneT8110Error("No room for ANS diagnostic RAM")
        }
        parameters = try VPhoneDeviceRAM(base: base, size: page)
        dma = try VPhoneDeviceRAM(base: base + UInt64(page), size: data)
    }
}
