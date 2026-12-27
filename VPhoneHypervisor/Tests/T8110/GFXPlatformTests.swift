import Foundation

func testGFXPlatform() throws {
    typealias Window = VPhoneD16Device.Window
    let wrapper = Window(index: 0, base: 0x2_0640_0000, size: 0x6C000)
    let cpu = Window(index: 1, base: 0x2_0605_0000, size: 8)
    func platform(_ windows: [Window], mapper: String = "mapper-gfx-asc",
                  compatible: String = "iop,ascwrap-v4") throws -> VPhoneGFXPlatform {
        let device = VPhoneD16Device(compatible: compatible, windows: windows, interrupts: [610, 609, 612, 611],
                                    mappers: [mapper], clockGates: [261], powerGates: [261])
        return try VPhoneGFXPlatform(device, inputs: .both)
    }
    let valid = try platform([wrapper, cpu])
    try check(valid.wrapperBase == wrapper.base && valid.cpuBase == 0x2_0600_0000)
    try rejects { _ = try VPhoneGFXPlatform(nil, inputs: .wrapper) }
    try rejects { _ = try platform([wrapper, cpu], compatible: "iop,ascwrap-v2") }
    try rejects { _ = try platform([wrapper, cpu], mapper: "mapper-dcp") }
    for windows: [Window] in [[], [wrapper], [cpu, wrapper], [wrapper, cpu, cpu],
                              [.init(index: 1, base: wrapper.base, size: wrapper.size), cpu],
                              [.init(index: 0, base: 0, size: wrapper.size), cpu],
                              [.init(index: 0, base: .max, size: wrapper.size), cpu],
                              [.init(index: 0, base: wrapper.base, size: 0x4000), cpu],
                              [wrapper, .init(index: 1, base: cpu.base + 8, size: 8)],
                              [wrapper, .init(index: 1, base: cpu.base, size: 4)]] {
        try rejects { _ = try platform(windows) }
    }
    try testGFXRequests(valid)
    try testGFXCPUIO(valid)
}

private func testGFXCPUIO(_ platform: VPhoneGFXPlatform) throws {
    try rejects { _ = try VPhoneGFXCPUIO(nil) }
    let first = platform.cpuBase + 0x12_0008
    let second = platform.cpuBase + 0x5_1838
    var cpu = try VPhoneGFXCPUIO(platform)
    var tuning = VPhoneIcestormTuning(aon: 0)
    for ipa: UInt64 in [0, .max, platform.cpuBase, platform.wrapperBase, platform.cpuBase + 0x5_0000,
                        first - 8, first + 4, second] {
        try check(cpu.read(ipa: ipa, width: 8, tuning: tuning) == nil)
    }
    for width: UInt32 in [0, 1, 2, 4, 16, .max] {
        try check(cpu.read(ipa: first, width: width, tuning: tuning) == nil)
    }
    try check(cpu.log.isEmpty)
    try check(cpu.read(ipa: first, width: 8, tuning: tuning) == 0)
    var independent = cpu
    try check(cpu.read(ipa: first, width: 8, tuning: tuning) == nil)
    try check(cpu.read(ipa: second, width: 8, tuning: nil) == nil)
    try check(cpu.read(ipa: second, width: 4, tuning: tuning) == nil)
    try check(cpu.read(ipa: second, width: 8, tuning: tuning) == 0x3_0005_2800_2788)
    try check(cpu.read(ipa: second, width: 8, tuning: tuning) == nil)
    try check(cpu.log == [.init(offset: 0x12_0008, write: false, value: 0),
                          .init(offset: 0x5_1838, write: false, value: 0x3_0005_2800_2788)])
    let write = VPhoneARM64SysRegister(esr: 0x6232_3C14)!
    try check(write.name == "S3_0_C15_C10_1" && tuning.write(write, value: 0xABC))
    try check(independent.read(ipa: second, width: 8, tuning: tuning) == 0xABC)
    try check(cpu.log.last?.value == 0x3_0005_2800_2788)
    try testGFXCPULoads()
}

private func testGFXCPULoads() throws {
    typealias Load = VPhoneGFXCPUIO.Load
    let first: UInt64 = 0xFFFF_FF91_0014_0008, second: UInt64 = 0xFFFF_FF91_0007_1838
    try check(Load(word: 0xF840_8D00, syndrome: 0x9200_0006, x8: first - 8, far: first) == .indexed)
    try check(Load(word: 0xF940_0108, syndrome: 0x93C8_8006, x8: second, far: second) == .plain)
    for word: UInt32 in [0xF800_8D00, 0xF840_8D08, 0xF840_8D20, 0xF840_4D00, 0xF940_0108] {
        try check(Load(word: word, syndrome: 0x9200_0006, x8: first - 8, far: first) == nil)
    }
    for word: UInt32 in [0xF900_0108, 0xB940_0108, 0xF940_0508, 0xF940_0100, 0xF940_0128] {
        try check(Load(word: word, syndrome: 0x93C8_8006, x8: second, far: second) == nil)
    }
    for delta: UInt64 in [1, 8, 0x4000] {
        try check(Load(word: 0xF840_8D00, syndrome: 0x9200_0006, x8: first - 8, far: first + delta) == nil)
        try check(Load(word: 0xF940_0108, syndrome: 0x93C8_8006, x8: second + delta, far: second) == nil)
        try check(Load(word: 0xF940_0108, syndrome: 0x93C8_8006, x8: second + delta, far: second + delta) == nil)
    }
    try check(Load(word: 0xF840_8D00, syndrome: 0x9200_0046, x8: first - 8, far: first) == nil)
    try check(Load(word: 0xF940_0108, syndrome: 0x93C8_8046, x8: second, far: second) == nil)
    try check(Load(word: 0xF940_0108, syndrome: 0x93C0_8006, x8: second, far: second) == nil)
}

private func testGFXRequests(_ platform: VPhoneGFXPlatform) throws {
    let high = UInt64.max << 39
    let data = 0x5C000 ..< 0x7C000
    let request = 0x60B70, descriptor = 0x60BC0
    var memory = Data(count: data.upperBound)
    func prepare(_ space: VPhoneGFXPlatform.Region) {
        memory.putLE(UInt32(16), at: request)
        memory.putLE(high + UInt64(descriptor), at: request + 8)
        memory.putLE(space.virtualBase >> 14, at: descriptor)
        memory.putLE(platform.base(space) >> 14, at: descriptor + 8)
        memory.putLE(UInt64(space.pageCount), at: descriptor + 16)
        memory.putLE(UInt32(0x21B), at: descriptor + 24)
    }
    var reads = 0
    func parse(_ space: VPhoneGFXPlatform.Region, at address: UInt64? = nil,
               range: Range<Int>? = nil, short: Int? = nil) throws -> VPhoneGFXMapRequest {
        reads = 0
        return try VPhoneGFXMapRequest(region: space, platform: platform, callOffset: 2708,
                                       requestAddress: address ?? high + UInt64(request),
                                       data: range ?? data) { offset, count in
            try check(data.contains(offset) && offset + count <= data.upperBound)
            reads += 1
            return memory[offset ..< offset + count - (reads == short ? 1 : 0)]
        }
    }
    for region in [VPhoneGFXPlatform.Region.wrapper, .cpu] {
        prepare(region)
        let decoded = try parse(region)
        try check(decoded.command == 16 && decoded.flags == "0x21b" && decoded.requestOffset == request)
        try check(decoded.returnedTo == nil && decoded.result == nil)
        try check(decoded.pageCount == (region == .wrapper ? 8 : 256))
        try check(decoded.virtualAddress == (region == .wrapper ? "0xffffff9100000000" : "0xffffff9100020000"))
        try check(decoded.physicalAddress == (region == .wrapper ? "0x206400000" : "0x206000000"))
        try rejects { _ = try parse(region == .cpu ? .wrapper : .cpu) }
        for short in [1, 2] { try rejects { _ = try parse(region, short: short) } }
        for field in [request, descriptor, descriptor + 8, descriptor + 16, descriptor + 24] {
            memory[field] ^= 1
            try rejects { _ = try parse(region) }
            memory[field] ^= 1
        }
        for address: UInt64 in [0, high + 4, high + UInt64(request + 4),
                                high + UInt64(data.upperBound - 8), UInt64.max] {
            try rejects { _ = try parse(region, at: address) }
            try check(reads == 0)
        }
        for bad in [0 ..< 0, 1 ..< 8, -5 ..< 10, 0 ..< Int.max] {
            try rejects { _ = try parse(region, range: bad) }
            try check(reads == 0)
        }
        for offset in [0, request, request + 8, descriptor + 4, data.upperBound - 24, data.upperBound] {
            memory.putLE(high + UInt64(offset), at: request + 8)
            try rejects { _ = try parse(region) }
            try check(reads == 1)
        }
    }
}
