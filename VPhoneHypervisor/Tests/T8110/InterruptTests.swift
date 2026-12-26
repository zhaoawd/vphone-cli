import Foundation

func testSamsungUART() throws {
    var uart = VPhoneSamsungUART()
    try check(try uart.read(0x10) == 6)
    try uart.receive(0x49)
    try check(!uart.pending)
    try uart.write(4, 0x1001)
    try check(uart.pending)
    try check(try uart.read(0x10) == 0x17)
    try check(try uart.read(0x18) == 1)
    try check(try uart.read(0x24) == 0x49)
    try check(uart.pending)
    try uart.write(0x10, 0x10)
    try check(!uart.pending)
    try uart.write(0x20, 0x1234)
    try check(uart.transmitted == [0x34])
    for byte: UInt8 in 0 ..< 16 { try uart.receive(byte) }
    try rejects { try uart.receive(0) }
    try check(try uart.read(0x18) == 1 << 8)
    try uart.write(8, 3)
    try check(try uart.read(0x18) == 0)
    try rejects { try uart.write(0x24, 1) }
    try rejects { _ = try uart.read(0x40) }
}

func testAIC() throws {
    var aic = VPhoneAIC2()
    // AIC2 profile used for the bring-up program. IRQ 639 is uart0 on D16AP.
    let bit: UInt32 = 1 << 31
    let set: UInt64 = 0x304C
    let mask: UInt64 = 0x314C
    let event: UInt64 = 0x4000
    try check(try aic.read(4) == 896)
    try check(try aic.read(12) & 0xFFFF == 1024)
    try aic.setLine(639, high: true)
    try check(try aic.read(0x324C) == bit)
    try check(!aic.pending)
    try aic.write(mask + 0x80, bit)
    try check(!aic.pending)
    try aic.write(0x14, 1)
    try check(aic.pending)
    try check(try aic.read(event) == 0x1_027F)
    try check(!aic.pending)
    try check(try aic.read(mask) & bit == bit)
    try check(try aic.read(event) == 0)
    try aic.write(mask + 0x80, bit)
    try check(aic.pending)
    try aic.write(set, bit)
    try aic.setLine(639, high: false)
    try check(aic.pending)
    try aic.write(set + 0x80, bit)
    try check(!aic.pending)
    try aic.write(set, bit)
    try aic.write(0x3000, 4)
    try aic.write(0x3180, 4)
    try check(try aic.read(event) == 0x1_0002)
    try check(try aic.read(event) == 0x1_027F)
    try aic.write(0x10, 1)
    try check(try aic.read(set) == 0)
    try check(try aic.read(mask) == .max)
    try check(try aic.read(0x14) == 0)
    try check(!aic.pending)
    try rejects { try aic.setLine(896, high: true) }
    try rejects { _ = try aic.read(3) }
    try rejects { try aic.write(event, 0) }
    try rejects { try aic.write(0x324C, bit) }
}
