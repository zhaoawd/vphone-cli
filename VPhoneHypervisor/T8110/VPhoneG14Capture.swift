import Foundation

struct VPhoneCaptureRegion: Codable {
    let address: UInt64
    let data: Data

    static func validated(_ regions: [Self]) throws -> [Self] {
        guard regions.count <= 16384 else { throw VPhoneT8110Error("Too many capture regions") }
        let sorted = regions.sorted { $0.address < $1.address }
        var previous: UInt64 = 0
        var budget = VPhoneDeviceRAM.transferLimit
        for region in sorted {
            let count = region.data.count
            guard count > 0, count <= budget, region.address >= previous, region.address <= .max - UInt64(count) else {
                throw VPhoneT8110Error("Invalid, overlapping or oversized capture region")
            }
            previous = region.address + UInt64(count)
            budget -= count
        }
        return sorted
    }
}

/// A single firmware virtual memory snapshot and its ordered doorbell messages.
struct VPhoneG14Capture: Codable {
    let version: Int
    var layout: String
    let messages: [Data]
    var regions: [VPhoneCaptureRegion]

    func decode() throws -> [VPhoneG14Queue.Submission] {
        guard version == 1, layout == "asahi-g14-13.2", (1 ... 256).contains(messages.count) else {
            throw VPhoneT8110Error("Unsupported G14 capture schema, layout or message count")
        }
        let spans = try VPhoneCaptureRegion.validated(regions)
        var queue = VPhoneG14Queue()
        var budget = 16384
        return try messages.map { message in
            let submission = try queue.decode(message) { address, count in
                var lower = 0, upper = spans.count
                while lower < upper {
                    let middle = (lower + upper) / 2
                    let region = spans[middle]
                    if region.address + UInt64(region.data.count) <= address { lower = middle + 1 }
                    else { upper = middle }
                }
                var bytes = Data(capacity: count)
                var cursor = address
                while bytes.count < count {
                    guard lower < spans.count, spans[lower].address <= cursor else {
                        throw VPhoneT8110Error("Missing captured bytes at 0x\(String(cursor, radix: 16))")
                    }
                    let region = spans[lower]
                    let offset = Int(cursor - region.address)
                    let length = min(count - bytes.count, region.data.count - offset)
                    bytes.append(region.data.dropFirst(offset).prefix(length))
                    cursor += UInt64(length)
                    lower += 1
                }
                return bytes
            }
            budget -= submission.work.count
            guard budget >= 0 else { throw VPhoneT8110Error("Too many captured work items") }
            return submission
        }
    }
}
