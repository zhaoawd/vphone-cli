import Foundation

struct VPhoneH26GFXTableWindow: Encodable {
    struct Platform: Equatable {
        static let cpuOffset: UInt64 = 0x40_0000
        let wrapperBase: UInt64
        let cpuBase: UInt64

        init(device: VPhoneD16Device) throws {
            let page = UInt64(VPhoneDeviceRAM.pageSize)
            let base = device.base
            guard device.compatible == "iop,ascwrap-v4",
                  base >= Self.cpuOffset,
                  base.isMultiple(of: page),
                  device.size >= page,
                  base < (1 << 36),
                  device.size <= (1 << 36) - base else {
                throw VPhoneT8110Error("Unsupported GFX wrapper device window")
            }
            wrapperBase = base
            cpuBase = base - Self.cpuOffset
        }
    }

    struct UAT: Equatable {
        let gptbatBase: UInt64
        let pplBase: UInt64
        let sharedL2Base: UInt64

        init(gptbatBase: UInt64, pplBase: UInt64, sharedL2Base: UInt64) {
            self.gptbatBase = gptbatBase
            self.pplBase = pplBase
            self.sharedL2Base = sharedL2Base
        }
    }

    struct Parameter: Encodable {
        let tag: String
        let offset: Int
        let initial, value: UInt64
    }

    private enum CodingKeys: CodingKey { case base, declaredSize, offset, count, parameters }
    let base, declaredSize: UInt64
    let offset, count: Int
    let parameters: [Parameter]
    let preload: Data

    init(_ image: VPhoneASCPreload, guestBase: UInt64? = nil, platform: Platform? = nil, uat: UAT? = nil) throws {
        let failure = VPhoneT8110Error("No compatible GFX page table reservation")
        guard ["a000", "b000"].contains(image.tag),
              let config = image.sections["_rtk_patchbay"], let tables = image.sections["_rtk_page_tables"],
              tables.size == 8 * VPhoneDeviceRAM.pageSize, tables.offset.isMultiple(of: VPhoneDeviceRAM.pageSize),
              image.mapping.writable.contains(tables.offset), tables.size <= image.mapping.writable.upperBound - tables.offset
        else { throw failure }
        let args = try VPhoneRTKitParameters(image.memory[config.offset ..< config.offset + config.size])
        guard try args.word("PTPB") == 0, try args.word("PTPS") == 0 else { throw failure }
        offset = tables.offset
        count = tables.size
        guard let guestBase else {
            guard platform == nil, uat == nil else { throw failure }
            base = 0
            declaredSize = 0
            parameters = []
            preload = image.memory
            return
        }
        guard guestBase.isMultiple(of: UInt64(VPhoneDeviceRAM.pageSize)),
              guestBase <= UInt64.max - UInt64(image.memory.count) else { throw failure }
        base = guestBase + UInt64(offset)
        declaredSize = UInt64(count)
        var entries: [(String, UInt64)] = [("PTPB", base), ("PTPS", declaredSize)]
        if let platform {
            guard try args.word("CpAd") == 0, try args.word("WrAd") == 0,
                  try args.word("IOBA") == 0, try args.uint32("IOSZ") == 0 else { throw failure }
            entries.append(("WrAd", platform.wrapperBase))
            entries.append(("CpAd", platform.cpuBase))
        }
        if let uat {
            let page = UInt64(VPhoneDeviceRAM.pageSize)
            let limit: UInt64 = 1 << 36
            guard platform != nil,
                  try args.word("GptB") == 0, try args.word("GptS") == page,
                  try args.word("PplB") == 0, try args.word("Gx2S") == 0,
                  uat.gptbatBase.isMultiple(of: page), uat.pplBase.isMultiple(of: page),
                  uat.sharedL2Base.isMultiple(of: page),
                  uat.gptbatBase < limit, uat.pplBase < limit, uat.sharedL2Base < limit else { throw failure }
            entries.append(("GptB", uat.gptbatBase))
            entries.append(("PplB", uat.pplBase))
            entries.append(("Gx2S", uat.sharedL2Base))
        }
        var input = image.memory, fields = [Parameter]()
        for (tag, value) in entries {
            let position = try config.offset + args.wordOffset(tag)
            let initial = try args.word(tag)
            fields.append(Parameter(tag: tag, offset: position, initial: initial, value: value))
            input.putLE(value, at: position)
        }
        parameters = fields
        preload = input
    }
}
