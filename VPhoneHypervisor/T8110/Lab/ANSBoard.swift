import Foundation

/// Replay the synthetic AP's storage MMIO against the in-process C board.
/// The Swift bus drives guest execution. Each controller has its own medium,
/// DMA memory, queues and interrupt state. Nothing from this board is
/// injected into the running guest.
final class VPhoneANSBoard {
    struct Report: Encodable {
        var bootStatus = [UInt64]()
        var rtkitReady = [Bool]()
        var csts = [UInt64]()
        var commands = 0
        var reads = 0
        var interrupts = 0
        var firstComparedBytes = 0
        var firstMasked = false
    }

    private let handle: OpaquePointer
    private let dma: UnsafeMutablePointer<UInt8>
    private let asc: VPhoneD16Device.Window
    private var report = Report()
    private var masked = false
    private var enabled = false

    init(board: VPhoneD16Board, ram: VPhoneDeviceRAM, media: VPhoneANSMedia) throws {
        guard let window = board.devices["ans"]?.windows.first,
              ram.size == VPhoneANSMemory.queueBytes + VPhoneANSMemory.payloadBytes else {
            throw VPhoneT8110Error("Missing native ANS diagnostic windows")
        }
        var config = vphone_t8110_board_config_t()
        config.dram_base = ram.base
        config.dram_size = UInt64(ram.size)
        config.headless_cpu_sink = true
        guard let native = vphone_t8110_board_create(&config, nil, 0) else {
            throw VPhoneT8110Error("Could not create native ANS board")
        }
        let memory = vphone_t8110_board_ram(native)
        let attached = media.image.withUnsafeBytes {
            vphone_t8110_board_attach_ans_disk_memory(native, $0.bindMemory(to: UInt8.self).baseAddress, $0.count, true)
        }
        guard attached, vphone_t8110_ram_size(memory) == config.dram_size,
              let pointer = vphone_t8110_ram_bytes(memory),
              vphone_t8110_board_mmio_write(native, board.aic.base + 0x14, 4, 1) else {
            vphone_t8110_board_destroy(native)
            throw VPhoneT8110Error("Could not set up native ANS board")
        }
        handle = native
        dma = pointer
        asc = window
        memset(dma + VPhoneANSMemory.queueBytes, 0xA5, VPhoneANSMemory.payloadBytes)
    }

    deinit { vphone_t8110_board_destroy(handle) }

    private var pending: Bool { vphone_t8110_aic2_is_pending(vphone_t8110_board_aic2(handle)) }

    private var stats: vphone_t8110_board_stats_t {
        var value = vphone_t8110_board_stats_t()
        vphone_t8110_board_get_stats(handle, &value)
        return value
    }

    // Copy only driver-owned command, TCB and PRP-list bytes. Never seed
    // native completions, Identify results or data from the Swift device.
    private func prepare(_ ram: VPhoneDeviceRAM, tag: UInt64, admin: Bool) throws {
        guard tag < 4, enabled, !pending else { throw VPhoneT8110Error("Unexpected native ANS submission") }
        let base = admin ? 0 : 0x4000
        ram.withReadOnlyMapping { bytes in
            let slot = Int(tag)
            let sq = base + slot * 64
            let tcb = base + 0x2000 + slot * 128
            memcpy(dma + sq, bytes + sq, 64)
            memcpy(dma + tcb, bytes + tcb, 128)
            if !admin { memcpy(dma + 0x8000, bytes + 0x8000, VPhoneNVMMU.page) }
        }
    }

    private func checkAdmin(_ ram: VPhoneDeviceRAM, tag: UInt64) throws {
        let offset = 0x1000 + 16 * Int(tag)
        let entry = Data(bytes: dma + offset, count: 16)
        guard pending, entry == (try ram.copy(at: ram.base + UInt64(offset), count: 16)) else {
            throw VPhoneT8110Error("Native ANS admin completion mismatch at command \(report.commands)")
        }
        // The two model names differ. Compare the fields consumed by the AP.
        if report.commands == 0 {
            let page = Data(bytes: dma + 0xA000, count: 4096)
            guard page.u32(516) == 1, page[77] == VPhoneNVMMU.maxBlocks.trailingZeroBitCount else {
                throw VPhoneT8110Error("Native ANS controller Identify mismatch")
            }
        } else if report.commands == 1 {
            let page = Data(bytes: dma + 0xB000, count: 4096)
            guard page == (try ram.copy(at: ram.base + 0xB000, count: 4096)) else {
                throw VPhoneT8110Error("Native ANS namespace Identify mismatch")
            }
        }
    }

    func observe(_ address: UInt64, width: UInt32, store: Bool, value: UInt64,
                 bus: VPhoneD16Bus, ram: VPhoneDeviceRAM) throws {
        let nvme = bus.board.storage.nvme
        let line = UInt64(bus.board.storage.irq)
        let aic = bus.board.aic.base
        let rearm = store && address == aic + VPhoneAIC2.maskClear + 4 * (line / 32) && value == 1 << (line % 32)
        let claim = !store && address == aic + VPhoneAIC2.event && value == 0x10000 | line
        let mailbox = address >= asc.base && address - asc.base < asc.size
        guard mailbox || claim || rearm || (address >= nvme.base && address - nvme.base < nvme.size) else { return }

        if store {
            let admin = address == nvme.base + 0x2490C
            let io = address == nvme.base + 0x24910
            if admin || io { try prepare(ram, tag: value, admin: admin) }
            guard vphone_t8110_board_mmio_write(handle, address, width, value) else {
                throw VPhoneT8110Error("Native ANS write failed at \(String(address, radix: 16))")
            }
            if address == nvme.base + 0x14 { enabled = value & 1 != 0 }
            if address == nvme.base + 0x0C { masked = true }
            if address == nvme.base + 0x10 {
                guard masked, pending else { throw VPhoneT8110Error("Missing native ANS unmask IRQ") }
                masked = false
            }
            if admin { try checkAdmin(ram, tag: value) }
            if io {
                // H27 finishes the transfer during the doorbell write, even
                // when the independent Swift controller still has steps left.
                guard pending != masked, stats.ans_nvme_reads == report.reads + 1 else {
                    throw VPhoneT8110Error("Native ANS read not posted at doorbell")
                }
                if report.reads == 0 { report.firstMasked = masked }
                report.reads += 1
            }
            if admin || io { report.commands += 1 }
            if rearm && pending { throw VPhoneT8110Error("Native ANS IRQ remained pending after rearm") }
            return
        }

        var observed: UInt64 = 0
        guard vphone_t8110_board_mmio_read(handle, address, width, &observed) else {
            throw VPhoneT8110Error("Native ANS read failed at \(String(address, radix: 16))")
        }
        if address == nvme.base + 0x1300 {
            let mapped = try bus.coprocessor(.storage).service.endpointMapAcknowledged
            let ready = stats.ans_rtkit_ready
            guard observed == 0xDE71_CE55, ready == mapped else {
                throw VPhoneT8110Error("Native ANS preboot or RTKit map mismatch")
            }
            report.bootStatus.append(observed)
            report.rtkitReady.append(ready)
        } else if address == nvme.base + 0x1C {
            guard observed == (enabled ? 1 : 0) else { throw VPhoneT8110Error("Native ANS CSTS mismatch") }
            report.csts.append(observed)
        } else {
            // The AP tests FIFO full/empty and endpoint fields. The C board
            // includes the pre-pop count in the high word of the endpoint.
            var mask = UInt64.max
            if address == asc.base + 0x8110 { mask = 1 << 16 }
            if address == asc.base + 0x8114 { mask = 1 << 17 }
            if address == asc.base + 0x8838 {
                mask = 0xFF
                guard (observed >> 52) & 15 == 1 else { throw VPhoneT8110Error("Native ANS FIFO count mismatch") }
            }
            guard observed & mask == value & mask else {
                throw VPhoneT8110Error("Native ANS response mismatch at \(String(address, radix: 16))")
            }
            if claim { report.interrupts += 1 }
        }
    }

    func capture(slot: Int, lba: Int, count: Int, completion: Data, window: Data) throws -> Data {
        let cq = Data(bytes: dma + 0x5000 + slot * 16, count: 16)
        guard cq == completion else { throw VPhoneT8110Error("Native ANS CQ mismatch at LBA \(lba)") }
        let payload = Data(bytes: dma + VPhoneANSMemory.queueBytes, count: VPhoneANSMemory.payloadBytes)
        guard payload == window else { throw VPhoneT8110Error("Native ANS DMA mismatch at LBA \(lba)") }
        let bytes = count * VPhoneNVMMU.page
        if lba == 0 { report.firstComparedBytes = bytes }
        return payload.prefix(bytes)
    }

    func verify(reads: Int) throws -> Report {
        let result = stats
        guard !enabled, !masked, !pending, report.reads == reads, report.firstComparedBytes == 8192,
              report.commands == 6 + reads, report.interrupts == report.commands,
              result.ans_nvme_cmds == report.commands, result.ans_nvme_reads == reads,
              result.ans_nvme_writes == 0, result.aic_events == report.interrupts,
              result.unhandled_mmio == 0 else { throw VPhoneT8110Error("Incomplete native ANS comparison") }
        return report
    }
}
