import Foundation
import MachO

/// Inspect single-pipeline Metal binary archives produced from the lab's
/// own MSL. Walk load commands and symbols before reading any instruction.
struct VPhoneMetalArchive {
    struct Program: Encodable {
        let subtype: UInt32
        let objectSubtype: UInt32
        let stage: String
        let offset: Int
        let code: Data
    }

    let programs: [Program]

    init(_ data: Data) throws {
        guard data.count <= VPhoneDeviceRAM.transferLimit else { throw VPhoneT8110Error("Metal archive too large") }
        programs = try data.withUnsafeBytes { raw in
            let file = Image(bytes: raw, start: 0)
            let slices = try file.gpuSlices()
            var result: [Program] = []
            for slice in slices {
                let executable = try slice.machO()
                guard executable.kind == MH_GPU_EXECUTE else { throw Image.invalid }
                for section in executable.sections where ["__compute", "__vertex", "__fragment"].contains(section.name) {
                    let object = try slice.slice(section.offset, section.size)
                    let sub = try object.machO()
                    // metal-tt 27B47 marks the G14P executable as 0x172 but
                    // emits an AGX object with subtype 2. Preserve both.
                    let compatible = sub.subtype == executable.subtype || (executable.subtype == 0x172 && sub.subtype == 2)
                    guard sub.kind == MH_OBJECT, compatible, let symbols = sub.symbols else {
                        throw Image.invalid
                    }
                    let function = try object.mainFunction(symbols, sections: sub.sections)
                    result.append(Program(subtype: executable.subtype, objectSubtype: sub.subtype,
                                          stage: String(section.name.dropFirst(2)),
                                          offset: function.start, code: Data(function.bytes)))
                }
            }
            guard !result.isEmpty else { throw VPhoneT8110Error("No supported GPU programs in archive") }
            return result
        }
    }

    private struct Section {
        let name: String
        let address: UInt64
        let offset: Int
        let size: Int
    }

    private struct Slice {
        let kind: UInt32
        let subtype: UInt32
        var sections: [Section] = []
        var symbols: symtab_command?
    }

    private struct Image {
        static let invalid = VPhoneT8110Error("Invalid or unsupported Metal binary archive")
        static let gpu: UInt32 = 0x0100_0013
        let bytes: UnsafeRawBufferPointer
        let start: Int

        func slice(_ offset: Int, _ count: Int) throws -> Self {
            guard offset >= 0, count > 0, count <= bytes.count - offset else { throw Self.invalid }
            return Self(bytes: UnsafeRawBufferPointer(rebasing: bytes[offset ..< offset + count]), start: start + offset)
        }

        func value<T: BitwiseCopyable>(_ type: T.Type, _ offset: Int) throws -> T {
            guard offset >= 0, MemoryLayout<T>.size <= bytes.count - offset else { throw Self.invalid }
            return bytes.loadUnaligned(fromByteOffset: offset, as: type)
        }

        func gpuSlices() throws -> [Self] {
            let magic = try value(UInt32.self, 0)
            if magic == MH_MAGIC_64 { return [self] }
            guard UInt32(bigEndian: magic) == 0xCBFE_BABE else { throw Self.invalid }
            let count = try Int(UInt32(bigEndian: value(UInt32.self, 4)))
            guard (1 ... 64).contains(count), 8 + count * 20 <= bytes.count else { throw Self.invalid }
            var images: [Self] = []
            var end = 8 + count * 20
            for i in 0 ..< count {
                let cursor = 8 + 20 * i
                let type = try UInt32(bigEndian: value(UInt32.self, cursor))
                let offset = try Int(UInt32(bigEndian: value(UInt32.self, cursor + 8)))
                let size = try Int(UInt32(bigEndian: value(UInt32.self, cursor + 12)))
                guard offset >= end else { throw Self.invalid }
                let section = try slice(offset, size)
                if type == Self.gpu { images.append(section) }
                end = offset + size
            }
            return images
        }

        func machO() throws -> Slice {
            let header = try value(mach_header_64.self, 0)
            var cursor = MemoryLayout<mach_header_64>.size
            let end = cursor + Int(header.sizeofcmds)
            guard header.magic == MH_MAGIC_64, UInt32(bitPattern: header.cputype) == Self.gpu,
                  end <= bytes.count, header.ncmds <= 4096 else { throw Self.invalid }
            var result = Slice(kind: header.filetype, subtype: UInt32(bitPattern: header.cpusubtype))
            for _ in 0 ..< header.ncmds {
                let command = try value(load_command.self, cursor)
                let length = Int(command.cmdsize)
                guard length >= 8, length % 8 == 0, length <= end - cursor else { throw Self.invalid }
                if command.cmd == LC_SEGMENT_64 {
                    let base = MemoryLayout<segment_command_64>.size, step = MemoryLayout<section_64>.size
                    let segment = try value(segment_command_64.self, cursor)
                    guard length >= base, Int(segment.nsects) <= (length - base) / step,
                          result.sections.count + Int(segment.nsects) <= 4096 else { throw Self.invalid }
                    for index in 0 ..< Int(segment.nsects) {
                        let offset = cursor + base + index * step
                        let section = try value(section_64.self, offset)
                        let name = String(decoding: bytes[offset ..< offset + 16].prefix { $0 != 0 }, as: UTF8.self)
                        guard section.size <= bytes.count else { throw Self.invalid }
                        result.sections.append(Section(name: name, address: section.addr,
                                                       offset: Int(section.offset), size: Int(section.size)))
                    }
                } else if command.cmd == LC_SYMTAB {
                    guard result.symbols == nil, length >= MemoryLayout<symtab_command>.size else { throw Self.invalid }
                    result.symbols = try value(symtab_command.self, cursor)
                }
                cursor += length
            }
            guard cursor == end else { throw Self.invalid }
            return result
        }

        func mainFunction(_ table: symtab_command, sections: [Section]) throws -> Self {
            let size = MemoryLayout<nlist_64>.size
            let strings = try slice(Int(table.stroff), Int(table.strsize))
            let records = try slice(Int(table.symoff), Int(table.nsyms) * size)
            guard table.nsyms <= 65536 else { throw Self.invalid }
            for i in 0 ..< Int(table.nsyms) {
                let record = i * size
                let name = try Int(records.value(UInt32.self, record))
                let index = Int(records.bytes[record + 5])
                guard records.bytes[record + 4] & UInt8(N_TYPE) == UInt8(N_SECT), index > 0,
                      index <= sections.count, name < strings.bytes.count,
                      strings.bytes[name...].starts(with: "_agc.main\0".utf8) else { continue }
                let text = sections[index - 1]
                let address = try records.value(UInt64.self, record + 8)
                guard text.name == "__text", address >= text.address,
                      address - text.address < text.size else { throw Self.invalid }
                let offset = Int(address - text.address)
                return try slice(text.offset + offset, text.size - offset)
            }
            throw VPhoneT8110Error("Missing Metal _agc.main")
        }
    }
}
