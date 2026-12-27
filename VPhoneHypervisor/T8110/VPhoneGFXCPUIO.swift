/// Two candidate CPU register reads on the D16AP GFX ASC. The zero
/// input and the EHID10 mirror are independent experiments. Neither
/// source is a hardware reset value established by the DeviceTree.
struct VPhoneGFXCPUIO {
    enum Load {
        case indexed, plain

        /// The first read writes back to X8. The second uses X8 as
        /// both address and destination, without writeback.
        init?(word: UInt32, syndrome: UInt64, x8: UInt64, far: UInt64) {
            let start = VPhoneGFXPlatform.Region.cpu.virtualBase
            if far == start + 0x12_0008 {
                guard let op = VPhoneARM64PreIndex(word: word, syndrome: syndrome), !op.store,
                      op.base == 8, op.data == 0, op.displacement == 8,
                      op.matches(base: x8, far: far) else { return nil }
                self = .indexed
            } else {
                // LDR Xt, [Xn] with zero unsigned offset.
                let rn = (word >> 5) & 31, rt = word & 31
                guard far == start + 0x5_1838, x8 == far, word & 0xFFFF_FC00 == 0xF940_0000,
                      rn == 8, rt == 8, syndrome == 0x93C8_8006 else { return nil }
                let access = vphone_mmio_access(syndrome)
                guard access.valid, !access.sse, access.sf, access.width == 8, !access.store,
                      access.reg == rt else { return nil }
                self = .plain
            }
        }
    }

    struct Access: Encodable, Equatable {
        let offset: UInt64
        let write: Bool
        let value: UInt64
    }

    private let base: UInt64
    private(set) var log = [Access]()

    init(_ platform: VPhoneGFXPlatform?) throws {
        guard let platform, platform.inputs == .both else {
            throw VPhoneT8110Error("Missing D16AP GFX CPU mapping inputs")
        }
        base = platform.cpuBase
    }

    /// No CPU register stores or general memory backing. A rejected
    /// request leaves the next read and the access log unchanged.
    mutating func read(ipa: UInt64, width: UInt32, tuning: VPhoneIcestormTuning?) -> UInt64? {
        guard width == 8, ipa >= base else { return nil }
        let offset = ipa - base
        let value: UInt64
        switch (log.count, offset) {
        case (0, 0x12_0008): value = 0
        case (1, 0x5_1838):
            guard let mirror = tuning?.ehid10 else { return nil }
            value = mirror
        default: return nil
        }
        log.append(.init(offset: offset, write: false, value: value))
        return value
    }
}
