import Foundation

private let physical: UInt64 = 0x8_0000_0000

func testDART() throws {
    try testDARTFaults()
    let ram = try uatMemory()
    let gpu = VPhoneDMA(ram, .uat(contexts: physical, context: 2))
    let mapping = VPhoneDARTMapper(controller: "dart-dcp", stream: 5, streamCount: 16,
                                   base: physical, size: 0x7_FFFF_0000)
    let dart = try VPhoneDART(controller: "dart-dcp", mappers: [mapping])
    let display = try dart.client(stream: 5, ram: ram)
    let iova: UInt64 = 0x8_0200_4000
    let ttbr = UInt32((physical + page * 4) >> 12) | 1
    let leaf = physical + page * 5 + 8
    let readWrite = ((physical + page * 8) >> 4) | 0x000F_FF00_0000_0001
    try ram.storeWord(((physical + page * 5) >> 4) | 1, at: physical + page * 4 + 1025 * 8)
    try ram.storeWord(readWrite, at: leaf)
    try rejects { _ = try dart.client(stream: 0, ram: ram) }
    try rejects { _ = try display.capture(at: iova, count: 4) }
    try dart.write(0x1414, ttbr)
    try dart.write(0x1014, 1)
    try rejects { _ = try display.capture(at: iova, count: 4) }
    try dart.write(0xC00, 1 << 5)
    try check(try dart.read(0x1414) == ttbr)
    try check(try dart.read(0xC00) == 1 << 5)
    try check(try display.capture(at: iova + page - 2, count: 2).data == Data([1, 2]))
    try gpu.destination(at: va, count: 3).commit(Data([3, 4, 5]))
    let partial = try display.capture(at: iova + 1, count: 2)
    try check(partial.data == Data([4, 5]))
    try check(partial.ranges == (try gpu.capture(at: va + 1, count: 2).ranges))
    // One UAT mapping must not overwrite the tables used for scanout.
    let scanout = try display.mapping(at: iova, count: 4)
    try ram.storeWord(physical + page * 5 | uatRW, at: physical + page * 3 + 16)
    try rejects { _ = try gpu.destination(at: va + page, count: 4, protecting: [scanout]) }
    try ram.storeWord(((physical + page * 4) >> 4) | 0x000F_FF00_0000_0001, at: leaf)
    try rejects { _ = try display.destination(at: iova, count: 4) }
    try ram.storeWord(readWrite, at: leaf)
    try rejects { _ = try display.capture(at: iova & 0xFFFF_FFFF, count: 2) }
    try rejects { _ = try display.capture(at: iova | (1 << 36), count: 2) }
    try rejects { _ = try display.capture(at: iova, count: 0x4001) }
    let inflight = try display.destination(at: iova, count: 1)
    try dart.write(0x80, 0x105)
    try rejects { try inflight.commit(Data([77])) }
    try ram.storeWord(readWrite | 4, at: leaf)
    try rejects { _ = try display.destination(at: iova, count: 1) }
    try ram.storeWord(readWrite | 8, at: leaf)
    try rejects { _ = try display.capture(at: iova, count: 1) }
    try ram.storeWord(readWrite | (1 << 52), at: leaf)
    try rejects { _ = try display.capture(at: iova, count: 1) }
    try ram.storeWord(readWrite, at: leaf)
    try dart.write(0xC20, 1 << 5)
    try rejects { _ = try display.capture(at: iova, count: 1) }
    try rejects { try dart.write(0x1014, 2) }
}

private func testDARTFaults() throws {
    let ram = try uatMemory()
    let mapper = VPhoneDARTMapper(controller: "dart-dcp", stream: 5, streamCount: 16,
                                  base: physical, size: 0x7_FFFF_0000)
    let dart = try VPhoneDART(controller: mapper.controller, mappers: [mapper])
    let display = try dart.client(stream: 5, ram: ram)
    let iova: UInt64 = 0x8_0200_4000
    let leaf = physical + page * 5 + 8
    let entry = ((physical + page * 8) >> 4) | 0x000F_FF00_0000_0001
    func acknowledge(_ expected: UInt32) throws {
        try check(try dart.read(0x100) == expected && dart.pending)
        try check(try dart.read(0x170) == 0x0200_4000 && dart.read(0x174) == 8)
        try dart.write(0x100, expected)
        try check(try dart.read(0x100) == 0 && !dart.pending)
    }
    try dart.write(0xC00, 1 << 5)
    try dart.write(0x1014, 1)
    try rejects { _ = try display.capture(at: iova, count: 4) }
    try rejects { _ = try display.capture(at: iova + 8, count: 4) }
    try check(try dart.read(0x1C0) == 32)
    try dart.write(0x1C0, 32)
    try check(try dart.read(0x1C0) == 0)
    try acknowledge(0x8050_0001)
    try dart.write(0x1414, UInt32((physical + page * 4) >> 12) | 1)
    try rejects { _ = try display.capture(at: iova, count: 1) }
    try acknowledge(0x8050_0004)
    try ram.storeWord(((physical + page * 5) >> 4) | 1, at: physical + page * 4 + 1025 * 8)
    try rejects { _ = try display.capture(at: iova, count: 1) }
    try acknowledge(0x8050_0008)
    try ram.storeWord(entry | 8, at: leaf)
    try dart.write(0x104, 32)
    try rejects { _ = try display.capture(at: iova, count: 1) }
    try check(!dart.pending)
    try dart.write(0x104, 0)
    try acknowledge(0x8050_0020)
    try ram.storeWord(entry | 4, at: leaf)
    try rejects { _ = try display.destination(at: iova, count: 4) }
    try acknowledge(0x9050_0010)
    try ram.storeWord(entry, at: leaf)
    _ = try display.capture(at: iova, count: 4)
    try check(!dart.pending)
}
private let page: UInt64 = 0x4000

private let uatRW: UInt64 = 0x00E0_0000_0000_0403
private let va: UInt64 = 0x12_3400_4000

func testUATWrite() throws {
    try testBatchDMA()
    let ram = try uatMemory()
    let gpu = VPhoneDMA(ram, .uat(contexts: physical, context: 2))
    let address = va + page - 2
    let output = Data([9, 8, 7, 6])
    let first = try gpu.destination(at: address, count: 4)
    try rejects { try first.commit(output.prefix(3)) }
    try check(try gpu.capture(at: address, count: 4).data == Data([1, 2, 3, 4]))
    try first.commit(output)
    try check(try gpu.capture(at: address, count: 4).data == output)
    try rejects { try first.commit(output) }

    // A page table change, including an ABA sequence, retires older writes.
    let previous = try gpu.destination(at: address, count: 4)
    let leaf = physical + 3 * page + 16
    try ram.storeWord(physical + 7 * page | uatRW, at: leaf)
    try rejects { try previous.commit(Data(repeating: 0, count: 4)) }
    try check(try gpu.capture(at: address, count: 4).data == Data([9, 8, 0, 0]))
    try ram.storeWord(physical + 6 * page | uatRW, at: leaf)
    try rejects { try previous.commit(output) }

    let inFlight = try gpu.destination(at: address, count: 4)
    try ram.store(Data([0xAA]), at: physical + 6 * page + 1)
    try rejects { try inFlight.commit(output) }
    let stale = try gpu.destination(at: address, count: 4)
    ram.invalidate()
    try rejects { try stale.commit(output) }
    try ram.storeWord(physical + 6 * page | uatRW | 0x40, at: leaf)
    try rejects { _ = try gpu.destination(at: address, count: 4) }
    try check(try gpu.capture(at: address, count: 4).data == Data([9, 8, 7, 0xAA]))
    // Two aliases may be read. Ambiguous overlapping targets are rejected.
    try ram.storeWord(physical + 8 * page | uatRW, at: leaf)
    _ = try gpu.capture(at: va, count: 0x4001)
    try rejects { _ = try gpu.destination(at: va, count: 0x4001) }
    for table in 0 ... 3 {
        try ram.storeWord(physical + UInt64(table) * page | uatRW, at: leaf)
        try rejects { _ = try gpu.destination(at: address, count: 4) }
    }
}

private func testBatchDMA() throws {
    let ram = try uatMemory()
    let gpu = VPhoneDMA(ram, .uat(contexts: physical, context: 2))
    func output(_ offset: UInt64) throws -> VPhoneDMA.Destination {
        try gpu.destination(at: va + offset, count: 4)
    }
    let zero = Data(count: 4), ones = Data(repeating: 1, count: 4)
    let first = try output(0), last = try output(page)
    try rejects { try VPhoneDMA.commit([(first, ones), (try output(3), ones)]) }
    try rejects { try VPhoneDMA.commit([(first, ones), (last, Data(count: 7))]) }
    try check(try gpu.capture(at: va, count: 4).data == zero)
    try last.commit(ones)
    try rejects { try VPhoneDMA.commit([(first, ones), (last, zero)]) }
    try check(try gpu.capture(at: va, count: 4).data == zero)
    try VPhoneDMA.commit([(first, ones), (try output(4), ones), (try output(page), zero)])
    try check(try gpu.capture(at: va, count: 8).data == ones + ones)
    try check(try gpu.capture(at: va + page, count: 4).data == zero)
    try rejects { try VPhoneDMA.commit([]) }
}

// Independent, literal table indices for this VA. The adjacent virtual
// pages point to physical pages 8 and 6, in that order.
private func uatMemory() throws -> VPhoneDeviceRAM {
    let ram = try VPhoneDeviceRAM(base: physical, size: 12 * 0x4000)
    try ram.storeWord(physical + page | 1 | (7 << 48), at: physical + 32)
    try ram.storeWord(physical + 2 * page | 3, at: physical + page + 8)
    try ram.storeWord(physical + 3 * page | 3, at: physical + 2 * page + 282 * 8)
    try ram.storeWord(physical + 8 * page | uatRW, at: physical + 3 * page + 8)
    try ram.storeWord(physical + 6 * page | uatRW, at: physical + 3 * page + 16)
    try ram.store(Data([1, 2]), at: physical + 9 * page - 2)
    try ram.store(Data([3, 4]), at: physical + 6 * page)
    return ram
}

func testUATRead() throws {
    let ram = try uatMemory()
    let gpu = VPhoneDMA(ram, .uat(contexts: physical, context: 2))
    let address = va + page - 2
    let snapshot = try gpu.capture(at: address, count: 4)
    try check(snapshot.data == Data([1, 2, 3, 4]))
    try check(snapshot.ranges == [physical + 9 * page - 2 ..< physical + 9 * page,
                                  physical + 6 * page ..< physical + 6 * page + 2])
    try ram.store(Data([5, 6]), at: physical + 6 * page)
    try check(try gpu.capture(at: address, count: 4).data == Data([1, 2, 5, 6]))
    try check(snapshot.data == Data([1, 2, 3, 4]))
    try rejects { _ = try gpu.capture(at: .max, count: 2) }
    try rejects { _ = try gpu.capture(at: va | (1 << 40), count: 1) }
    try rejects { _ = try gpu.capture(at: va, count: 0) }
    try rejects { _ = try gpu.capture(at: va, count: Int.max) }
    try rejects { _ = try VPhoneDMA(ram, .uat(contexts: physical, context: 3)).capture(at: va, count: 1) }
    try rejects { _ = try gpu.capture(at: 0xFFFF_FF92_3400_4000, count: 1) }
    try ram.storeWord(physical + page | 1, at: physical + 40)
    try check(try gpu.capture(at: 0xFFFF_FF92_3400_4000 + page, count: 2).data == Data([5, 6]))
    try ram.storeWord(physical + 6 * page | 3, at: physical + 3 * page + 16)
    try rejects { _ = try gpu.capture(at: address, count: 4) }
    try ram.storeWord(physical + 12 * page | uatRW, at: physical + 3 * page + 16)
    try rejects { _ = try gpu.capture(at: address, count: 4) }
}

func testPhysicalMemory() throws {
    try rejects { _ = try VPhoneDeviceRAM(base: .max - 0x3FFF, size: 0x4000) }
    try rejects { _ = try VPhoneDeviceRAM(base: 1, size: 0x4000) }
    let ram = try VPhoneDeviceRAM(base: physical, size: 0x8000)
    let last = physical + page * 2 - 1
    try ram.store(Data([1, 2, 3, 4]), at: physical + page - 2)
    let before = try ram.copy(at: physical + page - 2, count: 4)
    try check(before == Data([1, 2, 3, 4]))
    try ram.storeWord(0xDDCC_BBAA, at: physical + page - 8)
    try check(try ram.word(at: physical + page - 8) == 0xDDCC_BBAA)
    try check(try ram.copy(at: physical + page - 8, count: 2) == Data([0xAA, 0xBB]))
    try check(before == Data([1, 2, 3, 4]))
    try rejects { try ram.store(Data([9, 8]), at: last) }
    try check(try ram.copy(at: last, count: 1) == Data([0]))
    try rejects { _ = try ram.copy(at: physical - 1, count: 1) }
    try rejects { _ = try ram.copy(at: physical, count: -1) }
    try rejects { _ = try ram.copy(at: .max, count: 8) }
    try rejects { _ = try ram.word(at: physical + 4) }
}
