import Darwin
import Foundation

// Independently account for exact ends and records that restart at zero.
private func advance(_ sizes: [Int], _ cursor: inout Int, _ wraps: inout Int) {
    for size in sizes {
        let old = cursor
        cursor = old + size > 16192 ? size : (old + size) % 16192
        if cursor < old { wraps += 1 }
    }
}

private func testLinkBuffers() throws {
    func capacity(_ fd: Int32, _ option: Int32) throws -> Int32 {
        var bytes: Int32 = 0
        var length = socklen_t(MemoryLayout<Int32>.size)
        try check(getsockopt(fd, SOL_SOCKET, option, &bytes, &length) == 0)
        return bytes
    }
    // A separate pair measures the limits accepted by this host.
    var probe: [Int32] = [-1, -1]
    try check(socketpair(AF_UNIX, SOCK_STREAM, 0, &probe) == 0)
    defer { for fd in probe { Darwin.close(fd) } }
    let (ap, remote) = try VPhoneDCPLiveLink.pair()
    defer { try? ap.close(); try? remote.close() }
    for option in [SO_SNDBUF, SO_RCVBUF] {
        var target: Int32 = 512 * 1024
        let original = try capacity(probe[1], option)
        if original < target {
            _ = setsockopt(probe[1], SOL_SOCKET, option, &target, socklen_t(MemoryLayout<Int32>.size))
        }
        let expected = try capacity(probe[1], option)
        let actual = try capacity(remote.fileDescriptor, option)
        try check(actual >= max(original, expected), "DCP socket option \(option) got \(actual) bytes, expected \(expected)")
    }
}

func testDCPLiveLink() throws {
    try testLinkBuffers()
    let surface = VPhoneFrameSurface(address: 0x9_0001_0000, width: 16, height: 3, stride: 64)
    let pixels = Data((0 ..< 192).map(UInt8.init))
    func pair(_ length: VPhoneDCPAFK.Series = .cycle) throws -> (VPhoneDCPLiveLink, VPhoneDCPLiveLink) {
        let (ap, remote) = try VPhoneDCPLiveLink.pair(series: length)
        return (ap, try VPhoneDCPLiveLink(remote, series: length))
    }
    // D16AP iBoot ring positions after SET_MODE. Advance each aligned
    // record independently, including exact-end and repeated headers.
    var tx = 640, rx = 704, txWraps = 0, rxWraps = 0
    var previous: VPhoneDCPLiveLink.Reply?
    for id in 1 ... 1024 {
        advance([128, 320, 128], &tx, &txWraps)
        advance([128, 64, 64], &rx, &rxWraps)
        func reply(_ sequence: Int, _ write: Int, _ read: Int, _ sent: Int, _ received: Int) -> VPhoneDCPLiveLink.Reply {
            .init(id: id, sequence: sequence, writes: id == 1 ? 35 : 34, first: surface.address, second: surface.address,
                  endResult: 0, txWraps: sent, rxWraps: received, txCursor: write, rxCursor: read)
        }
        let sequence = 5 + id * 3
        let result = reply(sequence, tx, rx, txWraps, rxWraps)
        try check(result.follows(previous))
        if id >= 2 {
            // POWER_OFF gets a shorter reply than GET_HPD.
            var px = tx, py = rx, ps = txWraps, pr = rxWraps
            advance([128, 128], &px, &ps)
            advance([64, 128], &py, &pr)
            let off = VPhoneDCPLiveLink.PowerOff(sequence: sequence + 2, txCursor: px, rxCursor: py,
                                                  txWraps: ps, rxWraps: pr, offResult: 0, sleepTicks: 1,
                                                  hpd: .init(result: 0, connected: false, timingCount: 0, colorCount: 0))
            try check(off.follows(result))
            if [2, 3, 4, 60, 83, 250, 1024].contains(id) {
                let (ap, dcp) = try pair(VPhoneDCPAFK.Series(rawValue: id)!)
                try dcp.sendPowerOff(off)
                try check(try ap.receivePowerOff(after: result) == off)
                var twoEvents = off
                twoEvents.sleepTicks = 2
                try dcp.sendPowerOff(twoEvents)
                try check(try ap.receivePowerOff(after: result) == twoEvents)
                for index in 0 ... 11 {
                    var bad = off
                    switch index {
                    case 0: bad.sequence -= 1
                    case 1: bad.txCursor -= 64
                    case 2: bad.rxCursor += 64
                    case 3: bad.txWraps ^= 1
                    case 4: bad.rxWraps ^= 1
                    case 5: bad.offResult = .max
                    case 6: bad.hpd = .init(result: 1, connected: false, timingCount: 0, colorCount: 0)
                    case 7: bad.hpd = .init(result: 0, connected: true, timingCount: 0, colorCount: 0)
                    case 8: bad.hpd = .init(result: 0, connected: false, timingCount: 1, colorCount: 0)
                    case 9: bad.sleepTicks = 0
                    case 10: bad.sleepTicks = 3
                    default: bad.hpd = .init(result: 0, connected: false, timingCount: 0, colorCount: 1)
                    }
                    try dcp.sendPowerOff(bad)
                    try rejects { _ = try ap.receivePowerOff(after: result) }
                }
                let (other, sender) = try pair(VPhoneDCPAFK.Series(rawValue: id == 2 ? 3 : 2)!)
                try sender.sendPowerOff(off)
                try rejects { _ = try other.receivePowerOff(after: result) }
                try check(!off.follows(reply(.max, tx, rx, txWraps, rxWraps)))
                try check(!off.follows(reply(sequence, tx, rx, txWraps, .max)))
            }

            // Three optional list queries follow the last SWAP_END.
            var x = tx, y = rx, sent = txWraps, received = rxWraps
            advance([128, 128, 128], &x, &sent)
            advance([128, 128, 128], &y, &received)
            let timing = VPhoneDCPAFK.Timing(valid: 1, width: 1080, height: 2340, fpsRaw: 60 << 16, word4: 0, word5: 0)
            let final = VPhoneDCPLiveLink.Modes(sequence: sequence + 3, txCursor: x, rxCursor: y,
                                                txWraps: sent, rxWraps: received,
                                                hpd: .init(result: 0, connected: true, timingCount: 1, colorCount: 1),
                                                timing: timing,
                                                color: .init(valid: 1, colorimetry: 1, eotf: 1, encoding: 2, bpp: 32, word5: .max))
            try check(final.follows(result, timing: timing))
            // Keep the actual shutdown checkpoint. The wake status uses
            // one RX block, unlike the three following list responses.
            advance([128, 128, 128, 128], &px, &ps)
            advance([64, 128, 128, 128], &py, &pr)
            let high: UInt32 = (id == 5 || id == 6) ? 0x4100_0000 : 0
            let header = high | (UInt32((sequence + 4) & 255) << 8) | 2
            let modes = VPhoneDCPLiveLink.Modes(sequence: sequence + 6, txCursor: px, rxCursor: py,
                                                txWraps: ps, rxWraps: pr, hpd: final.hpd,
                                                timing: .init(valid: 1, width: 1080, height: 2340, fpsRaw: 60 << 16,
                                                              word4: high == 0 ? 0x531698 : 0x38, word5: 0),
                                                color: .init(valid: 1, colorimetry: 1, eotf: 1, encoding: 2, bpp: 32, word5: 0))
            let wake = VPhoneDCPLiveLink.Wake(result: 0, hpdHeader: header, initialColor: final.color, modes: modes)
            try check(wake.follows(result, off: off, timing: timing))
            if id == 2 {
                try testLiveRedraw(result, off, wake, timing, surface, pixels)
            }
            if [2, 5, 6, 58, 59, 82, 122, 185, 186, 249, 253, 1024].contains(id) {
                let (ap, dcp) = try pair(VPhoneDCPAFK.Series(rawValue: id)!)
                try dcp.sendPowerOff(off)
                try dcp.sendWake(wake)
                let checkpoint = try ap.receivePowerOff(after: result)
                try check(checkpoint == off && (try ap.receiveWake(after: result, off: checkpoint, timing: timing)) == wake)
                for index in 0 ... 19 {
                    var bad = wake, prior = off
                    switch index {
                    case 0: bad.result = 1
                    case 1: bad.hpdHeader ^= 0x100
                    case 2: bad.hpdHeader ^= 0x8000_0000
                    case 3: bad.modes.sequence -= 1
                    case 4: bad.modes.txCursor ^= 64
                    case 5: bad.modes.rxCursor ^= 64
                    case 6: bad.modes.txWraps ^= 1
                    case 7: bad.modes.rxWraps ^= 1
                    case 8: bad.modes.hpd = off.hpd
                    case 9: bad.modes.hpd = .init(result: 0, connected: true, timingCount: 2, colorCount: 1)
                    case 10: bad.modes.timing = .init(valid: 0, width: 1080, height: 2340, fpsRaw: 60 << 16, word4: 9, word5: 0)
                    case 11: bad.modes.timing = .init(valid: 1, width: 1081, height: 2340, fpsRaw: 60 << 16, word4: 9, word5: 0)
                    case 12: bad.modes.timing = .init(valid: 1, width: 1080, height: 2340, fpsRaw: 30 << 16, word4: 9, word5: 0)
                    case 13: bad.modes.color = .init(valid: 1, colorimetry: 1, eotf: 1, encoding: 2, bpp: 24, word5: 0)
                    case 14: bad.initialColor = .init(valid: 1, colorimetry: 1, eotf: 2, encoding: 2, bpp: 32, word5: 0)
                    case 15: prior.sequence = .max
                    case 16: prior.rxCursor ^= 64
                    case 17: prior.txWraps = .max
                    case 18: prior.hpd = final.hpd
                    default: prior.offResult = .max
                    }
                    try dcp.sendWake(bad)
                    try rejects { _ = try ap.receiveWake(after: result, off: prior, timing: timing) }
                }
                try dcp.sendWake(wake)
                try rejects { _ = try ap.receiveModes(after: result, timing: timing) }
                try dcp.sendWake(wake)
                try rejects { _ = try ap.receivePowerOff(after: result) }
                try dcp.sendModes(final)
                try rejects { _ = try ap.receiveWake(after: result, off: off, timing: timing) }
                try dcp.sendPowerOff(off)
                try rejects { _ = try ap.receiveWake(after: result, off: off, timing: timing) }
                let (other, sender) = try pair(VPhoneDCPAFK.Series(rawValue: id == 2 ? 3 : 2)!)
                try sender.sendWake(wake)
                try rejects { _ = try other.receiveWake(after: result, off: off, timing: timing) }
            }
            if [2, 59, 60, 83, 168, 254, 1024].contains(id) {
                let (ap, dcp) = try pair(VPhoneDCPAFK.Series(rawValue: id)!)
                try dcp.sendModes(final)
                try check(try ap.receiveModes(after: result, timing: timing) == final)
                try dcp.sendModes(final)
                try rejects { _ = try ap.receivePowerOff(after: result) }
                try dcp.sendPowerOff(off)
                try rejects { _ = try ap.receiveModes(after: result, timing: timing) }
                for index in 0 ... 9 {
                    var bad = final
                    switch index {
                    case 0: bad.sequence -= 1
                    case 1: bad.txCursor = tx
                    case 2: bad.rxCursor = rx
                    case 3: bad.txWraps ^= 1
                    case 4: bad.rxWraps ^= 1
                    case 5: bad.hpd = .init(result: 1, connected: true, timingCount: 1, colorCount: 1)
                    case 6: bad.hpd = .init(result: 0, connected: false, timingCount: 1, colorCount: 1)
                    case 7: bad.hpd = .init(result: 0, connected: true, timingCount: 2, colorCount: 1)
                    case 8: bad.timing = .init(valid: 1, width: 1080, height: 2340, fpsRaw: 60 << 16, word4: 1, word5: 0)
                    default: bad.color = .init(valid: 1, colorimetry: 1, eotf: 1, encoding: 2, bpp: 24, word5: .max)
                    }
                    try dcp.sendModes(bad)
                    try rejects { _ = try ap.receiveModes(after: result, timing: timing) }
                }
                let (other, peer) = try pair(id == 2 ? .cycle : VPhoneDCPAFK.Series(rawValue: 2)!)
                try peer.sendModes(final)
                try rejects { _ = try other.receiveModes(after: result, timing: timing) }
            }
        }
        // An aligned cursor may still point into an earlier or later record.
        for displacement in [-64, 64] {
            try check(!reply(sequence, tx + displacement, rx, txWraps, rxWraps).follows(previous))
            try check(!reply(sequence, tx, rx + displacement, txWraps, rxWraps).follows(previous))
        }
        if [1, 2, 3, 8, 27, 56, 61, 84, 124, 187, 251, 260, 1024].contains(id) {
            let series = VPhoneDCPAFK.Series(rawValue: max(id, 2))!
            let (ap, dcp) = try pair(series)
            try rejects { try ap.sendFrame(series.rawValue + 1, surface, pixels) }
            try ap.sendFrame(id, surface, pixels)
            try check(try dcp.receiveFrame(id, surface) == pixels)
            try dcp.sendReply(result, pixels)
            try check(try ap.receiveReply(id, surface, pixels, after: previous) == result)
            var invalid = [reply(sequence, tx + 64, rx, txWraps, rxWraps),
                           reply(sequence, tx, rx - 64, txWraps, rxWraps),
                           reply(sequence, tx + 1, rx, txWraps, rxWraps),
                           reply(sequence, tx, VPhoneDCPAFK.bufferSize, txWraps, rxWraps),
                           reply(sequence, tx, rx, txWraps ^ 1, rxWraps),
                           reply(sequence, tx, rx, txWraps, rxWraps ^ 1)]
            if let prior = previous {
                invalid.append(reply(sequence, prior.txCursor, rx, txWraps, rxWraps))
                invalid.append(reply(sequence, tx, prior.rxCursor, txWraps, rxWraps))
                try check(!result.follows(nil) && !result.follows(result))
            }
            if id >= 84 { invalid.append(reply(sequence & 255, tx, rx, txWraps, rxWraps)) }
            for bad in invalid {
                let (source, destination) = try pair(series)
                try source.sendReply(bad, pixels)
                try rejects { _ = try destination.receiveReply(id, surface, pixels, after: previous) }
            }
        }
        previous = result
    }
    try check(tx == 9792 && rx == 4608 && txWraps == 36 && rxWraps == 16)
    // The intervening HPD and mode lists add 384 bytes on each ring.
    // Only the third reply in the resume experiment carries them.
    let timing = VPhoneDCPAFK.Timing(valid: 1, width: 1080, height: 2340, fpsRaw: 60 << 16, word4: 0, word5: 0)
    let modes = VPhoneDCPLiveLink.Modes(sequence: 14, txCursor: 2176, rxCursor: 1600, txWraps: 0, rxWraps: 0,
                                         hpd: .init(result: 0, connected: true, timingCount: 1, colorCount: 1),
                                         timing: timing,
                                         color: .init(valid: 1, colorimetry: 1, eotf: 1, encoding: 2, bpp: 32, word5: .max))
    func swap(_ id: Int, _ sequence: Int, _ x: Int, _ y: Int, _ probe: VPhoneDCPLiveLink.Modes? = nil) -> VPhoneDCPLiveLink.Reply {
        .init(id: id, sequence: sequence, writes: 34, first: surface.address, second: surface.address,
              endResult: 0, txWraps: 0, rxWraps: 0, txCursor: x, rxCursor: y, pairModes: probe)
    }
    let second = swap(2, 11, 1792, 1216)
    let third = swap(3, 17, 2752, 1856, modes)
    let fourth = swap(4, 20, 3328, 2112)
    func receive(_ reply: VPhoneDCPLiveLink.Reply, _ prior: VPhoneDCPLiveLink.Reply,
                 _ expected: VPhoneDCPAFK.Timing?) throws -> VPhoneDCPLiveLink.Reply {
        let (receiver, sender) = try pair()
        try sender.sendReply(reply, pixels)
        return try receiver.receiveReply(reply.id, surface, pixels, after: prior, resumeTiming: expected)
    }
    try check(try receive(third, second, timing) == third)
    try check(try receive(fourth, third, timing) == fourth)
    let fifth = swap(5, 23, 3904, 2368)
    try check(try receive(fifth, fourth, timing) == fifth)
    try rejects("resume missing the third-frame mode lists") {
        _ = try receive(fourth, swap(3, 17, 2752, 1856), timing)
    }
    try rejects("resume following a plain sequence") {
        _ = try receive(fourth, swap(3, 14, 2752, 1856, modes), timing)
    }
    try rejects("resume following repeated mode lists") {
        _ = try receive(fifth, swap(4, 20, 3328, 2112, modes), timing)
    }
    try rejects("plain stream following a resumed sequence") {
        _ = try receive(swap(5, 20, 3904, 2368), fourth, nil)
    }
    for variant in 0 ... 2 {
        let prior = VPhoneDCPLiveLink.Reply(id: 4, sequence: 20, writes: variant == 0 ? 35 : 34,
                                           first: surface.address, second: variant == 1 ? 0 : surface.address,
                                           endResult: variant == 2 ? 1 : 0, txWraps: 0, rxWraps: 0,
                                           txCursor: 3328, rxCursor: 2112)
        try rejects("resume following an incomplete plane or failed swap") { _ = try receive(fifth, prior, timing) }
    }
    let (reader, writer) = try pair(VPhoneDCPAFK.Series(rawValue: 3)!)
    var last = modes
    last.sequence = 20
    last.txCursor = 3136
    last.rxCursor = 2240
    try writer.sendModes(last)
    try check(try reader.receiveModes(after: third, timing: timing, matching: .pair(modes)) == last)
    last.color = .init(valid: 1, colorimetry: 1, eotf: 1, encoding: 2, bpp: 32, word5: 0)
    try writer.sendModes(last)
    try rejects { _ = try reader.receiveModes(after: third, timing: timing, matching: .pair(modes)) }
    try rejects { _ = try receive(third, second, nil) }
    try rejects { _ = try receive(fourth, third, nil) }
    try rejects { _ = try receive(swap(4, 20, 3328, 2112, modes), third, timing) }
    try rejects { _ = try receive(swap(3, 17, 2752, 1856), second, timing) }
    try rejects { _ = try receive(swap(3, 14, 2752, 1856, modes), second, timing) }
    try rejects { _ = try receive(swap(3, 17, 2368, 1472, modes), second, timing) }
    for field in 0 ..< 6 {
        var bad = modes
        switch field {
        case 0: bad.sequence -= 1
        case 1: bad.txCursor += 64
        case 2: bad.rxCursor -= 64
        case 3: bad.txWraps += 1
        case 4: bad.rxWraps += 1
        default: bad.timing = .init(valid: 1, width: 1080, height: 2340, fpsRaw: 30 << 16, word4: 0, word5: 0)
        }
        try rejects { _ = try receive(swap(3, 17, 2752, 1856, bad), second, timing) }
    }
    let (ap, dcp) = try pair()
    try rejects { try ap.sendFrame(0, surface, pixels) }
    try rejects { try ap.sendFrame(9, surface, pixels) }
    try rejects { try ap.sendFrame(1, surface, pixels.dropLast()) }
    var wrong = surface
    wrong.address += 0x100_0000
    for changed in [false, true] {
        let (source, destination) = try pair()
        try source.sendFrame(1, surface, pixels)
        try rejects { _ = try destination.receiveFrame(changed ? 1 : 2, changed ? wrong : surface) }
    }
    for field in 0 ... 8 {
        let (source, destination) = try pair()
        let result = VPhoneDCPLiveLink.Reply(id: field == 0 ? 2 : 1, sequence: field == 1 ? 9 : 8,
                                             writes: field == 2 ? 34 : 35, first: field == 3 ? wrong.address : surface.address,
                                             second: field == 4 ? wrong.address : surface.address, endResult: field == 5 ? 1 : 0,
                                             txWraps: field == 7 ? -1 : 0, rxWraps: field == 8 ? 1 : 0,
                                             txCursor: 1216, rxCursor: 960)
        var data = pixels
        if field == 6 { data[191] ^= 1 }
        try source.sendReply(result, data)
        try rejects { _ = try destination.receiveReply(1, surface, pixels, after: nil) }
    }
    try dcp.close()
    try rejects { _ = try ap.receiveFrame(1, surface) }
    try rejects { try ap.sendFrame(1, surface, pixels) }
    try rejects { _ = try VPhoneDCPLiveLink(FileHandle.nullDevice) }
    print("Verified local DCP frame and reply identity, both addresses, status, every byte and peer shutdown")
}

private func testLiveRedraw(_ second: VPhoneDCPLiveLink.Reply, _ off: VPhoneDCPLiveLink.PowerOff,
                            _ wake: VPhoneDCPLiveLink.Wake, _ timing: VPhoneDCPAFK.Timing,
                            _ surface: VPhoneFrameSurface, _ pixels: Data) throws {
    typealias Link = VPhoneDCPLiveLink
    let mode = Link.Redraw(powerOff: off, wake: wake, sequence: 18, txCursor: 2688, rxCursor: 1920,
                           txWraps: 0, rxWraps: 0, header: 0x6000_1202, word4: 0xF812_FDC7, word36: 0, result: 0)
    func receive(_ reply: Link.Reply, after prior: Link.Reply, _ data: Data) throws -> Link.Reply {
        let (ap, remote) = try Link.pair()
        let dcp = try Link(remote)
        try dcp.sendReply(reply, data)
        return try ap.receiveReply(reply.id, surface, pixels, after: prior, redrawTiming: timing)
    }
    func reply(_ id: Int, _ sequence: Int, _ tx: Int, _ rx: Int) -> Link.Reply {
        .init(id: id, sequence: sequence, writes: 34, first: surface.address, second: surface.address,
              endResult: 0, txWraps: 0, rxWraps: 0, txCursor: tx, rxCursor: rx,
              swapID: UInt32(id + 1), redraw: id == 3 ? mode : nil)
    }
    let third = reply(3, 21, 3264, 2176), fourth = reply(4, 24, 3840, 2432)
    try check(try receive(third, after: second, pixels) == third)
    try check(try receive(fourth, after: third, pixels) == fourth)
    let fifth = reply(5, 27, 4416, 2688)
    try check(try receive(fifth, after: fourth, pixels) == fifth)
    try testLiveRedrawModes(second, third, timing)
    try check(!third.follows(second) && !fourth.follows(third))
    try check(!third.follows(second, resumeTiming: timing, redrawTiming: timing))
    var plain = third
    plain.redraw?.header = 0x1202
    plain.redraw?.word4 = 0
    try check(try receive(plain, after: second, pixels) == plain)
    for variant in 0 ... 17 {
        var bad = third
        switch variant {
        case 0: bad.redraw = nil
        case 1: bad.redraw?.powerOff.sequence -= 1
        case 2: bad.redraw?.powerOff.offResult = 1
        case 3: bad.redraw?.wake.modes.txCursor += 64
        case 4: bad.redraw?.wake.result = 1
        case 5: bad.redraw?.sequence = .max
        case 6: bad.redraw?.header = 0x1202
        case 7: bad.redraw?.word4 = 0
        case 8: bad.redraw?.word36 = 1
        case 9: bad.redraw?.result = 1
        case 10: bad.redraw?.txCursor += 64
        case 11: bad.redraw?.rxCursor = 1984
        case 12: bad.redraw?.txWraps = 1
        case 13: bad.redraw?.rxWraps = .max
        case 14: bad.swapID = 3
        case 15: bad.swapID = nil
        case 16: bad.pairModes = wake.modes
        default: bad.redraw?.wake.hpdHeader ^= 0x100
        }
        try rejects { _ = try receive(bad, after: second, pixels) }
    }
    for bad in [reply(3, 14, 3264, 2176), reply(3, 21, 3136, 2176), reply(3, 21, 3264, 2112)] {
        try rejects { _ = try receive(bad, after: second, pixels) }
    }
    var stale = fourth
    stale.redraw = mode
    try rejects { _ = try receive(stale, after: third, pixels) }
    try rejects("redraw following repeated SET_MODE") { _ = try receive(fifth, after: stale, pixels) }
    stale = third
    stale.redraw = nil
    try rejects("redraw missing the third-frame SET_MODE") { _ = try receive(fourth, after: stale, pixels) }
    stale = third
    stale.pairModes = wake.modes
    try rejects("redraw following both sets of mode lists") { _ = try receive(fourth, after: stale, pixels) }
    stale = third
    stale.swapID = 3
    try rejects { _ = try receive(fourth, after: stale, pixels) }
    var changed = pixels
    changed[changed.count - 1] ^= 1
    try rejects { _ = try receive(third, after: second, changed) }
    print("Verified shutdown, wake modes, SET_MODE, the ID gap and post-wake pixels on the local DCP link")
}

private func testLiveRedrawModes(_ second: VPhoneDCPLiveLink.Reply, _ third: VPhoneDCPLiveLink.Reply,
                                 _ timing: VPhoneDCPAFK.Timing) throws {
    typealias Link = VPhoneDCPLiveLink
    guard let transition = third.redraw else { throw TestFailure("Missing live wake transition") }
    let previous = Link.Modes.Previous.redraw(second: second, third: third)
    let wake = transition.wake.modes
    let plain = Link.Modes(sequence: 24, txCursor: 3648, rxCursor: 2560, txWraps: 0, rxWraps: 0,
                           hpd: wake.hpd, timing: timing, color: wake.color)
    try check(!plain.follows(third, timing: timing) && !plain.follows(third, timing: timing, matching: previous))
    var tx = 2688, rx = 1920, sent = 0, received = 0
    var prior = second
    for id in 3 ... 1024 {
        advance([128, 320, 128], &tx, &sent)
        advance([128, 64, 64], &rx, &received)
        let reply = Link.Reply(id: id, sequence: 12 + 3 * id, writes: 34, first: third.first, second: third.second,
                               endResult: 0, txWraps: sent, rxWraps: received, txCursor: tx, rxCursor: rx,
                               swapID: UInt32(id + 1), redraw: id == 3 ? transition : nil)
        try check(reply.follows(prior, redrawTiming: timing))
        prior = reply
        var x = tx, y = rx, s = sent, r = received
        advance([128, 128, 128], &x, &s)
        advance([128, 128, 128], &y, &r)
        let high = (5 ... 26).contains(id)
        let header = UInt32((13 + 3 * id) & 255) << 8 | 2 | (high ? 0x6000_0000 : 0)
        let result = Link.Modes(sequence: 15 + 3 * id, txCursor: x, rxCursor: y, txWraps: s, rxWraps: r,
                                hpd: wake.hpd, timing: .init(valid: 1, width: 1080, height: 2340, fpsRaw: 60 << 16,
                                                            word4: id == 4 ? 0x41FD_F128 : high ? 56 : 0,
                                                            word5: id == 4 ? .max : 0), color: wake.color,
                                redrawHeader: .init(header: header, word4: high ? 0xF812_FDC7 : 0,
                                                    word36: 0, word52: id == 4 ? 0x10001 : 1))
        try check(result.follows(reply, timing: timing, matching: previous))
        try check(!result.follows(reply, timing: timing) && !result.follows(reply, timing: timing, matching: .pair(wake)))
        guard [3, 4, 5, 26, 27, 53, 57, 81, 120, 183, 184, 1024].contains(id) else { continue }
        let series = VPhoneDCPAFK.Series(rawValue: id)!
        let (ap, remote) = try Link.pair(series: series)
        let dcp = try Link(remote, series: series)
        try dcp.sendModes(result)
        try check(try ap.receiveModes(after: reply, timing: timing, matching: previous) == result)
        for variant in 0 ... 20 {
            var bad = result, first = second, next = third, last = reply
            switch variant {
            case 0: bad.sequence -= 1
            case 1: bad.txCursor += 64
            case 2: bad.rxCursor += 64
            case 3: bad.txWraps ^= 1
            case 4: bad.rxWraps ^= 1
            case 5: bad.hpd = transition.powerOff.hpd
            case 6: bad.hpd = .init(result: 0, connected: true, timingCount: 1, colorCount: 2)
            case 7: bad.timing = .init(valid: 1, width: 1080, height: 2340, fpsRaw: 30 << 16, word4: 0, word5: 0)
            case 8: bad.color = .init(valid: 1, colorimetry: 1, eotf: 1, encoding: 1, bpp: 32, word5: 0)
            case 9: bad.redrawHeader = nil
            case 10: bad.redrawHeader?.header ^= 0x100
            case 11: bad.redrawHeader?.header ^= 0x6000_0000
            case 12: bad.redrawHeader?.word4 ^= 0xF812_FDC7
            case 13: bad.redrawHeader?.word36 = 1
            case 14: bad.redrawHeader?.word52 ^= 0x10000
            case 15: first = third
            case 16: next.redraw?.wake.modes.redrawHeader = result.redrawHeader
            case 17: next.redraw?.result = 1
            case 18: last.swapID = UInt32(id)
            case 19: last.redraw = id == 3 ? nil : transition
            default: last.pairModes = wake
            }
            try dcp.sendModes(bad)
            try rejects {
                _ = try ap.receiveModes(after: last, timing: timing, matching: .redraw(second: first, third: next))
            }
        }
    }
    print("Verified post-redraw modes for 3 through 1024 frames and rejected mixed live DCP replies")
}
