import Foundation
import zlib

/// Read the manifest-matched D16AP tree as the contents of a disposable
/// namespace. EL1 writes just the SQ, TCB and PRP list area. Payload
/// pages can be filled only by the emulated controller.
struct VPhoneANSGuest {
    struct Report: Encodable {
        let component = "DeviceTree"
        let namespace = 1
        let blockSize = VPhoneNVMMU.page
        let payloadBytes, blocks: Int
        let crc32, irq: UInt32
    }

    let ram: VPhoneDeviceRAM
    let report: Report
    let image: Data

    init(directory: URL, board: VPhoneD16Board) throws {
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
        let checksum = media.withUnsafeBytes { raw in
            UInt32(zlib.crc32(0, raw.bindMemory(to: UInt8.self).baseAddress, UInt32(raw.count)))
        }
        image = media
        let line = board.storage.irq
        report = Report(payloadBytes: size, blocks: blocks, crc32: checksum, irq: line)
        ram = try VPhoneDeviceRAM(base: 0x8_0200_0000, size: 0x50000)
        let values: [UInt64] = gates + [
            asc.base, board.storage.nvme.base, board.aic.base + VPhoneAIC2.maskClear + UInt64(line / 32) * 4,
            1 << (line % 32), 0x10000 | UInt64(line), UInt64(blocks), UInt64(checksum),
        ]
        for (index, word) in values.enumerated() { try ram.storeWord(word, at: ram.base + UInt64(index * 8)) }
        try ram.store(Data(repeating: 0xA5, count: 0x40000), at: ram.base + 0x10000)
    }

    func verify(_ checksum: UInt64) throws {
        guard checksum == report.crc32 else { throw VPhoneT8110Error("ANS guest checksum mismatch") }
        for index in 0 ..< 64 {
            let address = ram.base + 0x10000 + UInt64((index ^ 1) * 4096)
            let data = try ram.copy(at: address, count: 4096)
            if index < report.blocks {
                guard data == image[(index * 4096) ..< (index + 1) * 4096] else {
                    throw VPhoneT8110Error("ANS host byte comparison failed for LBA \(index)")
                }
            } else if !data.allSatisfy({ $0 == 0xA5 }) {
                throw VPhoneT8110Error("ANS read beyond the end of the namespace")
            }
        }
    }
}
