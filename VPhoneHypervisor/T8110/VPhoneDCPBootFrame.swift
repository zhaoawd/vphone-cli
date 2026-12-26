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
