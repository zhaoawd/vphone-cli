import Foundation

/// IOMobileFramebuffer reference RPC packet. The wire tag is reversed.
/// The declared output occupies space in the same channel as the input.
struct VPhoneDCPPacket {
    static let channelSize = 0x8000
    let tag: String
    let input: Data
    let outputBytes: Int
    let data: Data

    init(_ tag: String, input: Data, outputBytes: Int) throws {
        guard tag.utf8.count == 4, tag.utf8.allSatisfy({ (0x20 ... 0x7E).contains($0) }),
              input.count <= Self.channelSize - 12, outputBytes >= 0,
              outputBytes <= Self.channelSize - 12 - input.count else { throw VPhoneT8110Error("Invalid DCP RPC size or tag") }
        var bytes = Data(tag.utf8.reversed())
        bytes.append(Data(count: 8))
        bytes.putLE(UInt32(input.count), at: 4)
        bytes.putLE(UInt32(outputBytes), at: 8)
        bytes.append(input)
        bytes.append(Data(count: outputBytes))
        self.tag = tag
        self.input = input
        self.outputBytes = outputBytes
        data = bytes
    }

    init(_ bytes: Data) throws {
        guard (12 ... Self.channelSize).contains(bytes.count),
              let name = String(bytes: bytes.prefix(4).reversed(), encoding: .ascii),
              name.utf8.allSatisfy({ (0x20 ... 0x7E).contains($0) }),
              12 + Int(bytes.u32(4)) + Int(bytes.u32(8)) == bytes.count else {
            throw VPhoneT8110Error("Malformed DCP RPC header")
        }
        tag = name
        outputBytes = Int(bytes.u32(8))
        input = Data(bytes.dropFirst(12).dropLast(outputBytes))
        data = bytes
    }
}

/// One reference command at offset zero. The reply area is marked
/// separately so an untouched zero-filled page cannot look like success.
struct VPhoneDCPCommand {
    private let packet: VPhoneDCPPacket
    var word: UInt64 { UInt64(packet.data.count) << 32 | 0x202 }

    static func start() throws -> Self {
        try Self(packet: VPhoneDCPPacket("A401", input: Data(), outputBytes: 4))
    }

    func install(in bytes: UnsafeMutableRawBufferPointer) -> Bool {
        guard bytes.count == VPhoneDCPIOMFB.sharedSize,
              bytes.prefix(packet.data.count).allSatisfy({ $0 == 0 }) else { return false }
        packet.data.copyBytes(to: bytes)
        for index in packet.data.count - packet.outputBytes ..< packet.data.count { bytes[index] = 0xA5 }
        return true
    }

    struct Report: Encodable {
        let tag: String
        let headerIntact: Bool
        let output: [UInt8]
    }

    func inspect(_ bytes: UnsafeMutableRawBufferPointer) -> Report? {
        let count = packet.data.count
        guard bytes.count == VPhoneDCPIOMFB.sharedSize else { return nil }
        let start = count - packet.outputBytes
        return Report(tag: packet.tag, headerIntact: bytes.prefix(start).elementsEqual(packet.data.prefix(start)),
                      output: Array(bytes[start ..< count]))
    }
}

/// A407 as described by Asahi Linux's 14.7 reference profile. Only one
/// full-screen, premultiplied BGRA plane in slot 0 is supported. These
/// structure offsets describe the reference ABI, not the iOS 27 firmware.
struct VPhoneDCPSwap {
    static let swapBytes = 1288
    static let surfaceBytes = 556
    static let iovas = swapBytes + 4 * surfaceBytes
    static let nulls = iovas + 64 + 6 * (surfaceBytes + 8) + 26
    static let size = nulls + 14
    let id: UInt32
    let surface: UInt32
    let frame: VPhoneFrameSurface

    init(_ body: Data, expected: UInt32) throws {
        let failure = VPhoneT8110Error("Expected one linear BGRA plane in a 14.7 A407 request")
        let base = Self.swapBytes, nulls = Self.nulls, plane = base + 89
        guard body.startIndex == 0, body.count == Self.size, expected != 0, body.u32(152) == expected,
              body.u32(332) == 1, body.u32(336) == 1, body[nulls] == 0, body[nulls + 1] == 0,
              body[nulls + 2 ... nulls + 10].allSatisfy({ $0 == 1 }),
              body[base] == 0, body[base + 1] == 0, body[base + 2] == 1,
              body.u32(base + 3) == 1, body.u32(base + 7) == 1, body.u32(base + 11) == 0x4247_5241,
              body[base + 19] == 13, body[base + 20] == 0, body.u32(base + 29) == 0,
              body.u64(base + 45) == 0, body.u32(156) != 0, body.u32(156) == body.u32(base + 53),
              body.u64(base + 329) == 1, body[plane + 41] == 0,
              body[base + 337 ..< base + 493].allSatisfy({ $0 == 0 }) else { throw failure }
        let width = body.u32(base + 33), height = body.u32(base + 37), stride = body.u32(base + 21)
        let address = body.u64(Self.iovas)
        let shape = VPhoneFrameSurface(address: address, width: Int(width), height: Int(height), stride: Int(stride))
        let length = try shape.byteCount()
        guard address.isMultiple(of: 4), body.u32(base + 41) == length,
              body.u32(plane) == width, body.u32(plane + 4) == height, body.u64(plane + 8) == 0,
              body.u32(plane + 16) == stride, body.u32(plane + 20) == length,
              body.u16(plane + 24) == 1, body[plane + 26] == 1, body[plane + 27] == 1 else { throw failure }
        for rect in [172, 268] {
            guard body.u64(rect) == 0, body.u32(rect + 8) == width, body.u32(rect + 12) == height else { throw failure }
        }
        frame = shape
        surface = body.u32(156)
        id = expected
    }
}

extension Data {
    /// Write a field in a fixed-size, locally allocated descriptor.
    mutating func putLE<T: FixedWidthInteger>(_ value: T, at offset: Int) {
        withUnsafeMutableBytes { $0.storeBytes(of: value.littleEndian, toByteOffset: offset, as: T.self) }
    }
}
