import Foundation

/// Independent observer of the EL1 diagnostic's one-at-a-time reads.
/// Only bytes captured from the device's DMA window enter the readback.
final class VPhoneANSVolume {
    struct Report: Encodable {
        let layout: VPhoneANSMedia.Layout
        let queues: VPhoneANSGuest.Report.Queues
        let ioReads, ioBlocks, cqWraps, firstContainerEvent, lastReadBlocks, partitionBytes: Int
        let crc32: UInt32
        let native: VPhoneANSBoard.Report?
        let metadata: VPhoneANSMetadata.Report?
        let mount: VPhoneANSMount.Report?
    }

    private enum Phase { case idle, waiting, polled, posted, delivered, invalidated, acknowledged, stopped, verified }
    private var phase = Phase.idle
    private var completed = 0
    private var transferred = 0
    private var firstContainerEvent: Int?
    private var lastReadBlocks = 0
    private var headerChecked = false
    private var window = Data(repeating: 0xA5, count: VPhoneANSMemory.payloadBytes)
    private var readback = Data()
    let media: VPhoneANSMedia
    let metadata: VPhoneANSMetadata?
    let mount: VPhoneANSMount?
    private let linearReads: Int
    var reads: Int { linearReads + metadataReads + (mount?.report.ioReads ?? 0) }
    var native: VPhoneANSBoard?

    init(_ media: VPhoneANSMedia, metadata: VPhoneANSMetadata? = nil, mount: VPhoneANSMount? = nil) {
        self.media = media
        self.metadata = metadata
        self.mount = mount
        let max = VPhoneNVMMU.maxBlocks
        linearReads = 4 + (media.layout.partitionBlocks - 1 + max - 1) / max
    }

    private var metadataReads: Int { metadata?.reads ?? 0 }

    private var extent: (lba: Int, count: Int) {
        if let request = mount?.extent { return (media.layout.firstLBA + request.block, request.count) }
        if let metadata, (3 ..< 3 + metadata.reads).contains(completed) {
            return (media.layout.firstLBA + metadata.block(at: completed - 3), 1)
        }
        let linear = completed < 3 ? completed : completed - metadataReads - (mount?.report.ioReads ?? 0)
        switch linear {
        case 0: return (0, 2) // PMBR and primary GPT header
        case 1: return (2, 4)
        case 2: return (media.layout.namespaceBlocks - 5, 5)
        case 3: return (media.layout.firstLBA, 1) // Probe NXSB before reading the rest of the container
        default:
            let offset = 1 + (linear - 4) * VPhoneNVMMU.maxBlocks
            return (media.layout.firstLBA + offset, min(VPhoneNVMMU.maxBlocks, media.layout.partitionBlocks - offset))
        }
    }

    func observe(_ address: UInt64, store: Bool, value: UInt64, bus: VPhoneD16Bus, ram: VPhoneDeviceRAM) throws {
        let nvme = bus.board.storage.nvme.base
        let aic = bus.board.aic.base, irq = UInt64(bus.board.storage.irq)
        let slot = completed % 4
        if store, address == nvme + 0x24910 {
            guard phase == .idle, completed < reads, bus.events == 7 + completed, value == slot,
                  completed == 0 || headerChecked else { throw VPhoneT8110Error("Unexpected ANS volume doorbell") }
            let sq = try ram.copy(at: ram.base + 0x4000 + UInt64(slot * 64), count: 64)
            let payload = ram.base + UInt64(VPhoneANSMemory.queueBytes)
            let (lba, count) = extent
            let second = count == 1 ? 0 : count == 2 ? payload + 4096 : ram.base + 0x8000
            guard sq[0] == 2, sq.u16(2) == slot, sq.u32(4) == 1, sq.u64(24) == payload, sq.u64(32) == second,
                  sq.u64(40) == lba, sq.u32(48) == count - 1 else {
                throw VPhoneT8110Error("Unexpected ANS volume command at read \(completed)")
            }
            if count > 2 {
                let list = try ram.copy(at: second, count: (count - 1) * 8)
                for i in 1 ..< count where list.u64((i - 1) * 8) != payload + UInt64(i * 4096) {
                    throw VPhoneT8110Error("Unexpected ANS volume PRP at page \(i)")
                }
            }
            phase = .waiting
            if completed != 0 { try capture(bus, ram) }
            return
        }
        guard phase != .stopped && phase != .verified, completed > 0 || phase != .idle else { return }
        if !store, address == aic + VPhoneAIC2.event {
            guard phase == .posted, value == 0x10000 | irq, bus.events == 8 + completed else {
                throw VPhoneT8110Error("Unexpected ANS volume IRQ")
            }
            if completed == 3 { firstContainerEvent = bus.events }
            phase = .delivered
        } else if store, address == nvme + 0x10, phase == .polled, value == 1, bus.events == 7, try bus.irq {
            phase = .posted
        } else if store, address == nvme + 0x28118, phase == .delivered, value == slot {
            phase = .invalidated
        } else if store, address == nvme + 0x100C, phase == .invalidated, value == (slot + 1) % 4 {
            phase = .acknowledged
        } else if store, address == aic + VPhoneAIC2.maskClear + 4 * (irq / 32),
                  phase == .acknowledged, value == 1 << (irq % 32), try !bus.irq {
            completed += 1
            phase = .idle
        } else if store, address == nvme + 0x14, value == 0, completed == reads, phase == .idle {
            phase = .stopped
        } else if store {
            throw VPhoneT8110Error("Unexpected ANS volume write during read \(completed)")
        }
    }

    // Called before injecting the IRQ. Only the first request can be deferred.
    func capture(_ bus: VPhoneD16Bus, _ ram: VPhoneDeviceRAM, masked: Bool = false) throws {
        guard phase == .waiting, try bus.irq != masked, bus.events == completed + 7 else {
            throw VPhoneT8110Error("Missing ANS volume completion")
        }
        let slot = completed % 4
        let cq = try ram.copy(at: ram.base + 0x5000 + UInt64(slot * 16), count: 16)
        let (lba, count) = extent
        let page = VPhoneNVMMU.page
        let bytes = try ram.copy(at: ram.base + UInt64(VPhoneANSMemory.queueBytes), count: window.count)
        window.replaceSubrange(0 ..< count * page, with: media.image[lba * page ..< (lba + count) * page])
        guard cq.u32(0) == 0, cq.u16(10) == 1, cq.u16(12) == slot, cq.u16(14) == 1 - (completed / 4) % 2,
              bytes == window else { throw VPhoneT8110Error("ANS volume CQ or DMA mismatch at LBA \(lba)") }
        let paired = try native?.capture(slot: slot, lba: lba, count: count, completion: cq, window: bytes)
        if completed >= 3 {
            let data = paired ?? bytes.prefix(count * page)
            if let mount, mount.extent != nil {
                try mount.capture(data)
            } else if let metadata, completed < 3 + metadata.reads {
                try metadata.capture(data, index: completed - 3)
            } else {
                readback.append(data)
            }
        }
        transferred += count
        lastReadBlocks = count
        phase = masked ? .polled : .posted
    }

    func nextMountRead(ordinal: UInt64, crc: UInt64, event: Int, deadline: DispatchTime) throws -> (block: Int, count: Int)? {
        guard let mount, metadata == nil, headerChecked, phase == .idle,
              ordinal == completed, event == completed + 7, completed == 3 + mount.report.ioReads else {
            throw VPhoneT8110Error("Unexpected ANS mount checkpoint")
        }
        return try mount.next(crc, event: event, deadline: deadline)
    }

    func checkHeader(_ checksum: UInt64) throws -> Int {
        let bytes = 2 * VPhoneNVMMU.page
        let polled = phase == .polled && completed == 0
        guard polled || (phase == .idle && completed == 1), !headerChecked,
              checksum == VPhoneANSMedia.crc(window.prefix(bytes)) else {
            throw VPhoneT8110Error("Incomplete EL1 ANS volume header check")
        }
        // Only the check after IRQ acknowledgment permits reuse of the window.
        if !polled { headerChecked = true }
        return bytes
    }

    func verify(_ checksum: UInt64, bytes: UInt64, queues: VPhoneANSGuest.Report.Queues) throws -> Report {
        guard phase == .stopped, completed == reads, mount?.finished != false,
              transferred == media.layout.namespaceBlocks + metadataReads + (mount?.report.ioBlocks ?? 0),
              metadata == nil || metadata?.report != nil,
              headerChecked, let firstContainerEvent, bytes == readback.count, readback == media.partition,
              checksum == media.layout.partitionCRC32 else { throw VPhoneT8110Error("Incomplete ANS volume readback") }
        let comparison = try native?.verify(reads: reads, blocks: transferred)
        phase = .verified
        return Report(layout: media.layout, queues: queues, ioReads: completed, ioBlocks: transferred,
                      cqWraps: completed / 4, firstContainerEvent: firstContainerEvent, lastReadBlocks: lastReadBlocks,
                      partitionBytes: readback.count, crc32: UInt32(checksum), native: comparison,
                      metadata: metadata?.report, mount: mount?.report)
    }

    func verifiedReadback() throws -> Data {
        guard phase == .verified else { throw VPhoneT8110Error("Unverified ANS volume") }
        return readback
    }

    func save(_ path: String) throws {
        do {
            try verifiedReadback().write(to: URL(fileURLWithPath: path), options: .withoutOverwriting)
        } catch CocoaError.fileWriteFileExists {
            throw VPhoneT8110Error("ANS readback already exists")
        }
    }
}

extension VPhoneD16Diagnostic {
    /// AIC event ordinals at the guest's existing UART markers. Only
    /// the first frame is recorded. No additional MMIO is issued.
    struct DeviceEvents: Encodable {
        let lastRead: Int
        var firstCompute, firstDraw, firstSwap: Int?

        mutating func observe(_ marker: UInt64, _ bus: VPhoneD16Bus, route: FrameRoute) throws {
            guard firstSwap == nil else { return }
            let graphics = try bus.coprocessor(.graphics).service
            let display = try bus.coprocessor(.display)
            guard graphics.version == 12, graphics.canNotify, graphics.started == [0x20, 0x21] else {
                throw VPhoneT8110Error("Missing G14 endpoints after ANS completion")
            }
            let event = UInt64(bus.lastEvent)
            if firstCompute == nil, marker == 0x47, !display.running,
               event == 0x10000 | route.graphicsIRQ, bus.events == lastRead + 1 {
                firstCompute = bus.events
            } else if firstCompute != nil, firstDraw == nil, marker == 0x52, !display.running,
                      event == 0x10000 | route.graphicsIRQ, bus.events == lastRead + 2 {
                firstDraw = bus.events
            } else if firstDraw != nil, marker == 0x50, display.service.ready, display.service.version == 12,
                      display.service.started == [0x20, 0x37], event == 0x10000 | route.displayIRQ,
                      bus.events == lastRead + 3 {
                firstSwap = bus.events
            } else {
                throw VPhoneT8110Error("Unexpected G14 or DCP state at event \(bus.events)")
            }
        }
    }
}
