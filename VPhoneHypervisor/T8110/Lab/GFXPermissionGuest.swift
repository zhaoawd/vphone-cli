import Foundation
import Hypervisor

/// Exercise both permission views on the same vCPU using only local
/// assembly. Pages 0 and 1 are code, 2 and 3 are scratch data, and the
/// remaining eight hold the original descriptors.
enum VPhoneGFXPermissionGuest {
    enum Priming: String, CaseIterable, Encodable { case none, textAndData, tables, both }

    struct Report: Encodable {
        let priming: Priming
        let restrictions: Int
        let switches: Int
        let readOnlyAliases, directWriteFaults, el1Denied, gl1Allowed: Int
        let textUnchanged, tablesMatchModel: Bool
        let tableWriteSyndrome: String
    }

    private static let base = VPhoneASCPreload.isolatedBase
    private static let high: UInt64 = .max << 39
    private static let page = VPhoneDeviceRAM.pageSize
    private static let root = base + UInt64(4 * page)
    private static let alias = high + 0x1FE_0000

    static func run() throws -> [Report] {
        try Priming.allCases.map(trial)
    }

    private static func trial(_ priming: Priming) throws -> Report {
        guard vphone_gfx_size() <= page else { throw VPhoneT8110Error("GFX permission guest too large") }
        let code = Data(bytes: vphone_gfx_code(), count: vphone_gfx_size())
        let memory = try VPhoneDeviceRAM(base: base, size: 12 * page)
        try memory.store(code, at: base)
        try memory.store(code, at: base + UInt64(page))
        let original = try memory.copy(at: base, count: 2 * page)
        var tables = Data(count: VPhoneGFXShadowTables.tableBytes)
        tables.putLE(root + UInt64(page) + 0x403, at: 0)
        tables.putLE(root + UInt64(2 * page) + 0x403, at: page)
        for i in 0 ..< 12 {
            let flags: UInt64 = i < 2 ? 0x4C3 : 0x0060_0000_0000_0443
            tables.putLE((base + UInt64(i * page)) | flags, at: 2 * page + i * 8)
        }
        for i in 0 ..< 8 {
            tables.putLE((root + UInt64(i * page)) | 0x0060_0000_0000_044B, at: 2 * page + (2040 + i) * 8)
        }
        try memory.store(tables, at: root)
        var model = try VPhoneGFXShadowTables(guestRoot: root, el1ShadowBase: base + 0x20_0000,
                                              gl1ShadowBase: base + 0x22_0000, sprrEL1: 0xA0E5_8016_F030_C000,
                                              control: 0x1_4019_8080, guestTables: tables,
                                              textBytes: 2 * page, imageBytes: memory.size)
        let views = try VPhoneGFXShadowMemory()
        return try memory.withReadOnlyMapping { pointer in
            let data = UnsafeMutableRawPointer(mutating: pointer)
            sys_icache_invalidate(data, 2 * page)
            try requireHV(hv_vm_create(nil), "create GFX isolation diagnostic")
            defer { withExtendedLifetime(views) { _ = hv_vm_destroy() } }
            try requireHV(hv_vm_map(data, base, memory.size, UInt64(HV_MEMORY_READ)), "map GFX diagnostic")
            defer { hv_vm_unmap(base, memory.size) }
            try requireHV(hv_vm_protect(base, 2 * page, UInt64(HV_MEMORY_READ | HV_MEMORY_EXEC)), "protect GFX code")
            try requireHV(hv_vm_protect(base + UInt64(2 * page), 10 * page,
                                       UInt64(HV_MEMORY_READ | HV_MEMORY_WRITE)), "GFX data")
            try views.map()
            defer { views.unmap() }
            return try execute(memory, original, &model, views, priming)
        }
    }

    private enum Access: UInt64 { case read, write, execute, table }

    private static func execute(_ memory: VPhoneDeviceRAM, _ text: Data, _ model: inout VPhoneGFXShadowTables,
                                _ views: VPhoneGFXShadowMemory, _ priming: Priming) throws -> Report {
        var handle: hv_vcpu_t = 0
        var pointer: UnsafeMutablePointer<hv_vcpu_exit_t>?
        try requireHV(hv_vcpu_create(&handle, &pointer, nil), "create GFX permission CPU")
        let cpu = handle
        defer { hv_vcpu_destroy(cpu) }
        guard let pointer else { throw VPhoneT8110Error("Missing GFX permission CPU") }
        func system(_ register: hv_sys_reg_t) throws -> UInt64 {
            var value: UInt64 = 0
            try requireHV(hv_vcpu_get_sys_reg(cpu, register, &value), "read GFX test system register")
            return value
        }
        func read(_ register: hv_reg_t) throws -> UInt64 {
            var value: UInt64 = 0
            try requireHV(hv_vcpu_get_reg(cpu, register, &value), "read GFX test register")
            return value
        }
        try requireHV(hv_vcpu_set_sys_reg(cpu, HV_SYS_REG_MAIR_EL1, 0xFF00FF), "GFX normal RAM")
        try requireHV(hv_vcpu_set_sys_reg(cpu, HV_SYS_REG_TCR_EL1, model.control), "GFX test TCR")
        try requireHV(hv_vcpu_set_sys_reg(cpu, HV_SYS_REG_TTBR0_EL1, 0), "GFX initial ASID")
        try requireHV(hv_vcpu_set_sys_reg(cpu, HV_SYS_REG_TTBR1_EL1, root), "GFX original table")
        let control = try system(HV_SYS_REG_SCTLR_EL1)
        try requireHV(hv_vcpu_set_sys_reg(cpu, HV_SYS_REG_SCTLR_EL1, control | 0x1005), "GFX test MMU")
        let store = high + UInt64(page + vphone_gfx_store_offset())
        let target = high + UInt64(page + vphone_gfx_target_offset())
        let watchdog = DispatchQueue(label: "vphone.gfx.permission")
        let timer = DispatchSource.makeTimerSource(queue: watchdog)
        timer.setEventHandler { var id = cpu; hv_vcpus_exit(&id, 1) }
        timer.schedule(deadline: .now() + .seconds(2), repeating: .milliseconds(10))
        timer.resume()
        defer { timer.cancel(); watchdog.sync {} }

        // A denied trial ends at the guest exception vector or the
        // stage-2 exit. The next trial starts at the program entry.
        func access(_ kind: Access, _ address: UInt64, _ value: UInt64 = 0, index: UInt64 = 0) throws -> UInt64 {
            try requireHV(hv_vcpu_set_reg(cpu, HV_REG_PC, high), "GFX test PC")
            try requireHV(hv_vcpu_set_reg(cpu, HV_REG_CPSR, 0x3C5), "GFX test EL1h")
            try requireHV(hv_vcpu_set_reg(cpu, HV_REG_X0, address), "GFX test address")
            try requireHV(hv_vcpu_set_reg(cpu, HV_REG_X1, value), "GFX test data")
            try requireHV(hv_vcpu_set_reg(cpu, HV_REG_X2, kind.rawValue), "GFX test operation")
            try requireHV(hv_vcpu_set_reg(cpu, HV_REG_X3, index), "GFX test slot")
            try requireHV(hv_vcpu_set_reg(cpu, HV_REG_X4, store), "GFX test store")
            try requireHV(hv_vcpu_run(cpu), "run GFX permission CPU")
            guard pointer.pointee.reason == HV_EXIT_REASON_EXCEPTION else { throw VPhoneT8110Error("GFX permission timeout") }
            let esr = pointer.pointee.exception.syndrome
            return esr >> 26 == 0x16 ? esr & 0xFFFF : esr
        }

        // Populate translations before changing the table roots. Reusing
        // an old global entry could mask a missing permission transition.
        if priming == .textAndData || priming == .both {
            guard try access(.execute, target) == 3 else { throw VPhoneT8110Error("Missing initial GFX text access") }
            for i in 2 ... 3 {
                guard try access(.write, high + UInt64(i * page), UInt64(i)) == 2 else {
                    throw VPhoneT8110Error("Missing initial GFX data access")
                }
            }
        }
        if priming == .tables || priming == .both {
            for i in 0 ..< 8 {
                let offset = UInt64(i * page)
                guard try access(.read, alias + offset) == 1,
                      try read(HV_REG_X5) == memory.word(at: root + offset),
                      try access(.read, high + (root - base) + offset) == 1,
                      try read(HV_REG_X5) == memory.word(at: root + offset) else {
                    throw VPhoneT8110Error("Missing initial GFX table access")
                }
            }
        }
        try views.install(model)
        try VPhoneGFXShadowMemory.select(model, guarded: true, cpu: cpu)
        var syndrome: UInt64 = 0
        let leafAlias = alias + UInt64(2 * page)
        for index in Array(2040 ..< 2048) + [1, 2, 3] {
            let at = 2 * page + index * 8
            let address = model.guestTables.u64(at) & 0x0000_FFFF_FFFF_C000
            let flags: UInt64 = index >= 2040 ? 0x0020_0000_0000_04CB : (index == 1 ? 0x483 : 0x0020_0000_0000_06C3)
            let esr = try access(.table, leafAlias, address | flags, index: UInt64(index))
            let event = pointer.pointee.exception
            guard esr == 0x93C1_8047 || esr == 0x93C1_804F, try read(HV_REG_PC) == store,
                  event.physical_address == root + UInt64(at), event.virtual_address == alias + UInt64(at),
                  try memory.copy(at: root, count: model.guestTables.count) == model.guestTables else {
                throw VPhoneT8110Error("GFX table trial \(index) returned 0x\(String(esr, radix: 16))")
            }
            if syndrome == 0 { syndrome = esr }
            guard esr == syndrome else { throw VPhoneT8110Error("Inconsistent GFX table exits") }
            let update = try model.applyTableWrite(guarded: true, pc: store, instruction: text.u32(Int(store - high)),
                                                   far: event.virtual_address, ipa: event.physical_address, virtual: high,
                                                   text: text.count) { try read(hv_reg_t(rawValue: HV_REG_X0.rawValue + $0)) }
            try views.update(model)
            try memory.storeWord(update.after, at: event.physical_address)
        }
        var directFaults = 0, aliases = 0, denied = 0, allowed = 0, switches = 0
        for guarded in [false, true, false, true] {
            try VPhoneGFXShadowMemory.select(model, guarded: guarded, cpu: cpu)
            switches += 1
            let execute = try access(.execute, target)
            if guarded {
                guard execute == 3 else { throw VPhoneT8110Error("GL1 test text failed to execute") }
                allowed += 1
            } else {
                guard execute == 4, try system(HV_SYS_REG_ESR_EL1) == 0x8600_000F,
                      try system(HV_SYS_REG_FAR_EL1) == target else { throw VPhoneT8110Error("EL1 text remained executable") }
                denied += 1
            }
            for i in 2 ... 3 {
                let va = high + UInt64(i * page), ipa = base + UInt64(i * page)
                let before = try memory.word(at: ipa), next = before + UInt64(i + switches)
                let result = try access(.write, va, next)
                if guarded {
                    guard result == 2, try memory.word(at: ipa) == next else { throw VPhoneT8110Error("GL1 data write failed") }
                    allowed += 1
                } else {
                    guard result == 4, try system(HV_SYS_REG_ESR_EL1) == 0x9600_004F,
                          try system(HV_SYS_REG_FAR_EL1) == va, try memory.word(at: ipa) == before else {
                        throw VPhoneT8110Error("EL1 data remained writable")
                    }
                    denied += 1
                }
                guard try access(.read, va) == 1, try read(HV_REG_X5) == memory.word(at: ipa) else {
                    throw VPhoneT8110Error("GFX data readback mismatch")
                }
            }
            if switches <= 2 {
                for i in 0 ..< 8 {
                    let offset = UInt64(i * page)
                    let va = alias + offset, ipa = root + offset
                    let aliasResult = try access(.write, va, .max)
                    if guarded {
                        guard aliasResult >> 26 == 0x24, aliasResult & 64 != 0,
                              pointer.pointee.exception.physical_address == ipa else {
                            throw VPhoneT8110Error("GL1 table alias escaped stage-2 protection")
                        }
                        aliases += 1
                    } else {
                        guard aliasResult == 4, try system(HV_SYS_REG_ESR_EL1) == 0x9600_004F,
                              try system(HV_SYS_REG_FAR_EL1) == va else { throw VPhoneT8110Error("EL1 alias remained writable") }
                    }
                    let direct = try access(.write, high + (ipa - base), .max)
                    guard direct >> 26 == 0x24, direct & 64 != 0,
                          pointer.pointee.exception.physical_address == ipa else {
                        throw VPhoneT8110Error("Direct GFX table mapping remained writable")
                    }
                    directFaults += 1
                }
            }
            try VPhoneGFXShadowMemory.checkSelection(model, guarded: guarded, cpu: cpu)
            try views.validate(model)
        }
        guard try memory.copy(at: base, count: text.count) == text,
              try memory.copy(at: root, count: model.guestTables.count) == model.guestTables else {
            throw VPhoneT8110Error("Unplanned change to GFX code or tables")
        }
        return Report(priming: priming, restrictions: model.updates.count, switches: switches, readOnlyAliases: aliases,
                      directWriteFaults: directFaults, el1Denied: denied, gl1Allowed: allowed, textUnchanged: true,
                      tablesMatchModel: true, tableWriteSyndrome: "0x" + String(syndrome, radix: 16))
    }
}
