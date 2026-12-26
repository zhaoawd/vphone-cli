import Foundation

/// A command decoder can read the same page many times for short records.
/// Pin a bounded set of UAT pages for the decoded batch, including its USC
/// and uniform buffers. Do not let a dispatch rewrite its own commands.
final class VPhoneAGXCommandMemory {
    let gpu: VPhoneDMA
    private var pages = [UInt64: VPhoneDMA.Snapshot]()
    private var resources = [VPhoneDMA.Mapping]()
    private var resourceBudget = VPhoneDeviceRAM.transferLimit
    var mappings: [VPhoneDMA.Mapping] { pages.values.map(\.mapping) + resources }

    init(_ gpu: VPhoneDMA) { self.gpu = gpu }

    /// Large texture data has a separate aggregate limit. Keep translations
    /// and data revisions until the frame and its fence writes can commit.
    func resource(_ address: UInt64, _ count: Int) throws -> Data {
        guard count > 0, count <= resourceBudget else { throw VPhoneT8110Error("GPU resource budget exceeded") }
        let image = try gpu.capture(at: address, count: count)
        resources.append(image.mapping)
        resourceBudget -= count
        return image.data
    }

    func read(_ address: UInt64, _ count: Int) throws -> Data {
        let size = VPhoneDeviceRAM.pageSize
        guard (1 ... size).contains(count), address <= .max - UInt64(count) else {
            throw VPhoneT8110Error("Invalid command read")
        }
        var result = Data(capacity: count)
        while result.count < count {
            let va = address + UInt64(result.count)
            let offset = Int(va % UInt64(size))
            let start = va - UInt64(offset)
            let snapshot: VPhoneDMA.Snapshot
            if let saved = pages[start] {
                snapshot = saved
            } else {
                guard pages.count < 256 else { throw VPhoneT8110Error("Command page budget exceeded") }
                snapshot = try gpu.capture(at: start, count: size)
                pages[start] = snapshot
            }
            let bytes = min(count - result.count, size - offset)
            result.append(snapshot.data[offset ..< offset + bytes])
        }
        return result
    }
}
