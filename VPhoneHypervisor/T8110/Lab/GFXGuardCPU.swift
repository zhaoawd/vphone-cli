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
        controlStore = gfx.restriction
        window = gfx.window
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

    func close() throws {
        for p in points {
            try put(p.control, p.savedControl)
            try put(p.value, p.savedValue)
        }
    }

    private func validate(_ system: (hv_sys_reg_t) throws -> UInt64) throws {
        guard try system(HV_SYS_REG_TTBR1_EL1) == root, try system(HV_SYS_REG_TCR_EL1) == control,
              try system(HV_SYS_REG_SCTLR_EL1) & 1 != 0 else {
            throw VPhoneT8110Error("GFX guard translation registers changed")
        }
        guard tables.withUnsafeBytes({ memcmp(payload + window.offset, $0.baseAddress!, window.count) == 0 }) else {
            throw VPhoneT8110Error("GFX guard tables changed")
        }
        // The RX range also contains the RTKit PTPB/PTPS input fields.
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

    /// Return true only if the intercepted instruction was modeled.
    func breakpoint(_ pc: UInt64, system: (hv_sys_reg_t) throws -> UInt64) throws -> Bool {
        guard pc >= image.base, pc - image.base < image.codeBytes else { return false }
        let offset = Int(pc - image.base)
        if active, report.request != nil, pc == vectors + 0x200 {
            stop = VPhoneGFXGuardException.unexpected.stopLabel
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
                let change: VPhoneGFXMappingChange
                do {
                    change = try mapping(site, far: far, system: system)
                } catch {
                    // A nested dispatch control can fail before either
                    // member has been serialized. Keep its identity and stop.
                    let context = "gfx-\(mode.rawValue) \(image.tag) PC 0x\(String(site, radix: 16)) FAR 0x\(String(far, radix: 16))"
                    throw VPhoneT8110Error("\(error) (\(context), \(report.changes.count) changes)")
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
                let guardedFlags = try bank.enter(callerFlags: flags)
                try switchBank(system)
                try bank.captureException { try system(sysReg(for: $0)) }
                try put(HV_SYS_REG_DBGBVR0_EL1, vectors + 0x200)
                try requireHV(hv_vcpu_set_reg(cpu, HV_REG_CPSR, guardedFlags), "select GFX guarded stack")
                try requireHV(hv_vcpu_set_reg(cpu, HV_REG_PC, image.base + UInt64(target)), "enter GFX dispatcher")
                active = true
                return true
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
