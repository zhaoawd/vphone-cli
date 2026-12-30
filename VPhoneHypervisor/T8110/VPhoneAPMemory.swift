import Foundation
import MachO

/// Private AP memory for a first-entry experiment. Preserve the three
/// executable images byte-for-byte. Only SPTM's entry segment can execute.
/// These physical placements follow the existing VMM's ordering. They
/// are not observations of a physical D16AP handoff.
struct VPhoneAPMemory {
    struct Region: Encodable {
        let name: String
        let address: UInt64
        let length: Int
        var payloadBytes: Int
        let component: String?
        let fileOffset: Int?
    }

    struct Report: Encodable {
        let profile = "D16AP lab handoff, unpersonalized"
        let ramBase: UInt64
        let ramBytes: Int
        let monitorBase, entry, bootArgs, top, deviceTree: UInt64
        let treeBytes, unresolvedTemplates: Int
        let regions: [Region]
    }

    struct Permission {
        let name: String
        let range: Range<UInt64>
        let executable, writable: Bool
    }

    private struct Part {
        let component: String
        let offset: Int
        let span: Int
    }

    static let defaultVirtualBase: UInt64 = 0xFFFF_FE00_0000_0000
    /// D16AP SPTM programs TCR_EL1.T1SZ = 25 (39-bit TTBR1 VA space, 0xFFFF_FF80_0000_0000..).
    /// SPTM, TXM, and KernelCache are linked under L1 slot 7 (0xFFFF_FFF0_0000_0000).
    static let d16VirtualBase: UInt64 = 0xFFFF_FFF0_0000_0000

    let ram: VPhoneDeviceRAM
    let virtualBase: UInt64
    let deviceTreeTemplate: Data
    let shadowArenaBase: UInt64?
    let shadowArenaBytes: Int
    let report: Report
    let permissions: [Permission]

    static let commandLineOffset = 0x6C
    static let commandLineCapacity = 608

    init(_ plan: VPhoneD16BootPlan, bytes: Int = 256 << 20, virtualBase va: UInt64 = defaultVirtualBase,
         includeBootProperties: Bool = false, includeUATCarveouts: Bool = false,
         includeDARTIDs: Bool = false, reserveShadowArena: Bool = false,
         shadowArenaPages: Int = VPhoneAPShadow.arenaPages,
         markBootCPURunning: Bool = false, seedEntropy: Bool = false, seedNVRAM: Bool = false,
         includePlatformProperties: Bool = false, commandLine: String = "") throws {
        let page = VPhoneDeviceRAM.pageSize
        let base: UInt64 = 0x8_0000_0000
        let carveoutBytes = includeUATCarveouts ? (1 << 20) : 0
        let shadowBytes = reserveShadowArena ? shadowArenaPages * page : 0
        let dramBytes = bytes - carveoutBytes - shadowBytes
        self.virtualBase = va
        shadowArenaBase = reserveShadowArena ? (base + UInt64(dramBytes)) : nil
        shadowArenaBytes = shadowBytes
        guard bytes > 64 << 20, bytes <= 2048 << 20, bytes.isMultiple(of: page),
              let template = plan.payloads["DeviceTree"], let trust = plan.payloads["StaticTrustCache"],
              let monitor = plan.images["Ap,SecurePageTableMonitor"] else {
            throw VPhoneT8110Error("Invalid AP diagnostic inputs")
        }
        deviceTreeTemplate = template
        let ram = try VPhoneDeviceRAM(base: base, size: bytes)
        self.ram = ram
        let images = ["TXM": "Ap,TrustedExecutionMonitor", "BootKC": "KernelCache",
                      "SPTM": "Ap,SecurePageTableMonitor"]
        var parts = [String: Part]()
        var references = [String: UInt64]()
        for (prefix, name) in images {
            var layout = vphone_macho_layout_t()
            guard let input = plan.payloads[name], let parsed = plan.images[name],
                  input.withUnsafeBytes({ vphone_fw_parse_macho($0.bindMemory(to: UInt8.self).baseAddress,
                                                              input.count, &layout) }) else {
                throw VPhoneT8110Error("Invalid AP Mach-O layout")
            }
            let groups = [("ro", layout.ro_off, layout.ro_sz), ("rx", layout.rx_off, layout.rx_sz),
                          ("rs", layout.rs_off, layout.rs_sz), ("bx", layout.bx_off, layout.bx_sz),
                          ("rw", layout.rw_off, layout.rw_sz), ("le", layout.le_off, layout.le_sz)]
            var used: UInt64 = 0
            for (suffix, offset, length) in groups.filter({ $0.2 > 0 }).sorted(by: { $0.1 < $1.1 }) {
                guard offset == used, length.isMultiple(of: UInt64(page)), offset < input.count,
                      length <= UInt64(parsed.size) - used else { throw VPhoneT8110Error("Invalid AP segment group") }
                parts[prefix + "-" + suffix] = Part(component: name, offset: Int(offset), span: Int(length))
                used += length
            }
            guard used == parsed.size else { throw VPhoneT8110Error("Incomplete AP segment groups") }
            if prefix != "SPTM" {
                references[prefix + "-entry"] = layout.entry_va
                references[prefix + "-virt"] = layout.virt_base
            }
        }

        var cursor = base + 0x4000000
        var regions = [Region]()
        var addresses = [String: UInt64]()
        func place(_ name: String, _ span: Int, _ data: Data, part: Part? = nil) throws {
            guard span > 0, span.isMultiple(of: page), data.count <= span, addresses[name] == nil,
                  cursor + UInt64(span) <= base + UInt64(dramBytes) else {
                throw VPhoneT8110Error("Invalid AP extent for \(name)")
            }
            if !data.isEmpty { try ram.store(data, at: cursor) }
            regions.append(.init(name: name, address: cursor, length: span, payloadBytes: data.count,
                                 component: part?.component, fileOffset: part?.offset))
            addresses[name] = cursor
            cursor += UInt64(span)
        }
        func align(_ count: Int) -> Int { (count + page - 1) & ~(page - 1) }
        let dtSlot = align(template.count + page * (includePlatformProperties ? 4 : (includeDARTIDs ? 2 : 1)))
        let order = ["TXM-ro", "TXM-rx", "TXM-bx", "TrustCache", "BootKC-rx", "BootKC-bx", "BootKC-ro",
                     "BootKC-rs", "DeviceTree", "SPTM-ro", "SPTM-rx", "SPTM-rw", "SPTM-le",
                     "TXM-rw", "TXM-le", "BootKC-rw", "BootKC-le"]
        for name in order {
            switch name {
            case "DeviceTree": try place(name, dtSlot, Data())
            case "TrustCache":
                var data = Data(count: 8)
                data.putLE(UInt32(1), at: 0)
                data.putLE(UInt32(8), at: 4)
                data.append(trust)
                try place(name, align(data.count), data)
            default:
                guard let part = parts.removeValue(forKey: name), let data = plan.payloads[part.component] else {
                    throw VPhoneT8110Error("Missing AP group \(name)")
                }
                let end = min(data.count, part.offset + part.span)
                try place(name, part.span, data[part.offset ..< end], part: part)
            }
        }
        let args = cursor
        try place("BootArgs", page, Data())
        guard parts.isEmpty, let dt = addresses["DeviceTree"], let start = addresses["SPTM-ro"],
              regions.filter({ $0.name.hasPrefix("SPTM-") }).allSatisfy({
                  $0.fileOffset == Int($0.address - start)
              }) else { throw VPhoneT8110Error("Unexpected non-linear monitor placement") }

        let uatBase: UInt64? = includeUATCarveouts ? (base + UInt64(dramBytes + shadowBytes)) : nil
        let tree = try VPhoneD16Board.handoff(template, base: base, size: UInt64(dramBytes),
                                              regions: regions, references: references,
                                              includeBootProperties: includeBootProperties,
                                              uatCarveoutBase: uatBase,
                                              includeDARTIDs: includeDARTIDs,
                                              markBootCPURunning: markBootCPURunning,
                                              seedEntropy: seedEntropy,
                                              seedNVRAM: seedNVRAM,
                                              includePlatformProperties: includePlatformProperties)
        guard tree.count <= dtSlot else { throw VPhoneT8110Error("AP device tree outgrew the reserved slot") }
        try ram.store(tree, at: dt)

        // ARM64 boot_args revision 2 / version 2, no command line or
        // framebuffer. Unavailable supplemental boot information stays absent.
        var header = Data(count: page)
        header.putLE(UInt16(2), at: 0)
        header.putLE(UInt16(2), at: 2)
        header.putLE(va, at: 8)
        header.putLE(base, at: 16)
        header.putLE(UInt64(dramBytes), at: 24)
        header.putLE(cursor, at: 32)
        header.putLE(va + (dt - base), at: 0x60)
        header.putLE(UInt32(tree.count), at: 0x68)
        if !commandLine.isEmpty {
            let utf8 = Array(commandLine.utf8)
            guard utf8.count < Self.commandLineCapacity, !utf8.contains(0) else {
                throw VPhoneT8110Error("Invalid AP boot_args command line")
            }
            header.replaceSubrange(Self.commandLineOffset ..< Self.commandLineOffset + utf8.count, with: utf8)
        }
        header.putLE(UInt64(dramBytes), at: 0x478)
        try ram.store(header, at: args)
        for i in regions.indices {
            if regions[i].name == "DeviceTree" { regions[i].payloadBytes = tree.count }
            if regions[i].name == "BootArgs" { regions[i].payloadBytes = header.count }
        }
        let entry = start + UInt64(monitor.entryOffset)
        permissions = try monitor.segments.map { segment in
            let begin = start + UInt64(segment.offset)
            let range = begin ..< begin + UInt64(segment.memoryBytes)
            let writable = segment.protection & VM_PROT_WRITE != 0
            let executable = range.contains(entry)
            guard segment.protection & VM_PROT_READ != 0,
                  !writable || segment.protection & VM_PROT_EXECUTE == 0,
                  !executable || segment.protection & VM_PROT_EXECUTE != 0 else {
                throw VPhoneT8110Error("Unsupported monitor segment protection")
            }
            return Permission(name: segment.name, range: range, executable: executable, writable: writable)
        }
        report = Report(ramBase: base, ramBytes: bytes, monitorBase: start, entry: entry, bootArgs: args, top: cursor,
                        deviceTree: dt, treeBytes: tree.count, unresolvedTemplates: plan.fields.values.filter(\.template).count,
                        regions: regions)
    }
}
