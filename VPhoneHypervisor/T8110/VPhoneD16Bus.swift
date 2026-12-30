import Foundation

/// Device state belongs to the vCPU thread. An unknown transaction stops
/// the bring-up run so a driver waiting on an unimplemented register is visible.
final class VPhoneD16Bus {
    let board: VPhoneD16Board
    let uartIRQ: UInt32
    private var aic = VPhoneAIC2()
    private var uart = VPhoneSamsungUART()
    private var pmgr: VPhonePMGR
    private let sart = VPhoneSART3()
    private var ans: VPhoneANS2?
    private struct Bank {
        let controller: String
        let window: VPhoneD16Device.Window
        let device: VPhoneDART
    }
    private var banks: [Bank] = []
    private var dartIRQs: [UInt32: [VPhoneDART]] = [:]
    private struct Coprocessor {
        let device: VPhoneD16Device
        let power: [UInt64]
        let asc: VPhoneASC
    }
    private var coprocessors: [VPhoneRTKit.Role: Coprocessor] = [:]
    private var remoteWorkers: [VPhoneRTKit.Role: VPhoneT8110CoprocWorker] = [:]
    private(set) var lastEvent: UInt32 = 0
    private(set) var events = 0
    var irq: Bool {
        get throws {
            try updateExternalLines()
            return aic.pending
        }
    }
    var console: [UInt8] { uart.transmitted }

    init(board: VPhoneD16Board, storageProfile: VPhoneRTKit.StorageProfile = .management) throws {
        guard let irq = board.uart.interrupts.first, irq < VPhoneAIC2.lineCount,
              board.aic.size >= VPhoneAIC2.event + 4, board.uart.size >= 0x30 else {
            throw VPhoneT8110Error("Invalid D16AP console or AIC window")
        }
        self.board = board
        pmgr = try VPhonePMGR(board.pmgr)
        uartIRQ = irq
        for (name, mappers) in Dictionary(grouping: board.dartMappers.values, by: \.controller) {
            guard let dart = board.devices[name], dart.interrupts.count == 1, let line = dart.interrupts.first,
                  line < VPhoneAIC2.lineCount, line != uartIRQ else {
                throw VPhoneT8110Error("Missing DART or invalid IRQ for \(name)")
            }
            for window in dart.windows {
                let device = try VPhoneDART(controller: name, mappers: mappers)
                banks.append(Bank(controller: name, window: window, device: device))
                dartIRQs[line, default: []].append(device)
            }
        }
        var occupied = Set(dartIRQs.keys)
        occupied.insert(uartIRQ)
        for role in VPhoneRTKit.Role.allCases {
            guard let device = board.devices[role.rawValue], device.compatible == "iop,ascwrap-v4",
                  device.windows.first?.index == 0, device.size >= 0x8840, device.interrupts.count >= 4 else {
                throw VPhoneT8110Error("Invalid ASC description for \(role.rawValue)")
            }
            for line in device.interrupts.prefix(4) {
                guard line < VPhoneAIC2.lineCount, occupied.insert(line).inserted else {
                    throw VPhoneT8110Error("Invalid or conflicting ASC line \(line)")
                }
            }
            let power = try board.powerPath(role.rawValue).compactMap(\.address)
            guard !power.isEmpty else { throw VPhoneT8110Error("Missing PMGR path for \(role.rawValue)") }
            let asc = VPhoneASC(role, storageProfile: storageProfile)
            coprocessors[role] = Coprocessor(device: device, power: power, asc: asc)
        }
        guard board.storage.irq < VPhoneAIC2.lineCount, !occupied.contains(board.storage.irq) else {
            throw VPhoneT8110Error("Conflicting ANS2 interrupt")
        }
    }

    func activate(_ role: VPhoneRTKit.Role) throws {
        guard let controller = coprocessors[role] else { throw VPhoneT8110Error("Missing ASC") }
        for address in controller.power {
            try write(address, size: 4, value: 15)
            guard try read(address, size: 4) & 0xF0 == 0xF0 else { throw VPhoneT8110Error("PMGR timeout") }
        }
    }

    func coprocessor(_ role: VPhoneRTKit.Role) throws -> VPhoneASC {
        guard let instance = coprocessors[role] else { throw VPhoneT8110Error("Missing \(role.rawValue)") }
        return instance.asc
    }

    func attachANS(ram: VPhoneDeviceRAM, image: Data, delays: VPhoneANS2.Delays = .init()) throws {
        guard ans == nil else { throw VPhoneT8110Error("ANS namespace already installed") }
        ans = try VPhoneANS2(ram: ram, image: image, asc: coprocessor(.storage), delays: delays)
    }

    func advanceANS() throws {
        guard let path = coprocessors[.storage]?.power, pmgr.active(path) else { return }
        try ans?.advance()
    }

    func attachRemoteWorker(_ worker: VPhoneT8110CoprocWorker, for role: VPhoneRTKit.Role) throws {
        guard coprocessors[role] != nil else {
            throw VPhoneT8110Error("Missing D16AP ASC controller for \(role.rawValue)")
        }
        remoteWorkers[role] = worker
    }

    private func updateExternalLines() throws {
        // A DMA walk can fail without an MMIO write. Poll the level before
        // each IRQ injection and AIC read. DCP and both display banks share it.
        for (line, controllers) in dartIRQs {
            try aic.setLine(line, high: controllers.contains(where: \.pending))
        }
        for (role, item) in coprocessors {
            let levels = remoteWorkers[role]?.irqLevels ?? item.asc.irqLevels
            for (line, level) in zip(item.device.interrupts, levels) {
                try aic.setLine(line, high: level)
            }
        }
        if let ans, let path = coprocessors[.storage]?.power {
            try aic.setLine(board.storage.irq, high: pmgr.active(path) && ans.pending)
        }
    }

    func client(mapper name: String, bank index: Int, ram: VPhoneDeviceRAM) throws -> VPhoneDMA {
        if name == "sart-ans", index == board.storage.sart.index {
            return VPhoneDMA(ram, .sart(sart))
        }
        guard let mapper = board.dartMappers[name],
              let match = banks.first(where: { $0.controller == mapper.controller && $0.window.index == index })
        else { throw VPhoneT8110Error("Missing DART bank \(name)/\(index)") }
        return try match.device.client(stream: mapper.stream, ram: ram)
    }

    func receive(_ byte: UInt8) throws {
        try uart.receive(byte)
        try aic.setLine(uartIRQ, high: uart.pending)
    }

    private enum Register {
        case aic(UInt64)
        case uart(UInt64)
        case pmgr
        case sart(UInt64)
        case nvme(UInt64)
        case dart(VPhoneDART, UInt64)
        case asc(VPhoneRTKit.Role, VPhoneASC, UInt8, UInt64)
    }

    private func register(_ address: UInt64, size: UInt32) throws -> Register {
        let aic = board.aic, uart = board.uart
        if size == 4, pmgr.contains(address) { return .pmgr }
        let filter = board.storage.sart
        if size == 4, address >= filter.base, address - filter.base < filter.size {
            return .sart(address - filter.base)
        }
        let controller = board.storage.nvme
        if ans != nil, address >= controller.base, address - controller.base < controller.size,
           let path = coprocessors[.storage]?.power, pmgr.active(path) {
            return .nvme(address - controller.base)
        }
        if address >= aic.base, address - aic.base < aic.size, size == 4 {
            return .aic(address - aic.base)
        }
        if address >= uart.base, address - uart.base < uart.size {
            let offset = address - uart.base
            if size == 4 || (size == 1 && (offset == 0x20 || offset == 0x24)) { return .uart(offset) }
        }
        if size == 4, let bank = banks.first(where: {
            address >= $0.window.base && address - $0.window.base < $0.window.size
        }) {
            return .dart(bank.device, address - bank.window.base)
        }
        if let (role, item) = coprocessors.first(where: {
            address >= $0.value.device.base && address - $0.value.device.base < $0.value.device.size
        }) {
            guard pmgr.active(item.power) else { throw VPhoneT8110Error("ASC accessed with inactive PMGR gate") }
            return .asc(role, item.asc, 0, address - item.device.base)
        }
        if let (role, item) = coprocessors.first(where: {
            remoteWorkers[$0.key] != nil &&
                $0.value.device.windows.count >= 2 &&
                address >= $0.value.device.windows[1].base &&
                address - $0.value.device.windows[1].base < $0.value.device.windows[1].size
        }) {
            guard pmgr.active(item.power) else { throw VPhoneT8110Error("ASC secondary window accessed with inactive PMGR gate") }
            return .asc(role, item.asc, 1, address - item.device.windows[1].base)
        }
        throw VPhoneT8110Error("Unsupported \(size)-byte MMIO at 0x\(String(address, radix: 16))")
    }

    func read(_ address: UInt64, size: UInt32) throws -> UInt64 {
        switch try register(address, size: size) {
        case .pmgr: return try pmgr.read(address)
        case let .sart(offset): return try UInt64(sart.read(offset))
        case let .nvme(offset): return try ans!.read(offset, size)
        case let .dart(dart, offset): return try UInt64(dart.read(offset))
        case let .asc(role, asc, windowIndex, offset):
            if let remote = remoteWorkers[role] {
                let val = try remote.ascMMIORead(windowIndex: windowIndex, offset: offset, width: size)
                try updateExternalLines()
                return val
            }
            return try asc.read(offset, size)
        case let .aic(offset):
            try updateExternalLines()
            let value = try aic.read(offset)
            if offset == VPhoneAIC2.event, value != 0 {
                lastEvent = value
                events += 1
            }
            return UInt64(value)
        case let .uart(offset):
            let value = try uart.read(offset)
            try aic.setLine(uartIRQ, high: uart.pending)
            return UInt64(value)
        }
    }

    func write(_ address: UInt64, size: UInt32, value: UInt64) throws {
        switch try register(address, size: size) {
        case .pmgr:
            try pmgr.write(address, value)
            if let path = coprocessors[.storage]?.power, path.contains(address) {
                sart.power(active: pmgr.active(path), reset: value & 15 == 0)
            }
            let isReset = (value & 15 == 0)
            for (role, item) in coprocessors where item.power.contains(address) {
                if isReset {
                    try item.asc.write(0x44, 4, 0)
                }
                if let remote = remoteWorkers[role] {
                    let gateID = UInt16(truncatingIfNeeded: item.device.powerGates.first ?? 0)
                    _ = try remote.setPMGR(gateID: gateID, active: pmgr.active(item.power), reset: isReset)
                }
            }
        case let .sart(offset): try sart.write(offset, UInt32(truncatingIfNeeded: value))
        case let .nvme(offset): try ans!.write(offset, size, value)
        case let .dart(dart, offset): try dart.write(offset, UInt32(truncatingIfNeeded: value))
        case let .asc(role, asc, windowIndex, offset):
            if let remote = remoteWorkers[role] {
                try remote.ascMMIOWrite(windowIndex: windowIndex, offset: offset, width: size, value: value)
                try updateExternalLines()
            } else {
                try asc.write(offset, size, value)
            }
        case let .aic(offset):
            try aic.write(offset, UInt32(truncatingIfNeeded: value))
        case let .uart(offset):
            try uart.write(offset, UInt32(truncatingIfNeeded: value))
            try aic.setLine(uartIRQ, high: uart.pending)
        }
    }
}
