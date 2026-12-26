import Foundation

/// A validated ANS linear-queue entry and its matching NVMMU TCB.
/// This profile has 4 KiB PRPs, one PRP list and no metadata or transforms.
struct VPhoneNVMMU {
    static let page = 4096
    static let maxBlocks = 32
    typealias Write = (address: UInt64, data: Data)

    let opcode: UInt8
    let tag: UInt16
    let namespace: UInt32
    let prp1, prp2: UInt64
    let cdw10, cdw11, cdw12: UInt32
    private let direction: UInt8

    init(command: Data, control: Data, tag: UInt16) throws {
        guard command.count == 64, control.count == 128, tag < 64,
              command.u16(2) == tag, command.u16(0) < 256, command.u64(8) == 0,
              command.u64(16) == 0, command.u32(52) == 0, command.u64(56) == 0 else {
            throw VPhoneT8110Error("Invalid ANS command size, flags or tag")
        }
        self.tag = tag
        opcode = UInt8(command.u16(0))
        namespace = command.u32(4)
        prp1 = command.u64(24)
        prp2 = command.u64(32)
        cdw10 = command.u32(40)
        cdw11 = command.u32(44)
        cdw12 = command.u32(48)
        direction = prp1 == 0 ? 0 : (opcode & 1 == 0 ? 1 : 2)
        guard control.u16(0) == UInt16(direction) << 8, control.u16(2) == tag,
              control.u32(4) == cdw12, control.u64(8) == 0, control.u64(16) == 0,
              control.u64(24) == prp1, control.u64(32) == prp2,
              control.dropFirst(40).allSatisfy({ $0 == 0 }) else {
            throw VPhoneT8110Error("Unsupported or inconsistent NVMMU descriptor")
        }
    }

    static func extent(_ address: UInt64, _ count: Int, in ram: VPhoneDeviceRAM) throws -> Range<UInt64> {
        guard count > 0, count <= ram.size, address >= ram.base,
              address - ram.base <= UInt64(ram.size - count) else {
            throw VPhoneT8110Error("ANS buffer outside guest RAM")
        }
        return address ..< address + UInt64(count)
    }

    /// Resolve the entire output before writing the first byte. The vCPU
    /// remains stopped while the controller builds and applies this list.
    func transfers(_ data: Data, ram: VPhoneDeviceRAM, excluding reserved: [Range<UInt64>]) throws -> [Write] {
        guard direction == 1, !data.isEmpty, data.count <= Self.page * Self.maxBlocks,
              prp1.isMultiple(of: 4) else { throw VPhoneT8110Error("Invalid NVMMU transfer") }
        let page = UInt64(Self.page)
        let leading = min(data.count, Int(page - prp1 % page))
        let remaining = (data.count - leading + Self.page - 1) / Self.page
        var addresses = [prp1]
        var used = reserved
        if remaining == 0 {
            guard prp2 == 0 else { throw VPhoneT8110Error("Unexpected second PRP") }
        } else if remaining == 1 {
            addresses.append(prp2)
        } else {
            let list = try Self.extent(prp2, Self.page, in: ram)
            guard prp2.isMultiple(of: page), !used.contains(where: { $0.overlaps(list) }) else {
                throw VPhoneT8110Error("Invalid NVMMU PRP list")
            }
            used.append(list)
            let pointers = try ram.copy(at: prp2, count: remaining * 8)
            for index in 0 ..< remaining { addresses.append(pointers.u64(index * 8)) }
        }

        var writes = [Write]()
        var position = data.startIndex
        for (index, address) in addresses.enumerated() {
            let count = index == 0 ? leading : min(Self.page, data.endIndex - position)
            let range = try Self.extent(address, count, in: ram)
            guard (index == 0 || address.isMultiple(of: page)),
                  !used.contains(where: { $0.overlaps(range) }) else {
                throw VPhoneT8110Error("Overlapping or unaligned ANS output")
            }
            used.append(range)
            writes.append((address, data[position ..< position + count]))
            position += count
        }
        return writes
    }
}
