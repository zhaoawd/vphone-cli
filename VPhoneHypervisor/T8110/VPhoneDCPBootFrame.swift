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
        let trace = memory.trace, board = memory.bus.board
        ram = memory.ram
        let io = trace.displayAddress, target = trace.target
        let bytes = try target.byteCount()
        let page = VPhoneDeviceRAM.pageSize
        guard trace.origin == .synthetic, target.isBGRA, target.address.isMultiple(of: UInt64(page)),
              ram.size == trace.ramSize + VPhoneDCPMemory.scratchSize,
              let mapper = board.dartMappers["mapper-dcp"], let controller = board.devices[mapper.controller]
        else { throw VPhoneT8110Error("Expected a synthetic boot frame with separate DCP storage") }
        layer = try VPhoneDCPBootLayer(address: io, width: UInt32(target.width), height: UInt32(target.height),
                                       dcp: mapper, display: board.dartMappers["mapper-disp0"])
        let first = Int(io >> 14 & 2047)
        guard layer.surface.stride == target.stride, rendered.count == layer.mappedBytes / page,
              first + rendered.count <= 2048 else { throw VPhoneT8110Error("Unexpected boot frame layout") }

        let uat = VPhoneDMA(ram, .uat(contexts: trace.contexts, context: trace.context))
        let disp = try memory.bus.client(mapper: "mapper-disp0", bank: trace.displayBank, ram: ram)
        gpu = try uat.mapping(at: target.address, count: bytes)
        display = try disp.mapping(at: io, count: bytes)
        // Only expose whole, distinct RAM pages below the reserved region.
        // The final DMA range can be shorter than the corresponding page.
        let scratch = ram.base + UInt64(trace.ramSize)
        let root = scratch + UInt64(VPhoneDCPMemory.ipcBytes)
        let leaf = root + UInt64(page)
        guard gpu.ranges == rendered, display.ranges == rendered,
              Set(rendered.map(\.lowerBound)).count == rendered.count,
              rendered.allSatisfy({ $0.lowerBound.isMultiple(of: UInt64(page)) && $0.lowerBound < scratch })
        else { throw VPhoneT8110Error("Boot frame backing differs from UAT or disp0") }
        let padding = layer.mappedBytes - bytes
        if padding > 0, let end = rendered.last?.upperBound,
           try ram.copy(at: end, count: padding).contains(where: { $0 != 0 }) {
            throw VPhoneT8110Error("Nonzero data after boot frame")
        }

        var tables = Data(count: 2 * page)
        tables.putLE(leaf >> 4 | 1, at: Int(io >> 25) * 8)
        for (i, range) in rendered.enumerated() {
            tables.putLE(range.lowerBound >> 4 | 0x000F_FF00_0000_0005, at: page + (first + i) * 8)
        }
        try ram.store(tables, at: root)
        let port = controller.base, stream = UInt64(mapper.stream)
        try memory.bus.write(port + 0x1400 + 4 * stream, size: 4, value: root >> 12 | 1)
        try memory.bus.write(port + 0x1000 + 4 * stream, size: 4, value: 1)
        try memory.bus.write(port + 0xC00, size: 4, value: 1 << stream)
        reader = try memory.bus.client(mapper: "mapper-dcp", bank: 0, ram: ram)
        dcp = try reader.mapping(at: io, count: bytes)
        guard dcp.ranges == rendered else { throw VPhoneT8110Error("DCP translation differs from render target") }
        try validate()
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
        try validate()
        let snapshot = try reader.capture(at: address, count: surface.byteCount())
        guard snapshot.ranges == pages else { throw VPhoneT8110Error("Changed DCP boot frame mapping") }
        return snapshot.data
    }
}
