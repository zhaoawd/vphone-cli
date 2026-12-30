import Foundation

extension VPhoneANS2.Delays {
    init(volumeOption: String) throws {
        let prefix = "--steps="
        let fields = volumeOption.dropFirst(prefix.count).split(separator: ",", omittingEmptySubsequences: false)
        // Five steps exercises the first value outside the guest's four retries.
        guard volumeOption.hasPrefix(prefix), fields.count == 3, fields.allSatisfy({ $0.utf8.count == 1 }),
              let boot = UInt32(fields[0]), boot <= 5, let enable = UInt32(fields[1]), enable <= 5,
              let read = UInt32(fields[2]), read <= 5 else {
            throw VPhoneT8110Error("Expected --steps=boot,enable,read with values 0...5")
        }
        self.init(boot: boot, enable: enable, firstRead: read)
    }
}

extension VPhoneANSGuest {
    // Observe the AP's existing MMIO. Only HVC 10 advances the controller.
    struct Timing: Encodable {
        var management: [Readiness.Sample]?
        var bootStatus = [UInt64]()
        var csts = [UInt64]()
        var adminOpcodes = [UInt8]()
        var adminEvents = [Int]()
        var steps = [0, 0, 0]
        var submitted = false
        var eventsAtMask: Int?
        var firstPolledBytes: Int?
        var firstBlocks: Int?
        var firstEvent: Int?
        var invalidated = false
        var firstHead: UInt64?
        var rearmed = false
        var firstComparedBytes: Int?

        mutating func observe(_ address: UInt64, store: Bool, value: UInt64,
                              bus: VPhoneD16Bus, guest: VPhoneANSGuest) throws {
            let nvme = bus.board.storage.nvme.base
            let aic = bus.board.aic.base
            let line = bus.board.storage.irq
            if !store, address == nvme + 0x1300 {
                try guest.verifyBeforeSetup()
                let asc = try bus.coprocessor(.storage)
                let peer = asc.service
                let prebooted = guest.volume?.native?.prebooted == true
                if guest.mode.storageProfile == .endpoint1, bootStatus.isEmpty {
                    if management == nil { management = [] }
                    let index = management?.count ?? 0
                    let expected: UInt64 = prebooted || (peer.ready && guest.delays?.boot == 0) ? 0xDE71_CE55 : 0
                    guard peer.storageProfile == .endpoint1, index < 8, peer.ready == (index == 7),
                          value == expected, bus.events == 1, try !bus.irq else {
                        throw VPhoneT8110Error("Unexpected ANS endpoint readiness at sample \(index)")
                    }
                    management?.append(.init(running: asc.running, iopPower: peer.iopPower, version: peer.version ?? 0,
                                             mapped: peer.endpointMapAcknowledged, apPower: peer.apPower, status: value,
                                             started: peer.started.contains(0x20)))
                }
                if peer.ready { bootStatus.append(value) }
                else if !prebooted, value != 0 { throw VPhoneT8110Error("ANS status before RTKit power") }
                return
            }
            if !store, address == nvme + 0x1C {
                csts.append(value)
                return
            }
            guard !rearmed else { return }
            if store, address == nvme + 0x2490C {
                let slot = adminOpcodes.count % 4
                let ram = guest.memory.dma
                let command = try ram.copy(at: ram.base + UInt64(slot * 64), count: 64)
                let opcodes: [UInt8] = [6, 6, 9, 10, 5, 1]
                guard !submitted, csts.last == 1, adminOpcodes.count < opcodes.count,
                      adminEvents.count == adminOpcodes.count, value == slot, command.u16(2) == slot,
                      command[0] == opcodes[adminOpcodes.count], try bus.irq else {
                    throw VPhoneT8110Error("Unexpected ANS admin submission or completion IRQ")
                }
                if adminOpcodes.count < 2 {
                    guard command.u32(4) == slot, command.u32(40) == 1 - slot else {
                        throw VPhoneT8110Error("Unexpected ANS Identify order")
                    }
                }
                adminOpcodes.append(command[0])
            } else if store, address == nvme + 0x0C {
                guard guest.mode == .volumeMasked, !submitted, adminEvents.count == 6, eventsAtMask == nil,
                      value == 1, bus.events == 7, try !bus.irq else {
                    throw VPhoneT8110Error("Unexpected ANS interrupt mask before first read")
                }
                eventsAtMask = bus.events
            } else if store, address == nvme + 0x24910 {
                guard !submitted, adminEvents.count == 6, value == 0 else {
                    throw VPhoneT8110Error("Unexpected initial ANS read doorbell")
                }
                submitted = true
                if guest.mode == .volumeMasked {
                    guard eventsAtMask == 7, try !bus.irq else {
                        throw VPhoneT8110Error("ANS first read submitted without masking")
                    }
                    if guest.delays?.firstRead != 0 { try checkPending(bus, guest) }
                } else if let volume = guest.volume, guest.delays?.firstRead == 0 {
                    try captureFirst(volume, bus, guest)
                } else {
                    try checkPending(bus, guest)
                }
            } else if !store, address == aic + VPhoneAIC2.event {
                guard value == 0x10000 | UInt64(line), bus.events == adminEvents.count + 2 else {
                    throw VPhoneT8110Error("Unexpected ANS completion event")
                }
                if submitted {
                    guard firstBlocks == (guest.volume == nil ? 32 : 2), firstEvent == nil else {
                        throw VPhoneT8110Error("ANS read IRQ before data and CQ")
                    }
                    firstEvent = bus.events
                } else {
                    guard adminOpcodes.count == adminEvents.count + 1 else {
                        throw VPhoneT8110Error("ANS admin IRQ without command")
                    }
                    adminEvents.append(bus.events)
                }
            } else if store, firstEvent != nil {
                if address == nvme + 0x28118, !invalidated, value == 0 {
                    invalidated = true
                } else if address == nvme + 0x100C, invalidated, firstHead == nil, value == 1 {
                    firstHead = value
                } else if address == aic + VPhoneAIC2.maskClear + UInt64(line / 32) * 4,
                          value == 1 << (line % 32), firstHead == 1, try !bus.irq {
                    rearmed = true
                } else {
                    throw VPhoneT8110Error("Unexpected ANS first completion acknowledgment")
                }
            }
        }

        mutating func pollFirst(_ checksum: UInt64, _ bus: VPhoneD16Bus, _ guest: VPhoneANSGuest) throws {
            guard guest.mode == .volumeMasked, let volume = guest.volume, submitted, eventsAtMask == bus.events,
                  firstPolledBytes == nil, firstBlocks == nil, firstEvent == nil,
                  let delays = guest.delays, steps[2] == delays.firstRead else {
                throw VPhoneT8110Error("Unexpected ANS masked first read")
            }
            try volume.capture(bus, guest.memory.dma, masked: true)
            firstPolledBytes = try volume.checkHeader(checksum)
            firstBlocks = 2
        }

        private mutating func captureFirst(_ volume: VPhoneANSVolume, _ bus: VPhoneD16Bus, _ guest: VPhoneANSGuest) throws {
            try volume.capture(bus, guest.memory.dma)
            firstBlocks = 2
        }

        private func checkPending(_ bus: VPhoneD16Bus, _ guest: VPhoneANSGuest) throws {
            let ram = guest.memory.dma
            guard try !bus.irq, bus.events == 7, firstBlocks == nil,
                  try ram.copy(at: ram.base + 0x5000, count: 64).allSatisfy({ $0 == 0 }) else {
                throw VPhoneT8110Error("Premature ANS read completion")
            }
            try guest.verifyPayload(through: 0)
        }

        mutating func wait(_ bus: VPhoneD16Bus, _ guest: VPhoneANSGuest, timeout: Bool) throws -> FirstRead? {
            let phase: Int
            if submitted {
                try checkPending(bus, guest)
                phase = 2
            } else {
                try guest.verifyBeforeSetup()
                guard bus.events == 1, try !bus.irq, adminOpcodes.isEmpty else {
                    throw VPhoneT8110Error("Early ANS command or IRQ during startup")
                }
                phase = csts.isEmpty ? 0 : 1
                let polls = phase == 0 ? bootStatus : Array(csts.dropFirst())
                guard polls.count == steps[phase] + 1, polls.last == 0 else {
                    throw VPhoneT8110Error("ANS wait without a matching status poll")
                }
            }
            if timeout {
                guard steps[phase] == 4 else { throw VPhoneT8110Error("Early ANS timeout") }
                let name = ["boot", "enable", "read"][phase]
                throw VPhoneT8110Error("EL1 ANS \(name) timeout after 4 steps")
            }
            guard steps[phase] < 4 else { throw VPhoneT8110Error("Exceeded ANS wait budget") }
            steps[phase] += 1
            try bus.advanceANS()
            try guest.volume?.native?.advance(phase: phase, ram: guest.memory.dma)
            if submitted, try bus.irq {
                guard guest.mode != .volumeMasked else { throw VPhoneT8110Error("ANS IRQ while masked") }
                if let volume = guest.volume {
                    try captureFirst(volume, bus, guest)
                    return nil
                }
                let first = try guest.firstRead()
                firstBlocks = first.blocks
                return first
            }
            return nil
        }
    }
}
