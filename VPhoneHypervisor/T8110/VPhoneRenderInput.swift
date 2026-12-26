import Foundation

/// Linear, premultiplied surfaces. This describes a host replay
/// operation, independent of the layout of an Apple work command.
struct VPhoneFrameSurface: Codable, Equatable {
    enum Format: String, Codable {
        case bgra8, rgba32Float
    }

    var address: UInt64
    var width: Int
    var height: Int
    var stride: Int
    var format: Format?
    var isBGRA: Bool { (format ?? .bgra8) == .bgra8 }

    func byteCount() throws -> Int {
        guard (1 ... 4096).contains(width), (1 ... 4096).contains(height),
              stride.isMultiple(of: 4), stride >= width * (isBGRA ? 4 : 16), stride <= VPhoneDeviceRAM.transferLimit / height,
              address <= UInt64.max - UInt64(stride * height) else {
            throw VPhoneT8110Error("Invalid surface dimensions, address or stride")
        }
        return stride * height
    }

    fileprivate func normalize(_ bytes: Data) throws -> (Self, Data) {
        guard !isBGRA else { return (self, bytes) }
        var image = self
        image.format = .bgra8
        image.stride = width * 4
        var result = Data(count: image.stride * height)
        try result.withUnsafeMutableBytes { raw in
            let destination = raw.bindMemory(to: UInt8.self)
            try bytes.withUnsafeBytes { source in
                for y in 0 ..< height {
                    for x in 0 ..< width {
                        for channel in 0 ..< 4 {
                            let offset = y * stride + x * 16 + (channel == 3 ? 3 : 2 - channel) * 4
                            let component = source.loadUnaligned(fromByteOffset: offset, as: Float.self)
                            guard component.isFinite else { throw VPhoneT8110Error("Non-finite RGBA32F input") }
                            destination[y * image.stride + 4 * x + channel] = UInt8((min(1, max(0, component)) * 255).rounded())
                        }
                    }
                }
            }
        }
        return (image, result)
    }
}

struct VPhoneRenderLayer: Codable {
    enum Operation: String, Codable {
        case copy, swapRedBlue
    }

    var source: VPhoneFrameSurface
    var x, y, width, height: Int
    var opacity: UInt8
    var operation: Operation
}

struct VPhoneRenderInput {
    let target: VPhoneFrameSurface
    let layers: [VPhoneRenderLayer]
    let pixels: [Data]
    let geometry: [Int: VPhoneAGXMesh]

    init(target: VPhoneFrameSurface, layers: [VPhoneRenderLayer], pixels: [Data],
         geometry: [Int: VPhoneAGXMesh] = [:]) throws {
        _ = try target.byteCount()
        guard target.isBGRA, (1 ... 32).contains(layers.count), layers.count == pixels.count else {
            throw VPhoneT8110Error("Invalid render layer count")
        }
        var budget = VPhoneDeviceRAM.transferLimit
        var normalized: [VPhoneRenderLayer] = [], buffers: [Data] = []
        for (var layer, data) in zip(layers, pixels) {
            guard (-4096 ... 4096).contains(layer.x), (-4096 ... 4096).contains(layer.y),
                  (1 ... 8192).contains(layer.width), (1 ... 8192).contains(layer.height),
                  try layer.source.byteCount() == data.count, data.count <= budget else {
                throw VPhoneT8110Error("Invalid source image or draw rectangle")
            }
            budget -= data.count
            let (source, bytes) = try layer.source.normalize(data)
            layer.source = source
            normalized.append(layer)
            buffers.append(bytes)
        }
        self.target = target
        for (index, mesh) in geometry {
            guard layers.indices.contains(index), layers[index].source == mesh.target,
                  layers[index].operation == .copy else { throw VPhoneT8110Error("Invalid VDM layer binding") }
        }
        self.geometry = geometry
        self.layers = normalized
        self.pixels = buffers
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
