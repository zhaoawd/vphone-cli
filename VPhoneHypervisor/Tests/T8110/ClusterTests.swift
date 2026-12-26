func testClusters(_ board: VPhoneD16Board) throws {
    let topology = board.cpus
    try check(topology.cores.map(\.affinity) == [0, 1, 2, 3, 0x100, 0x101])
    try check(topology.cores.map(\.id) == [0, 1, 2, 3, 4, 5])
    try check(topology.cores.map(\.implementation) == [0x210050000, 0x210150000, 0x210250000,
                                                       0x210350000, 0x211050000, 0x211150000])
    let vector: UInt64 = 0x8_0100_0000
    var state = VPhoneCPUStart(topology, resetVector: vector)
    let start = topology.start
    try check(start == 0x23B73_4000)
    try check(try state.entry(0) == vector && state.entry(1) == nil)
    try rejects { _ = try state.entry(6) }
    try rejects { try state.write(start + 8, width: 4, value: 2, cpu: 0) }
    try rejects { try state.write(topology.cores[1].implementation, width: 8, value: vector + 4, cpu: 0) }
    for core in topology.cores.dropFirst() {
        let reg = core.implementation
        try state.write(reg, width: 8, value: vector, cpu: 0)
        try check(try state.read(reg, width: 8) == vector)
        let address = start + 8 + UInt64(core.cluster) * 4
        let mask = UInt64(1) << core.index
        try rejects { try state.write(address, width: 4, value: mask, cpu: 0) }
        try state.write(start + 4, width: 4, value: mask << (core.cluster * 4), cpu: 0)
        try state.write(address, width: 4, value: mask, cpu: 0)
        try check(try state.entry(core.id) == vector)
        try rejects { try state.write(address, width: 4, value: mask, cpu: 0) }
    }

    func register(_ crm: UInt64, _ op2: UInt64, _ read: Bool = false) -> VPhoneARM64SysRegister {
        let group: UInt64 = (3 << 20) | (5 << 14) | (15 << 10)
        return VPhoneARM64SysRegister(esr: 0x6200_0000 | group | (crm << 1) | (op2 << 17) | (read ? 1 : 0))!
    }
    let local = register(0, 0), global = register(0, 1)
    let status = register(1, 1, true), clear = register(1, 1)
    try check(try state.access(local, cpu: 4, value: 1) == nil)
    try check(try state.access(status, cpu: 5, value: 0) == 1)
    try check(try state.access(status, cpu: 1, value: 0) == 0)
    try check(try state.access(global, cpu: 0, value: 0x10001) == nil)
    try check(try state.access(clear, cpu: 5, value: 1) == nil)
    try check(try !state.pending(5))
    try rejects { _ = try state.access(clear, cpu: 5, value: 1) }
    try rejects { _ = try state.access(local, cpu: 5, value: 2) }
    try rejects { _ = try state.access(global, cpu: 0, value: 0x20000) }
    try rejects { _ = try state.access(global, cpu: 0, value: 2 << 28) }
    try rejects { _ = try state.access(register(0, 0, true), cpu: 3, value: 0) }
    try rejects { _ = try state.access(register(1, 2), cpu: 3, value: 1) }
    try check(state.localRequests == 1 && state.globalRequests == 1 && state.acknowledgments == 1)
}
