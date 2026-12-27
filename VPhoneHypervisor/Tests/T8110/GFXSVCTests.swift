import Foundation

func testGFXSVC() throws {
    let high = UInt64.max << 39
    let vector = high + 0x800, elr = high + 0x1800
    var text = Data(count: 0x2000)
    text.putLE(UInt32(0xD10D_23FF), at: 0x800)
    text.putLE(UInt32(0xD400_0001), at: 0x17FC)
    func observer(_ image: Data, _ limit: Int = 1) throws -> VPhoneGFXSVC {
        try VPhoneGFXSVC(base: high, text: image, vector: vector, limit: limit)
    }
    func step(_ svc: inout VPhoneGFXSVC, _ pc: UInt64, vbar: UInt64? = nil, watched: UInt64? = nil,
              esr: UInt64 = 0x5600_0000, resume: UInt64? = nil, flags: UInt64 = 0x6000_02C4) -> UInt64? {
        svc.next(pc: pc, vector: vbar ?? vector, watched: watched ?? pc, esr: esr,
                 elr: resume ?? elr, spsr: flags)
    }
    var svc = try observer(text)
    try check(step(&svc, vector + 4) == nil)
    try check(step(&svc, vector, watched: vector + 4) == nil)
    try check(step(&svc, vector, vbar: vector + 0x800) == nil)
    for esr: UInt64 in [0, 0x5400_0000, 0x5600_0001, 0x9600_0004] {
        try check(step(&svc, vector, esr: esr) == nil)
    }
    for address: UInt64 in [0, high, high + 1, vector, elr + 2, elr + 4, high + 0x2000, .max] {
        try check(step(&svc, vector, resume: address) == nil)
    }
    try check(step(&svc, vector, flags: 5) == nil)
    try check(svc.completed == 0 && !svc.pending)
    try check(step(&svc, vector) == vector + 4)
    try check(step(&svc, vector) == nil && step(&svc, vector + 8) == nil)
    try check(step(&svc, vector + 4, flags: 4) == nil)
    try check(step(&svc, vector + 4, resume: elr + 4) == nil)
    try check(step(&svc, vector + 4, esr: 0x9600_0004) == nil)
    try check(svc.completed == 0 && svc.pending)
    try check(step(&svc, vector + 4) == vector)
    try check(svc.completed == 1 && !svc.pending && step(&svc, vector) == nil)
    var repeated = try observer(text, 4)
    for count in 1 ... 4 {
        try check(step(&repeated, vector) == vector + 4)
        try check(step(&repeated, vector + 4) == vector && repeated.completed == count)
    }
    try check(step(&repeated, vector) == nil)
    for badVector: UInt64? in [nil, 0, vector + 4, high + 0x2000, .max] {
        try rejects { _ = try VPhoneGFXSVC(base: high, text: text, vector: badVector, limit: 1) }
    }
    for limit in [0, 2, 5] { try rejects { _ = try observer(text, limit) } }
    text.putLE(UInt32(0xD400_0021), at: 0x17FC)
    var other = try observer(text)
    try check(step(&other, vector) == nil)
    for word: UInt32 in [0, 0x1400_0002, 0xD100_03FF, 0xD10D_23E0] {
        text.putLE(word, at: 0x800)
        try rejects { _ = try observer(text) }
    }
    try rejects { _ = try observer(Data(count: 3)) }
}
