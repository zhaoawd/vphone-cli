import Foundation

func testDCPLiveLink() throws {
    let surface = VPhoneFrameSurface(address: 0x9_0001_0000, width: 16, height: 3, stride: 64)
    let pixels = Data((0 ..< 192).map(UInt8.init))
    func pair(_ length: VPhoneDCPAFK.Series = .cycle) throws -> (VPhoneDCPLiveLink, VPhoneDCPLiveLink) {
        let (ap, remote) = try VPhoneDCPLiveLink.pair(series: length)
        return (ap, try VPhoneDCPLiveLink(remote, series: length))
    }
    for id in [1, 2, 3, 8, 84, 260, 1024] {
        let series = VPhoneDCPAFK.Series(rawValue: max(id, 2))!
        let (ap, dcp) = try pair(series)
        try rejects { try ap.sendFrame(series.rawValue + 1, surface, pixels) }
        try ap.sendFrame(id, surface, pixels)
        try check(try dcp.receiveFrame(id, surface) == pixels)
        let result = VPhoneDCPLiveLink.Reply(id: id, sequence: 5 + id * 3, writes: id == 1 ? 35 : 34,
                                             first: surface.address, second: surface.address, endResult: 0, txWraps: 0, rxWraps: 0)
        try dcp.sendReply(result, pixels)
        try check(try ap.receiveReply(id, surface, pixels) == result)
        if id >= 84 {
            try dcp.sendReply(.init(id: id, sequence: result.sequence & 255, writes: 34,
                                    first: surface.address, second: surface.address, endResult: 0, txWraps: 0, rxWraps: 0), pixels)
            try rejects { _ = try ap.receiveReply(id, surface, pixels) }
        }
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
                                             txWraps: field == 7 ? -1 : 0, rxWraps: field == 8 ? 1 : 0)
        var data = pixels
        if field == 6 { data[191] ^= 1 }
        try source.sendReply(result, data)
        try rejects { _ = try destination.receiveReply(1, surface, pixels) }
    }
    try dcp.close()
    try rejects { _ = try ap.receiveFrame(1, surface) }
    try rejects { try ap.sendFrame(1, surface, pixels) }
    try rejects { _ = try VPhoneDCPLiveLink(FileHandle.nullDevice) }
    print("Verified local DCP frame and reply identity, both addresses, status, every byte and peer shutdown")
}
