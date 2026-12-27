import Foundation

func testDCPLiveLink() throws {
    let surface = VPhoneFrameSurface(address: 0x9_0001_0000, width: 16, height: 3, stride: 64)
    let pixels = Data((0 ..< 192).map(UInt8.init))
    func pair(_ length: VPhoneDCPAFK.Series = .cycle) throws -> (VPhoneDCPLiveLink, VPhoneDCPLiveLink) {
        let (ap, remote) = try VPhoneDCPLiveLink.pair(series: length)
        return (ap, try VPhoneDCPLiveLink(remote, series: length))
    }
    // D16AP iBoot ring positions after SET_MODE. Advance each aligned
    // record independently, including exact-end and repeated headers.
    var tx = 640, rx = 704, txWraps = 0, rxWraps = 0
    func advance(_ sizes: [Int], _ cursor: inout Int, _ wraps: inout Int) {
        for size in sizes {
            let old = cursor
            cursor = old + size > 16192 ? size : (old + size) % 16192
            if cursor < old { wraps += 1 }
        }
    }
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
