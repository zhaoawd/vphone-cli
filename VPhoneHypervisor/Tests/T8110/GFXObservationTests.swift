import Foundation

// Check the serialized observation independently of the adapters. A
// successful lab invocation can still contain a deadline for one member.
private struct GFXMember: Decodable {
    struct Field: Decodable {
        let tag: String
        let initial, value: UInt64
    }
    struct Tables: Decodable {
        let parameters: [Field]
    }
    struct Request: Decodable {
        let command, callOffset, requestOffset, pageCount: Int
        let flags, physicalAddress, virtualAddress: String
        let result: String?
        let returnedTo: Int?
    }
    struct Link: Decodable {
        let level, offset, childPage: Int
        let before, after: UInt64
    }
    struct Leaf: Decodable {
        let offset: Int
        let before, after: UInt64
        let el1Before, el1After, gl1Before, gl1After: String
    }
    struct Shadow: Decodable {
        let dispatcherReturnedTo: Int?
        let el1RestrictedPages, gl1WritableProtectedPages: Int
        let initializedTableEntries, mappedDevicePages: Int?
        let tableLinks: [Link]?
        let updates: [Leaf]
    }
    struct Read: Decodable {
        let width, register, attrIndex, pcOffset: Int
        let write: Bool
        let syndrome, instructionWord, virtualAddress, physicalAddress: String
        let el1Permission, gl1Permission, leafDescriptor, el1ShadowLeaf: String
    }
    struct Guard: Decodable {
        let command: Int
        let shadowStoreSyndrome: String
        let shadow: Shadow
        let mapRequests: [Request]
        let mmioAccess: Read?
    }
    let member, stop: String
    let pcOffset: Int?
    let syndrome, accessIPA: String?
    let changedDataPages, changedTextPages, tablePages: Int
    let gfxGuard: Guard
    let tables: Tables

    func verifyMapping(index: Int, cpu: Bool) throws {
        let pages = cpu ? 264 : 8
        let parameters = tables.parameters
        try check(parameters.map(\.tag) == ["PTPB", "PTPS", "WrAd", "CpAd"] && parameters.allSatisfy { $0.initial == 0 })
        let root = UInt64(0x8_0007_C000) + UInt64(index * 0xC000)
        try check(parameters.map(\.value) == [root, 0x20000, 0x2_0640_0000, 0x2_0600_0000])
        try check(changedDataPages == 14 && changedTextPages == 0 && tablePages == 5)
        try check(gfxGuard.command == 1 && gfxGuard.shadowStoreSyndrome == "0x93c8804f")
        try check(gfxGuard.mapRequests.count == (cpu ? 2 : 1))
        for (i, request) in gfxGuard.mapRequests.enumerated() {
            try check(request.command == 16 && request.callOffset == 2708 && request.flags == "0x21b")
            try check(request.requestOffset == 396144 + index * 0xC000 - i * 32)
            try check(request.pageCount == (i == 0 ? 8 : 256))
            try check(request.physicalAddress == (i == 0 ? "0x206400000" : "0x206000000"))
            try check(request.virtualAddress == (i == 0 ? "0xffffff9100000000" : "0xffffff9100020000"))
            try check(request.result == "0x0" && request.returnedTo == 2712)
        }
        let s = gfxGuard.shadow
        try check(s.el1RestrictedPages == 11 && s.gl1WritableProtectedPages == 10 && s.dispatcherReturnedTo == 2712)
        try check(s.initializedTableEntries == 4096 && s.mappedDevicePages == pages)
        guard let links = s.tableLinks else { throw TestFailure("Missing GFX links") }
        try check(links.map(\.level) == [1, 2] && links.map(\.childPage) == [3, 4])
        try check(links.map(\.offset) == [8, 50176] && links.map(\.before) == [0, 0x3FF_FFFF_C000])
        try check(links.map(\.after) == [root + 0xC403, root + 0x10403])
        try check(s.updates.count == pages + 11)
        for (i, leaf) in s.updates.dropFirst(11).enumerated() {
            let physical: UInt64 = i < 8 ? 0x2_0640_0000 + UInt64(i * 16384) : 0x2_0600_0000 + UInt64((i - 8) * 16384)
            try check(leaf.offset == 0x10000 + 8 * i && leaf.before == 0x3FF_FFFF_C002)
            try check(leaf.after == physical | 0x0060_0000_0000_0447)
            try check(leaf.el1Before == "---" && leaf.gl1Before == "---" && leaf.el1After == "rw-" && leaf.gl1After == "rw-")
        }
    }

    func verifyWrapper(index: Int) throws {
        try check(stop == "memoryRead" && pcOffset == 262872 + index * 34680)
        try check(accessIPA == "0x206400040" && syndrome == "0x938a0006")
        guard let read = gfxGuard.mmioAccess else { throw TestFailure("Missing GFX read") }
        try check(read.pcOffset == pcOffset && read.syndrome == syndrome && read.physicalAddress == accessIPA)
        try check(read.virtualAddress == "0xffffff9100000040" && read.instructionWord == "0xb940410a")
        try check(!read.write && read.width == 4 && read.register == 10 && read.attrIndex == 1)
        try check(read.el1Permission == "rw-" && read.gl1Permission == "rw-")
        try check(read.leafDescriptor == "0x60000206400447" && read.el1ShadowLeaf == "0x60000206400c07")
    }
}

func testGFXObservation(_ mode: String, data: Data) throws {
    let pair = try JSONDecoder().decode([GFXMember].self, from: data)
    try check(pair.map(\.member) == ["a000", "b000"])
    guard let objects = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
        throw TestFailure("Missing GFX member reports")
    }
    for (index, member) in pair.enumerated() {
        do {
            try check(member.stop != "deadline", "GFX deadline after \(member.gfxGuard.shadow.updates.count) updates")
            try check(mode == "gfx-mmio-map")
            try member.verifyMapping(index: index, cpu: false)
            try member.verifyWrapper(index: index)
            for key in ["io", "pendingIO", "toAP", "receivedByAP", "sentByAP", "receivedByIOP", "fifoIO", "afk"] {
                try check(objects[index][key] == nil, "Unexpected \(key)")
            }
        } catch {
            throw TestFailure("\(mode) \(member.member) stopped at \(member.stop), \(error)")
        }
    }
}
