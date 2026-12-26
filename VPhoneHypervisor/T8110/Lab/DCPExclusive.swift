import Foundation
import Hypervisor

/// Find a single retry loop around the repeatedly trapped counter call.
/// Keep this experiment on DCP's private vCPU and translated RAM.
struct VPhoneDCPExclusive {
    struct Trace: Encodable {
        let loadPC, storePC: UInt64
        let mapping: VPhoneDCPWalk
        let flags: UInt64
    }

    let cpu: hv_vcpu_t
    let image: VPhoneASCPreload
    let payload: UnsafeMutableRawPointer
    let physical: UInt64
    let pair: VPhoneExclusiveMonitor.Pair
    let writable: Range<Int>

    static func find(cpu: hv_vcpu_t, image: VPhoneASCPreload, payload: UnsafeMutableRawPointer,
                     physical: UInt64, link: UInt64) throws -> Self? {
        guard image.tag == "dcp", image.base == 0, link >= 64, link.isMultiple(of: 4),
              link < image.codeBytes - 132 else { return nil }
        let pages = try VPhoneASCPreload.Mapping(text: image.codeBytes, count: image.memory.count, alignData: true)
        let data = (pages.writable.lowerBound - pages.prefix)..<(pages.writable.upperBound - pages.prefix)
        var match: VPhoneExclusiveMonitor.Pair?
        for load in stride(from: Int(link) - 64, to: Int(link) - 4, by: 4) {
            for store in stride(from: Int(link), through: Int(link) + 124, by: 4) {
                guard let pair = VPhoneExclusiveMonitor.Pair(load: UInt64(load), store: UInt64(store),
                                                             first: image.memory.u32(load), last: image.memory.u32(store))
                else { continue }
                let branch = image.memory.u32(store + 4)
                let displacement = Int(Int32(bitPattern: branch << 8) >> 13) * 4
                let destination = store + 4 + displacement
                guard branch >> 24 == 0x35, branch & 31 == pair.status,
                      destination == load - 4 || destination == load else { continue }
                guard match == nil else { return nil }
                match = pair
            }
        }
        guard let pair = match else { return nil }
        return Self(cpu: cpu, image: image, payload: payload, physical: physical, pair: pair, writable: data)
    }

    func inspect() throws -> Trace {
        var flags: UInt64 = 0, va: UInt64 = 0
        let base = hv_reg_t(rawValue: HV_REG_X0.rawValue + pair.base)
        try requireHV(hv_vcpu_get_reg(cpu, base, &va), "read exclusive base")
        try requireHV(hv_vcpu_get_reg(cpu, HV_REG_CPSR, &flags), "read DCP execution state")
        return try Trace(loadPC: pair.load, storePC: pair.store, mapping: translate(va), flags: flags)
    }

    func monitor() throws -> VPhoneExclusiveMonitor {
        // Never grant access on the basis of an offset alone. Check the
        // live normal/RW translation both at LDXR and before committing.
        let start = physical + UInt64(writable.lowerBound)
        let memory = VPhoneExclusiveMonitor.Memory(bytes: payload + writable.lowerBound,
                                                   start: start, count: writable.count) { va in
            let walk = try translate(va)
            guard walk.normalWritable, va < image.memory.count, walk.ipa == physical + va,
                  walk.ipa >> 12 != walk.root >> 12,
                  walk.ipa >> 12 != (walk.parent >> 12) & 0xFFFF_FFFF else {
                throw VPhoneT8110Error("Expected private, writable normal DCP data")
            }
            return walk.ipa
        }
        return try VPhoneExclusiveMonitor(cpu: cpu, pair: pair, memory: memory) { pc in
            guard pc.isMultiple(of: 4), pc <= image.codeBytes - 4,
                  try translate(pc).ipa == physical + pc else {
                throw VPhoneT8110Error("Exclusive PC outside DCP text")
            }
            return image.memory.u32(Int(pc))
        }
    }

    private func system(_ register: hv_sys_reg_t) throws -> UInt64 {
        var value: UInt64 = 0
        try requireHV(hv_vcpu_get_sys_reg(cpu, register, &value), "read DCP translation control")
        return value
    }

    private func translate(_ va: UInt64) throws -> VPhoneDCPWalk {
        guard try system(HV_SYS_REG_SCTLR_EL1) & 0x0200_0001 == 1 else {
            throw VPhoneT8110Error("Expected little-endian DCP stage 1")
        }
        return try VPhoneDCPWalk(address: va, control: system(HV_SYS_REG_TCR_EL1),
                                root: system(HV_SYS_REG_TTBR0_EL1), mair: system(HV_SYS_REG_MAIR_EL1)) { address in
            guard address >= physical, address.isMultiple(of: 8),
                  (address - physical) >= writable.lowerBound, (address - physical) <= writable.upperBound - 8 else {
                throw VPhoneT8110Error("DCP descriptor outside private data")
            }
            return payload.load(fromByteOffset: Int(address - physical), as: UInt64.self)
        }
    }
}
