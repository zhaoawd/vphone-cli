import Foundation
import Hypervisor

/// Watch the two synchronous EL1 vectors after the first IOP send. No
/// guest code, exception state or page permissions change in this probe.
/// Reserve breakpoint 0 for the exclusive monitor.
final class VPhoneDCPVectorObserver {
    struct Report: Encodable {
        let vector: UInt64
        let returnPC: UInt64?
        let priorCalls: Int
        let observed: Entry?
    }

    struct Entry: Encodable {
        let pc: UInt64
        var visits = 0
        var lastReturn: UInt64?
        var zeroArgument = false
        var requestBytes: UInt64?
    }

    struct Replay: Encodable {
        let abortPC: String
        let observedReturn: UInt64
        let entries: [Entry]
    }

    /// Direct calls give candidate function starts in the stripped
    /// firmware. Observe the last entry after HELLO on each replay.
    /// There is no assumption that separate runs share a call stack.
    static func replay(_ image: VPhoneASCPreload, board: VPhoneD16Board) throws -> Replay {
        let first = try VPhoneASCEntry.run(image, mode: .abort, board: board)
        guard first.stop == "guestDataAbort", first.changedTextPages == 0,
              let start = first.dataAbort?.returnPC else { throw VPhoneT8110Error("No DCP fault link") }
        var targets = Set<UInt64>()
        image.memory.withUnsafeBytes { bytes in
            let words = bytes.bindMemory(to: UInt32.self)
            for index in 0 ..< image.codeBytes / 4 where words[index] >> 26 == 0x25 {
                let delta = Int(Int32(bitPattern: words[index] << 6) >> 6)
                let entry = (index + delta) * 4
                if entry >= 0 && entry <= image.codeBytes - 8 { targets.insert(UInt64(entry)) }
            }
        }
        let candidates = targets.sorted()
        var link = start, observed = [Entry]()
        while observed.count < 6, let pc = candidates.last(where: { $0 < link - 4 }),
              link - pc < 0x1000, !observed.contains(where: { $0.pc == pc }) {
            let trial = try VPhoneASCEntry.run(image, mode: .abort, board: board, traceEntry: pc)
            guard trial.stop == first.stop, trial.changedTextPages == 0, trial.guestSyndrome == first.guestSyndrome,
                  trial.guestFaultPC == first.guestFaultPC, trial.guestFaultAddress == first.guestFaultAddress,
                  trial.dataAbort?.returnPC == start, trial.toAP == first.toAP,
                  let entry = trial.dataAbort?.observed else { throw VPhoneT8110Error("DCP replay diverged") }
            observed.append(entry)
            guard let next = entry.lastReturn else { break }
            link = next
        }
        return Replay(abortPC: first.guestFaultPC, observedReturn: start, entries: observed)
    }

    /// Only printable diagnostics created during this run, bounded to
    /// avoid publishing an image dump. Include the offset for comparison.
    struct Diagnostic: Encodable {
        let offset: Int
        let text: String
    }

    static func diagnostics(_ image: VPhoneASCPreload, payload: UnsafeRawPointer) -> [Diagnostic] {
        var lines = [Diagnostic]()
        let bytes = UnsafeRawBufferPointer(start: payload, count: image.memory.count)
        let filters = ["afk", "rtkit", "mailbox", "init", "failed", "error", "display", "dcp", "panic",
                       "timeout", "missing", "panel", "service", "endpoint", "map ", "device", "control",
                       "assert", "fatal", "power", "rail"]
        var start = image.codeBytes
        for i in start ..< bytes.count where !(32 ... 126).contains(bytes[i]) {
            defer { start = i + 1 }
            guard (5 ... 192).contains(i - start), !image.memory[start ..< i].elementsEqual(bytes[start ..< i])
            else { continue }
            let text = String(decoding: bytes[start ..< i], as: UTF8.self)
            let lower = text.lowercased()
            guard filters.contains(where: { lower.contains($0) }) else { continue }
            lines.append(Diagnostic(offset: start, text: text))
            if lines.count == 32 { break }
        }
        return lines
    }

    private struct Breakpoint {
        let entry: UInt64
        let value, control: hv_sys_reg_t
        let savedValue, savedControl: UInt64
        var atNext = false
    }

    private let cpu: hv_vcpu_t
    private let size: UInt64
    private var points = [Breakpoint]()
    private(set) var calls = 0
    private(set) var observed: Entry?
    private let allocation: Bool
    private let callLimit: Int
    private(set) var report: Report?

    init(cpu: hv_vcpu_t, vectors: UInt64, text: Int, traceEntry: UInt64?, allocation: Bool = false,
         series: VPhoneDCPAFK.Series = .cycle, observesShutdown: Bool = false) throws {
        callLimit = 512 + 32 * series.additionalSwaps + (observesShutdown ? 32 : 0)
        guard text >= 0x208, vectors.isMultiple(of: 0x800), vectors <= text - 0x208 else {
            throw VPhoneT8110Error("DCP vector address outside executable mapping")
        }
        self.cpu = cpu
        self.allocation = allocation
        size = UInt64(text)
        func record(_ entry: UInt64, _ value: hv_sys_reg_t, _ control: hv_sys_reg_t) throws -> Breakpoint {
            var savedValue: UInt64 = 0, savedControl: UInt64 = 0
            try requireHV(hv_vcpu_get_sys_reg(cpu, value, &savedValue), "read vector breakpoint")
            try requireHV(hv_vcpu_get_sys_reg(cpu, control, &savedControl), "read vector breakpoint control")
            guard savedControl & 1 == 0 else { throw VPhoneT8110Error("DCP vector breakpoint unavailable") }
            return Breakpoint(entry: entry, value: value, control: control,
                              savedValue: savedValue, savedControl: savedControl)
        }
        points = try [record(vectors, HV_SYS_REG_DBGBVR1_EL1, HV_SYS_REG_DBGBCR1_EL1),
                      record(vectors + 0x200, HV_SYS_REG_DBGBVR2_EL1, HV_SYS_REG_DBGBCR2_EL1)]
        if let traceEntry {
            guard traceEntry.isMultiple(of: 4), traceEntry <= text - 8,
                  !points.contains(where: { $0.entry == traceEntry }) else {
                throw VPhoneT8110Error("Invalid DCP entry observation")
            }
            observed = Entry(pc: traceEntry)
            points.append(try record(traceEntry, HV_SYS_REG_DBGBVR3_EL1, HV_SYS_REG_DBGBCR3_EL1))
        }
        for p in points {
            try requireHV(hv_vcpu_set_sys_reg(cpu, p.value, p.entry), "set DCP vector breakpoint")
            try requireHV(hv_vcpu_set_sys_reg(cpu, p.control, 0x1E3), "watch EL1 sync entry")
        }
    }

    func close() throws {
        for p in points {
            try requireHV(hv_vcpu_set_sys_reg(cpu, p.control, p.savedControl), "restore DCP breakpoint control")
            try requireHV(hv_vcpu_set_sys_reg(cpu, p.value, p.savedValue), "restore DCP breakpoint address")
        }
        points.removeAll()
    }

    func handle(pc: UInt64, esr: UInt64, wakeStoreObserved: @autoclosure () -> Bool,
                wakeModePosted: @autoclosure () -> Bool) throws -> Bool {
        guard esr >> 26 == 0x30, let index = points.firstIndex(where: {
            $0.entry + ($0.atNext ? 4 : 0) == pc
        }) else { return false }
        let point = points[index]
        if !point.atNext, var entry = observed, point.entry == entry.pc {
            guard entry.visits < (allocation ? 4096 : 256) else { throw VPhoneT8110Error("DCP entry visit budget exceeded") }
            var link: UInt64 = 0, argument: UInt64 = 0
            try requireHV(hv_vcpu_get_reg(cpu, hv_reg_t(rawValue: HV_REG_X0.rawValue + 30), &link), "DCP entry link")
            try requireHV(hv_vcpu_get_reg(cpu, HV_REG_X0, &argument), "DCP entry argument")
            entry.lastReturn = link >= 4 && link < size && link.isMultiple(of: 4) ? link : nil
            entry.zeroArgument = argument == 0
            if allocation { entry.requestBytes = argument }
            entry.visits += 1
            observed = entry
        } else if !point.atNext {
            var syndrome: UInt64 = 0, link: UInt64 = 0
            try requireHV(hv_vcpu_get_sys_reg(cpu, HV_SYS_REG_ESR_EL1, &syndrome), "read DCP exception class")
            if syndrome >> 26 == 0x25 {
                try requireHV(hv_vcpu_get_reg(cpu, hv_reg_t(rawValue: HV_REG_X0.rawValue + 30), &link), "read DCP caller")
                report = Report(vector: pc, returnPC: link >= 4 && link < size && link.isMultiple(of: 4) ? link : nil,
                                priorCalls: calls, observed: observed)
                return true
            }
            guard syndrome >> 26 == 0x15 else {
                throw VPhoneT8110Error("Unexpected DCP exception during vector observation")
            }
            // The wake gP13 exchange reaches the shutdown observation
            // limit at eight swaps. Keep the original bound up to the
            // verified +0x48000 store, including all earlier controls.
            // The eighth SMC request alone reached 641 calls at eight
            // swaps. Reserve the next block only after posting SET_MODE.
            guard calls < callLimit || (wakeStoreObserved() && (calls < callLimit + 96 ||
                (calls < callLimit + 192 && wakeModePosted()))) else {
                throw VPhoneT8110Error("DCP SVC observation limit reached at \(calls) calls")
            }
            calls += 1
        }
        // Let each SVC execute its first instruction before watching the
        // entry again. The diagnostic firmware starts each vector with SUB.
        try requireHV(hv_vcpu_set_sys_reg(cpu, point.value, point.entry + (point.atNext ? 0 : 4)),
                      "advance DCP vector observation")
        points[index].atNext.toggle()
        return true
    }
}
