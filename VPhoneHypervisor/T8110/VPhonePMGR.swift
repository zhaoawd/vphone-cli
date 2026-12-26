import Foundation

/// D16AP's 48-byte devices use 16-bit IDs and two parent links. Physical
/// switch addresses are offsets in ps-regs. A virtual ID can have no switch.
struct VPhonePMGRLayout: Encodable {
    struct Gate: Encodable {
        let id: UInt32
        let name: String
        let parents: [UInt32]
        let address: UInt64?
    }

    let devices: [Gate]
    private let indices: [UInt32: Int]
    private enum CodingKeys: CodingKey { case devices }

    init(records: Data, registers: [UInt32], windows: [VPhoneD16Device.Window]) throws {
        let failure = VPhoneT8110Error("Invalid D16AP PMGR table")
        guard !records.isEmpty, records.count.isMultiple(of: 48), records.count <= 512 * 48,
              !registers.isEmpty, registers.count.isMultiple(of: 3) else { throw failure }
        var gates: [Gate] = []
        var byID: [UInt32: Int] = [:]
        var addresses: Set<UInt64> = []
        try records.withUnsafeBytes { raw in
            for start in stride(from: 0, to: raw.count, by: 48) {
                func id(_ offset: Int) -> UInt32 {
                    UInt32(raw.loadUnaligned(fromByteOffset: start + offset, as: UInt16.self))
                }
                let number = id(26)
                guard number != 0, byID[number] == nil,
                      let name = String(bytes: raw[start + 32 ..< start + 48].prefix { $0 != 0 }, encoding: .utf8),
                      !name.isEmpty else { throw failure }
                var address: UInt64?
                if raw[start] & 0x10 == 0 {
                    let group = Int(raw[start + 11]) * 3
                    guard group < registers.count,
                          let bank = windows.first(where: { $0.index == registers[group] }) else { throw failure }
                    let offset = UInt64(registers[group + 1]) + UInt64(raw[start + 10]) * 8
                    guard offset.isMultiple(of: 4), offset + 4 <= bank.size,
                          bank.base <= UInt64.max - offset - 4, addresses.insert(bank.base + offset).inserted
                    else { throw failure }
                    address = bank.base + offset
                }
                byID[number] = gates.count
                gates.append(Gate(id: number, name: name, parents: [id(4), id(6)].filter { $0 != 0 }, address: address))
            }
        }
        indices = byID
        devices = gates
        _ = try path(devices.map(\.id))
    }

    /// A parent shared by several clients occurs only once and precedes each
    /// dependent. A virtual device participates in ordering but has no MMIO.
    func path(_ ids: [UInt32]) throws -> [Gate] {
        var pending: Set<UInt32> = []
        var visited: Set<UInt32> = []
        var result: [Gate] = []
        func visit(_ id: UInt32) throws {
            if visited.contains(id) { return }
            guard let index = indices[id], pending.insert(id).inserted else {
                throw VPhoneT8110Error("Missing or cyclic PMGR dependency at \(id)")
            }
            let gate = devices[index]
            for parent in gate.parents { try visit(parent) }
            if gate.address != nil { result.append(gate) }
            pending.remove(id)
            visited.insert(id)
        }
        for id in ids { try visit(id) }
        return result
    }
}

/// Model only explicit target requests. The diagnostic performs parent
/// transitions in software and observes the actual nibble synchronously.
struct VPhonePMGR {
    private var targets: [UInt64: UInt64] = [:]
    private var parents: [UInt64: [UInt64]] = [:]
    private var children: [UInt64: [UInt64]] = [:]

    init(_ layout: VPhonePMGRLayout) throws {
        for gate in layout.devices {
            guard let address = gate.address else { continue }
            let upstream = try layout.path(gate.parents).compactMap(\.address)
            parents[address] = upstream
            for parent in upstream { children[parent, default: []].append(address) }
            targets[address] = 0
        }
    }

    func contains(_ address: UInt64) -> Bool { targets[address] != nil }
    func active(_ path: [UInt64]) -> Bool { path.allSatisfy { targets[$0] == 15 } }

    func read(_ address: UInt64) throws -> UInt64 {
        guard let mode = targets[address] else { throw VPhoneT8110Error("Unknown PMGR gate") }
        return mode | mode << 4
    }

    mutating func write(_ address: UInt64, _ value: UInt64) throws {
        let mode = value & 15
        guard contains(address), value <= 0xFF, mode == 0 || mode == 4 || mode == 15 else {
            throw VPhoneT8110Error("Unsupported PMGR access at 0x\(String(address, radix: 16))")
        }
        if mode != 0, !active(parents[address] ?? []) {
            throw VPhoneT8110Error("PMGR parent inactive")
        }
        if mode != 15, children[address]?.contains(where: { targets[$0] != 0 }) == true {
            throw VPhoneT8110Error("PMGR child still powered")
        }
        targets[address] = mode
    }
}

extension VPhoneD16Board {
    func powerPath(_ name: String) throws -> [VPhonePMGRLayout.Gate] {
        guard let device = devices[name] else { throw VPhoneT8110Error("Unknown device \(name)") }
        return try pmgr.path(device.powerGates + device.clockGates)
    }
}
