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
    let descriptorBase: UInt64
    let handoff: VPhoneAPMemory.Report?
    var dataBytes: Int { regions.reduce(0) { $0 + $1.length } }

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
        descriptorBase = base
        handoff = nil
        self.regions = regions
        try writeDescriptors()
        for region in regions {
            guard let data = plan.payloads[region.component] else { throw VPhoneT8110Error("Missing staging data") }
            try ram.store(data, at: region.address)
        }
    }

    /// Build a private copy of the AP lab layout. The descriptor page sits
    /// immediately before its first extent, outside the reported handoff.
    init(readback plan: VPhoneD16BootPlan) throws {
        let layout = try VPhoneAPMemory(plan)
        let page = UInt64(VPhoneDeviceRAM.pageSize)
        let report = layout.report
        guard let first = report.regions.first, first.address >= layout.ram.base + page,
              first.address.isMultiple(of: page), report.regions.last?.address == report.bootArgs,
              report.regions.last?.length == Int(page), report.top <= layout.ram.base + UInt64(layout.ram.size)
        else { throw VPhoneT8110Error("Missing AP readback range") }
        var cursor = first.address
        var regions = [Region]()
        for extent in report.regions {
            guard extent.address == cursor, extent.length > 0, extent.length.isMultiple(of: Int(page)),
                  cursor <= report.top, UInt64(extent.length) <= report.top - cursor else {
                throw VPhoneT8110Error("Non-contiguous AP readback extent")
            }
            let bytes = try layout.ram.copy(at: cursor, count: extent.length)
            let crc = bytes.withUnsafeBytes { raw in
                zlib.crc32(0, raw.bindMemory(to: UInt8.self).baseAddress, UInt32(raw.count))
            }
            regions.append(Region(component: extent.name, address: cursor, payloadBytes: extent.payloadBytes,
                                  length: extent.length, crc32: UInt32(crc)))
            cursor += UInt64(extent.length)
        }
        guard cursor == report.top else { throw VPhoneT8110Error("Incomplete AP readback range") }
        ram = layout.ram
        descriptorBase = first.address - page
        handoff = report
        self.regions = regions
        try writeDescriptors()
    }

    private func writeDescriptors() throws {
        guard !regions.isEmpty, regions.count <= 0x800 / 24 else {
            throw VPhoneT8110Error("Unexpected staging descriptor count")
        }
        for (index, region) in regions.enumerated() {
            let descriptor = descriptorBase + UInt64(index * 24)
            try ram.storeWord(region.address, at: descriptor)
            try ram.storeWord(UInt64(region.length), at: descriptor + 8)
            try ram.storeWord(UInt64(region.crc32), at: descriptor + 16)
        }
        if let handoff { try ram.storeWord(handoff.bootArgs, at: descriptorBase + 0x800) }
    }
}
