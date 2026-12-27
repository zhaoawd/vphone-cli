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
        let el1SVCs: Int?
    }
    let member, stop: String
    let pcOffset: Int?
    let syndrome, accessIPA: String?
    let changedDataPages, changedTextPages, tablePages: Int
    let gfxGuard: Guard
    let tables: Tables
    struct Access: Decodable, Equatable {
        let offset: Int
        let write: Bool
        let value: UInt32
    }
    struct Pending: Decodable, Equatable {
        let offset, width: Int
        let store: UInt32?
    }
    let mmu: Bool
    let tuningProfile: String
    let handledReads, handledWrites: [String]
    let counterReads: Int
    let systemRegister: String?
    let physicalTimerControl, initialAON, finalAON, preLLCFlush: Int?
    let io: [Access]?
    let pendingIO: Pending?
    struct CPUAccess: Decodable, Equatable {
        let offset: Int
        let write: Bool
        let value: UInt64
    }
    let gfxCPUIO: [CPUAccess]?
    let pc, guestSyndrome, guestFaultPC, guestFaultAddress, vectorBase: String
    let counterTicks: UInt64?
    let counterReturnPC: String?

    struct FIFOAccess: Decodable, Equatable {
        let offset, width: Int
        let store: Bool
        let value: UInt64
    }
    struct Message: Decodable, Equatable {
        let endpoint: UInt8
        let data: UInt64
    }
    struct Send: Decodable {
        let pc, syndrome, guestSyndrome, guestFaultPC: String
    }
    struct Wait: Decodable {
        let link: String
        let irqMasked, fiqMasked: Bool
    }
    struct InboxWait: Decodable, Equatable {
        let pc: String
        let irqMasked, fiqMasked, level: Bool
    }
    struct EndpointMap: Decodable, Equatable {
        let pages: [UInt32]
        let complete: Bool
        let endpoints: [UInt8]
    }
    static let mapReplies = ["gfx-map-reply", "gfx-map-vector"]
    static let mapModes = ["gfx-map-counter", "gfx-map-status", "gfx-map-send"] + mapReplies
    static let eventModes = ["gfx-asc-adjacent", "gfx-asc-event", "gfx-asc-status", "gfx-asc-inbox"] + mapModes
    static let waitModes = ["gfx-asc-held", "gfx-asc-irq", "gfx-asc-claim-read"] + eventModes
    let gfxWait: InboxWait?
    let pendingPair: [String: UInt64]?
    let endpointMap: EndpointMap?
    let observedMDSCR: String?
    let fifoIO: [FIFOAccess]?
    let fifoMask, pendingForIOP: Int?
    let toAP, receivedByAP, sentByAP, receivedByIOP: [Message]?
    let firstSend: Send?
    let wait: Wait?

    func verifyFIFO(_ mode: String, index: Int) throws {
        let hello: UInt64 = 0x0010_0000_000C_000C
        try check(fifoMask == 0x1101)
        let ack = Message(endpoint: 0, data: 0x0020_0000_000C_000C)
        let mapping = Self.mapModes.contains(mode)
        let accepted = Self.mapReplies.contains(mode)
        let delivered = mode == "gfx-asc-inbox" || mapping
        let page = Message(endpoint: 0, data: 0x0080_0000_0000_0003)
        let mapReply = Message(endpoint: 0, data: 0x0080_0000_0000_0001)
        var expected: [FIFOAccess] = [
            .init(offset: 0x4110, width: 4, store: true, value: 1),
            .init(offset: 0x4110, width: 4, store: false, value: 0x20001),
            .init(offset: 0x4114, width: 4, store: false, value: 0x20001),
            .init(offset: 0x4820, width: 8, store: true, value: hello),
            .init(offset: 0x4828, width: 8, store: true, value: 0),
        ]
        if mode == "gfx-asc-status" || delivered {
            expected.append(.init(offset: 0x4110, width: 4, store: false, value: 0x10_0101))
        }
        if delivered {
            expected.append(.init(offset: 0x4810, width: 8, store: false, value: ack.data))
            expected.append(.init(offset: 0x4818, width: 8, store: false, value: 0))
        }
        if mapping && mode != "gfx-map-counter" {
            expected.append(.init(offset: 0x4114, width: 4, store: false, value: 0x21101))
        }
        if mode == "gfx-map-send" || accepted {
            expected.append(.init(offset: 0x4820, width: 8, store: true, value: page.data))
            expected.append(.init(offset: 0x4828, width: 8, store: true, value: 0))
        }
        try check(fifoIO == expected)
        try check(firstSend?.pc == (index == 0 ? "0xffffff800003df5c" : "0xffffff80000466d4"))
        try check(firstSend?.syndrome == "0x92000046" && firstSend?.guestSyndrome == "0x56000000")
        try check(firstSend?.guestFaultPC == (index == 0 ? "0xffffff800003a160" : "0xffffff80000428d8"))
        let received = mode != "gfx-asc-fifo"
        let replied = received && mode != "gfx-asc-receive"
        let message = Message(endpoint: 0, data: hello)
        if accepted {
            try check(endpointMap == .init(pages: [3], complete: false, endpoints: [0, 1]))
            try check(toAP == [] && receivedByAP == [message, page] && sentByAP == [ack, mapReply])
            try check(receivedByIOP == [ack] && pendingForIOP == 1)
        } else {
            try check(toAP == (mode == "gfx-map-send" ? [page] : (received ? [] : [message])))
            try check(receivedByAP == (received ? [message] : []))
            try check(sentByAP == (replied ? [ack] : []))
            try check(receivedByIOP == (delivered ? [ack] : []) && pendingForIOP == (replied && !delivered ? 1 : 0))
        }
        let asserted = Self.waitModes.contains(mode) && mode != "gfx-asc-held"
        if Self.waitModes.contains(mode) {
            try check(gfxWait == .init(pc: index == 0 ? "0xffffff8000036210" : "0xffffff800003e988",
                                       irqMasked: true, fiqMasked: true, level: asserted))
        }
        if asserted && !mapping {
            try check(guestFaultPC == (index == 0 ? "0xffffff8000039820" : "0xffffff8000041f98"))
        } else {
            if !mapping {
                try check(wait?.link == (index == 0 ? "0xffffff8000039818" : "0xffffff8000041f90"))
                try check(wait?.irqMasked == true && wait?.fiqMasked == true)
            }
            try check(guestFaultPC == (index == 0 ? "0xffffff80000397f0" : "0xffffff8000041f68"))
        }
        try check(counterReturnPC == (index == 0 ? "0xffffff800003b6e0" : "0xffffff8000043e58"))
        try check((counterTicks ?? 0) > 0)
    }

    static let startup: [Access] = {
        var sequence: [Access] = []
        func read(_ offset: Int, _ value: UInt32) { sequence.append(.init(offset: offset, write: false, value: value)) }
        func write(_ offset: Int, _ value: UInt32) { sequence.append(.init(offset: offset, write: true, value: value)) }
        read(0x40, 0)
        write(0x40, 0x400)
        read(0x40, 0x400)
        write(0x40, 0x401)
        read(0x40, 0x401)
        write(0x40, 0xF_0401)
        read(0x400, 0)
        write(0x400, 0x400)
        read(0x80C, 0)
        write(0x80C, 0x6000_0001)
        for i in 0 ..< 6 {
            write(0xA00 + 4 * i, .max)
            write(0xA80 + 4 * i, 0)
        }
        write(0x1000, 10)
        write(0x1004, 10)
        write(0x1018, 2)
        write(0x1018, 2)
        read(0x1018, 0)
        write(0x1018, 2)
        write(0x4100, 0x11)
        read(0xA94, .max)
        write(0xA94, 0x20)
        read(0xA94, 0xFFFF_FFDF)
        write(0xA94, 0x40)
        write(0x4100, 0x1100)
        read(0xA94, 0xFFFF_FF9F)
        write(0xA94, 0x80)
        read(0xA94, 0xFFFF_FF1F)
        write(0xA94, 0x100)
        write(0x4100, 0x11)
        write(0x4100, 0x1100)
        for bit in 5 ... 8 {
            if bit == 5 { write(0x4100, 0x11) }
            if bit == 7 { write(0x4100, 0x1100) }
            read(0xA94, 0xFFFF_FE1F)
            write(0xA94, 1 << bit)
        }
        write(0x4108, 0x10)
        return sequence
    }()

    func verifyStartup(_ mode: String, index: Int, object: [String: Any]) throws {
        let timer = "S3_3_C14_C2_1"
        let aon = "S3_7_C15_C4_0"
        let fifo = Self.waitModes.contains(mode) || ["gfx-asc-fifo", "gfx-asc-receive", "gfx-asc-reply"].contains(mode)
        let mdscr = "S2_0_C0_C2_2"
        let readDebug = mode == "gfx-asc-claim-read" || Self.eventModes.contains(mode)
        let svc = mode == "gfx-asc-svc" || fifo
        let hasCPU = mode == "gfx-asc-cpu" || svc
        let initial: Int? = hasCPU || mode == "gfx-asc-aon0" ? 0 : (mode == "gfx-asc-aon1" ? 1 : nil)
        let usesTimer = mode != "gfx-mmio-map" && mode != "gfx-asc-control"
        let accesses: Int
        var pending: Pending?
        var register: String?
        var address: String?
        func terminal(_ kind: String, _ offset: Int, _ esr: String) throws {
            try check(stop == kind && pcOffset == offset + index * 34680 && syndrome == esr)
        }
        switch mode {
        case "gfx-mmio-map":
            try verifyWrapper(index: index)
            address = "0x206400040"
            accesses = 0
        case "gfx-asc-control":
            try terminal("systemWrite", 222240, "0x6232f904")
            register = timer
            accesses = 26
        case "gfx-asc-timer":
            try terminal("memoryRead", 251800, "0x93880006")
            address = "0x206401018"
            pending = .init(offset: 0x1018, width: 4, store: nil)
            accesses = 26
        case "gfx-asc-ipi":
            try terminal("memoryWrite", 255872, "0x93810046")
            address = "0x206404100"
            pending = .init(offset: 0x4100, width: 4, store: 0x11)
            accesses = 28
        case "gfx-asc-mailbox":
            try terminal("systemRead", 245744, "0x6231fc09")
            register = aon
            accesses = 38
        case "gfx-asc-aon0", "gfx-asc-aon1":
            try terminal("memoryRead", 245704, "0x92000006")
            address = "0x206120008"
            accesses = 38
        case "gfx-asc-cpu":
            try check(stop == "guestSynchronous" && syndrome == "0xc2000022" && pcOffset == 8192)
            try check(pc == vectorBase && pc == "0xffffff8000002000")
            try check(guestFaultPC == (index == 0 ? "0xffffff80000397f0" : "0xffffff8000041f68"))
            accesses = 38
        case "gfx-asc-svc":
            try terminal("memoryWrite", 254336, "0x938a0046")
            try check(guestFaultPC == (index == 0 ? "0xffffff800003a160" : "0xffffff80000428d8"))
            address = "0x206404110"
            pending = .init(offset: 0x4110, width: 4, store: 1)
            accesses = 50
        case "gfx-asc-fifo", "gfx-asc-receive", "gfx-asc-reply", "gfx-asc-held":
            try terminal("wait", 221712, "0x7e00000")
            accesses = 51
        case "gfx-asc-irq":
            try terminal("systemRead", 222748, "0x62240105")
            register = mdscr
            accesses = 51
        case "gfx-asc-claim-read":
            try terminal("memoryRead", 251956, "0x93880006")
            address = "0x206400818"
            pending = .init(offset: 0x818, width: 4, store: nil)
            accesses = 51
        case "gfx-asc-adjacent":
            try terminal("memoryWrite", 255872, "0x93810046")
            address = "0x206404100"
            pending = .init(offset: 0x4100, width: 4, store: 1)
            accesses = 52
        case "gfx-asc-event":
            try terminal("memoryRead", 293488, "0x93880006")
            address = "0x206404110"
            pending = .init(offset: 0x4110, width: 4, store: nil)
            accesses = 52
        case "gfx-asc-status":
            try terminal("memoryRead", 253076, "0x92000006")
            address = "0x206404810"
            try check(pendingPair == ["offset": 0x4810])
            accesses = 52
        case "gfx-asc-inbox":
            try terminal("systemRead", 222608, "0x6232f901")
            register = "S3_3_C14_C0_1"
            accesses = 52
        case "gfx-map-counter":
            try terminal("memoryRead", 253616, "0x93890006")
            address = "0x206404114"
            pending = .init(offset: 0x4114, width: 4, store: nil)
            accesses = 53
        case "gfx-map-status":
            try terminal("memoryWrite", 253788, "0x92000046")
            address = "0x206404820"
            try check(pendingPair == ["offset": 0x4820, "first": 0x0080_0000_0000_0003, "second": 0])
            accesses = 53
        case "gfx-map-send", "gfx-map-reply":
            try terminal("systemRead", 222608, "0x6232f901")
            register = "S3_3_C14_C0_1"
            accesses = 53
        case "gfx-map-vector":
            try check(stop == "guestSynchronous" && syndrome == "0xc2000022" && pcOffset == 8192)
            try check(pc == vectorBase && pc == "0xffffff8000002000")
            accesses = 53
        default: throw TestFailure("Unknown GFX startup mode")
        }
        if fifo { try verifyFIFO(mode, index: index) }
        try verifyMapping(index: index, cpu: accesses >= 38, dataPages: svc ? 18 : (hasCPU ? 17 : 14))
        // The host exit and the earlier EL1 exception are separate records.
        // Preserve the saved D16AP reference even if a whole run differs.
        let base: UInt64 = 0xFFFF_FF80_0000_0000
        guard let pcOffset, let delta = UInt64(exactly: pcOffset), delta <= UInt64.max - base else {
            throw TestFailure("Invalid GFX PC offset")
        }
        try check(pc == "0x" + String(base + delta, radix: 16), "Unexpected GFX PC \(pc)")
        try check(guestFaultAddress == "0x8000006fc", "Unexpected guest FAR \(guestFaultAddress)")
        if !hasCPU {
            try check(guestFaultPC == "0x8000006fc", "Unexpected guest ELR \(guestFaultPC)")
            try check(guestSyndrome == "0x86000004", "Unexpected guest ESR \(guestSyndrome)")
        }
        try check(gfxGuard.el1SVCs == (fifo ? 4 : (svc ? 1 : nil)))
        let counters = Self.mapModes.contains(mode) ? (mode == "gfx-map-vector" ? 4 : 3) : (fifo ? 2 : (hasCPU ? 1 : 0))
        try check(mmu && tuningProfile == "m1-icestorm" && counterReads == counters)
        if hasCPU {
            try check(gfxCPUIO == [.init(offset: 0x12_0008, write: false, value: 0),
                                   .init(offset: 0x5_1838, write: false, value: 0x3_0005_280A_2788)])
            try check(guestSyndrome == "0x56000000")
            if !fifo {
                try check(counterTicks == 0)
                try check(counterReturnPC == (index == 0 ? "0xffffff80000465b0" : "0xffffff800004ed28"))
            }
        }
        try check(accessIPA == address && systemRegister == register && pendingIO == pending)
        try check(physicalTimerControl == (usesTimer ? 0 : nil))
        try check(initialAON == initial && finalAON == (hasCPU ? 1 : initial) && preLLCFlush == (initial == nil ? nil : 256))
        let setup = ["S3_0_C15_C3_1", "S3_0_C15_C4_1", "S3_0_C15_C10_1", "S3_0_C15_C8_0"]
        var expectedReads = setup + (initial == nil ? [] : [aon, "S3_5_C15_C7_0"])
        if hasCPU { expectedReads.append("S3_3_C14_C0_1") }
        if readDebug {
            try check(observedMDSCR == "0xa000")
            expectedReads.append(mdscr)
        }
        try check(handledReads == expectedReads)
        let writes = ["S3_6_C15_C1_0", "S3_6_C15_C1_6", "S3_6_C15_C1_5", "S3_6_C15_C4_2", "S3_6_C15_C1_0",
                      "S3_6_C15_C1_2", "S3_6_C15_C8_1", "S3_6_C15_C10_2", "S3_6_C15_C1_2"]
        let tail = ["S3_6_C15_C8_2", "S3_6_C15_C8_1"] + (usesTimer ? [timer] : [])
        try check(handledWrites == writes + setup + tail + (hasCPU ? [aon, aon] : []))
        var expectedIO = Array(Self.startup.prefix(accesses))
        if Self.eventModes.contains(mode) {
            expectedIO.append(.init(offset: 0x818, write: false, value: mode == "gfx-asc-adjacent" ? 0x40001 : 0x40000))
        }
        if Self.mapModes.contains(mode) {
            expectedIO.append(.init(offset: 0x4108, write: true, value: 0x10))
        }
        try check(expectedIO.count == accesses && io == (accesses == 0 ? nil : expectedIO))
        if accesses != 0 {
            let report = object["gfxGuard"] as? [String: Any]
            try check(report?["mmioAccess"] == nil && report?["el1Fault"] == nil)
            if !svc { try check(report?["el1SVCs"] == nil) }
        }
        if pending != nil, pending?.store == nil {
            try check((object["pendingIO"] as? [String: Any])?["store"] == nil)
        }
        var absent = ["afk", "power", "mailboxIRQ", "timerDelivery", "exclusive",
                      "readingByIOP", "requestedSystemEndpoints", "replyAtWaitPC", "helloReadBeforeWait", "smc",
                      "afkProgress", "pendingOffWords", "offPortReads", "offNotificationReads", "displayWakePC",
                      "displayTiming", "displayIO", "displayBank", "displayPMGR", "performance", "pipe", "ads",
                      "dsi", "panel", "heap", "heapPages", "syslog", "displayPages", "logPaddingChanged", "beforeWake"]
        if !Self.waitModes.contains(mode) { absent.append("gfxWait") }
        if !readDebug { absent.append("observedMDSCR") }
        if mode != "gfx-asc-status" && mode != "gfx-map-status" { absent.append("pendingPair") }
        if !Self.mapReplies.contains(mode) { absent.append("endpointMap") }
        if Self.waitModes.contains(mode) && mode != "gfx-asc-held" { absent.append("wait") }
        if !fifo {
            absent += ["toAP", "receivedByAP", "sentByAP", "receivedByIOP", "fifoIO", "pendingForIOP",
                       "fifoMask", "wait", "firstSend"]
        }
        if !hasCPU { absent += ["gfxCPUIO", "counterTicks", "counterReturnPC"] }
        if pending == nil { absent.append("pendingIO") }
        if !usesTimer { absent.append("physicalTimerControl") }
        if initial == nil { absent += ["initialAON", "finalAON", "preLLCFlush"] }
        if accesses == 0 { absent.append("io") }
        if register == nil { absent.append("systemRegister") }
        if address == nil { absent.append("accessIPA") }
        for key in absent { try check(object[key] == nil, "Unexpected \(key)") }
    }


    func verifyMapping(index: Int, cpu: Bool, dataPages: Int) throws {
        let pages = cpu ? 264 : 8
        let parameters = tables.parameters
        try check(parameters.map(\.tag) == ["PTPB", "PTPS", "WrAd", "CpAd"] && parameters.allSatisfy { $0.initial == 0 })
        let root = UInt64(0x8_0007_C000) + UInt64(index * 0xC000)
        try check(parameters.map(\.value) == [root, 0x20000, 0x2_0640_0000, 0x2_0600_0000])
        try check(changedDataPages == dataPages && changedTextPages == 0 && tablePages == 5)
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
    // A truncated first report must not hide a second member failure.
    // Decode each value directly to preserve the original integer widths.
    struct Report: Decodable {
        let member: Result<GFXMember, Error>
        init(from decoder: any Decoder) {
            member = Result { try GFXMember(from: decoder) }
        }
    }
    let pair = try JSONDecoder().decode([Report].self, from: data)
    let expected = ["a000", "b000"]
    guard pair.count == expected.count,
          let objects = try JSONSerialization.jsonObject(with: data) as? [[String: Any]],
          objects.count == pair.count else { throw TestFailure("Expected one a000/b000 pair") }
    var failures = [String]()
    for (index, report) in pair.enumerated() {
        let object = objects[index]
        do {
            let member = try report.member.get()
            try check(member.member == expected[index], "Unexpected member \(member.member)")
            try check(member.stop != "deadline", "GFX deadline after \(member.gfxGuard.shadow.updates.count) updates")
            try check(object["gfxCancellation"] == nil, "Unexpected GFX cancellation data")
            try member.verifyStartup(mode, index: index, object: object)
        } catch {
            let stop = object["stop"] as? String ?? "unknown"
            var detail = "\(mode) \(expected[index]) stopped at \(stop), \(error)"
            if stop == "deadline", let timing = object["gfxCancellation"] as? [String: Any] {
                for key in ["limitMilliseconds", "runs", "elapsedNanoseconds", "threadNanoseconds", "vcpuNanoseconds"] {
                    if let value = timing[key] as? UInt64 { detail += ", \(key)=\(value)" }
                }
            }
            failures.append(detail)
        }
    }
    if !failures.isEmpty {
        let summary = "\(pair.count - failures.count)/\(pair.count) members passed"
        throw TestFailure(failures.joined(separator: "\n") + " (\(summary))")
    }
}
