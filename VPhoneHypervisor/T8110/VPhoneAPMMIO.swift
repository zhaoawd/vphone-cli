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
    private(set) var log: [Access] = []
    let logLimit: Int

    var hasUART: Bool { uart != nil }
    var uartText: String? {
        guard let bytes = uart?.transmitted, !bytes.isEmpty else { return nil }
        return String(decoding: bytes, as: UTF8.self)
    }

    /// Verified offsets from 24A437 SPTM `sptm_cpu_init` (+0xafce8..+0xafd98):
    /// - `cpu-impl-reg`: `+0x5008` (RMW `|= 0xffbf_ffff_ffff_ffff` + readback), `+0x5000` (RMW `|= 1`).
    /// - `cpm-impl-reg`: `+0x9008` (RMW `|= 0xff5f_ffff_ffff_ffff` + readback), `+0x9000` (RMW `|= 1`).
    static let cpuImplOffsets: Set<UInt64> = [0x5000, 0x5008]
    static let cpmImplOffsets: Set<UInt64> = [0x9000, 0x9008]

    init(cpuImplBase: UInt64, cpuImplSize: UInt64, cpmImplBase: UInt64, cpmImplSize: UInt64,
         uartBase: UInt64? = nil, uartSize: UInt64 = 0, logLimit: Int = 256) throws {
        guard cpuImplBase.isMultiple(of: 8), cpuImplSize >= 0x5010, cpuImplBase <= UInt64.max - cpuImplSize,
              cpmImplBase.isMultiple(of: 8), cpmImplSize >= 0x9010, cpmImplBase <= UInt64.max - cpmImplSize,
              (cpuImplBase + cpuImplSize <= cpmImplBase || cpmImplBase + cpmImplSize <= cpuImplBase) else {
            throw VPhoneT8110Error("Invalid AP CPU/CPM implementation register windows")
        }
        banks = [
            Bank(name: "cpu-impl-reg", base: cpuImplBase, size: cpuImplSize, allowedOffsets: Self.cpuImplOffsets),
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
        self.logLimit = logLimit
    }

    init(deviceTree template: Data, includeUART: Bool = false, logLimit: Int = 256) throws {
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
        if includeUART {
            let board = try template.withUnsafeBytes {
                try VPhoneD16Board(raw: $0.bindMemory(to: UInt8.self))
            }
            resolvedUARTBase = board.uart.base
            resolvedUARTSize = board.uart.size
        }
        try self.init(cpuImplBase: cpuImpl.0, cpuImplSize: cpuImpl.1,
                      cpmImplBase: cpmImpl.0, cpmImplSize: cpmImpl.1,
                      uartBase: resolvedUARTBase, uartSize: resolvedUARTSize,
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
