import Foundation

// MARK: - G14P SGX GFenderCfg Aperture

/// Read-only zero-initialized observation of `GFenderCfg + 0x1c` inside
/// the DeviceTree `sgx` (`gpu,t8110`) aperture (`[0x204000000, +0x4000000)`).
/// Admits only 32-bit reads at `+0x1c` (`a000 0x2343c` / `b000 0x23438`);
/// rejects all writes and all unmodeled offsets.
struct VPhoneGFXFenderIO {
    struct Access: Encodable, Equatable {
        let offset: UInt64
        let write: Bool
        let value: UInt32
    }

    static let configOffset: UInt64 = 0x1C

    let base: UInt64
    let size: UInt64
    let configValue: UInt32
    private(set) var log = [Access]()

    init(sgx: VPhoneD16Device?, configValue: UInt32 = 0) throws {
        let page = UInt64(VPhoneDeviceRAM.pageSize)
        let limit: UInt64 = 1 << 36
        guard let sgx, sgx.compatible == "gpu,t8110",
              sgx.base.isMultiple(of: page), sgx.size >= page,
              sgx.base < limit, sgx.size <= limit - sgx.base else {
            throw VPhoneT8110Error("Unsupported D16AP SGX GFenderCfg aperture")
        }
        base = sgx.base
        size = sgx.size
        self.configValue = configValue
    }

    mutating func access(ipa: UInt64, write: UInt32?) -> UInt32? {
        guard log.count < 64, write == nil, ipa >= base, ipa - base <= size - 4,
              ipa.isMultiple(of: 4), ipa - base == Self.configOffset else { return nil }
        log.append(.init(offset: Self.configOffset, write: false, value: configValue))
        return configValue
    }
}
