import Foundation

// MARK: - G14P SGX Fender Aperture

/// Observation model for D16AP `sgx` (`gpu,t8110`) Fender sub-regions:
/// - `.legacyGFenderCfg` (default, H8 controls): read-only `sgx.base + 0x1c`.
/// - `.fenderPower` (H9, grounded directly from `com.apple.AGXG14P` table at
///   `0xfffffff007114e88`, DeviceTree `sgx` windows `[0]`/`[1]`, and `a000`/`b000`):
///   - `DFenderMGPUCfg` (`+0xd00000`, `0x204d00000`, `sgx.windows[1].base`): `+0x1780` 32-bit W,
///     plus opt-in `+0x1500` (`allowPowerUp`) 32-bit R core-mask query (`AGFAPowerHandlePowerUp` / `0x024688`),
///     and opt-in `+0x1000` (`allowPowerDown`) 32-bit R/W P-state control (`0x02563c` / `0x025750`)
///   - `GFenderCfg` (`+0xd04000`, `0x204d04000`, `0xc000`): `+0x1c` 32-bit R (`configValue`),
///     plus opt-in `+0x2040` (`+0xd06040`) 32-bit R/W for hibernate-wake RMW (`a000 0x2d818` / `b000 0x35f90`)
///   - `GCPMS` (`+0xd10000`, `0x204d10000`, `0x4000`): `+0x100..+0x13c` (16 × 32-bit W),
///     plus opt-in `+0x00` W / `+0x10` R / `+0x80` RW (`allowPowerDown`, `AGFAPowerHandlePowerDown` `0xc598`..`0xc614`)
///   - `GMGIFAFRegisters` (`+0xd61000`, `0x204d61000`, `0x1000`): `+0x70` 32-bit R/W
/// Rejects all unmodeled offsets and disallowed access directions.
struct VPhoneGFXFenderIO {
    enum Profile: Equatable {
        case legacyGFenderCfg
        case fenderPower
    }

    struct Access: Encodable, Equatable {
        let offset: UInt64
        let write: Bool
        let value: UInt32
    }

    static let configOffset: UInt64 = 0x1C
    static let dfenderMGPUOffset: UInt64 = 0xD0_0000
    static let dfenderMGPUPStateOffset: UInt64 = 0xD0_1000
    static let dfenderMGPUCoreMaskOffset: UInt64 = 0xD0_1500
    static let dfenderMGPUPowerOffset: UInt64 = 0xD0_1780
    static let gfenderCfgOffset: UInt64 = 0xD0_4000
    static let gfenderCfgCoreOffset: UInt64 = 0xD0_401C
    static let gfenderCfgSleepOffset: UInt64 = 0xD0_6040
    static let gcpmsOffset: UInt64 = 0xD1_0000
    static let gcpmsDisableControlOffset: UInt64 = 0xD1_0000
    static let gcpmsDisableStatusOffset: UInt64 = 0xD1_0010
    static let gcpmsDashboardOffset: UInt64 = 0xD1_0080
    static let gcpmsTableOffsets: ClosedRange<UInt64> = 0xD1_0100 ... 0xD1_013C
    static let gmgifafOffset: UInt64 = 0xD6_1000
    static let gmgifafControlOffset: UInt64 = 0xD6_1070

    let base: UInt64
    let size: UInt64
    let configValue: UInt32
    let profile: Profile
    let allowSleepFlag: Bool
    let allowPowerUp: Bool
    let allowPowerDown: Bool
    let logLimit: Int
    private(set) var registers = [UInt64: UInt32]()
    private(set) var log = [Access]()

    init(sgx: VPhoneD16Device?, configValue: UInt32 = 0, profile: Profile = .legacyGFenderCfg,
         allowSleepFlag: Bool = false, allowPowerUp: Bool = false, allowPowerDown: Bool = false) throws {
        let page = UInt64(VPhoneDeviceRAM.pageSize)
        let limit: UInt64 = 1 << 36
        guard let sgx, sgx.compatible == "gpu,t8110",
              sgx.base.isMultiple(of: page), sgx.size >= page,
              sgx.base < limit, sgx.size <= limit - sgx.base else {
            throw VPhoneT8110Error("Unsupported D16AP SGX GFenderCfg aperture")
        }
        if profile == .fenderPower {
            guard sgx.windows.count >= 2,
                  sgx.windows[1].base == sgx.base + Self.dfenderMGPUOffset,
                  sgx.windows[1].size >= 0x1_4000,
                  sgx.size >= Self.gmgifafOffset + 0x1000 else {
                throw VPhoneT8110Error("Unsupported D16AP SGX Fender sub-region windows")
            }
        }
        base = sgx.base
        size = sgx.size
        self.configValue = configValue
        self.profile = profile
        self.allowSleepFlag = allowSleepFlag
        self.allowPowerUp = allowPowerUp
        self.allowPowerDown = allowPowerDown
        logLimit = allowPowerDown ? 256 : 64
    }

    mutating func access(ipa: UInt64, write: UInt32?) -> UInt32? {
        guard log.count < logLimit, ipa >= base, ipa - base <= size - 4, ipa.isMultiple(of: 4) else { return nil }
        let offset = ipa - base
        switch profile {
        case .legacyGFenderCfg:
            guard write == nil, offset == Self.configOffset else { return nil }
            log.append(.init(offset: offset, write: false, value: configValue))
            return configValue
        case .fenderPower:
            switch offset {
            case Self.gfenderCfgCoreOffset:
                guard write == nil else { return nil }
                log.append(.init(offset: offset, write: false, value: configValue))
                return configValue
            case Self.dfenderMGPUPowerOffset, Self.gcpmsTableOffsets:
                guard let write else { return nil }
                registers[offset] = write
                log.append(.init(offset: offset, write: true, value: write))
                return write
            case Self.gmgifafControlOffset:
                let value: UInt32
                if let write {
                    registers[offset] = write
                    value = write
                } else {
                    value = registers[offset] ?? 0
                }
                log.append(.init(offset: offset, write: write != nil, value: value))
                return value
            case Self.gfenderCfgSleepOffset where allowSleepFlag:
                let value: UInt32
                if let write {
                    registers[offset] = write
                    value = write
                } else {
                    value = registers[offset] ?? 0
                }
                log.append(.init(offset: offset, write: write != nil, value: value))
                return value
            case Self.dfenderMGPUCoreMaskOffset where allowPowerUp:
                guard write == nil else { return nil }
                log.append(.init(offset: offset, write: false, value: 0))
                return 0
            case Self.gcpmsDashboardOffset where allowPowerDown:
                if let write {
                    registers[offset] = write
                    log.append(.init(offset: offset, write: true, value: write))
                    return write
                }
                // agfGCPMSUpdateDashboard polls (val & 7) == 0 once dashboard update settles.
                log.append(.init(offset: offset, write: false, value: 0))
                return 0
            case Self.gcpmsDisableControlOffset where allowPowerDown:
                guard let write else { return nil }
                registers[offset] = write
                log.append(.init(offset: offset, write: true, value: write))
                return write
            case Self.gcpmsDisableStatusOffset where allowPowerDown:
                guard write == nil else { return nil }
                let value = registers[Self.gcpmsDisableControlOffset] ?? 0
                log.append(.init(offset: offset, write: false, value: value))
                return value
            case Self.dfenderMGPUPStateOffset where allowPowerDown:
                if let write {
                    // Store settled P-state (clear busy/request bit 4 so subsequent poll sees completion).
                    registers[offset] = write & ~UInt32(0x10)
                    log.append(.init(offset: offset, write: true, value: write))
                    return write
                }
                let value = registers[offset] ?? 0
                log.append(.init(offset: offset, write: false, value: value))
                return value
            default:
                return nil
            }
        }
    }
}
