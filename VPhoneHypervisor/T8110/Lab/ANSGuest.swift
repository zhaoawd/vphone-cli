import Foundation
import Hypervisor
import zlib

/// Read a D16AP template or independently built AP tree from a disposable
/// namespace. EL1 writes just the SQ, TCB and PRP list area. Payload
/// pages can be filled only by the emulated controller.
struct VPhoneANSGuest {
    enum Mode: String {
        case read = "storage"
        case queues = "storage-queues"
        case stage = "storage-stage"
        case padding = "storage-stage-padding"
        case smp = "storage-smp"
        case reopen = "storage-smp-reopen"
        case handoff = "storage-handoff"
        case range = "storage-handoff-range"

        var usesHandoff: Bool { self == .handoff || self == .range }
        var reopens: Bool { self == .reopen || usesHandoff }
        var comparesOnCores: Bool { self == .smp || self == .reopen || self == .handoff }
        var stages: Bool { self == .stage || self == .padding || self == .range || comparesOnCores }
        var supportsFrames: Bool { self == .queues || self == .stage || comparesOnCores }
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
        let component = "DeviceTree"
        let namespace = 1
        let blockSize = VPhoneNVMMU.page
        let payloadBytes, blocks: Int
        let crc32, irq: UInt32
        var handoffRAMBytes: Int?
        var queues: Queues?
        var reopen: Reopen?
    }

    let mode: Mode
    let staging: VPhoneD16BootStaging?
    let memory: VPhoneANSMemory
    let report: Report
    let image: Data
    private let queueRequest: UInt32?
    private var extraCommands: Int { mode.reopens ? 4 : 0 }
    var commandCount: Int { (queueRequest == nil ? 6 : 8) + extraCommands }

    init(directory: URL, board: VPhoneD16Board, mode: Mode, after frame: VPhoneDeviceRAM? = nil) throws {
        self.mode = mode
        var media: Data
        var handoffRAMBytes: Int?
        if mode.usesHandoff {
            let plan = try VPhoneD16BootPlan(directory: directory)
            guard plan.payloadBytes["DeviceTree"] == board.templateSize else {
                throw VPhoneT8110Error("Unexpected AP tree template")
            }
            staging = try VPhoneD16BootStaging(readback: plan)
            // Generate the namespace from a second layout. Only its
            // serialized tree leaves this scope. No scratch RAM is mapped.
            let scratch = try mode == .range ? VPhoneAPMemory(plan, bytes: 320 << 20) : VPhoneAPMemory(plan)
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
        guard (35 ... 64).contains(blocks),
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
        let checksum = media.withUnsafeBytes { raw in
            UInt32(zlib.crc32(0, raw.bindMemory(to: UInt8.self).baseAddress, UInt32(raw.count)))
        }
        image = media
        // Four submission and two completion queues, encoded from zero.
        queueRequest = mode == .read ? nil : 0x0001_0003
        let line = board.storage.irq
        report = Report(payloadBytes: size, blocks: blocks, crc32: checksum, irq: line, handoffRAMBytes: handoffRAMBytes)
        memory = try VPhoneANSMemory(after: frame)
        let values: [UInt64] = gates + [
            asc.base, board.storage.nvme.base, board.aic.base + VPhoneAIC2.maskClear + UInt64(line / 32) * 4,
            1 << (line % 32), 0x10000 | UInt64(line), UInt64(blocks), UInt64(checksum),
            UInt64(queueRequest ?? 0),
        ]
        let parameters = memory.parameters
        for (index, word) in values.enumerated() { try parameters.storeWord(word, at: parameters.base + UInt64(index * 8)) }
        if mode.reopens { try parameters.storeWord(UInt64(extraCommands), at: parameters.base + 120) }
        try memory.dma.store(Data(repeating: 0xA5, count: VPhoneANSMemory.payloadBytes),
                             at: memory.dma.base + UInt64(VPhoneANSMemory.queueBytes))
    }

    func withMapping<T>(_ body: () throws -> T) throws -> T {
        func map(_ ram: VPhoneDeviceRAM, _ use: () throws -> T) throws -> T {
            try ram.withReadOnlyMapping { bytes in
                try requireHV(hv_vm_map(UnsafeMutableRawPointer(mutating: bytes), ram.base, ram.size,
                                        UInt64(HV_MEMORY_READ)), "map diagnostic memory")
                defer { hv_vm_unmap(ram.base, ram.size) }
                return try use()
            }
        }
        if let staging {
            guard queueRequest != nil, memory.dma.base + UInt64(memory.dma.size) <= staging.descriptorBase,
                  let tree = staging.regions.first(where: { $0.component == "DeviceTree" }),
                  tree.payloadBytes == report.payloadBytes, tree.length >= image.count else {
                throw VPhoneT8110Error("Incompatible ANS and DeviceTree staging regions")
            }
            let parameters = memory.parameters
            try parameters.storeWord(staging.descriptorBase, at: parameters.base + 96)
            try parameters.storeWord(UInt64(staging.regions.count), at: parameters.base + 104)
            try parameters.storeWord(tree.address, at: parameters.base + 112)
        }
        return try map(memory.parameters) {
            try map(memory.dma) {
                try requireHV(hv_vm_protect(memory.dma.base, VPhoneANSMemory.queueBytes,
                                            UInt64(HV_MEMORY_READ | HV_MEMORY_WRITE)), "ANS queue pages")
                if let staging { return try staging.withGuestMapping(body) }
                return try body()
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

    func verify(_ checksum: UInt64, initial: FirstRead?) throws -> Report {
        guard checksum == report.crc32, mode.reopens == (initial != nil) else {
            throw VPhoneT8110Error("ANS guest checksum or first-read mismatch")
        }
        try verifyPayload(through: report.blocks)
        var result = report
        if let initial {
            result.queues = initial.queues
            result.reopen = try verifyReopen(initial)
        } else if let queueRequest {
            result.queues = try verifyQueues(queueRequest)
        }
        return result
    }

    /// HVC #2 leaves the two unequal EL1 loads in X9 and X19. Check
    /// the DMA and the actual staged bytes before reporting the cursor.
    func verifyMismatch(at offset: Int, media: UInt64, staged: UInt64) throws {
        guard let staging, let tree = staging.regions.first(where: { $0.component == "DeviceTree" }),
              offset >= 0, offset.isMultiple(of: 8), offset <= image.count - 8 else {
            throw VPhoneT8110Error("Invalid ANS mismatch offset")
        }
        try verifyPayload(through: report.blocks)
        var reference = try staging.ram.copy(at: tree.address, count: image.count)
        guard media != staged, media == image.withUnsafeBytes({ $0.loadUnaligned(fromByteOffset: offset, as: UInt64.self) }),
              staged == (try staging.ram.word(at: tree.address + UInt64(offset))),
              image.prefix(offset) == reference.prefix(offset) else {
            throw VPhoneT8110Error("ANS first mismatch differs from EL1")
        }
        if mode == .range {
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

    private func verifyPayload(through blocks: Int) throws {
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

    private func checkRead(at address: UInt64, first: Int, count: Int) throws -> Int {
        let ram = memory.dma
        let sq = try ram.copy(at: address, count: 256)
        let cq = try ram.copy(at: address + 4096, count: 64)
        let payload = ram.base + UInt64(VPhoneANSMemory.queueBytes)
        let list = ram.base + (first == 0 ? 0x8000 : 0x9000)
        guard sq.u32(0) == 2, sq.u32(4) == 1, sq.u64(40) == first, sq.u32(48) == count - 1,
              sq.u64(24) == payload + UInt64((first ^ 1) * 4096), sq.u64(32) == list,
              sq.dropFirst(64).allSatisfy({ $0 == 0 }),
              cq.u32(0) == 0, cq.u16(10) == 1, cq.u16(12) == 0, cq.u16(14) == 1,
              cq.dropFirst(16).allSatisfy({ $0 == 0 }) else {
            throw VPhoneT8110Error("Unexpected ANS Read or completion at LBA \(first)")
        }
        for index in 1 ..< count {
            let entry = try ram.word(at: list + UInt64((index - 1) * 8))
            guard entry == payload + UInt64(((first + index) ^ 1) * 4096) else {
                throw VPhoneT8110Error("Invalid ANS PRP at LBA \(first + index)")
            }
        }
        return Int(sq.u32(48)) + 1
    }

    private func verifyReopen(_ initial: FirstRead) throws -> Report.Reopen {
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
        let blocks = try checkRead(at: submission, first: initial.blocks, count: report.blocks - initial.blocks)
        return .init(opcodes: opcodes, phases: phases, submissions: [initial.submission, Int(submission - ram.base)],
                     completions: [initial.completion, Int(completion - ram.base)], blocks: [initial.blocks, blocks])
    }
}
