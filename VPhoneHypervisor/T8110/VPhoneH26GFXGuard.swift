import Foundation

/// The G14P setup experiment requires the same RX or RW/NX permission
/// under all three interpretations of each page (ordinary EL1, SPRR
/// EL1, SPRR GL1). Do not change a descriptor or grant an additional
/// mapping. The high bits of configuration 0xf3 remain opaque.
struct VPhoneH26GFXGuardLayout: Encodable, Equatable {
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
            let walk = try VPhoneH26GFXWalk(address: image.base + UInt64(offset), control: control,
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

// MARK: - Register Bank & Exception State

/// Virtual EL1/GL1 register bank state and caller-flag transitions for
/// the isolated GFX guarded execution experiment.
struct VPhoneH26GFXGuardBank: Equatable {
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
        guard callerFlags & 15 == 4 else { throw VPhoneT8110Error("Unexpected GFX caller processor state") }
        returnFlags = callerFlags
        return callerFlags | 0x3C5
    }

    /// Validate an EL1h caller CPSR (`M == 5`) for the cold-resume trampoline
    /// `GENTER #1` (`__arm_arch_resume_uat` -> `__rtk_mmu_gxf_config`).
    mutating func enterResumeConfig(callerFlags: UInt64) throws -> UInt64 {
        guard callerFlags & 15 == 5 else { throw VPhoneT8110Error("Unexpected GFX resume caller processor state") }
        returnFlags = callerFlags
        return callerFlags | 0x3C5
    }

    mutating func takeReturnFlags() -> UInt64? {
        defer { returnFlags = nil }
        return returnFlags
    }

    mutating func captureException(read: (Slot) throws -> UInt64) throws {
        savedException = try Self.exceptionSlots.map(read)
    }

    func restoreException(write: (Slot, UInt64) throws -> Void) throws {
        guard let savedException else { throw VPhoneT8110Error("Missing GFX exception bank") }
        for (slot, value) in zip(Self.exceptionSlots, savedException) { try write(slot, value) }
    }
}

// MARK: - Exception Classification & Stack Boundaries

/// Classify a breakpoint stop at the guarded synchronous exception vector.
/// Preserves the exact ESR, SPSR and stack-page bounds used by the lab.
enum VPhoneH26GFXGuardException: Equatable {
    static let writePermissionFaultESR: UInt64 = 0x9600_004F

    case tableWrite
    case stackWrite(offset: Int)
    case unexpected

    static func classify(active: Bool, hasRequest: Bool, pc: UInt64, vectors: UInt64,
                         esr: UInt64, spsr: UInt64, sp: UInt64, far: UInt64,
                         stackBase: UInt64, pageSize: Int = VPhoneDeviceRAM.pageSize,
                         lastChange: VPhoneGFXMappingChange.Kind?) -> Self? {
        guard active, hasRequest, vectors <= .max - 0x200, pc == vectors + 0x200 else { return nil }
        guard esr == writePermissionFaultESR, spsr & 15 == 5 else { return .unexpected }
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

// MARK: - Guarded Mapping Policy

/// Validate whether a decoded table-alias store may be retired in the
/// active isolated GL1 experiment.
enum VPhoneH26GFXGuardPolicy {
    static func shouldRetire(control: VPhoneGFXMappingChange?, committed: [VPhoneGFXMappingChange],
                             allowStack: Bool) -> Bool {
        control != nil && (committed.isEmpty || allowStack)
    }

    static func validateRetirement(change: VPhoneGFXMappingChange, control: VPhoneGFXMappingChange,
                                   committed: [VPhoneGFXMappingChange], stackTop: Int?,
                                   pageSize: Int = VPhoneDeviceRAM.pageSize) throws {
        if committed.isEmpty {
            guard change == control else { throw VPhoneT8110Error("GFX table write differs from control") }
        } else {
            guard committed == [control], change.kind == .stack,
                  change.source == control.source, stackTop == change.page + pageSize else {
                throw VPhoneT8110Error("Unexpected GFX guarded stack change")
            }
        }
    }
}

// MARK: - GL1 Map Request & Post-Map Stage-2 MMIO Observation

/// Decoded GL1 `command == 0x10` (`__rtk_mmu_map`) request descriptor read from
/// guest writable memory at `GENTER #1`.
struct VPhoneH26GFXMapRequest: Encodable, Equatable {
    static let mapCommand: UInt32 = 0x10
    static let headerBytes = 16
    static let payloadBytes = 36

    let callOffset: Int
    var returnedTo: Int?
    let requestOffset: Int
    let command: UInt32
    let virtualAddress: String
    let physicalAddress: String
    let pageCount: UInt64
    let flags: String
    var result: String?

    init(callOffset: Int, requestAddress: UInt64, virtual: UInt64, codeBytes: Int, memorySize: Int,
         readBytes: (Int, Int) -> Data) throws {
        let invalid = VPhoneT8110Error("Invalid GFX GL1 map request")
        guard memorySize > codeBytes, virtual <= .max - UInt64(memorySize),
              requestAddress >= virtual + UInt64(codeBytes),
              requestAddress - virtual <= UInt64(memorySize - Self.headerBytes),
              requestAddress.isMultiple(of: 8) else { throw invalid }
        let headerOffset = Int(requestAddress - virtual)
        let header = readBytes(headerOffset, Self.headerBytes)
        guard header.count == Self.headerBytes else { throw invalid }
        let cmd = header.u32(0)
        let payloadAddress = header.u64(8)
        guard cmd == Self.mapCommand,
              payloadAddress >= virtual + UInt64(codeBytes),
              payloadAddress - virtual <= UInt64(memorySize - Self.payloadBytes),
              payloadAddress.isMultiple(of: 8) else { throw invalid }
        let payloadOffset = Int(payloadAddress - virtual)
        let body = readBytes(payloadOffset, Self.payloadBytes)
        guard body.count == Self.payloadBytes else { throw invalid }
        let vaPFN = body.u64(0)
        let physPFN = body.u64(8)
        let count = body.u64(16)
        let rawFlags = body.u32(24)
        let page = UInt64(VPhoneDeviceRAM.pageSize)
        guard count > 0, rawFlags >> 24 == 0,
              vaPFN < (1 << 50), count <= (1 << 50) - vaPFN,
              physPFN <= (1 << (36 - 14)), count <= (1 << (36 - 14)) - physPFN else { throw invalid }
        // 64-bit canonical TTBR1 address check: high 25 bits all 1 (39-bit T1SZ=25).
        let canonicalVA = vaPFN << 14
        let byteCount = count * page
        let (endVA, overflow) = canonicalVA.addingReportingOverflow(byteCount)
        guard canonicalVA | ((1 << 39) - 1) == .max, !overflow || endVA == 0 else { throw invalid }
        let pa = physPFN << 14
        self.callOffset = callOffset
        self.requestOffset = headerOffset
        self.command = cmd
        self.virtualAddress = "0x" + String(canonicalVA, radix: 16)
        self.physicalAddress = "0x" + String(pa, radix: 16)
        self.pageCount = count
        self.flags = "0x" + String(rawFlags, radix: 16)
    }
}

/// Decoded GL1 UAT command (`command == 2` `__rtk_mmu_uat_idle`,
/// `command == 3` `__rtk_mmu_uat_wake`, or opt-in `command == 0x21`
/// `__rtk_mmu_uat_flush_request`) invoked through `GENTER #1`.
struct VPhoneGFXUATCommand: Encodable, Equatable {
    static let idleCommand: UInt32 = 2
    static let wakeCommand: UInt32 = 3
    static let flushCommand: UInt32 = 0x21

    let callOffset: Int
    var returnedTo: Int?
    let requestOffset: Int
    let command: UInt32
    let contextID: UInt32?
    var result: String?

    init(callOffset: Int, requestAddress: UInt64, virtual: UInt64, codeBytes: Int, memorySize: Int,
         allowFlush: Bool = false, readBytes: (Int, Int) -> Data) throws {
        let invalid = VPhoneT8110Error("Invalid GFX GL1 UAT command")
        guard memorySize > codeBytes, virtual <= .max - UInt64(memorySize),
              requestAddress >= virtual + UInt64(codeBytes),
              requestAddress - virtual <= UInt64(memorySize - 8),
              requestAddress.isMultiple(of: 8) else { throw invalid }
        let headerOffset = Int(requestAddress - virtual)
        let header = readBytes(headerOffset, 4)
        guard header.count == 4 else { throw invalid }
        let cmd = header.u32(0)
        if cmd == Self.idleCommand || cmd == Self.wakeCommand {
            self.callOffset = callOffset
            self.requestOffset = headerOffset
            self.command = cmd
            self.contextID = nil
            return
        }
        guard allowFlush, cmd == Self.flushCommand,
              requestAddress - virtual <= UInt64(memorySize - 16) else { throw invalid }
        let fullHeader = readBytes(headerOffset, 16)
        guard fullHeader.count == 16 else { throw invalid }
        let payloadAddress = fullHeader.u64(8)
        guard payloadAddress >= virtual + UInt64(codeBytes),
              payloadAddress - virtual <= UInt64(memorySize - 8),
              payloadAddress.isMultiple(of: 8) else { throw invalid }
        let body = readBytes(Int(payloadAddress - virtual), 8)
        guard body.count == 8 else { throw invalid }
        self.callOffset = callOffset
        self.requestOffset = headerOffset
        self.command = cmd
        self.contextID = body.u32(4)
    }
}

/// Read-only verification of a post-`command == 0x10` Stage-2 MMIO trap,
/// proving that Guest Stage-1 translated the mapped TTBR1 virtual address
/// into the exact trapped Stage-2 IPA with Device-memory attributes.
struct VPhoneH26GFXMMIOAccess: Encodable, Equatable {
    let pc: String
    let pcOffset: Int
    let syndrome: String
    let virtualAddress: String
    let physicalAddress: String
    let write: Bool
    let width: Int
    let register: UInt32
    let instructionWord: String
    let attrIndex: Int
    let leafDescriptor: String
    let el1ShadowLeaf: String
    let el1Permission: VPhoneH26GFXShadowTables.Permission
    let gl1Permission: VPhoneH26GFXShadowTables.Permission
    let walk: VPhoneH26GFXWalk

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.pc == rhs.pc && lhs.pcOffset == rhs.pcOffset && lhs.syndrome == rhs.syndrome &&
            lhs.virtualAddress == rhs.virtualAddress && lhs.physicalAddress == rhs.physicalAddress &&
            lhs.write == rhs.write && lhs.width == rhs.width && lhs.register == rhs.register &&
            lhs.instructionWord == rhs.instructionWord && lhs.attrIndex == rhs.attrIndex &&
            lhs.leafDescriptor == rhs.leafDescriptor && lhs.el1ShadowLeaf == rhs.el1ShadowLeaf &&
            lhs.el1Permission == rhs.el1Permission && lhs.gl1Permission == rhs.gl1Permission &&
            lhs.walk.ipa == rhs.walk.ipa && lhs.walk.leaf == rhs.walk.leaf
    }

    init(pc: UInt64, syndrome: UInt64, far: UInt64, ipa: UInt64,
         virtual: UInt64, text: Data, sprrEL1: UInt64,
         control: UInt64, root: UInt64, tables: Data,
         external: VPhoneH26GFXWalk.ExternalTable? = nil) throws {
        let invalid = VPhoneT8110Error("Invalid GFX Stage-2 MMIO observation")
        guard text.count >= 4, virtual <= .max - UInt64(text.count),
              pc >= virtual, pc - virtual <= UInt64(text.count - 4), pc.isMultiple(of: 4),
              syndrome >> 26 == 0x24 else { throw invalid }
        let decoded = vphone_mmio_access(syndrome)
        guard decoded.valid, !decoded.sse,
              (decoded.width == 4 && !decoded.sf) || (decoded.width == 8 && decoded.sf) else { throw invalid }
        let offset = Int(pc - virtual)
        let word = text.u32(offset)
        let walked = try VPhoneH26GFXWalk(address: far, control: control, root: root, base: root,
                                       tables: tables, external: external)
        guard walked.plainTables, walked.physical == ipa else { throw invalid }
        let el1Perm = try VPhoneH26GFXShadowTables.permission(forLeaf: walked.leaf, sprrEL1: sprrEL1, guarded: false)
        let gl1Perm = try VPhoneH26GFXShadowTables.permission(forLeaf: walked.leaf, sprrEL1: sprrEL1, guarded: true)
        let shadowLeaf = try VPhoneH26GFXShadowTables.translateLeaf(walked.leaf, sprrEL1: sprrEL1, guarded: false)
        func hex(_ v: UInt64) -> String { "0x" + String(v, radix: 16) }
        self.pc = hex(pc)
        self.pcOffset = offset
        self.syndrome = hex(syndrome)
        self.virtualAddress = hex(far)
        self.physicalAddress = hex(ipa)
        self.write = decoded.store
        self.width = Int(decoded.width)
        self.register = decoded.reg
        self.instructionWord = hex(UInt64(word))
        self.attrIndex = Int((walked.leaf >> 2) & 7)
        self.leafDescriptor = hex(walked.leaf)
        self.el1ShadowLeaf = hex(shadowLeaf)
        self.el1Permission = el1Perm
        self.gl1Permission = gl1Perm
        self.walk = walked
    }
}
