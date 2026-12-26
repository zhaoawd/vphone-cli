import Foundation
import MachO

extension VPhoneD16Firmware {
    struct Component: Encodable {
        let path: String
        let containerBytes: Int
        let decodedBytes: Int
        let machO: Bool
        let recognizedByKernelLayoutParser: Bool
        let fileset: [String]
        let embeddedImages: [String: Int]
    }

    /// Inspect verified, unmodified components only. No segment is executed.
    static func inventory(_ directory: URL) throws -> [String: Component] {
        let firmware = try Self(manifest: Data(contentsOf: directory.appendingPathComponent("BuildManifest.plist")))
        var result: [String: Component] = [:]
        for name in required {
            guard let path = firmware.components[name] else { throw VPhoneT8110Error("Missing \(name)") }
            let image = try Data(contentsOf: directory.appendingPathComponent(path))
            try firmware.verify(image, component: name)
            result[name] = try Self.decoded(image) { bytes in
                let raw = UnsafeRawBufferPointer(bytes)
                let machO = raw.count >= 4 && raw.loadUnaligned(as: UInt32.self) == MH_MAGIC_64
                let fileset = machO ? try Self.filesetEntries(raw) : []
                var members: [String: Int] = [:]
                if name == "GFX" {
                    let archive = try Self.archive(raw)
                    for (tag, range) in archive {
                        let image = UnsafeRawBufferPointer(rebasing: raw[range])
                        _ = try Self.filesetEntries(image)
                        let header = image.loadUnaligned(as: mach_header_64.self)
                        guard header.cputype == CPU_TYPE_ARM64, header.filetype == MH_PRELOAD else {
                            throw VPhoneT8110Error("Unexpected GFX member \(tag)")
                        }
                        members[tag] = range.count
                    }
                }
                var layout = vphone_macho_layout_t()
                let parsed = machO && vphone_fw_parse_macho(bytes.baseAddress, bytes.count, &layout)
                return Component(path: path, containerBytes: image.count, decodedBytes: bytes.count,
                                 machO: machO, recognizedByKernelLayoutParser: parsed, fileset: fileset,
                                 embeddedImages: members)
            }
        }
        return result
    }

    /// The observed gfxf envelope contains an rkosftab directory. Names
    /// identify members only. Do not infer which one a board would select.
    static func archive(_ raw: UnsafeRawBufferPointer) throws -> [String: Range<Int>] {
        let failure = VPhoneT8110Error("Malformed GFX file table")
        guard raw.count >= 48, raw[32 ..< 40].elementsEqual("rkosftab".utf8) else { throw failure }
        func word(_ offset: Int) -> Int { Int(raw.loadUnaligned(fromByteOffset: offset, as: UInt32.self)) }
        let count = word(40)
        guard count > 0, count <= (raw.count - 48) / 16 else { throw failure }
        let end = 48 + count * 16
        var members: [String: Range<Int>] = [:]
        for cursor in stride(from: 48, to: end, by: 16) {
            let start = word(cursor + 4), size = word(cursor + 8)
            guard start >= end, size > 0, size <= raw.count - start,
                  let tag = String(bytes: raw[cursor ..< cursor + 4], encoding: .ascii),
                  members[tag] == nil else { throw failure }
            members[tag] = start ..< start + size
        }
        let ranges = members.values.sorted { $0.lowerBound < $1.lowerBound }
        guard !zip(ranges, ranges.dropFirst()).contains(where: { $0.overlaps($1) }) else { throw failure }
        return members
    }

    static func filesetEntries(_ raw: UnsafeRawBufferPointer) throws -> [String] {
        var entries: [String] = []
        try loadCommands(raw) { command, cursor, length in
            if command.cmd == LC_FILESET_ENTRY {
                let failure = VPhoneT8110Error("Invalid Mach-O fileset entry")
                let size = MemoryLayout<fileset_entry_command>.size
                guard length >= size else { throw failure }
                let record = raw.loadUnaligned(fromByteOffset: cursor, as: fileset_entry_command.self)
                let start = Int(record.entry_id.offset)
                guard start >= size, start < length else { throw failure }
                let bytes = raw[(cursor + start) ..< (cursor + length)]
                guard let nul = bytes.firstIndex(of: 0), nul != bytes.startIndex,
                      let name = String(bytes: bytes[..<nul], encoding: .utf8) else { throw failure }
                entries.append(name)
            }
        }
        return entries
    }

    static func threadPC(_ raw: UnsafeRawBufferPointer, offset: Int, length: Int, previous: UInt64?) throws -> UInt64 {
        let stateSize = MemoryLayout<arm_thread_state64_t>.size
        guard previous == nil, length == 16 + stateSize, offset >= 0, offset <= raw.count - length,
              raw.loadUnaligned(fromByteOffset: offset + 8, as: UInt32.self) == ARM_THREAD_STATE64,
              raw.loadUnaligned(fromByteOffset: offset + 12, as: UInt32.self) == stateSize / 4
        else { throw VPhoneT8110Error("Invalid ARM64 thread state") }
        // The serialized state places PC after x0...x28, FP, LR and SP.
        return raw.loadUnaligned(fromByteOffset: offset + 16 + 32 * 8, as: UInt64.self)
    }

    static func loadCommands(_ raw: UnsafeRawBufferPointer, _ visit: (load_command, Int, Int) throws -> Void) throws {
        let failure = VPhoneT8110Error("Invalid Mach-O load command metadata")
        var cursor = MemoryLayout<mach_header_64>.size
        guard raw.count >= cursor else { throw failure }
        let header = raw.loadUnaligned(as: mach_header_64.self)
        let end = cursor + Int(header.sizeofcmds)
        guard header.magic == MH_MAGIC_64, end <= raw.count else { throw failure }
        for _ in 0 ..< header.ncmds {
            guard end - cursor >= MemoryLayout<load_command>.size else { throw failure }
            let command = raw.loadUnaligned(fromByteOffset: cursor, as: load_command.self)
            let length = Int(command.cmdsize)
            guard length >= 8, length.isMultiple(of: 8), length <= end - cursor else { throw failure }
            try visit(command, cursor, length)
            cursor += length
        }
        guard cursor == end else { throw failure }
    }
}
