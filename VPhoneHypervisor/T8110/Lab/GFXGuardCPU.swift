import Foundation
import Hypervisor

/// Observe GENTER before the guest would take the undefined-instruction
/// exception. GL1 is a guest register bank on this one private vCPU.
/// Run the firmware's own setup instructions with the existing page
/// tables. No other VM, interrupt source or DMA endpoint is attached.
final class VPhoneGFXGuardCPU {
    struct Report: Encodable {
        let layout: VPhoneGFXGuardLayout
        var call, selector, stack, secondary, dispatcher: Int?
        var dataUnchanged: Bool?
        var returnedTo, nextSelector, request: Int?
        var command: UInt32?
        var aliases: VPhoneGFXTableAliases?
        var pending: VPhoneGFXMappingChange?
        var changes = [VPhoneGFXMappingChange]()
        var stackFault: Int?
        var shadow: VPhoneGFXShadowTables.Report?
        var shadowStoreSyndrome: String?
        var el1Fault: VPhoneGFXSyncFault?
        var el1SVCs: Int?
        var mapRequests: [VPhoneGFXMapRequest]?
        var mmioAccess: VPhoneGFXMMIOAccess?
    }

    private struct Point {
        let value, control: hv_sys_reg_t
        let savedValue, savedControl: UInt64
    }

    private let cpu: hv_vcpu_t
    private let mode: VPhoneASCEntry.Mode
    private let image: VPhoneASCPreload
    private let payload: UnsafeMutableRawPointer
    private let controlStore: VPhoneGFXMappingChange?
    private let entry, vectors: UInt64
    private let root, control, sprr: UInt64
    private var tables: Data
    private let window: VPhoneGFXTableWindow
    private var points = [Point]()
    private var initialData: Data?
    private var bank: VPhoneGFXGuardBank
    private let projections: VPhoneGFXShadowMemory?
    private var shadow: VPhoneGFXShadowTables?
    private var deviceMap: VPhoneGFXDeviceMap?
    private var cpuIO: VPhoneGFXCPUIO?
    private var svc: VPhoneGFXSVC?
    var steppingVector: Bool { svc?.pending == true }
    var cpuReads: [VPhoneGFXCPUIO.Access]? { cpuIO?.log }
    private var dispatchCall: Int?
    private var dispatchReturn: Int?
    private(set) var report: Report
    private(set) var stop: String?
    private(set) var active = false

    init(cpu: hv_vcpu_t, mode: VPhoneASCEntry.Mode, image: VPhoneASCPreload, payload: UnsafeMutableRawPointer,
         gfx: VPhoneGFXEntry, permissions: VPhoneSPRR, physical: UInt64,
         system: (hv_sys_reg_t) throws -> UInt64) throws {
        guard gfx.setup.complete, let start = gfx.setup.entry, let vector = gfx.setup.vectors,
              start.walk.physical >= physical, vector.walk.physical >= physical else {
            throw VPhoneT8110Error("Missing GFX guarded vectors")
        }
        self.cpu = cpu
        self.mode = mode
        self.image = image
        self.payload = payload
        guard mode.gfxShadowTables == (gfx.projections != nil), gfx.window.platform?.inputs == mode.gfxInputs,
              !mode.gfxShadowTables || (permissions.el0 == 0 && gfx.restriction == nil && image.base == UInt64.max << 39) else {
            throw VPhoneT8110Error("Unexpected GFX shadow context")
        }
        projections = gfx.projections
        controlStore = gfx.restriction
        window = gfx.window
        if mode.gfxCPU { cpuIO = try VPhoneGFXCPUIO(gfx.window.platform) }
        if let limit = mode.gfxSVCLimit {
            svc = try VPhoneGFXSVC(base: image.base, text: image.memory.prefix(image.codeBytes),
                                   vector: gfx.breakpoint, limit: limit)
        }
        sprr = permissions.el1
        entry = image.base + (start.walk.physical - physical)
        vectors = image.base + (vector.walk.physical - physical)
        bank = VPhoneGFXGuardBank(vectors: vectors)
        root = try system(HV_SYS_REG_TTBR1_EL1)
        control = try system(HV_SYS_REG_TCR_EL1)
        tables = Data(bytes: payload + window.offset, count: window.count)
        let layout = try VPhoneGFXGuardLayout(image: image, physical: physical, permissions: permissions,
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

    private func sysReg(for slot: VPhoneGFXGuardBank.Slot) -> hv_sys_reg_t {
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

    func close(_ system: (hv_sys_reg_t) throws -> UInt64) throws {
        if let shadow {
            try validate(system)
            report.shadow = try deviceMap?.report(dispatcherReturnedTo: dispatchReturn) ??
                shadow.report(dispatcherReturnedTo: dispatchReturn)
            // No further vCPU runs. Report the original guest table
            // coordinates, retaining stage-2 protection until teardown.
            try put(HV_SYS_REG_TTBR1_EL1, root)
            try put(HV_SYS_REG_TTBR0_EL1, 0)
        }
        for p in points {
            try put(p.control, p.savedControl)
            try put(p.value, p.savedValue)
        }
    }

    private func validate(_ system: (hv_sys_reg_t) throws -> UInt64) throws {
        try deviceMap?.verify()
        try validateLiveState(system)
    }

    // The private model is rebuilt and checked at each dispatcher transition.
    // Between returns and reentries it cannot change. Compare every live byte
    // and recheck the selected registers on every modeled device exit.
    private func validateLiveState(_ system: (hv_sys_reg_t) throws -> UInt64) throws {
        guard try system(HV_SYS_REG_TCR_EL1) == control, try system(HV_SYS_REG_SCTLR_EL1) & 1 != 0 else {
            throw VPhoneT8110Error("GFX guard translation registers changed")
        }
        if let shadow {
            guard let projections, shadow.guestTables == tables else { throw VPhoneT8110Error("Missing GFX projection") }
            try VPhoneGFXShadowMemory.checkSelection(shadow, guarded: active, cpu: cpu)
            if let deviceMap {
                try projections.validate(el1: deviceMap.el1Shadow, gl1: deviceMap.gl1Shadow)
            } else {
                try projections.validate(shadow)
            }
        } else if try system(HV_SYS_REG_TTBR1_EL1) != root {
            throw VPhoneT8110Error("Unexpected GFX table root")
        }
        let authoritative = deviceMap?.guestTables ?? tables
        guard authoritative.count == window.count,
              authoritative.withUnsafeBytes({ memcmp(payload + window.offset, $0.baseAddress!, window.count) == 0 }) else {
            throw VPhoneT8110Error("GFX guard tables changed")
        }
        // The RX range also contains the RTKit loader inputs.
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

    // Only the private stage-2 trap for an already mapped table page
    // can reach this path. Guest exceptions never enter the store model.
    func tableStore(pc: UInt64, syndrome: UInt64, far: UInt64, ipa: UInt64,
                    system: (hv_sys_reg_t) throws -> UInt64) throws -> Bool {
        if deviceMap != nil {
            do {
                return try deviceStore(pc: pc, syndrome: syndrome, far: far, ipa: ipa, system: system)
            } catch {
                guard let deviceMap else { throw error }
                let context = "gfx-\(mode.rawValue) \(image.tag), \(deviceMap.initialized) initializations, " +
                    "\(deviceMap.links.count) links, \(deviceMap.leaves.count) device pages"
                throw VPhoneT8110Error("\(error) (\(context))")
            }
        }
        guard mode.gfxShadowTables, let projections, var next = shadow, active, report.command == 1,
              dispatchReturn == nil, pc >= image.base, pc - image.base <= UInt64(image.codeBytes - 4),
              pc.isMultiple(of: 4), ipa >= root, ipa - root < UInt64(window.count) else { return false }
        let word = image.memory.u32(Int(pc - image.base))
        guard VPhoneGFXShadowTables.matchesTableExit(instruction: word, syndrome: syndrome) else { return false }
        try validate(system)
        let update = try next.applyTableWrite(guarded: active, pc: pc, instruction: word, far: far, ipa: ipa,
                                              virtual: image.base, text: image.codeBytes) { index in
            try read(hv_reg_t(rawValue: HV_REG_X0.rawValue + index))
        }
        try projections.update(next)
        let guest = UnsafeMutableRawBufferPointer(start: payload + window.offset, count: window.count)
        guest.storeBytes(of: update.after.littleEndian, toByteOffset: update.offset, as: UInt64.self)
        shadow = next
        tables = next.guestTables
        report.shadowStoreSyndrome = "0x" + String(syndrome, radix: 16)
        try validate(system)
        try requireHV(hv_vcpu_set_reg(cpu, HV_REG_PC, pc + 4), "complete GFX table restriction")
        return true
    }

    private func enterDispatcher(_ target: Int, flags: UInt64,
                                 system: (hv_sys_reg_t) throws -> UInt64) throws -> Bool {
        let guardedFlags = try bank.enter(callerFlags: flags)
        try switchBank(system)
        try bank.captureException { try system(sysReg(for: $0)) }
        if let shadow { try VPhoneGFXShadowMemory.select(shadow, guarded: true, cpu: cpu) }
        try put(HV_SYS_REG_DBGBVR0_EL1, vectors + 0x200)
        try requireHV(hv_vcpu_set_reg(cpu, HV_REG_CPSR, guardedFlags), "select GFX guarded stack")
        try requireHV(hv_vcpu_set_reg(cpu, HV_REG_PC, image.base + UInt64(target)), "enter GFX dispatcher")
        active = true
        return true
    }

    // While the three tables are read-only to the vCPU, check the
    // touched slot on every exit. Validate the entire reservation at
    // links, dispatcher transitions, the first access and teardown.
    private func deviceStore(pc: UInt64, syndrome: UInt64, far: UInt64, ipa: UInt64,
                             system: (hv_sys_reg_t) throws -> UInt64) throws -> Bool {
        guard active, dispatchReturn != nil, deviceMap?.active != nil, let projections, let shadow,
              pc.isMultiple(of: 4), pc >= image.base, pc - image.base <= image.codeBytes - 4,
              ipa >= root, ipa - root <= window.count - 8, ipa.isMultiple(of: 8) else { return false }
        try VPhoneGFXShadowMemory.checkSelection(shadow, guarded: true, cpu: cpu)
        let offset = Int(ipa - root)
        let word = image.memory.u32(Int(pc - image.base))
        let guest = UnsafeMutableRawBufferPointer(start: payload + window.offset, count: window.count)
        guard try system(HV_SYS_REG_SCTLR_EL1) & 1 != 0,
              payload.load(fromByteOffset: Int(pc - image.base), as: UInt32.self) == word,
              guest.load(fromByteOffset: offset, as: UInt64.self) == deviceMap?.guestTables.u64(offset)
        else { throw VPhoneT8110Error("GFX device store state changed") }
        if let deviceMap { try projections.checkSlot(deviceMap, at: offset) }
        guard let store = try deviceMap?.apply(guarded: active, pc: pc, instruction: word, syndrome: syndrome,
                                               far: far, ipa: ipa, register: { index in
            try read(hv_reg_t(rawValue: HV_REG_X0.rawValue + index))
        }), let deviceMap, store.offset == offset else { throw VPhoneT8110Error("Missing GFX device store") }
        if store.changesProjection { try projections.update(deviceMap, at: offset) }
        guest.storeBytes(of: store.value.littleEndian, toByteOffset: offset, as: UInt64.self)
        if store.changesProjection && deviceMap.leaves.isEmpty { try validate(system) }
        try requireHV(hv_vcpu_set_reg(cpu, HV_REG_PC, pc + 4), "complete GFX device table store")
        return true
    }

    var wrapperReady: Bool {
        !active && mode.gfxIOProfile != nil && report.mapRequests?.first?.result == "0x0" &&
            deviceMap != nil && deviceMap?.active == nil
    }

    func deviceRegion(far: UInt64, ipa: UInt64, system: (hv_sys_reg_t) throws -> UInt64) throws
        -> VPhoneGFXPlatform.Region? {
        guard wrapperReady, let deviceMap else { return nil }
        let region: VPhoneGFXPlatform.Region = far < VPhoneGFXPlatform.Region.cpu.virtualBase ? .wrapper : .cpu
        guard far >= region.virtualBase, far - region.virtualBase < region.pageCount * VPhoneDeviceRAM.pageSize,
              region == .wrapper || report.mapRequests?.count == 2 else { return nil }
        try validateLiveState(system)
        _ = try deviceMap.translate(region: region, far: far, ipa: ipa)
        return region
    }

    // deviceRegion has already checked the three walks and the exit IPA.
    func cpuRead(pc: UInt64, syndrome: UInt64, far: UInt64, ipa: UInt64,
                 tuning: VPhoneIcestormTuning?) throws -> Bool {
        guard wrapperReady, mode.gfxCPU, report.mapRequests?.count == 2, pc.isMultiple(of: 4),
              pc >= image.base, pc - image.base <= image.codeBytes - 4,
              let load = try VPhoneGFXCPUIO.Load(word: image.memory.u32(Int(pc - image.base)),
                                                syndrome: syndrome, x8: read(HV_REG_X8), far: far),
              let value = cpuIO?.read(ipa: ipa, width: 8, tuning: tuning) else { return false }
        if load == .indexed {
            try requireHV(hv_vcpu_set_reg(cpu, HV_REG_X0, value), "return GFX indexed read")
            try requireHV(hv_vcpu_set_reg(cpu, HV_REG_X8, far), "commit GFX indexed writeback")
        } else {
            try requireHV(hv_vcpu_set_reg(cpu, HV_REG_X8, value), "return GFX CPU mirror")
        }
        try requireHV(hv_vcpu_set_reg(cpu, HV_REG_PC, pc + 4), "advance GFX CPU read")
        return true
    }

    // The validated wrapper window remains unbacked. Capture only the
    // observed aligned pair store and read both operands from the guest.
    func outbox(pc: UInt64, syndrome: UInt64, far: UInt64) throws -> VPhoneASCFIFOTrace.Pair? {
        guard mode.gfxFIFOEnabled, wrapperReady,
              report.el1SVCs == 1 || (mode.gfxMapStep != nil && report.el1SVCs == 4),
              pc >= image.base, pc.isMultiple(of: 4), pc - image.base <= image.codeBytes - 4
        else { return nil }
        let word = image.memory.u32(Int(pc - image.base))
        return try VPhoneGFXFIFO.outbox(word: word, syndrome: syndrome, far: far) { field in
            try read(hv_reg_t(rawValue: HV_REG_X0.rawValue + field))
        }
    }

    func inbox(pc: UInt64, syndrome: UInt64, far: UInt64) throws -> VPhoneASCFIFOTrace.Pair? {
        guard mode.gfxReadsStatus, wrapperReady, report.el1SVCs == 4,
              pc >= image.base, pc.isMultiple(of: 4), pc - image.base <= image.codeBytes - 4
        else { return nil }
        return try VPhoneGFXFIFO.inbox(word: image.memory.u32(Int(pc - image.base)), syndrome: syndrome,
                                       far: far, x8: read(HV_REG_X8))
    }

    func observeWrapper(pc: UInt64, syndrome: UInt64, far: UInt64, ipa: UInt64,
                        system: (hv_sys_reg_t) throws -> UInt64) throws {
        guard mode == .gfxMMIOMap, !active, let deviceMap, pc >= image.base,
              pc - image.base <= image.codeBytes - 4, pc.isMultiple(of: 4) else { return }
        try validate(system)
        report.mmioAccess = try VPhoneGFXMMIOAccess(map: deviceMap, pc: pc,
                                                    instruction: image.memory.u32(Int(pc - image.base)),
                                                    base: read(HV_REG_X8), syndrome: syndrome, far: far, ipa: ipa)
    }

    private func mapping(_ site: UInt64, far: UInt64, current: Data,
                         system: (hv_sys_reg_t) throws -> UInt64) throws -> VPhoneGFXMappingChange {
        guard site >= image.base, site.isMultiple(of: 4), site - image.base < image.codeBytes,
              active, report.command == 1 else { throw VPhoneT8110Error("Invalid GFX mapping instruction") }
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

    // Inspect only the caller's data image, using the verified guest
    // translation and the permissions of the current EL1 projection.
    private func inspectFault(_ system: (hv_sys_reg_t) throws -> UInt64) throws -> VPhoneGFXSyncFault? {
        guard let config = image.sections["_rtk_patchbay"], let shadow else {
            throw VPhoneT8110Error("Missing GFX fault context")
        }
        return try VPhoneGFXSyncFault(elr: system(HV_SYS_REG_ELR_EL1), esr: system(HV_SYS_REG_ESR_EL1),
                                       far: system(HV_SYS_REG_FAR_EL1), spsr: system(HV_SYS_REG_SPSR_EL1),
                                       tcr: control, ttbr0: system(HV_SYS_REG_TTBR0_EL1),
                                       virtual: image.base, text: image.memory.prefix(image.codeBytes),
                                       parameters: VPhoneGFXSyncFault.parameters(in: window.preload, section: config),
                                       register: { try read(hv_reg_t(rawValue: HV_REG_X0.rawValue + $0)) },
                                       readWord64: { address in
            let base = VPhoneASCPreload.isolatedBase
            guard address >= image.base, address - image.base <= image.memory.count - 8,
                  let walk = try? VPhoneGFXWalk(address: address, control: control, root: root,
                                                base: root, tables: shadow.guestTables),
                  walk.plainTables, walk.physical == base + (address - image.base),
                  try VPhoneGFXShadowTables.permission(forLeaf: walk.leaf, sprrEL1: sprr, guarded: false) == .rw
            else { return nil }
            let offset = Int(address - image.base)
            guard offset >= image.codeBytes, offset < window.offset || offset >= window.offset + window.count else {
                return nil
            }
            return UInt64(littleEndian: payload.load(fromByteOffset: offset, as: UInt64.self))
        })
    }

    /// Return true only if the intercepted instruction was modeled.
    func breakpoint(_ pc: UInt64, system: (hv_sys_reg_t) throws -> UInt64) throws -> Bool {
        guard pc >= image.base, pc - image.base < image.codeBytes else { return false }
        let offset = Int(pc - image.base)
        if mode == .gfxShadowFault || mode.gfxInputs != nil, !active, dispatchReturn != nil {
            let vector = try system(HV_SYS_REG_VBAR_EL1)
            if steppingVector || pc == vector {
                if wrapperReady, cpuReads?.count == 2, svc != nil {
                    // The private table model stays frozen across both EL1 breakpoints.
                    try validateLiveState(system)
                    if let next = try svc?.next(pc: pc, vector: vector, watched: system(HV_SYS_REG_DBGBVR0_EL1),
                                                esr: system(HV_SYS_REG_ESR_EL1), elr: system(HV_SYS_REG_ELR_EL1),
                                                spsr: system(HV_SYS_REG_SPSR_EL1)) {
                        try put(HV_SYS_REG_DBGBVR0_EL1, next)
                        if !steppingVector { report.el1SVCs = svc?.completed }
                        return true
                    }
                }
                try validate(system)
                if !steppingVector { report.el1Fault = try inspectFault(system) }
                return false
            }
        }
        if active, report.request != nil, pc == vectors + 0x200 {
            stop = VPhoneGFXGuardException.unexpected.stopLabel
            if mode.gfxShadowTables { return false }
            let esr = try system(HV_SYS_REG_ESR_EL1)
            let spsr = try system(HV_SYS_REG_SPSR_EL1)
            let sp = try system(HV_SYS_REG_SP_EL1)
            let far = try system(HV_SYS_REG_FAR_EL1)
            let classification = VPhoneGFXGuardException.classify(active: active, hasRequest: report.request != nil,
                                                                  pc: pc, vectors: vectors, esr: esr, spsr: spsr,
                                                                  sp: sp, far: far,
                                                                  stackBase: image.base + UInt64(image.codeBytes),
                                                                  lastChange: report.changes.last?.kind)
            switch classification {
            case .stackWrite(let delta):
                try validate(system)
                report.stackFault = delta
                stop = classification?.stopLabel
                return false
            case .unexpected, nil:
                return false
            case .tableWrite:
                let site = try system(HV_SYS_REG_ELR_EL1)
                let current = Data(bytes: payload + window.offset, count: window.count)
                let change: VPhoneGFXMappingChange
                do {
                    change = try mapping(site, far: far, current: current, system: system)
                } catch {
                    // A nested dispatch control can fail before either
                    // member has been serialized. Keep its identity and stop.
                    let context = "gfx-\(mode.rawValue) \(image.tag) PC 0x\(String(site, radix: 16)) FAR 0x\(String(far, radix: 16))"
                    var detail = ""
                    if report.aliases == nil, report.changes.isEmpty,
                       let diff = VPhoneGFXTableAliases.Difference(before: tables, after: current) {
                        detail = ", differing table words \(diff.words), first offsets \(diff.offsets)"
                    }
                    throw VPhoneT8110Error("\(error) (\(context), \(report.changes.count) changes\(detail))")
                }
                if let controlStore, VPhoneGFXGuardPolicy.shouldRetire(control: controlStore, committed: report.changes,
                                                                     allowStack: mode == .gfxStackPage) {
                    guard bank.savedException != nil else { throw VPhoneT8110Error("Missing GFX exception bank") }
                    try VPhoneGFXGuardPolicy.validateRetirement(change: change, control: controlStore,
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
                stop = VPhoneGFXGuardException.tableWrite.stopLabel
                return false
            }
        }
        if report.layout.enters.contains(offset) {
            try validate(system)
            let flags = try read(HV_REG_CPSR)
            if !active, report.returnedTo != nil {
                let selector = try read(HV_REG_X1)
                report.nextSelector = Int(exactly: selector)
                if dispatchReturn != nil {
                    var requests = report.mapRequests ?? []
                    guard let platform = window.platform, mode == .gfxWrapperInput || mode.gfxInputs == .both,
                          let shadow, let target = report.dispatcher,
                          selector == 1, flags & 0x1F == 4, offset == dispatchCall,
                          requests.isEmpty || (requests.count == 1 && wrapperReady &&
                              (mode.gfxIOProfile == .mailbox || mode.gfxIOProfile == .gfxFIFO))
                    else { stop = "guardedShadowReentry"; return false }
                    let region: VPhoneGFXPlatform.Region = requests.isEmpty ? .wrapper : .cpu
                    let lower = image.codeBytes + 2 * VPhoneDeviceRAM.pageSize
                    guard lower < window.offset else { throw VPhoneT8110Error("Missing GFX request data") }
                    let request = try VPhoneGFXMapRequest(region: region, platform: platform, callOffset: offset,
                                                           requestAddress: read(HV_REG_X0), data: lower ..< window.offset) {
                        Data(bytes: payload + $0, count: $1)
                    }
                    requests.append(request)
                    report.mapRequests = requests
                    if mode == .gfxWrapperInput {
                        stop = "guardedMapRequest"
                        return false
                    }
                    if region == .wrapper { deviceMap = try VPhoneGFXDeviceMap(shadow, platform: platform) }
                    try deviceMap?.begin(region)
                    return try enterDispatcher(target, flags: flags, system: system)
                }
                if mode == .gfxReturn { stop = "guardedReentry"; return false }
                guard selector == 1, flags & 0x1F == 4, let target = report.dispatcher, report.request == nil else {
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
                if let projections {
                    guard shadow == nil, try system(HV_SYS_REG_TTBR0_EL1) == 0 else {
                        throw VPhoneT8110Error("Unexpected initial GFX address space")
                    }
                    let base = VPhoneASCPreload.isolatedBase
                    let model = try VPhoneGFXShadowTables(guestRoot: root,
                                                          el1ShadowBase: base + VPhoneGFXShadowTables.el1ShadowOffset,
                                                          gl1ShadowBase: base + VPhoneGFXShadowTables.gl1ShadowOffset,
                                                          sprrEL1: sprr, control: control, guestTables: tables,
                                                          textBytes: image.codeBytes, imageBytes: image.memory.count)
                    try projections.install(model)
                    dispatchCall = offset
                    shadow = model
                }
                return try enterDispatcher(target, flags: flags, system: system)
            }
            guard !active, report.call == nil, try read(HV_REG_X1) == 1, flags & 0x1F == 4 else {
                throw VPhoneT8110Error("Unexpected initial GFX GENTER")
            }
            report.call = offset
            report.selector = 1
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
        try validate(system)
        if let shadow {
            guard active, report.command == 1, let dispatcher = report.dispatcher, offset > dispatcher,
                  report.layout.exits.filter({ $0 > dispatcher }) == [offset],
                  dispatchReturn == nil || deviceMap?.active != nil,
                  let call = dispatchCall, try shadow.isolationCounts() == (11, 10),
                  try system(HV_SYS_REG_SP_EL1) == image.base + UInt64(image.codeBytes + VPhoneDeviceRAM.pageSize),
                  let flags = bank.takeReturnFlags() else { throw VPhoneT8110Error("Incomplete GFX dispatcher return") }
            if deviceMap != nil {
                guard dispatchReturn == call + 4, var requests = report.mapRequests, !requests.isEmpty,
                      requests.last?.result == nil else { throw VPhoneT8110Error("Unexpected GFX map return") }
                let result = UInt32(truncatingIfNeeded: try read(HV_REG_X0))
                try deviceMap?.finish(result: result)
                requests[requests.count - 1].result = "0x" + String(result, radix: 16)
                requests[requests.count - 1].returnedTo = call + 4
                report.mapRequests = requests
            }
            try switchBank(system)
            try VPhoneGFXShadowMemory.select(shadow, guarded: false, cpu: cpu)
            try put(HV_SYS_REG_DBGBVR0_EL1, system(HV_SYS_REG_VBAR_EL1))
            try requireHV(hv_vcpu_set_reg(cpu, HV_REG_CPSR, flags), "restore GFX caller")
            try requireHV(hv_vcpu_set_reg(cpu, HV_REG_PC, image.base + UInt64(call + 4)), "return from GFX dispatcher")
            dispatchReturn = call + 4
            active = false
            try validate(system)
            return true
        }
        guard active, report.dispatcher == offset + 4, report.secondary != nil,
              try system(HV_SYS_REG_SP_EL1) == image.base + UInt64(image.codeBytes + VPhoneDeviceRAM.pageSize) else {
            throw VPhoneT8110Error("Incomplete GFX guarded configuration")
        }
        guard mode != .gfxExit, let call = report.call, let returnFlags = bank.takeReturnFlags() else {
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
