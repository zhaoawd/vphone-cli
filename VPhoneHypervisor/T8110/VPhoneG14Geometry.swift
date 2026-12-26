import Foundation

extension VPhoneFrameTrace {
    /// Place a synthetic VDM stream and two compiled G14P shader bodies
    /// in a previously unused UAT page. The intermediate has no backing
    /// page and is consumed only by the compositor in this frame.
    func withGeometry(_ program: VPhoneAGXRenderProgram) throws -> Self {
        guard origin == .synthetic, ramBase == 0x8_0000_0000, geometry == nil,
              let index = regions.firstIndex(where: { $0.address == contexts }),
              contexts == ramBase, regions[index].data.count == 6 * 0x4000, context == 2 else {
            throw VPhoneT8110Error("Expected an unmodified diagnostic template")
        }
        let gpu: UInt64 = 0xDC_0000
        let vertexCount = 9
        let target = VPhoneFrameSurface(address: 0xE0_0000, width: 256, height: 128, stride: 1024)
        var page = Data(count: 0x4000)
        func write<T: FixedWidthInteger>(_ offset: Int, _ value: T) {
            page.withUnsafeMutableBytes { $0.storeBytes(of: value.littleEndian, toByteOffset: offset, as: T.self) }
        }
        let vdm: [UInt32] = [
            12 << 8, UInt32(gpu + 0x100),
            2 << 29 | 14, 2, UInt32(gpu + 0x200), 4 << 8 | 4,
            3 << 29 | 7 << 22 | 6 << 8, UInt32(vertexCount), 1, 0,
            6 << 29,
        ]
        for (index, word) in vdm.enumerated() { write(index * 4, word) }
        write(0x100, UInt32(1 << 23 | 1 << 11))
        let viewport: [Float] = [128, 128, 64, -64, 0, 1]
        for (index, value) in viewport.enumerated() { write(0x108 + index * 4, value.bitPattern) }
        write(0x124, UInt32(gpu + 0x300))
        write(0x200, (gpu + 0x400) << 24 | 4 << 20 | 0x1D)
        write(0x208, UInt32(0x904D))
        write(0x20C, UInt16(0x0C0D))
        write(0x20E, UInt32(gpu + 0x500))
        write(0x212, UInt32(0x0100_028D))
        write(0x216, UInt16(0x88))
        write(0x300, UInt32(0x0010_BC4D))
        write(0x304, UInt16(0x080D))
        write(0x306, UInt32(gpu + 0x600))
        write(0x30A, UInt32(0x0100_228D))
        write(0x30E, UInt32(0x0002_F358))
        write(0x312, UInt16(0x88))
        write(0x400, gpu + 0x800)
        page.replaceSubrange(0x500 ..< 0x500 + program.vertex.count, with: program.vertex)
        page.replaceSubrange(0x600 ..< 0x600 + program.fragment.count, with: program.fragment)
        for i in 0 ..< 3 {
            let x = Float(i - 1) * 0.625
            let coordinates: [Float] = [x - 0.25, -0.75, 0, 1, x, 0.75, 0, 1, x + 0.25, -0.75, 0, 1]
            for (j, v) in coordinates.enumerated() { write(0x800 + i * 48 + j * 4, v.bitPattern) }
        }
        var result = self
        var tables = regions[index].data
        let pte = 3 * 0x4000 + Int(gpu / 0x4000) * 8
        guard tables.u64(pte) == 0 else { throw VPhoneT8110Error("Geometry page is already mapped") }
        let entry = (ramBase + gpu) | 0x00E0_0000_0000_0443
        tables.withUnsafeMutableBytes { $0.storeBytes(of: entry.littleEndian, toByteOffset: pte, as: UInt64.self) }
        result.regions[index] = .init(address: contexts, data: tables)
        result.regions.append(.init(address: ramBase + gpu, data: page))
        result.geometry = [.init(layout: .g14, address: gpu, length: 72, shaderBase: 0, layer: layers.count)]
        result.layers.append(.init(source: target, x: 402, y: 300, width: 320, height: 160, opacity: 255, operation: .copy))
        return result
    }
}
