import Foundation

// MARK: - G14P ASC CPU-Core Register Aperture (CpAd)

/// Coprocessor-side view of the two observed G14P ASC CPU-core registers
/// inside the 4 MiB `CpAd` aperture (`[0x206000000, 0x206400000)`):
/// `+0x120008` (zero-initialized control experiment) and `+0x51838`
/// (read-only candidate EHID10 mirror). Never maps `CpAd` as RAM.
struct VPhoneGFXCPUIO {
    struct Access: Encodable, Equatable {
        let offset: UInt64
        let write: Bool
        let value: UInt64
    }

    static let apertureSize: UInt64 = 0x40_0000
    static let ehid10Offset: UInt64 = 0x5_1838
    static let controlOffset: UInt64 = 0x12_0008

    let base: UInt64
    let size: UInt64 = Self.apertureSize
    private(set) var log = [Access]()
    private var control: UInt32 = 0

    init(device: VPhoneD16Device?) throws {
        guard let device else { throw VPhoneT8110Error("Missing D16AP gfx-asc device") }
        let platform = try VPhoneGFXTableWindow.Platform(device: device)
        // Cross-check the DeviceTree secondary window anchor (`CpAd + 0x50000`).
        guard let secondary = device.windows.first(where: { $0.index == 1 }),
              secondary.base == platform.cpuBase + 0x5_0000 else {
            throw VPhoneT8110Error("Missing D16AP gfx-asc CPU register anchor")
        }
        base = platform.cpuBase
    }

    mutating func access(ipa: UInt64, write: UInt64?, tuning: VPhoneIcestormTuning? = nil) -> UInt64? {
        guard log.count < 64, ipa >= base, ipa - base <= size - 8, ipa.isMultiple(of: 8) else { return nil }
        let offset = ipa - base
        if offset == Self.ehid10Offset, write == nil, let value = tuning?.ehid10 {
            log.append(.init(offset: offset, write: false, value: value))
            return value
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
