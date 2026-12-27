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
        let width, height: UInt32
    }

    let setup: VPhoneDCPMemory
    let eventAddress: UInt64
    let memory: VPhoneFrameMemory
    let loop: VPhoneG14Loop?
    var frameCount: Int { loop?.count ?? 1 }
    private let controller: VPhoneASC
    private let render: () throws -> Void
    private let sink: (VPhoneFrameSurface, Data) throws -> Void
    private var service: VPhoneDCPIOMFB?
    private var messages = 0
    private let setupMessages = 2 // shared memory and the A103 canvas query
    private var displayed = 0
    private var swaps = 0
    private(set) var rendered = false

    init(_ memory: VPhoneFrameMemory, loop: VPhoneG14Loop? = nil, render: @escaping () throws -> Void,
         sink: @escaping (VPhoneFrameSurface, Data) throws -> Void) throws {
        if let loop, loop.memory !== memory { throw VPhoneT8110Error("Foreign frame loop") }
        self.loop = loop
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
                 bus.board.aic.base + VPhoneAIC2.maskClear + (irq / 32) * 4, 1 << (irq % 32)]
        eventAddress = setup.descriptor + UInt64(args.count * 8)
        args.append(0x10000 | irq)
        if loop != nil {
            args += [memory.buffers[0].displayAddress, memory.buffers[memory.buffers.count - 1].displayAddress,
                     setup.shared + 0x3FC0 + 12 + UInt64(VPhoneDCPSwap.iovas)]
        }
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

    func submitCompute(_ run: VPhoneAGXDispatch.Run) throws -> VPhoneAGXDispatch.Report {
        guard let loop, !rendered, swaps > 0, swaps < frameCount, service?.idle == true else {
            throw VPhoneT8110Error("Expected a display acknowledgement before the next compute job")
        }
        return try loop.runNextCompute(frame: swaps + 1, run)
    }

    func graphicsCompleted() throws {
        guard !rendered, swaps < frameCount, memory.completion != nil else {
            throw VPhoneT8110Error("Unexpected GFX completion")
        }
        if swaps > 0 { try loop?.observeGuestStores() }
        try loop?.validateDraw(frame: swaps + 1)
        try render()
        try loop?.validateCompletion(frame: swaps + 1)
        rendered = true
        displayed = 0
    }

    func poll() throws {
        if controller.hasDisplayRequest {
            guard rendered, messages < setupMessages + frameCount * 3 else { throw VPhoneT8110Error("Unexpected guest DCP message") }
            if service == nil { service = try VPhoneDCPIOMFB(memory, timing: loop?.timing) }
            // The vCPU can write only the first two RPC pages. Observe CPU
            // stores before the endpoint snapshots a newly submitted request.
            try memory.ram.guestWrite(at: setup.shared, count: 2 * VPhoneDeviceRAM.pageSize)
            try service?.process()
            messages += 1
            if service?.idle == true, messages > setupMessages {
                guard messages == setupMessages + 3 * (swaps + 1), displayed > 0 else {
                    throw VPhoneT8110Error("Missing or stale DCP swap callback")
                }
                swaps += 1
                if swaps < frameCount { rendered = false }
            }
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
        if let loop {
            try loop.observeGuestStores()
            try loop.validateCompletion(frame: frameCount, acknowledged: true)
        }
        let size = try memory.ram.copy(at: setup.shared + 88, count: 8)
        guard size.u32(0) == memory.trace.target.width, size.u32(4) == memory.trace.target.height,
              rendered, messages == setupMessages + frameCount * 3, swaps == frameCount, id == frameCount,
              service?.idle == true, !controller.irqLevels[2],
              displayed == (try memory.trace.target.byteCount()) else { throw VPhoneT8110Error("Incomplete display swap") }
        return Report(irq: setup.irq, id: UInt32(id), bytes: displayed, messages: messages,
                      width: size.u32(0), height: size.u32(4))
    }
}
