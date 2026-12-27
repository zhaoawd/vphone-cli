import Foundation

/// One completed synthetic target shared by UAT, disp0 and the isolated
/// boot display experiment. The DCP gets a separate read-only DART table.
struct VPhoneDCPBootFrame {
    let layer: VPhoneDCPBootLayer
    let ram: VPhoneDeviceRAM
    private let gpu, display, dcp: VPhoneDMA.Mapping
    private let reader: VPhoneDMA
    var pages: [Range<UInt64>] { dcp.ranges }

    init(_ memory: VPhoneFrameMemory, rendered: [Range<UInt64>]) throws {
        self = try Self.bind(memory, buffers: [(0, rendered)])[0]
    }

    private init(_ ram: VPhoneDeviceRAM, layer: VPhoneDCPBootLayer, gpu: VPhoneDMA.Mapping,
                 display: VPhoneDMA.Mapping, reader: VPhoneDMA) throws {
        self.layer = layer
        self.ram = ram
        self.gpu = gpu
        self.display = display
        self.reader = reader
        dcp = try reader.mapping(at: layer.surface.address, count: layer.surface.byteCount())
        guard dcp.ranges == gpu.ranges else { throw VPhoneT8110Error("DCP translation differs from render target") }
        try validate()
    }

    /// Install both translations in one DART generation. Keep submission
    /// order even if the most recent frame used the lower address.
    static func bind(_ memory: VPhoneFrameMemory, buffers: [(index: Int, pages: [Range<UInt64>])]) throws -> [Self] {
        let trace = memory.trace, board = memory.bus.board, ram = memory.ram
        let page = VPhoneDeviceRAM.pageSize
        guard trace.origin == .synthetic, (1 ... 2).contains(buffers.count),
              ram.size == trace.ramSize + VPhoneDCPMemory.scratchSize,
              let mapper = board.dartMappers["mapper-dcp"], let controller = board.devices[mapper.controller]
        else { throw VPhoneT8110Error("Expected synthetic boot frames with separate DCP storage") }
        let uat = VPhoneDMA(ram, .uat(contexts: trace.contexts, context: trace.context))
        let disp = try memory.bus.client(mapper: "mapper-disp0", bank: trace.displayBank, ram: ram)
        let scratch = ram.base + UInt64(trace.ramSize)
        let root = scratch + UInt64(VPhoneDCPMemory.ipcBytes)
        let leaf = root + UInt64(page)
        var tables = Data(count: 2 * page)
        var used = Set<UInt64>()
        var checked = [(VPhoneDCPBootLayer, VPhoneDMA.Mapping, VPhoneDMA.Mapping)]()
        let directory = trace.displayAddress >> 25
        guard directory < 2048 else { throw VPhoneT8110Error("Invalid DCP DART directory") }
        tables.putLE(leaf >> 4 | 1, at: Int(directory) * 8)
        for (index, rendered) in buffers {
            guard memory.buffers.indices.contains(index) else { throw VPhoneT8110Error("Missing boot buffer") }
            let output = memory.buffers[index], target = output.target, io = output.displayAddress
            let bytes = try target.byteCount()
            let layer = try VPhoneDCPBootLayer(address: io, width: UInt32(target.width), height: UInt32(target.height),
                                               dcp: mapper, display: board.dartMappers["mapper-disp0"])
            let first = Int(io >> 14 & 2047)
            guard target.isBGRA, target.address.isMultiple(of: UInt64(page)), io >> 25 == directory,
                  layer.surface.stride == target.stride, rendered.count == layer.mappedBytes / page,
                  first + rendered.count <= 2048 else { throw VPhoneT8110Error("Unexpected boot frame layout") }
            let gpu = try uat.mapping(at: target.address, count: bytes)
            let display = try disp.mapping(at: io, count: bytes)
            guard gpu.ranges == rendered, display.ranges == rendered else {
                throw VPhoneT8110Error("Boot frame backing differs from UAT or disp0")
            }
            // DCP sees whole pages, including the unused tail on the last page.
            let padding = layer.mappedBytes - bytes
            if padding > 0, let end = rendered.last?.upperBound,
               try ram.copy(at: end, count: padding).contains(where: { $0 != 0 }) {
                throw VPhoneT8110Error("Nonzero data after boot frame")
            }
            for (i, range) in rendered.enumerated() {
                let offset = page + (first + i) * 8
                guard range.lowerBound.isMultiple(of: UInt64(page)), range.lowerBound < scratch,
                      used.insert(range.lowerBound).inserted, tables.u64(offset) == 0 else {
                    throw VPhoneT8110Error("Invalid or overlapping boot frame pages")
                }
                tables.putLE(range.lowerBound >> 4 | 0x000F_FF00_0000_0005, at: offset)
            }
            checked.append((layer, gpu, display))
        }
        try ram.store(tables, at: root)
        let port = controller.base, stream = UInt64(mapper.stream)
        try memory.bus.write(port + 0x1400 + 4 * stream, size: 4, value: root >> 12 | 1)
        try memory.bus.write(port + 0x1000 + 4 * stream, size: 4, value: 1)
        try memory.bus.write(port + 0xC00, size: 4, value: 1 << stream)
        let reader = try memory.bus.client(mapper: "mapper-dcp", bank: 0, ram: ram)
        return try checked.map { try Self(ram, layer: $0.0, gpu: $0.1, display: $0.2, reader: reader) }
    }

    func validate() throws {
        try gpu.validate()
        try display.validate()
        try dcp.validate()
    }

    // A host replay can update a retired render target through UAT.
    // Reacquire all three snapshots without rebuilding any page table.
    fileprivate func redraw(_ data: Data, in memory: VPhoneFrameMemory, buffer: Int) throws -> Self {
        guard memory.ram === ram, memory.buffers.indices.contains(buffer),
              memory.buffers[buffer].displayAddress == layer.surface.address,
              data.count == (try layer.surface.byteCount()) else { throw VPhoneT8110Error("Invalid boot redraw") }
        try validate()
        let trace = memory.trace
        let uat = VPhoneDMA(ram, .uat(contexts: trace.contexts, context: trace.context))
        let disp = try memory.bus.client(mapper: "mapper-disp0", bank: trace.displayBank, ram: ram)
        let target = memory.buffers[buffer].target.address
        let output = try uat.destination(at: target, count: data.count)
        guard output.ranges == pages else { throw VPhoneT8110Error("Boot render target changed") }
        try output.commit(data)
        let updated = try Self(ram, layer: layer, gpu: uat.mapping(at: target, count: data.count),
                               display: disp.mapping(at: layer.surface.address, count: data.count), reader: reader)
        guard updated.pages == pages, updated.display.ranges == pages, try updated.readSubmitted() == data else {
            throw VPhoneT8110Error("DCP redraw readback failed")
        }
        return updated
    }

    // Host readback from the addresses reconstructed from firmware writes.
    func read(_ plane: VPhoneDCPPlane) throws -> Data {
        let surface = layer.surface
        guard plane.complete, let address = plane.firstAddress, plane.secondAddress == address,
              address == surface.address, plane.width == UInt32(surface.width), plane.height == UInt32(surface.height),
              plane.stride == UInt32(surface.stride) else { throw VPhoneT8110Error("DCP plane does not match boot frame") }
        return try readSubmitted()
    }

    // A submitted address can be checked independently of the active plane.
    func readSubmitted() throws -> Data {
        try validate()
        let surface = layer.surface
        let snapshot = try reader.capture(at: surface.address, count: surface.byteCount())
        guard snapshot.ranges == pages else { throw VPhoneT8110Error("Changed DCP boot frame mapping") }
        return snapshot.data
    }
}

/// Serial redraws at idle boundaries in the isolated DCP VM. The two
/// render mappings stay in place. The previous plane is checked before
/// rendering into the other slot, and the last one at the final WFI.
final class VPhoneDCPBootCycle {
    /// Only the eight-swap replay redraws a retired target on the host.
    /// Credit the measured time up to the same per-swap allowance as
    /// the live diagnostic. Firmware-only cycles keep their wall limit.
    struct HostTiming: Encodable {
        static let millisecondsPerSwap = 350
        let limitMilliseconds: Int
        let layerAllowanceNanoseconds: UInt64
        let waitAllowanceNanoseconds: UInt64
        private(set) var elapsedNanoseconds: UInt64 = 0
        private(set) var threadNanoseconds: UInt64 = 0
        private(set) var vcpuNanoseconds: UInt64 = 0
        private(set) var runs = 0
        private(set) var totalLayerNanoseconds: UInt64 = 0
        private(set) var creditedNanoseconds: UInt64 = 0
        private(set) var waitCreditNanoseconds: UInt64 = 0
        private(set) var layerNanoseconds = [UInt64]()

        init(limitMilliseconds: Int, redraw: Bool, replay: Bool = false) {
            self.limitMilliseconds = limitMilliseconds
            layerAllowanceNanoseconds = redraw ? UInt64(Self.millisecondsPerSwap) * 1_000_000 : 0
            waitAllowanceNanoseconds = replay ? UInt64(limitMilliseconds) * 1_000_000 : 0
        }

        private var baseNanoseconds: UInt64 { UInt64(limitMilliseconds) * 1_000_000 + creditedNanoseconds }

        // Reserve the bounded wait up front. A thread can lose the CPU
        // between samples. Validate the actual credit before accepting a
        // replay, even if its timer has not yet fired.
        var deadlineNanoseconds: UInt64 { baseNanoseconds + waitAllowanceNanoseconds }
        var withinBudget: Bool { elapsedNanoseconds < baseNanoseconds + waitCreditNanoseconds }

        mutating func finish(elapsed: UInt64, thread: UInt64, vcpu: UInt64, runs: Int) {
            elapsedNanoseconds = elapsed
            threadNanoseconds = thread
            vcpuNanoseconds = vcpu
            self.runs = runs
            waitCreditNanoseconds = 0
            // Subtract all layer time, including any excess over the
            // redraw allowance. The CPU counters may overlap, so counting
            // both conservatively reduces the available credit.
            guard elapsed >= baseNanoseconds, elapsed < deadlineNanoseconds, thread < elapsed,
                  vcpu < elapsed - thread, totalLayerNanoseconds < elapsed - thread - vcpu else { return }
            waitCreditNanoseconds = min(waitAllowanceNanoseconds, elapsed - thread - vcpu - totalLayerNanoseconds)
        }

        func beginLayer(at elapsed: UInt64) throws -> UInt64 {
            guard layerNanoseconds.count < VPhoneDCPAFK.swapLimit, elapsed < deadlineNanoseconds else {
                throw VPhoneT8110Error("DCP cycle exceeded its deadline or layer limit before redraw")
            }
            return deadlineNanoseconds + layerAllowanceNanoseconds
        }

        mutating func recordLayer(_ duration: UInt64) throws {
            guard layerNanoseconds.count < VPhoneDCPAFK.swapLimit, duration <= .max - totalLayerNanoseconds else {
                throw VPhoneT8110Error("Invalid DCP layer observation")
            }
            layerNanoseconds.append(duration)
            totalLayerNanoseconds += duration
            creditedNanoseconds += min(duration, layerAllowanceNanoseconds)
        }
    }

    private let memory: VPhoneFrameMemory
    private let first: Int
    let series: VPhoneDCPAFK.Series
    private var frames: [VPhoneDCPBootFrame]
    private var active: Data?
    private var rendering = false
    private(set) var submitted = 0
    private(set) var checked = 0

    init(_ memory: VPhoneFrameMemory, frames: [VPhoneDCPBootFrame], first: Int,
         series: VPhoneDCPAFK.Series = .cycle) throws {
        guard memory.buffers.count == 2, memory.buffers.indices.contains(first), frames.count == 2 else {
            throw VPhoneT8110Error("Missing boot buffer pair")
        }
        for (i, frame) in frames.enumerated() {
            guard frame.ram === memory.ram,
                  frame.layer.surface.address == memory.buffers[(first + i) % 2].displayAddress else {
                throw VPhoneT8110Error("Wrong boot buffer order or owner")
            }
            try frame.validate()
        }
        self.memory = memory
        self.frames = frames
        self.first = first
        self.series = series
    }

    private func verify(_ plane: VPhoneDCPPlane?) throws {
        if submitted == 0 {
            guard plane == nil else { throw VPhoneT8110Error("Unexpected initial plane") }
            return
        }
        guard let plane, plane.writes == (submitted == 1 ? 35 : 34),
              let active, try frames[(submitted - 1) % 2].read(plane) == active else {
            throw VPhoneT8110Error("Active DCP plane differs from frame \(submitted)")
        }
    }

    func submit(_ index: Int, buffer: Int, pages: [Range<UInt64>], expected: Data? = nil, previous: VPhoneDCPPlane?,
                render: () throws -> Data) throws -> VPhoneDCPBootFrame {
        let slot = submitted % 2
        guard !rendering, index == submitted, submitted < series.rawValue, buffer == (first + slot) % 2,
              frames[slot].pages == pages else {
            throw VPhoneT8110Error("Invalid boot frame order or extent")
        }
        if let expected, expected.count != (try frames[slot].layer.surface.byteCount()) {
            throw VPhoneT8110Error("Invalid captured frame extent")
        }
        try verify(previous)
        try frames[slot].validate()
        rendering = true
        defer { rendering = false }
        let bytes = try render()
        if let expected, bytes != expected { throw VPhoneT8110Error("Boot render differs from captured frame \(index + 1)") }
        try frames[1 - slot].validate()
        let frame = try frames[slot].redraw(bytes, in: memory, buffer: buffer)
        try frames[1 - slot].validate()
        frames[slot] = frame
        active = bytes
        checked = submitted
        submitted += 1
        return frame
    }

    func finish(_ last: VPhoneDCPPlane) throws {
        guard !rendering, submitted == series.rawValue, checked + 1 == submitted else {
            throw VPhoneT8110Error("Incomplete boot frame sequence")
        }
        try verify(last)
        try frames[submitted % 2].validate()
        checked = submitted
    }
}
