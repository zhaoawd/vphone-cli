import Foundation

extension VPhoneFrameTrace {
    /// Original, deterministic calibration pattern. UAT and DART map
    /// neighboring scanout pages in swapped pairs to exercise both walks.
    static func diagnostic(_ board: VPhoneD16Board) throws -> Self {
        let base: UInt64 = 0x8_0000_0000
        let page: UInt64 = 0x4000
        let stride = (board.width * 4 + 63) & ~63
        let target = VPhoneBGRASurface(address: 0x20_0000, width: board.width, height: board.height, stride: stride)
        let grid = VPhoneBGRASurface(address: 0x4000, width: 375, height: 812, stride: 1536)
        let disc = VPhoneBGRASurface(address: 0x18_0000, width: 128, height: 128, stride: 512)
        let display: UInt64 = 0x1_0000
        var tables = Data(count: Int(6 * page))
        func entry(_ table: Int, _ index: Int, _ value: UInt64) {
            let offset = table * Int(page) + 8 * index
            tables.withUnsafeMutableBytes { $0.storeBytes(of: value.littleEndian, toByteOffset: offset, as: UInt64.self) }
        }
        entry(0, 4, base + page | 1)
        entry(1, 0, base + page * 2 | 3)
        entry(2, 0, base + page * 3 | 3)
        entry(4, 0, ((base + page * 5) >> 4) | 1)
        let gpuFlags: UInt64 = 0x00E0_0000_0000_0403
        let dartFlags: UInt64 = 0x000F_FF00_0000_0005
        let count = (try target.byteCount() + Int(page) - 1) / Int(page)
        for number in 0 ..< count {
            let physical = base + 0x20_0000 + UInt64(number ^ 1) * page
            entry(3, Int(target.address / page) + number, physical | gpuFlags)
            entry(5, Int(display / page) + number, (physical >> 4) | dartFlags)
        }
        var regions: [VPhoneCaptureRegion] = []
        for surface in [grid, disc] {
            let physical = base + surface.address + 6 * page
            let bytes = try surface.byteCount()
            for i in 0 ..< ((bytes + Int(page) - 1) / Int(page)) {
                entry(3, Int(surface.address / page) + i, (physical + UInt64(i) * page) | gpuFlags | 0x40)
            }
            let pixels = try pattern(surface, circular: surface.address == disc.address)
            regions.append(.init(address: physical, data: pixels))
        }
        regions.append(.init(address: base, data: tables))
        let layers = [
            VPhoneRenderLayer(source: grid, x: 0, y: 0, width: board.width, height: board.height, opacity: 255, operation: .copy),
            VPhoneRenderLayer(source: disc, x: 114, y: 487, width: 896, height: 896, opacity: 255, operation: .copy),
            VPhoneRenderLayer(source: disc, x: -112, y: 1368, width: 704, height: 704, opacity: 201, operation: .swapRedBlue),
            VPhoneRenderLayer(source: disc, x: 676, y: 1670, width: 320, height: 320, opacity: 228, operation: .copy),
        ]
        return Self(version: 1, origin: .synthetic, ramBase: base, ramSize: 16 << 20, regions: regions,
                    contexts: base, context: 2, target: target, layers: layers, displayBank: 0,
                    displayTTBR: UInt32((base + 4 * page) >> 12) | 1, displayAddress: display)
    }

    private static func pattern(_ surface: VPhoneBGRASurface, circular: Bool) throws -> Data {
        var data = try Data(count: surface.byteCount())
        data.withUnsafeMutableBytes { raw in
            let pixels = raw.bindMemory(to: UInt8.self)
            for y in 0 ..< surface.height {
                for x in 0 ..< surface.width {
                    let offset = y * surface.stride + 4 * x
                    var b = 50 + y / 13, g = 26 + x / 11, r = 12 + y / 36, a = 255
                    if circular {
                        let dx = 2 * x - 127, dy = 2 * y - 127
                        let radius = dx * dx + dy * dy
                        if radius > 126 * 126 { continue }
                        a = radius < 106 * 106 ? 237 : 144
                        r = 244
                        g = 212 - y
                        b = 60 + x / 2
                        if radius > 112 * 112 && radius < 121 * 121 { continue }
                        if abs(dx) == 1 || abs(dy) == 1 { r = 255; g = 251; b = 220 }
                    } else if y > 42 && y <= 94 {
                        let i = x * 8 / surface.width
                        r = i & 1 == 0 ? 226 : 32
                        g = i & 2 == 0 ? 230 : 40
                        b = i & 4 == 0 ? 235 : 54
                    } else if y > 738 && y < 785 {
                        r = x * 255 / (surface.width - 1); g = r; b = r
                    } else if x % 25 == 0 || y % 25 == 0 {
                        r += 15; g += 24; b += 21
                    }
                    pixels[offset] = UInt8(b * a / 255)
                    pixels[offset + 1] = UInt8(g * a / 255)
                    pixels[offset + 2] = UInt8(r * a / 255)
                    pixels[offset + 3] = UInt8(a)
                }
            }
        }
        return data
    }
}
