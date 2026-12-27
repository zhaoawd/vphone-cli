import Foundation

/// D16AP firmware inputs only. These addresses never create a host or
/// stage-2 device mapping. Only the wrapper has a declared large window.
/// The candidate CpAd is checked against the other DeviceTree entry.
struct VPhoneGFXPlatform: Equatable {
    enum Inputs { case wrapper, cpu, both }
    enum Region {
        case wrapper, cpu

        var firstPage: Int { self == .wrapper ? 0 : 8 }
        var pageCount: Int { self == .wrapper ? 8 : 256 }
        var virtualBase: UInt64 { 0xFFFF_FF91_0000_0000 + UInt64(firstPage * VPhoneDeviceRAM.pageSize) }
    }

    let inputs: Inputs
    let wrapperBase, cpuBase: UInt64

    init(_ device: VPhoneD16Device?, inputs: Inputs) throws {
        let failure = VPhoneT8110Error("Unsupported D16AP GFX ASC windows")
        guard let device, device.compatible == "iop,ascwrap-v4", device.mappers == ["mapper-gfx-asc"],
              device.windows.count == 2, VPhoneDeviceRAM.pageSize == 0x4000 else { throw failure }
        let wrapper = device.windows[0], cpu = device.windows[1]
        guard wrapper.index == 0, wrapper.base == 0x2_0640_0000, wrapper.size == 0x6C000,
              cpu.index == 1, cpu.size == 8, cpu.base == wrapper.base - 0x40_0000 + 0x5_0000 else { throw failure }
        self.inputs = inputs
        wrapperBase = wrapper.base
        cpuBase = cpu.base - 0x5_0000
    }

    func base(_ region: Region) -> UInt64 { region == .wrapper ? wrapperBase : cpuBase }
}

/// Decode only the observed command 0x10 tuples. Both pointers must
/// address distinct, naturally aligned spans of ordinary EL1 data.
struct VPhoneGFXMapRequest: Encodable, Equatable {
    let callOffset, requestOffset: Int
    let command: UInt32
    let virtualAddress, physicalAddress: String
    let pageCount: Int
    let flags: String
    var returnedTo: Int?
    var result: String?

    init(region: VPhoneGFXPlatform.Region, platform: VPhoneGFXPlatform, callOffset: Int,
         requestAddress: UInt64, data: Range<Int>, readBytes: (Int, Int) throws -> Data) throws {
        let invalid = VPhoneT8110Error("Invalid D16AP GFX map request")
        let high = UInt64.max << 39
        guard data.lowerBound >= 0, data.upperBound <= VPhoneGFXShadowTables.el1ShadowOffset,
              callOffset >= 0, callOffset.isMultiple(of: 4), callOffset < data.lowerBound,
              region == .wrapper ? platform.inputs != .cpu : platform.inputs == .both else { throw invalid }
        func span(_ address: UInt64, _ length: Int) throws -> Range<Int> {
            guard address.isMultiple(of: 8), data.count >= length,
                  address >= high + UInt64(data.lowerBound),
                  address - high <= UInt64(data.upperBound - length) else { throw invalid }
            let offset = Int(address - high)
            return offset ..< offset + length
        }
        let header = try span(requestAddress, 16)
        let request = try readBytes(header.lowerBound, header.count)
        guard request.count == header.count, request.u32(0) == 0x10 else { throw invalid }
        let body = try span(request.u64(8), 28)
        guard !header.overlaps(body) else { throw invalid }
        let values = try readBytes(body.lowerBound, body.count)
        guard values.count == body.count, values.u64(0) == region.virtualBase >> 14,
              values.u64(8) == platform.base(region) >> 14,
              values.u64(16) == region.pageCount, values.u32(24) == 0x21B else { throw invalid }
        self.callOffset = callOffset
        requestOffset = header.lowerBound
        command = request.u32(0)
        virtualAddress = "0x" + String(values.u64(0) << 14, radix: 16)
        physicalAddress = "0x" + String(values.u64(8) << 14, radix: 16)
        pageCount = Int(values.u64(16))
        flags = "0x" + String(values.u32(24), radix: 16)
    }
}
