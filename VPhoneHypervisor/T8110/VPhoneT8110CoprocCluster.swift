import Darwin
import Foundation

// MARK: - Shared Ledger-Tagged Mach DRAM & AF_UNIX Coprocessor Worker Wrappers

/// RAII Swift wrapper around `vphone_t8110_ram_t`: a single ledger-tagged Mach
/// memory entry (`1x phys_footprint`) mapped RW in the AP coordinator and
/// `--gfx-worker`, and mapped via a kernel-enforced RO Mach sub-entry in `--dcp-worker`.
final class VPhoneT8110SharedDRAM {
    static let defaultSharedBytes: Int = 32 << 20 // 32 MiB
    static let slot0Offset: Int = 0x0000_0000
    static let slot1Offset: Int = 0x00A0_0000
    static let slotCapacity: Int = 0x00A0_0000 // 10,485,760 B (>= 1080*2340 stride 4352 = 10,183,680 B)

    let rawHandle: OpaquePointer
    let dramBase: UInt64
    let byteCount: Int

    init(dramBase: UInt64 = VPhoneT8110RuntimeTopology.apDRAMBase,
         byteCount: Int = defaultSharedBytes) throws {
        var err = [CChar](repeating: 0, count: 256)
        guard byteCount > 0,
              let handle = vphone_t8110_ram_create(dramBase, UInt64(byteCount), &err, err.count) else {
            let msg = err.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
            throw VPhoneT8110Error("Failed to create shared T8110 Mach DRAM: \(msg)")
        }
        rawHandle = handle
        self.dramBase = dramBase
        self.byteCount = byteCount
    }

    deinit {
        vphone_t8110_ram_destroy(rawHandle)
    }

    static func slotOffset(for bufferIndex: Int) -> Int {
        (bufferIndex & 1) == 0 ? slot0Offset : slot1Offset
    }

    func writeBytes(_ data: Data, at offset: Int) throws {
        guard offset >= 0, data.count <= byteCount - offset,
              let dst = vphone_t8110_ram_bytes(rawHandle) else {
            throw VPhoneT8110Error("Shared T8110 DRAM write out of range")
        }
        data.withUnsafeBytes { src in
            if let base = src.baseAddress, data.count > 0 {
                memcpy(dst + offset, base, data.count)
            }
        }
    }

    func readBytes(at offset: Int, count: Int) throws -> Data {
        guard offset >= 0, count >= 0, count <= byteCount - offset,
              let src = vphone_t8110_ram_bytes(rawHandle) else {
            throw VPhoneT8110Error("Shared T8110 DRAM read out of range")
        }
        return Data(bytes: src + offset, count: count)
    }

    func withRawSlice<R>(at offset: Int, count: Int, _ body: (UnsafeRawBufferPointer) throws -> R) throws -> R {
        guard offset >= 0, count >= 0, count <= byteCount - offset,
              let src = vphone_t8110_ram_bytes(rawHandle) else {
            throw VPhoneT8110Error("Shared T8110 DRAM slice out of range")
        }
        return try body(UnsafeRawBufferPointer(start: UnsafeRawPointer(src + offset), count: count))
    }
}

/// Parent-side handle to a spawned `--gfx-worker` or `--dcp-worker` subprocess.
final class VPhoneT8110CoprocWorker {
    enum Role {
        case gfx
        case dcp

        var cRole: vphone_t8110_worker_role_t {
            switch self {
            case .gfx: VPHONE_T8110_WORKER_GFX
            case .dcp: VPHONE_T8110_WORKER_DCP
            }
        }
    }

    let role: Role
    private var handle: OpaquePointer?
    let hello: vphone_t8110_hello_t

    init(executablePath: String? = nil,
         role: Role,
         sharedDRAM: VPhoneT8110SharedDRAM,
         firmwareDirectory: String? = nil,
         member: String? = nil) throws {
        self.role = role
        var err = [CChar](repeating: 0, count: 256)
        let spawned: OpaquePointer? = executablePath.withOptionalCString { exePtr in
            firmwareDirectory.withOptionalCString { fwPtr in
                member.withOptionalCString { memPtr in
                    vphone_t8110_coproc_spawn(exePtr, role.cRole, sharedDRAM.rawHandle, fwPtr, memPtr, &err, err.count)
                }
            }
        }
        guard let spawned else {
            let msg = err.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
            throw VPhoneT8110Error("Failed to spawn T8110 \(role) worker: \(msg)")
        }
        handle = spawned
        var h = vphone_t8110_hello_t()
        vphone_t8110_coproc_get_hello(spawned, &h)
        hello = h
    }

    deinit {
        if let handle {
            vphone_t8110_coproc_destroy(handle)
        }
    }

    var pid: pid_t {
        guard let handle else { return 0 }
        return vphone_t8110_coproc_pid(handle)
    }

    var epoch: UInt64 {
        guard let handle else { return 0 }
        return vphone_t8110_coproc_epoch(handle)
    }

    var irqLevels: [Bool] {
        guard let handle else { return [false, false, false, false] }
        let mask = vphone_t8110_coproc_irq_levels(handle)
        return (0 ..< 4).map { (mask & (1 << $0)) != 0 }
    }

    var wireBytes: UInt64 {
        guard let handle else { return 0 }
        return vphone_t8110_coproc_wire_bytes(handle)
    }

    var messages: UInt64 {
        guard let handle else { return 0 }
        return vphone_t8110_coproc_messages(handle)
    }

    var usedMachEntry: Bool { hello.used_mach_entry != 0 }
    var writableMapped: Bool { hello.writable_mapped != 0 }
    var roUpgradeRejected: Bool { hello.ro_upgrade_rejected != 0 }
    var hvVMIsolated: Bool { hello.hv_vm_isolated != 0 }

    @discardableResult
    func setPMGR(gateID: UInt16, active: Bool, reset: Bool) throws -> UInt64 {
        guard let handle else { throw VPhoneT8110Error("T8110 worker closed") }
        var outEpoch: UInt64 = 0
        let rc = vphone_t8110_coproc_set_pmgr(handle, gateID, active, reset, &outEpoch)
        guard rc == 0 else {
            throw VPhoneT8110Error("T8110 worker setPMGR failed (\(rc))")
        }
        return outEpoch
    }

    func ascMMIORead(windowIndex: UInt8 = 0, offset: UInt64, width: UInt32) throws -> UInt64 {
        guard let handle else { throw VPhoneT8110Error("T8110 worker closed") }
        var val: UInt64 = 0
        var irqs: UInt32 = 0
        let rc = vphone_t8110_coproc_asc_mmio_read(handle, windowIndex, offset, width, &val, &irqs)
        guard rc == 0 else {
            throw VPhoneT8110Error("T8110 worker ASC MMIO read +0x\(String(offset, radix: 16)) failed (\(rc))")
        }
        return val
    }

    func ascMMIOWrite(windowIndex: UInt8 = 0, offset: UInt64, width: UInt32, value: UInt64) throws {
        guard let handle else { throw VPhoneT8110Error("T8110 worker closed") }
        var irqs: UInt32 = 0
        let rc = vphone_t8110_coproc_asc_mmio_write(handle, windowIndex, offset, width, value, &irqs)
        guard rc == 0 else {
            throw VPhoneT8110Error("T8110 worker ASC MMIO write +0x\(String(offset, radix: 16)) failed (\(rc))")
        }
    }

    func coldReset() throws -> UInt64 {
        guard let handle else { throw VPhoneT8110Error("T8110 worker closed") }
        var newEpoch: UInt64 = 0
        let rc = vphone_t8110_coproc_cold_reset(handle, &newEpoch)
        guard rc == 0 else {
            throw VPhoneT8110Error("T8110 worker coldReset failed (\(rc))")
        }
        return newEpoch
    }

    func verifyScanout(_ request: vphone_t8110_scanout_t) throws -> (ack: vphone_t8110_scanout_t, epoch: UInt64) {
        guard let handle else { throw VPhoneT8110Error("T8110 worker closed") }
        var req = request
        var ack = vphone_t8110_scanout_t()
        var ackEpoch: UInt64 = 0
        let rc = vphone_t8110_coproc_verify_scanout(handle, &req, &ack, &ackEpoch)
        guard rc == 0 else {
            throw VPhoneT8110Error("T8110 --dcp-worker zero-copy scanout verification failed (\(rc))")
        }
        return (ack, ackEpoch)
    }

    func tryVerifyStaleScanout(_ request: vphone_t8110_scanout_t, staleEpoch: UInt64) throws -> Bool {
        guard let handle else { throw VPhoneT8110Error("T8110 worker closed") }
        var req = request
        var ack = vphone_t8110_scanout_t()
        var ackEpoch: UInt64 = 0
        let rc = vphone_t8110_coproc_verify_scanout_at_epoch(handle, staleEpoch, &req, &ack, &ackEpoch)
        guard rc == -ESTALE else {
            throw VPhoneT8110Error("Expected -ESTALE from --dcp-worker for stale epoch \(staleEpoch), got \(rc)")
        }
        return true
    }

    func customRPC(_ payload: Data) throws -> (reply: Data, epoch: UInt64) {
        guard let handle else { throw VPhoneT8110Error("T8110 worker closed") }
        guard payload.count <= Int(VPHONE_T8110_IPC_MAX_PAYLOAD) else {
            throw VPhoneT8110Error("T8110 worker RPC payload exceeds zero-pixel-wire cap")
        }
        var replyBuf = Data(count: Int(VPHONE_T8110_IPC_MAX_PAYLOAD))
        var replyLen: UInt32 = 0
        var replyEpoch: UInt64 = 0
        let rc = payload.withUnsafeBytes { reqBytes in
            replyBuf.withUnsafeMutableBytes { repBytes in
                vphone_t8110_coproc_custom_rpc(
                    handle,
                    reqBytes.baseAddress,
                    UInt32(payload.count),
                    repBytes.baseAddress,
                    UInt32(repBytes.count),
                    &replyLen,
                    &replyEpoch
                )
            }
        }
        guard rc == 0 else {
            throw VPhoneT8110Error("T8110 \(role) worker custom RPC failed (\(rc))")
        }
        replyBuf.removeSubrange(Int(replyLen) ..< replyBuf.count)
        return (replyBuf, replyEpoch)
    }

    func shutdown() throws {
        guard let current = handle else { return }
        let rc = vphone_t8110_coproc_shutdown(current)
        vphone_t8110_coproc_destroy(current)
        handle = nil
        guard rc == 0 else {
            throw VPhoneT8110Error("T8110 \(role) worker shutdown failed (\(rc))")
        }
    }
}

/// Deterministic multi-process cluster summary recorded by H23 3-process probes.
/// Raw OS PIDs are asserted distinct at runtime and omitted from JSON so
/// 50x2 repeatability runs stay byte-identical.
struct VPhoneT8110MultiprocessClusterReport: Encodable, Equatable {
    let workerProcessesSpawned: Int
    let distinctWorkerPIDs: Bool
    let gfxWorkerHVVMIsolated: Bool
    let dcpWorkerHVVMIsolated: Bool
    let concurrentChildVMsVerified: Bool
    let usedMachMemoryEntry: Bool
    let sharedDRAMBytes: Int
    let gfxMappedWritable: Bool
    let dcpMappedReadOnly: Bool
    let dcpROUpgradeRejected: Bool
    let apBusPMGRGatesActivated: [Int]
    let apAIC2ClaimedIRQs: [UInt32]
    let wirePixelBytes: Int
    let sharedDRAMZeroCopyBytes: Int
    let staleWorkerScanoutRejected: Bool
}

private extension Optional where Wrapped == String {
    func withOptionalCString<R>(_ body: (UnsafePointer<CChar>?) -> R) -> R {
        switch self {
        case let .some(str):
            return str.withCString { body($0) }
        case .none:
            return body(nil)
        }
    }
}
