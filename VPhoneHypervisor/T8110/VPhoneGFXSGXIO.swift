import Foundation

// MARK: - G14P SGX Core Register Aperture

/// Strictly isolated observation model for the D16AP `sgx` (`gpu,t8110`) core
/// register aperture (`com.apple.AGXG14P` table at `0xfffffff007114e88`,
/// region index `17` / `0x11`: `sgx.base + 0x0`, `0x20000`).
///
/// Profiles:
/// - `.mmuFlush`: models only the 64-bit GPU MMU/TLB cache-invalidate command
///   register (`+0x18030`, 64-bit W) and completion status register (`+0x18038`,
///   64-bit R; bit 1 = busy -> `0` when complete), grounded in unmodified
///   `a000`/`b000` `DeviceControl` command `0x33` (`0x3b14`).
/// - `.powerUp`: models `.mmuFlush` plus the exact 92 unique 64-bit SGX Core
///   offsets empirically executed during unmodified `a000`/`b000`
///   `AGFAPowerHandlePowerUp` (`0x00cdc4`), `AGFACREInit` (`0x008f80`),
///   `0x022df4`, `0x024688`, and `0x02c828` (GPU IRQ enable mask `+0x10a08`).
///
/// Rejects all unmodeled offsets, wrong widths, unaligned addresses, and
/// disallowed access directions.
struct VPhoneGFXSGXIO {
    enum Profile: Equatable {
        case mmuFlush
        case powerUp
    }

    struct Access: Encodable, Equatable {
        let offset: UInt64
        let width: UInt32
        let write: Bool
        let value: UInt64
    }

    static let apertureSize: UInt64 = 0x2_0000
    static let mmuFlushCommandOffset: UInt64 = 0x1_8030
    static let mmuFlushStatusOffset: UInt64 = 0x1_8038

    /// Exact 84 unique 64-bit write-only SGX Core offsets grounded in
    /// `AGFACREInit`, `0x022df4`, `0x024688`, and `0x02c828`.
    static let powerUpWriteOnlyOffsets: Set<UInt64> = {
        var offsets: Set<UInt64> = [
            0x0_1118, 0x0_1130, 0x0_1138,
            0x0_4010, 0x0_4018, 0x0_40A0, 0x0_40A8,
            0x1_0010, 0x1_00E0, 0x1_00E8, 0x1_00F0,
            0x1_0198, 0x1_01A0, 0x1_01A8, 0x1_0218, 0x1_0A08,
            0x1_2000, 0x1_3000,
            0x1_4868, 0x1_4870, 0x1_4878,
            0x1_6858,
            0x1_7140, 0x1_7148, 0x1_7150, 0x1_7158, 0x1_7160,
            0x1_7168, 0x1_7170, 0x1_7178, 0x1_7180, 0x1_7188,
            0x1_7608, 0x1_7618, 0x1_7620, 0x1_7628, 0x1_7630,
            0x1_A1A0, 0x1_A1A8, 0x1_A1B0, 0x1_A1B8,
            0x1_C058,
        ]
        // Static context/ring configuration banks from a000 0x4d700 / 0x4d760 (21 × 8 B each).
        for off in stride(from: UInt64(0x1_2100), through: 0x1_21A0, by: 8) { offsets.insert(off) }
        for off in stride(from: UInt64(0x1_3100), through: 0x1_31A0, by: 8) { offsets.insert(off) }
        return offsets
    }()

    /// Exact 64-bit read-only SGX Core offset grounded in `AGFACREInit`.
    static let powerUpReadOnlyOffsets: Set<UInt64> = [
        0x1_3028,
    ]

    /// Exact 64-bit R/W SGX Core offsets grounded in `AGFACREInit` RMW sites.
    static let powerUpReadWriteOffsets: Set<UInt64> = [
        0x0_1900,
        0x1_0190,
        0x1_2020,
        0x1_5200,
        0x1_6068,
        0x1_6420,
        0x1_7028,
    ]

    let base: UInt64
    let size: UInt64
    let profile: Profile
    let logLimit: Int
    private(set) var lastFlushCommand: UInt64?
    private(set) var registers = [UInt64: UInt64]()
    private(set) var log = [Access]()

    init(sgx: VPhoneD16Device?, profile: Profile) throws {
        let page = UInt64(VPhoneDeviceRAM.pageSize)
        let limit: UInt64 = 1 << 36
        guard let sgx, sgx.compatible == "gpu,t8110",
              sgx.base.isMultiple(of: page), sgx.size >= Self.apertureSize,
              sgx.base < limit, sgx.size <= limit - sgx.base else {
            throw VPhoneT8110Error("Unsupported D16AP SGX core register aperture")
        }
        base = sgx.base
        size = Self.apertureSize
        self.profile = profile
        logLimit = profile == .powerUp ? 256 : 64
    }

    mutating func access(ipa: UInt64, width: UInt32, write: UInt64?) -> UInt64? {
        guard log.count < logLimit, width == 8, ipa >= base, ipa - base <= size - 8,
              ipa.isMultiple(of: 8) else { return nil }
        let offset = ipa - base
        switch offset {
        case Self.mmuFlushCommandOffset:
            guard let write else { return nil }
            lastFlushCommand = write
            registers[offset] = write
            log.append(.init(offset: offset, width: width, write: true, value: write))
            return write
        case Self.mmuFlushStatusOffset:
            guard write == nil else { return nil }
            let status: UInt64 = 0
            log.append(.init(offset: offset, width: width, write: false, value: status))
            return status
        default:
            break
        }
        guard profile == .powerUp else { return nil }
        if Self.powerUpWriteOnlyOffsets.contains(offset) {
            guard let write else { return nil }
            registers[offset] = write
            log.append(.init(offset: offset, width: width, write: true, value: write))
            return write
        }
        if Self.powerUpReadOnlyOffsets.contains(offset) {
            guard write == nil else { return nil }
            let value = registers[offset] ?? 0
            log.append(.init(offset: offset, width: width, write: false, value: value))
            return value
        }
        if Self.powerUpReadWriteOffsets.contains(offset) {
            let value: UInt64
            if let write {
                registers[offset] = write
                value = write
            } else {
                value = registers[offset] ?? 0
            }
            log.append(.init(offset: offset, width: width, write: write != nil, value: value))
            return value
        }
        return nil
    }
}
