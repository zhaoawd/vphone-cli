import Foundation

/// The vCPU owner serializes changes to this RAM. Device workers receive
/// value snapshots. External writers must publish changed pages on VM exit.
final class VPhoneDeviceRAM {
    static let pageSize = 0x4000
    static let transferLimit = 64 << 20
    let base: UInt64
    let size: Int
    private let bytes: UnsafeMutableRawPointer
    private var revisions: [UInt64]
    private var clock: UInt64 = 0
    private(set) var epoch: UInt64 = 0

    init(base: UInt64, size: Int) throws {
        guard size > 0, size.isMultiple(of: Self.pageSize), base.isMultiple(of: UInt64(Self.pageSize)),
              UInt64(size) <= UInt64.max - base, size <= 1 << 36,
              let bytes = mmap(nil, size, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0),
              bytes != MAP_FAILED else { throw VPhoneT8110Error("Invalid or unavailable device RAM") }
        self.base = base
        self.size = size
        self.bytes = bytes
        revisions = [UInt64](repeating: 0, count: size / Self.pageSize)
    }

    deinit { munmap(bytes, size) }

    func withReadOnlyMapping<T>(_ body: (UnsafeRawPointer) throws -> T) rethrows -> T {
        try body(UnsafeRawPointer(bytes))
    }

    func invalidate() { epoch &+= 1 }

    func guestWrite(at address: UInt64, count: Int) throws {
        markWritten(try offset(address, count), count)
    }

    private func offset(_ address: UInt64, _ count: Int) throws -> Int {
        guard count > 0, count <= Self.transferLimit, count <= size, address >= base,
              address - base <= UInt64(size - count)
        else { throw VPhoneT8110Error("Physical access outside device RAM at 0x\(String(address, radix: 16)) (\(count) bytes)") }
        return Int(address - base)
    }

    func revision(at address: UInt64) throws -> UInt64 {
        try revisions[offset(address, 1) / Self.pageSize]
    }

    func copy(at address: UInt64, count: Int) throws -> Data {
        let start = try offset(address, count)
        return Data(bytes: bytes + start, count: count)
    }

    func word(at address: UInt64) throws -> UInt64 {
        guard address % 8 == 0 else { throw VPhoneT8110Error("Unaligned table entry") }
        let start = try offset(address, 8)
        return UInt64(littleEndian: bytes.load(fromByteOffset: start, as: UInt64.self))
    }

    func storeWord(_ value: UInt64, at address: UInt64) throws {
        guard address % 8 == 0 else { throw VPhoneT8110Error("Unaligned table entry") }
        let start = try offset(address, 8)
        bytes.storeBytes(of: value.littleEndian, toByteOffset: start, as: UInt64.self)
        markWritten(start, 8)
    }

    func store(_ data: Data, at address: UInt64) throws {
        let start = try offset(address, data.count)
        data.copyBytes(to: (bytes + start).assumingMemoryBound(to: UInt8.self), count: data.count)
        markWritten(start, data.count)
    }

    private func markWritten(_ start: Int, _ count: Int) {
        clock &+= 1
        for index in start / Self.pageSize ... (start + count - 1) / Self.pageSize {
            revisions[index] = clock
        }
    }
}
