import Foundation

/// Record the host reader's address order once. The AP receives addresses
/// only. Each subsequent tree walk consumes one round of DMA replies.
final class VPhoneANSMetadata {
    struct Report: Encodable {
        let blocks: [UInt64]
        let passes: Int
        let inodeModes: [String: UInt16]
    }

    private let name: String
    private let blockCount: UInt64
    private let expected: [UInt64: VPhoneAPFSInodeAttributes]
    private let blocks: [UInt64]
    private var replies = [Data]()
    private var passes = 0
    private(set) var report: Report?

    var reads: Int { 2 * blocks.count }

    init(media: VPhoneANSMedia, name: String) throws {
        let count = UInt64(media.layout.partitionBlocks)
        var order = [UInt64]()
        let reference = try VPhoneAPFSInodeTable.readVolumeInodes(blockCount: count, volume: .name(name)) { block in
            guard order.count < 512 else { throw VPhoneT8110Error("ANS metadata request limit exceeded") }
            order.append(block)
            let start = Int(block) * VPhoneNVMMU.page
            return media.partition[start ..< start + VPhoneNVMMU.page]
        }
        guard order.first == 0, let root = reference[2], root.mode & S_IFMT == S_IFDIR else {
            throw VPhoneT8110Error("Missing APFS root directory")
        }
        self.name = name
        blockCount = count
        expected = reference
        blocks = order
    }

    func block(at index: Int) -> Int { Int(blocks[index % blocks.count]) }

    func install(in parameters: VPhoneDeviceRAM) throws {
        // The second 4 KiB page of the read-only parameter mapping holds
        // each block number once. EL1 traverses this list twice.
        try parameters.storeWord(UInt64(blocks.count), at: parameters.base + 144)
        for (index, block) in blocks.enumerated() {
            try parameters.storeWord(block, at: parameters.base + 0x1000 + UInt64(8 * index))
        }
    }

    func capture(_ bytes: Data, index: Int) throws {
        guard passes < 2, index == passes * blocks.count + replies.count, bytes.count == VPhoneNVMMU.page else {
            throw VPhoneT8110Error("Unexpected ANS metadata transfer")
        }
        replies.append(bytes)
        guard replies.count == blocks.count else { return }
        var next = 0
        let inodes = try VPhoneAPFSInodeTable.readVolumeInodes(blockCount: blockCount, volume: .name(name)) { [blocks, replies] block in
            guard next < blocks.count, blocks[next] == block else {
                throw VPhoneT8110Error("Unexpected APFS metadata request at block \(block)")
            }
            defer { next += 1 }
            return replies[next]
        }
        guard next == blocks.count, inodes == expected else {
            throw VPhoneT8110Error("APFS inode table mismatch after ANS read")
        }
        passes += 1
        replies.removeAll(keepingCapacity: true)
        if passes == 2 {
            report = Report(blocks: blocks, passes: passes,
                            inodeModes: Dictionary(uniqueKeysWithValues: inodes.map { (String($0.key), $0.value.mode) }))
        }
    }
}
