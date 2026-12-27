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

    fileprivate init(displayBank: UInt64, offsets: Set<UInt64>) {
        for offset in offsets { targets[displayBank + offset] = 0 }
    }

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

/// DCP-local slots observed in the display PMGR bank. Keep them
/// outside the AP's gate table. The initial off state is a lab input.
struct VPhoneDCPPMGR: Encodable {
    private static let offsets: Set<UInt64> = [0x08, 0x20, 0x28, 0x30, 0x38, 0x40, 0x48]
    private static let fields: Set<UInt64> = [0x244, 0x260, 0x27C, 0x298, 0x2B4]
    let base: UInt64
    let controls: VPhoneD16Device.Window
    private var values: [UInt64: UInt32] = [:]
    private var power: VPhonePMGR
    // Preserve AUTO_ENABLE independently for each slot. No autonomous
    // gating transition is inferred in an isolated display run.
    private static let autoEnable: UInt32 = 1 << 28
    private var automatic = Set<UInt64>()
    enum Off: String, Encodable { case disable, reset, pulse, cycle }
    struct Reset: Encodable {
        let input: Off
        private(set) var steps = 0
        var complete: Bool { steps == 10 }

        // Model only the observed DEV_DISABLE (10) and RESET (31)
        // changes at active state 15. The pulse control clears bit 31
        // before the next read. Stop after two samples in either control.
        mutating func access(_ write: UInt32?) -> UInt32? {
            let value: UInt32
            switch (steps, write) {
            case (0, 0x4FF), (1, nil), (2, nil): value = 0x4FF
            case (3, 0x8000_04FF) where input != .disable: value = 0x8000_04FF
            case (4, nil), (5, nil): value = input == .pulse ? 0x4FF : 0x8000_04FF
            case (6, 0x4FF), (7, nil), (8, nil):
                guard input == .cycle else { return nil }
                value = 0x4FF
            case (9, 0xFF): value = 0xFF
            default: return nil
            }
            steps += 1
            return value
        }
    }
    private(set) var reset: Reset?
    private(set) var wakeStart: Int?
    private enum CodingKeys: CodingKey { case base, controls, log, pending, reset, wakeStart }

    // Start a second bounded trace only after the local reset completed
    // and every DCP slot returned to zero. Retain all register state.
    mutating func beginWake() -> Bool {
        guard wakeStart == nil, pending == nil, reset?.complete == true,
              let last = log.last, last.offset == 8, !last.write, last.value == 0,
              automatic.isEmpty, (try? power.read(base + 0x10)) == 0,
              Self.offsets.allSatisfy({ (try? power.read(base + $0)) == 0 }) else { return false }
        wakeStart = log.count
        return true
    }

    // Require the local slot to have left AUTO_ENABLE. No AP gate,
    // sibling slot or second reset can enter this sequence.
    private var readyForReset: Bool {
        guard log.count >= 5 else { return false }
        return log.suffix(5).enumerated().allSatisfy { index, entry in
            entry.offset == 0x10 && entry.write == (index == 3) && entry.value == (index < 3 ? 0x1000_00FF : 0xFF)
        }
    }

    var portStopped: Bool {
        guard reset?.complete == true, let last = log.last else { return false }
        return last.offset == 0x10 && !last.write && last.value == 0
    }
    private(set) var log = [VPhoneASCIOP.Access]()
    private(set) var pending: VPhoneASCIOP.Pending?

    init(_ board: VPhoneD16Board?, avSlot: Bool = false) throws {
        let slots = avSlot ? Self.offsets.union([0x10]) : Self.offsets
        guard let board, let cpu = try board.powerPath("dcp").last,
              cpu.name == "DISP0_CPU0", let base = cpu.address, base.isMultiple(of: 0x1000),
              let window = board.devices["pmgr"]?.windows.first, window.size >= 0x1000,
              base >= window.base, base - window.base <= window.size - 0x1000,
              let controls = board.devices["pmgr"]?.windows.first(where: { $0.index == 30 }),
              controls.base > base, controls.base - base >= 0x1000,
              controls.size >= 4, controls.base <= UInt64.max - controls.size,
              Self.fields.allSatisfy({ offset in
                  offset <= controls.size - 4 && !board.pmgr.devices.contains { $0.address == controls.base + offset }
              }),
              slots.allSatisfy({ offset in !board.pmgr.devices.contains { $0.address == base + offset } })
        else { throw VPhoneT8110Error("Missing or conflicting DCP PMGR bank") }
        self.base = base
        self.controls = controls
        power = VPhonePMGR(displayBank: base, offsets: slots)
    }

    mutating func access(ipa: UInt64, write: UInt32?, afterPorts: Off? = nil) -> UInt32? {
        pending = nil
        let field = ipa >= controls.base && ipa - controls.base <= controls.size - 4
        guard ipa >= base, ipa - base < 0x1000 || field, ipa.isMultiple(of: 4) else { return nil }
        let offset = ipa - base
        pending = .init(offset: offset, width: 4, store: write.map(UInt64.init))
        guard log.count < (wakeStart ?? 0) + 256 else { return nil }
        let value: UInt32
        if reset?.complete == false || (afterPorts != nil && write == 0x4FF) {
            guard let afterPorts, offset == 0x10, (try? power.read(ipa)) == 0xFF, !automatic.contains(ipa),
                  reset == nil ? readyForReset : reset?.input == afterPorts else { return nil }
            var current = reset ?? Reset(input: afterPorts)
            guard let word = current.access(write) else { return nil }
            reset = current
            value = word
        } else if field {
            guard Self.fields.contains(ipa - controls.base) else { return nil }
            if let write {
                guard write & ~(3 << 28) == 0 else { return nil }
                values[ipa] = write
            }
            value = values[ipa, default: 0]
        } else {
            guard power.contains(ipa) else { return nil }
            if let write {
                guard (try? power.write(ipa, UInt64(write & ~Self.autoEnable))) != nil else { return nil }
                if write & Self.autoEnable != 0 { automatic.insert(ipa) } else { automatic.remove(ipa) }
                value = write
            } else {
                guard let state = try? power.read(ipa) else { return nil }
                value = UInt32(state) | (automatic.contains(ipa) ? Self.autoEnable : 0)
            }
        }
        log.append(.init(offset: offset, write: write != nil, value: value))
        pending = nil
        return value
    }
}

/// DCP performance request in PMGR window 2 and the 64-bit PTD
/// notification in disp0 window 6. Only record the notification.
struct VPhoneDCPPerformance: Encodable {
    enum Swap: String, Encodable { case select, notify }
    struct Completed: Encodable {
        let swapNotification, returnNotification: UInt64
    }
    private(set) var previous: Completed?
    private(set) var earlier = [Completed]()
    var priorCount: Int { earlier.count + (previous == nil ? 0 : 1) }
    let control, port: UInt64
    let notify: Bool
    private let series: VPhoneDCPAFK.Series
    private let redrawSwaps: Int?
    private(set) var log = [VPhoneASCIOP.Access]()
    private(set) var selection: UInt32 = 0
    private(set) var notification: UInt64?
    private(set) var swap: Swap?
    private(set) var swapNotification: UInt64?
    private(set) var returnStep: Swap?
    private(set) var returnNotification: UInt64?
    private(set) var offSelection: UInt32?
    private(set) var offNotification: UInt64?
    private(set) var wakeSelection: UInt32?
    private(set) var wakeNotification: UInt64?
    private(set) var pending: VPhoneASCIOP.Pending?

    init(_ board: VPhoneD16Board, notify: Bool, series: VPhoneDCPAFK.Series = .cycle) throws {
        self.series = series
        redrawSwaps = nil
        guard let windows = board.devices["pmgr"]?.windows,
              let pmgr = windows.first(where: { $0.index == 2 }), pmgr.size >= 0x60008,
              pmgr.base.isMultiple(of: 4), pmgr.base <= UInt64.max - pmgr.size,
              let shared = windows.first(where: { $0.index == 41 }), shared.base <= UInt64.max - shared.size,
              let display = board.devices["disp0"]?.windows.first(where: { $0.index == 6 }),
              display.base.isMultiple(of: 8), display.size >= 0x570,
              display.base >= shared.base, display.size <= shared.size,
              display.base - shared.base <= shared.size - display.size,
              !board.pmgr.devices.contains(where: { $0.address == pmgr.base + 0x60000 ||
                  $0.address == pmgr.base + 0x60004 || $0.address == display.base + 0x568 })
        else { throw VPhoneT8110Error("Missing or conflicting DCP performance windows") }
        control = pmgr.base + 0x60000
        port = display.base + 0x568
        self.notify = notify
    }

    // Retain the original PTD history in the power-off observation. Only
    // the acknowledged selection and the board's two ports carry over.
    init?(restarting prior: Self, after count: Int, total: VPhoneDCPAFK.Series) {
        guard count >= 2, count == prior.priorCount + 1, count < total.rawValue,
              prior.notify, prior.redrawSwaps == nil, prior.selection == 1,
              prior.returnNotification == 1 << 61, prior.offNotification == 1 << 61,
              prior.wakeSelection == 1, prior.wakeNotification == 1 << 61 else { return nil }
        control = prior.control
        port = prior.port
        notify = prior.notify
        series = total
        redrawSwaps = total.rawValue - count
        selection = 1
        notification = prior.wakeNotification
        swap = .notify
    }

    mutating func beginSwap(_ input: Swap) -> Bool {
        guard swap == nil, selection == 1, notification == 1 << 61 else { return false }
        swap = input
        return true
    }

    mutating func beginReturn(_ input: Swap) -> Bool {
        guard returnStep == nil, selection == 3, swapNotification == (1 << 61 | 2) else { return false }
        returnStep = input
        return true
    }

    mutating func beginSecondSwap() -> Bool {
        beginFollowingSwap(after: 1)
    }

    mutating func beginFollowingSwap(after count: Int) -> Bool {
        guard offSelection == nil, count == priorCount + 1, count < (redrawSwaps ?? series.rawValue),
              swap == .notify, returnStep == .notify, selection == 1,
              let requested = swapNotification, let returned = returnNotification,
              requested == (1 << 61 | 2), returned == 1 << 61 else { return false }
        if let previous { earlier.append(previous) }
        previous = Completed(swapNotification: requested, returnNotification: returned)
        swapNotification = nil
        returnStep = nil
        returnNotification = nil
        return true
    }

    // The last return to selection 1 and the repeated selection during
    // shutdown have distinct read orders. Do not accept a second store
    // or notification on the ordinary swap path.
    private func selectedOne(reads: [UInt64]) -> Bool {
        guard selection == 1, log.count > reads.count else { return false }
        let entry = log[log.count - 1 - reads.count]
        guard entry.write, entry.offset == 0, entry.value == 1 else { return false }
        return zip(log.suffix(reads.count), reads).allSatisfy { read, offset in
            !read.write && read.offset == offset && read.value == (offset == 4 ? 0 : 1)
        }
    }

    mutating func access(ipa: UInt64, width: Int, write: UInt64?, afterSleep: Swap? = nil,
                         afterWake: Swap? = nil) -> UInt64? {
        pending = nil
        guard ipa == port || ipa == control || ipa == control + 4, let bytes = UInt32(exactly: width) else { return nil }
        pending = .init(offset: ipa == port ? 0x568 : ipa - control, width: bytes, store: write)
        if redrawSwaps != nil {
            guard afterSleep == nil, afterWake == nil, returnNotification == nil else { return nil }
            // Each selection on the wake path has three reads, a write
            // and a separate notification. Wait for the table sequence
            // to finish before accepting the return to selection 1.
            let index = log.count - 8 * priorCount
            let start = returnStep == nil ? 0 : 4
            if ipa == port {
                guard index == start + 4 else { return nil }
            } else {
                guard (start ..< start + 4).contains(index), ipa == control + (index == start ? 4 : 0),
                      (write != nil) == (index == start + 3) else { return nil }
            }
        }
        guard afterWake == nil || (afterSleep == nil && offNotification == 1 << 61) else { return nil }
        if ipa == port {
            guard notify, width == 8 else { return nil }
            if afterWake != nil {
                guard afterWake == .notify, wakeSelection == 1, wakeNotification == nil,
                      write == 1 << 61, selectedOne(reads: [0, 4]) else { return nil }
                wakeNotification = write
            } else if afterSleep == .notify, offSelection == 1, offNotification == nil, write == 1 << 61,
               selectedOne(reads: [0, 4]) {
                offNotification = write
            } else if returnStep == .notify, selection == 1, returnNotification == nil, write == 1 << 61 {
                returnNotification = write
            } else if swap == .notify, selection == 3, swapNotification == nil, write == (1 << 61 | 2) {
                swapNotification = write
            } else {
                guard selection == 1, notification == nil, write == 1 << 61 else { return nil }
                notification = write
            }
            pending = nil
            return write
        }
        let limit = earlier.isEmpty ? 32 : 80 + 8 * series.additionalSwaps
        guard width == 4, log.count < limit + (wakeSelection == nil ? 0 : 2) else { return nil }
        if let write {
            guard ipa == control else { return nil }
            if afterWake != nil {
                guard write == 1, offSelection == 1, wakeSelection == nil,
                      selectedOne(reads: [0, 4, 4, 0, 0]) else { return nil }
                wakeSelection = 1
            } else if afterSleep != nil, write == 1, offSelection == nil, previous != nil,
               returnNotification == 1 << 61, selectedOne(reads: [4, 0, 0]) {
                offSelection = 1
            } else if returnStep != nil {
                guard selection == 3, write == 1 else { return nil }
                selection = 1
            } else if swap != nil {
                guard selection == 1, write == 3 else { return nil }
                selection = 3
            } else {
                guard write == 1 else { return nil }
                selection = 1
            }
        }
        let value = ipa == control ? selection : 0
        log.append(.init(offset: ipa - control, write: write != nil, value: value))
        pending = nil
        return UInt64(value)
    }
}

extension VPhoneD16Board {
    func powerPath(_ name: String) throws -> [VPhonePMGRLayout.Gate] {
        guard let device = devices[name] else { throw VPhoneT8110Error("Unknown device \(name)") }
        return try pmgr.path(device.powerGates + device.clockGates)
    }
}
