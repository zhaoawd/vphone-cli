import Foundation

/// The G14P setup experiment requires the same RX or RW/NX permission
/// under all three interpretations of each page (ordinary EL1, SPRR
/// EL1, SPRR GL1). Do not change a descriptor or grant an additional
/// mapping. The high bits of configuration 0xf3 remain opaque.
struct VPhoneGFXGuardLayout: Encodable, Equatable {
    let textPages, dataPages: Int
    let enters, exits: [Int]

    init(image: VPhoneASCPreload, physical: UInt64, permissions: VPhoneSPRR,
         control: UInt64, root: UInt64, tables: Data) throws {
        let page = VPhoneDeviceRAM.pageSize
        let invalid = VPhoneT8110Error("Unsupported GFX guarded mapping")
        guard image.tag != "dcp", image.mapping.executableBytes == image.codeBytes,
              image.mapping.writable == image.codeBytes ..< image.memory.count,
              physical == VPhoneASCPreload.isolatedBase,
              let window = image.sections["_rtk_page_tables"], window.size == tables.count,
              root == physical + UInt64(window.offset), control == 0x1_4019_8080,
              permissions.config == 0xF3, permissions.slots[7] == 0xF6D8,
              permissions.slots.compactMap({ $0 }).count == 1 else { throw invalid }
        textPages = image.codeBytes / page
        dataPages = (image.memory.count - image.codeBytes) / page
        for offset in stride(from: 0, to: image.memory.count, by: page) {
            let walk = try VPhoneGFXWalk(address: image.base + UInt64(offset), control: control,
                                         root: root, base: root, tables: tables)
            let text = offset < image.codeBytes
            let flags: UInt64 = text ? 0x4C3 : 0x0060_0000_0000_0443
            // SPRR index 12 selects 0101 (RX/RX), index 7 selects 1111 (RW/RW).
            let entry = (permissions.el1 >> (text ? 48 : 28)) & 15
            guard walk.plainTables, walk.physical == physical + UInt64(offset), walk.leaf == walk.physical | flags,
                  entry == (text ? 5 : 15) else { throw invalid }
        }

        // Only consider the original, digest-checked G14P executable range.
        // Unknown GENTER selectors are outside this experiment.
        var starts = [Int](), ends = [Int]()
        for offset in stride(from: 0, to: image.codeBytes, by: 4) {
            let word = image.memory.u32(offset)
            if word & 0xFFFF_FFF0 == 0x0020_1420 {
                guard word & 15 == 1 else { throw invalid }
                starts.append(offset)
            }
            if word == 0x0020_1400 { ends.append(offset) }
        }
        guard !starts.isEmpty, !ends.isEmpty, starts.count + ends.count <= 5 else { throw invalid }
        enters = starts
        exits = ends
    }
}

// MARK: - Register bank and exception state

/// Virtual EL1/GL1 register bank state and caller-flag transitions for
/// the isolated GFX guarded execution experiment.
struct VPhoneGFXGuardBank: Equatable {
    enum Slot: CaseIterable, Equatable {
        case sp, elr, spsr, far, esr, tpidr, vbar
    }

    static let exceptionSlots: [Slot] = [.elr, .spsr, .far, .esr]

    private(set) var inactive: [UInt64]
    private(set) var returnFlags: UInt64?
    private(set) var savedException: [UInt64]?

    init(vectors: UInt64) {
        inactive = [0, 0, 0, 0, 0, 0, vectors]
    }

    /// Swap all seven banked system registers with the inactive bank and
    /// verify read-back matches before accepting the switch.
    mutating func swap(read: (Slot) throws -> UInt64,
                       write: (Slot, UInt64) throws -> Void) throws {
        let previous = try Slot.allCases.map(read)
        for (slot, value) in zip(Slot.allCases, inactive) { try write(slot, value) }
        guard try Slot.allCases.map(read) == inactive else {
            throw VPhoneT8110Error("Incomplete GFX bank switch")
        }
        inactive = previous
    }

    /// Validate an EL1t caller CPSR and return the guarded EL1h CPSR.
    mutating func enter(callerFlags: UInt64) throws -> UInt64 {
        guard returnFlags == nil, callerFlags & 0x1F == 4 else {
            throw VPhoneT8110Error("Unexpected GFX caller processor state")
        }
        returnFlags = callerFlags
        return callerFlags | 0x3C5
    }

    mutating func takeReturnFlags() -> UInt64? {
        defer {
            returnFlags = nil
            savedException = nil
        }
        return returnFlags
    }

    mutating func captureException(read: (Slot) throws -> UInt64) throws {
        guard returnFlags != nil, savedException == nil else {
            throw VPhoneT8110Error("Unexpected GFX exception capture")
        }
        savedException = try Self.exceptionSlots.map(read)
    }

    func restoreException(write: (Slot, UInt64) throws -> Void) throws {
        guard let savedException else { throw VPhoneT8110Error("Missing GFX exception bank") }
        for (slot, value) in zip(Self.exceptionSlots, savedException) { try write(slot, value) }
    }
}

// MARK: - Exception classification and stack boundaries

/// Classify a breakpoint stop at the guarded synchronous exception vector.
/// Preserves the exact ESR, SPSR and stack-page bounds used by the lab.
enum VPhoneGFXGuardException: Equatable {
    static let writePermissionFaultESR: UInt64 = 0x9600_004F

    case tableWrite
    case stackWrite(offset: Int)
    case unexpected

    static func classify(active: Bool, hasRequest: Bool, pc: UInt64, vectors: UInt64,
                         esr: UInt64, spsr: UInt64, sp: UInt64, far: UInt64,
                         stackBase: UInt64, pageSize: Int = VPhoneDeviceRAM.pageSize,
                         lastChange: VPhoneGFXMappingChange.Kind?) -> Self? {
        guard active, hasRequest, vectors <= .max - 0x200, pc == vectors + 0x200 else { return nil }
        guard esr == writePermissionFaultESR, spsr & 0x1F == 5 else { return .unexpected }
        if lastChange == .stack {
            guard let offset = stackWriteOffset(sp: sp, far: far, stackBase: stackBase, pageSize: pageSize) else {
                return .unexpected
            }
            return .stackWrite(offset: offset)
        }
        return .tableWrite
    }

    /// Compute the non-negative stack offset `far - sp` when both `sp`
    /// and `far` lie within the single guarded stack page `[stackBase, stackBase + pageSize)`.
    static func stackWriteOffset(sp: UInt64, far: UInt64, stackBase: UInt64,
                                 pageSize: Int = VPhoneDeviceRAM.pageSize) -> Int? {
        guard pageSize > 0, stackBase <= .max - UInt64(pageSize),
              sp >= stackBase, far >= sp, far - stackBase < UInt64(pageSize) else { return nil }
        return Int(far - sp)
    }

    var stopLabel: String {
        switch self {
        case .tableWrite: "guardedTableWrite"
        case .stackWrite: "guardedStackWrite"
        case .unexpected: "guardedException"
        }
    }
}

// MARK: - Guarded mapping policy

/// Validate whether a decoded table-alias store may be retired in the
/// active isolated GL1 experiment.
enum VPhoneGFXGuardPolicy {
    static func shouldRetire(control: VPhoneGFXMappingChange?, committed: [VPhoneGFXMappingChange],
                             allowStack: Bool) -> Bool {
        guard let control, control.kind == .text else { return false }
        return committed.isEmpty || (allowStack && committed == [control])
    }

    static func validateRetirement(change: VPhoneGFXMappingChange, control: VPhoneGFXMappingChange,
                                   committed: [VPhoneGFXMappingChange], stackTop: Int?) throws {
        guard control.kind == .text else { throw VPhoneT8110Error("Invalid GFX text control") }
        if committed.isEmpty {
            guard change == control else { throw VPhoneT8110Error("GFX table write differs from control") }
        } else {
            guard committed == [control], change.kind == .stack,
                  change.source == control.source, stackTop == change.page + VPhoneDeviceRAM.pageSize else {
                throw VPhoneT8110Error("Unexpected GFX guarded stack change")
            }
        }
    }
}
