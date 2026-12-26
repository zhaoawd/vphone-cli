import Foundation
import MachO

/// The three AP images in 24A437 have a linear, page-aligned outer Mach-O.
/// Check that property before using file offsets as offsets into guest RAM.
struct VPhoneD16BootImage: Encodable {
    struct Segment: Encodable {
        let name: String
        let offset: Int
        let fileBytes: Int
        let memoryBytes: Int
        let protection: Int32
    }

    let segments: [Segment]
    let size: Int
    let virtualBase: String
    let entryOffset: Int
    let entrySegment: String

    init(_ raw: UnsafeRawBufferPointer, fileset: Bool) throws {
        let failure = VPhoneT8110Error("Expected a linear Mach-O image with an executable entry")
        let page = UInt64(VPhoneDeviceRAM.pageSize)
        guard raw.count >= MemoryLayout<mach_header_64>.size else { throw failure }
        let header = raw.loadUnaligned(as: mach_header_64.self)
        guard header.cputype == CPU_TYPE_ARM64, header.filetype == (fileset ? MH_FILESET : MH_EXECUTE) else {
            throw failure
        }
        var base: UInt64?
        var pc: UInt64?
        var parts: [Segment] = []
        var next: UInt64 = 0
        try VPhoneD16Firmware.loadCommands(raw) { command, cursor, length in
            switch command.cmd {
            case UInt32(LC_SEGMENT_64):
                let bytes = MemoryLayout<segment_command_64>.size
                guard length >= bytes else { throw failure }
                var part = raw.loadUnaligned(fromByteOffset: cursor, as: segment_command_64.self)
                let name = withUnsafeBytes(of: &part.segname) { String(bytes: $0.prefix { $0 != 0 }, encoding: .utf8) }
                guard let name, !name.isEmpty, !parts.contains(where: { $0.name == name }),
                      length == bytes + Int(part.nsects) * MemoryLayout<section_64>.size,
                      part.vmaddr.isMultiple(of: page), part.vmsize.isMultiple(of: page), part.vmsize > 0,
                      part.vmsize <= UInt64.max - part.vmaddr, part.fileoff == next, part.filesize > 0,
                      part.filesize <= part.vmsize, part.vmsize - part.filesize < page,
                      next <= UInt64(raw.count), part.filesize <= UInt64(raw.count) - next else { throw failure }
                if parts.isEmpty {
                    guard name == "__TEXT", part.vmaddr > 0,
                          part.filesize >= UInt64(MemoryLayout<mach_header_64>.size) + UInt64(header.sizeofcmds)
                    else { throw failure }
                    base = part.vmaddr
                }
                guard let base, part.vmaddr >= base, part.vmaddr - base == next else { throw failure }
                parts.append(Segment(name: name, offset: Int(next), fileBytes: Int(part.filesize),
                                     memoryBytes: Int(part.vmsize), protection: part.initprot))
                next += part.vmsize
            case UInt32(LC_UNIXTHREAD):
                let stateSize = MemoryLayout<arm_thread_state64_t>.size
                guard pc == nil, length == 16 + stateSize,
                      raw.loadUnaligned(fromByteOffset: cursor + 8, as: UInt32.self) == ARM_THREAD_STATE64,
                      raw.loadUnaligned(fromByteOffset: cursor + 12, as: UInt32.self) == stateSize / 4
                else { throw failure }
                // The serialized state places PC after x0...x28, FP, LR and SP.
                pc = raw.loadUnaligned(fromByteOffset: cursor + 16 + 32 * 8, as: UInt64.self)
            default: break
            }
        }
        guard let base, let pc, pc.isMultiple(of: 4), pc >= base, pc - base < next,
              let last = parts.last, last.offset + last.fileBytes == raw.count,
              let entry = parts.first(where: {
                  $0.protection & VM_PROT_EXECUTE != 0 && $0.offset <= Int(pc - base)
                      && Int(pc - base) + 4 <= $0.offset + $0.fileBytes
              }) else { throw failure }
        var legacy = vphone_macho_layout_t()
        guard vphone_fw_parse_macho(raw.bindMemory(to: UInt8.self).baseAddress, raw.count, &legacy),
              legacy.virt_base == base, legacy.entry_va == pc,
              parts.allSatisfy({ part in
                  switch part.name {
                  case "__TEXT_EXEC": return part.offset == legacy.rx_off && part.memoryBytes == legacy.rx_sz
                  case "__TEXT_BOOT_EXEC": return part.offset == legacy.bx_off && part.memoryBytes == legacy.bx_sz
                  case "__DATA_SPTM": return part.offset == legacy.rs_off && part.memoryBytes == legacy.rs_sz
                  case "__LINKEDIT": return part.offset == legacy.le_off && part.memoryBytes == legacy.le_sz
                  default: return true
                  }
              }) else {
            throw VPhoneT8110Error("The VMM and D16AP readers disagree on Mach-O layout")
        }
        segments = parts
        size = Int(next)
        virtualBase = "0x" + String(base, radix: 16)
        entryOffset = Int(pc - base)
        entrySegment = entry.name
    }
}
