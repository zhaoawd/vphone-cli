import Foundation
import Hypervisor

/// Each host thread owns one HVF vCPU. The condition protects all mutable
/// host state. It also serializes CPU startup and IPI MMIO/sysreg exits.
/// The only asynchronous HVF operation is cancellation via hv_vcpus_exit.
final class VPhoneClusterGuest: @unchecked Sendable {
    struct VolumeSlice: Encodable {
        let firstBlock, blocks: Int
        let crc32: UInt32
    }

    struct Core: Encodable {
        let id: Int
        let mpidr, received, value, earlyReturns: UInt64
        let waits: Int
        let storageBlocks: [Int]?
        var volume: VolumeSlice?
    }

    struct Report: Encodable {
        let profile = "D16AP with reference CPU start and immediate IPIs"
        let maxVCPUs: UInt32
        let rounds, local, global, acknowledged: Int
        let cores: [Core]
    }

    // An existing primary always stays on its owning thread. Never
    // capture its exit-state pointer in a detached worker.
    private struct Primary {
        let cpu: hv_vcpu_t
        let state: UnsafeMutablePointer<hv_vcpu_exit_t>
        let parameters: UInt64
        let blocks: Int?
        var volume: Volume?
    }

    private struct Volume {
        let base: UInt64
        let blocks: Int
        let slices: [VolumeSlice]
    }

    private let base: UInt64
    private let blocks: Int?
    private let volume: Volume?
    private static let page = VPhoneDeviceRAM.pageSize
    private static let rounds = 32
    private let layout: VPhoneCPUClusterLayout
    private let condition = NSCondition()
    private var control: VPhoneCPUStart
    private var owners = Set<hv_vcpu_t>()
    private var results = [Core]()
    private var failure: String?

    private init(_ layout: VPhoneCPUClusterLayout, base: UInt64, primary: Primary?) {
        self.layout = layout
        self.base = base
        blocks = primary?.blocks
        volume = primary?.volume
        control = VPhoneCPUStart(layout, resetVector: base)
    }

    static func run(_ board: VPhoneD16Board) throws -> Report {
        try requireHV(hv_vm_create(nil), "create SMP VM")
        defer { hv_vm_destroy() }
        return try run(board, base: 0x8_0100_0000, primary: nil)
    }

    static func compare(_ board: VPhoneD16Board, cpu: hv_vcpu_t, state: UnsafeMutablePointer<hv_vcpu_exit_t>,
                        storage: VPhoneANSGuest, staging: VPhoneD16BootStaging) throws -> Report {
        let base: UInt64 = 0x8_0300_0000
        let dma = storage.memory.dma
        guard dma.base + UInt64(dma.size) <= base, base + UInt64(3 * page) <= staging.descriptorBase,
              board.cpus.cores.first?.id == 0 else { throw VPhoneT8110Error("Unsupported SMP storage layout") }
        // All controller work is complete. No AP needs writable queues.
        try requireHV(hv_vm_protect(dma.base, dma.size, UInt64(HV_MEMORY_READ)), "seal ANS queues for SMP")
        if let volume = storage.volume, let layout = staging.handoff, storage.mode.checksVolumeOnCores {
            let bytes = try volume.verifiedReadback()
            let length = (bytes.count + page - 1) / page * page
            let limit = layout.ramBase + UInt64(layout.ramBytes)
            let cores = board.cpus.cores.count
            guard cores == 6, layout.top.isMultiple(of: UInt64(page)), layout.top <= limit,
                  UInt64(length) <= limit - layout.top else { throw VPhoneT8110Error("No room for SMP volume snapshot") }
            let memory = try VPhoneDeviceRAM(base: layout.top, size: length)
            try memory.store(bytes, at: memory.base)
            let count = volume.media.layout.partitionBlocks
            let slices = (0 ..< cores).map { id in
                let first = count * id / cores, end = count * (id + 1) / cores
                let range = (first * VPhoneNVMMU.page) ..< (end * VPhoneNVMMU.page)
                return VolumeSlice(firstBlock: first, blocks: end - first,
                                   crc32: VPhoneANSMedia.crc(volume.media.partition[range]))
            }
            if storage.mode == .volumeMismatch {
                // Change only the copy in the new mapping, before sealing it.
                guard slices[4].blocks > 0 else { throw VPhoneT8110Error("Empty CPU 4 volume slice") }
                let index = slices[4].firstBlock * VPhoneNVMMU.page
                try memory.store(Data([bytes[index] ^ 1]), at: memory.base + UInt64(index))
            }
            let snapshot = Volume(base: memory.base, blocks: count, slices: slices)
            let primary = Primary(cpu: cpu, state: state, parameters: 0, blocks: nil, volume: snapshot)
            return try memory.withReadOnlyMapping { raw in
                try requireHV(hv_vm_map(UnsafeMutableRawPointer(mutating: raw), memory.base, memory.size,
                                        UInt64(HV_MEMORY_READ)), "map read-only SMP volume")
                defer { hv_vm_unmap(memory.base, memory.size) }
                return try run(board, base: base, primary: primary)
            }
        }
        guard storage.volume == nil, (1 ... 64).contains(storage.report.blocks),
              storage.report.blocks <= rounds * board.cpus.cores.count else {
            throw VPhoneT8110Error("Unsupported SMP DeviceTree block count")
        }
        let primary = Primary(cpu: cpu, state: state, parameters: storage.memory.parameters.base, blocks: storage.report.blocks)
        return try run(board, base: base, primary: primary)
    }

    private static func run(_ board: VPhoneD16Board, base: UInt64, primary: Primary?) throws -> Report {
        var maximum: UInt32 = 0
        try requireHV(hv_vm_get_max_vcpu_count(&maximum), "get max vCPUs")
        guard maximum >= board.cpus.cores.count, vphone_d16_cluster_size() <= page else {
            throw VPhoneT8110Error("Not enough HVF CPUs or diagnostic code space")
        }
        let memory = try VPhoneDeviceRAM(base: base, size: 3 * page)
        try memory.store(Data(bytes: vphone_d16_cluster_code(), count: vphone_d16_cluster_size()), at: base)
        let header = base + UInt64(page)
        try memory.storeWord(board.cpus.start, at: header)
        try memory.storeWord(UInt64(board.cpus.cores.count), at: header + 8)
        try memory.storeWord(UInt64(rounds), at: header + 16)
        try memory.storeWord(primary?.parameters ?? 0, at: header + 24)
        if let volume = primary?.volume {
            try memory.storeWord(volume.base, at: header + 256)
            try memory.storeWord(UInt64(volume.blocks), at: header + 264)
        }
        for core in board.cpus.cores {
            let address = header + 32 + UInt64(core.id) * 16
            try memory.storeWord(UInt64(core.affinity), at: address)
            try memory.storeWord(core.implementation, at: address + 8)
        }

        return try memory.withReadOnlyMapping { bytes in
            let pointer = UnsafeMutableRawPointer(mutating: bytes)
            sys_icache_invalidate(pointer, page)
            try requireHV(hv_vm_map(pointer, base, memory.size, UInt64(HV_MEMORY_READ)), "map SMP RAM")
            defer { hv_vm_unmap(base, memory.size) }
            try requireHV(hv_vm_protect(base, page, UInt64(HV_MEMORY_READ | HV_MEMORY_EXEC)), "SMP code")
            let shared = header + UInt64(page)
            try requireHV(hv_vm_protect(shared, page, UInt64(HV_MEMORY_READ | HV_MEMORY_WRITE)), "SMP shared page")
            let report = try Self(board.cpus, base: base, primary: primary).start(maximum, primary: primary)
            try memory.guestWrite(at: shared, count: page)
            for core in report.cores {
                let value = try memory.word(at: shared + UInt64(core.id * 64))
                guard value == core.value else { throw VPhoneT8110Error("CPU \(core.id) store not visible") }
            }
            return report
        }
    }

    private func locked<T>(_ body: () throws -> T) rethrows -> T {
        condition.lock()
        defer { condition.unlock() }
        return try body()
    }

    private func cancel(_ reason: String) {
        locked {
            if failure == nil { failure = reason }
            condition.broadcast()
            var live = Array(owners)
            if !live.isEmpty {
                let count = UInt32(live.count)
                hv_vcpus_exit(&live, count)
            }
        }
    }

    private func start(_ maximum: UInt32, primary: Primary?) throws -> Report {
        let timerQueue = DispatchQueue(label: "vphone.d16.smp.timeout")
        let timer = DispatchSource.makeTimerSource(queue: timerQueue)
        timer.schedule(deadline: .now() + .seconds(5), repeating: .milliseconds(25))
        timer.setEventHandler { self.cancel("SMP watchdog expired") }
        timer.resume()
        let group = DispatchGroup()
        for core in layout.cores where primary == nil || core.id != 0 {
            group.enter()
            Thread.detachNewThread {
                defer { group.leave() }
                do {
                    let result = try self.runCPU(core)
                    self.locked { self.results.append(result) }
                } catch {
                    self.cancel("CPU \(core.id): \(error)")
                }
            }
        }
        if let primary {
            do {
                let result = try runCPU(layout.cores[0], primary: primary)
                locked { results.append(result) }
            } catch {
                cancel("CPU 0: \(error)")
            }
        }
        group.wait()
        timer.cancel()
        timerQueue.sync {}
        if let failure { throw VPhoneT8110Error(failure) }
        let count = layout.cores.count
        guard results.count == count, control.localRequests == Self.rounds * 4,
              control.globalRequests == Self.rounds * 2, control.acknowledgments == Self.rounds * count else {
            throw VPhoneT8110Error("Incomplete SMP run")
        }
        return Report(maxVCPUs: maximum, rounds: Self.rounds, local: control.localRequests,
                      global: control.globalRequests, acknowledged: control.acknowledgments,
                      cores: results.sorted { $0.id < $1.id })
    }

    private func wait(_ predicate: () throws -> Bool) throws {
        try locked {
            while failure == nil {
                if try predicate() { return }
                condition.wait()
            }
            throw VPhoneT8110Error("SMP canceled")
        }
    }

    private func runCPU(_ core: VPhoneCPUClusterLayout.Core, primary: Primary? = nil) throws -> Core {
        var cpu = primary?.cpu ?? 0
        var state = primary?.state
        if primary == nil { try requireHV(hv_vcpu_create(&cpu, &state, nil), "create SMP vCPU") }
        defer {
            _ = locked { owners.remove(cpu) }
            if primary == nil { hv_vcpu_destroy(cpu) }
        }
        guard let state else { throw VPhoneT8110Error("Missing vCPU exit state") }
        _ = locked { owners.insert(cpu) }
        try wait { try control.entry(core.id) != nil }

        func set(_ register: hv_reg_t, _ value: UInt64) throws {
            try requireHV(hv_vcpu_set_reg(cpu, register, value), "SMP register write")
        }
        func get(_ register: hv_reg_t) throws -> UInt64 {
            var value: UInt64 = 0
            try requireHV(hv_vcpu_get_reg(cpu, register, &value), "SMP register read")
            return value
        }

        let mpidr = UInt64(core.affinity) | 0x8000_0000
        let header = base + UInt64(Self.page)
        try requireHV(hv_vcpu_set_sys_reg(cpu, HV_SYS_REG_MPIDR_EL1, mpidr), "set SMP MPIDR")
        try requireHV(hv_vcpu_set_vtimer_mask(cpu, true), "mask SMP timer")
        try set(HV_REG_X0, header)
        try set(HV_REG_X1, header + UInt64(Self.page))
        try set(HV_REG_PC, base)
        try set(HV_REG_CPSR, 0x3C5)
        var waits = 0
        var previous: UInt64 = 0
        for _ in 0 ..< 2048 {
            let pending = try locked {
                guard failure == nil else { throw VPhoneT8110Error("SMP canceled") }
                return try control.pending(core.id)
            }
            try requireHV(hv_vcpu_set_pending_interrupt(cpu, HV_INTERRUPT_TYPE_FIQ, pending), "SMP FIQ")
            try requireHV(hv_vcpu_run(cpu), "run SMP CPU")
            let exit = state.pointee
            guard exit.reason == HV_EXIT_REASON_EXCEPTION else { throw VPhoneT8110Error("Unexpected SMP exit \(exit.reason)") }
            let pc = try get(HV_REG_PC)
            let esr = exit.exception.syndrome
            switch esr >> 26 & 63 {
            case 1:
                guard esr & 1 == 0 else { throw VPhoneT8110Error("Unexpected WFE") }
                waits += 1
                try wait { try control.pending(core.id) }
            case 0x24:
                let mmio = vphone_mmio_access(esr)
                guard mmio.valid, mmio.reg < 31 else { throw VPhoneT8110Error("Invalid SMP MMIO") }
                let gpr = hv_reg_t(rawValue: HV_REG_X0.rawValue + mmio.reg)
                let target = exit.exception.physical_address
                if mmio.store {
                    let value = try get(gpr)
                    try locked {
                        try control.write(target, width: mmio.width, value: value, cpu: core.id)
                        condition.broadcast()
                    }
                } else {
                    let value = try locked { try control.read(target, width: mmio.width) }
                    try set(gpr, vphone_mmio_load_result(mmio, value))
                }
            case 0x18:
                guard let register = VPhoneARM64SysRegister(esr: esr), register.gpr < 31 else {
                    throw VPhoneT8110Error("Unexpected SMP system register")
                }
                let gpr = hv_reg_t(rawValue: HV_REG_X0.rawValue + register.gpr)
                let value = try register.read ? 0 : get(gpr)
                let output = try locked {
                    let out = try control.access(register, cpu: core.id, value: value)
                    if !register.read { condition.broadcast() }
                    return out
                }
                if let output { try set(gpr, output) }
            case 0x16:
                let id = try get(HV_REG_X6), identity = try get(HV_REG_X3)
                let value = try get(HV_REG_X23), received = try get(HV_REG_X7)
                let expected = (Self.rounds - 1) * layout.cores.count + core.id + 1
                guard esr & 0xFFFF == 0, id == core.id, identity == mpidr,
                      received == Self.rounds, value == expected else {
                    let current = try locked { try control.pending(core.id) }
                    let info = "code=\(esr & 65535) id=\(id) MPIDR=\(identity) received=\(received) value=\(value)"
                    let event = "previous=0x\(String(previous, radix: 16)) waits=\(waits) FIQ=\(pending)/\(current)"
                    let actual = try get(HV_REG_X8), expectedWord = try get(HV_REG_X24)
                    throw VPhoneT8110Error("SMP assertion \(info) \(event) x8=\(actual) x24=\(expectedWord)")
                }
                let mask = try get(HV_REG_X27)
                if let volume {
                    let slice = volume.slices[core.id]
                    let crc = ~UInt32(truncatingIfNeeded: try get(HV_REG_X29))
                    guard mask == slice.blocks, crc == slice.crc32 else {
                        throw VPhoneT8110Error("ANS volume comparison failed")
                    }
                    return try Core(id: core.id, mpidr: identity, received: received, value: value,
                                    earlyReturns: get(HV_REG_X26), waits: waits, storageBlocks: nil, volume: slice)
                }
                let compared = (0 ..< UInt64.bitWidth).filter { mask & (UInt64(1) << $0) != 0 }
                let assigned = blocks.map { Array(stride(from: core.id, to: $0, by: layout.cores.count)) }
                guard compared == (assigned ?? []) else { throw VPhoneT8110Error("Wrong ANS block set on CPU \(core.id)") }
                return try Core(id: core.id, mpidr: identity, received: received, value: value,
                                earlyReturns: get(HV_REG_X26), waits: waits, storageBlocks: blocks == nil ? nil : compared)
            default:
                throw VPhoneT8110Error("SMP ESR 0x\(String(esr, radix: 16)) at 0x\(String(pc, radix: 16))")
            }
            previous = esr
            try set(HV_REG_PC, pc + 4)
        }
        throw VPhoneT8110Error("SMP exit budget exhausted")
    }
}
