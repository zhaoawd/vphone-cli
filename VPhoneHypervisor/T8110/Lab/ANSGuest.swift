import Foundation
import Hypervisor
import zlib

/// Read a D16AP tree or a disposable GPT volume. EL1 writes just the
/// queue, TCB and PRP list area. Only the controller fills payload pages.
struct VPhoneANSGuest {
    enum Window: String {
        case asc, nvme
        var offset: UInt64 { self == .asc ? 32 : 40 }
    }

    enum Mode: String, CaseIterable {
        case read = "storage"
        case queues = "storage-queues"
        case stage = "storage-stage"
        case padding = "storage-stage-padding"
        case smp = "storage-smp"
        case reopen = "storage-smp-reopen"
        case handoff = "storage-handoff"
        case range = "storage-handoff-range"
        case batch = "storage-batch"
        case tree = "storage-tree"
        case wrap = "storage-wrap"
        case route = "storage-route"
        case startup = "storage-startup"
        case readiness = "storage-readiness"
        case lateIOP = "storage-readiness-late-iop"
        case timing = "storage-timing"
        case volume = "storage-volume"
        case volumeEndpoint = "storage-volume-endpoint"
        case volumeAPFirst = "storage-volume-ap-first"
        case volumeMasked = "storage-volume-masked"
        case volumeSMP = "storage-volume-smp"
        case volumeMismatch = "storage-volume-smp-mismatch"
        case timingRange = "storage-timing-range"
        case bootTimeout = "storage-timing-timeout-boot"
        case enableTimeout = "storage-timing-timeout-enable"
        case readTimeout = "storage-timing-timeout-read"
        case wrongASC = "storage-startup-wrong-asc"
        case wrongNVMe = "storage-startup-wrong-nvme"
        case fourBatches = "storage-four-batches"
        case wrongIRQ = "storage-route-mailbox"
        case wrongBank = "storage-route-bank"
        case wrongBit = "storage-route-bit"
        case firstGFX = "storage-route-gfx-first"
        case gfxBank = "storage-route-gfx-bank"
        case gfxBit = "storage-route-gfx-bit"
        case firstDCP = "storage-route-dcp-first"
        case dcpBank = "storage-route-dcp-bank"
        case dcpBit = "storage-route-dcp-bit"

        var control: (role: VPhoneRTKit.Role, field: RouteControl.Field)? {
            switch self {
            case .wrongIRQ: (.storage, .event)
            case .wrongBank: (.storage, .bank)
            case .wrongBit: (.storage, .bit)
            case .firstGFX: (.graphics, .event)
            case .gfxBank: (.graphics, .bank)
            case .gfxBit: (.graphics, .bit)
            case .firstDCP: (.display, .event)
            case .dcpBank: (.display, .bank)
            case .dcpBit: (.display, .bit)
            default: nil
            }
        }
        var wrongWindow: Window? {
            switch self {
            case .wrongASC: .asc
            case .wrongNVMe: .nvme
            default: nil
            }
        }
        var requiresFrame: Bool { control != nil && control?.role != .storage }
        var storageProfile: VPhoneRTKit.StorageProfile {
            self == .volumeEndpoint || self == .volumeAPFirst || self == .volumeMasked || checksVolumeOnCores
                ? .endpoint1 : .management
        }
        var checksVolumeOnCores: Bool { self == .volumeSMP || self == .volumeMismatch }
        var usesVolume: Bool { self == .volume || storageProfile == .endpoint1 }
        var delays: VPhoneANS2.Delays? {
            switch self {
            case .timing, .volume, .volumeEndpoint, .volumeAPFirst, .volumeMasked, .volumeSMP, .volumeMismatch,
                 .timingRange, .bootTimeout, .enableTimeout, .readTimeout:
                .init(boot: self == .bootTimeout ? 5 : 2, enable: self == .enableTimeout ? 5 : 3,
                      firstRead: self == .readTimeout ? 5 : 4)
            default: nil
            }
        }
        var checksReadiness: Bool { self == .readiness || self == .lateIOP }
        var differentRAM: Bool { self == .range || self == .timingRange }
        var checksStartup: Bool { self == .startup || checksReadiness || delays != nil || wrongWindow != nil }
        var checksIRQ: Bool { self == .route || checksStartup || self == .fourBatches || control != nil }
        var wraps: Bool { self == .wrap || (checksIRQ && !usesVolume) }
        var walksTree: Bool { self == .tree || wraps }
        // Only the first post uses a PRP list. Each remaining post
        // transfers a pair of pages in reverse physical order.
        var batchCount: Int { self == .fourBatches ? 4 : wraps ? 2 : 1 }
        var trailingBlocks: Int { (3 * batchCount - 1) * 2 }
        var batchesReads: Bool { self == .batch || walksTree }
        var usesHandoff: Bool { self == .handoff || self == .range || batchesReads }
        var reopens: Bool { self == .reopen || usesHandoff }
        var comparesOnCores: Bool { self == .smp || (reopens && self != .range) }
        var stages: Bool { self == .stage || self == .padding || self == .range || comparesOnCores }
        var supportsFrames: Bool {
            if delays != nil { return self == .timing || (usesVolume && self != .volumeMismatch) }
            return self == .queues || self == .stage || (comparesOnCores && control?.role != .storage && wrongWindow == nil)
        }
    }

    // The synthetic guest consumes the same three words for each device.
    // Only one descriptor word changes. The tree and AIC remain untouched.
    struct RouteControl {
        enum Field: UInt64 { case bank, bit, event }
        let role: VPhoneRTKit.Role
        let field: Field
        let irq, bank, bit, event, supplied: UInt64

        static func lines(_ role: VPhoneRTKit.Role, _ board: VPhoneD16Board) throws -> (first: UInt64, selected: UInt64) {
            let index = role == .storage ? 4 : 2
            guard let lines = board.devices[role.rawValue]?.interrupts, lines.count == (role == .storage ? 5 : 4),
                  lines[0] != lines[index], lines[0] < VPhoneAIC2.lineCount, lines[index] < VPhoneAIC2.lineCount,
                  role != .storage || lines[index] == board.storage.irq else {
                throw VPhoneT8110Error("Unexpected D16 interrupt list for \(role.rawValue)")
            }
            return (UInt64(lines[0]), UInt64(lines[index]))
        }

        init(role: VPhoneRTKit.Role, field: Field, board: VPhoneD16Board) throws {
            self.role = role
            self.field = field
            let lines = try Self.lines(role, board)
            irq = lines.selected
            bank = board.aic.base + VPhoneAIC2.maskClear + 4 * (irq / 32)
            bit = 1 << (irq % 32)
            event = 0x10000 | irq
            switch field {
            case .event: supplied = 0x10000 | lines.first
            case .bank:
                guard irq / 32 + 1 < VPhoneAIC2.lineCount / 32 else { throw VPhoneT8110Error("No adjacent AIC bank") }
                supplied = bank + 4
            case .bit:
                guard lines.first / 32 == irq / 32 else { throw VPhoneT8110Error("Different AIC banks") }
                supplied = 1 << (lines.first % 32)
            }
        }

        func substitute(in ram: VPhoneDeviceRAM, at address: UInt64) throws {
            guard try ram.word(at: address) == bank, try ram.word(at: address + 8) == bit,
                  try ram.word(at: address + 16) == event else {
                throw VPhoneT8110Error("Unexpected \(role.rawValue) route before the control")
            }
            try ram.storeWord(supplied, at: address + field.rawValue * 8)
        }
    }

    struct Report: Encodable {
        struct Queues: Encodable {
            let requestDW11, setDW0, getDW0: UInt32
        }
        struct Reopen: Encodable {
            let opcodes, phases: [Int]
            let submissions, completions: [Int] // Byte offsets relative to DMA RAM
            let blocks: [Int]
        }
        let component: String
        let namespace = 1
        let blockSize = VPhoneNVMMU.page
        let payloadBytes, blocks: Int
        let crc32, irq: UInt32
        var handoffRAMBytes: Int?
        var queues: Queues?
        var reopen: Reopen?
        var batch: Batch?
        struct Wrap: Encodable {
            let batch: Batch
            let tags, phases: [UInt16] // In physical completion slot order
        }
        var wrap: Wrap?
        var additionalBatches: [Wrap]?
    }

    let mode: Mode
    let delays: VPhoneANS2.Delays?
    let routeControl: RouteControl?
    let hasFrame: Bool
    let staging: VPhoneD16BootStaging?
    let memory: VPhoneANSMemory
    let report: Report
    let image: Data
    let volume: VPhoneANSVolume?
    private let queueRequest: UInt32?
    // Four extra admin commands on reopen, then one IRQ per group of three.
    private var extraIRQs: Int { (mode.reopens ? 4 : 0) + mode.batchCount - 1 }
    var completionIRQs: Int {
        if let volume { return 6 + volume.reads }
        return (queueRequest == nil ? 6 : 8) + extraIRQs
    }

    init(directory: URL, board: VPhoneD16Board, mode: Mode, after frame: VPhoneDeviceRAM? = nil,
         volume: VPhoneANSVolume? = nil, delays: VPhoneANS2.Delays? = nil) throws {
        self.mode = mode
        guard mode.usesVolume == (volume != nil), delays == nil || mode.usesVolume else {
            throw VPhoneT8110Error("Expected an ANS test volume")
        }
        self.volume = volume
        self.delays = delays ?? mode.delays
        hasFrame = frame != nil
        guard hasFrame || !mode.requiresFrame else {
            throw VPhoneT8110Error("Frame interrupt control requires a display stream")
        }
        routeControl = try mode.control.map { try RouteControl(role: $0.role, field: $0.field, board: board) }
        var media: Data
        var handoffRAMBytes: Int?
        if let volume {
            let plan = try VPhoneD16BootPlan(directory: directory)
            staging = try VPhoneD16BootStaging(readback: plan, tree: .verify)
            media = volume.media.image
        } else if mode.usesHandoff {
            let plan = try VPhoneD16BootPlan(directory: directory)
            guard plan.payloadBytes["DeviceTree"] == board.templateSize else {
                throw VPhoneT8110Error("Unexpected AP tree template")
            }
            staging = try VPhoneD16BootStaging(readback: plan, tree: mode.walksTree ? .verify : .none)
            // Generate the namespace from a second layout. Only its
            // serialized tree leaves this scope. No scratch RAM is mapped.
            let scratch = try mode.differentRAM ? VPhoneAPMemory(plan, bytes: 320 << 20) : VPhoneAPMemory(plan)
            handoffRAMBytes = scratch.report.ramBytes
            media = try scratch.ram.copy(at: scratch.report.deviceTree, count: scratch.report.treeBytes)
        } else {
            let firmware = try VPhoneD16Firmware(manifest: Data(contentsOf: directory.appendingPathComponent("BuildManifest.plist")))
            let container = try Data(contentsOf: directory.appendingPathComponent(firmware.treePath))
            try firmware.verifyTree(container)
            media = try VPhoneD16Firmware.decoded(container) { Data($0) }
            guard media.count == board.templateSize else { throw VPhoneT8110Error("Unexpected ANS tree size") }
            staging = try mode.stages ? VPhoneD16BootStaging(VPhoneD16BootPlan(directory: directory)) : nil
        }
        let size = media.count
        let blocks = (size + 4095) / 4096
        let gates = try board.powerPath("ans").compactMap(\.address)
        guard volume != nil || (35 ... 64).contains(blocks),
              let asc = board.devices["ans"], gates.count == 4 else {
            throw VPhoneT8110Error("Unsupported ANS diagnostic tree size or topology")
        }
        media.append(Data(count: blocks * 4096 - size))
        if mode == .padding {
            // Negative control. The same media still supplies the expected
            // ANS CRC. Only the independent staged comparison should fail.
            guard size < media.count else { throw VPhoneT8110Error("No namespace padding to compare") }
            media[media.count - 1] = 0xA5
        }
        let checksum = volume?.media.layout.partitionCRC32 ?? VPhoneANSMedia.crc(media)
        image = media
        // Four submission and two completion queues, encoded from zero.
        queueRequest = mode == .read ? nil : 0x0001_0003
        let line = board.storage.irq
        report = Report(component: volume == nil ? "DeviceTree" : "APFS", payloadBytes: volume?.media.partition.count ?? size,
                        blocks: blocks, crc32: checksum, irq: line, handoffRAMBytes: handoffRAMBytes)
        memory = try VPhoneANSMemory(after: frame)
        let values: [UInt64] = gates + [
            asc.base, board.storage.nvme.base, board.aic.base + VPhoneAIC2.maskClear + UInt64(line / 32) * 4,
            1 << (line % 32), 0x10000 | UInt64(line), UInt64(blocks), UInt64(checksum),
            UInt64(queueRequest ?? 0),
        ]
        let parameters = memory.parameters
        for (index, word) in values.enumerated() { try parameters.storeWord(word, at: parameters.base + UInt64(index * 8)) }
        if mode.checksIRQ {
            // Bits 0/1 select route and window checks in TreeGuest. Bits 2/3
            // select intermediate ANS reads and the delayed IOP request.
            var checks: UInt64 = mode.checksStartup ? 3 : 1
            if mode.checksReadiness { checks |= 4 }
            if mode == .lateIOP { checks |= 8 }
            // Retain intermediate boot samples and allow bounded waits.
            if self.delays != nil { checks |= 4 | 16 }
            if volume != nil { checks |= 32 }
            // Bits 6 and 7 select the two-page endpoint map and AP power order.
            if mode.storageProfile == .endpoint1 { checks |= 64 }
            if mode == .volumeAPFirst { checks |= 128 }
            if mode == .volumeMasked { checks |= 256 } // Poll the first CQ entry with IRQ delivery masked.
            if let metadata = volume?.metadata {
                checks |= 512
                try metadata.install(in: parameters)
            }
            if volume?.mount != nil { checks |= 1024 }
            try parameters.storeWord(checks, at: parameters.base + 136)
        }
        if let window = mode.wrongWindow {
            // Substitute one descriptor word. The serialized tree stays unchanged.
            let other = window == .asc ? board.storage.nvme.base : asc.base
            try parameters.storeWord(other, at: parameters.base + window.offset)
        }
        if let routeControl, routeControl.role == .storage {
            try routeControl.substitute(in: parameters, at: parameters.base + 48)
        }
        if mode.reopens || (volume != nil && volume?.mount == nil && hasFrame) {
            // The EL1 continuation adds the UART IRQ and the original
            // eight ANS completions to this delta before it starts G14.
            try parameters.storeWord(UInt64(completionIRQs - 8), at: parameters.base + 120)
        }
        if mode.batchesReads {
            guard blocks >= 36 + mode.trailingBlocks, blocks.isMultiple(of: 2) else {
                throw VPhoneT8110Error("ANS batch needs complete trailing block pairs and a PRP list")
            }
            try parameters.storeWord(UInt64(mode.trailingBlocks), at: parameters.base + 128)
        }
        try memory.dma.store(Data(repeating: 0xA5, count: VPhoneANSMemory.payloadBytes),
                             at: memory.dma.base + UInt64(VPhoneANSMemory.queueBytes))
    }

    func withMapping<T>(_ body: () throws -> T) throws -> T {
        func map(_ ram: VPhoneDeviceRAM, guestDMA: UnsafeRawPointer? = nil, _ use: () throws -> T) throws -> T {
            try ram.withReadOnlyMapping { bytes in
                try requireHV(hv_vm_map(UnsafeMutableRawPointer(mutating: guestDMA ?? bytes), ram.base, ram.size,
                                        UInt64(HV_MEMORY_READ)), "map diagnostic memory")
                defer { hv_vm_unmap(ram.base, ram.size) }
                return try use()
            }
        }
        if let staging {
            guard queueRequest != nil, memory.dma.base + UInt64(memory.dma.size) <= staging.descriptorBase,
                  let tree = staging.regions.first(where: { $0.component == "DeviceTree" }),
                  volume != nil || (tree.payloadBytes == report.payloadBytes && tree.length >= image.count) else {
                throw VPhoneT8110Error("Incompatible ANS and DeviceTree staging regions")
            }
            let parameters = memory.parameters
            try parameters.storeWord(staging.descriptorBase, at: parameters.base + 96)
            try parameters.storeWord(UInt64(staging.regions.count), at: parameters.base + 104)
            try parameters.storeWord(tree.address, at: parameters.base + 112)
        }
        if volume?.native?.drivesStartup == true {
            // The other drivers expect zero before management completes.
            try memory.parameters.storeWord(0xDE71_CE55, at: memory.parameters.base + 152)
        }
        return try map(memory.parameters) {
            try map(memory.dma, guestDMA: volume?.native?.guestDMA) {
                try requireHV(hv_vm_protect(memory.dma.base, VPhoneANSMemory.queueBytes,
                                            UInt64(HV_MEMORY_READ | HV_MEMORY_WRITE)), "ANS queue pages")
                if let staging { return try staging.withGuestMapping(body) }
                return try body()
            }
        }
    }

    // Pair each EL1 read with the state of the local management peer.
    // Observation must not consume a mailbox reply or issue extra MMIO.
    struct Readiness: Encodable {
        struct Sample: Encodable {
            let running: Bool
            let iopPower, version: UInt16
            let mapped: Bool
            let apPower: UInt16
            let status: UInt64
            var started: Bool?
        }
        var boot = [Sample]()
        var csts = [UInt64]()

        mutating func observe(_ address: UInt64, value: UInt64, bus: VPhoneD16Bus, guest: VPhoneANSGuest) throws {
            let base = bus.board.storage.nvme.base
            guard address == base + 0x1300 || address == base + 0x1C else { return }
            if csts.isEmpty {
                try guest.verifyBeforeSetup()
                guard bus.events == 1, try !bus.irq else { throw VPhoneT8110Error("Early IRQ during ANS setup") }
            }
            if address == base + 0x1300 {
                let asc = try bus.coprocessor(.storage)
                let peer = asc.service
                guard csts.isEmpty, boot.count < 6, peer.ready == (boot.count == 5),
                      value == (peer.ready ? 0xDE71_CE55 : 0) else {
                    throw VPhoneT8110Error("Unexpected ANS boot status at sample \(boot.count)")
                }
                boot.append(Sample(running: asc.running, iopPower: peer.iopPower, version: peer.version ?? 0,
                                   mapped: peer.endpointMapAcknowledged, apPower: peer.apPower, status: value))
            } else {
                guard boot.count == 6, csts.count < 3, value == (csts.count == 1 ? 1 : 0) else {
                    throw VPhoneT8110Error("Unexpected ANS CSTS at sample \(csts.count)")
                }
                csts.append(value)
            }
        }
    }

    struct FirstRead {
        let queues: Report.Queues
        let submission, completion, blocks: Int
        let pages: Data
    }

    // Sample the live allocation before Delete SQ/CQ overwrite the
    // two feature-command slots. No DMA into the second range yet.
    func firstRead() throws -> FirstRead {
        guard mode.reopens, let queueRequest else { throw VPhoneT8110Error("Unexpected ANS queue sample") }
        try verifyPayload(through: 32)
        let queues = try verifyQueues(queueRequest)
        let ram = memory.dma
        let sq = try ram.word(at: ram.base + 64 + 24)
        let cq = try ram.word(at: ram.base + 24)
        guard sq == ram.base + 0x4000, cq == sq + 4096 else { throw VPhoneT8110Error("Unexpected initial ANS queues") }
        let blocks = try checkRead(at: sq, first: 0, count: 32)
        return FirstRead(queues: queues, submission: Int(sq - ram.base), completion: Int(cq - ram.base),
                         blocks: blocks, pages: try ram.copy(at: sq, count: 8192))
    }

    // Keep the CQ slot independent of the linear SQ tag. With INTMS
    // set, every doorbell must complete DMA without signalling the AIC.
    struct Batch: Encodable {
        static let order = [2, 0, 1]
        var tags = [Int](), firstLBA = [Int](), blocks = [Int](), invalidations = [Int]()
        var before = 0, after = 0, head = 0
        var unmasked = false
    }

    struct Batches {
        var current = Batch()
        var completed = [Report.Wrap]()
        var stopped = false
    }

    func observeBatch(offset: UInt64, value: UInt64, bus: VPhoneD16Bus, log: inout Batches) throws {
        if log.completed.isEmpty && log.current.before == 0 && offset != 0x0C { return }
        if log.completed.count == mode.batchCount {
            guard !log.stopped, offset == 0x14, value == 0 else {
                throw VPhoneT8110Error("Unexpected ANS traffic after the batch")
            }
            log.stopped = true
            return
        }
        try observeGroup(offset, value, bus, prior: log.completed, log: &log.current)
        // A head write of zero consumes the final entries of a full
        // turn. Track the write independently of its numeric value.
        if offset == 0x100C {
            let tags = log.completed.flatMap { $0.batch.tags } + log.current.tags
            let cq = try checkCompletions(at: memory.dma.base + 0xB000, tags: tags)
            log.completed.append(.init(batch: log.current,
                                       tags: (0 ..< 4).map { cq.u16($0 * 16 + 12) },
                                       phases: (0 ..< 4).map { cq.u16($0 * 16 + 14) }))
            log.current = Batch()
        }
    }

    private func observeGroup(_ offset: UInt64, _ value: UInt64, _ bus: VPhoneD16Bus,
                              prior: [Report.Wrap], log: inout Batch) throws {
        let irq = try bus.irq
        let events = bus.events
        let expected = completionIRQs - mode.batchCount + 1 + prior.count
        switch offset {
        case 0x0C where value == 1 && log.before == 0 && events == expected && !irq:
            log.before = events
        case 0x24910 where log.tags.count < 3 && events == log.before && !irq:
            let slot = log.tags.count
            let first = 32 + prior.flatMap { $0.batch.blocks }.reduce(0, +) + log.blocks.reduce(0, +)
            let count = first == 32 ? report.blocks - 32 - mode.trailingBlocks : 2
            guard value == Batch.order[slot] else { throw VPhoneT8110Error("Unexpected masked ANS tag") }
            let tag = Int(value)
            let length = try checkRead(at: memory.dma.base + 0xA000, first: first, count: count,
                                       tag: tag, prior: prior.flatMap { $0.batch.tags } + log.tags)
            try verifyPayload(through: first + length)
            log.tags.append(tag)
            log.firstLBA.append(first)
            log.blocks.append(length)
        case 0x10 where value == 1 && log.tags.count == 3 && events == log.before && irq && !log.unmasked:
            log.unmasked = true
        case 0x28118 where log.unmasked && log.invalidations.count < log.tags.count && events == log.before + 1 && !irq:
            log.after = events
            guard value == log.tags[log.invalidations.count] else {
                throw VPhoneT8110Error("Out-of-order ANS invalidation")
            }
            log.invalidations.append(Int(value))
        case 0x100C where value == ((prior.count + 1) * 3) % 4 && log.invalidations.count == 3 &&
            events == log.after && !irq:
            log.head = Int(value)
        default:
            throw VPhoneT8110Error("Unexpected ANS batch store at \(offset)")
        }
    }

    func verifyVolume(_ checksum: UInt64, bytes: UInt64) throws -> VPhoneANSVolume.Report {
        guard let volume, let queueRequest else { throw VPhoneT8110Error("Missing ANS volume queues") }
        return try volume.verify(checksum, bytes: bytes, queues: verifyQueues(queueRequest))
    }

    func verify(_ checksum: UInt64, initial: FirstRead?, batch: Batches?) throws -> Report {
        guard checksum == report.crc32, mode.reopens == (initial != nil) else {
            throw VPhoneT8110Error("ANS guest checksum or first-read mismatch")
        }
        try verifyPayload(through: report.blocks)
        var result = report
        guard (batch != nil) == mode.batchesReads else { throw VPhoneT8110Error("Unexpected ANS batch") }
        if let batch {
            guard batch.stopped, batch.completed.count == mode.batchCount else {
                throw VPhoneT8110Error("Incomplete ANS batch sequence")
            }
            _ = try checkCompletions(at: memory.dma.base + 0xB000, tags: batch.completed.flatMap { $0.batch.tags })
            result.batch = batch.completed[0].batch
            if batch.completed.count > 1 { result.wrap = batch.completed[1] }
            if batch.completed.count > 2 { result.additionalBatches = Array(batch.completed.dropFirst(2)) }
        }
        if let initial {
            result.queues = initial.queues
            result.reopen = try verifyReopen(initial, batch: batch)
        } else if let queueRequest {
            result.queues = try verifyQueues(queueRequest)
        }
        return result
    }

    /// Check the guest cursor and CRC against the independent staged tree
    /// before the AP retires the first I/O queue pair.
    func verifyFirstComparison(cursor: UInt64, checksum: UInt64, blocks: Int) throws -> Int {
        let bytes = blocks * VPhoneNVMMU.page
        guard let staging, let tree = staging.regions.first(where: { $0.component == "DeviceTree" }),
              cursor == tree.address + UInt64(bytes), bytes <= image.count else {
            throw VPhoneT8110Error("Invalid ANS first read cursor")
        }
        try verifyPayload(through: blocks)
        let reference = try staging.ram.copy(at: tree.address, count: bytes)
        let crc = reference.withUnsafeBytes { raw in
            UInt32(zlib.crc32(0, raw.bindMemory(to: UInt8.self).baseAddress, UInt32(bytes)))
        }
        guard reference == image.prefix(bytes), checksum == crc else {
            throw VPhoneT8110Error("ANS first read differs from staged prefix")
        }
        return bytes
    }

    /// HVC #2 leaves the two unequal EL1 loads in X9 and X19. Check
    /// the DMA and the actual staged bytes before reporting the cursor.
    func verifyMismatch(at offset: Int, media: UInt64, staged: UInt64) throws {
        guard let staging, let tree = staging.regions.first(where: { $0.component == "DeviceTree" }),
              offset >= 0, offset.isMultiple(of: 8), offset <= image.count - 8 else {
            throw VPhoneT8110Error("Invalid ANS mismatch offset")
        }
        try verifyPayload(through: mode == .timingRange ? 32 : report.blocks)
        var reference = try staging.ram.copy(at: tree.address, count: image.count)
        guard media != staged, media == image.withUnsafeBytes({ $0.loadUnaligned(fromByteOffset: offset, as: UInt64.self) }),
              staged == (try staging.ram.word(at: tree.address + UInt64(offset))),
              image.prefix(offset) == reference.prefix(offset) else {
            throw VPhoneT8110Error("ANS first mismatch differs from EL1")
        }
        if mode.differentRAM {
            guard let layout = staging.handoff, let size = report.handoffRAMBytes, layout.ramBytes != size
            else { throw VPhoneT8110Error("Missing second AP memory range") }
            func memoryReg(_ bytes: Int) -> Data {
                [layout.ramBase.littleEndian, UInt64(bytes).littleEndian].withUnsafeBytes { Data($0) }
            }
            // Check that changing /memory/reg alone reproduces the full
            // padded namespace. Neither guest mapping is modified.
            guard let reg = reference.range(of: memoryReg(layout.ramBytes))
            else { throw VPhoneT8110Error("Missing AP memory range") }
            reference.replaceSubrange(reg, with: memoryReg(size))
            guard reference == image else { throw VPhoneT8110Error("Unexpected AP memory range difference") }
        }
    }

    func verifyBeforeSetup() throws {
        let ram = memory.dma
        guard try ram.copy(at: ram.base, count: VPhoneANSMemory.queueBytes).allSatisfy({ $0 == 0 })
        else { throw VPhoneT8110Error("Nonempty ANS queues before setup") }
        try verifyPayload(through: 0)
    }

    func verifyPayload(through blocks: Int) throws {
        let ram = memory.dma
        for index in 0 ..< 64 {
            let address = ram.base + UInt64(VPhoneANSMemory.queueBytes) + UInt64((index ^ 1) * 4096)
            let data = try ram.copy(at: address, count: 4096)
            if index < blocks {
                guard data == image[(index * 4096) ..< (index + 1) * 4096] else {
                    throw VPhoneT8110Error("ANS host byte comparison failed for LBA \(index)")
                }
            } else if !data.allSatisfy({ $0 == 0xA5 }) {
                throw VPhoneT8110Error("ANS transfer outside the requested prefix at LBA \(index)")
            }
        }
    }

    private func verifyQueues(_ queueRequest: UInt32) throws -> Report.Queues {
        let ram = memory.dma
        // The two Create commands reused slots 0 and 1 after wrap.
        let sq = try ram.copy(at: ram.base, count: 4 * 64)
        let cq = try ram.copy(at: ram.base + 0x1000, count: 4 * 16)
        for (slot, opcode): (Int, UInt8) in [(0, 5), (1, 1), (2, 9), (3, 10)] {
            guard sq[slot * 64] == opcode, sq.u16(slot * 64 + 2) == slot,
                  cq.u16(slot * 16 + 10) == 0, cq.u16(slot * 16 + 12) == slot,
                  cq.u16(slot * 16 + 14) == (slot < 2 ? 0 : 1) else {
                throw VPhoneT8110Error("Unexpected ANS admin slot \(slot) after wrap")
            }
        }
        let request = sq.u32(2 * 64 + 44), set = cq.u32(2 * 16), get = cq.u32(3 * 16)
        guard request == queueRequest, sq.u32(2 * 64 + 40) == 7, sq.u32(3 * 64 + 40) == 7,
              set == 0, get == set else { throw VPhoneT8110Error("ANS queue allocation mismatch") }
        return .init(requestDW11: request, setDW0: set, getDW0: get)
    }

    // SQ commands are selected by CID. CQ slots follow completion order.
    // Include unused slots and older completions after every wrap.
    private func checkCompletions(at address: UInt64, tags: [Int]) throws -> Data {
        let results = try memory.dma.copy(at: address, count: 64)
        var expected = Data(count: 64)
        for (ordinal, completed) in tags.enumerated() {
            let offset = 16 * (ordinal % 4)
            expected.putLE(UInt16(1), at: offset + 10)
            expected.putLE(UInt16(completed), at: offset + 12)
            expected.putLE(UInt16((ordinal / 4).isMultiple(of: 2) ? 1 : 0), at: offset + 14)
        }
        guard results == expected else {
            throw VPhoneT8110Error("Unexpected ANS completion queue after \(tags.count) posts")
        }
        return results
    }

    private func checkRead(at address: UInt64, first: Int, count: Int, tag: Int = 0, prior: [Int] = []) throws -> Int {
        let ram = memory.dma
        let commands = try ram.copy(at: address, count: 256)
        _ = try checkCompletions(at: address + 4096, tags: prior + [tag])
        for unused in 0 ..< 4 where unused != tag && !prior.contains(unused) {
            guard commands[(unused * 64) ..< ((unused + 1) * 64)].allSatisfy({ $0 == 0 }) else {
                throw VPhoneT8110Error("Nonempty ANS command before submission for tag \(unused)")
            }
        }
        let sq = commands.subdata(in: tag * 64 ..< (tag + 1) * 64)
        let payload = ram.base + UInt64(VPhoneANSMemory.queueBytes)
        let list = ram.base + (first == 0 ? 0x8000 : 0x9000)
        let second = count == 2 ? payload + UInt64(((first + 1) ^ 1) * 4096) : list
        guard sq.u16(0) == 2, sq.u16(2) == tag, sq.u32(4) == 1,
              sq.u64(40) == first, sq.u32(48) == count - 1,
              sq.u64(24) == payload + UInt64((first ^ 1) * 4096), sq.u64(32) == second else {
            throw VPhoneT8110Error("Unexpected ANS Read or completion at LBA \(first)")
        }
        if count > 2 {
            for index in 1 ..< count {
                let entry = try ram.word(at: list + UInt64((index - 1) * 8))
                guard entry == payload + UInt64(((first + index) ^ 1) * 4096) else {
                    throw VPhoneT8110Error("Invalid ANS PRP at LBA \(first + index)")
                }
            }
        }
        return Int(sq.u32(48)) + 1
    }

    private func verifyReopen(_ initial: FirstRead, batch: Batches?) throws -> Report.Reopen {
        let ram = memory.dma
        let sq = try ram.copy(at: ram.base, count: 256)
        let cq = try ram.copy(at: ram.base + 0x1000, count: 64)
        var opcodes = [Int](), phases = [Int]()
        for slot in [2, 3, 0, 1] {
            let command = slot * 64
            let completion = slot * 16
            let pointer = slot < 2 ? ram.base + (slot == 0 ? 0xB000 : 0xA000) : 0
            guard sq.u16(command + 2) == slot, sq.u64(command + 24) == pointer,
                  sq.u32(command + 40) == (slot < 2 ? 0x30001 : 1),
                  cq.u32(completion) == 0, cq.u16(completion + 10) == 0, cq.u16(completion + 12) == slot else {
                throw VPhoneT8110Error("Unexpected ANS queue recreation in admin slot \(slot)")
            }
            opcodes.append(Int(sq[command]))
            phases.append(Int(cq.u16(completion + 14)))
        }
        guard opcodes == [0, 4, 5, 1], phases == [0, 0, 1, 1] else {
            throw VPhoneT8110Error("Missing ANS delete/create phase wrap")
        }
        guard try ram.copy(at: ram.base + UInt64(initial.submission), count: 8192) == initial.pages else {
            throw VPhoneT8110Error("ANS retired queue bytes changed")
        }
        let submission = sq.u64(64 + 24), completion = sq.u64(24)
        let blocks: Int
        if let batch {
            let groups = batch.completed.map(\.batch)
            blocks = groups.flatMap(\.blocks).reduce(0, +)
            guard groups.enumerated().allSatisfy({ i, group in
                      group.tags == Batch.order && group.invalidations == group.tags &&
                          group.unmasked && group.after == group.before + 1 && group.head == ((i + 1) * 3) % 4
                  }), initial.blocks + blocks == report.blocks
            else { throw VPhoneT8110Error("Incomplete ANS batch") }
        } else {
            blocks = try checkRead(at: submission, first: initial.blocks, count: report.blocks - initial.blocks)
        }
        return .init(opcodes: opcodes, phases: phases, submissions: [initial.submission, Int(submission - ram.base)],
                     completions: [initial.completion, Int(completion - ram.base)], blocks: [initial.blocks, blocks])
    }
}
