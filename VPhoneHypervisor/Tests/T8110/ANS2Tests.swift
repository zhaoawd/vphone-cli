import Foundation

func testANS2(_ board: VPhoneD16Board) throws {
    try testANSPowerPath(board)
    print("Verified both ANS parent orders and rejection of partial power paths")
    try testANSStorageEndpoint(board)
    print("Verified delayed ANS IOP reply, endpoint 0x20, both AP power orders and reset")
    let control = try VPhoneDeviceRAM(base: 0x8_0000_0000, size: 0x50000)
    try exerciseANS2(board, ram: control)
    print("Verified ANS2 linear queues, NVMMU, Identify, Read, completion wrap and IRQ masking")
    print("Verified masked ANS2 CQ order across phase wrap and unchanged DMA on a fourth doorbell")
    print("Verified ANS2 queue counts, completion SQID and ordering across creation, deletion and reset")
    print("Verified ANS2 busy deletion, retired queue isolation and phase restart on new pages")
    print("Verified all four ANS2 heads and a new completion after returning the head to zero")
    let standalone = try VPhoneANSMemory()
    try check(standalone.parameters.base == 0x8_0200_0000 && standalone.dma.base == 0x8_0200_4000)
    let frame = try VPhoneDeviceRAM(base: control.base, size: (32 << 20) + VPhoneDCPMemory.scratchSize)
    let joined = try VPhoneANSMemory(after: frame)
    let parameters = joined.parameters
    try check(parameters.base == frame.base + UInt64(frame.size) && parameters.size == 0x4000)
    try check(joined.dma.base == parameters.base + 0x4000 && joined.dma.size == 0x4C000)
    let header = Data(repeating: 0x67, count: parameters.size)
    try parameters.store(header, at: parameters.base)
    try exerciseANS2(board, ram: joined.dma, parameters: parameters.base)
    try check(try parameters.copy(at: parameters.base, count: header.count) == header)
    for stop in TimedRead.allCases {
        try exerciseANS2(board, ram: VPhoneANSMemory().dma, timed: stop)
    }
    print("Verified ANS2 boot, enable and first read delays, masked delivery and cancellation before DMA")
    // Cancel at submission, after each intermediate step or after the
    // CQ is visible but before the masked interrupt has been delivered.
    for stop in [TimedRead.disable, .powerLoss, .withdrawAP] {
        for elapsed in 0 ... 4 {
            for display in [nil, frame] {
                for profile in [VPhoneRTKit.StorageProfile.management, .endpoint1] {
                    let memory = try VPhoneANSMemory(after: display)
                    try memory.parameters.store(header, at: memory.parameters.base)
                    do {
                        try exerciseANS2(board, ram: memory.dma, parameters: memory.parameters.base,
                                         timed: stop, restartAfter: elapsed, profile: profile)
                        try check(try memory.parameters.copy(at: memory.parameters.base, count: header.count) == header)
                    } catch {
                        throw TestFailure("ANS restart \(stop) step \(elapsed), \(profile), display=\(display != nil): \(error)")
                    }
                }
            }
        }
    }
    print("Verified 60 ANS2 queue restarts at five first-read boundaries, two DMA layouts and two RTKit profiles")
    print("Verified pending ANS2 reads across clock stop, power loss and queue rebuild in both DMA layouts")
    print("Verified ANS2 offline accesses and queue restart after RTKit AP power withdrawal with PMGR active")
    let limit = try VPhoneDeviceRAM(base: control.base, size: (256 << 20) - 0x50000)
    let last = try VPhoneANSMemory(after: limit)
    try check(last.dma.base + UInt64(last.dma.size) == 0x8_1000_0000)
    let over = try VPhoneDeviceRAM(base: control.base, size: limit.size + 0x4000)
    try rejects { _ = try VPhoneANSMemory(after: over) }
    try rejects { _ = try VPhoneANSMemory(after: standalone.parameters) }
    print("Verified ANS2 diagnostic parameter isolation and DMA boundaries")
}

private func testANSPowerPath(_ board: VPhoneD16Board) throws {
    let path = try board.powerPath("ans")
    let gates = path.compactMap(\.address)
    try check(path.map(\.name) == ["IMX", "APCIE", "ANS", "APCIE_ST"] && gates.count == 4)
    let asc = board.devices["ans"]!.base + 0x44
    let ready = board.storage.nvme.base + 0x1300
    let sart = board.storage.sart.base
    // Both branches require IMX. Each branch alone must leave APCIE_ST unavailable.
    for (first, second) in [(gates[1], gates[2]), (gates[2], gates[1])] {
        let bus = try VPhoneD16Bus(board: board)
        let ram = try VPhoneANSMemory()
        try bus.attachANS(ram: ram.dma, image: Data(count: 4096))
        func unavailable() throws {
            try rejects { _ = try bus.read(asc, size: 4) }
            try rejects { _ = try bus.read(ready, size: 4) }
            try rejects { _ = try bus.read(sart, size: 4) }
            try check(try !bus.irq)
        }
        try rejects { try bus.write(first, size: 4, value: 15) }
        try check(try bus.read(first, size: 4) == 0)
        try unavailable()
        try bus.write(gates[0], size: 4, value: 15)
        try bus.write(first, size: 4, value: 15)
        try rejects { try bus.write(gates[3], size: 4, value: 15) }
        try check(try bus.read(gates[3], size: 4) == 0)
        try unavailable()
        try bus.write(second, size: 4, value: 15)
        try unavailable()
        try bus.write(gates[3], size: 4, value: 15)
        for address in [asc, ready, sart] { try check(try bus.read(address, size: 4) == 0) }
        try rejects { _ = try bus.read(board.storage.nvme.base + 0x1C, size: 4) }
    }
}

private enum TimedRead: CaseIterable {
    case complete, disable, powerLoss, withdrawAP, invalidateRAM
}

private func exerciseANS2(_ board: VPhoneD16Board, ram: VPhoneDeviceRAM, parameters: UInt64? = nil,
                          timed: TimedRead? = nil, restartAfter: Int? = nil,
                          profile: VPhoneRTKit.StorageProfile = .management) throws {
    let image = Data((0 ..< (4096 * 64)).map { UInt8(truncatingIfNeeded: $0 / 251) })
    let bus = try VPhoneD16Bus(board: board, storageProfile: profile)
    try rejects { try bus.attachANS(ram: ram, image: Data(count: 1)) }
    let delays = timed == nil ? VPhoneANS2.Delays() : .init(boot: 2, enable: 3, firstRead: 4)
    try bus.attachANS(ram: ram, image: image, delays: delays)
    try rejects { try bus.attachANS(ram: ram, image: image) }
    let base = board.storage.nvme.base
    let aic = board.aic.base, irq = board.storage.irq
    let mask = aic + VPhoneAIC2.maskClear + 4 * UInt64(irq / 32)
    func read(_ offset: UInt64, _ size: UInt32 = 4) throws -> UInt64 { try bus.read(base + offset, size: size) }
    func set(_ offset: UInt64, _ value: UInt64, _ size: UInt32 = 4) throws {
        try bus.write(base + offset, size: size, value: value)
    }
    func checkOffline() throws {
        func offline(_ access: () throws -> Void) throws {
            do {
                try access()
                throw TestFailure("ANS access accepted while RTKit was offline")
            } catch let error as VPhoneT8110Error where error.description == "ANS RTKit offline" {}
        }
        try check(try read(0x1300) == 0 && !bus.irq)
        try offline { _ = try read(0x1C) }
        try offline { try set(0x24908, 1) }
        try offline { try set(0x14, 0x460001) }
        try offline { try set(0x24910, 1) }
    }
    try rejects { _ = try read(0x1300) }
    try bus.activate(.storage)
    try checkOffline()
    _ = try VPhoneRTKitDiagnostic(bus, .storage).start()
    if timed != nil {
        for _ in 0 ..< 2 {
            try check(try read(0x1300) == 0 && read(0x1300) == 0 && !bus.irq)
            try rejects { try set(0x24908, 1) }
            try rejects { _ = try read(0x1C) }
            try bus.advanceANS()
        }
    }
    try check(try read(0x1300) == 0xDE71CE55 && read(0, 8) & 0xFFFF == 63)
    try bus.write(aic + 0x14, size: 4, value: 1)
    let admin = ram.base, adminCQ = admin + 0x1000, adminTCB = admin + 0x2000
    var io = admin + 0x4000, ioCQ = admin + 0x5000
    let ioTCB = admin + 0x6000
    let output = admin + 0x8000
    func configure() throws {
        try set(0x24908, 1)
        try set(0x1210, 0x003F_003F)
        try set(0x28100, 63)
        try set(0x28108, adminTCB, 8)
        try set(0x28110, ioTCB & 0xFFFF_FFFF)
        try set(0x28114, ioTCB >> 32)
        try set(0x30, adminCQ, 8)
        try set(0x24, 0x30003)
    }
    try configure()
    try rejects { try set(0x14, 0x460001) } // Missing SQ.
    try set(0x28, admin, 8)
    try set(0x30, admin, 8)
    try rejects { try set(0x14, 0x460001) } // SQ and CQ overlap
    try check(try read(0x1C) == 0)
    try set(0x30, adminCQ, 8)
    if let parameters {
        for (register, valid): (UInt64, UInt64) in [(0x28, admin), (0x30, adminCQ), (0x28108, adminTCB), (0x28110, ioTCB)] {
            try set(register, parameters, 8)
            try rejects { try set(0x14, 0x460001) }
            try check(try read(0x1C) == 0 && !bus.irq)
            try set(register, valid, 8)
        }
    }
    func enableController() throws {
        if restartAfter != nil {
            let peer = try bus.coprocessor(.storage).service
            let endpoints: Set<UInt8> = profile == .endpoint1 ? [0x20] : []
            try check(peer.ready && peer.storageProfile == profile && peer.version == 12 && peer.started == endpoints)
        }
        let priorEvents = bus.events
        try set(0x14, 0x460001)
        if timed != nil {
            for _ in 0 ..< 3 {
                try check(try read(0x14) == 0x460001 && read(0x1C) == 0 && !bus.irq)
                try rejects { try set(0x2490C, 0) }
                try bus.advanceANS()
            }
        }
        try check(try read(0x1C) == 1 && read(0x28110, 8) == ioTCB && !bus.irq && bus.events == priorEvents)
    }
    try enableController()
    try rejects { try set(0x24, 0) }
    try rejects { try set(0x24910, 0) } // No I/O queues yet.
    func post(_ tag: UInt16, _ opcode: UInt8, _ pointer: UInt64, _ low: UInt32, _ high: UInt32,
              _ blocks: UInt16 = 0, second: UInt64 = 0, ns: UInt32 = 0, data: Bool = false) throws {
        let sq = (data ? io : admin) + UInt64(tag) * 64
        let control = (data ? ioTCB : adminTCB) + UInt64(tag) * 128
        var cmd = Data(count: 64)
        cmd[0] = opcode
        cmd.putLE(tag, at: 2)
        cmd.putLE(ns, at: 4)
        cmd.putLE(pointer, at: 24)
        cmd.putLE(second, at: 32)
        cmd.putLE(low, at: 40)
        cmd.putLE(high, at: 44)
        cmd.putLE(blocks, at: 48)
        var tcb = Data(count: 128)
        tcb[1] = pointer == 0 ? 0 : (opcode & 1 == 0 ? 1 : 2)
        tcb.putLE(tag, at: 2)
        tcb.putLE(blocks, at: 4)
        tcb.putLE(pointer, at: 24)
        tcb.putLE(second, at: 32)
        try ram.store(cmd, at: sq)
        try ram.store(tcb, at: control)
        try set(data ? 0x24910 : 0x2490C, UInt64(tag))
    }
    func checkEntry(_ index: UInt64, _ tag: UInt16, data: Bool, status: UInt16 = 0) throws {
        let entry = try ram.copy(at: (data ? ioCQ : adminCQ) + index % 4 * 16, count: 16)
        try check(entry.u32(0) == 0 && entry.u16(10) == (data ? 1 : 0),
                  "Unexpected result or SQID at completion \(index) for tag \(tag)")
        try check(entry.u16(12) == tag && entry.u16(14) >> 1 == status,
                  "Expected tag \(tag) status \(status) at completion \(index), got \(entry.u16(12)) and \(entry.u16(14) >> 1)")
        try check(entry.u16(14) & 1 == 1 - ((index / 4) & 1))
    }
    func complete(_ index: UInt64, _ tag: UInt16, data: Bool = false, status: UInt16 = 0) throws {
        try checkEntry(index, tag, data: data, status: status)
        try bus.write(mask, size: 4, value: 1 << (irq % 32))
        try check(try bus.irq && bus.read(aic + VPhoneAIC2.event, size: 4) == 0x10000 | UInt64(irq))
        try set(0x28118, UInt64(tag))
        try check(try read(0x28120) == 0)
        try set(data ? 0x100C : 0x1004, (index + 1) % 4)
        try bus.write(mask, size: 4, value: 1 << (irq % 32))
        try check(try !bus.irq)
    }
    try post(0, 6, output, 1, 0)
    try check(try ram.copy(at: output, count: 520).u32(516) == 1)
    try rejects { try set(0x2490C, 0) }
    try rejects { try set(0x1004, 2) }
    try complete(0, 0)
    try post(2, 6, output, 0, 0, ns: 1)
    try check(try ram.word(at: output) == 64 && ram.copy(at: output + 130, count: 1).first == 12)
    try complete(1, 2)
    if let parameters { try rejects { try post(1, 5, parameters, 0x30001, 3) } }
    try post(1, 5, ioCQ, 0x30001, 3)
    try complete(2, 1)
    if let parameters { try rejects { try post(3, 1, parameters, 0x30001, 0x10001) } }
    try post(3, 1, io, 0x30001, 0x10001)
    try complete(3, 3)
    try post(0, 6, output, 1, 0)
    try rejects { try post(0, 2, output, 3, 0, ns: 1, data: true) } // shared tag
    try complete(4, 0)
    if let timed {
        let events = bus.events
        let leaf = try board.powerPath("ans").last!.address!
        let before = try ram.copy(at: output, count: 4096)
        try set(0x0C, 1)
        try post(0, 2, output, 7, 0, ns: 1, data: true)
        let submitted = try ram.copy(at: ram.base, count: ram.size)
        try rejects { try set(0x24910, 0) }
        try rejects { try set(0x28118, 0) }
        try check(try ram.copy(at: output, count: 4096) == before && ram.word(at: ioCQ + 8) == 0)
        let elapsed = restartAfter ?? 3
        for _ in 0 ..< min(elapsed, 3) {
            try bus.advanceANS()
            try check(try !bus.irq && bus.events == events && ram.copy(at: ram.base, count: ram.size) == submitted)
        }
        var beforeReset = submitted
        if elapsed == 4 {
            try bus.advanceANS()
            try checkEntry(0, 0, data: true)
            try check(try !bus.irq && bus.events == events && ram.copy(at: output, count: 4096) == image[7 * 4096 ..< 8 * 4096])
            beforeReset = try ram.copy(at: ram.base, count: ram.size)
        }
        switch timed {
        case .complete:
            try bus.write(leaf, size: 4, value: 4)
            try bus.advanceANS()
            try bus.write(leaf, size: 4, value: 15)
            try check(try ram.copy(at: ram.base, count: ram.size) == submitted)
            // The controller has already accepted the descriptor for LBA 7.
            try ram.storeWord(8, at: io + 40)
            try bus.advanceANS()
            try checkEntry(0, 0, data: true)
            try check(try !bus.irq && ram.copy(at: output, count: 4096) == image[7 * 4096 ..< 8 * 4096])
            try set(0x10, 1)
            try complete(0, 0, data: true)
            try post(0, 2, output, 8, 0, ns: 1, data: true)
            try complete(1, 0, data: true)
            try check(try ram.copy(at: output, count: 4096) == image[8 * 4096 ..< 9 * 4096])
            try check(bus.events == events + 2)
            return
        case .disable:
            try set(0x14, 0)
        case .powerLoss:
            try bus.write(leaf, size: 4, value: 0)
            _ = try VPhoneRTKitDiagnostic(bus, .storage).start()
        case .withdrawAP:
            let peer = try VPhoneRTKitDiagnostic(bus, .storage)
            for request: UInt64 in [11 << 52, 11 << 52 | 0x20] {
                try peer.send(request)
                try check(try peer.receive().data == request)
            }
        case .invalidateRAM:
            ram.invalidate()
            try rejects { try bus.advanceANS() }
            try check(try !bus.irq && ram.copy(at: ram.base, count: ram.size) == submitted)
            return
        }
        for step in 0 ..< 6 {
            if restartAfter != nil {
                let ready = timed == .disable || step >= 2
                try check(try read(0x1300) == (ready ? 0xDE71CE55 : 0) && !bus.irq && bus.events == events)
                try check(try ram.copy(at: ram.base, count: ram.size) == beforeReset)
            }
            try bus.advanceANS()
        }
        try set(0x10, 1)
        try check(try read(0x1C) == 0 && !bus.irq && bus.events == events)
        try check(try ram.copy(at: ram.base, count: ram.size) == beforeReset)
        guard restartAfter != nil else { return }

        // Start a new queue pair on other pages in the same controller.
        // The previous tag, doorbell and CQ head must no longer be usable.
        try check(try read(0x1300) == 0xDE71CE55)
        try rejects { try set(0x28118, 0) }
        try rejects { try set(0x24910, 0) }
        try rejects { try set(0x100C, 1) }
        let retired = io
        let oldQueues = try ram.copy(at: retired, count: 0x2000)
        let oldBytes = try ram.copy(at: output, count: 4096)
        io = admin + 0xA000
        ioCQ = admin + 0xB000
        let buffer = admin + UInt64(VPhoneANSMemory.queueBytes)
        try ram.store(Data(count: 64), at: adminCQ)
        try configure()
        try set(0x28, admin, 8)
        try enableController()
        try post(0, 9, 0, 7, 0)
        try complete(0, 0)
        try post(1, 5, ioCQ, 0x30001, 3)
        try complete(1, 1)
        try post(2, 1, io, 0x30001, 0x10001)
        try complete(2, 2)

        // Reuse tag zero for a different LBA and both direct PRPs.
        let sentinel = Data(repeating: 0xA5, count: 8192)
        try ram.store(sentinel, at: buffer)
        let emptyCQ = try ram.copy(at: ioCQ, count: 64)
        try post(0, 2, buffer, 8, 0, 1, second: buffer + 4096, ns: 1, data: true)
        try check(try !bus.irq && bus.events == events + 3 && ram.copy(at: buffer, count: 8192) == sentinel)
        try check(try ram.copy(at: ioCQ, count: 64) == emptyCQ)
        let restarted = try ram.copy(at: ram.base, count: ram.size)
        for _ in 1 ..< 4 {
            try bus.advanceANS()
            try check(try !bus.irq && bus.events == events + 3 && ram.copy(at: ram.base, count: ram.size) == restarted)
        }
        try bus.advanceANS()
        try check(try bus.irq && ram.copy(at: buffer, count: 8192) == image[8 * 4096 ..< 10 * 4096])
        try complete(0, 0, data: true)
        try post(0, 2, buffer, 10, 0, ns: 1, data: true)
        try complete(1, 0, data: true)
        try check(try ram.copy(at: buffer, count: 4096) == image[10 * 4096 ..< 11 * 4096])
        try check(try ram.copy(at: buffer + 4096, count: 4096) == image[9 * 4096 ..< 10 * 4096])
        let settled = try ram.copy(at: ram.base, count: ram.size)
        for _ in 0 ..< 6 { try bus.advanceANS() }
        try check(try !bus.irq && bus.events == events + 5 && ram.copy(at: ram.base, count: ram.size) == settled)
        try check(try ram.copy(at: retired, count: 0x2000) == oldQueues && ram.copy(at: output, count: 4096) == oldBytes)
        return
    }
    try post(0, 2, output, 7, 0, 1, second: output + 0x5000, ns: 1, data: true)
    try check(try ram.copy(at: output, count: 4096) == image[7 * 4096 ..< 8 * 4096])
    try check(try ram.copy(at: output + 0x5000, count: 4096) == image[8 * 4096 ..< 9 * 4096])
    try complete(0, 0, data: true)
    try post(0, 2, output, 63, 0, 1, second: output + 0x1000, ns: 1, data: true)
    try complete(1, 0, data: true, status: 0x80)
    try post(1, 1, output, 7, 0, ns: 1, data: true)
    try complete(2, 1, data: true, status: 0x20)
    let saved = try ram.copy(at: output, count: 4096)
    if let parameters {
        let queue = try ram.copy(at: ioCQ, count: 64)
        let list = output + 0x2000
        try ram.storeWord(output + 0x3000, at: list)
        let preceding = try ram.copy(at: output + 0x3000, count: 4096)
        for address in [parameters, admin - 4096, admin + UInt64(ram.size)] {
            try rejects { try post(1, 2, address, 0, 0, ns: 1, data: true) }
            try rejects { try post(1, 2, output, 0, 0, 1, second: address, ns: 1, data: true) }
            try rejects { try post(1, 2, output, 0, 0, 2, second: address, ns: 1, data: true) }
            try ram.storeWord(address, at: list + 8)
            try rejects { try post(1, 2, output, 0, 0, 2, second: list, ns: 1, data: true) }
            try check(try ram.copy(at: output, count: 4096) == saved && ram.copy(at: output + 0x3000, count: 4096) == preceding)
            try check(try ram.copy(at: ioCQ, count: 64) == queue && !bus.irq)
        }
    }
    try rejects { try post(1, 2, ioTCB, 0, 0, ns: 1, data: true) }
    try rejects { try post(1, 2, output, 0, 0, 1, second: ioCQ, ns: 1, data: true) }
    try check(try ram.copy(at: output, count: 4096) == saved && !bus.irq)
    for index in 3 ..< 12 {
        try post(2, 2, output, 7, 0, ns: 1, data: true)
        try complete(UInt64(index), 2, data: true)
        try check(try ram.copy(at: output, count: 4096) == saved)
    }
    try set(0x0C, 1)
    let before = bus.events
    try check(try read(0x0C) == 1 && read(0x10) == 1)
    for (slot, tag) in [UInt16(2), 0, 1].enumerated() {
        try post(tag, 2, output, UInt32(slot), 0, ns: 1, data: true)
        try checkEntry(12 + UInt64(slot), tag, data: true)
        try check(try ram.copy(at: output, count: 4096) == image[(slot * 4096) ..< ((slot + 1) * 4096)])
        try check(try !bus.irq && bus.events == before)
    }
    let full = try ram.copy(at: ioCQ, count: 64)
    let lastBlock = try ram.copy(at: output, count: 4096)
    try rejects { try post(3, 2, output, 3, 0, ns: 1, data: true) }
    try check(try ram.copy(at: ioCQ, count: 64) == full && ram.copy(at: output, count: 4096) == lastBlock)
    try check(try !bus.irq && bus.events == before)
    try set(0x10, 1)
    try check(try read(0x0C) == 0 && read(0x10) == 0 && bus.irq && bus.events == before)
    try set(0x28118, 0)
    try rejects { try set(0x24910, 0) } // Unacknowledged completion still holds the tag.
    try set(0x100C, 2)
    try check(try bus.irq)
    try set(0x100C, 3)
    try check(try !bus.irq)
    try rejects { try set(0x24910, 1) } // TCB has not been invalidated.
    try set(0x14, 0x460000)
    try check(try read(0x1C) == 0 && !bus.irq)
    try rejects { try set(0x24910, 0) }
    try bus.write(board.devices["ans"]!.base + 0x44, size: 4, value: 0)
    try check(try read(0x1300) == 0)
    _ = try VPhoneRTKitDiagnostic(bus, .storage).start()
    try check(try read(0x28, 8) == 0 && read(0x28100) == 0)
    // Start a separate controller session with the original four-slot
    // admin CQ. Poison the entries to detect a stale result or SQID.
    try configure()
    try set(0x28, admin, 8)
    try set(0x14, 0x460001)
    try ram.store(Data(repeating: 0xA5, count: 64), at: adminCQ)
    let prior = try ram.copy(at: output, count: 4096)
    var ordinal: UInt64 = 0
    func issue(_ opcode: UInt8, _ low: UInt32, _ high: UInt32 = 0, pointer: UInt64 = 0, second: UInt64 = 0,
               ns: UInt32 = 0, cdw12: UInt16 = 0, status: UInt16 = 0) throws {
        let tag = UInt16(ordinal % 4)
        try post(tag, opcode, pointer, low, high, cdw12, second: second, ns: ns)
        try complete(ordinal, tag, status: status)
        ordinal += 1
    }
    // Number of Queues returns zero-based counts of zero in both halves.
    try issue(9, 7)
    try issue(9, 7, 0xFFFE_FFFE)
    try issue(10, 7, .max)
    for value: UInt32 in [0xFFFF, 0xFFFF_0000, .max] {
        try issue(9, 7, value, status: 2)
    }
    try issue(9, 0x8000_0007, status: 2)
    try issue(10, 0x107, status: 2)
    for opcode: UInt8 in [9, 10] {
        try issue(opcode, 6, status: 2)
        try issue(opcode, 7, pointer: output, status: 2)
        try issue(opcode, 7, second: output, status: 2)
        try issue(opcode, 7, ns: 1, status: 2)
        try issue(opcode, 7, cdw12: 1, status: 2)
    }
    try rejects { try post(UInt16(ordinal % 4), 5, admin, 0x30001, 3) } // Overlaps the admin SQ.
    try issue(9, 7, 0x0001_0003)
    try issue(5, 0x30001, 3, pointer: ioCQ)
    try issue(9, 7, status: 0x0C)
    try issue(1, 0x30001, 0x10001, pointer: io)
    try issue(9, 7, status: 0x0C)
    try issue(4, 1, status: 2) // SQ still references CQ 1.

    // Try Delete SQ before the Read completion is acknowledged. The
    // shared interrupt must remain asserted after the admin CQ drains.
    let data = admin + 0xE000
    let adminTag = UInt16(ordinal % 4), readTag = UInt16((ordinal + 1) % 4)
    try post(readTag, 2, data, 0, 0, ns: 1, data: true)
    try post(adminTag, 0, 0, 1, 0)
    let busy = try ram.copy(at: adminCQ + UInt64(adminTag) * 16, count: 16)
    try check(busy.u16(10) == 0 && busy.u16(12) == adminTag && busy.u16(14) >> 1 == 2)
    try check(busy.u16(14) & 1 == 1 - ((ordinal / 4) & 1))
    try set(0x28118, UInt64(adminTag))
    ordinal += 1
    try set(0x1004, ordinal % 4)
    try check(try bus.irq && ram.copy(at: data, count: 4096) == image.prefix(4096))
    try complete(0, readTag, data: true)
    try issue(0, 1)
    try rejects { try set(0x24910, UInt64(readTag)) }
    try issue(4, 1)
    try issue(9, 7, status: 0x0C)
    let oldSQ = io, oldCQ = ioCQ
    let submission = try ram.copy(at: oldSQ, count: 4096), completion = try ram.copy(at: oldCQ, count: 4096)
    io = admin + 0xA000
    ioCQ = admin + 0xB000
    try ram.store(Data(repeating: 0xA5, count: 64), at: ioCQ)
    try rejects { try post(UInt16(ordinal % 4), 5, ioTCB, 0x30001, 3) }
    if let parameters { try rejects { try post(UInt16(ordinal % 4), 5, parameters, 0x30001, 3) } }
    try issue(5, 0x30001, 3, pointer: ioCQ)
    try rejects { try set(0x24910, 0) }
    try rejects { try post(UInt16(ordinal % 4), 1, ioCQ, 0x30001, 0x10001) }
    if let parameters { try rejects { try post(UInt16(ordinal % 4), 1, parameters, 0x30001, 0x10001) } }
    try issue(1, 0x30001, 0x10001, pointer: io)
    try post(0, 2, data, 32, 0, ns: 1, data: true)
    try complete(0, 0, data: true)
    try check(try ram.copy(at: data, count: 4096) == image[32 * 4096 ..< 33 * 4096])
    try check(try ram.copy(at: ioCQ + 16, count: 48).allSatisfy { $0 == 0xA5 })
    try check(try ram.copy(at: oldSQ, count: 4096) == submission && ram.copy(at: oldCQ, count: 4096) == completion)
    try check(try ram.copy(at: output, count: 4096) == prior)
    try set(0x14, 0)
    try set(0x14, 0x460001)
    ordinal = 0
    try issue(9, 7)
    try issue(5, 0x30001, 3, pointer: ioCQ)
    try bus.write(board.devices["ans"]!.base + 0x44, size: 4, value: 0)
    _ = try VPhoneRTKitDiagnostic(bus, .storage).start()
    try check(try read(0x1C) == 0 && !bus.irq)
    try rejects { try set(0x2490C, 0) }
    try configure()
    try set(0x28, admin, 8)
    try set(0x14, 0x460001)
    ordinal = 0
    try issue(9, 7)
    try issue(5, 0x30001, 3, pointer: ioCQ)
    try issue(1, 0x30001, 0x10001, pointer: io)
    // Exercise every possible head, including zero, with a single
    // interrupt per group. Check the older slots after each overwrite.
    let order: [UInt16] = [2, 0, 1]
    let events = bus.events
    for (group, head) in [3, 2, 1, 0].enumerated() {
        try set(0x0C, 1)
        for (index, tag) in order.enumerated() {
            let n = group * 3 + index
            try post(tag, 2, data, UInt32(n), 0, ns: 1, data: true)
            if index == 0 {
                try rejects { try set(0x100C, UInt64((n + 2) % 4)) }
            }
            for k in max(0, n - 3) ... n {
                try checkEntry(UInt64(k), order[k % 3], data: true)
            }
            try check(try !bus.irq && bus.events == events + group)
            try check(try ram.copy(at: data, count: 4096) == image[n * 4096 ..< (n + 1) * 4096])
        }
        try set(0x10, 1)
        try check(try bus.irq && bus.read(aic + VPhoneAIC2.event, size: 4) == 0x10000 | UInt64(irq))
        for tag in order {
            try set(0x28118, UInt64(tag))
            try check(try read(0x28120) == 0)
        }
        try rejects { try set(0x100C, 4) }
        try set(0x100C, UInt64(head))
        try bus.write(mask, size: 4, value: 1 << (irq % 32))
        try check(try !bus.irq && bus.events == events + group + 1)
    }
    try post(2, 2, data, 12, 0, ns: 1, data: true)
    try complete(12, 2, data: true)
    try check(try ram.copy(at: data, count: 4096) == image[12 * 4096 ..< 13 * 4096])

    // Leave one completed read unacknowledged. A clock stop hides the
    // line but retains the CQ, while a power cut discards controller state.
    let gates = try board.powerPath("ans").compactMap(\.address)
    guard let leaf = gates.last else { throw TestFailure("Missing ANS gate") }
    let sart = board.storage.sart.base
    let asc = board.devices["ans"]!.base + 0x44
    try bus.write(sart + 64, size: 4, value: data >> 12)
    try bus.write(sart + 128, size: 4, value: 1)
    try bus.write(sart, size: 4, value: 255)
    let beforePowerChange = bus.events
    for (index, mode) in [(13, 4), (14, 0)] {
        try post(1, 2, data, UInt32(index), 0, ns: 1, data: true)
        try checkEntry(UInt64(index), 1, data: true)
        try check(try bus.irq && ram.copy(at: data, count: 4096) == image[index * 4096 ..< (index + 1) * 4096])
        let snapshot = try ram.copy(at: ram.base, count: ram.size)
        for parent in gates.dropLast() {
            try rejects { try bus.write(parent, size: 4, value: UInt64(mode)) }
            try check(try bus.read(parent, size: 4) == 0xFF && bus.irq)
        }
        try bus.write(leaf, size: 4, value: UInt64(mode))
        try check(try !bus.irq)
        for address in [asc, sart, base + 0x1300] { try rejects { _ = try bus.read(address, size: 4) } }
        try rejects { try set(0x100C, UInt64((index + 1) % 4)) }
        try bus.write(leaf, size: 4, value: 15)
        try check(try ram.copy(at: ram.base, count: ram.size) == snapshot)
        if mode == 4 {
            try check(try bus.irq && bus.events == beforePowerChange && bus.read(sart, size: 4) == 255)
            try check(try bus.read(asc, size: 4) == 16 && read(0x1300) == 0xDE71CE55 && read(0x1C) == 1)
            try complete(UInt64(index), 1, data: true)
        } else {
            try check(try !bus.irq && bus.events == beforePowerChange + 1 && bus.read(sart, size: 4) == 0)
            try check(try bus.read(asc, size: 4) == 0 && read(0x1300) == 0)
            try rejects { _ = try read(0x1C) }
        }
    }
    func restartQueues(staleHead: UInt64, block: Int) throws {
        try check(try !bus.irq && read(0x1300) == 0xDE71CE55 && read(0x1C) == 0)
        try check(try read(0x14) == 0 && read(0x28, 8) == 0 && read(0x24908) == 0)
        try rejects { try set(0x100C, staleHead) }
        try rejects { try set(0x24910, 1) }
        try rejects { try set(0x28118, 1) }
        try rejects { try set(0x14, 0x460001) }
        try configure()
        try set(0x28, admin, 8)
        try set(0x14, 0x460001)
        ordinal = 0
        try issue(9, 7)
        try issue(5, 0x30001, 3, pointer: ioCQ)
        try issue(1, 0x30001, 0x10001, pointer: io)
        try post(1, 2, data, UInt32(block), 0, ns: 1, data: true)
        try complete(0, 1, data: true)
        try check(try ram.copy(at: data, count: 4096) == image[block * 4096 ..< (block + 1) * 4096])
    }
    let peer = try VPhoneRTKitDiagnostic(bus, .storage)
    _ = try peer.start()
    try restartQueues(staleHead: 3, block: 15)
    try check(bus.events == beforePowerChange + 5)

    // Keep the ASC running and all PMGR switches active. A repeated
    // AP-on request must leave the pending completion alone.
    func requestAP(_ state: UInt64) throws {
        let request = 11 << 52 | state
        try peer.send(request)
        try check(try peer.receive() == .init(endpoint: 0, data: request))
    }
    try bus.write(sart + 64, size: 4, value: data >> 12)
    try bus.write(sart + 128, size: 4, value: 1)
    try bus.write(sart, size: 4, value: 255)
    try post(1, 2, data, 16, 0, ns: 1, data: true)
    try checkEntry(1, 1, data: true)
    try check(try bus.irq && ram.copy(at: data, count: 4096) == image[16 * 4096 ..< 17 * 4096])
    let pendingRead = try ram.copy(at: ram.base, count: ram.size)
    try requestAP(0x20)
    try check(try bus.irq && read(0x1C) == 1)
    try requestAP(0)
    try checkOffline()
    for gate in gates { try check(try bus.read(gate, size: 4) == 0xFF) }
    try check(try bus.read(asc, size: 4) == 16 && bus.read(sart, size: 4) == 255)
    try requestAP(0x20)
    try check(try !bus.irq && bus.events == beforePowerChange + 5)
    try check(try ram.copy(at: ram.base, count: ram.size) == pendingRead)
    try restartQueues(staleHead: 2, block: 17)
    try check(bus.events == beforePowerChange + 9)
    ram.invalidate()
    try rejects { _ = try read(0x1300) }
}
