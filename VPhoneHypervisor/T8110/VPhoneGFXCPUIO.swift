/// Two candidate CPU register reads on the D16AP GFX ASC. The zero
/// input and the EHID10 mirror are independent experiments. Neither
/// source is a hardware reset value established by the DeviceTree.
struct VPhoneGFXCPUIO {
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
