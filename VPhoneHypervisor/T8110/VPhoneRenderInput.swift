import Foundation

/// Normalized linear, premultiplied BGRA8. This describes a host replay
/// operation, independent of the layout of an Apple work command.
struct VPhoneBGRASurface: Codable {
    var address: UInt64
    var width: Int
    var height: Int
    var stride: Int

    func byteCount() throws -> Int {
        guard (1 ... 4096).contains(width), (1 ... 4096).contains(height),
              stride.isMultiple(of: 4), stride >= width * 4, stride <= VPhoneDeviceRAM.transferLimit / height,
              address <= UInt64.max - UInt64(stride * height) else {
            throw VPhoneT8110Error("Invalid BGRA dimensions, address or stride")
        }
        return stride * height
    }
}

struct VPhoneRenderLayer: Codable {
    enum Operation: String, Codable {
        case copy, swapRedBlue
    }

    var source: VPhoneBGRASurface
    var x, y, width, height: Int
    var opacity: UInt8
    var operation: Operation
}

struct VPhoneRenderInput {
    let target: VPhoneBGRASurface
    let layers: [VPhoneRenderLayer]
    let pixels: [Data]

    init(target: VPhoneBGRASurface, layers: [VPhoneRenderLayer], pixels: [Data]) throws {
        _ = try target.byteCount()
        guard (1 ... 32).contains(layers.count), layers.count == pixels.count else {
            throw VPhoneT8110Error("Invalid render layer count")
        }
        var budget = VPhoneDeviceRAM.transferLimit
        for (layer, data) in zip(layers, pixels) {
            guard (-4096 ... 4096).contains(layer.x), (-4096 ... 4096).contains(layer.y),
                  (1 ... 8192).contains(layer.width), (1 ... 8192).contains(layer.height),
                  try layer.source.byteCount() == data.count, data.count <= budget else {
                throw VPhoneT8110Error("Invalid source image or draw rectangle")
            }
            budget -= data.count
        }
        self.target = target
        self.layers = layers
        self.pixels = pixels
    }

    /// Scalar reference for the normalized operations. Pixel centers, integer
    /// nearest sampling and source-over blending are evaluated independently
    /// of the Metal implementation. Padding stays zero.
    func reference() -> Data {
        var result = Data(count: target.stride * target.height)
        result.withUnsafeMutableBytes { destination in
            let dst = destination.bindMemory(to: UInt8.self)
            for y in 0 ..< target.height {
                for x in 0 ..< target.width { dst[y * target.stride + x * 4 + 3] = 255 }
            }
            for (layer, pixels) in zip(layers, pixels) {
                let left = max(0, layer.x), right = min(target.width, layer.x + layer.width)
                let top = max(0, layer.y), bottom = min(target.height, layer.y + layer.height)
                if left >= right || top >= bottom { continue }
                let opacity = Int(layer.opacity)
                pixels.withUnsafeBytes { source in
                    let src = source.bindMemory(to: UInt8.self)
                    for y in top ..< bottom {
                        let sy = (2 * (y - layer.y) + 1) * layer.source.height / (2 * layer.height)
                        for x in left ..< right {
                            let sx = (2 * (x - layer.x) + 1) * layer.source.width / (2 * layer.width)
                            let from = sy * layer.source.stride + 4 * sx
                            let to = y * target.stride + 4 * x
                            let inverse = 65025 - Int(src[from + 3]) * opacity
                            for c in 0 ..< 4 {
                                let channel = layer.operation == .swapRedBlue && c != 3 ? 2 - c : c
                                let color = Int(src[from + channel]) * opacity * 255 + Int(dst[to + c]) * inverse
                                dst[to + c] = UInt8(clamping: (color + 32512) / 65025)
                            }
                        }
                    }
                }
            }
        }
        return result
    }
}
