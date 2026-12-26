import Foundation
import MachO

func testBootImage() throws {
    func image(fileOffset: UInt64 = 0x4000, virtual: UInt64 = 0x104000, length: UInt64 = 4,
               pc: UInt64 = 0x104000, protection: Int32 = 5, count: UInt32 = 68) -> Data {
        var result = Data()
        func append<T: BitwiseCopyable>(_ value: T) {
            withUnsafeBytes(of: value) { result.append(contentsOf: $0) }
        }
        let size = UInt32(MemoryLayout<segment_command_64>.size)
        var header = mach_header_64()
        header.magic = MH_MAGIC_64
        header.cputype = CPU_TYPE_ARM64
        header.filetype = UInt32(MH_EXECUTE)
        header.ncmds = 3
        header.sizeofcmds = size * 2 + 288
        append(header)
        func segment(_ name: String, _ address: UInt64, _ offset: UInt64, _ bytes: UInt64, _ prot: Int32) {
            var command = segment_command_64()
            command.cmd = UInt32(LC_SEGMENT_64)
            command.cmdsize = size
            withUnsafeMutableBytes(of: &command.segname) { $0.copyBytes(from: name.utf8) }
            command.vmaddr = address
            command.vmsize = 0x4000
            command.fileoff = offset
            command.filesize = bytes
            command.initprot = prot
            append(command)
        }
        segment("__TEXT", 0x100000, 0, 0x4000, 1)
        segment("__TEXT_EXEC", virtual, fileOffset, length, protection)
        append(UInt32(LC_UNIXTHREAD))
        append(UInt32(288))
        append(UInt32(ARM_THREAD_STATE64))
        append(count)
        result.append(Data(repeating: 0, count: 32 * 8))
        append(pc)
        append(UInt64(0))
        result.count = 0x4004
        return result
    }
    func parse(_ data: Data) throws -> VPhoneD16BootImage {
        try data.withUnsafeBytes { try VPhoneD16BootImage($0, fileset: false) }
    }
    let valid = try parse(image())
    try check(valid.size == 0x8000 && valid.entryOffset == 0x4000 && valid.segments.count == 2)
    try check(valid.segments[1].fileBytes == 4 && valid.segments[1].name == "__TEXT_EXEC")
    try rejects { _ = try parse(image().dropLast()) }
    try rejects { _ = try parse(image(fileOffset: 0)) }
    try rejects { _ = try parse(image(virtual: UInt64.max - 0x3FFF)) }
    try rejects { _ = try parse(image(length: .max)) }
    try rejects { _ = try parse(image(pc: 0x104004)) }
    try rejects { _ = try parse(image(pc: 0x104001)) }
    try rejects { _ = try parse(image(protection: 1)) }
    try rejects { _ = try parse(image(count: 32)) }
    try rejects { _ = try image().withUnsafeBytes { try VPhoneD16BootImage($0, fileset: true) } }
}

func testTargetBootPlan(_ directory: URL) throws {
    let plan = try VPhoneD16BootPlan(directory: directory)
    try check(plan.images.count == 3)
    try check(plan.images["KernelCache"]?.size == 64 << 20)
    try check(plan.images["KernelCache"]?.entrySegment == "__TEXT_BOOT_EXEC")
    try check(plan.images["Ap,TrustedExecutionMonitor"]?.entrySegment == "__TEXT_BOOT_EXEC")
    try check(plan.images["Ap,SecurePageTableMonitor"]?.entrySegment == "__TEXT_EXEC")
    try check(plan.payloadBytes["StaticTrustCache"] == 90192)
    try check(plan.payloadBytes["DeviceTree"] == 249932)
    try check(plan.fields["/memory/reg"]?.zero == true)
    try check(plan.fields["/chosen/chip-id"]?.zero == true)
    try check(plan.fields.keys.filter { $0.hasPrefix("/chosen/memory-map/MemoryMapReserved-") }.count == 16)
    try check(plan.fields.values.filter(\.template).count == 87)
    try check(plan.fields["/chosen/memory-map/MemoryMapReserved-15"]?.template == false)
    let staging = try VPhoneD16BootStaging(plan)
    try check(staging.regions.count == 5)
    var end = staging.ram.base + UInt64(VPhoneDeviceRAM.pageSize)
    for (index, region) in staging.regions.enumerated() {
        let descriptor = staging.ram.base + UInt64(index * 24)
        try check(region.address == end && region.length.isMultiple(of: VPhoneDeviceRAM.pageSize))
        try check(try staging.ram.word(at: descriptor) == region.address)
        try check(try staging.ram.word(at: descriptor + 8) == region.length)
        try check(try staging.ram.word(at: descriptor + 16) == region.crc32)
        let payload = try staging.ram.copy(at: region.address, count: region.length)
        try check(payload.prefix(region.payloadBytes) == plan.payloads[region.component])
        try check(payload.dropFirst(region.payloadBytes).allSatisfy { $0 == 0 })
        end += UInt64(region.length)
    }
    try check(end == staging.ram.base + UInt64(staging.ram.size))
    try rejects { _ = try VPhoneD16BootStaging(plan, limit: staging.ram.size - 1) }
}
