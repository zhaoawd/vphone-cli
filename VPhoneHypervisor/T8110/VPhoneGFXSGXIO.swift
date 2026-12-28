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
///   `a000`/`b000` `DeviceControl` command `0x33` (`0x3b14`) and channel-submit
///   invalidation (`0x19868`).
///
/// Rejects all unmodeled offsets, wrong widths, unaligned addresses, and
/// disallowed access directions.
struct VPhoneGFXSGXIO {
    enum Profile: Equatable {
        case mmuFlush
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

    let base: UInt64
    let size: UInt64
    let profile: Profile
    private(set) var lastFlushCommand: UInt64?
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
    }

    mutating func access(ipa: UInt64, width: UInt32, write: UInt64?) -> UInt64? {
        guard log.count < 64, width == 8, ipa >= base, ipa - base <= size - 8,
              ipa.isMultiple(of: 8) else { return nil }
        let offset = ipa - base
        switch profile {
        case .mmuFlush:
            switch offset {
            case Self.mmuFlushCommandOffset:
                guard let write else { return nil }
                lastFlushCommand = write
                log.append(.init(offset: offset, width: width, write: true, value: write))
                return write
            case Self.mmuFlushStatusOffset:
                guard write == nil else { return nil }
                let status: UInt64 = 0
                log.append(.init(offset: offset, width: width, write: false, value: status))
                return status
            default:
                return nil
            }
        }
    }
}
