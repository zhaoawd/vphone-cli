import Foundation

/// Each controller has independent media, DMA memory, queues and IRQs.
/// The Swift bus drives the normal comparison. In direct I/O mode the AP
/// uses the C board's queues, data and storage IRQ after controller enable.
final class VPhoneANSBoard {
    enum Mode: String, CaseIterable {
        case paired = "--native="
        case direct = "--native-io="
        case file = "--native-file="
        case startup = "--native-startup="
        case stepped = "--native-stepped="

        var guestIO: Bool { self != .paired }
        var fileBacked: Bool { self == .file || self == .startup || self == .stepped }
    }

    struct Report: Encodable {
        var bootStatus = [UInt64]()
        var rtkitReady = [Bool]()
        var serviceReady = [Bool]()
        var csts = [UInt64]()
        var commands = 0
        var reads = 0
        var interrupts = 0
        var firstComparedBytes = 0
        var firstMasked = false
        var guestIO: Bool?
        var fileReadBytes: UInt64?
        var startupReplies: Int?
        var steps: [Int]?
        var firstReadFileBytes: [UInt64]?
    }

    private let handle: OpaquePointer
    private let dma: UnsafeMutablePointer<UInt8>
    private let asc: VPhoneD16Device.Window
    private let mode: Mode
    private let delays: VPhoneANS2.Delays?
    private var elapsed = [0, 0, 0]
    private var guestIO: Bool { mode.guestIO }
    private var report = Report()
    private var masked = false
    private var enabled = false

    init(board: VPhoneD16Board, ram: VPhoneDeviceRAM, mode: Mode, path: String,
         delays: VPhoneANS2.Delays? = nil) throws {
        guard (mode == .stepped) == (delays != nil) else { throw VPhoneT8110Error("Invalid native ANS timing mode") }
        self.delays = delays
        guard let window = board.devices["ans"]?.windows.first,
              ram.size == VPhoneANSMemory.queueBytes + VPhoneANSMemory.payloadBytes else {
            throw VPhoneT8110Error("Missing native ANS diagnostic windows")
        }
        var config = vphone_t8110_board_config_t()
        config.dram_base = ram.base
        config.dram_size = UInt64(ram.size)
        config.headless_cpu_sink = true
        // Match the original 32-block diagnostic window. The standalone board
        // retains the H32 limit of 128 blocks for the sparse-media tests.
        config.ans_mdts = UInt8(VPhoneNVMMU.maxBlocks.trailingZeroBitCount)
        if let delays {
            config.ans_timing = .init(enabled: true, boot_steps: delays.boot, enable_steps: delays.enable,
                                      first_read_steps: delays.firstRead)
            report.firstReadFileBytes = []
        }
        let media = try T8110Lab.readMedia(path, requireNamespace: mode.fileBacked)
        let created: OpaquePointer?
        if mode.fileBacked {
            created = path.withCString { file in
                var disk = config
                disk.ans_disk_path = file
                disk.ans_disk_readonly = true
                return vphone_t8110_board_create(&disk, nil, 0)
            }
        } else {
            created = vphone_t8110_board_create(&config, nil, 0)
        }
        guard let native = created else {
            throw VPhoneT8110Error("Could not create native ANS board")
        }
        let memory = vphone_t8110_board_ram(native)
        let attached = mode.fileBacked || media.image.withUnsafeBytes {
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
        self.mode = mode
        memset(dma + VPhoneANSMemory.queueBytes, 0xA5, VPhoneANSMemory.payloadBytes)
    }

    deinit { vphone_t8110_board_destroy(handle) }

    var guestDMA: UnsafeRawPointer? { guestIO ? UnsafeRawPointer(dma) : nil }
    var prebooted: Bool { mode == .startup }
    private var drivesStartup: Bool { prebooted || mode == .stepped }

    private var pending: Bool { vphone_t8110_aic2_is_pending(vphone_t8110_board_aic2(handle)) }

    func interrupt(reference: Bool) throws -> Bool {
        guard guestIO, enabled else { return reference }
        let line = pending
        guard line == reference else { throw VPhoneT8110Error("Native ANS interrupt diverged from reference") }
        return line
    }

    private var stats: vphone_t8110_board_stats_t {
        var value = vphone_t8110_board_stats_t()
        vphone_t8110_board_get_stats(handle, &value)
        return value
    }

    // Before either doorbell, copy only the driver-owned fields from
    // guest memory to the other controller. Neither side receives the
    // other controller's completions, Identify results or data.
    func prepare(_ address: UInt64, nvme: UInt64, tag: UInt64, ram: VPhoneDeviceRAM) throws {
        let admin = address == nvme + 0x2490C
        guard admin || address == nvme + 0x24910 else { return }
        guard tag < 4, enabled, !pending else { throw VPhoneT8110Error("Unexpected native ANS submission") }
        func copy(_ offset: Int, _ count: Int) throws {
            if guestIO {
                try ram.store(Data(bytes: dma + offset, count: count), at: ram.base + UInt64(offset))
            } else {
                ram.withReadOnlyMapping { bytes in
                    _ = memcpy(dma + offset, bytes + offset, count)
                }
            }
        }
        let base = admin ? 0 : 0x4000
        try copy(base + Int(tag) * 64, 64)
        try copy(base + 0x2000 + Int(tag) * 128, 128)
        if !admin { try copy(0x8000, VPhoneNVMMU.page) }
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

    // The stepped board accepts the first command at the doorbell but
    // cannot touch the file, DMA window, CQ or IRQ until its final step.
    private func checkRead(_ ram: VPhoneDeviceRAM) throws {
        let state = stats
        if let delays, report.reads == 0 {
            report.firstReadFileBytes?.append(state.ans_file_read_bytes)
            if elapsed[2] < delays.firstRead {
                let offset = VPhoneANSMemory.queueBytes
                guard !pending, state.ans_nvme_reads == 0, state.ans_file_read_bytes == 0,
                      ram.withReadOnlyMapping({ bytes in
                          memcmp(dma + 0x5000, bytes + 0x5000, 64) == 0 &&
                              memcmp(dma + offset, bytes + offset, VPhoneANSMemory.payloadBytes) == 0
                      }) else { throw VPhoneT8110Error("Early native ANS read at step \(elapsed[2])") }
                return
            }
            guard state.ans_file_read_bytes == 8192 else {
                throw VPhoneT8110Error("Incorrect native ANS first file read size")
            }
        }
        guard pending != masked, state.ans_nvme_reads == report.reads + 1 else {
            throw VPhoneT8110Error("Missing native ANS read completion")
        }
        report.reads += 1
    }

    func advance(phase: Int, ram: VPhoneDeviceRAM) throws {
        guard delays != nil else { return }
        guard vphone_t8110_board_advance_ans(handle) else {
            throw VPhoneT8110Error("Native ANS did not advance in phase \(phase)")
        }
        elapsed[phase] += 1
        if phase == 2 { try checkRead(ram) }
    }

    @discardableResult
    func access(_ address: UInt64, width: UInt32, store: Bool, value: UInt64,
                bus: VPhoneD16Bus, ram: VPhoneDeviceRAM) throws -> UInt64 {
        let nvme = bus.board.storage.nvme
        let line = UInt64(bus.board.storage.irq)
        let aic = bus.board.aic.base
        let rearm = store && address == aic + VPhoneAIC2.maskClear + 4 * (line / 32) && value == 1 << (line % 32)
        let claim = !store && address == aic + VPhoneAIC2.event && value == 0x10000 | line
        let mailbox = address >= asc.base && address - asc.base < asc.size
        guard mailbox || claim || rearm || (address >= nvme.base && address - nvme.base < nvme.size) else { return value }

        if store {
            let admin = address == nvme.base + 0x2490C
            let io = address == nvme.base + 0x24910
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
                if report.reads == 0 { report.firstMasked = masked }
                try checkRead(ram)
            }
            if admin || io { report.commands += 1 }
            if rearm && pending { throw VPhoneT8110Error("Native ANS IRQ remained pending after rearm") }
            return value
        }

        var observed: UInt64 = 0
        guard vphone_t8110_board_mmio_read(handle, address, width, &observed) else {
            throw VPhoneT8110Error("Native ANS read failed at \(String(address, radix: 16))")
        }
        if address == nvme.base + 0x1300 {
            let peer = try bus.coprocessor(.storage).service
            let state = stats
            // The H27 boot register reports a prebooted CPU. Track the
            // endpoint dependencies independently of that register.
            let ready = state.ans_rtkit_ready && state.ans_iop_power == 0x20 &&
                state.ans_ap_power == 0x20 && state.ans_endpoint1_started
            let booted = delays.map { ready && elapsed[0] == $0.boot } ?? true
            guard observed == (booted ? 0xDE71_CE55 : 0), state.ans_rtkit_version == (peer.version ?? 0),
                  state.ans_rtkit_ready == peer.endpointMapAcknowledged, state.ans_iop_power == peer.iopPower,
                  state.ans_ap_power == peer.apPower, state.ans_endpoint1_started == peer.started.contains(0x20),
                  ready == peer.ready else {
                throw VPhoneT8110Error("Native ANS initialization mismatch at sample \(report.bootStatus.count)")
            }
            if drivesStartup {
                // Keep the independent Swift readiness policy as a control.
                guard value == (ready ? observed : 0), !enabled, !pending,
                      ram.withReadOnlyMapping({ memcmp(dma, $0, ram.size) == 0 }) else {
                    throw VPhoneT8110Error("Unexpected ANS activity before controller setup")
                }
            }
            report.bootStatus.append(observed)
            report.rtkitReady.append(state.ans_rtkit_ready)
            report.serviceReady.append(ready)
        } else if address == nvme.base + 0x1C {
            let ready = enabled && elapsed[1] == (delays?.enable ?? 0)
            guard observed == (ready ? 1 : 0), !guestIO || value == observed else {
                throw VPhoneT8110Error("Native ANS CSTS mismatch")
            }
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
                if drivesStartup { report.startupReplies = (report.startupReplies ?? 0) + 1 }
            }
            guard observed & mask == value & mask else {
                throw VPhoneT8110Error("Native ANS response mismatch at \(String(address, radix: 16))")
            }
            if claim { report.interrupts += 1 }
        }
        if drivesStartup { return observed }
        // Other profiles keep the Swift boot status and ASC responses.
        return guestIO && !mailbox && address != nvme.base + 0x1300 ? observed : value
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

    func verify(reads: Int, blocks: Int) throws -> Report {
        let result = stats
        guard !enabled, !masked, !pending, report.reads == reads, report.firstComparedBytes == 8192,
              report.commands == 6 + reads, report.interrupts == report.commands,
              result.ans_nvme_cmds == report.commands, result.ans_nvme_reads == reads,
              result.ans_nvme_writes == 0, result.aic_events == report.interrupts,
              result.unhandled_mmio == 0 else { throw VPhoneT8110Error("Incomplete native ANS comparison") }
        if guestIO { report.guestIO = true }
        if let delays {
            guard elapsed == [Int(delays.boot), Int(delays.enable), Int(delays.firstRead)] else {
                throw VPhoneT8110Error("Native ANS retry count mismatch")
            }
            report.steps = elapsed
        }
        if drivesStartup, report.startupReplies != 5 || report.bootStatus.count != 8 + elapsed[0] {
            throw VPhoneT8110Error("Incomplete native ANS startup")
        }
        let expectedBytes = mode.fileBacked ? UInt64(blocks * VPhoneNVMMU.page) : 0
        guard result.ans_file_read_bytes == expectedBytes else {
            throw VPhoneT8110Error("Unexpected ANS namespace file read count")
        }
        if mode.fileBacked { report.fileReadBytes = result.ans_file_read_bytes }
        return report
    }
}
