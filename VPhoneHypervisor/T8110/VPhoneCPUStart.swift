/// CPU identity and placement come from the device tree. The cluster
/// startup registers below are an explicit neighboring-SoC hypothesis.
struct VPhoneCPUClusterLayout: Encodable {
    struct Core: Encodable {
        let id, cluster, index: Int
        let affinity: UInt32
        let model: String
        let implementation, span: UInt64
    }

    let cores: [Core]
    let start: UInt64
}

/// One owner or a single lock serializes all accesses. Only immediate,
/// directed, local and global fast IPIs are part of the test profile.
struct VPhoneCPUStart {
    let layout: VPhoneCPUClusterLayout
    private let resetVector: UInt64
    private var vectors: [UInt64?]
    private var armed = Set<Int>()
    private var running: Set<Int> = [0]
    private var interrupts = Set<Int>()
    private(set) var localRequests = 0
    private(set) var globalRequests = 0
    private(set) var acknowledgments = 0

    init(_ layout: VPhoneCPUClusterLayout, resetVector: UInt64) {
        self.layout = layout
        self.resetVector = resetVector
        vectors = Array(repeating: nil, count: layout.cores.count)
        vectors[0] = resetVector
    }

    func entry(_ cpu: Int) throws -> UInt64? {
        guard vectors.indices.contains(cpu) else { throw VPhoneT8110Error("Unknown AP core") }
        return running.contains(cpu) ? vectors[cpu] : nil
    }

    func read(_ address: UInt64, width: UInt32) throws -> UInt64 {
        guard width == 8, let core = layout.cores.first(where: { $0.implementation == address }) else {
            throw VPhoneT8110Error("Invalid CPU reset-vector read")
        }
        return vectors[core.id] ?? 0
    }

    mutating func write(_ address: UInt64, width: UInt32, value: UInt64, cpu: Int) throws {
        guard cpu == 0 else { throw VPhoneT8110Error("Only the diagnostic boot CPU starts cores") }
        if width == 8, let core = layout.cores.first(where: { $0.implementation == address }) {
            guard value == resetVector, !running.contains(core.id), !armed.contains(core.id) else {
                throw VPhoneT8110Error("Invalid or active CPU reset vector")
            }
            vectors[core.id] = value
            return
        }
        guard width == 4, value.nonzeroBitCount == 1 else { throw VPhoneT8110Error("Invalid CPU start mask") }
        let bit = value.trailingZeroBitCount
        if address == layout.start + 4 {
            guard let core = layout.cores.first(where: { $0.cluster * 4 + $0.index == bit }),
                  !running.contains(core.id), vectors[core.id] != nil, armed.insert(core.id).inserted else {
                throw VPhoneT8110Error("Invalid or repeated CPU preparation")
            }
            return
        }
        guard let core = layout.cores.first(where: {
            layout.start + 8 + UInt64($0.cluster) * 4 == address && $0.index == bit
        }), armed.remove(core.id) != nil else { throw VPhoneT8110Error("CPU was not prepared for startup") }
        running.insert(core.id)
    }

    func pending(_ cpu: Int) throws -> Bool {
        guard running.contains(cpu) else { throw VPhoneT8110Error("CPU is offline") }
        return interrupts.contains(cpu)
    }

    mutating func access(_ register: VPhoneARM64SysRegister, cpu: Int, value: UInt64) throws -> UInt64? {
        guard running.contains(cpu), register.op0 == 3, register.op1 == 5, register.crn == 15 else {
            throw VPhoneT8110Error("Invalid fast IPI source or register")
        }
        if register.crm == 1, register.op2 == 1 {
            if register.read { return interrupts.contains(cpu) ? 1 : 0 }
            guard value == 1, interrupts.remove(cpu) != nil else { throw VPhoneT8110Error("Unexpected IPI clear") }
            acknowledgments += 1
            return nil
        }
        let local = register.op2 == 0
        let mask: UInt64 = local ? 0xFF : 0xFF_00FF
        guard !register.read, register.crm == 0, register.op2 <= 1, value & ~mask == 0 else {
            throw VPhoneT8110Error("Unsupported fast IPI request")
        }
        let cluster = local ? layout.cores[cpu].cluster : Int(value >> 16)
        let index = Int(value & 255)
        guard let target = layout.cores.first(where: { $0.cluster == cluster && $0.index == index }),
              running.contains(target.id) else { throw VPhoneT8110Error("Invalid or offline IPI destination") }
        interrupts.insert(target.id)
        if local { localRequests += 1 } else { globalRequests += 1 }
        return nil
    }
}
