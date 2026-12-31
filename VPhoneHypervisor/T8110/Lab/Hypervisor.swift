import Foundation
import Hypervisor

func requireHV(_ status: hv_return_t, _ operation: String) throws {
    guard status == HV_SUCCESS else {
        throw VPhoneT8110Error("\(operation) failed (0x\(String(UInt32(bitPattern: status), radix: 16)))")
    }
}

extension VPhoneD16BootStaging {
    /// Map just the descriptors and their contiguous extents. The unused
    /// prefix of the AP layout can contain other diagnostic guest ranges.
    func withGuestMapping<T>(_ body: () throws -> T) throws -> T {
        let length = VPhoneDeviceRAM.pageSize + dataBytes
        guard descriptorBase >= ram.base, let offset = Int(exactly: descriptorBase - ram.base),
              offset <= ram.size, length <= ram.size - offset else {
            throw VPhoneT8110Error("Staging mapping outside device RAM")
        }
        return try ram.withReadOnlyMapping { bytes in
            let start = UnsafeMutableRawPointer(mutating: bytes.advanced(by: offset))
            try requireHV(hv_vm_map(start, descriptorBase, length, UInt64(HV_MEMORY_READ)), "map firmware data")
            defer { hv_vm_unmap(descriptorBase, length) }
            return try body()
        }
    }
}

/// The whole lifecycle runs synchronously on the vCPU owner thread.
/// No GIC is created. Only the timeout handler may request an asynchronous exit.
struct VPhoneD16Diagnostic {
    struct Handoff: Encodable {
        let bootArgs, ramBase, ramBytes, top, deviceTree, treeBytes: UInt64
    }
    struct TreeCheck: Encodable {
        let properties, bytes, memoryMapOffset: UInt64
    }
    struct ANSRoute: Encodable {
        let index, queueEntries, irq, uartIRQ: UInt64
    }
    struct Startup: Encodable {
        struct ANS: Encodable { let gate, base: UInt64 }
        let ans: ANS
        let nvme: UInt64
    }
    struct FrameRoute: Encodable {
        let graphicsIRQ, displayIRQ: UInt64
    }

    struct Result: Encodable {
        var program = "D16 console diagnostic"
        var console = ""
        var mmio = 0
        var irqCount = 0
        var event: UInt32 = 0
        var timerCount = 0
        var waitExits = 0
        var checkedRegions: [VPhoneD16BootStaging.Region]?
        var checkedBytes: UInt64?
        var handoff: Handoff?
        var treeCheck: TreeCheck?
        var ansRoute: ANSRoute?
        var startup: Startup?
        var readiness: VPhoneANSGuest.Readiness?
        var timing: VPhoneANSGuest.Timing?
        var frameRoute: FrameRoute?
        var comparedTreeBytes: UInt64?
        var storage: VPhoneANSGuest.Report?
        var volume: VPhoneANSVolume.Report?
        var deviceEvents: DeviceEvents?
        var cluster: VPhoneClusterGuest.Report?
        var displayProgrammed = false
        var displaySwap: VPhoneDCPGuest.Report?
        var submittedCompute: [VPhoneAGXDispatch.Report]?
        var computeSubmissions: Int?
        var lastVertexDispatch: VPhoneAGXDispatch.Report?
        var completion: VPhoneG14Completion.Report?
        var graphicsCompletion: [VPhoneG14Completion.Report]?
    }

    private let cpu: hv_vcpu_t
    private let state: UnsafeMutablePointer<hv_vcpu_exit_t>
    private let bus: VPhoneD16Bus
    private let staging: VPhoneD16BootStaging?
    private var result = Result()
    private var batch: VPhoneANSGuest.Batches?

    static func run(_ board: VPhoneD16Board, frame: VPhoneFrameMemory? = nil, staging standalone: VPhoneD16BootStaging? = nil,
                    storage: VPhoneANSGuest? = nil, display: VPhoneDCPGuest? = nil, render: (() throws -> Void)? = nil,
                    compute: VPhoneAGXDispatch.Run? = nil, shortHandoff: Bool = false) throws -> Result {
        guard !shortHandoff || standalone?.handoff != nil,
              standalone == nil || (frame == nil && storage == nil && display == nil && compute == nil)
        else { throw VPhoneT8110Error("Inconsistent standalone staging") }
        let staging = storage?.staging ?? standalone
        if let display, display.memory !== frame { throw VPhoneT8110Error("Foreign DCP memory") }
        let bus = try frame?.bus ?? VPhoneD16Bus(board: board, storageProfile: storage?.mode.storageProfile ?? .management)
        try bus.receive(0x49)
        let size = Int(VPHONE_PAGE_SZ)
        let ipa: UInt64 = 0x7_FFFF_C000
        guard let code = mmap(nil, size, PROT_READ | PROT_WRITE, MAP_ANON | MAP_PRIVATE, -1, 0),
              code != MAP_FAILED, vphone_d16_console_size() <= size else {
            throw VPhoneT8110Error("Could not allocate diagnostic code page")
        }
        defer { munmap(code, size) }
        code.copyMemory(from: vphone_d16_console_code(), byteCount: vphone_d16_console_size())
        var descriptor: UInt64 = 0
        if let frame, frame.trace.graphics != nil {
            var checks = try graphicsChecks(frame)
            if let loop = display?.loop { checks.append(loop.descriptor) }
            else { checks.append(contentsOf: [1, 0, 0, 0, 0, 0, 0, 0]) }
            let offset = vphone_d16_console_size()
            guard checks.count <= size - offset else { throw VPhoneT8110Error("No room for graphics checks") }
            checks.copyBytes(to: code.advanced(by: offset).assumingMemoryBound(to: UInt8.self), count: checks.count)
            descriptor = ipa + UInt64(offset)
        }
        sys_icache_invalidate(code, size)
        try requireHV(hv_vm_create(nil), "hv_vm_create")
        defer { hv_vm_destroy() }
        try requireHV(hv_vm_map(code, ipa, size, UInt64(HV_MEMORY_READ | HV_MEMORY_EXEC)), "hv_vm_map")
        defer { hv_vm_unmap(ipa, size) }
        var cpu: hv_vcpu_t = 0
        var state: UnsafeMutablePointer<hv_vcpu_exit_t>?
        try requireHV(hv_vcpu_create(&cpu, &state, nil), "hv_vcpu_create")
        defer { hv_vcpu_destroy(cpu) }
        guard let state else { throw VPhoneT8110Error("Missing vCPU exit data") }
        var diagnostic = Self(cpu: cpu, state: state, bus: bus, staging: staging)
        try diagnostic.set(HV_REG_X16, descriptor)
        try diagnostic.set(HV_REG_X30, 0)
        try diagnostic.set(HV_REG_X14, 0)
        if let storage {
            let parameters = storage.memory.parameters
            if storage.mode.batchesReads { diagnostic.batch = .init() }
            if let frame {
                guard frame.trace.origin == .synthetic, display?.loop != nil, storage.mode.supportsFrames,
                      frame.ram.base + UInt64(frame.ram.size) == parameters.base else {
                    throw VPhoneT8110Error("Expected disjoint cyclic frame and ANS queue memory")
                }
            }
            try bus.attachANS(ram: storage.memory.dma, image: storage.image, delays: storage.delays ?? .init())
            return try storage.withMapping {
                var report: Result
                if let frame {
                    report = try diagnostic.runFrame(ipa, frame, storage: storage, display: display, render: render, compute: compute)
                } else {
                    try diagnostic.set(HV_REG_X10, 0)
                    try diagnostic.set(HV_REG_X11, 0)
                    try diagnostic.set(HV_REG_X30, parameters.base)
                    report = try diagnostic.execute(ipa, storage: storage)
                    report.program = staging == nil ? "D16 ANS2 read-only diagnostic" : "D16 staging and ANS2 diagnostic"
                }
                if storage.mode.comparesOnCores || storage.mode.checksVolumeOnCores {
                    // Only a completed diagnostic reaches this point. The
                    // original vCPU owner enters a second EL1 test program.
                    let compared: Bool
                    if let volume = storage.volume {
                        compared = report.volume?.partitionBytes == volume.media.partition.count
                    } else {
                        compared = report.comparedTreeBytes == UInt64(storage.image.count)
                    }
                    guard let staging, compared else {
                        throw VPhoneT8110Error("Missing primary ANS comparison")
                    }
                    try requireHV(hv_vm_protect(ipa, size, UInt64(HV_MEMORY_READ)), "retire console code")
                    report.cluster = try VPhoneClusterGuest.compare(board, cpu: cpu, state: state,
                                                                    storage: storage, staging: staging)
                    report.program += " with SMP readback"
                }
                return report
            }
        }
        if let staging {
            return try staging.withGuestMapping {
                try diagnostic.set(HV_REG_X30, staging.descriptorBase)
                try diagnostic.set(HV_REG_X11, UInt64(staging.regions.count - (shortHandoff ? 1 : 0)))
                var report = try diagnostic.execute(ipa)
                report.program = staging.handoff == nil ? "D16 read-only memory diagnostic" : "D16 AP handoff readback"
                return report
            }
        }
        guard let frame else {
            try diagnostic.set(HV_REG_X10, 0)
            return try diagnostic.execute(ipa)
        }
        return try diagnostic.runFrame(ipa, frame, storage: nil, display: display, render: render, compute: compute)
    }

    private func verifyBeforePower(_ storage: VPhoneANSGuest) throws {
        try storage.verifyBeforeSetup()
        guard bus.events == 1, result.mmio == 12,
              bus.lastEvent == (0x10000 | bus.uartIRQ), result.handoff == nil,
              result.ansRoute == nil, result.frameRoute == nil, result.graphicsCompletion == nil,
              String(decoding: bus.console, as: UTF8.self) == "DITT" else {
            throw VPhoneT8110Error("Unexpected failure outside the EL1 DeviceTree walk")
        }
    }

    private func rejectWindow(_ storage: VPhoneANSGuest) throws -> Never {
        try verifyBeforePower(storage)
        let supplied = try get(HV_REG_X18)
        let derived = try get(HV_REG_X9)
        guard let window = storage.mode.wrongWindow, let asc = bus.board.devices["ans"],
              try get(HV_REG_X17) == storage.memory.parameters.base + window.offset,
              derived == (window == .asc ? asc.base : bus.board.storage.nvme.base),
              supplied == (window == .asc ? bus.board.storage.nvme.base : asc.base), supplied != derived else {
            throw VPhoneT8110Error("Unexpected ANS register window mismatch in the EL1 DeviceTree walk")
        }
        throw VPhoneT8110Error("EL1 rejected \(window.rawValue) base 0x\(String(supplied, radix: 16)) " +
                              "in place of 0x\(String(derived, radix: 16))")
    }

    private func rejectRoute(_ hvc: UInt64, _ storage: VPhoneANSGuest, display: VPhoneDCPGuest?) throws -> Never {
        try verifyBeforePower(storage)
        guard let control = storage.routeControl else {
            throw VPhoneT8110Error("Unexpected route failure outside the EL1 DeviceTree walk")
        }
        let parameters = storage.memory.parameters.base
        let descriptor: UInt64
        switch control.role {
        case .storage: descriptor = parameters + 48
        case .graphics: descriptor = parameters + 0x130
        case .display:
            guard let display else { throw VPhoneT8110Error("Missing DCP interrupt descriptor") }
            descriptor = display.routeAddress
        }
        guard try get(HV_REG_X17) == descriptor, try get(HV_REG_X9) == control.irq,
              try get(HV_REG_X11) == control.event, try get(HV_REG_X18) == control.supplied else {
            throw VPhoneT8110Error("Unexpected EL1 interrupt parameters")
        }
        let role = control.role.rawValue
        if control.field == .event {
            if hvc == 5, control.role == .storage {
                throw VPhoneT8110Error("EL1 rejected ANS mailbox event \(control.supplied) in place of completion event \(control.event)")
            }
            guard hvc == 6, control.role != .storage else { throw VPhoneT8110Error("Unexpected event trap") }
            throw VPhoneT8110Error("EL1 rejected \(role) event \(control.supplied) in place of \(control.event)")
        }
        let bank = control.field == .bank
        let derived = try get(HV_REG_X10)
        guard hvc == (bank ? 7 : 8), derived == (bank ? control.bank : control.bit),
              derived != control.supplied else { throw VPhoneT8110Error("Unexpected mask-clear trap") }
        let field = bank ? "bank" : "bit"
        throw VPhoneT8110Error("EL1 rejected \(role) mask-clear \(field) 0x\(String(control.supplied, radix: 16)) " +
                              "in place of 0x\(String(derived, radix: 16)) for IRQ \(control.irq)")
    }

    private mutating func runFrame(_ ipa: UInt64, _ frame: VPhoneFrameMemory, storage: VPhoneANSGuest?,
                                   display: VPhoneDCPGuest?, render: (() throws -> Void)?,
                                   compute: VPhoneAGXDispatch.Run?) throws -> Result {
        guard frame.ram.base == 0x8_0000_0000, frame.stream == 0, frame.trace.contexts % 0x4000 == 0,
              frame.trace.context < 1024 else { throw VPhoneT8110Error("Unsupported D16 diagnostic memory layout") }
        let ttbrAddress = frame.trace.contexts + UInt64(frame.trace.context) * 16
        let ttbr = try frame.ram.word(at: ttbrAddress)
        if let control = storage?.routeControl, control.role == .display {
            guard let display else { throw VPhoneT8110Error("Missing DCP interrupt descriptor") }
            try control.substitute(in: frame.ram, at: display.routeAddress)
        }
        return try frame.ram.withReadOnlyMapping { bytes in
            try requireHV(hv_vm_map(UnsafeMutableRawPointer(mutating: bytes), frame.ram.base, frame.ram.size,
                                    UInt64(HV_MEMORY_READ)), "map replay RAM")
            defer { hv_vm_unmap(frame.ram.base, frame.ram.size) }
            if let display {
                for address in display.loop?.writablePages ?? [] {
                    try requireHV(hv_vm_protect(address, VPhoneDeviceRAM.pageSize,
                                               UInt64(HV_MEMORY_READ | HV_MEMORY_WRITE)), "cyclic queue page")
                }
                try requireHV(hv_vm_protect(display.setup.shared, 2 * VPhoneDeviceRAM.pageSize,
                                             UInt64(HV_MEMORY_READ | HV_MEMORY_WRITE)), "DCP command pages")
                try set(HV_REG_X30, display.setup.descriptor)
            }
            try set(HV_REG_X10, frame.bankBase)
            try set(HV_REG_X11, UInt64(frame.trace.displayTTBR))
            try set(HV_REG_X12, ttbrAddress)
            let submits = frame.trace.submission != nil
            if submits { try configureSubmission(frame) }
            if let storage {
                // ANS reuses the graphics input registers. EL1 reloads this
                // immutable continuation after disabling the controller.
                let inputs = [HV_REG_X10, HV_REG_X11, HV_REG_X12, HV_REG_X14, HV_REG_X15, HV_REG_X16,
                              HV_REG_X21, HV_REG_X22, HV_REG_X23, HV_REG_X24, HV_REG_X25, HV_REG_X26,
                              HV_REG_X27, HV_REG_X28, HV_REG_X29, HV_REG_X30]
                let parameters = storage.memory.parameters
                for (index, register) in inputs.enumerated() {
                    try parameters.storeWord(get(register), at: parameters.base + 0x100 + UInt64(index * 8))
                }
                if let control = storage.routeControl, control.role == .graphics {
                    try control.substitute(in: parameters, at: parameters.base + 0x130)
                }
                try set(HV_REG_X10, 0)
                try set(HV_REG_X11, 0)
                try set(HV_REG_X30, parameters.base)
            }
            var report = try execute(ipa, frame: frame, storage: storage, display: display, render: render, compute: compute)
            report.displaySwap = try display?.finish(id: get(HV_REG_X27))
            guard try get(HV_REG_X13) == ttbr, submits ? report.completion != nil : report.mmio == 16 else {
                throw VPhoneT8110Error("Guest DART initialization failed")
            }
            report.displayProgrammed = true
            if display?.loop != nil { report.program = "D16 cyclic G14 and DCP diagnostic" }
            if storage != nil {
                report.program = staging == nil ? "D16 ANS2, cyclic G14 and DCP diagnostic"
                                                : "D16 staging, ANS2, cyclic G14 and DCP diagnostic"
            }
            return report
        }
    }

    // UAT metadata stays in guest RAM. The AP uses an immutable list of
    // expected physical stamp and event bytes outside the DMA aperture.
    private static func graphicsChecks(_ frame: VPhoneFrameMemory) throws -> Data {
        let work = try frame.inspectGraphics(reservingComputeSlot: true)
        let fw = VPhoneDMA(frame.ram, .uat(contexts: frame.trace.contexts, context: 0))
        var bytes = Data(count: 96)
        for (index, stage) in [work.tiler, work.render].enumerated() {
            let offset = 16 + index * 40
            bytes.putLE((UInt64(0x83) << 48) | UInt64(stage.channel), at: index * 8)
            bytes.putLE(try readback(fw, stage.stamp, 4), at: offset)
            bytes.putLE(try readback(fw, stage.firmwareStamp, 4), at: offset + 8)
            bytes.putLE(UInt64(stage.stampValue), at: offset + 16)
            let event = work.eventMessage + 4 + UInt64(stage.event / 8)
            bytes.putLE(try readback(fw, event, 1), at: offset + 24)
            bytes.putLE(UInt64(1) << (stage.event % 8), at: offset + 32)
        }
        return bytes
    }

    private static func readback(_ fw: VPhoneDMA, _ address: UInt64, _ count: Int) throws -> UInt64 {
        let pages = try fw.mapping(at: address, count: count)
        guard pages.ranges.count == 1 else { throw VPhoneT8110Error("Split GPU readback") }
        return pages.ranges[0].lowerBound
    }

    private func configureSubmission(_ frame: VPhoneFrameMemory) throws {
        guard let source = frame.trace.submission, let graphics = bus.board.devices["gfx-asc"],
              graphics.interrupts.count >= 4 else { throw VPhoneT8110Error("Missing GFX diagnostic inputs") }
        let line = graphics.interrupts[2]
        let job = try frame.inspectSubmission()
        let fw = VPhoneDMA(frame.ram, .uat(contexts: frame.trace.contexts, context: 0))
        try set(HV_REG_X14, graphics.base)
        let gates = try bus.board.powerPath("gfx-asc")
        guard gates.count == 1, let power = gates[0].address else { throw VPhoneT8110Error("Expected one GFX gate") }
        try set(HV_REG_X15, power)
        try set(HV_REG_X21, bus.board.aic.base + VPhoneAIC2.maskClear + UInt64(line / 32) * 4)
        try set(HV_REG_X22, 1 << (line % 32))
        try set(HV_REG_X23, 0x10000 | UInt64(line))
        try set(HV_REG_X24, (0x81 << 48) | source.initData)
        try set(HV_REG_X25, (0x83 << 48) | UInt64(source.channel))
        try set(HV_REG_X26, Self.readback(fw, job.stamp, 4))
        try set(HV_REG_X27, UInt64(job.stampValue))
        try set(HV_REG_X28, Self.readback(fw, job.eventMessage + 4 + UInt64(job.event / 8), 1))
        try set(HV_REG_X29, 1 << (job.event % 8))
    }

    private func set(_ register: hv_reg_t, _ value: UInt64) throws {
        try requireHV(hv_vcpu_set_reg(cpu, register, value), "hv_vcpu_set_reg")
    }

    private func get(_ register: hv_reg_t) throws -> UInt64 {
        var value: UInt64 = 0
        try requireHV(hv_vcpu_get_reg(cpu, register, &value), "hv_vcpu_get_reg")
        return value
    }

    private func system(_ register: hv_sys_reg_t) throws -> UInt64 {
        var value: UInt64 = 0
        try requireHV(hv_vcpu_get_sys_reg(cpu, register, &value), "hv_vcpu_get_sys_reg")
        return value
    }

    // LstageReady writes the single UART marker before the storage
    // program reuses X19...X26. Capture the EL1 values at that exit.
    private mutating func captureHandoff(_ staging: VPhoneD16BootStaging) throws {
        guard let layout = staging.handoff, result.handoff == nil,
              try get(HV_REG_X11) == 0, try get(HV_REG_X13) == staging.dataBytes
        else { throw VPhoneT8110Error("Unexpected AP handoff marker") }
        let read = try Handoff(bootArgs: get(HV_REG_X19), ramBase: get(HV_REG_X20),
                               ramBytes: get(HV_REG_X21), top: get(HV_REG_X22),
                               deviceTree: get(HV_REG_X23), treeBytes: get(HV_REG_X24))
        guard read.bootArgs == layout.bootArgs, read.ramBase == layout.ramBase,
              read.ramBytes == layout.ramBytes, read.top == layout.top,
              read.deviceTree == layout.deviceTree, read.treeBytes == layout.treeBytes,
              try get(HV_REG_X25) == layout.top, try get(HV_REG_X26) == 1
        else { throw VPhoneT8110Error("AP handoff fields differ in EL1") }
        if staging.tree != .none {
            let node = try get(HV_REG_X14), properties = try get(HV_REG_X28), bytes = try get(HV_REG_X29)
            guard try get(HV_REG_X27) == staging.descriptorBase, properties == staging.regions.count + 3,
                  bytes == 24 + staging.regions.count * 16, node.isMultiple(of: 4), node > read.deviceTree,
                  read.treeBytes >= 8, node - read.deviceTree <= read.treeBytes - 8,
                  try get(HV_REG_X15) == read.deviceTree + read.treeBytes
            else { throw VPhoneT8110Error("Incomplete synthetic AP DeviceTree walk") }
            result.treeCheck = TreeCheck(properties: properties, bytes: bytes, memoryMapOffset: node - read.deviceTree)
        }
        result.handoff = read
    }

    private mutating func access(_ syndrome: UInt64, ipa: UInt64, storage: VPhoneANSGuest?) throws {
        // Keep the bus reference separate while mutating the result observers.
        let bus = self.bus
        let access = vphone_mmio_access(syndrome)
        guard access.valid else { throw VPhoneT8110Error("Missing MMIO syndrome") }
        let register = hv_reg_t(rawValue: HV_REG_X0.rawValue + access.reg)
        if access.store {
            let value = try access.reg == 31 ? 0 : get(register)
            if let storage {
                try storage.volume?.native?.prepare(ipa, nvme: bus.board.storage.nvme.base, tag: value, ram: storage.memory.dma)
            }
            try bus.write(ipa, size: access.width, value: value)
            if let storage {
                try storage.volume?.native?.access(ipa, width: access.width, store: true, value: value, bus: bus, ram: storage.memory.dma)
                // Validate the SQ entry before timing can capture an immediate completion.
                try storage.volume?.observe(ipa, store: true, value: value, bus: bus, ram: storage.memory.dma)
                try result.timing?.observe(ipa, store: true, value: value, bus: bus, guest: storage)
                if storage.volume != nil, ipa == bus.board.uart.base + 0x20, access.width == 1 {
                    if value == 0x4E {
                        guard result.volume == nil, bus.events == storage.completionIRQs + 1,
                              bus.lastEvent == 0x10000 | bus.board.storage.irq, try !bus.irq,
                              try !bus.coprocessor(.graphics).running, try !bus.coprocessor(.display).running else {
                            throw VPhoneT8110Error("Unexpected device state at the end of ANS readback")
                        }
                        result.volume = try storage.verifyVolume(get(HV_REG_X13), bytes: system(HV_SYS_REG_TPIDR_EL0))
                        if storage.hasFrame { result.deviceEvents = .init(lastRead: bus.events) }
                    } else if let route = result.frameRoute {
                        try result.deviceEvents?.observe(value, bus, route: route)
                    }
                }
            }
            if let storage, var sample = batch {
                let nvme = bus.board.storage.nvme
                if ipa >= nvme.base, ipa - nvme.base < nvme.size {
                    try storage.observeBatch(offset: ipa - nvme.base, value: value, bus: bus, log: &sample)
                    batch = sample
                }
            }
            if let staging, staging.handoff != nil, ipa == bus.board.uart.base + 0x20,
               access.width == 1, value == 0x4D {
                try captureHandoff(staging)
                if let storage, storage.mode.checksIRQ {
                    try storage.verifyBeforeSetup()
                    let packed = try system(HV_SYS_REG_TPIDR_EL0)
                    let route = ANSRoute(index: packed & 0xFFFF, queueEntries: (packed >> 16) & 0xFFFF,
                                         irq: (packed >> 32) & 0xFFFF, uartIRQ: packed >> 48)
                    guard route.uartIRQ == bus.uartIRQ, bus.events == 1,
                          bus.lastEvent == (0x10000 | bus.uartIRQ), try get(HV_REG_X5) == UInt64(bus.lastEvent) else {
                        throw VPhoneT8110Error("Unexpected UART reference in the EL1 DeviceTree walk")
                    }
                    guard let lines = bus.board.devices["ans"]?.interrupts, route.index == 4,
                          route.index < lines.count, lines[Int(route.index)] == route.irq,
                          route.irq == bus.board.storage.irq, route.queueEntries == bus.board.storage.queueEntries,
                          storage.routeControl == nil, storage.mode.wrongWindow == nil else {
                        throw VPhoneT8110Error("Unexpected ANS interrupt route in the EL1 DeviceTree walk")
                    }
                    result.ansRoute = route
                    if storage.mode.checksStartup {
                        let gate = try get(HV_REG_X1)
                        let parameters = storage.memory.parameters
                        let base = try parameters.word(at: parameters.base + VPhoneANSGuest.Window.asc.offset)
                        let nvme = try parameters.word(at: parameters.base + VPhoneANSGuest.Window.nvme.offset)
                        guard let ans = bus.board.devices["ans"], let id = UInt32(exactly: gate),
                              ans.powerGates == [id], ans.clockGates == [id],
                              base == ans.base, nvme == bus.board.storage.nvme.base else {
                            throw VPhoneT8110Error("Unexpected ANS startup values in the EL1 DeviceTree walk")
                        }
                        result.startup = Startup(ans: .init(gate: gate, base: base), nvme: nvme)
                        if storage.mode.checksReadiness { result.readiness = .init() }
                        if storage.delays != nil { result.timing = .init() }
                    }
                    if storage.hasFrame {
                        let lines = try system(HV_SYS_REG_TPIDR_EL1)
                        let graphics = try VPhoneANSGuest.RouteControl.lines(.graphics, bus.board)
                        let display = try VPhoneANSGuest.RouteControl.lines(.display, bus.board)
                        let routes = FrameRoute(graphicsIRQ: lines & 0xFFFF, displayIRQ: lines >> 16)
                        guard routes.graphicsIRQ == graphics.selected, routes.displayIRQ == display.selected else {
                            throw VPhoneT8110Error("Unexpected EL1 graphics or display route")
                        }
                        result.frameRoute = routes
                    }
                }
            }
        } else {
            var value = try bus.read(ipa, size: access.width)
            if let storage {
                if let native = storage.volume?.native {
                    value = try native.access(ipa, width: access.width, store: false, value: value, bus: bus, ram: storage.memory.dma)
                }
                try result.readiness?.observe(ipa, value: value, bus: bus, guest: storage)
                try result.timing?.observe(ipa, store: false, value: value, bus: bus, guest: storage)
                try storage.volume?.observe(ipa, store: false, value: value, bus: bus, ram: storage.memory.dma)
            }
            if access.reg != 31 { try set(register, vphone_mmio_load_result(access, value)) }
        }
        result.mmio += 1
    }

    private mutating func execute(_ ipa: UInt64, frame: VPhoneFrameMemory? = nil,
                                  storage: VPhoneANSGuest? = nil,
                                  display: VPhoneDCPGuest? = nil, render: (() throws -> Void)? = nil,
                                  compute: VPhoneAGXDispatch.Run? = nil) throws -> Result {
        let bus = self.bus
        let submits = frame?.trace.submission != nil
        let draws = frame?.trace.graphics != nil
        let graphics = try bus.coprocessor(.graphics)
        let expectedIRQ: UInt32
        if let display { expectedIRQ = 0x10000 | display.setup.irq }
        else if let storage { expectedIRQ = 0x10000 | storage.report.irq }
        else { expectedIRQ = submits ? UInt32(truncatingIfNeeded: try get(HV_REG_X23)) : 0x10000 | bus.uartIRQ }
        let control = try system(HV_SYS_REG_SCTLR_EL1)
        try requireHV(hv_vcpu_set_sys_reg(cpu, HV_SYS_REG_SCTLR_EL1, control & ~1), "SCTLR_EL1")
        try requireHV(hv_vcpu_set_vtimer_offset(cpu, 0), "set timer offset")
        try set(HV_REG_PC, ipa)
        try set(HV_REG_CPSR, 0x3C5) // EL1h with exceptions initially masked
        let base = bus.board.aic.base
        try set(HV_REG_X0, bus.board.uart.base)
        try set(HV_REG_X1, base)
        try set(HV_REG_X2, base + VPhoneAIC2.maskClear + UInt64(bus.uartIRQ / 32) * 4)
        try set(HV_REG_X3, 1 << (bus.uartIRQ % 32))
        try set(HV_REG_X4, base + VPhoneAIC2.event)
        try set(HV_REG_X5, 0x10000 | UInt64(bus.uartIRQ))

        let queue = DispatchQueue(label: "vphone.d16.diagnostic.timeout")
        let watchdog = DispatchSource.makeTimerSource(queue: queue)
        let frames = display?.frameCount ?? 1
        let frameCompute = display?.loop?.frameCompute != nil
        let mounting = storage?.volume?.mount != nil
        let milliseconds = mounting ? VPhoneANSMount.timeoutMS : (submits ? 15000 : 3000) + (frames - 1) * 350
        let deadline = DispatchTime.now() + .milliseconds(milliseconds)
        watchdog.schedule(deadline: deadline, repeating: .milliseconds(20))
        watchdog.setEventHandler { [cpu] in
            var id = cpu
            hv_vcpus_exit(&id, 1)
        }
        watchdog.resume()
        defer { watchdog.cancel(); queue.sync {} }

        let mountExits = mounting ? VPhoneANSMount.maxReads * 9 + 1 : 0
        let exitLimit = 1024 + (frames - 1) * 128 + (storage?.volume?.reads ?? 0) * 8 + mountExits
        var initialQueues: VPhoneANSGuest.FirstRead?
        for exits in 0 ..< exitLimit {
            guard DispatchTime.now() < deadline else {
                let console = String(decoding: bus.console, as: UTF8.self)
                throw VPhoneT8110Error("Diagnostic timeout after \(milliseconds) ms, \(exits) VM exits, console \(console)")
            }
            let enabled = try system(HV_SYS_REG_CNTV_CTL_EL0) & 3 == 1
            let expires = try system(HV_SYS_REG_CNTV_CVAL_EL0)
            let timer = enabled && mach_absolute_time() >= expires
            try requireHV(hv_vcpu_set_vtimer_mask(cpu, timer), "mask timer")
            var irq = try bus.irq
            if let native = storage?.volume?.native { irq = try native.interrupt(reference: irq) }
            try requireHV(hv_vcpu_set_pending_interrupt(cpu, HV_INTERRUPT_TYPE_IRQ, irq), "inject IRQ")
            try requireHV(hv_vcpu_set_pending_interrupt(cpu, HV_INTERRUPT_TYPE_FIQ, timer), "inject FIQ")
            try requireHV(hv_vcpu_run(cpu), "hv_vcpu_run")
            switch state.pointee.reason {
            case HV_EXIT_REASON_CANCELED, HV_EXIT_REASON_VTIMER_ACTIVATED: continue
            case HV_EXIT_REASON_EXCEPTION: break
            default: throw VPhoneT8110Error("Unexpected vCPU exit reason")
            }
            let fault = state.pointee.exception
            let syndrome = fault.syndrome
            let pc = try get(HV_REG_PC)
            switch (syndrome >> 26) & 63 {
            case 1: // WFI
                result.waitExits += 1
                let until = try system(HV_SYS_REG_CNTV_CVAL_EL0)
                guard try !bus.irq, try system(HV_SYS_REG_CNTV_CTL_EL0) & 3 == 1 else {
                    throw VPhoneT8110Error("Unexpected wait without timer")
                }
                mach_wait_until(min(until, deadline.rawValue))
            case 0x24:
                if let storage, fault.physical_address == bus.board.storage.nvme.base + 0x2490C ||
                    fault.physical_address == bus.board.storage.nvme.base + 0x24910 {
                    let ram = storage.memory.dma
                    try ram.guestWrite(at: ram.base, count: VPhoneANSMemory.queueBytes)
                }
                try access(syndrome, ipa: fault.physical_address, storage: storage)
                if let storage, storage.mode.reopens, storage.delays == nil, initialQueues == nil,
                   fault.physical_address == bus.board.storage.nvme.base + 0x24910 {
                    initialQueues = try storage.firstRead()
                }
                if graphics.hasSubmission {
                    guard let frame, let compute, submits, result.submittedCompute == nil else {
                        throw VPhoneT8110Error("Unexpected GPU doorbell")
                    }
                    result.submittedCompute = try frame.runCompute(guestSubmitted: true, compute)
                    result.computeSubmissions = 1
                    result.completion = frame.completion
                    if !draws { try display?.graphicsCompleted() }
                } else if graphics.hasComputeDoorbell {
                    guard frameCompute, let display, let compute, let count = result.computeSubmissions,
                          count < frames, result.graphicsCompletion != nil else {
                        throw VPhoneT8110Error("Unexpected repeated compute doorbell")
                    }
                    result.lastVertexDispatch = try display.submitCompute(compute)
                    result.computeSubmissions = count + 1
                    result.completion = display.memory.completion
                    result.graphicsCompletion = nil
                } else if graphics.hasGraphicsPair {
                    guard let frame, draws, result.completion != nil,
                          result.graphicsCompletion == nil || display?.loop != nil else {
                        throw VPhoneT8110Error("Unexpected G14 TA or 3D doorbell")
                    }
                    if let display { try display.graphicsCompleted() } else { try render?() }
                    guard let events = frame.graphicsCompletion, events.count == 2 else {
                        throw VPhoneT8110Error("G14 draw did not complete")
                    }
                    result.graphicsCompletion = events
                }
                try display?.poll()
            case 0x16:
                let hvc = syndrome & 0xFFFF
                if hvc == 15, let volume = storage?.volume, mounting {
                    guard try !bus.irq else { throw VPhoneT8110Error("Pending ANS IRQ at mount checkpoint") }
                    guard try get(HV_REG_X6) == bus.events else { throw VPhoneT8110Error("ANS mount event count mismatch") }
                    let next = try volume.nextMountRead(ordinal: get(HV_REG_X16), crc: get(HV_REG_X13),
                                                        event: bus.events, deadline: deadline)
                    try set(HV_REG_X27, UInt64(next?.block ?? 0))
                    try set(HV_REG_X18, UInt64(next?.count ?? 0))
                    continue
                }
                if hvc == 14 {
                    guard let storage, result.timing != nil, try get(HV_REG_X16) == 0,
                          try get(HV_REG_X6) == bus.events else {
                        throw VPhoneT8110Error("Unexpected ANS masked CQ checkpoint")
                    }
                    let checksum = try get(HV_REG_X13)
                    try result.timing?.pollFirst(checksum, bus, storage)
                    continue
                }
                if hvc == 13 {
                    guard let volume = storage?.volume, let timing = result.timing,
                          timing.rearmed, timing.firstComparedBytes == nil, timing.firstEvent == bus.events,
                          try !bus.irq, try get(HV_REG_X16) == 1 else {
                        throw VPhoneT8110Error("Unexpected ANS GPT checkpoint")
                    }
                    let bytes = try volume.checkHeader(get(HV_REG_X13))
                    result.timing?.firstComparedBytes = bytes
                    continue
                }
                if hvc == 12 {
                    guard let storage, let initialQueues, let timing = result.timing,
                          timing.rearmed, timing.firstComparedBytes == nil, timing.firstEvent == bus.events,
                          try !bus.irq, try get(HV_REG_X16) == initialQueues.blocks else {
                        throw VPhoneT8110Error("Unexpected ANS first read checkpoint")
                    }
                    let bytes = try storage.verifyFirstComparison(
                        cursor: get(HV_REG_X27), checksum: get(HV_REG_X13), blocks: initialQueues.blocks)
                    result.timing?.firstComparedBytes = bytes
                    continue
                }
                if hvc == 10 || hvc == 11 {
                    guard let storage, result.timing != nil, initialQueues == nil else {
                        throw VPhoneT8110Error("Unexpected ANS wait")
                    }
                    initialQueues = try result.timing?.wait(bus, storage, timeout: hvc == 11)
                    continue
                }
                if hvc == 9, let storage, storage.mode.checksStartup, initialQueues == nil {
                    try rejectWindow(storage)
                }
                if (5 ... 8).contains(hvc), let storage, storage.mode.checksIRQ, initialQueues == nil {
                    try rejectRoute(hvc, storage, display: display)
                }
                if syndrome & 0xFFFF == 4, let staging, staging.tree != .none {
                    throw VPhoneT8110Error("Synthetic AP DeviceTree mismatch after \(try get(HV_REG_X28)) properties")
                }
                if syndrome & 0xFFFF == 3, staging?.handoff != nil {
                    throw VPhoneT8110Error("Incomplete synthetic AP handoff at \(try get(HV_REG_X25))")
                }
                if syndrome & 0xFFFF == 2, let storage, let staging,
                   let tree = staging.regions.first(where: { $0.component == "DeviceTree" }) {
                    let cursor = try get(HV_REG_X27)
                    guard cursor >= tree.address + 8, cursor - tree.address <= storage.image.count,
                          cursor.isMultiple(of: 8) else { throw VPhoneT8110Error("Invalid staged comparison cursor") }
                    let offset = Int(cursor - tree.address - 8)
                    try storage.verifyMismatch(at: offset, media: get(HV_REG_X9), staged: get(HV_REG_X19))
                    if storage.mode == .timingRange {
                        guard let initialQueues, let timing = result.timing,
                              timing.rearmed, timing.firstComparedBytes == nil, timing.firstEvent == bus.events,
                              try !bus.irq, offset < initialQueues.blocks * VPhoneNVMMU.page else {
                            throw VPhoneT8110Error("Late ANS first read rejection")
                        }
                        throw VPhoneT8110Error("ANS first read mismatch before queue deletion at byte \(offset)")
                    }
                    throw VPhoneT8110Error("ANS DeviceTree mismatch in word at byte \(offset)")
                }
                result.console = String(decoding: bus.console, as: UTF8.self)
                result.event = bus.lastEvent
                result.irqCount = bus.events
                result.timerCount = try Int(truncatingIfNeeded: get(HV_REG_X7))
                var expected = staging == nil ? "DITT" : "DITTM"
                var irqs = 1
                if let storage { expected += "N"; irqs += storage.completionIRQs }
                if submits { expected += "G"; irqs += 1 }
                for index in 0 ..< frames {
                    if frameCompute && index > 0 { expected += "G"; irqs += 1 }
                    if draws { expected += "R"; irqs += 1 }
                    if display != nil { expected += "P"; irqs += 1 }
                }
                guard !frameCompute || result.computeSubmissions == frames,
                      syndrome & 0xFFFF == 0, result.console == expected,
                      result.event == expectedIRQ, result.irqCount == irqs,
                      try get(HV_REG_X6) == result.irqCount, result.timerCount == 2, try !bus.irq else {
                    let esr = try system(HV_SYS_REG_ESR_EL1)
                    let elr = try system(HV_SYS_REG_ELR_EL1)
                    let far = try system(HV_SYS_REG_FAR_EL1)
                    let diagnostic = "ESR=0x\(String(esr, radix: 16)) ELR=0x\(String(elr, radix: 16)) FAR=0x\(String(far, radix: 16))"
                    throw VPhoneT8110Error("Guest assertion at 0x\(String(pc, radix: 16)), \(diagnostic), \(result)")
                }
                if let staging {
                    let checked = try storage == nil ? get(HV_REG_X13) : system(HV_SYS_REG_TPIDR_EL1)
                    guard checked == staging.dataBytes else {
                        throw VPhoneT8110Error("Incomplete guest memory check")
                    }
                    if let storage, storage.volume == nil {
                        let compared = try system(HV_SYS_REG_TPIDR_EL0)
                        guard compared == storage.image.count else { throw VPhoneT8110Error("Incomplete ANS comparison") }
                        result.comparedTreeBytes = compared
                    } else if storage == nil, try get(HV_REG_X11) != 0 {
                        throw VPhoneT8110Error("Unchecked staging descriptors")
                    }
                    if staging.handoff != nil && result.handoff == nil {
                        throw VPhoneT8110Error("Missing AP handoff marker")
                    }
                    result.checkedRegions = staging.regions
                    result.checkedBytes = checked
                }
                if let storage {
                    if storage.delays != nil {
                        guard let timing = result.timing, timing.rearmed, timing.firstComparedBytes != nil,
                              timing.csts.last == 0 else {
                            throw VPhoneT8110Error("Incomplete timed ANS sequence")
                        }
                    }
                    if storage.mode.checksReadiness, result.readiness?.csts.count != 3 {
                        throw VPhoneT8110Error("Incomplete ANS readiness sequence")
                    }
                    let checksum = try get(frame == nil ? HV_REG_X13 : HV_REG_X2)
                    if storage.volume != nil {
                        guard let volume = result.volume, volume.crc32 == checksum,
                              try system(HV_SYS_REG_TPIDR_EL0) == volume.partitionBytes,
                              !storage.hasFrame || result.deviceEvents?.firstSwap != nil else {
                            throw VPhoneT8110Error("Incomplete ANS volume handoff")
                        }
                    } else {
                        result.storage = try storage.verify(checksum, initial: initialQueues, batch: batch)
                    }
                }
                return result
            default:
                throw VPhoneT8110Error("Exception 0x\(String(syndrome, radix: 16)) at 0x\(String(pc, radix: 16))")
            }
            try set(HV_REG_PC, pc + 4)
        }
        let console = String(decoding: bus.console, as: UTF8.self)
        throw VPhoneT8110Error("Diagnostic reached \(exitLimit) VM exits, console \(console)")
    }
}
