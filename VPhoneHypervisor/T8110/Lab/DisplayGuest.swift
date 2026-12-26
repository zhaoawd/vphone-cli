import Foundation

/// The AP program owns the DCP request headers and reads the callback. The
/// host supplies one single-plane descriptor, PMGR/DART registers and tables.
final class VPhoneDCPGuest {
    struct Report: Encodable {
        let profile = "asahi-14.7"
        let irq: UInt32
        let id: UInt32
        let bytes: Int
        let messages: Int
    }

    let setup: VPhoneDCPMemory
    let memory: VPhoneFrameMemory
    private let controller: VPhoneASC
    private let render: () throws -> Void
    private let sink: (VPhoneFrameSurface, Data) throws -> Void
    private var service: VPhoneDCPIOMFB?
    private var messages = 0
    private var displayed = 0
    private(set) var rendered = false

    init(_ memory: VPhoneFrameMemory, render: @escaping () throws -> Void,
         sink: @escaping (VPhoneFrameSurface, Data) throws -> Void) throws {
        self.memory = memory
        self.render = render
        self.sink = sink
        setup = try VPhoneDCPMemory(memory)
        let bus = memory.bus
        controller = try bus.coprocessor(.display)
        let power = try bus.board.powerPath("dcp").compactMap(\.address)
        guard memory.trace.submission != nil, power.count == 4, let device = bus.board.devices["dcp"] else {
            throw VPhoneT8110Error("Guest presentation requires the D16 DCP path and one GFX submission")
        }
        let irq = UInt64(setup.irq)
        var args = power
        for (address, value) in setup.registers { args += [address, value] }
        args += [device.base, setup.shared, (setup.iova << 16) | 0x40,
                 bus.board.aic.base + VPhoneAIC2.maskClear + (irq / 32) * 4, 1 << (irq % 32), 0x10000 | irq]
        for (index, value) in args.enumerated() {
            try memory.ram.storeWord(value, at: setup.descriptor + UInt64(index * 8))
        }
        var shape = memory.trace.target
        shape.address = memory.trace.displayAddress
        let input = try VPhoneDCPDiagnostic.submitBody(shape, swap: .max, surface: 77)
        try memory.ram.store(input, at: setup.shared + 0x3FC0 + 12)
        try memory.ram.store(Data(repeating: 0xA5, count: 8), at: setup.shared + 28)
        try memory.ram.store(Data(repeating: 0xA5, count: 12), at: setup.shared + 0x3FC0 + 7012)
    }

    func graphicsCompleted() throws {
        guard !rendered, memory.completion != nil else { throw VPhoneT8110Error("Unexpected GFX completion") }
        try render()
        rendered = true
    }

    func poll() throws {
        if controller.hasDisplayRequest {
            guard rendered, messages < 4 else { throw VPhoneT8110Error("Unexpected guest DCP message") }
            if service == nil { service = try VPhoneDCPIOMFB(memory) }
            // The vCPU can write only the first two RPC pages. Observe CPU
            // stores before the endpoint snapshots a newly submitted request.
            try memory.ram.guestWrite(at: setup.shared, count: 2 * VPhoneDeviceRAM.pageSize)
            try service?.process()
            messages += 1
        }
        if let service, service.hasQueuedSwap, !controller.irqLevels[2] {
            guard displayed == 0 else { throw VPhoneT8110Error("Duplicate guest presentation") }
            try service.present { shape, bytes in
                try sink(shape, bytes)
                displayed = bytes.count
            }
        }
    }

    func finish(id: UInt64) throws -> Report {
        guard rendered, messages == 4, id == 1, service?.idle == true, !controller.irqLevels[2],
              displayed == (try memory.trace.target.byteCount()) else { throw VPhoneT8110Error("Incomplete display swap") }
        return Report(irq: setup.irq, id: UInt32(id), bytes: displayed, messages: messages)
    }
}
