import Foundation
import zlib

/// A diagnostic mapping. The first page describes the read-only extents to
/// ConsoleGuest.S. It is not an Apple boot argument block or a DRAM size.
struct VPhoneD16BootStaging {
    struct Region: Encodable {
        let component: String
        let address: UInt64
        let payloadBytes: Int
        let length: Int
        let crc32: UInt32
    }

    let regions: [Region]
    let ram: VPhoneDeviceRAM

    init(_ plan: VPhoneD16BootPlan, limit: Int = 128 << 20) throws {
        let page = VPhoneDeviceRAM.pageSize
        let base: UInt64 = 0x8_0400_0000
        var size = page
        var regions: [Region] = []
        let names = ["Ap,SecurePageTableMonitor", "Ap,TrustedExecutionMonitor", "KernelCache", "StaticTrustCache", "DeviceTree"]
        for component in names {
            guard let payload = plan.payloads[component] else { throw VPhoneT8110Error("Missing \(component)") }
            let length = (payload.count + page - 1) & ~(page - 1)
            if let image = plan.images[component], image.size != length {
                throw VPhoneT8110Error("Inconsistent memory span for \(component)")
            }
            guard size <= limit, length <= limit - size else {
                throw VPhoneT8110Error("Invalid staging range for \(component)")
            }
            // Compute from source bytes and implicit padding before copying to RAM.
            let crc = payload.withUnsafeBytes { raw in
                zlib.crc32(0, raw.bindMemory(to: UInt8.self).baseAddress, UInt32(raw.count))
            }
            let padding = Data(repeating: 0, count: length - payload.count)
            let checksum = padding.isEmpty ? crc : padding.withUnsafeBytes { raw in
                zlib.crc32(crc, raw.bindMemory(to: UInt8.self).baseAddress, UInt32(raw.count))
            }
            regions.append(Region(component: component, address: base + UInt64(size), payloadBytes: payload.count,
                                  length: length, crc32: UInt32(checksum)))
            size += length
        }
        ram = try VPhoneDeviceRAM(base: base, size: size)
        self.regions = regions
        for (index, region) in regions.enumerated() {
            let descriptor = base + UInt64(index * 24)
            try ram.storeWord(region.address, at: descriptor)
            try ram.storeWord(UInt64(region.length), at: descriptor + 8)
            try ram.storeWord(UInt64(region.crc32), at: descriptor + 16)
            guard let data = plan.payloads[region.component] else { throw VPhoneT8110Error("Missing staging data") }
            try ram.store(data, at: region.address)
        }
    }
}
