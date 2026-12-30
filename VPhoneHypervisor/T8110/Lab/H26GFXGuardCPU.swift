import Foundation
import Hypervisor

/// Observe GENTER before the guest would take the undefined-instruction
/// exception. GL1 is a guest register bank on this one private vCPU.
/// Run the firmware's own setup instructions with the existing page
/// tables. No other VM, interrupt source or DMA endpoint is attached.
final class VPhoneH26GFXGuardCPU {
    struct Report: Encodable {
        let layout: VPhoneH26GFXGuardLayout
        var call, selector, stack, secondary, dispatcher: Int?
        var dataUnchanged: Bool?
        var returnedTo, nextSelector, request: Int?
        var command: UInt32?
        var aliases: VPhoneGFXTableAliases?
        var pending: VPhoneGFXMappingChange?
        var changes = [VPhoneGFXMappingChange]()
        var stackFault: Int?
        var shadow: VPhoneH26GFXShadowTables.Report?
        var el1Fault: VPhoneH26GFXSyncFault?
        var el1SVCs: Int?
        var mapRequests: [VPhoneH26GFXMapRequest]?
        var uatCommands: [VPhoneGFXUATCommand]?
        var mmioAccess: VPhoneH26GFXMMIOAccess?
        var resumeConfigCall, resumeConfigReturnedTo: Int?
    }

    private struct Point {
        let value, control: hv_sys_reg_t
        let savedValue, savedControl: UInt64
    }

    private var cpu: hv_vcpu_t
    private let mode: VPhoneH26ASCEntry.Mode
    private let image: VPhoneASCPreload
    private let payload: UnsafeMutableRawPointer
    private let controlStore: VPhoneGFXMappingChange?
    private let entry, vectors: UInt64
    let el1Vectors: UInt64
    private let physical, root, control, sprr: UInt64
    private var tables: Data
    private let window: VPhoneH26GFXTableWindow
    private let uat: VPhoneGFXUATLayout?
    private var points = [Point]()
    private var initialData: Data?
    private var bank: VPhoneH26GFXGuardBank
    private var callOffset: Int?
    private var shadowTables: VPhoneH26GFXShadowTables?
    private var el1ShadowStorage: UnsafeMutableRawPointer?
    private var gl1ShadowStorage: UnsafeMutableRawPointer?
    private var el1SharedShadowStorage: UnsafeMutableRawPointer?
    private var gl1SharedShadowStorage: UnsafeMutableRawPointer?
    private var sharedShadowBytes = 0
    private var savedTTBR0: UInt64 = 0
    private var dispatcherReturnedTo: Int?
    private var activeMapRequestIndex: Int?
    private var activeUATCommandIndex: Int?
    private var shadowWriteCount = 0
    private var el1VectorAtNext = false
    private var el1SVCCount = 0
    private(set) var awaitingResumeReattach = false
    private var resumingConfig = false
    private(set) var report: Report
    private(set) var stop: String?
    private(set) var active = false
    var usesShadowTables: Bool { shadowTables != nil }

    init(cpu: hv_vcpu_t, mode: VPhoneH26ASCEntry.Mode, image: VPhoneASCPreload, payload: UnsafeMutableRawPointer,
         gfx: VPhoneH26GFXEntry, permissions: VPhoneSPRR, physical: UInt64, uat: VPhoneGFXUATLayout? = nil,
         system: (hv_sys_reg_t) throws -> UInt64) throws {
        guard gfx.setup.complete, let start = gfx.setup.entry, let vector = gfx.setup.vectors,
              start.walk.physical >= physical, vector.walk.physical >= physical else {
            throw VPhoneT8110Error("Missing GFX guarded vectors")
        }
        self.cpu = cpu
        self.mode = mode
        self.image = image
        self.payload = payload
        controlStore = gfx.restriction
        window = gfx.window
        self.uat = uat
        self.physical = physical
        sprr = permissions.el1
        entry = image.base + (start.walk.physical - physical)
        vectors = image.base + (vector.walk.physical - physical)
        el1Vectors = try system(HV_SYS_REG_VBAR_EL1)
        bank = VPhoneH26GFXGuardBank(vectors: vectors)
        root = try system(HV_SYS_REG_TTBR1_EL1)
        control = try system(HV_SYS_REG_TCR_EL1)
        tables = Data(bytes: payload + window.offset, count: window.count)
        let layout = try VPhoneH26GFXGuardLayout(image: image, physical: physical, permissions: permissions,
                                              control: control, root: root, tables: tables)
        report = Report(layout: layout)
        // Slot 0 belongs to the standard EL1 vector observer.
        let slots = [(HV_SYS_REG_DBGBVR1_EL1, HV_SYS_REG_DBGBCR1_EL1),
                     (HV_SYS_REG_DBGBVR2_EL1, HV_SYS_REG_DBGBCR2_EL1),
                     (HV_SYS_REG_DBGBVR3_EL1, HV_SYS_REG_DBGBCR3_EL1),
                     (HV_SYS_REG_DBGBVR4_EL1, HV_SYS_REG_DBGBCR4_EL1),
                     (HV_SYS_REG_DBGBVR5_EL1, HV_SYS_REG_DBGBCR5_EL1)]
        let offsets = layout.enters + layout.exits
        guard offsets.count <= slots.count else { throw VPhoneT8110Error("Too many GFX guarded sites") }
        for (value, control) in slots.prefix(offsets.count) {
            let saved = try system(control)
            guard saved & 1 == 0 else { throw VPhoneT8110Error("GFX guard needs an available breakpoint") }
            points.append(try Point(value: value, control: control, savedValue: system(value), savedControl: saved))
        }
        for (offset, point) in zip(offsets, points) {
            try put(point.value, image.base + UInt64(offset))
            try put(point.control, 0x1E3)
        }
    }

    private func put(_ field: hv_sys_reg_t, _ value: UInt64) throws {
        try requireHV(hv_vcpu_set_sys_reg(cpu, field, value), "set GFX virtual CPU register")
    }

    private func read(_ field: hv_reg_t) throws -> UInt64 {
        var value: UInt64 = 0
        try requireHV(hv_vcpu_get_reg(cpu, field, &value), "read GFX guarded state")
        return value
    }

    private func sysReg(for slot: VPhoneH26GFXGuardBank.Slot) -> hv_sys_reg_t {
        switch slot {
        case .sp: HV_SYS_REG_SP_EL1
        case .elr: HV_SYS_REG_ELR_EL1
        case .spsr: HV_SYS_REG_SPSR_EL1
        case .far: HV_SYS_REG_FAR_EL1
        case .esr: HV_SYS_REG_ESR_EL1
        case .tpidr: HV_SYS_REG_TPIDR_EL1
        case .vbar: HV_SYS_REG_VBAR_EL1
        }
    }

    /// The guest uses the current EL1 bank while the other bank stays
    /// private to this vCPU. Leave SP_EL0 and the general registers live.
    private func switchBank(_ system: (hv_sys_reg_t) throws -> UInt64) throws {
        try bank.swap(read: { try system(sysReg(for: $0)) },
                      write: { try put(sysReg(for: $0), $1) })
    }

    private func activateShadowTables(_ system: (hv_sys_reg_t) throws -> UInt64) throws {
        guard shadowTables == nil else { return }
        let bytes = VPhoneH26GFXShadowTables.tableBytes
        guard window.count == bytes else { throw VPhoneT8110Error("Unexpected GFX table window size") }
        let el1Base = physical + VPhoneH26GFXShadowTables.el1ShadowOffset
        let gl1Base = physical + VPhoneH26GFXShadowTables.gl1ShadowOffset
        let current = Data(bytes: payload + window.offset, count: bytes)
        let shadow = try VPhoneH26GFXShadowTables(guestRoot: root, el1ShadowBase: el1Base,
                                               gl1ShadowBase: gl1Base, sprrEL1: sprr,
                                               control: control, guestTables: current,
                                               sharedRegion: uat?.shadowSharedRegion)
        guard let el1Raw = mmap(nil, bytes, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0),
              el1Raw != MAP_FAILED else { throw VPhoneT8110Error("Unavailable EL1 shadow table storage") }
        guard let gl1Raw = mmap(nil, bytes, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0),
              gl1Raw != MAP_FAILED else {
            munmap(el1Raw, bytes)
            throw VPhoneT8110Error("Unavailable GL1 shadow table storage")
        }
        shadow.el1Shadow.copyBytes(to: el1Raw.assumingMemoryBound(to: UInt8.self), count: bytes)
        shadow.gl1Shadow.copyBytes(to: gl1Raw.assumingMemoryBound(to: UInt8.self), count: bytes)
        var el1SharedRaw: UnsafeMutableRawPointer?
        var gl1SharedRaw: UnsafeMutableRawPointer?
        var sharedCount = 0
        if let shared = shadow.sharedRegion, let el1Shared = shadow.el1SharedShadow, let gl1Shared = shadow.gl1SharedShadow {
            sharedCount = shared.guestTables.count
            guard let el1S = mmap(nil, sharedCount, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0),
                  el1S != MAP_FAILED else {
                munmap(gl1Raw, bytes)
                munmap(el1Raw, bytes)
                throw VPhoneT8110Error("Unavailable EL1 shared-region shadow storage")
            }
            guard let gl1S = mmap(nil, sharedCount, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0),
                  gl1S != MAP_FAILED else {
                munmap(el1S, sharedCount)
                munmap(gl1Raw, bytes)
                munmap(el1Raw, bytes)
                throw VPhoneT8110Error("Unavailable GL1 shared-region shadow storage")
            }
            el1Shared.copyBytes(to: el1S.assumingMemoryBound(to: UInt8.self), count: sharedCount)
            gl1Shared.copyBytes(to: gl1S.assumingMemoryBound(to: UInt8.self), count: sharedCount)
            el1SharedRaw = el1S
            gl1SharedRaw = gl1S
        }
        do {
            try requireHV(hv_vm_map(el1Raw, el1Base, bytes, UInt64(HV_MEMORY_READ)), "map EL1 shadow tables")
            do {
                try requireHV(hv_vm_map(gl1Raw, gl1Base, bytes, UInt64(HV_MEMORY_READ)), "map GL1 shadow tables")
                if let shared = shadow.sharedRegion, let el1S = el1SharedRaw, let gl1S = gl1SharedRaw {
                    try requireHV(hv_vm_map(el1S, shared.el1ShadowL2Base, sharedCount, UInt64(HV_MEMORY_READ)),
                                  "map EL1 shared-region shadow tables")
                    do {
                        try requireHV(hv_vm_map(gl1S, shared.gl1ShadowL2Base, sharedCount, UInt64(HV_MEMORY_READ)),
                                      "map GL1 shared-region shadow tables")
                    } catch {
                        hv_vm_unmap(shared.el1ShadowL2Base, sharedCount)
                        throw error
                    }
                }
                do {
                    try requireHV(hv_vm_protect(root, bytes, UInt64(HV_MEMORY_READ)), "write-protect GFX guest tables")
                } catch {
                    if let shared = shadow.sharedRegion {
                        hv_vm_unmap(shared.gl1ShadowL2Base, sharedCount)
                        hv_vm_unmap(shared.el1ShadowL2Base, sharedCount)
                    }
                    throw error
                }
            } catch {
                hv_vm_unmap(gl1Base, bytes)
                hv_vm_unmap(el1Base, bytes)
                throw error
            }
        } catch {
            if let gl1S = gl1SharedRaw { munmap(gl1S, sharedCount) }
            if let el1S = el1SharedRaw { munmap(el1S, sharedCount) }
            munmap(gl1Raw, bytes)
            munmap(el1Raw, bytes)
            throw error
        }
        savedTTBR0 = try system(HV_SYS_REG_TTBR0_EL1)
        el1ShadowStorage = el1Raw
        gl1ShadowStorage = gl1Raw
        el1SharedShadowStorage = el1SharedRaw
        gl1SharedShadowStorage = gl1SharedRaw
        sharedShadowBytes = sharedCount
        shadowTables = shadow
        tables = Data()
        report.shadow = try shadow.report(dispatcherReturnedTo: dispatcherReturnedTo)
    }

    private func selectShadowBank(guarded: Bool) throws {
        guard let shadow = shadowTables else { return }
        let rootBase = guarded ? shadow.gl1ShadowBase : shadow.el1ShadowBase
        let asid = guarded ? VPhoneH26GFXShadowTables.gl1ASID : VPhoneH26GFXShadowTables.el1ASID
        try put(HV_SYS_REG_TTBR1_EL1, rootBase)
        try put(HV_SYS_REG_TTBR0_EL1, (asid << 48) | (savedTTBR0 & 0x0000_FFFF_FFFF_FFFF))
    }

    deinit {
        let bytes = VPhoneH26GFXShadowTables.tableBytes
        if let gl1SharedShadowStorage { munmap(gl1SharedShadowStorage, sharedShadowBytes) }
        if let el1SharedShadowStorage { munmap(el1SharedShadowStorage, sharedShadowBytes) }
        if let gl1ShadowStorage { munmap(gl1ShadowStorage, bytes) }
        if let el1ShadowStorage { munmap(el1ShadowStorage, bytes) }
    }

    func prepareColdReset(newCPU: hv_vcpu_t) throws {
        guard !active, shadowTables != nil, dispatcherReturnedTo != nil,
              activeMapRequestIndex == nil, activeUATCommandIndex == nil else {
            throw VPhoneT8110Error("Invalid GFX guard state for cold reset")
        }
        cpu = newCPU
        callOffset = nil
        el1VectorAtNext = false
        bank = VPhoneH26GFXGuardBank(vectors: vectors)
        points = []
        awaitingResumeReattach = true
        resumingConfig = false
    }

    func reattachAfterColdResume(gfx: VPhoneH26GFXEntry, permissions: VPhoneSPRR,
                                 system: (hv_sys_reg_t) throws -> UInt64) throws {
        guard awaitingResumeReattach, !active, shadowTables != nil,
              gfx.setup.complete, let start = gfx.setup.entry, let vector = gfx.setup.vectors,
              start.walk.physical == physical + (entry - image.base),
              vector.walk.physical == physical + (vectors - image.base),
              permissions.config == 0xF3, permissions.el1 == sprr,
              permissions.slots[7] == 0xF6D8, permissions.slots.compactMap({ $0 }).count == 1,
              try system(HV_SYS_REG_TTBR1_EL1) == root,
              try system(HV_SYS_REG_TCR_EL1) == control,
              try system(HV_SYS_REG_SCTLR_EL1) & 1 != 0 else {
            throw VPhoneT8110Error("Invalid GFX cold-resume guard state")
        }
        let slots = [(HV_SYS_REG_DBGBVR1_EL1, HV_SYS_REG_DBGBCR1_EL1),
                     (HV_SYS_REG_DBGBVR2_EL1, HV_SYS_REG_DBGBCR2_EL1),
                     (HV_SYS_REG_DBGBVR3_EL1, HV_SYS_REG_DBGBCR3_EL1),
                     (HV_SYS_REG_DBGBVR4_EL1, HV_SYS_REG_DBGBCR4_EL1),
                     (HV_SYS_REG_DBGBVR5_EL1, HV_SYS_REG_DBGBCR5_EL1)]
        let offsets = report.layout.enters + report.layout.exits
        guard offsets.count <= slots.count else { throw VPhoneT8110Error("Too many GFX guarded sites") }
        for (value, control) in slots.prefix(offsets.count) {
            let saved = try system(control)
            guard saved & 1 == 0 else { throw VPhoneT8110Error("GFX resume guard needs an available breakpoint") }
            points.append(try Point(value: value, control: control, savedValue: system(value), savedControl: saved))
        }
        for (offset, point) in zip(offsets, points) {
            try put(point.value, image.base + UInt64(offset))
            try put(point.control, 0x1E3)
        }
        try selectShadowBank(guarded: false)
        awaitingResumeReattach = false
        resumingConfig = true
        try validate(system)
    }

    func close() throws {
        if let shadow = shadowTables {
            try shadow.verifySynthesisParity()
            report.shadow = try shadow.report(dispatcherReturnedTo: dispatcherReturnedTo)
            tables = shadow.guestTables
            let bytes = VPhoneH26GFXShadowTables.tableBytes
            if !awaitingResumeReattach {
                try put(HV_SYS_REG_TTBR1_EL1, root)
                try put(HV_SYS_REG_TTBR0_EL1, savedTTBR0)
            }
            try requireHV(hv_vm_protect(root, bytes, UInt64(HV_MEMORY_READ | HV_MEMORY_WRITE)),
                          "restore GFX guest table permissions")
            if let shared = shadow.sharedRegion {
                hv_vm_unmap(shared.gl1ShadowL2Base, sharedShadowBytes)
                hv_vm_unmap(shared.el1ShadowL2Base, sharedShadowBytes)
            }
            if let gl1SharedShadowStorage { munmap(gl1SharedShadowStorage, sharedShadowBytes) }
            if let el1SharedShadowStorage { munmap(el1SharedShadowStorage, sharedShadowBytes) }
            gl1SharedShadowStorage = nil
            el1SharedShadowStorage = nil
            sharedShadowBytes = 0
            hv_vm_unmap(shadow.gl1ShadowBase, bytes)
            hv_vm_unmap(shadow.el1ShadowBase, bytes)
            if let gl1ShadowStorage { munmap(gl1ShadowStorage, bytes) }
            if let el1ShadowStorage { munmap(el1ShadowStorage, bytes) }
            gl1ShadowStorage = nil
            el1ShadowStorage = nil
            shadowTables = nil
        }
        for p in points {
            try put(p.control, p.savedControl)
            try put(p.value, p.savedValue)
        }
    }

    private func validateTranslationRegisters(_ system: (hv_sys_reg_t) throws -> UInt64) throws {
        let expectedRoot: UInt64
        if let shadow = shadowTables {
            expectedRoot = active ? shadow.gl1ShadowBase : shadow.el1ShadowBase
            let expectedASID = active ? VPhoneH26GFXShadowTables.gl1ASID : VPhoneH26GFXShadowTables.el1ASID
            let expectedTTBR0 = (expectedASID << 48) | (savedTTBR0 & 0x0000_FFFF_FFFF_FFFF)
            guard try system(HV_SYS_REG_TTBR0_EL1) == expectedTTBR0 else {
                throw VPhoneT8110Error("GFX shadow ASID register changed")
            }
        } else {
            expectedRoot = root
        }
        guard try system(HV_SYS_REG_TTBR1_EL1) == expectedRoot, try system(HV_SYS_REG_TCR_EL1) == control,
              try system(HV_SYS_REG_SCTLR_EL1) & 1 != 0 else {
            throw VPhoneT8110Error("GFX guard translation registers changed")
        }
    }

    private func validate(_ system: (hv_sys_reg_t) throws -> UInt64) throws {
        try validateTranslationRegisters(system)
        let authoritative = shadowTables?.guestTables ?? tables
        guard authoritative.withUnsafeBytes({ memcmp(payload + window.offset, $0.baseAddress!, window.count) == 0 }) else {
            throw VPhoneT8110Error("GFX guard tables changed")
        }
        if let shadow = shadowTables, let el1ShadowStorage, let gl1ShadowStorage {
            guard shadow.el1Shadow.withUnsafeBytes({ memcmp(el1ShadowStorage, $0.baseAddress!, window.count) == 0 }),
                  shadow.gl1Shadow.withUnsafeBytes({ memcmp(gl1ShadowStorage, $0.baseAddress!, window.count) == 0 }) else {
                throw VPhoneT8110Error("GFX shadow tables diverged")
            }
            if let el1Shared = shadow.el1SharedShadow, let gl1Shared = shadow.gl1SharedShadow,
               let el1SharedShadowStorage, let gl1SharedShadowStorage {
                guard el1Shared.withUnsafeBytes({ memcmp(el1SharedShadowStorage, $0.baseAddress!, sharedShadowBytes) == 0 }),
                      gl1Shared.withUnsafeBytes({ memcmp(gl1SharedShadowStorage, $0.baseAddress!, sharedShadowBytes) == 0 }) else {
                    throw VPhoneT8110Error("GFX shared-region shadow tables diverged")
                }
            }
        }
        // The RX range also contains the RTKit patchbay input fields.
        // Compare with the same prepared image used by ASCEntry.
        guard window.preload.withUnsafeBytes({ memcmp(payload, $0.baseAddress!, image.codeBytes) == 0 }) else {
            throw VPhoneT8110Error("GFX guard preload changed")
        }
        if let initialData {
            report.dataUnchanged = initialData.withUnsafeBytes {
                memcmp(payload + image.codeBytes, $0.baseAddress!, initialData.count) == 0
            }
            guard report.dataUnchanged == true else { throw VPhoneT8110Error("Unexpected GFX setup data write") }
        }
    }

    /// Emulate a stage-2 trapped GL1 page-table store in shadow-table modes,
    /// keeping the authoritative guest tables and both EL1/GL1 shadow banks in lockstep.
    func tableStore(pc: UInt64, syndrome: UInt64, far: UInt64, ipa: UInt64,
                    system: (hv_sys_reg_t) throws -> UInt64) throws -> Bool {
        guard shadowTables != nil, let el1ShadowStorage, let gl1ShadowStorage,
              syndrome >> 26 == 0x24, syndrome & 64 != 0,
              ipa >= root, ipa - root < UInt64(window.count) else { return false }
        let allowGrowth = mode.gfxPlatformAddresses
        let writeLimit = allowGrowth ? 8192 : 256
        guard active, shadowWriteCount < writeLimit,
              pc >= image.base, pc - image.base <= UInt64(image.codeBytes - 4), pc.isMultiple(of: 4) else {
            return false
        }
        if allowGrowth {
            try validateTranslationRegisters(system)
        } else {
            try validate(system)
        }
        let word = image.memory.u32(Int(pc - image.base))
        let result = try shadowTables!.applyGuardedTableWrite(guarded: active, pc: pc, instruction: word,
                                                              far: far, ipa: ipa, virtual: image.base,
                                                              text: image.codeBytes,
                                                              allowHierarchyGrowth: allowGrowth,
                                                              allowSharedRegionToggle: mode.gfxUATIdleEnabled) { index in
            try read(hv_reg_t(rawValue: HV_REG_X0.rawValue + index))
        }
        let guestBuffer = UnsafeMutableRawBufferPointer(start: payload + window.offset, count: window.count)
        guestBuffer.storeBytes(of: result.after.littleEndian, toByteOffset: result.offset, as: UInt64.self)
        shadowWriteCount += 1
        if result.shadowChanged, let shadow = shadowTables {
            switch result.kind {
            case .leafUpdate:
                let el1Buffer = UnsafeMutableRawBufferPointer(start: el1ShadowStorage, count: window.count)
                let gl1Buffer = UnsafeMutableRawBufferPointer(start: gl1ShadowStorage, count: window.count)
                el1Buffer.storeBytes(of: shadow.el1Shadow.u64(result.offset).littleEndian,
                                     toByteOffset: result.offset, as: UInt64.self)
                gl1Buffer.storeBytes(of: shadow.gl1Shadow.u64(result.offset).littleEndian,
                                     toByteOffset: result.offset, as: UInt64.self)
                if !allowGrowth {
                    report.shadow = try shadow.report(dispatcherReturnedTo: dispatcherReturnedTo)
                    try validate(system)
                }
            case .tableLink:
                shadow.el1Shadow.copyBytes(to: el1ShadowStorage.assumingMemoryBound(to: UInt8.self), count: window.count)
                shadow.gl1Shadow.copyBytes(to: gl1ShadowStorage.assumingMemoryBound(to: UInt8.self), count: window.count)
                report.shadow = try shadow.report(dispatcherReturnedTo: dispatcherReturnedTo)
                try validate(system)
            case .initializedEntry:
                break
            }
        }
        try requireHV(hv_vcpu_set_reg(cpu, HV_REG_PC, pc + 4), "complete guarded GFX shadow table store")
        return true
    }

    /// Read-only verification of an unmapped Stage-2 MMIO trap in `gfx-mmio-map`
    /// (wrapper window via `command == 0x10`), `gfx-agx-init` (Fender window via `Gx2S`),
    /// or `gfx-agx-ready` (cluster-config register in `CpAd`).
    func recordMMIOAccess(pc: UInt64, syndrome: UInt64, far: UInt64, ipa: UInt64,
                          system: (hv_sys_reg_t) throws -> UInt64) throws {
        guard (mode == .gfxMMIOMap || mode == .gfxAGXInit || mode == .gfxAGXReady || mode.gfxRecordSGXMMIOFault),
              !active, dispatcherReturnedTo != nil,
              activeMapRequestIndex == nil, activeUATCommandIndex == nil,
              let shadow = shadowTables else { return }
        try validate(system)
        report.mmioAccess = try VPhoneH26GFXMMIOAccess(pc: pc, syndrome: syndrome, far: far, ipa: ipa,
                                                    virtual: image.base, text: image.memory.prefix(image.codeBytes),
                                                    sprrEL1: sprr, control: control, root: root,
                                                    tables: shadow.guestTables,
                                                    external: uat?.externalWalkTable)
    }

    private func mapping(_ site: UInt64, far: UInt64,
                         system: (hv_sys_reg_t) throws -> UInt64) throws -> VPhoneGFXMappingChange {
        guard site >= image.base, site.isMultiple(of: 4), site - image.base < image.codeBytes,
              active, report.command == 1 else { throw VPhoneT8110Error("Invalid GFX mapping instruction") }
        let current = Data(bytes: payload + window.offset, count: window.count)
        let change = try VPhoneGFXMappingChange(guarded: active, pc: site,
            instruction: image.memory.u32(Int(site - image.base)), far: far, virtual: image.base,
            physical: VPhoneASCPreload.isolatedBase, text: image.codeBytes, sprr: sprr,
            control: control, root: root, tables: current) { index in
            try read(hv_reg_t(rawValue: HV_REG_X0.rawValue + index))
        }
        if report.aliases == nil {
            report.aliases = try VPhoneGFXTableAliases(far: change.virtualAddress, sprr: sprr, control: control,
                                                       root: root, before: tables, after: current)
            tables = current
        }
        try validate(system)
        return change
    }

    /// Read-only inspection of a post-GEXIT EL1 synchronous exception when
    /// `gfx-shadow` hits the guest's EL1 vector table.
    private func inspectEL1Fault(_ system: (hv_sys_reg_t) throws -> UInt64) throws -> VPhoneH26GFXSyncFault {
        let elr = try system(HV_SYS_REG_ELR_EL1)
        let esr = try system(HV_SYS_REG_ESR_EL1)
        let far = try system(HV_SYS_REG_FAR_EL1)
        let spsr = try system(HV_SYS_REG_SPSR_EL1)
        let spEL0 = try system(HV_SYS_REG_SP_EL0)
        let spEL1 = try system(HV_SYS_REG_SP_EL1)
        let tcr = try system(HV_SYS_REG_TCR_EL1)
        let ttbr0 = savedTTBR0
        let authoritativeTables = shadowTables?.guestTables ?? tables
        let platformParameters: [VPhoneH26GFXSyncFault.PlatformParameter]
        if let patchbay = image.sections["_rtk_patchbay"] {
            platformParameters = try VPhoneH26GFXSyncFault.platformParameters(in: window.preload, section: patchbay)
        } else {
            platformParameters = []
        }
        return try VPhoneH26GFXSyncFault(elr: elr, esr: esr, far: far, spsr: spsr,
                                      tcr: tcr, ttbr0: ttbr0, spEL0: spEL0, spEL1: spEL1,
                                      virtual: image.base, text: image.memory.prefix(image.codeBytes),
                                      platformParameters: platformParameters,
                                      register: { index in
                                          try read(hv_reg_t(rawValue: HV_REG_X0.rawValue + index))
                                      },
                                      readWord64: { va in
                                          guard va.isMultiple(of: 8), va >= image.base else { return nil }
                                          guard let walk = try? VPhoneH26GFXWalk(address: va, control: tcr, root: root,
                                                                              base: root, tables: authoritativeTables),
                                                walk.plainTables, walk.physical >= physical,
                                                walk.physical - physical <= UInt64(image.memory.count - 8) else {
                                              return nil
                                          }
                                          let byteOffset = Int(walk.physical - physical)
                                          return UInt64(littleEndian: payload.load(fromByteOffset: byteOffset, as: UInt64.self))
                                      })
    }

    /// Before the first `GENTER #1`, `__rtk_arm_start_bootstrap_area` maps
    /// `GptB` (`L3[2039]`, `flags=0x409`), `PplB` (`L3[2038]`, `flags=0x41b`),
    /// and the external shared region `Gx2S` (`L1[2] = sharedL2Base | 0x403`).
    /// Admit only those exact three zero-to-expected transitions.
    private func admitBootstrapUATMappings(_ uat: VPhoneGFXUATLayout) throws {
        let page = VPhoneDeviceRAM.pageSize
        let l1Offset = 2 * 8
        let gptOffset = 2 * page + 2039 * 8
        let pplOffset = 2 * page + 2038 * 8
        guard tables.count == VPhoneH26GFXShadowTables.tableBytes,
              tables.u64(l1Offset) == 0, tables.u64(gptOffset) == 0, tables.u64(pplOffset) == 0 else {
            throw VPhoneT8110Error("Unexpected pre-GL1 GFX UAT page-table state")
        }
        var expected = tables
        expected.putLE(uat.sharedL2Base | 0x403, at: l1Offset)
        expected.putLE(uat.gptbatBase | 0x0060_0000_0000_04CB, at: gptOffset)
        expected.putLE(uat.pplBase | 0x0060_0000_0000_044B, at: pplOffset)
        guard expected.withUnsafeBytes({ memcmp(payload + window.offset, $0.baseAddress!, window.count) == 0 }) else {
            throw VPhoneT8110Error("GFX guard tables changed")
        }
        tables = expected
    }

    /// Return true only if the intercepted instruction was modeled.
    func breakpoint(_ pc: UInt64, system: (hv_sys_reg_t) throws -> UInt64) throws -> Bool {
        guard pc >= image.base, pc - image.base < image.codeBytes else { return false }
        let offset = Int(pc - image.base)
        if mode.gfxShadowTables, !active, dispatcherReturnedTo != nil {
            let vbar = try system(HV_SYS_REG_VBAR_EL1)
            if el1VectorAtNext, pc == vbar + 4 {
                try put(HV_SYS_REG_DBGBVR0_EL1, vbar)
                el1VectorAtNext = false
                return true
            }
            if !el1VectorAtNext, pc == vbar {
                try validate(system)
                if mode.gfxASCSVCEnabled {
                    let esr = try system(HV_SYS_REG_ESR_EL1)
                    if esr >> 26 == 0x15 {
                        let svcLimit = mode.gfxAGXStreamFrameCount > 8 ? 2048 : 256
                        guard el1SVCCount < svcLimit else {
                            throw VPhoneT8110Error("GFX EL1 SVC observation limit reached")
                        }
                        el1SVCCount += 1
                        report.el1SVCs = el1SVCCount
                        try put(HV_SYS_REG_DBGBVR0_EL1, vbar + 4)
                        el1VectorAtNext = true
                        return true
                    }
                }
                report.el1Fault = try inspectEL1Fault(system)
                return false
            }
        }
        if active, report.request != nil, pc == vectors + 0x200 {
            stop = VPhoneH26GFXGuardException.unexpected.stopLabel
            let esr = try system(HV_SYS_REG_ESR_EL1)
            let spsr = try system(HV_SYS_REG_SPSR_EL1)
            let sp = try system(HV_SYS_REG_SP_EL1)
            let far = try system(HV_SYS_REG_FAR_EL1)
            if report.changes.last?.kind == .stack, esr == VPhoneH26GFXGuardException.writePermissionFaultESR,
               spsr & 15 == 5 {
                try validate(system)
            }
            let classification = VPhoneH26GFXGuardException.classify(active: active, hasRequest: report.request != nil,
                                                                  pc: pc, vectors: vectors, esr: esr, spsr: spsr,
                                                                  sp: sp, far: far,
                                                                  stackBase: image.base + UInt64(image.codeBytes),
                                                                  lastChange: report.changes.last?.kind)
            switch classification {
            case .stackWrite(let delta):
                report.stackFault = delta
                stop = VPhoneH26GFXGuardException.stackWrite(offset: delta).stopLabel
                return false
            case .unexpected, nil:
                return false
            case .tableWrite:
                let site = try system(HV_SYS_REG_ELR_EL1)
                let change = try mapping(site, far: far, system: system)
                if let controlStore, VPhoneH26GFXGuardPolicy.shouldRetire(control: controlStore,
                                                                       committed: report.changes,
                                                                       allowStack: mode == .gfxStackPage) {
                    guard bank.savedException != nil else { throw VPhoneT8110Error("Missing GFX exception bank") }
                    try VPhoneH26GFXGuardPolicy.validateRetirement(change: change, control: controlStore,
                                                                committed: report.changes, stackTop: report.stack)
                    let live = UnsafeMutableRawBufferPointer(start: payload + window.offset, count: window.count)
                    try change.commit(guarded: active, snapshot: &tables, live: live)
                    try validate(system)
                    report.changes.append(change)
                    // The ordinary EL1 permission check trapped a store that the
                    // virtual GL1 alias permits. Retire only that decoded store.
                    try bank.restoreException { try put(sysReg(for: $0), $1) }
                    try requireHV(hv_vcpu_set_reg(cpu, HV_REG_CPSR, spsr), "restore guarded GFX processor state")
                    try requireHV(hv_vcpu_set_reg(cpu, HV_REG_PC, site + 4), "complete guarded GFX table store")
                    stop = nil
                    return true
                }
                report.pending = change
                stop = VPhoneH26GFXGuardException.tableWrite.stopLabel
                return false
            }
        }
        if report.layout.enters.contains(offset) {
            guard !el1VectorAtNext else { throw VPhoneT8110Error("Unexpected GFX GENTER during EL1 vector step") }
            if !active, report.call == nil, shadowTables == nil, let uat {
                try admitBootstrapUATMappings(uat)
            }
            try validate(system)
            let flags = try read(HV_REG_CPSR)
            if !active, resumingConfig {
                guard offset != report.call, flags & 15 == 5 else {
                    throw VPhoneT8110Error("Unexpected GFX resume GENTER")
                }
                callOffset = offset
                report.resumeConfigCall = offset
                let guardedFlags = try bank.enterResumeConfig(callerFlags: flags)
                try switchBank(system)
                try selectShadowBank(guarded: true)
                try put(HV_SYS_REG_DBGBVR0_EL1, vectors + 0x200)
                try requireHV(hv_vcpu_set_reg(cpu, HV_REG_CPSR, guardedFlags), "select GFX guarded resume stack")
                try requireHV(hv_vcpu_set_reg(cpu, HV_REG_PC, entry), "enter GFX resume config")
                active = true
                return true
            }
            if !active, report.returnedTo != nil {
                let selector = try read(HV_REG_X1)
                report.nextSelector = Int(exactly: selector)
                if mode == .gfxReturn { stop = "guardedReentry"; return false }
                if mode == .gfxShadow, dispatcherReturnedTo != nil {
                    stop = "guardedShadowReentry"
                    return false
                }
                if mode.gfxPlatformAddresses, dispatcherReturnedTo != nil {
                    guard selector == 1, flags & 15 == 4, let target = report.dispatcher,
                          activeMapRequestIndex == nil, activeUATCommandIndex == nil else {
                        throw VPhoneT8110Error("Unexpected GFX map dispatch")
                    }
                    let request = try read(HV_REG_X0)
                    let readGuest: (Int, Int) -> Data = { off, len in
                        Data(bytes: self.payload + off, count: len)
                    }
                    let isUATCommand: Bool
                    if mode.gfxUATCommandsEnabled,
                       request >= image.base + UInt64(image.codeBytes),
                       request - image.base <= UInt64(image.memory.count - 8),
                       request.isMultiple(of: 8) {
                        let cmd = payload.load(fromByteOffset: Int(request - image.base), as: UInt32.self)
                        isUATCommand = (mode.gfxUATIdleEnabled &&
                            (cmd == VPhoneGFXUATCommand.idleCommand || cmd == VPhoneGFXUATCommand.wakeCommand)) ||
                            (mode.gfxUATFlushEnabled && cmd == VPhoneGFXUATCommand.flushCommand)
                    } else {
                        isUATCommand = false
                    }
                    if isUATCommand {
                        guard (report.uatCommands?.count ?? 0) < 4 else {
                            throw VPhoneT8110Error("Unexpected GFX UAT command count")
                        }
                        let uatCommand = try VPhoneGFXUATCommand(callOffset: offset, requestAddress: request,
                                                                 virtual: image.base, codeBytes: image.codeBytes,
                                                                 memorySize: image.memory.count,
                                                                 allowFlush: mode.gfxUATFlushEnabled,
                                                                 readBytes: readGuest)
                        var existing = report.uatCommands ?? []
                        existing.append(uatCommand)
                        report.uatCommands = existing
                        activeUATCommandIndex = existing.count - 1
                    } else {
                        guard (report.mapRequests?.count ?? 0) < 4 else {
                            throw VPhoneT8110Error("Unexpected GFX map dispatch")
                        }
                        let mapRequest = try VPhoneH26GFXMapRequest(callOffset: offset, requestAddress: request,
                                                                 virtual: image.base, codeBytes: image.codeBytes,
                                                                 memorySize: image.memory.count,
                                                                 readBytes: readGuest)
                        var existing = report.mapRequests ?? []
                        existing.append(mapRequest)
                        report.mapRequests = existing
                        activeMapRequestIndex = existing.count - 1
                    }
                    callOffset = offset
                    let guardedFlags = try bank.enter(callerFlags: flags)
                    try switchBank(system)
                    try bank.captureException { try system(sysReg(for: $0)) }
                    try selectShadowBank(guarded: true)
                    try put(HV_SYS_REG_DBGBVR0_EL1, vectors + 0x200)
                    try requireHV(hv_vcpu_set_reg(cpu, HV_REG_CPSR, guardedFlags), "select GFX guarded stack")
                    try requireHV(hv_vcpu_set_reg(cpu, HV_REG_PC, image.base + UInt64(target)), "enter GFX map dispatcher")
                    active = true
                    return true
                }
                guard selector == 1, flags & 15 == 4, let target = report.dispatcher, report.request == nil else {
                    throw VPhoneT8110Error("Unexpected GFX dispatch")
                }
                let request = try read(HV_REG_X0)
                guard request >= image.base + UInt64(image.codeBytes), request - image.base <= image.memory.count - 16,
                      request.isMultiple(of: 8) else { throw VPhoneT8110Error("Invalid GFX request address") }
                let index = Int(request - image.base)
                let command = payload.load(fromByteOffset: index, as: UInt32.self)
                guard command == 1 else { throw VPhoneT8110Error("Unsupported GFX request") }
                report.request = index
                report.command = command
                callOffset = offset
                if mode.gfxShadowTables { try activateShadowTables(system) }
                let guardedFlags = try bank.enter(callerFlags: flags)
                try switchBank(system)
                try bank.captureException { try system(sysReg(for: $0)) }
                if mode.gfxShadowTables { try selectShadowBank(guarded: true) }
                try put(HV_SYS_REG_DBGBVR0_EL1, vectors + 0x200)
                try requireHV(hv_vcpu_set_reg(cpu, HV_REG_CPSR, guardedFlags), "select GFX guarded stack")
                try requireHV(hv_vcpu_set_reg(cpu, HV_REG_PC, image.base + UInt64(target)), "enter GFX dispatcher")
                active = true
                return true
            }
            guard !active, report.call == nil, try read(HV_REG_X1) == 1, flags & 15 == 4 else {
                throw VPhoneT8110Error("Unexpected initial GFX GENTER")
            }
            report.call = offset
            report.selector = 1
            callOffset = offset
            if mode == .gfxEnter { stop = "guardedEntry"; return false }
            initialData = Data(bytes: payload + image.codeBytes, count: image.mapping.writable.count)
            let guardedFlags = try bank.enter(callerFlags: flags)
            try switchBank(system)
            try requireHV(hv_vcpu_set_reg(cpu, HV_REG_CPSR, guardedFlags), "select GFX guarded stack")
            try requireHV(hv_vcpu_set_reg(cpu, HV_REG_PC, entry), "enter virtual GFX GL1")
            active = true
            return true
        }
        guard report.layout.exits.contains(offset) else { return false }
        try shadowTables?.verifySynthesisParity()
        try validate(system)
        let expectedStackTop = image.base + UInt64(image.codeBytes + VPhoneDeviceRAM.pageSize)
        if resumingConfig {
            guard active, report.dispatcher == offset + 4, report.secondary != nil,
                  try system(HV_SYS_REG_SP_EL1) == expectedStackTop,
                  let call = callOffset, let returnFlags = bank.takeReturnFlags() else {
                throw VPhoneT8110Error("Incomplete GFX resume configuration")
            }
            try switchBank(system)
            try selectShadowBank(guarded: false)
            try put(HV_SYS_REG_DBGBVR0_EL1, el1Vectors)
            let next = call + 4
            try requireHV(hv_vcpu_set_reg(cpu, HV_REG_CPSR, returnFlags), "restore GFX resume caller")
            try requireHV(hv_vcpu_set_reg(cpu, HV_REG_PC, image.base + UInt64(next)), "return from GFX resume config")
            report.resumeConfigReturnedTo = next
            resumingConfig = false
            active = false
            return true
        }
        if mode.gfxShadowTables, shadowTables != nil, report.request != nil,
           dispatcherReturnedTo == nil || activeMapRequestIndex != nil || activeUATCommandIndex != nil {
            guard active, offset != (report.dispatcher ?? -1) - 4,
                  try system(HV_SYS_REG_SP_EL1) == expectedStackTop,
                  let call = callOffset, let returnFlags = bank.takeReturnFlags() else {
                throw VPhoneT8110Error("Incomplete GFX dispatcher return")
            }
            let next = call + 4
            if let mapIndex = activeMapRequestIndex {
                let returnCode = try read(HV_REG_X0) & 0xFFFF_FFFF
                report.mapRequests?[mapIndex].returnedTo = next
                report.mapRequests?[mapIndex].result = "0x" + String(returnCode, radix: 16)
                activeMapRequestIndex = nil
            } else if let uatIndex = activeUATCommandIndex {
                let returnCode = try read(HV_REG_X0) & 0xFFFF_FFFF
                report.uatCommands?[uatIndex].returnedTo = next
                report.uatCommands?[uatIndex].result = "0x" + String(returnCode, radix: 16)
                activeUATCommandIndex = nil
            } else {
                dispatcherReturnedTo = next
            }
            try switchBank(system)
            try selectShadowBank(guarded: false)
            let callerVectors = try system(HV_SYS_REG_VBAR_EL1)
            try put(HV_SYS_REG_DBGBVR0_EL1, callerVectors)
            try requireHV(hv_vcpu_set_reg(cpu, HV_REG_CPSR, returnFlags), "restore GFX caller")
            try requireHV(hv_vcpu_set_reg(cpu, HV_REG_PC, image.base + UInt64(next)), "return from GFX dispatcher")
            active = false
            report.shadow = try shadowTables?.report(dispatcherReturnedTo: dispatcherReturnedTo)
            return true
        }
        guard active, report.dispatcher == offset + 4, report.secondary != nil,
              try system(HV_SYS_REG_SP_EL1) == expectedStackTop else {
            throw VPhoneT8110Error("Incomplete GFX guarded configuration")
        }
        guard mode != .gfxExit, let call = callOffset ?? report.call, let returnFlags = bank.takeReturnFlags() else {
            stop = "guardedExit"
            return false
        }
        try switchBank(system)
        let next = call + 4
        try requireHV(hv_vcpu_set_reg(cpu, HV_REG_CPSR, returnFlags), "restore GFX caller")
        try requireHV(hv_vcpu_set_reg(cpu, HV_REG_PC, image.base + UInt64(next)), "return from virtual GFX GL1")
        initialData = nil
        report.returnedTo = next
        active = false
        return true
    }

    func write(_ register: VPhoneARM64SysRegister, value: UInt64,
               system: (hv_sys_reg_t) throws -> UInt64) throws -> Bool {
        guard active, !register.read, register.op0 == 3, register.op1 == 6, register.crn == 15,
              register.crm == 8, register.gpr == 0, value >= image.base,
              value - image.base < image.codeBytes, value.isMultiple(of: 4) else { return false }
        try validate(system)
        let page = VPhoneDeviceRAM.pageSize
        let top = image.codeBytes + page
        let offset = Int(value - image.base)
        guard try system(HV_SYS_REG_SP_EL1) == image.base + UInt64(top),
              try read(HV_REG_X1) == UInt64(page) else { throw VPhoneT8110Error("Invalid GFX guarded stack") }
        report.stack = top
        if resumingConfig {
            switch register.op2 {
            case 2 where report.secondary == offset && value == vectors + 0x200:
                return true
            case 1 where report.dispatcher == offset && report.layout.exits.contains(offset - 4):
                return true
            default:
                return false
            }
        }
        switch register.op2 {
        case 2 where report.secondary == nil && value == vectors + 0x200:
            report.secondary = offset
            return mode != .gfxStack
        case 1 where report.secondary != nil && report.dispatcher == nil && report.layout.exits.contains(offset - 4):
            report.dispatcher = offset
            return true
        default: return false
        }
    }
}
