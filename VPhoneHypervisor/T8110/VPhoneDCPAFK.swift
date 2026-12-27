import Foundation

/// AP side of the isolated DCP AFK boot-display link.
struct VPhoneDCPAFK: Encodable {
    static let blockSize = 64
    struct Series: RawRepresentable, Encodable, Equatable {
        static let cycle = Self(8)
        static let stream = Self(64)
        let rawValue: Int

        private init(_ count: Int) { rawValue = count }
        init?(rawValue: Int) {
            guard (2 ... 1024).contains(rawValue) else { return nil }
            self.rawValue = rawValue
        }

        var additionalSwaps: Int { max(0, rawValue - Self.cycle.rawValue) }
    }
    static let swapLimit = Series.cycle.rawValue
    static let bufferSize = 32 << 10
    static let endpoint = VPhoneDCPAFKLink.boot.rawValue
    enum Opening: UInt64, Encodable {
        case reference = 0x0080_0000_0000_0000
        case iBoot = 0x0080_0000_0000_0008
    }
    let opening: Opening
    let series: Series
    // The D16AP boot link echoed fe02, ff02, 0002 at commands
    // 254...256. Retain the full counter for phase and order checks.
    static func commandHeader(_ sequence: UInt16) -> UInt32 {
        UInt32(UInt8(truncatingIfNeeded: sequence)) << 8 | 2
    }
    enum Phase: String, Encodable {
        case awaitingInit, awaitingBuffer, offered, starting, started, announced
        case requestingPower, powerReply, querying, queried, timingReply, colorReply, settingMode, modeReply
        case swapBegun, settingLayer, layerReply, endingSwap, endReply, requestingOff, offReply, requestingWake, wakeReply

        var expectsStatus: Bool {
            switch self {
            case .requestingPower, .settingMode, .settingLayer, .endingSwap, .requestingOff, .requestingWake: true
            default: false
            }
        }
    }
    enum Operation: Encodable {
        case panelOn, panelOff, hpd, timing, color, setMode, swapBegin, swapLayer, swapEnd

        // Both power requests use the same opcode with different payloads.
        var opcode: UInt32 {
            switch self {
            case .panelOn, .panelOff: 2
            case .hpd: 3
            case .timing: 4
            case .color: 5
            case .setMode: 6
            case .swapBegin: 15
            case .swapLayer: 16
            case .swapEnd: 18
            }
        }

        func encode(to encoder: Encoder) throws { try opcode.encode(to: encoder) }
    }
    enum Action { case received, send(UInt64) }
    enum ReplyMode { case normal, matchLayer, notifiedOff, notifiedWake, wakeMode, wakeSwap }

    private(set) var phase = Phase.awaitingInit
    private(set) var tag: UInt16?
    private(set) var tx: Ring?
    private(set) var rx: Ring?
    private(set) var service: Service?
    private(set) var readCursor: Int?
    private(set) var writeCursor = 0
    struct Wrap: Encodable, Equatable {
        let sequence: UInt16
        let from, to: Int
    }
    private(set) var txWraps = [Wrap]()
    private(set) var rxWraps = [Wrap]()
    private(set) var sequence: UInt16 = 0
    private(set) var hpd, finalHPD, wakeHPD: HPD?
    private(set) var wakeHPDHeader: UInt32?
    private(set) var wakeHPDFields: ReplyFields?
    private(set) var offHPDWord52: UInt32?
    private(set) var powerResult, offResult, wakeResult: UInt32?
    private(set) var query: Operation?
    private(set) var timing, finalTiming: Timing?
    private(set) var color, finalColor: Color?
    private(set) var wakeTiming: Timing?
    private(set) var wakeColor: Color?
    private(set) var modeResult: UInt32?
    private(set) var wakeModeHeader, wakeModeResult: UInt32?
    private(set) var wakeModeFields: ReplyFields?
    private(set) var redrawSeries: Series?
    struct RedrawHPD: Encodable, Equatable {
        let header, word52: UInt32
        let fields: ReplyFields
        let hpd: HPD
    }
    private(set) var redrawHPD: RedrawHPD?
    private(set) var redrawTiming: Timing?
    private(set) var redrawColor: Color?
    private(set) var wakeBeginHeader: UInt32?
    private(set) var nextEndHeader: UInt32?
    private(set) var swapID: UInt32?
    private(set) var beginWord4, layerWord4: UInt32?
    private(set) var layer: VPhoneDCPBootLayer?
    private(set) var layerResult, endResult: UInt32?
    struct ReplyFields: Encodable, Equatable {
        let word4, word36: UInt32
    }
    private(set) var endFields, finalHPDFields, offFields, wakeFields: ReplyFields?
    struct CompletedSwap: Encodable, Equatable {
        let id: UInt32
        let layer: VPhoneDCPBootLayer
        let beginWord4, layerWord4: UInt32
        let fields: ReplyFields
    }
    private(set) var previousSwap: CompletedSwap?
    private(set) var earlierSwaps = [CompletedSwap]()
    private(set) var repeatIRQ = false
    struct PairModes: Encodable, Equatable {
        let sequence: UInt16
        let txCursor, rxCursor: Int
        let hpd: HPD
        let timing: Timing
        let color: Color
        let fields: ReplyFields
    }
    private(set) var pairModes: PairModes?
    var priorCount: Int { earlierSwaps.count + (previousSwap == nil ? 0 : 1) }
    var redrawIndex: Int? {
        guard redrawSeries != nil, priorCount >= series.rawValue else { return nil }
        return priorCount - series.rawValue
    }
    private var beginSequence: UInt16 {
        // OFF, HPD, ON, HPD, timing, color and SET_MODE precede the first redraw.
        UInt16(6 + priorCount * 3 + (pairModes == nil ? 0 : 3) + (redrawIndex == nil ? 0 : 7))
    }

    private var beforeRedraw: Bool {
        phase == .modeReply && wakeModeResult == 0 && sequence == beginSequence + 9 && disconnectedAfterOff
    }

    mutating func beginRedraw(_ total: Series) -> Bool {
        let count = total.rawValue - series.rawValue
        guard beforeRedraw, redrawSeries == nil, count > 0, count <= 2 || series.rawValue == 2, completed != nil else {
            return false
        }
        redrawSeries = total
        return true
    }

    // Before the third swap the panel must still advertise exactly the
    // connection and two records used for the original SET_MODE.
    private var checkedPair: PairModes? {
        guard phase == .colorReply, priorCount == 1, series.rawValue > 2, pairModes == nil,
              sequence == beginSequence + 5, let readCursor, let finalHPDFields,
              let finalHPD, let finalTiming, let finalColor,
              finalHPD == hpd, finalTiming == timing, finalColor == color else { return nil }
        return .init(sequence: sequence, txCursor: writeCursor, rxCursor: readCursor, hpd: finalHPD,
                     timing: finalTiming, color: finalColor, fields: finalHPDFields)
    }

    // Only the first reply and a subsequent reprogrammed plane have
    // a tested continuation. Stop after the observed 1/0 control reply.
    private var completed: CompletedSwap? {
        guard (phase == .endReply && sequence == beginSequence + 2) || checkedPair != nil || beforeRedraw,
              layerResult == 0, endResult == 0, let swapID, let layer, let endFields,
              let beginWord4, let layerWord4,
              priorCount == 0 || endFields.word4 == beginWord4 || (redrawIndex == 0 && endFields.word4 == 0) ||
                  (redrawIndex == 1 && nextEndHeader != nil && endFields.word4 == 0xF812_FDC7)
        else { return nil }
        return .init(id: swapID, layer: layer, beginWord4: beginWord4, layerWord4: layerWord4, fields: endFields)
    }

    struct Progress: Encodable {
        let tx, rx: Ring.Cursors
    }

    // Sample both rings with the vCPU stopped. A consumed TX entry
    // alone does not establish that DCP replied to the command.
    func progress(in bytes: UnsafeRawBufferPointer) -> Progress? {
        guard let tx = tx?.cursors(in: bytes), let rx = rx?.cursors(in: bytes) else { return nil }
        return .init(tx: tx, rx: rx)
    }

    // At an idle reply both ends must have reached the cursors of the
    // current exchange, even when a wrap left one at offset zero.
    func drained(_ progress: Progress) -> Bool {
        progress.tx.reader == writeCursor && progress.tx.writer == writeCursor &&
            progress.rx.reader == readCursor && progress.rx.writer == readCursor
    }

    // Keep the request's tag for the ring descriptors. The GETBUF_ACK
    // carries only the address of the allocation reserved by this run.
    mutating func negotiate(_ message: VPhoneASCMailbox.Message, _ memory: VPhoneDCPServiceMemory,
                            rings: UnsafeRawBufferPointer?) -> Action? {
        guard message.endpoint == Self.endpoint, let base = memory.afkBase else { return nil }
        let word = message.data
        switch phase {
        case .awaitingInit:
            guard word == 0x00A0_0000_0000_0100 else { return nil }
            phase = .awaitingBuffer
            return .received
        case .awaitingBuffer:
            guard word >> 32 == 0x0089_0000,
                  Int(word >> 16 & 0xFFFF) * Self.blockSize == Self.bufferSize else { return nil }
            tag = UInt16(truncatingIfNeeded: word)
            phase = .offered
            return .send(0xA1 << 48 | base)
        case .offered:
            let kind = word >> 48
            guard let rings, UInt16(truncatingIfNeeded: word) == tag,
                  (kind == 0x8A && tx == nil) || (kind == 0x8B && rx == nil),
                  let ring = Ring(word, rings) else { return nil }
            if let previous = tx ?? rx {
                guard !ring.extent.overlaps(previous.extent), previous.empty(in: rings) else { return nil }
            }
            if kind == 0x8A { tx = ring } else { rx = ring }
            guard tx != nil, rx != nil else { return .received }
            phase = .starting
            return .send(0xA3 << 48)
        case .starting, .started, .announced, .requestingPower, .powerReply, .querying, .queried,
             .timingReply, .colorReply, .settingMode, .modeReply, .swapBegun, .settingLayer,
             .layerReply, .endingSwap, .endReply, .requestingOff, .offReply, .requestingWake, .wakeReply:
            return nil
        }
    }

    mutating func receive(_ message: VPhoneASCMailbox.Message, _ rings: UnsafeMutableRawBufferPointer,
                          mode: ReplyMode = .normal) -> Bool {
        guard message.endpoint == Self.endpoint, let rx,
              mode != .notifiedOff || phase == .requestingOff,
              (mode == .notifiedWake) == (phase == .requestingWake),
              (mode == .wakeMode) == (phase == .settingMode && wakeResult != nil),
              (mode == .wakeSwap) == (redrawIndex != nil && phase.expectsStatus) else { return false }
        if phase == .starting, message.data == 0x0086_0000_0000_0000 {
            phase = .started
            return true
        }
        let cursor = readCursor ?? 0
        let bytes = UnsafeRawBufferPointer(rings)
        guard phase == .started || phase == .querying || phase.expectsStatus,
              let packet = rx.peek(bytes, cursor: cursor),
              message.data == 0x85 << 48 | UInt64(cursor) << 32 | UInt64(packet.next) << 16 | UInt64(cursor)
        else { return false }
        if phase == .started {
            guard let announcement = Service(packet, opening: opening) else { return false }
            service = announcement
            phase = .announced
        } else {
            guard let tx, tx.empty(in: bytes, cursor: writeCursor), packet.channel == service?.channel else { return false }
            if phase.expectsStatus {
                // The status-only reply has no command echo. Correlate it
                // with the sole request and the consumed TX entry.
                let data = packet.body
                guard packet.type == 0, data.count == 44, data.u64(8) == 0,
                      data.u32(16) == 4, data.u32(20) == 0x00C0_2004, data.u32(32) == 1 else { return false }
                let echo = Self.commandHeader(sequence)
                let nextEnd = mode == .wakeSwap && phase == .endingSwap && redrawIndex == 1
                let alternate = (mode == .wakeMode || nextEnd) && data.u32(0) == (0x6000_0000 | echo)
                guard alternate || data.u32(0) == (echo | (mode == .notifiedWake ? 0x4200_0000 : 0)) else { return false }
                let fields = ReplyFields(word4: data.u32(4), word36: data.u32(36))
                if mode == .wakeMode {
                    guard disconnectedAfterOff, wakeResult == 0, sequence == beginSequence + 9,
                          rx.cursors(in: bytes)?.writer == packet.next,
                          fields == ReplyFields(word4: alternate ? 0xF812_FDC7 : 0, word36: 0) else { return false }
                } else if mode == .wakeSwap {
                    guard phase == .settingLayer || phase == .endingSwap,
                          redrawIndex == 0 || phase == .settingLayer || repeatIRQ,
                          sequence == beginSequence + (phase == .settingLayer ? 1 : 2),
                          rx.cursors(in: bytes)?.writer == packet.next,
                          fields == ReplyFields(word4: alternate ? 0xF812_FDC7 : 0, word36: 0) else { return false }
                } else if mode == .notifiedOff {
                    // The D16AP status after the final PTD notification
                    // differs from the synthetic status-only control.
                    guard previousSwap != nil, priorCount + 1 == series.rawValue, sequence == beginSequence + 3,
                          rx.cursors(in: bytes)?.writer == packet.next,
                          fields == ReplyFields(word4: 0, word36: .max) else { return false }
                } else if mode == .notifiedWake {
                    guard disconnectedAfterOff, sequence == beginSequence + 5,
                          rx.cursors(in: bytes)?.writer == packet.next,
                          fields == ReplyFields(word4: .max, word36: .max) else { return false }
                } else if phase == .endingSwap && mode == .matchLayer {
                    // The second D16AP reply has a distinct pair even
                    // on resubmission of the same layer. Keep both pairs.
                    if previousSwap != nil {
                        guard !repeatIRQ, fields == ReplyFields(word4: 1, word36: 0) else { return false }
                    } else {
                        guard let layer, fields.word4 == layer.surface.width,
                              fields.word36 == layer.rectangleWidth else { return false }
                    }
                } else if fields.word4 != (beginWord4 ?? 0) || fields.word36 != 0 { return false }
                switch phase {
                case .requestingPower:
                    powerResult = data.u32(40)
                    phase = .powerReply
                case .requestingOff:
                    offFields = fields
                    offResult = data.u32(40)
                    phase = .offReply
                case .requestingWake:
                    wakeFields = fields
                    wakeResult = data.u32(40)
                    phase = .wakeReply
                case .settingMode:
                    if mode == .wakeMode {
                        wakeModeHeader = data.u32(0)
                        wakeModeFields = fields
                        wakeModeResult = data.u32(40)
                    } else {
                        modeResult = data.u32(40)
                    }
                    phase = .modeReply
                case .settingLayer:
                    layerWord4 = fields.word4
                    layerResult = data.u32(40)
                    phase = .layerReply
                case .endingSwap:
                    if nextEnd { nextEndHeader = data.u32(0) }
                    endFields = fields
                    endResult = data.u32(40)
                    phase = .endReply
                default: return false
                }
            } else {
                guard let query, offResult == nil || rx.cursors(in: bytes)?.writer == packet.next,
                      acceptQuery(packet, for: query) else { return false }
                self.query = nil
            }
        }
        rx.consume(packet, in: rings)
        if packet.next < cursor { rxWraps.append(.init(sequence: sequence, from: cursor, to: packet.next)) }
        readCursor = packet.next
        return true
    }

    struct HPD: Codable, Equatable {
        let result: UInt32
        let connected: Bool
        let timingCount, colorCount: UInt32
    }

    struct Timing: Codable, Equatable {
        let valid, width, height, fpsRaw, word4, word5: UInt32

        // The opaque trailing words can change on wake. Preserve them
        // for SET_MODE while matching the parameters used by the layer.
        func matchesDisplay(_ other: Self?) -> Bool {
            guard let other else { return false }
            return valid == 1 && other.valid == 1 && width == other.width &&
                height == other.height && fpsRaw == other.fpsRaw
        }
    }

    struct Color: Codable, Equatable {
        let valid, colorimetry, eotf, encoding, bpp, word5: UInt32

        func matchesDisplay(_ other: Self?) -> Bool {
            guard let other else { return false }
            return valid == 1 && other.valid == 1 && bpp == 32 && other.bpp == 32 &&
                colorimetry == other.colorimetry && eotf == other.eotf && encoding == other.encoding
        }
    }

    // Inline queries only. Limit each list to the single 24-byte mode
    // advertised by the powered display. Do not allocate from a guest count.
    private mutating func acceptQuery(_ packet: Ring.Packet, for operation: Operation) -> Bool {
        let data = packet.body
        let size: Int
        switch operation {
        case .hpd: size = 64
        case .timing, .color: size = 80
        case .swapBegin: size = 72
        case .panelOn, .panelOff, .setMode, .swapLayer, .swapEnd: return false
        }
        // SWAP_BEGIN reports 0x11c in the inner field even though its
        // inline response occupies just 28 bytes. Never use it as an extent.
        let inner = operation == .swapBegin ? 0x11C : size - 44
        guard packet.type == 0, data.startIndex == 0, data.count == size, data.u64(8) == 0,
              data.u32(16) == size - 40, data.u32(20) == 0x00C0_2004,
              data.u32(32) == 1, data.u32(40) == 0,
              data.u32(44) == operation.opcode, data.u32(48) == inner else { return false }
        // On D16AP after a repeated display IRQ, GET_HPD returns a
        // different pair from SWAP_BEGIN. The field meanings are unknown.
        let fields = ReplyFields(word4: data.u32(4), word36: data.u32(36))
        let echo = Self.commandHeader(sequence)
        // The two observed wake formats each retain their high byte
        // and word pair across GET_HPD and the two mode lists.
        let redraw = operation == .swapBegin && redrawIndex == 0
        let afterRedraw = operation != .swapBegin && redrawIndex != nil
        let high: UInt32 = redraw || afterRedraw ? 0x6000_0000 : 0x4100_0000
        let alternate = wakeResult != nil && data.u32(0) == (high | echo)
        guard alternate || data.u32(0) == echo else { return false }
        if redraw {
            // D16AP skips one ID across power-off. Do not count it as a frame.
            guard sequence == beginSequence, wakeModeResult == 0, !repeatIRQ,
                  fields == ReplyFields(word4: alternate ? 0xF812_FDC7 : 0, word36: 0),
                  data.u32(52) == 1, data.u32(56) == 1, data.u32(60) == 1, data.u32(68) == 2,
                  let previousSwap, previousSwap.id <= UInt32.max - 2, data.u32(64) == previousSwap.id + 2
            else { return false }
        } else if operation == .swapBegin, redrawIndex == 1 {
            guard sequence == beginSequence, wakeModeResult == 0, !alternate,
                  fields == ReplyFields(word4: 0, word36: 0),
                  data.u64(52) == 0, data.u32(60) == 0, data.u32(68) == 0,
                  let previousSwap, previousSwap.id < UInt32.max, data.u32(64) == previousSwap.id + 1
            else { return false }
        } else if operation == .swapBegin, let index = redrawIndex, index >= 2 {
            guard series.rawValue == 2, sequence == beginSequence, wakeModeResult == 0, repeatIRQ,
                  !alternate, fields == ReplyFields(word4: 0, word36: 0),
                  let previousSwap, previousSwap.id < UInt32.max, data.u32(64) == previousSwap.id + 1
            else { return false }
            if index == 2 {
                // Compare the inline value only. The caller supplies the
                // actual layer and the last word has no known meaning.
                guard data.u64(52) == earlierSwaps.last?.layer.surface.address, data.u32(60) == 0x1C1 else { return false }
            } else {
                guard data.u64(52) == 0, data.u32(60) == 0x1C0, data.u32(68) == 0x100 else { return false }
            }
        } else if afterRedraw && operation == .hpd {
            // Byte 52 is the connection flag. Preserve the other
            // bytes independently, including bit 16 on the second redraw.
            guard sequence == beginSequence + 3, priorCount + 1 == redrawSeries?.rawValue,
                  wakeModeResult == 0, endResult == 0, redrawHPD == nil,
                  fields == ReplyFields(word4: alternate ? 0xF812_FDC7 : 0, word36: 0),
                  data.u32(52) == (redrawIndex == 1 ? 0x10001 : 1),
                  data.u32(56) == 1, data.u32(60) == 1 else { return false }
        } else if afterRedraw {
            // The mode lists echo the high header bits and field pair
            // of the HPD reply immediately before them.
            guard let redrawHPD, fields == redrawHPD.fields,
                  data.u32(0) == ((redrawHPD.header & 0xFF00_0000) | echo),
                  sequence == beginSequence + (operation == .timing ? 4 : 5) else { return false }
        } else if wakeResult != nil {
            guard wakeResult == 0, fields == ReplyFields(word4: alternate ? .max : 0, word36: 0) else { return false }
            switch operation {
            case .hpd:
                guard sequence == beginSequence + 6, data.u32(52) <= 1 else { return false }
            case .timing, .color:
                guard fields == wakeHPDFields, sequence == beginSequence + (operation == .timing ? 7 : 8) else { return false }
            default: return false
            }
        } else if offResult != nil {
            guard operation == .hpd, offResult == 0, sequence == beginSequence + 4,
                  data.u32(52) & 0xFFFF_FF00 == (repeatIRQ ? 0 : 0x100) else { return false }
            // These pairs were observed after shutdown. Keep the opaque
            // fields separate from the returned connection and counts.
            if repeatIRQ {
                guard fields.word4 == .max, fields.word36 == 0x6254_09CB || fields.word36 == 0xAD78_F7E6 else { return false }
            } else if fields != ReplyFields(word4: 0, word36: 0) { return false }
        } else if swapID != nil, operation == .timing || operation == .color {
            guard fields == finalHPDFields else { return false }
        } else if repeatIRQ && operation == .hpd {
            guard swapID != nil, fields == ReplyFields(word4: 0x438, word36: 0x438) else { return false }
        } else if fields.word4 != (repeatIRQ ? 0x100 : 0) || fields.word36 != 0 { return false }
        switch operation {
        case .hpd:
            guard data[52] <= 1 else { return false }
            let value = HPD(result: data.u32(40), connected: data[52] == 1,
                            timingCount: data.u32(56), colorCount: data.u32(60))
            if afterRedraw {
                redrawHPD = .init(header: data.u32(0), word52: data.u32(52), fields: fields, hpd: value)
            } else if wakeResult != nil {
                wakeHPDHeader = data.u32(0)
                wakeHPD = value
                wakeHPDFields = fields
            } else if swapID == nil {
                hpd = value
            } else {
                if offResult != nil { offHPDWord52 = data.u32(52) }
                finalHPD = value
                finalHPDFields = fields
            }
            phase = .queried
        case .timing:
            guard data.u32(52) == 1 else { return false }
            let value = Timing(valid: data.u32(56), width: data.u32(60), height: data.u32(64),
                               fpsRaw: data.u32(68), word4: data.u32(72), word5: data.u32(76))
            if afterRedraw {
                guard value.matchesDisplay(wakeTiming) else { return false }
                redrawTiming = value
            } else if wakeResult != nil { wakeTiming = value }
            else if swapID == nil { timing = value }
            else { finalTiming = value }
            phase = .timingReply
        case .color:
            guard data.u32(52) == 1 else { return false }
            let value = Color(valid: data.u32(56), colorimetry: data.u32(60), eotf: data.u32(64),
                              encoding: data.u32(68), bpp: data.u32(72), word5: data.u32(76))
            if afterRedraw {
                guard value.matchesDisplay(wakeColor) else { return false }
                redrawColor = value
            } else if wakeResult != nil { wakeColor = value }
            else if swapID == nil { color = value }
            else { finalColor = value }
            phase = .colorReply
        case .swapBegin:
            guard previousSwap?.id != data.u32(64), !earlierSwaps.contains(where: { $0.id == data.u32(64) }) else { return false }
            if redraw { wakeBeginHeader = data.u32(0) }
            beginWord4 = data.u32(4)
            swapID = data.u32(64)
            phase = .swapBegun
        case .panelOn, .panelOff, .setMode, .swapLayer, .swapEnd: return false
        }
        return true
    }

    private var disconnectedAfterOff: Bool {
        previousSwap != nil && priorCount + 1 == series.rawValue &&
            powerResult == 0 && hpd?.connected == true && modeResult == 0 && endResult == 0 &&
            offResult == 0 && offFields == ReplyFields(word4: 0, word36: .max) &&
            finalHPD == HPD(result: 0, connected: false, timingCount: 0, colorCount: 0)
    }

    enum HPDCheck { case afterPair, afterRedraw }

    func canPost(_ op: Operation, hpdCheck: HPDCheck? = nil) -> Bool {
        if let hpdCheck {
            guard op == .hpd, phase == .endReply, completed != nil else { return false }
            switch hpdCheck {
            case .afterPair: return priorCount == 1 && series.rawValue > 2
            case .afterRedraw: return redrawIndex != nil && priorCount + 1 == redrawSeries?.rawValue
            }
        }
        return switch (phase, op) {
        case (.announced, .panelOn), (.announced, .hpd): sequence == 0
        case (.powerReply, .hpd): sequence == 1 && powerResult == 0
        case (.queried, .panelOn): sequence == beginSequence + 4 && disconnectedAfterOff
        case (.queried, .timing) where redrawHPD != nil:
            sequence == beginSequence + 3 && redrawHPD?.hpd == HPD(result: 0, connected: true, timingCount: 1, colorCount: 1)
        case (.timingReply, .color) where redrawHPD != nil:
            sequence == beginSequence + 4 && redrawTiming?.matchesDisplay(wakeTiming) == true && redrawHPD?.hpd.colorCount == 1
        case (.queried, .timing) where wakeResult != nil:
            sequence == beginSequence + 6 && wakeResult == 0 &&
                wakeHPD == HPD(result: 0, connected: true, timingCount: 1, colorCount: 1)
        case (.timingReply, .color) where wakeResult != nil:
            sequence == beginSequence + 7 && wakeTiming?.valid == 1 && wakeHPD?.colorCount == 1
        case (.queried, .timing) where swapID != nil:
            sequence == beginSequence + 3 && finalHPD?.connected == true && finalHPD?.timingCount == 1
        case (.timingReply, .color) where swapID != nil:
            sequence == beginSequence + 4 && finalTiming != nil && finalHPD?.colorCount == 1
        case (.queried, .timing):
            sequence == 2 && powerResult == 0 && hpd?.connected == true && hpd?.timingCount == 1
        case (.timingReply, .color): sequence == 3 && hpd?.colorCount == 1
        case (.colorReply, .setMode) where wakeResult != nil:
            sequence == beginSequence + 8 && disconnectedAfterOff && wakeResult == 0 &&
                wakeHPD == HPD(result: 0, connected: true, timingCount: 1, colorCount: 1) &&
                wakeTiming?.matchesDisplay(timing) == true && wakeColor?.matchesDisplay(color) == true
        case (.colorReply, .setMode): sequence == 4 && timing?.valid == 1 && color?.valid == 1
        case (.modeReply, .swapBegin) where redrawSeries != nil: beforeRedraw && completed != nil
        case (.modeReply, .swapBegin): sequence == 5 && modeResult == 0
        case (.endReply, .swapBegin) where redrawIndex != nil:
            priorCount + 1 < (redrawSeries?.rawValue ?? 0) && completed != nil
        case (.endReply, .swapBegin), (.colorReply, .swapBegin): priorCount + 1 < series.rawValue && completed != nil
        case (.endReply, .hpd): priorCount + 1 == series.rawValue && completed != nil
        case (.offReply, .hpd):
            sequence == beginSequence + 3 && offResult == 0 && offFields == ReplyFields(word4: 0, word36: .max)
        case (.wakeReply, .hpd):
            sequence == beginSequence + 5 && disconnectedAfterOff && wakeResult == 0 &&
                wakeFields == ReplyFields(word4: .max, word36: .max)
        case (.endReply, .panelOff):
            priorCount + 1 == series.rawValue && completed != nil && powerResult == 0 && modeResult == 0
        case (.swapBegun, .swapLayer): sequence == beginSequence && swapID != nil && color?.bpp == 32
        case (.layerReply, .swapEnd): sequence == beginSequence + 1 && layerResult == 0
        default: false
        }
    }

    // At most one outstanding command for display 0. Both rings must be idle.
    mutating func post(_ op: Operation, in rings: UnsafeMutableRawBufferPointer, layer input: VPhoneDCPBootLayer? = nil,
                       repeatIRQ: Bool = false, hpdCheck: HPDCheck? = nil) -> Bool {
        let bytes = UnsafeRawBufferPointer(rings)
        guard opening == .iBoot, canPost(op, hpdCheck: hpdCheck), (op == .swapLayer) == (input != nil),
              let service, let tx, let rx, op != .swapBegin || phase != .colorReply || repeatIRQ,
              !repeatIRQ || (op == .swapBegin && previousSwap != nil && !beforeRedraw),
              op != .swapBegin || (redrawIndex ?? 0) < 1 || repeatIRQ,
              tx.blockSize == 64, rx.blockSize == 64, let readCursor,
              rx.empty(in: bytes, cursor: readCursor) else { return false }
        let payload: Data
        let nextPhase: Phase
        switch op {
        case .panelOn:
            payload = Data([1])
            // A second power request must not replace the original result.
            nextPhase = phase == .queried ? .requestingWake : .requestingPower
        case .panelOff:
            payload = Data([0])
            nextPhase = .requestingOff
        case .setMode:
            guard let timing = wakeResult == nil ? timing : wakeTiming,
                  let color = wakeResult == nil ? color : wakeColor else { return false }
            // Echo the records returned by this display, including the
            // trailing words. The board's canvas is independent of them.
            let words = [timing.valid, timing.width, timing.height, timing.fpsRaw, timing.word4, timing.word5,
                         color.valid, color.colorimetry, color.eotf, color.encoding, color.bpp, color.word5]
            var record = Data(count: words.count * 4)
            for (i, value) in words.enumerated() { record.putLE(value, at: 4 * i) }
            payload = record
            nextPhase = .settingMode
        case .hpd, .timing, .color, .swapBegin:
            payload = Data()
            nextPhase = .querying
        case .swapLayer:
            guard let input, let timing, input.surface.width == timing.width, input.surface.height == timing.height
            else { return false }
            payload = input.payload
            nextPhase = .settingLayer
        case .swapEnd:
            payload = Data(count: 12)
            nextPhase = .endingSwap
        }
        let length = 16 + payload.count
        var entry = Data(count: 60 + length)
        entry.putLE(UInt32(0x2050_4F49), at: 0)
        entry.putLE(UInt32(entry.count - 16), at: 4)
        entry.putLE(service.channel, at: 8)
        entry.putLE(Self.commandHeader(sequence + 1), at: 16)
        entry.putLE(UInt32(4 + length), at: 32)
        entry[36] = 4
        entry[37] = 0x10
        entry.putLE(UInt16(0xC0), at: 38)
        entry.putLE(UInt16(1), at: 48)
        if nextPhase == .querying { entry.putLE(UInt32(0x11C), at: 52) }
        // Four bytes of return status precede the inline command.
        entry.putLE(op.opcode, at: 60)
        entry.putLE(UInt32(length), at: 64)
        entry.replaceSubrange(76 ..< entry.count, with: payload)
        guard let next = tx.publish(entry, at: writeCursor, in: rings) else { return false }
        // Archive only after publication. A busy ring must leave the
        // successfully acknowledged layer and all its results intact.
        if op == .swapBegin, let completed {
            if let checkedPair {
                pairModes = checkedPair
                finalHPD = nil
                finalHPDFields = nil
                finalTiming = nil
                finalColor = nil
            }
            if let previousSwap { earlierSwaps.append(previousSwap) }
            previousSwap = completed
            self.repeatIRQ = repeatIRQ
            swapID = nil
            beginWord4 = nil
            layerWord4 = nil
            layer = nil
            layerResult = nil
            endResult = nil
            endFields = nil
        }
        if next < writeCursor { txWraps.append(.init(sequence: sequence + 1, from: writeCursor, to: next)) }
        writeCursor = next
        if let input { layer = input }
        sequence += 1
        query = nextPhase == .querying ? op : nil
        phase = nextPhase
        return true
    }

    /// Narrow decoder for the announcement observed on this endpoint.
    /// The two OSSerializeBinary entries have a fixed shape. Never use
    /// the advertised counts to allocate or deserialize host objects.
    struct Service: Encodable {
        let name: String
        let channel: UInt32
        let interfaceID: UInt64
        let hasDescriptorManager: Bool

        init?(_ packet: Ring.Packet, opening: Opening) {
            let body = packet.body
            guard packet.type == 0, body.startIndex == 0 else { return nil }
            switch opening {
            case .reference:
                guard body.count == 116, body[0] == 0, body.u32(4) == 108 else { return nil }
            case .iBoot:
                // EPIC v2, v4 subheader, report 0x30.
                guard body.count == 132, body[0] == 2, body.u32(16) == 92,
                      body.u32(20) == 0x0030_0004 else { return nil }
            }
            let data = Data(body.suffix(92))
            guard let end = data[..<32].firstIndex(of: 0),
                  data[..<end].elementsEqual("disp0-service".utf8),
                  data.u32(32) == 0xD3, data.u32(36) == 0x8100_0002,
                  data.u32(40) == 0x0900_000C, data[44 ..< 56].elementsEqual("interface-id".utf8),
                  data.u32(56) == 0x0400_0040,
                  data.u32(68) == 0x0900_000F, data[72 ..< 87].elementsEqual("ep-has-desc-mgr".utf8),
                  data.u32(88) & ~1 == 0x8B00_0000 else { return nil }
            name = String(decoding: data[..<end], as: UTF8.self)
            channel = packet.channel
            interfaceID = data.u64(60)
            hasDescriptorManager = data.u32(88) & 1 != 0
        }
    }

    /// Descriptor units are always 64 bytes. The capacity at the start
    /// of each ring determines the spacing of its three header fields.
    struct Ring: Encodable {
        let offset, size, blockSize, capacity: Int
        var extent: Range<Int> { offset ..< offset + size }
        var dataOffset: Int { offset + 3 * blockSize }

        init?(_ word: UInt64, _ bytes: UnsafeRawBufferPointer) {
            offset = Int(word >> 32 & 0xFFFF) * VPhoneDCPAFK.blockSize
            size = Int(word >> 16 & 0xFFFF) * VPhoneDCPAFK.blockSize
            guard bytes.count == VPhoneDCPAFK.bufferSize, size >= 4 * VPhoneDCPAFK.blockSize,
                  offset <= bytes.count - size else { return nil }
            capacity = Self.read(bytes, offset)
            let header = size - capacity
            guard header == 3 * 64 || header == 3 * 128 else { return nil }
            blockSize = header / 3
            guard capacity >= blockSize, capacity.isMultiple(of: blockSize), empty(in: bytes) else { return nil }
        }

        private static func read(_ bytes: UnsafeRawBufferPointer, _ index: Int) -> Int {
            Int(UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: index, as: UInt32.self)))
        }

        struct Cursors: Encodable {
            let reader, writer: Int
        }

        func cursors(in bytes: UnsafeRawBufferPointer) -> Cursors? {
            guard bytes.count == VPhoneDCPAFK.bufferSize, Self.read(bytes, offset) == capacity else { return nil }
            let reader = Self.read(bytes, offset + blockSize)
            let writer = Self.read(bytes, offset + 2 * blockSize)
            guard reader < capacity, writer < capacity, reader.isMultiple(of: blockSize),
                  writer.isMultiple(of: blockSize) else { return nil }
            return .init(reader: reader, writer: writer)
        }

        func empty(in bytes: UnsafeRawBufferPointer, cursor: Int = 0) -> Bool {
            guard let pair = cursors(in: bytes) else { return false }
            return pair.reader == cursor && pair.writer == cursor
        }

        func publish(_ entry: Data, at cursor: Int, in bytes: UnsafeMutableRawBufferPointer) -> Int? {
            guard empty(in: UnsafeRawBufferPointer(bytes), cursor: cursor),
                  entry.startIndex == 0, (16 ..< capacity).contains(entry.count),
                  entry.u32(0) == 0x2050_4F49, entry.u32(4) == entry.count - 16 else { return nil }
            let stride = (entry.count + blockSize - 1) / blockSize * blockSize
            let restart = stride > capacity - cursor
            // AFK repeats the header at the head when the payload would
            // cross the end. Reserve an empty block and check both copies
            // before mutating any shared byte.
            guard stride < (restart ? cursor : capacity) else { return nil }
            let position = restart ? 0 : cursor
            let start = dataOffset + position, next = (position + stride) % capacity
            if restart {
                let end = dataOffset + cursor
                entry.prefix(16).copyBytes(to: UnsafeMutableRawBufferPointer(rebasing: bytes[end ..< end + 16]))
            }
            entry.copyBytes(to: UnsafeMutableRawBufferPointer(rebasing: bytes[start ..< start + entry.count]))
            bytes.storeBytes(of: UInt32(next).littleEndian, toByteOffset: offset + 2 * blockSize, as: UInt32.self)
            return next
        }

        struct Packet {
            let channel, type: UInt32
            let body: Data
            let next: Int
        }

        func peek(_ bytes: UnsafeRawBufferPointer, cursor: Int) -> Packet? {
            guard let pair = cursors(in: bytes), pair.reader == cursor, cursor != pair.writer else { return nil }
            let original = dataOffset + cursor
            let size = Self.read(bytes, original + 4)
            guard Self.read(bytes, original) == 0x2050_4F49, size <= capacity - 16 else { return nil }
            let restart = size + 16 > capacity - cursor
            if restart {
                guard pair.writer < cursor,
                      bytes[original ..< original + 16].elementsEqual(bytes[dataOffset ..< dataOffset + 16]) else { return nil }
            }
            let position = restart ? 0 : cursor
            let start = dataOffset + position
            let end = start + 16
            let stride = (size + 16 + blockSize - 1) / blockSize * blockSize
            let available = (pair.writer + capacity - position) % capacity
            guard stride <= available else { return nil }
            return Packet(channel: UInt32(Self.read(bytes, start + 8)), type: UInt32(Self.read(bytes, start + 12)),
                          body: Data(bytes[end ..< end + size]), next: (position + stride) % capacity)
        }

        fileprivate func consume(_ packet: Packet, in bytes: UnsafeMutableRawBufferPointer) {
            bytes.storeBytes(of: UInt32(packet.next).littleEndian, toByteOffset: offset + blockSize, as: UInt32.self)
        }
    }
}
