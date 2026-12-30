import Foundation

// MARK: - G14P ASC CPU-Core Register Aperture (CpAd)

/// Coprocessor-side view of the observed G14P ASC CPU-core registers
/// inside the 4 MiB `CpAd` aperture (`[0x206000000, 0x206400000)`):
/// `+0x120008` (zero-initialized control experiment), `+0x51838`
/// (read-only candidate EHID10 mirror), and optionally the read-only
/// L2C/core error-status registers dumped by `_RTK_dev_asc` during
/// `_RTK_abort` crashlog collection (`0` = no hardware ECC/bus error).
/// Never maps `CpAd` as RAM.
struct VPhoneH26GFXCPUIO {
    struct Access: Encodable, Equatable {
        let offset: UInt64
        let write: Bool
        let value: UInt64
    }

    static let apertureSize: UInt64 = 0x40_0000
    static let ehid10Offset: UInt64 = 0x5_1838
    static let controlOffset: UInt64 = 0x12_0008
    /// 64-bit cluster-config register RMW'd by AGX main after worker spawn
    /// (`a000 0x2ce20..0x2ce3c`, `b000 0x35598..0x355b4`).
    static let clusterConfigOffset: UInt64 = 0x14_0120
    /// Read-only CPU/L2 error-status registers sampled by `_RTK_dev_asc`'s
    /// crashlog callback (`a000 0x3be00..0x3bed8`, `b000 0x44578..0x44650`).
    static let errorStatusOffsets: Set<UInt64> = [
        0x05_2038, 0x05_2058, 0x05_2068,
        0x05_2138, 0x05_2158,
        0x14_0008, 0x14_0010, 0x14_0018, 0x14_5018,
    ]

    let base: UInt64
    let size: UInt64 = Self.apertureSize
    let allowErrorStatusReads: Bool
    let allowClusterConfigRMW: Bool
    private(set) var log = [Access]()
    private var control: UInt32 = 0
    private var clusterConfig: UInt64 = 0

    init(device: VPhoneD16Device?, allowErrorStatusReads: Bool = false,
         allowClusterConfigRMW: Bool = false) throws {
        guard let device else { throw VPhoneT8110Error("Missing D16AP gfx-asc device") }
        let platform = try VPhoneH26GFXTableWindow.Platform(device: device)
        // Cross-check the DeviceTree secondary window anchor (`CpAd + 0x50000`).
        guard let secondary = device.windows.first(where: { $0.index == 1 }),
              secondary.base == platform.cpuBase + 0x5_0000 else {
            throw VPhoneT8110Error("Missing D16AP gfx-asc CPU register anchor")
        }
        base = platform.cpuBase
        self.allowErrorStatusReads = allowErrorStatusReads
        self.allowClusterConfigRMW = allowClusterConfigRMW
    }

    mutating func access(ipa: UInt64, write: UInt64?, tuning: VPhoneIcestormTuning? = nil) -> UInt64? {
        guard log.count < 64, ipa >= base, ipa - base <= size - 8, ipa.isMultiple(of: 8) else { return nil }
        let offset = ipa - base
        if offset == Self.ehid10Offset, write == nil, let value = tuning?.ehid10 {
            log.append(.init(offset: offset, write: false, value: value))
            return value
        }
        if allowErrorStatusReads, write == nil, Self.errorStatusOffsets.contains(offset) {
            log.append(.init(offset: offset, write: false, value: 0))
            return 0
        }
        if allowClusterConfigRMW, offset == Self.clusterConfigOffset {
            if let write { clusterConfig = write }
            log.append(.init(offset: offset, write: write != nil, value: clusterConfig))
            return clusterConfig
        }
        guard offset == Self.controlOffset else { return nil }
        if let write {
            guard let word = UInt32(exactly: write) else { return nil }
            control = word
        }
        let value = UInt64(control)
        log.append(.init(offset: offset, write: write != nil, value: value))
        return value
    }
}
