import Foundation

/// A single linear BGRA test layer for the isolated boot-display endpoint.
/// Use an identity address after the service pages within both apertures.
struct VPhoneDCPBootLayer: Encodable, Equatable {
    enum Placement {
        case standard, low, high, pitch, crop

        var gap: UInt64 {
            switch self {
            case .low: 0x40000
            case .high: 1 << 32
            case .standard, .pitch, .crop: 0
            }
        }
    }

    let surface: VPhoneFrameSurface
    let mappedBytes: Int
    let rectangleWidth: UInt32

    init(address: UInt64, width: UInt32, height: UInt32,
         dcp: VPhoneDARTMapper?, display: VPhoneDARTMapper?, placement: Placement = .standard) throws {
        let page = VPhoneDeviceRAM.pageSize
        if placement == .crop && width <= 1024 { throw VPhoneT8110Error("No room for cropped boot display layer") }
        rectangleWidth = placement == .crop ? 1024 : width
        let row = ((Int(width) * 4 + 63) & ~63) + (placement == .pitch ? 64 : 0)
        let (start, overflow) = address.addingReportingOverflow(placement.gap)
        let frame = VPhoneFrameSurface(address: start, width: Int(width), height: Int(height),
                                       stride: row, format: .bgra8)
        let count = (try frame.byteCount() + page - 1) & ~(page - 1)
        guard !overflow, start != 0, start.isMultiple(of: UInt64(page)), start <= UInt64.max - UInt64(count),
              let dcp, dcp.controller == "dart-dcp", let display, display.controller == "dart-disp0" else {
            throw VPhoneT8110Error("Invalid boot display layer or mappers")
        }
        for mapper in [dcp, display] {
            guard mapper.size <= UInt64.max - mapper.base, start >= mapper.base,
                  UInt64(count) <= mapper.size, start - mapper.base <= mapper.size - UInt64(count) else {
                throw VPhoneT8110Error("Boot display layer outside \(mapper.controller)")
            }
        }
        surface = frame
        mappedBytes = count
    }

    // Packed SWAP_SET_LAYER with one plane on layer 0. Keep the two
    // extension words after the layer and both rectangle origins zero.
    var payload: Data {
        var data = Data(count: 216)
        let plane = 8
        data.putLE(surface.address, at: plane + 4)
        data.putLE(UInt32(surface.stride), at: plane + 16)
        data.putLE(UInt32(1), at: plane + 36) // planar
        let attributes = plane + 3 * 44 + 4
        data.putLE(UInt32(1), at: attributes)
        data.putLE(UInt32(1), at: attributes + 12) // BGRA
        data.putLE(UInt32(2), at: attributes + 16) // colorspace
        data.putLE(UInt32(1), at: attributes + 20) // SDR
        data.putLE(UInt32(surface.width), at: attributes + 4)
        data.putLE(UInt32(surface.height), at: attributes + 8)
        for offset in [180, 196] {
            data.putLE(rectangleWidth, at: offset)
            data.putLE(UInt32(surface.height), at: offset + 4)
        }
        return data
    }
}
