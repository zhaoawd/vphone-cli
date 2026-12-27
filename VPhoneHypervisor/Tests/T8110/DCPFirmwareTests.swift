import Foundation

private func testSMCInit(_ board: VPhoneD16Board, _ memory: VPhoneDCPServiceMemory,
                         _ disjoint: VPhoneDCPServiceMemory) throws {
    var smc = try VPhoneDCPSMC(board.devices["smc"])
    let signal = smc.window.base + 0x30000
    try check(!smc.signal(ipa: signal, value: 1))
    let pop = VPhoneASCFIFOTrace.Pair(offset: 0x4890, first: nil, second: nil)
    try check(!smc.offerBuffer(memory) && smc.receive(pop) == nil && smc.readReplyStatus() == nil)
    for (word, endpoint): (UInt64, UInt64) in [(0x80017, 33), (0x17, 32), (0x80010, 32)] {
        var other = smc
        try check(other.send(.init(offset: 0xC800, first: word, second: endpoint)))
        try check(!other.offerBuffer(memory) && !other.hasReply)
    }
    try check(smc.send(.init(offset: 0xC800, first: 0x80017, second: 32)))
    try check(!smc.offerBuffer(disjoint) && !smc.hasReply)
    try check(smc.offerBuffer(memory) && smc.hasReply && !smc.offerBuffer(memory))
    try check(smc.readReplyStatus().map { $0 & 0x20000 } == 0)
    try check(smc.receive(.init(offset: 0x4810, first: nil, second: nil)) == nil)
    try check(smc.receive(.init(offset: 0x4890, first: 1, second: 32)) == nil && smc.hasReply)
    try check(smc.receive(pop) == .init(endpoint: 32, data: 0x8_0155_0000))
    try check(!smc.signal(ipa: signal + 4, value: 1) && !smc.signal(ipa: signal, value: 0))
    try check(!smc.signal(ipa: signal, value: 3) && smc.signal(ipa: signal, value: 1))
    try check(!smc.signal(ipa: signal, value: 1) && smc.notification == 1)
    try check(smc.readReplyStatus().map { $0 & 0x20000 } == 0x20000 && !smc.hasReply && smc.receive(pop) == nil)
    for _ in 2 ..< 1024 { try check(smc.readReplyStatus() != nil) }
    try check(smc.readReplyStatus() == nil && smc.replyReads == 1024)
    try check(!smc.offerBuffer(memory) && smc.requests.count == 1)
    try testSMCDisplayWrite(board, memory)
}

private func testSMCDisplayWrite(_ board: VPhoneD16Board, _ memory: VPhoneDCPServiceMemory) throws {
    let pop = VPhoneASCFIFOTrace.Pair(offset: 0x4890, first: nil, second: nil)
    let command: UInt64 = 0x6750_3133_0004_0011
    var smc = try VPhoneDCPSMC(board.devices["smc"])
    let signal = smc.window.base + 0x30000
    var page = Data(count: VPhoneDeviceRAM.pageSize)
    page.putLE(UInt32(0x0080_0000), at: 0)
    try check(smc.send(.init(offset: 0xc800, first: 0x80017, second: 32)))
    try check(smc.offerBuffer(memory) && smc.receive(pop)?.data == memory.smcBase)
    var early = smc
    try check(early.send(.init(offset: 0xc800, first: command, second: 32)))
    try page.withUnsafeBytes { try check(!early.offerGP13($0, response: .zero)) }
    try check(smc.signal(ipa: signal, value: 0x80))
    for (word, ep): (UInt64, UInt64) in [(command, 33), (command ^ 1, 32), (command ^ 0x1000, 32),
                                        (command ^ 0x10000, 32), (command ^ 1 << 32, 32)] {
        var other = smc
        try check(other.send(.init(offset: 0xc800, first: word, second: ep)))
        try page.withUnsafeBytes { try check(!other.offerGP13($0, response: .zero)) }
        try check(!other.hasReply && other.gp13 == nil)
    }
    try check(smc.send(.init(offset: 0xc800, first: command, second: 32)))
    try page.dropLast().withUnsafeBytes { try check(!smc.offerGP13($0, response: .zero)) }
    var wrong = page
    wrong[0] = 1
    try wrong.withUnsafeBytes { try check(!smc.offerGP13($0, response: .zero)) }
    try check(!smc.hasReply && smc.gp13 == nil)
    for response: VPhoneDCPSMC.Response in [.observe, .zero, .one] {
        var peer = smc
        try page.withUnsafeBytes { try check(peer.offerGP13($0, response: response) == (response != .observe)) }
        try check(peer.gp13?.value == 0x0080_0000 && peer.gp13?.notification == nil)
        try check(!peer.signal(ipa: signal, value: 0x80))
        try page.withUnsafeBytes { try check(!peer.offerGP13($0, response: .zero)) }
        if response == .observe {
            try check(!peer.hasReply && peer.receive(pop) == nil && peer.gp13?.status == nil)
            continue
        }
        let result: UInt64 = response == .zero ? 0 : 1
        try check(peer.hasReply && peer.receive(pop) == .init(endpoint: 32, data: result))
        try check(peer.gp13?.status == result && peer.gp13?.consumed == true)
        var payload = page
        payload.putLE(UInt32(0x0300_0002), at: 0)
        let gp12 = VPhoneASCFIFOTrace.Pair(offset: 0xc800, first: 0x6750_3132_0004_0011, second: 32)
        var premature = peer
        try check(premature.send(gp12))
        try payload.withUnsafeBytes { try check(!premature.offerGP12($0, response: .zero)) }
        try check(premature.gp12 == nil)
        try check(!peer.signal(ipa: signal, value: 1) && peer.signal(ipa: signal, value: 0x80))
        try check(!peer.signal(ipa: signal, value: 0x80) && peer.gp13?.notification == 0x80)
        try check(peer.received?.data == memory.smcBase && peer.notification == 0x80 && !peer.hasReply)
        var invalid = peer
        try check(invalid.send(.init(offset: 0xc800, first: command, second: 32)))
        try payload.withUnsafeBytes { try check(!invalid.offerGP12($0, response: .one)) }
        try check(invalid.gp12 == nil && !invalid.hasReply)
        try check(peer.send(gp12))
        try page.withUnsafeBytes { try check(!peer.offerGP12($0, response: .zero)) }
        try payload.dropLast().withUnsafeBytes { try check(!peer.offerGP12($0, response: .zero)) }
        try check(peer.gp12 == nil && !peer.hasReply)
        if result != 0 {
            try payload.withUnsafeBytes { try check(!peer.offerGP12($0, response: .zero)) }
            try check(peer.gp12 == nil)
            continue
        }
        for next: VPhoneDCPSMC.Response in [.observe, .zero, .one] {
            var trial = peer
            try payload.withUnsafeBytes { try check(trial.offerGP12($0, response: next) == (next != .observe)) }
            try check(trial.gp12?.value == 0x0300_0002 && trial.gp12?.consumed == false)
            try check(!trial.signal(ipa: signal, value: 0x80) && trial.gp12?.notification == nil)
            try payload.withUnsafeBytes { try check(!trial.offerGP12($0, response: .one)) }
            if next == .observe {
                try check(!trial.hasReply && trial.gp12?.status == nil)
                continue
            }
            let status: UInt64 = next == .zero ? 0 : 1
            try check(trial.receive(pop) == .init(endpoint: 32, data: status))
            try check(trial.gp12?.status == status && trial.gp12?.consumed == true && !trial.hasReply)
            try check(!trial.signal(ipa: signal, value: 1) && trial.signal(ipa: signal, value: 0x80))
            try check(!trial.signal(ipa: signal, value: 0x80) && trial.gp12?.notification == 0x80)
            try check(trial.gp13?.notification == 0x80 && trial.gp13?.status == 0 && trial.requests.count == 3)
            var update = page
            update.putLE(UInt32(0x0080_0001), at: 0)
            try check(trial.send(.init(offset: 0xc800, first: command, second: 32)))
            try page.withUnsafeBytes { try check(!trial.offerNextGP13($0, response: .zero)) }
            try check(trial.nextGP13 == nil)
            if next == .one {
                try update.withUnsafeBytes { try check(!trial.offerNextGP13($0, response: .zero)) }
                try check(trial.nextGP13 == nil)
                continue
            }
            for reply: VPhoneDCPSMC.Response in [.observe, .zero, .one] {
                var last = trial
                try update.withUnsafeBytes { try check(last.offerNextGP13($0, response: reply) == (reply != .observe)) }
                try check(last.nextGP13?.value == 0x0080_0001 && last.gp13?.value == 0x0080_0000)
                try check(!last.signal(ipa: signal, value: 0x80))
                try update.withUnsafeBytes { try check(!last.offerNextGP13($0, response: .zero)) }
                if reply == .observe {
                    try check(last.nextGP13?.status == nil && !last.hasReply)
                    continue
                }
                try check(last.receive(pop)?.data == (reply == .zero ? 0 : 1) && last.nextGP13?.consumed == true)
                try testSMCSleep(last, ready: false)
                try check(last.signal(ipa: signal, value: 0x80) && !last.signal(ipa: signal, value: 0x80))
                try check(last.nextGP13?.notification == 0x80 && last.gp12?.notification == 0x80)
                try testSMCSleep(last, ready: reply == .zero)
            }
        }
    }
}

private func testSMCSleep(_ start: VPhoneDCPSMC, ready: Bool) throws {
    let pop = VPhoneASCFIFOTrace.Pair(offset: 0x4890, first: nil, second: nil)
    let signal = start.window.base + 0x30000
    let gp13: UInt64 = 0x6750_3133_0004_0011
    let gp12: UInt64 = 0x6750_3132_0004_0011
    var down = Data(count: VPhoneDeviceRAM.pageSize)
    down.putLE(UInt32(0x0080_0000), at: 0)
    var reset = down
    reset.putLE(UInt32(0x0300_0001), at: 0)

    for (command, ep): (UInt64, UInt64) in [(gp13, 33), (gp13 ^ 1, 32), (gp13 ^ 0x1000, 32), (gp12, 32)] {
        var wrong = start
        try check(wrong.send(.init(offset: 0xc800, first: command, second: ep)))
        try down.withUnsafeBytes { try check(!wrong.offerSleepGP13($0, response: .zero)) }
        try reset.withUnsafeBytes { try check(!wrong.offerSleepGP12($0, response: .zero)) }
        try check(wrong.sleepGP13 == nil && wrong.sleepGP12 == nil && !wrong.hasReply)
    }
    var queued = start
    try check(queued.send(.init(offset: 0xc800, first: gp13, second: 32)))
    try reset.withUnsafeBytes { try check(!queued.offerSleepGP13($0, response: .zero)) }
    try down.dropLast().withUnsafeBytes { try check(!queued.offerSleepGP13($0, response: .zero)) }
    try check(queued.sleepGP13 == nil && !queued.hasReply)
    if !ready {
        try down.withUnsafeBytes { try check(!queued.offerSleepGP13($0, response: .zero)) }
        try check(queued.sleepGP13 == nil && !queued.hasReply)
        return
    }
    for response: VPhoneDCPSMC.Response in [.observe, .zero, .one] {
        var peer = queued
        try down.withUnsafeBytes { try check(peer.offerSleepGP13($0, response: response) == (response != .observe)) }
        try down.withUnsafeBytes { try check(!peer.offerSleepGP13($0, response: .zero)) }
        try check(peer.sleepGP13?.value == 0x0080_0000 && peer.sleepGP13?.consumed == false)
        try check(!peer.signal(ipa: signal, value: 0x80))
        if response == .observe {
            try check(peer.receive(pop) == nil && peer.sleepGP13?.status == nil)
            continue
        }
        let status: UInt64 = response == .zero ? 0 : 1
        try check(peer.receive(pop) == .init(endpoint: 32, data: status))
        try check(peer.sleepGP13?.status == status && peer.sleepGP13?.consumed == true && !peer.hasReply)
        var early = peer
        try check(early.send(.init(offset: 0xc800, first: gp12, second: 32)))
        try reset.withUnsafeBytes { try check(!early.offerSleepGP12($0, response: .observe)) }
        try check(early.sleepGP12 == nil)
        try check(!peer.signal(ipa: signal, value: 1) && peer.signal(ipa: signal, value: 0x80))
        try check(!peer.signal(ipa: signal, value: 0x80) && peer.sleepGP13?.notification == 0x80)
        for (word, ep): (UInt64, UInt64) in [(gp12, 33), (gp12 ^ 0x10000, 32), (gp12 ^ 0x1000, 32), (gp13, 32)] {
            var wrong = peer
            try check(wrong.send(.init(offset: 0xc800, first: word, second: ep)))
            try reset.withUnsafeBytes { try check(!wrong.offerSleepGP12($0, response: .observe)) }
            try check(wrong.sleepGP12 == nil && !wrong.hasReply)
        }
        try check(peer.send(.init(offset: 0xc800, first: gp12, second: 32)))
        try down.withUnsafeBytes { try check(!peer.offerSleepGP12($0, response: .zero)) }
        try reset.dropLast().withUnsafeBytes { try check(!peer.offerSleepGP12($0, response: .one)) }
        try check(peer.sleepGP12 == nil && !peer.hasReply)
        for reply: VPhoneDCPSMC.Response in [.observe, .zero, .one] {
            var trial = peer
            let active = status == 0 && reply != .observe
            try reset.withUnsafeBytes { try check(trial.offerSleepGP12($0, response: reply) == active) }
            try check(!trial.signal(ipa: signal, value: 0x80))
            if reply != .observe && !active {
                try check(trial.sleepGP12 == nil && !trial.hasReply)
                continue
            }
            try check(trial.sleepGP12?.value == 0x0300_0001 && trial.sleepGP12?.consumed == false)
            try reset.withUnsafeBytes { try check(!trial.offerSleepGP12($0, response: .one)) }
            if !active {
                try check(trial.receive(pop) == nil && trial.sleepGP12?.status == nil)
                continue
            }
            let code: UInt64 = reply == .zero ? 0 : 1
            try check(trial.receive(pop) == .init(endpoint: 32, data: code))
            try check(trial.sleepGP12?.status == code && trial.sleepGP12?.consumed == true && !trial.hasReply)
            try testSMCWake(trial, ready: false)
            try check(!trial.signal(ipa: signal, value: 1) && trial.signal(ipa: signal, value: 0x80))
            try check(!trial.signal(ipa: signal, value: 0x80) && trial.sleepGP12?.notification == 0x80)
            try check(trial.requests.count == 6 && trial.gp12?.value == 0x0300_0002 && trial.gp12?.status == 0)
            try check(trial.nextGP13?.value == 0x0080_0001 && trial.nextGP13?.notification == 0x80)
            try testSMCWake(trial, ready: code == 0)
        }
    }
}

private func testSMCWake(_ start: VPhoneDCPSMC, ready: Bool) throws {
    let pop = VPhoneASCFIFOTrace.Pair(offset: 0x4890, first: nil, second: nil)
    let signal = start.window.base + 0x30000
    let command: UInt64 = 0x6750_3133_0004_0011
    let request = VPhoneASCFIFOTrace.Pair(offset: 0xC800, first: command, second: 32)
    var page = Data(count: VPhoneDeviceRAM.pageSize)
    page.putLE(UInt32(0x0080_0000), at: 0)
    var queued = start
    try check(queued.send(request))
    if !ready {
        try page.withUnsafeBytes { try check(!queued.offerWakeGP13($0, response: .zero)) }
        try check(queued.wakeGP13 == nil && !queued.hasReply)
        return
    }
    for (word, endpoint): (UInt64, UInt64) in [(command, 33), (command ^ 1, 32), (command ^ 0x10000, 32),
                                               (0x6750_3132_0004_0011, 32)] {
        var wrong = start
        try check(wrong.send(.init(offset: 0xC800, first: word, second: endpoint)))
        try page.withUnsafeBytes { try check(!wrong.offerWakeGP13($0, response: .zero)) }
        try check(!wrong.hasReply && wrong.wakeGP13 == nil)
    }
    var duplicate = queued
    try check(duplicate.send(request))
    try page.withUnsafeBytes { try check(!duplicate.offerWakeGP13($0, response: .zero)) }
    var wrong = page
    wrong[0] ^= 1
    try wrong.withUnsafeBytes { try check(!queued.offerWakeGP13($0, response: .zero)) }
    try page.dropLast().withUnsafeBytes { try check(!queued.offerWakeGP13($0, response: .zero)) }
    try check(queued.wakeGP13 == nil && !queued.hasReply)
    for response: VPhoneDCPSMC.Response in [.observe, .zero, .one] {
        var peer = queued
        try page.withUnsafeBytes { try check(peer.offerWakeGP13($0, response: response) == (response != .observe)) }
        try check(peer.requests.count == 7 && peer.wakeGP13?.value == 0x0080_0000)
        try check(peer.wakeGP13?.consumed == false && !peer.signal(ipa: signal, value: 0x80))
        try page.withUnsafeBytes { try check(!peer.offerWakeGP13($0, response: .zero)) }
        if response == .observe {
            try check(peer.wakeGP13?.status == nil && peer.receive(pop) == nil)
            continue
        }
        let code: UInt64 = response == .zero ? 0 : 1
        try check(peer.receive(pop) == .init(endpoint: 32, data: code) && peer.receive(pop) == nil)
        try check(peer.wakeGP13?.consumed == true && peer.wakeGP13?.status == code && !peer.hasReply)
        try testSMCWakeMode(peer, ready: false)
        try check(!peer.signal(ipa: signal, value: 1) && peer.signal(ipa: signal, value: 0x80))
        try check(peer.wakeGP13?.notification == 0x80 && !peer.signal(ipa: signal, value: 0x80))
        try check(peer.sleepGP12?.notification == 0x80 && peer.gp13?.value == 0x0080_0000)
        try testSMCWakeMode(peer, ready: code == 0)
    }
}

private func testSMCWakeMode(_ start: VPhoneDCPSMC, ready: Bool, next: Bool = false) throws {
    let command: UInt64 = next ? 0x6750_3133_0004_0011 : 0x6750_3132_0004_0011
    let value: UInt32 = next ? 0x0080_0001 : 0x0300_0002
    func key(_ peer: VPhoneDCPSMC) -> VPhoneDCPSMC.DisplayWrite? {
        next ? peer.wakeNextGP13 : peer.wakeGP12
    }
    func offer(_ peer: inout VPhoneDCPSMC, _ page: UnsafeRawBufferPointer, _ response: VPhoneDCPSMC.Response) -> Bool {
        next ? peer.offerWakeNextGP13(page, response: response) : peer.offerWakeGP12(page, response: response)
    }
    let pop = VPhoneASCFIFOTrace.Pair(offset: 0x4890, first: nil, second: nil)
    let signal = start.window.base + 0x30000
    let request = VPhoneASCFIFOTrace.Pair(offset: 0xC800, first: command, second: 32)
    var page = Data(count: VPhoneDeviceRAM.pageSize)
    page.putLE(value, at: 0)
    var queued = start
    try check(queued.send(request))
    if !ready {
        try page.withUnsafeBytes { try check(!offer(&queued, $0, .zero)) }
        try check(key(queued) == nil && !queued.hasReply)
        return
    }
    for (word, endpoint): (UInt64, UInt64) in [(command, 33), (command ^ 1, 32), (command ^ 0x10000, 32),
                                               (command ^ 0x1_0000_0000, 32)] {
        var wrong = start
        try check(wrong.send(.init(offset: 0xC800, first: word, second: endpoint)))
        try page.withUnsafeBytes { try check(!offer(&wrong, $0, .zero)) }
        try check(!wrong.hasReply && key(wrong) == nil)
    }
    var duplicate = queued
    try check(duplicate.send(request))
    try page.withUnsafeBytes { try check(!offer(&duplicate, $0, .zero)) }
    var sleep = page
    sleep[0] = next ? 0 : 1
    try sleep.withUnsafeBytes { try check(!offer(&queued, $0, .zero)) }
    try page.dropLast().withUnsafeBytes { try check(!offer(&queued, $0, .zero)) }
    try check(key(queued) == nil && !queued.hasReply)
    for response: VPhoneDCPSMC.Response in [.observe, .zero, .one] {
        var peer = queued
        try page.withUnsafeBytes { try check(offer(&peer, $0, response) == (response != .observe)) }
        try check(peer.requests.count == (next ? 9 : 8) && key(peer)?.value == value)
        try check(key(peer)?.consumed == false && !peer.signal(ipa: signal, value: 0x80))
        try page.withUnsafeBytes { try check(!offer(&peer, $0, .zero)) }
        if response == .observe {
            try check(key(peer)?.status == nil && peer.receive(pop) == nil)
            continue
        }
        let code: UInt64 = response == .zero ? 0 : 1
        try check(peer.receive(pop) == .init(endpoint: 32, data: code) && peer.receive(pop) == nil)
        try check(key(peer)?.consumed == true && key(peer)?.status == code && !peer.hasReply)
        if !next { try testSMCWakeMode(peer, ready: false, next: true) }
        try check(!peer.signal(ipa: signal, value: 1) && peer.signal(ipa: signal, value: 0x80))
        try check(key(peer)?.notification == 0x80 && !peer.signal(ipa: signal, value: 0x80))
        try check(peer.wakeGP13?.notification == 0x80 && peer.gp12?.status == 0 && peer.sleepGP12?.value == 0x0300_0001)
        if next {
            try check(peer.wakeGP12?.status == 0 && peer.wakeGP13?.value == 0x0080_0000 && peer.nextGP13?.status == 0)
        } else {
            try testSMCWakeMode(peer, ready: code == 0, next: true)
        }
    }
}

func testDCPImage(_ directory: URL) throws {
    try testDCPDisplayTransactions()
    var cpu = VPhoneIcestormTuning()
    let read = VPhoneARM64SysRegister(esr: 0x62323d27)!
    let write = VPhoneARM64SysRegister(esr: 0x62323d26)!
    try check(cpu.read(read) == 0x2030001fe0 && cpu.read(write) == nil)
    try check(!cpu.write(read, value: 55))
    try check(cpu.write(write, value: 0x2030001fe4))
    try check(cpu.read(read) == 0x2030001fe4 && VPhoneIcestormTuning().read(read) == 0x2030001fe0)
    try check(cpu.read(VPhoneARM64SysRegister(esr: 0x62303d27)!) == nil)
    try check(!cpu.write(VPhoneARM64SysRegister(esr: 0x6235bc88)!, value: 0))
    try check(cpu.read(VPhoneARM64SysRegister(esr: 0x6239bc19)!) == nil)
    let manifest = try Data(contentsOf: directory.appendingPathComponent("BuildManifest.plist"))
    let release = try VPhoneD16Firmware(manifest: manifest)
    let image = try Data(contentsOf: directory.appendingPathComponent(release.components["DCP"]!))
    try release.verify(image, component: "DCP")
    try VPhoneD16Firmware.decoded(image) { bytes in
        let original = Data(bytes)
        let dcp = try VPhoneASCPreload(member: original, tag: "dcp")
        try check(dcp.uuid == "BB7EA4DC-472B-357E-96BB-7B67062E7DA6")
        try check(dcp.runtime == "RTKit_release-3514.0.15.release")
        try check(dcp.base == 0 && dcp.entryOffset == 0 && dcp.codeBytes == 0x302000)
        try check(dcp.sections["__lcxx_override"]?.size == 36)
        try check(dcp.memory == original[0x1000...] && dcp.memory.count == 0x546000)
        let path = directory.appendingPathComponent("Firmware/all_flash/iBoot.d16.RELEASE.im4p")
        if FileManager.default.fileExists(atPath: path.path) {
            let display = try VPhoneDCPDisplayTarget(directory: directory, image: dcp)
            try check(display.tag == "dspT" && display.value == "DispTarget52" && display.initial.isEmpty)
            let start = display.offset
            try check(start >= dcp.codeBytes && display.preload.count == dcp.memory.count)
            let name = Data("DispTarget52".utf8)
            try check(display.preload[start ..< start + name.count] == name)
            try check(display.preload[start + name.count ..< start + 32].allSatisfy { $0 == 0 })
            var copy = display.preload
            copy.replaceSubrange(start ..< start + 32, with: Data(count: 32))
            try check(copy == dcp.memory)
            let heap = try VPhoneDCPHeap(image: dcp, base: 0x8_0054_8000)
            let board = try VPhoneD16Board(directory: directory)
            try testASCDisplay(board)
            try testDisplayPMGR(board)
            var unprogrammed = try VPhoneDCPPipe(board.devices["disp0"], revision: .e4)
            for step in VPhoneDCPDisplayIRQ.OffStep.allCases {
                try check(!unprogrammed.beginOffIRQ(step))
                try check(unprogrammed.offIRQ == nil && unprogrammed.currentIRQ == nil && unprogrammed.updates.isEmpty)
            }
            print("Verified D16AP display registers and both display trace limits")
            let mapper = board.dartMappers["mapper-dcp"]
            let buffers = try VPhoneDCPServiceMemory(image: dcp, heap: heap, mapper: mapper)
            try check(buffers.reportBase == 0x8_0154_8000 && buffers.reportSize == 0x4000)
            try check(buffers.syslogBase == nil && buffers.mappedSize == buffers.reportSize)
            let logs = try VPhoneDCPServiceMemory(image: dcp, heap: heap, mapper: mapper, layout: .syslog)
            try check(logs.syslogBase == 0x8_0154_C000 && logs.mappedSize == 0x8000)
            let iomfb = try VPhoneDCPServiceMemory(image: dcp, heap: heap, mapper: mapper, layout: .iomfb)
            try check(iomfb.iomfbBase == 0x8_0155_0000 && iomfb.mappedSize == 0x108000)
            let smcMemory = try VPhoneDCPServiceMemory(image: dcp, heap: heap, mapper: mapper, layout: .smc)
            try check(smcMemory.smcBase == 0x8_0155_0000 && smcMemory.mappedSize == 0xC000)
            try check(smcMemory.iomfbBase == nil && iomfb.smcBase == nil && logs.smcBase == nil)
            try testSMCInit(board, smcMemory, logs)
            let afk = try VPhoneDCPServiceMemory(image: dcp, heap: heap, mapper: mapper, layout: .afk)
            try testDCPBootLayer(board, afk)
            try check(afk.smcBase == smcMemory.smcBase && afk.afkBase == 0x8_0155_4000)
            try check(afk.mappedSize == 0x14000 && afk.iomfbBase == nil && smcMemory.afkBase == nil)
            try check(afk.reportBase + UInt64(afk.mappedSize) == afk.afkBase! + 32768)
            try testASCIOPMailbox(afk)
            try rejects { _ = try VPhoneDCPServiceMemory(image: dcp, heap: nil, mapper: mapper) }
            try rejects { _ = try VPhoneDCPServiceMemory(image: dcp, heap: heap, mapper: nil) }
            if let mapper {
                let short = VPhoneDARTMapper(controller: mapper.controller, stream: mapper.stream,
                                             streamCount: mapper.streamCount, base: mapper.base,
                                             size: buffers.reportBase - mapper.base + 0x3FFF)
                try rejects { _ = try VPhoneDCPServiceMemory(image: dcp, heap: heap, mapper: short) }
                let truncated = VPhoneDARTMapper(controller: mapper.controller, stream: mapper.stream,
                                                 streamCount: mapper.streamCount, base: mapper.base,
                                                 size: afk.afkBase! - mapper.base + 32767)
                try rejects { _ = try VPhoneDCPServiceMemory(image: dcp, heap: heap, mapper: truncated, layout: .afk) }
            }
            try testASCIOPMailbox(logs)
            try testASCIOPMailbox(iomfb)
            try check(heap.size == 16 << 20 && heap.initial == 0 && heap.offset >= dcp.codeBytes)
            copy = display.preload
            try heap.install(in: &copy)
            try check(copy.u64(heap.offset) == heap.base)
            try rejects { try heap.install(in: &copy) }
            copy.putLE(UInt64(0), at: heap.offset)
            try check(copy == display.preload)
            for bad: UInt64 in [0, 0x8_0054_8001, 0x8_0054_4000, .max - 0x3FFF] {
                try rejects { _ = try VPhoneDCPHeap(image: dcp, base: bad) }
            }
            print("Verified additional DCP heap length and isolated RHB1 data change")
            var wrong = try Data(contentsOf: path)
            wrong[0] ^= 1
            try rejects { try release.verify(wrong, component: "iBoot") }
            print("Verified D16AP display target and unchanged DCP bytes outside dspT")
        }
        let anchor = Data("dcp/iop-dcp-nub\0DispTarget52\0".utf8)
        try check(try VPhoneDCPDisplayTarget.name(in: anchor) == "DispTarget52")
        for bad in [Data(anchor.dropLast()), anchor + anchor, Data("DispTarget52\0".utf8),
                    Data("dcp/iop-dcp-nub\0DispTargetNone\0".utf8)] {
            try rejects { _ = try VPhoneDCPDisplayTarget.name(in: bad) }
        }
        try check(dcp.mapping.executableBytes == 0x300000 && dcp.mapping.mappedBytes == 0x548000)
        try check(dcp.mapping.writable == 0x304000 ..< 0x544000)
        let aligned = try VPhoneASCPreload.Mapping(text: dcp.codeBytes, count: dcp.memory.count, alignData: true)
        try check(aligned.prefix == 0x2000 && aligned.executableBytes == 0x304000)
        try check(aligned.mappedBytes == 0x548000 && aligned.writable == 0x304000 ..< 0x548000)
        let fault: UInt64 = 0x93c1804f
        let store = dcp.dataStore(offset: 0x302798, syndrome: fault)
        try check(store?.offset == 0x302798 && store?.width == 8 && store?.reg == 1)
        for offset: UInt64 in [0, 0x301ff8, 0x302001, 0x303ffc, 0x304000, 0x544000, 0x546000, .max] {
            try check(dcp.dataStore(offset: offset, syndrome: fault) == nil)
        }
        for bit in [0, 6, 7, 8, 10, 14, 15, 21, 24, 25, 26, 31, 32] {
            try check(dcp.dataStore(offset: 0x302798, syndrome: fault ^ (1 << bit)) == nil)
        }
        try check(dcp.sections["_rtk_mtab"]?.size == 1024)
        try check(dcp.sections["_rtk_page_tables"]?.size == 0xC0000)
        try check(dcp.sections["_rtk_boot"]?.offset == 0x3F0000)
        var altered = original
        altered[0x1000] ^= 1
        try rejects { _ = try VPhoneASCPreload(member: altered, tag: "dcp") }
        try rejects { _ = try VPhoneASCPreload(member: original, tag: "b000") }
        try rejects { _ = try VPhoneASCPreload(member: original.dropLast(), tag: "dcp") }
    }
    print("Verified D16AP 24A437 DCP text, data and RTKit sections")
}
