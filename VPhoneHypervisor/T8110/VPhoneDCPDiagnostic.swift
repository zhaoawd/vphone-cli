import Foundation

/// AP side of the reference swap experiment. The surface address is in
/// disp0's DART, independent of both the UAT address and DCP IPC mapping.
struct VPhoneDCPMemory {
    static let ipcBytes = VPhoneDCPIOMFB.sharedSize + 3 * VPhoneDeviceRAM.pageSize
    // Keep two additional DART pages for the isolated boot display
    // after the synthetic AP releases its IPC and descriptor pages.
    static let scratchSize = ipcBytes + 2 * VPhoneDeviceRAM.pageSize
    let descriptor: UInt64
    let registers: [(UInt64, UInt64)]
    let irq: UInt32
    let shared: UInt64
    let iova: UInt64

    init(_ memory: VPhoneFrameMemory) throws {
        let bus = memory.bus, ram = memory.ram
        let page = UInt64(VPhoneDeviceRAM.pageSize)
        guard memory.trace.origin == .synthetic, ram.size == memory.trace.ramSize + Self.scratchSize,
              let dcp = bus.board.devices["dcp"], dcp.interrupts.count >= 4,
              let mapper = bus.board.dartMappers["mapper-dcp"],
              let dart = bus.board.devices[mapper.controller], mapper.base.isMultiple(of: 1 << 25)
        else { throw VPhoneT8110Error("Expected a separate DCP diagnostic region and mapper") }
        irq = dcp.interrupts[2]
        descriptor = ram.base + UInt64(memory.trace.ramSize)
        let root = descriptor + page
        let leaf = root + page
        shared = leaf + page
        iova = mapper.base
        try ram.storeWord((leaf >> 4) | 1, at: root + ((iova >> 25) & 2047) * 8)
        for index in 0 ..< UInt64(VPhoneDCPIOMFB.sharedSize) / page {
            try ram.storeWord(((shared + index * page) >> 4) | 0x000F_FF00_0000_0001, at: leaf + index * 8)
        }
        let stream = UInt64(mapper.stream)
        registers = [(dart.base + 0x1400 + 4 * stream, (root >> 12) | 1),
                     (dart.base + 0x1000 + 4 * stream, 1), (dart.base + 0xC00, 1 << stream)]
    }
}

struct VPhoneDCPDiagnostic {
    let ap: VPhoneRTKitDiagnostic
    let memory: VPhoneFrameMemory
    let endpoint: VPhoneDCPIOMFB
    let setup: VPhoneDCPMemory
    var irq: UInt32 { setup.irq }
    var shared: UInt64 { setup.shared }
    var iova: UInt64 { setup.iova }

    init(_ memory: VPhoneFrameMemory, timing: VPhoneDCPAFK.Timing? = nil) throws {
        self.memory = memory
        let bus = memory.bus
        setup = try VPhoneDCPMemory(memory)
        for (address, value) in setup.registers { try bus.write(address, size: 4, value: value) }
        ap = try VPhoneRTKitDiagnostic(bus, .display)
        _ = try ap.start()
        endpoint = try VPhoneDCPIOMFB(memory, timing: timing)
        try bus.write(bus.board.aic.base + 0x14, size: 4, value: 1)
    }

    func transfer(_ value: UInt64) throws {
        try ap.send(value, endpoint: 0x37)
        try endpoint.process()
    }

    private func expect(_ value: UInt64) throws {
        let bus = memory.bus, aic = bus.board.aic.base
        try bus.write(aic + VPhoneAIC2.maskClear + UInt64(irq / 32) * 4, size: 4, value: 1 << (irq % 32))
        guard try bus.irq, try bus.read(aic + VPhoneAIC2.event, size: 4) == 0x10000 | UInt64(irq),
              try ap.receive() == .init(endpoint: 0x37, data: value) else {
            throw VPhoneT8110Error("Unexpected DCP response or interrupt")
        }
    }

    func connect() throws {
        try transfer((iova << 16) | 0x40)
        try expect(1)
    }

    private func call(_ packet: VPhoneDCPPacket) throws -> Data {
        // Place the largest request across a DART page boundary.
        let offset: UInt64 = 0x3FC0
        let start = shared + offset
        var data = packet.data
        data.replaceSubrange(data.count - packet.outputBytes ..< data.count, with: repeatElement(0xA5, count: packet.outputBytes))
        try memory.ram.store(data, at: start)
        try transfer(UInt64(data.count) << 32 | offset << 16 | 0x202)
        try expect(0x242)
        return try memory.ram.copy(at: start + UInt64(data.count - packet.outputBytes), count: packet.outputBytes)
    }

    func begin() throws -> UInt32 {
        let response = try call(VPhoneDCPPacket("A406", input: Data(count: 16), outputBytes: 8))
        guard response.u32(4) == 0, response.u32(0) != 0 else { throw VPhoneT8110Error("Failed A406 reply") }
        return response.u32(0)
    }

    func submit(_ id: UInt32) throws {
        var shape = memory.trace.target
        shape.address = memory.trace.displayAddress
        let request = try Self.submitBody(shape, swap: id, surface: 77)
        let response = try call(VPhoneDCPPacket("A407", input: request, outputBytes: 12))
        guard response.u32(5) == 0 else { throw VPhoneT8110Error("Failed A407 reply") }
    }

    func complete(_ id: UInt32, _ sink: (VPhoneFrameSurface, Data) throws -> Void) throws {
        try endpoint.present(sink)
        try expect(UInt64(1763) << 32 | 0x302)
        let callback = try VPhoneDCPPacket(memory.ram.copy(at: shared + 0x40000, count: 1763))
        guard callback.tag == "D589", callback.input.count == 1751, callback.outputBytes == 0,
              callback.input.u32(0) == id else { throw VPhoneT8110Error("DCP swap callback mismatch") }
        try transfer(0x342)
    }

    static func submitBody(_ frame: VPhoneFrameSurface, swap: UInt32, surface: UInt32) throws -> Data {
        let length = UInt32(try frame.byteCount())
        guard frame.isBGRA, swap != 0, surface != 0 else { throw VPhoneT8110Error("Invalid diagnostic scanout") }
        let width = UInt32(frame.width), height = UInt32(frame.height), pitch = UInt32(frame.stride)
        var body = Data(count: VPhoneDCPSwap.size)
        body.putLE(swap, at: 152)
        body.putLE(surface, at: 156)
        for rect in [172, 268] {
            body.putLE(width, at: rect + 8)
            body.putLE(height, at: rect + 12)
        }
        body.putLE(UInt32(1), at: 332)
        body.putLE(UInt32(1), at: 336)
        let base = VPhoneDCPSwap.swapBytes
        body[base + 2] = 1
        body.putLE(UInt32(1), at: base + 3)
        body.putLE(UInt32(1), at: base + 7)
        body.replaceSubrange(base + 11 ..< base + 15, with: "ARGB".utf8)
        body[base + 19] = 13
        body.putLE(pitch, at: base + 21)
        body.putLE(UInt16(1), at: base + 25)
        body[base + 27] = 1
        body[base + 28] = 1
        body.putLE(width, at: base + 33)
        body.putLE(height, at: base + 37)
        body.putLE(length, at: base + 41)
        body.putLE(surface, at: base + 53)
        for flag in [81, 329, 493] { body.putLE(UInt64(1), at: base + flag) }
        let plane = base + 89
        body.putLE(width, at: plane)
        body.putLE(height, at: plane + 4)
        body.putLE(pitch, at: plane + 16)
        body.putLE(length, at: plane + 20)
        body.putLE(UInt16(1), at: plane + 24)
        body[plane + 26] = 1
        body[plane + 27] = 1
        body.putLE(frame.address, at: VPhoneDCPSwap.iovas)
        for absent in [2, 3, 4, 5, 6, 7, 8, 9, 10, 12, 13] { body[VPhoneDCPSwap.nulls + absent] = 1 }
        return body
    }
}
