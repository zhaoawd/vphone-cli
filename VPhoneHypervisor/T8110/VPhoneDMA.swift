import Foundation

/// All ranges are in guest physical memory. Only the owner thread walks
/// page tables. Callers cannot obtain host addresses from a DMA request.
struct VPhoneDMA {
    enum Space {
        case uat(contexts: UInt64, context: UInt16)
        case dart(VPhoneDART.Stream)
        case sart(VPhoneSART3)

        var generation: UInt64 {
            switch self {
            case .uat: return 0
            case let .dart(stream): return stream.generation
            case let .sart(bank): return bank.generation
            }
        }
    }

    struct Snapshot {
        let data: Data
        let mapping: Mapping
        var ranges: [Range<UInt64>] { mapping.ranges }
    }

    private let ram: VPhoneDeviceRAM
    private let space: Space
    private static let page = UInt64(VPhoneDeviceRAM.pageSize)
    private static let mask = page - 1

    init(_ ram: VPhoneDeviceRAM, _ space: Space) {
        self.ram = ram
        self.space = space
    }

    func capture(at address: UInt64, count: Int) throws -> Snapshot {
        let pages = try mapping(at: address, count: count)
        var data = Data(capacity: count)
        for range in pages.ranges {
            data.append(try ram.copy(at: range.lowerBound, count: range.count))
        }
        return Snapshot(data: data, mapping: pages)
    }

    struct Mapping {
        let ranges: [Range<UInt64>]
        fileprivate let count: Int
        fileprivate let ram: VPhoneDeviceRAM
        fileprivate let epoch: UInt64
        fileprivate let revisions: [UInt64: UInt64]
        fileprivate let tables: Set<UInt64>
        fileprivate let space: Space
        fileprivate let generation: UInt64

        /// A long-lived shared channel changes its data while the translation
        /// must remain fixed until both peers agree to a replacement.
        func validateTranslation() throws {
            guard ram.epoch == epoch, space.generation == generation else {
                throw VPhoneT8110Error("DMA stream changed or reset")
            }
            for page in tables where try ram.revision(at: page) != revisions[page] {
                throw VPhoneT8110Error("DMA page tables changed")
            }
        }

        func validate() throws {
            try validateTranslation()
            for (page, revision) in revisions where try ram.revision(at: page) != revision {
                throw VPhoneT8110Error("Stale DMA completion")
            }
        }

        func checkIsolation(from other: Mapping) throws {
            guard ram === other.ram, Set(revisions.keys).isDisjoint(with: other.revisions.keys) else {
                throw VPhoneT8110Error("Shared DMA pages between independent streams")
            }
        }
    }

    /// A completion cannot write to a new mapping or overwrite a more
    /// recent CPU/GPU write. Check every page before the first store.
    struct Destination {
        fileprivate let mapping: Mapping
        var reservation: Mapping { mapping }
        var ranges: [Range<UInt64>] { mapping.ranges }

        func commit(_ data: Data) throws {
            try VPhoneDMA.commit([(self, data)])
        }

        fileprivate func store(_ data: Data) throws {
            var cursor = data.startIndex
            for range in ranges {
                let end = cursor + range.count
                try mapping.ram.store(data[cursor ..< end], at: range.lowerBound)
                cursor = end
            }
        }
    }

    /// Stamps, channel indices and queue indices can share a physical page.
    /// Validate the batch before the first store changes any page revision.
    static func commit(_ writes: [(Destination, Data)]) throws {
        try validate(writes)
        for (output, data) in writes { try output.store(data) }
    }

    static func validate(_ writes: [(Destination, Data)]) throws {
        guard let first = writes.first, writes.count <= 64 else {
            throw VPhoneT8110Error("Invalid DMA batch size")
        }
        var targets = [Range<UInt64>]()
        var tables = Set<UInt64>()
        var budget = VPhoneDeviceRAM.transferLimit
        for (output, data) in writes {
            let mapping = output.mapping
            guard mapping.ram === first.0.mapping.ram, data.count == mapping.count, data.count <= budget else {
                throw VPhoneT8110Error("Mismatched DMA batch owner, length or budget")
            }
            try mapping.validate()
            budget -= data.count
            targets.append(contentsOf: mapping.ranges)
            tables.formUnion(mapping.tables)
        }
        targets.sort { $0.lowerBound < $1.lowerBound }
        guard !targets.contains(where: { tables.contains($0.lowerBound & ~mask) }),
              !zip(targets, targets.dropFirst()).contains(where: { $0.overlaps($1) }) else {
            throw VPhoneT8110Error("Overlapping or self-referential DMA batch")
        }
    }

    func destination(at address: UInt64, count: Int, protecting inputs: [Mapping] = []) throws -> Destination {
        let pages = try mapping(at: address, count: count, write: true)
        var tables = pages.tables
        for input in inputs {
            guard input.ram === ram else { throw VPhoneT8110Error("Foreign DMA mapping") }
            try input.validate()
            tables.formUnion(input.tables)
        }
        guard !pages.ranges.contains(where: { tables.contains($0.lowerBound & ~Self.mask) }) else {
            throw VPhoneT8110Error("DMA output aliases an active translation table")
        }
        let sorted = pages.ranges.sorted { $0.lowerBound < $1.lowerBound }
        guard !zip(sorted, sorted.dropFirst()).contains(where: { $0.overlaps($1) }) else {
            throw VPhoneT8110Error("Overlapping DMA output ranges")
        }
        return Destination(mapping: pages)
    }

    func mapping(at address: UInt64, count: Int, write: Bool = false) throws -> Mapping {
        let pages = try resolve(address, count: count, write: write)
        return Mapping(ranges: pages.ranges, count: count, ram: ram, epoch: ram.epoch, revisions: pages.revisions,
                       tables: pages.tables, space: space, generation: space.generation)
    }

    private struct Translation {
        var ranges: [Range<UInt64>] = []
        var revisions: [UInt64: UInt64] = [:]
        var tables = Set<UInt64>()

        mutating func track(_ ram: VPhoneDeviceRAM, _ address: UInt64) throws {
            let page = address & ~VPhoneDMA.mask
            if revisions[page] == nil { revisions[page] = try ram.revision(at: page) }
        }

        mutating func descriptor(_ ram: VPhoneDeviceRAM, _ address: UInt64) throws -> UInt64 {
            tables.insert(address & ~VPhoneDMA.mask)
            try track(ram, address)
            return try ram.word(at: address)
        }
    }

    private func resolve(_ address: UInt64, count: Int, write: Bool) throws -> Translation {
        guard (1 ... VPhoneDeviceRAM.transferLimit).contains(count), UInt64(count - 1) <= .max - address else {
            throw VPhoneT8110Error("Invalid DMA length or address")
        }
        var pages = Translation()
        var consumed = 0
        while consumed < count {
            let va = address + UInt64(consumed)
            let offset = va & Self.mask
            let length = min(Self.page - offset, UInt64(count - consumed))
            let base: UInt64
            switch space {
            case let .uat(contexts, index):
                base = try uat(va, contexts, index, write, &pages)
            case let .dart(stream):
                let root = try stream.root(for: va, length: length, write: write)
                base = try dart(va, root, stream, write, &pages)
            case let .sart(bank):
                try bank.check(va, length: length)
                base = va - offset
            }
            try pages.track(ram, base)
            pages.ranges.append((base + offset) ..< (base + offset + length))
            consumed += Int(length)
        }
        return pages
    }

    /// DART2, 16 KiB pages and a 36-bit input address. Partial subpage
    /// descriptors need target measurements before they can be accepted.
    private func dart(_ address: UInt64, _ root: UInt64, _ stream: VPhoneDART.Stream, _ write: Bool,
                      _ pages: inout Translation) throws -> UInt64 {
        let pointerMask: UInt64 = 0x003F_FFFF_FC00
        let directory = try pages.descriptor(ram, root + ((address >> 25) & 2047) * 8)
        guard directory & 1 != 0 else { throw stream.fault(.missingDirectory, at: address, write: write) }
        let table = (directory & pointerMask) << 4
        let entry = try pages.descriptor(ram, table + ((address >> 14) & 2047) * 8)
        guard entry & 1 != 0 else { throw stream.fault(.missingPage, at: address, write: write) }
        guard entry >> 40 == 0xFFF else { throw VPhoneT8110Error("Unsupported DART subpage") }
        guard entry & (write ? 4 : 8) == 0 else {
            throw stream.fault(write ? .writeDenied : .readDenied, at: address, write: write)
        }
        return (entry & pointerMask) << 4
    }

    /// G14 candidate layout. TTBR[0/1] pairs are per context, with an ASID
    /// in the top 16 bits. Only 16 KiB page descriptors are implemented.
    private func uat(_ address: UInt64, _ contexts: UInt64, _ index: UInt16, _ write: Bool,
                     _ pages: inout Translation) throws -> UInt64 {
        guard contexts & Self.mask == 0, index < Self.page / 16,
              address < 1 << 40 || address >= 0xFFFF_FF80_0000_0000 else {
            throw VPhoneT8110Error("Invalid UAT context or address")
        }
        let half = (address >> 39) & 1
        let ttbr = try pages.descriptor(ram, contexts + UInt64(index) * 16 + half * 8)
        guard ttbr & Self.mask == 1 else { throw VPhoneT8110Error("Invalid UAT TTBR") }
        let pageMask: UInt64 = 0x0000_FFFF_FFFF_C000
        var table = ttbr & pageMask
        for shift in [36, 25, 14] {
            let slot = (address >> shift) & (shift == 36 ? 7 : 2047)
            let entry = try pages.descriptor(ram, table + slot * 8)
            guard entry & 3 == 3 else { throw VPhoneT8110Error("Invalid or unsupported UAT descriptor at shift \(shift)") }
            if shift == 14 {
                try checkGPUAccess(entry, write)
            }
            table = entry & pageMask
        }
        return table
    }

    /// Conservative host-owned data mappings from the public pre-G15
    /// UAT model. Firmware access has different semantics.
    private func checkGPUAccess(_ entry: UInt64, _ write: Bool) throws {
        let os = entry & (1 << 55) != 0
        let accessFlag = entry & (1 << 10) != 0
        let ap = (entry >> 6) & 3
        let executeNever = (entry >> 53) & 3
        let permitted: Bool
        switch (ap, executeNever) {
        case (0, 3), (2, 2): permitted = true
        case (0, 1), (1, 3), (2, 0): permitted = !write
        case (0, 2), (2, 1): permitted = write
        default: permitted = false
        }
        guard os, accessFlag, permitted else { throw VPhoneT8110Error("GPU access not permitted by UAT") }
    }
}
