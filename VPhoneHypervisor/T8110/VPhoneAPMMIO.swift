import Foundation

/// Bounded, DeviceTree-derived MMIO bank router for early D16AP AP bring-up.
/// Only explicitly verified offsets in registers parsed from `/cpus/cpu0` are
/// modeled; any unmodeled physical address or offset returns `nil` so the vCPU
/// stops cleanly and exposes the next real hardware dependency.
struct VPhoneAPMMIO: Sendable {
    struct Bank: Equatable, Sendable {
        let name: String
        let base: UInt64
        let size: UInt64
        let allowedOffsets: Set<UInt64>
    }

    struct Access: Encodable, Equatable, Sendable {
        let bank: String
        let offset: String
        let width: Int
        let write: Bool
        let value: String
    }

    private(set) var banks: [Bank]
    private var registers: [UInt64: UInt64] = [:]
    private(set) var uartBase: UInt64?
    private(set) var uartSize: UInt64 = 0
    private(set) var uart: VPhoneSamsungUART?
    private(set) var includePlatformMMIO: Bool = false
    private(set) var aicBase: UInt64?
    private(set) var aicSize: UInt64 = 0
    private(set) var aic: VPhoneAIC2?
    private var wdtRegs = [UInt32](repeating: 0, count: 24)
    private var wdtAux: [UInt64: UInt32] = [:]
    private var gpioPins: [[UInt32]] = []
    private var gpioIntStat: [[UInt32]] = []
    private(set) var log: [Access] = []
    let logLimit: Int

    var hasUART: Bool { uart != nil }
    var hasPlatformMMIO: Bool { includePlatformMMIO }
    var uartText: String? {
        guard let bytes = uart?.transmitted, !bytes.isEmpty else { return nil }
        return String(decoding: bytes, as: UTF8.self)
    }

    private struct GPIOBankSpec: Sendable {
        let name: String
        let base: UInt64
        let size: UInt64
        let pinCount: Int
    }

    private static let gpioBankSpecs: [GPIOBankSpec] = [
        .init(name: "gpio", base: 0x2_3C10_0000, size: 0x10_0000, pinCount: 212),
        .init(name: "nub-gpio", base: 0x2_3D1F_0000, size: 0x4000, pinCount: 15),
        .init(name: "aop-gpio", base: 0x2_4A82_0000, size: 0x4000, pinCount: 52),
        .init(name: "smc-gpio", base: 0x2_3E82_0000, size: 0x4000, pinCount: 6),
        .init(name: "mtp-gpio", base: 0x2_4E82_0000, size: 0x4000, pinCount: 10),
    ]
    private static let aonTimerBase: UInt64 = 0x2_3D2A_8000
    private static let wdtBase: UInt64 = 0x2_3D2B_0000
    private static let wdtAuxAddrs: Set<UInt64> = [0x2_3D2B_8008, 0x2_3D2B_800C, 0x2_3D2B_C210]

    private static func gpioPinHasI2CPullUp(bank: Int, pin: Int) -> Bool {
        if bank == 0 { return [42, 43, 196, 197, 198, 199].contains(pin) }
        if bank == 3 { return pin == 4 || pin == 5 }
        return false
    }

    /// Verified offsets from 24A437 SPTM `sptm_cpu_init` (+0xafce8..+0xafd98):
    /// - `cpu-impl-reg`: `+0x5008` (RMW `|= 0xffbf_ffff_ffff_ffff` + readback), `+0x5000` (RMW `|= 1`).
    /// - `cpm-impl-reg`: `+0x9008` (RMW `|= 0xff5f_ffff_ffff_ffff` + readback), `+0x9000` (RMW `|= 1`).
    static let cpuImplOffsets: Set<UInt64> = [0x5000, 0x5008]
    static let cpmImplOffsets: Set<UInt64> = [0x9000, 0x9008]

    init(cpuImplBase: UInt64, cpuImplSize: UInt64, cpmImplBase: UInt64, cpmImplSize: UInt64,
         uartBase: UInt64? = nil, uartSize: UInt64 = 0,
         aicBase: UInt64? = nil, aicSize: UInt64 = 0,
         includePlatformMMIO: Bool = false, logLimit: Int = 256) throws {
        guard cpuImplBase.isMultiple(of: 8), cpuImplSize >= 0x5010, cpuImplBase <= UInt64.max - cpuImplSize,
              cpmImplBase.isMultiple(of: 8), cpmImplSize >= 0x9010, cpmImplBase <= UInt64.max - cpmImplSize,
              (cpuImplBase + cpuImplSize <= cpmImplBase || cpmImplBase + cpmImplSize <= cpuImplBase) else {
            throw VPhoneT8110Error("Invalid AP CPU/CPM implementation register windows")
        }
        let cpuOffsets: Set<UInt64> = includePlatformMMIO ? [0x5000, 0x5008, 0x9000] : Self.cpuImplOffsets
        banks = [
            Bank(name: "cpu-impl-reg", base: cpuImplBase, size: cpuImplSize, allowedOffsets: cpuOffsets),
            Bank(name: "cpm-impl-reg", base: cpmImplBase, size: cpmImplSize, allowedOffsets: Self.cpmImplOffsets),
        ]
        if let uartBase {
            guard uartBase.isMultiple(of: 4), uartSize >= 0x30, uartBase <= UInt64.max - uartSize else {
                throw VPhoneT8110Error("Invalid AP UART window")
            }
            self.uartBase = uartBase
            self.uartSize = uartSize
            uart = VPhoneSamsungUART()
        }
        self.includePlatformMMIO = includePlatformMMIO
        if includePlatformMMIO {
            self.aicBase = aicBase ?? 0x2_3B0C_0000
            self.aicSize = aicSize > 0 ? aicSize : 0x2_0000
            var aicModel = VPhoneAIC2()
            aicModel.enableForDirectBoot()
            self.aic = aicModel
            gpioPins = Self.gpioBankSpecs.map { [UInt32](repeating: 0, count: $0.pinCount) }
            gpioIntStat = Self.gpioBankSpecs.map { _ in [UInt32](repeating: 0, count: 7 * 8) }
        }
        self.logLimit = logLimit
    }

    init(deviceTree template: Data, includeUART: Bool = false, includePlatformMMIO: Bool = false, logLimit: Int = 256) throws {
        guard let root = template.withUnsafeBytes({
            vphone_dt_parse($0.bindMemory(to: UInt8.self).baseAddress, $0.count)
        }) else {
            throw VPhoneT8110Error("Malformed D16AP tree for AP MMIO")
        }
        defer { vphone_dt_free(root) }
        func findChild(_ parent: OpaquePointer, named target: String) throws -> OpaquePointer {
            var index: UInt32 = 0
            while let child = vphone_dt_child_at(parent, index) {
                index += 1
                var size: UInt32 = 0
                if let ptr = vphone_dt_prop(child, "name", &size), size > 0 {
                    let bytes = UnsafeRawBufferPointer(start: ptr, count: Int(size))
                    if String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self) == target {
                        return child
                    }
                }
            }
            throw VPhoneT8110Error("Missing \(target) node in D16AP tree")
        }
        func readRange(_ node: OpaquePointer, property: String) throws -> (UInt64, UInt64) {
            var size: UInt32 = 0
            guard let ptr = vphone_dt_prop(node, property, &size), size == 16 else {
                throw VPhoneT8110Error("Missing or malformed \(property) in /cpus/cpu0")
            }
            let raw = UnsafeRawPointer(ptr)
            let base = UInt64(littleEndian: raw.loadUnaligned(fromByteOffset: 0, as: UInt64.self))
            let span = UInt64(littleEndian: raw.loadUnaligned(fromByteOffset: 8, as: UInt64.self))
            return (base, span)
        }
        let cpus = try findChild(root, named: "cpus")
        let cpu0 = try findChild(cpus, named: "cpu0")
        let cpuImpl = try readRange(cpu0, property: "cpu-impl-reg")
        let cpmImpl = try readRange(cpu0, property: "cpm-impl-reg")
        var resolvedUARTBase: UInt64?
        var resolvedUARTSize: UInt64 = 0
        var resolvedAICBase: UInt64?
        var resolvedAICSize: UInt64 = 0
        if includeUART || includePlatformMMIO {
            let board = try template.withUnsafeBytes {
                try VPhoneD16Board(raw: $0.bindMemory(to: UInt8.self))
            }
            if includeUART {
                resolvedUARTBase = board.uart.base
                resolvedUARTSize = board.uart.size
            }
            if includePlatformMMIO {
                resolvedAICBase = board.aic.base
                resolvedAICSize = board.aic.size
            }
        }
        try self.init(cpuImplBase: cpuImpl.0, cpuImplSize: cpuImpl.1,
                      cpmImplBase: cpmImpl.0, cpmImplSize: cpmImpl.1,
                      uartBase: resolvedUARTBase, uartSize: resolvedUARTSize,
                      aicBase: resolvedAICBase, aicSize: resolvedAICSize,
                      includePlatformMMIO: includePlatformMMIO,
                      logLimit: logLimit)
    }

    mutating func access(ipa: UInt64, width: UInt32, write: UInt64?) -> UInt64? {
        if let uartBase, uart != nil, (width == 4 || width == 1),
           ipa >= uartBase, ipa - uartBase <= uartSize - UInt64(width) {
            let offset = ipa - uartBase
            guard offset.isMultiple(of: 4) else { return nil }
            let value: UInt32
            if let write {
                let word = UInt32(truncatingIfNeeded: write)
                guard (try? uart?.write(offset, word)) != nil else { return nil }
                value = word
            } else {
                guard let readVal = try? uart?.read(offset) else { return nil }
                value = readVal
            }
            if log.count < logLimit {
                log.append(Access(
                    bank: "uart0",
                    offset: "0x" + String(offset, radix: 16),
                    width: Int(width),
                    write: write != nil,
                    value: "0x" + String(value, radix: 16)
                ))
            }
            return UInt64(value)
        }
        if includePlatformMMIO, width == 4, ipa.isMultiple(of: 4) {
            if let aicBase, aic != nil, ipa >= aicBase, ipa - aicBase <= aicSize - 4 {
                let offset = ipa - aicBase
                let value: UInt32
                if let write {
                    let word = UInt32(truncatingIfNeeded: write)
                    guard (try? aic?.write(offset, word)) != nil else { return nil }
                    value = word
                } else {
                    guard let readVal = try? aic?.read(offset) else { return nil }
                    value = readVal
                }
                if log.count < logLimit {
                    log.append(Access(bank: "aic", offset: "0x" + String(offset, radix: 16),
                                      width: 4, write: write != nil, value: "0x" + String(value, radix: 16)))
                }
                return UInt64(value)
            }
            if ipa == Self.aonTimerBase || ipa == Self.aonTimerBase + 4 {
                guard write == nil else { return nil }
                let now = mach_absolute_time()
                let value = ipa == Self.aonTimerBase ? UInt32(truncatingIfNeeded: now) : UInt32(now >> 32)
                return UInt64(value)
            }
            if Self.wdtAuxAddrs.contains(ipa) {
                let value: UInt32
                if let write {
                    value = UInt32(truncatingIfNeeded: write)
                    wdtAux[ipa] = value
                } else {
                    value = wdtAux[ipa, default: 0]
                }
                return UInt64(value)
            }
            if ipa >= Self.wdtBase, ipa - Self.wdtBase < UInt64(wdtRegs.count * 4) {
                let idx = Int((ipa - Self.wdtBase) / 4)
                let value: UInt32
                if let write {
                    value = UInt32(truncatingIfNeeded: write)
                    wdtRegs[idx] = value
                } else {
                    value = wdtRegs[idx]
                }
                return UInt64(value)
            }
            for (bIdx, spec) in Self.gpioBankSpecs.enumerated() {
                if ipa >= spec.base, ipa - spec.base <= spec.size - 4 {
                    let offset = ipa - spec.base
                    if offset < UInt64(spec.pinCount * 4) {
                        let pin = Int(offset / 4)
                        let value: UInt32
                        if let write {
                            value = UInt32(truncatingIfNeeded: write)
                            gpioPins[bIdx][pin] = value
                        } else {
                            var v = gpioPins[bIdx][pin]
                            if Self.gpioPinHasI2CPullUp(bank: bIdx, pin: pin) {
                                let drivingOut = ((v & 0x60) == 0) && ((v & 0x0E) == 0x02)
                                if !drivingOut { v |= 1 }
                            }
                            value = v
                        }
                        return UInt64(value)
                    }
                    if offset >= 0x800, offset < 0x800 + 7 * 0x40 {
                        let rel = Int(offset - 0x800)
                        let grp = rel / 0x40
                        let word = (rel % 0x40) / 4
                        let words = (spec.pinCount + 31) / 32
                        guard grp < 7, word < words else { return nil }
                        let slot = grp * 8 + word
                        let value: UInt32
                        if let write {
                            let w = UInt32(truncatingIfNeeded: write)
                            gpioIntStat[bIdx][slot] &= ~w
                            value = gpioIntStat[bIdx][slot]
                        } else {
                            value = gpioIntStat[bIdx][slot]
                        }
                        return UInt64(value)
                    }
                    return nil
                }
            }
        }
        guard width == 8, ipa.isMultiple(of: 8) else { return nil }
        guard let bank = banks.first(where: { ipa >= $0.base && ipa - $0.base <= $0.size - 8 }) else {
            return nil
        }
        let offset = ipa - bank.base
        guard bank.allowedOffsets.contains(offset) else { return nil }
        let value: UInt64
        if let write {
            registers[ipa] = write
            value = write
        } else {
            value = registers[ipa, default: 0]
        }
        if log.count < logLimit {
            log.append(Access(
                bank: bank.name,
                offset: "0x" + String(offset, radix: 16),
                width: Int(width),
                write: write != nil,
                value: "0x" + String(value, radix: 16)
            ))
        }
        return value
    }
}
