import Foundation
import Hypervisor
import zlib

/// Read the manifest-matched D16AP tree as the contents of a disposable
/// namespace. EL1 writes just the SQ, TCB and PRP list area. Payload
/// pages can be filled only by the emulated controller.
struct VPhoneANSGuest {
    enum Mode: String {
        case read = "storage"
        case queues = "storage-queues"
        case stage = "storage-stage"
        case padding = "storage-stage-padding"
        case smp = "storage-smp"

        var stages: Bool { self == .stage || self == .padding || self == .smp }
        var supportsFrames: Bool { self == .queues || self == .stage || self == .smp }
    }

    struct Report: Encodable {
        struct Queues: Encodable {
            let requestDW11, setDW0, getDW0: UInt32
        }
        let component = "DeviceTree"
        let namespace = 1
        let blockSize = VPhoneNVMMU.page
        let payloadBytes, blocks: Int
        let crc32, irq: UInt32
        var queues: Queues?
    }

    let mode: Mode
    let memory: VPhoneANSMemory
    let report: Report
    let image: Data
    private let queueRequest: UInt32?
    var commandCount: Int { queueRequest == nil ? 6 : 8 }

    init(directory: URL, board: VPhoneD16Board, mode: Mode, after frame: VPhoneDeviceRAM? = nil) throws {
        self.mode = mode
        let firmware = try VPhoneD16Firmware(manifest: Data(contentsOf: directory.appendingPathComponent("BuildManifest.plist")))
        let container = try Data(contentsOf: directory.appendingPathComponent(firmware.treePath))
        try firmware.verifyTree(container)
        var media = try VPhoneD16Firmware.decoded(container) { Data($0) }
        let size = media.count
        let blocks = (size + 4095) / 4096
        let gates = try board.powerPath("ans").compactMap(\.address)
        guard size == board.templateSize, (35 ... 64).contains(blocks),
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
        report = Report(payloadBytes: size, blocks: blocks, crc32: checksum, irq: line)
        memory = try VPhoneANSMemory(after: frame)
        let values: [UInt64] = gates + [
            asc.base, board.storage.nvme.base, board.aic.base + VPhoneAIC2.maskClear + UInt64(line / 32) * 4,
            1 << (line % 32), 0x10000 | UInt64(line), UInt64(blocks), UInt64(checksum),
            UInt64(queueRequest ?? 0),
        ]
        let parameters = memory.parameters
        for (index, word) in values.enumerated() { try parameters.storeWord(word, at: parameters.base + UInt64(index * 8)) }
        try memory.dma.store(Data(repeating: 0xA5, count: VPhoneANSMemory.payloadBytes),
                             at: memory.dma.base + UInt64(VPhoneANSMemory.queueBytes))
    }

    func withMapping<T>(staging: VPhoneD16BootStaging?, _ body: () throws -> T) throws -> T {
        guard mode.stages == (staging != nil) else { throw VPhoneT8110Error("Inconsistent ANS staging mode") }
        func map(_ ram: VPhoneDeviceRAM, _ use: () throws -> T) throws -> T {
            try ram.withReadOnlyMapping { bytes in
                try requireHV(hv_vm_map(UnsafeMutableRawPointer(mutating: bytes), ram.base, ram.size,
                                        UInt64(HV_MEMORY_READ)), "map diagnostic memory")
                defer { hv_vm_unmap(ram.base, ram.size) }
                return try use()
            }
        }
        if let staging {
            guard queueRequest != nil, memory.dma.base + UInt64(memory.dma.size) <= staging.ram.base,
                  let tree = staging.regions.first(where: { $0.component == "DeviceTree" }),
                  tree.payloadBytes == report.payloadBytes, tree.length >= image.count else {
                throw VPhoneT8110Error("Incompatible ANS and DeviceTree staging regions")
            }
            let parameters = memory.parameters
            try parameters.storeWord(staging.ram.base, at: parameters.base + 96)
            try parameters.storeWord(UInt64(staging.regions.count), at: parameters.base + 104)
            try parameters.storeWord(tree.address, at: parameters.base + 112)
        }
        return try map(memory.parameters) {
            try map(memory.dma) {
                try requireHV(hv_vm_protect(memory.dma.base, VPhoneANSMemory.queueBytes,
                                            UInt64(HV_MEMORY_READ | HV_MEMORY_WRITE)), "ANS queue pages")
                if let staging { return try map(staging.ram, body) }
                return try body()
            }
        }
    }

    func verify(_ checksum: UInt64) throws -> Report {
        guard checksum == report.crc32 else { throw VPhoneT8110Error("ANS guest checksum mismatch") }
        let ram = memory.dma
        for index in 0 ..< 64 {
            let address = ram.base + UInt64(VPhoneANSMemory.queueBytes) + UInt64((index ^ 1) * 4096)
            let data = try ram.copy(at: address, count: 4096)
            if index < report.blocks {
                guard data == image[(index * 4096) ..< (index + 1) * 4096] else {
                    throw VPhoneT8110Error("ANS host byte comparison failed for LBA \(index)")
                }
            } else if !data.allSatisfy({ $0 == 0xA5 }) {
                throw VPhoneT8110Error("ANS read beyond the end of the namespace")
            }
        }
        var result = report
        if let queueRequest {
            // The two Create commands reused slots 0 and 1 after wrap.
            // Read back both feature commands and their retained completions.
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
            result.queues = .init(requestDW11: request, setDW0: set, getDW0: get)
        }
        return result
    }
}
