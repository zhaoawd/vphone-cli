import Foundation
import Hypervisor

/// Execute one digest-checked ASC image in its own VM.
/// The host mapping is non-executable. Any mixed or partial guest pages
/// remain read-only and non-executable.
enum VPhoneASCEntry {
    enum Mode: String {
        case first = "entry", setup, permissions, lock, tables, memory
        case gfxVectors = "vectors", gfxTuning = "tuning", gfxNested = "nested"
        case gfxEnter = "enter", gfxStack = "stack", gfxExit = "exit", gfxReturn = "return"
        case gfxDispatch = "dispatch", gfxRestrict = "restrict", gfxStackPage = "stack-page", gfxShadow = "shadow"
        case gfxShadowFault = "shadow-fault"
        case gfxWrapperInput = "wrapper-input", gfxCPUInput = "cpu-input"
        case gfxMMIOMap = "mmio-map"
        case gfxASCControl = "asc-control", gfxASCTimer = "asc-timer", gfxASCIPI = "asc-ipi"
        case gfxASCMailbox = "asc-mailbox", gfxASCAON0 = "asc-aon0", gfxASCAON1 = "asc-aon1"
        case gfxASCCPU = "asc-cpu", gfxASCSVC = "asc-svc", gfxASCFIFO = "asc-fifo"
        case gfxASCReceive = "asc-receive", gfxASCReply = "asc-reply"
        case gfxASCHeld = "asc-held", gfxASCIRQ = "asc-irq", gfxASCClaimRead = "asc-claim-read"
        case gfxASCEvent = "asc-event", gfxASCAdjacent = "asc-adjacent"
        case gfxASCStatus = "asc-status", gfxASCInbox = "asc-inbox"
        case gfxMapCounter = "map-counter", gfxMapStatus = "map-status", gfxMapSend = "map-send"
        case gfxMapReply = "map-reply", gfxMapVector = "map-vector"
        case linked, relocated, mapped, icestorm, aligned, control, timer, ipi, mailbox, aon0, aon1
        case display, exclusive, fifo, reply, wake, irq, event, event165, event166, edge165, edge166, abort
        case panel, snapshot, exchange, allocation, heap, heapPeer = "heap-peer", heap165, heap166
        case delayed165, delayed166, ack165, ack166, adjacent, inbox, epmap
        case servicesEdge = "services-edge", services, buffers, ioreport, power, syslog, logs
        case ep32, ep55, shared, start
        case bootDisplay = "boot-display", bootMailbox = "boot-mailbox", bootIO = "boot-io"
        case bootWake = "boot-wake", systemWake = "system-wake", iomfbWake = "iomfb-wake"
        case smcInit = "smc-init", afkBuffer = "afk-buffer", afkStart = "afk-start"
        case afkDiscover = "afk-discover", afkIBoot = "afk-iboot", afkHPD = "afk-hpd"
        case afkPanel = "afk-panel", panelPMGR = "panel-pmgr"
        case pipeA0 = "pipe-a0", pipeE4 = "pipe-e4", pipeEmpty = "pipe-empty"
        case pipeCanvas = "pipe-canvas", pipeIdle = "pipe-idle", pipeBlank = "pipe-blank"
        case pipeTunables = "pipe-tunables", pipeReadback = "pipe-readback", pipeZero = "pipe-zero"
        case pipeSnapshot = "pipe-snapshot", pipeTables = "pipe-tables", pipeBlocks = "pipe-blocks"
        case pioBusy = "pio-busy", pioIdle = "pio-idle", pioSecond = "pio-second", pioThird = "pio-third"
        case adsZero = "ads-zero", adsExpected = "ads-expected"
        case pipeRestore = "pipe-restore", pipeProgram = "pipe-program"
        case resetHeld = "reset-held", resetClear = "reset-clear"
        case m3Setup = "m3-setup", m3Zero = "m3-zero", m3Eight = "m3-eight"
        case m3PMGR = "m3-pmgr", m3PTD = "m3-ptd"
        case gp13Zero = "gp13-zero", gp13One = "gp13-one", gp13PMGR = "gp13-pmgr"
        case dsiSetup = "dsi-setup", dsiHeld = "dsi-held", dsiWaiting = "dsi-waiting"
        case dsiPartial = "dsi-partial", dsiStop = "dsi-stop", dsiPorts = "dsi-ports"
        case gp12Zero = "gp12-zero", gp12One = "gp12-one", gp12Empty = "gp12-empty"
        case gp12Wake = "gp12-wake", gp12Timer = "gp12-timer"
        case nextGP13Zero = "gp13-next-zero", nextGP13One = "gp13-next-one"
        case panelData = "panel-data", panelEmpty = "panel-empty", panelShort = "panel-short"
        case panelSecond = "panel-second", panelZeros = "panel-zeros"
        case panelEmptyCycle = "panel-empty-cycle", panelShortCycle = "panel-short-cycle"
        case panelEmptyWait = "panel-empty-wait", panelShortWait = "panel-short-wait"
        case panelEmptyZero = "panel-empty-gp13-zero", panelShortZero = "panel-short-gp13-zero"
        case panelEmptyOne = "panel-empty-gp13-one", panelShortOne = "panel-short-gp13-one"
        case panelEmptyGP12Zero = "panel-empty-gp12-zero", panelShortGP12Zero = "panel-short-gp12-zero"
        case panelEmptyGP12One = "panel-empty-gp12-one", panelShortGP12One = "panel-short-gp12-one"
        case panelEmptyHPD = "panel-empty-hpd", panelShortHPD = "panel-short-hpd"
        case panelEmptyModes = "panel-empty-modes", panelShortModes = "panel-short-modes"
        case panelHPD = "panel-hpd", panelTiming = "panel-timing", panelModes = "panel-modes"
        case panelModeLimit = "panel-mode-limit", panelSetMode = "panel-set-mode"
        case modeWrites = "mode-writes", modeFirst = "mode-first", modeDSI = "mode-dsi", modeReady = "mode-ready"
        case swapBegin = "swap-begin", swapLayer = "swap-layer", swapEnd = "swap-end"
        case swapSelect = "swap-select", swapNotify = "swap-notify"
        case plane = "plane", planeLow = "plane-low", planeHigh = "plane-high", planePitch = "plane-pitch"
        case swapTables = "swap-tables", swapLTM = "swap-ltm"
        case swapFirst = "swap-first", swapWrites = "swap-writes"
        case swapReturn = "swap-return", swapPending = "swap-pending"
        case swapStatus = "swap-status", swapCrop = "swap-crop"
        case secondBegin = "second-begin", secondLayer = "second-layer"
        case secondSame = "second-same", secondNew = "second-new"
        case secondTimer = "second-timer"
        case displayIRQ = "display-irq", displayZero = "display-zero"
        case displayBit3 = "display-bit3", displayBit10 = "display-bit10", displayBit11 = "display-bit11"
        case displayBit20 = "display-bit20", displayBit30 = "display-bit30", displayBit31 = "display-bit31"
        case displayDSI = "display-dsi", displayRequest = "display-request"
        case displayPlane = "display-plane", displayTables = "display-tables", displayReturned = "display-returned"
        case displayNew = "display-new", displaySame = "display-same"
        case displayThird = "display-third", displayThirdZero = "display-third-zero"
        case displayThirdIRQ = "display-third-irq", displayCycle = "display-cycle"
        case displayStream = "display-stream", displayHPD = "display-hpd", displayModes = "display-modes"
        case displayResume = "display-resume", displayOff = "display-off", displayOffTimer = "display-off-timer"
        case displayOffZero = "display-off-zero", displayOffIRQ = "display-off-irq", displayOffRead = "display-off-read"
        case displayOffControls = "display-off-controls", displayOffStatus = "display-off-status"
        case displayOffDSI = "display-off-dsi", displayOffMode = "display-off-mode"
        case displayOffMasks = "display-off-masks", displayOffBankZero = "display-off-bank-zero"
        case displayOffBankIdle = "display-off-bank-idle", displayOffBankTimer = "display-off-bank-timer"
        case displayOffBankEcho = "display-off-bank-echo", displayOffBankPrior = "display-off-bank-prior"
        case displayOffBankControl = "display-off-bank-control"
        case displayOffBankWrites = "display-off-bank-writes"
        case displayOffM3Zero = "display-off-m3-zero", displayOffM3Echo = "display-off-m3-echo"
        case displayOffM3Cycle = "display-off-m3-cycle"
        case displayOffTableFirst = "display-off-table-first", displayOffTableLast = "display-off-table-last"
        case displayOffTableZero = "display-off-table-zero"
        case displayOffTailZero = "display-off-tail-zero"
        case displayOffLink = "display-off-link"
        case displayOffLinkTimer = "display-off-link-timer"
        case displayOffSleep = "display-off-sleep"
        case displayOffPorts = "display-off-ports"
        case displayOffAV = "display-off-av"
        case displayOffAVReset = "display-off-av-reset", displayOffAVPulse = "display-off-av-pulse"
        case displayOffAVCycle = "display-off-av-cycle", displayOffAVWait = "display-off-av-wait"
        case displayOffGP13 = "display-off-gp13"
        case displayOffGP13Zero = "display-off-gp13-zero", displayOffGP13One = "display-off-gp13-one"
        case displayOffGP12Zero = "display-off-gp12-zero", displayOffGP12One = "display-off-gp12-one"
        case displayOffSelect = "display-off-select", displayOffNotify = "display-off-notify"
        case displayOffReply = "display-off-reply", displayOffHPD = "display-off-hpd"
        case displayOffHPDPending = "display-off-hpd-pending"
        case displayOffOn = "display-off-on"
        case displayOffOnPMGR = "display-off-on-pmgr"
        case displayOffOnSelect = "display-off-on-select"
        case displayOffOnNotify = "display-off-on-notify"
        case displayOffOnRead = "display-off-on-read"
        case displayOffOnWrites = "display-off-on-writes"
        case displayOffOnRestore = "display-off-on-restore"
        case displayOffOnSwap = "display-off-on-swap"
        case displayOffOnProgram = "display-off-on-program"
        case displayOffOnSize = "display-off-on-size"
        case displayOffOnACD38 = "display-off-on-acd38"
        case displayOffOnACD7C = "display-off-on-acd7c"
        case displayOffOnTables = "display-off-on-tables"
        case displayOffOnPower = "display-off-on-power"
        case displayOffOnHeld = "display-off-on-held"
        case displayOffOnClear = "display-off-on-clear"
        case displayOffOnZero = "display-off-on-zero"
        case displayOffOnEight = "display-off-on-eight"
        case displayOffOnTiming = "display-off-on-timing"
        case displayOffOnGP13 = "display-off-on-gp13"
        case displayOffOnGP13Zero = "display-off-on-gp13-zero"
        case displayOffOnGP13One = "display-off-on-gp13-one"
        case displayOffOnReply = "display-off-on-reply"
        case displayOffOnHPDPending = "display-off-on-hpd-pending"
        case displayOffOnHPD = "display-off-on-hpd"
        case displayOffOnTimingsPending = "display-off-on-timings-pending"
        case displayOffOnColorsPending = "display-off-on-colors-pending"
        case displayOffOnModes = "display-off-on-modes"
        case displayOffOnSet = "display-off-on-set"
        case displayOffOnDSIZero = "display-off-on-dsi-zero"
        case displayOffOnGP12 = "display-off-on-gp12"
        case displayOffOnGP12Zero = "display-off-on-gp12-zero"
        case displayOffOnGP12One = "display-off-on-gp12-one"
        case displayOffOnNextGP13 = "display-off-on-next-gp13"
        case displayOffOnNextGP13Zero = "display-off-on-next-gp13-zero"
        case displayOffOnNextGP13One = "display-off-on-next-gp13-one"
        case displayOffOnPanelSetup = "display-off-on-panel-setup"
        case displayOffOnPanelCommand = "display-off-on-panel-command"
        case displayOffOnPanelBounds = "display-off-on-panel-bounds"
        case displayOffOnPanelOn = "display-off-on-panel-on"
        case displayOffOnModeWrites = "display-off-on-mode-writes"
        case displayOffOnModeFirst = "display-off-on-mode-first"
        case displayOffOnModePending = "display-off-on-mode-pending"
        case displayOffOnModeReply = "display-off-on-mode-reply"
        case displayOffOnBeginPending = "display-off-on-begin-pending"
        case displayOffOnLayerPending = "display-off-on-layer-pending"
        case displayOffOnLayer = "display-off-on-layer"
        case displayOffOnPlane = "display-off-on-plane"
        case displayOffOnFrameWrites = "display-off-on-frame-writes"
        case displayOffOnFrameFirst = "display-off-on-frame-first"
        case displayOffOnFramePending = "display-off-on-frame-pending"
        case displayOffOnFrame = "display-off-on-frame"
        case displayOffOnNextIdle = "display-off-on-next-idle"
        case displayOffOnNextZero = "display-off-on-next-zero"
        case displayOffOnNextIRQ = "display-off-on-next-irq"
        case displayOffOnNextWrites = "display-off-on-next-writes"
        case displayOffOnNextPending = "display-off-on-next-pending"
        case displayOffOnNext = "display-off-on-next"
        case displayOffOnFrames = "display-off-on-frames"
        case displayOffOnRedrawHPDPending = "display-off-on-redraw-hpd-pending"
        case displayOffOnRedrawHPD = "display-off-on-redraw-hpd"
        case displayOffOnRedrawTimingsPending = "display-off-on-redraw-timings-pending"
        case displayOffOnRedrawColorsPending = "display-off-on-redraw-colors-pending"
        case displayOffOnRedrawModes = "display-off-on-redraw-modes"

        private static let redrawQueries: [Self] = [.displayOffOnRedrawHPDPending, .displayOffOnRedrawHPD,
                                                    .displayOffOnRedrawTimingsPending, .displayOffOnRedrawColorsPending,
                                                    .displayOffOnRedrawModes]
        private static let nextModes: [Self] = [.displayOffOnNextIdle, .displayOffOnNextZero, .displayOffOnNextIRQ,
                                                .displayOffOnNextWrites, .displayOffOnNextPending, .displayOffOnNext,
                                                .displayOffOnFrames] + redrawQueries
        private static let redrawModes: [Self] = [.displayOffOnBeginPending, .displayOffOnLayerPending, .displayOffOnLayer,
                                                  .displayOffOnPlane, .displayOffOnFrameWrites, .displayOffOnFrameFirst,
                                                  .displayOffOnFramePending, .displayOffOnFrame] + nextModes

        private static let streams: [Self] = [.displayStream, .displayHPD, .displayModes, .displayResume,
                                              .displayOff, .displayOffTimer, .displayOffZero, .displayOffIRQ,
                                              .displayOffRead, .displayOffControls, .displayOffStatus,
                                              .displayOffDSI, .displayOffMode, .displayOffMasks,
                                              .displayOffBankZero, .displayOffBankIdle, .displayOffBankTimer,
                                              .displayOffBankEcho, .displayOffBankPrior, .displayOffBankControl,
                                              .displayOffBankWrites, .displayOffM3Zero, .displayOffM3Echo, .displayOffM3Cycle,
                                              .displayOffTableFirst, .displayOffTableLast, .displayOffTableZero,
                                              .displayOffTailZero, .displayOffLink, .displayOffLinkTimer, .displayOffSleep,
                                              .displayOffPorts, .displayOffAV, .displayOffAVReset, .displayOffAVPulse,
                                              .displayOffAVCycle, .displayOffAVWait, .displayOffGP13,
                                              .displayOffGP13Zero, .displayOffGP13One,
                                              .displayOffGP12Zero, .displayOffGP12One,
                                              .displayOffSelect, .displayOffNotify, .displayOffReply,
                                              .displayOffHPDPending, .displayOffHPD, .displayOffOn, .displayOffOnPMGR,
                                              .displayOffOnSelect, .displayOffOnNotify, .displayOffOnRead, .displayOffOnWrites,
                                              .displayOffOnRestore, .displayOffOnSwap, .displayOffOnProgram, .displayOffOnSize,
                                              .displayOffOnACD38, .displayOffOnACD7C, .displayOffOnTables,
                                              .displayOffOnPower, .displayOffOnHeld, .displayOffOnClear,
                                              .displayOffOnZero, .displayOffOnEight, .displayOffOnTiming,
                                              .displayOffOnGP13, .displayOffOnGP13Zero, .displayOffOnGP13One,
                                              .displayOffOnReply, .displayOffOnHPDPending, .displayOffOnHPD,
                                              .displayOffOnTimingsPending, .displayOffOnColorsPending, .displayOffOnModes,
                                              .displayOffOnSet, .displayOffOnDSIZero, .displayOffOnGP12,
                                              .displayOffOnGP12Zero, .displayOffOnGP12One, .displayOffOnNextGP13,
                                              .displayOffOnNextGP13Zero, .displayOffOnNextGP13One, .displayOffOnPanelSetup,
                                              .displayOffOnPanelCommand, .displayOffOnPanelBounds, .displayOffOnPanelOn,
                                              .displayOffOnModeWrites, .displayOffOnModeFirst,
                                              .displayOffOnModePending, .displayOffOnModeReply] + redrawModes
        static let gfx: [Self] = [.first, .setup, .permissions, .lock, .tables, .memory,
                                  .gfxVectors, .gfxTuning, .gfxNested, .gfxEnter, .gfxStack, .gfxExit,
                                  .gfxReturn, .gfxDispatch, .gfxRestrict, .gfxStackPage, .gfxShadow, .gfxShadowFault,
                                  .gfxWrapperInput, .gfxCPUInput, .gfxMMIOMap, .gfxASCControl, .gfxASCTimer,
                                  .gfxASCIPI, .gfxASCMailbox, .gfxASCAON0, .gfxASCAON1,
                                  .gfxASCCPU, .gfxASCSVC, .gfxASCFIFO, .gfxASCReceive, .gfxASCReply,
                                  .gfxASCHeld, .gfxASCIRQ, .gfxASCClaimRead,
                                  .gfxASCEvent, .gfxASCAdjacent, .gfxASCStatus, .gfxASCInbox,
                                  .gfxMapCounter, .gfxMapStatus, .gfxMapSend, .gfxMapReply, .gfxMapVector]
        static let dcp: [Self] = [.first, .setup, .linked, .relocated, .mapped, .icestorm, .aligned,
                                  .control, .timer, .ipi, .mailbox, .aon0, .aon1, .display, .exclusive,
                                  .fifo, .reply, .wake, .irq, .event, .event165, .event166, .edge165, .edge166, .abort,
                                  .panel, .snapshot, .exchange, .allocation, .heap, .heapPeer, .heap165, .heap166,
                                  .delayed165, .delayed166, .ack165, .ack166, .adjacent, .inbox, .epmap,
                                  .servicesEdge, .services, .buffers, .ioreport, .power, .syslog, .logs,
                                  .ep32, .ep55, .shared, .start, .bootDisplay, .bootMailbox, .bootIO,
                                  .bootWake, .systemWake, .iomfbWake, .smcInit,
                                  .afkBuffer, .afkStart, .afkDiscover, .afkIBoot, .afkHPD, .afkPanel, .panelPMGR,
                                  .pipeA0, .pipeE4, .pipeEmpty, .pipeCanvas, .pipeIdle, .pipeBlank, .pipeTunables,
                                  .pipeReadback, .pipeZero, .pipeSnapshot, .pipeTables, .pipeBlocks,
                                  .pioBusy, .pioIdle, .pioSecond, .pioThird, .adsZero, .adsExpected,
                                  .pipeRestore, .pipeProgram, .resetHeld, .resetClear,
                                  .m3Setup, .m3Zero, .m3Eight, .m3PMGR, .m3PTD, .gp13Zero, .gp13One, .gp13PMGR,
                                  .dsiSetup, .dsiHeld, .dsiWaiting, .dsiPartial, .dsiStop, .dsiPorts,
                                  .gp12Zero, .gp12One, .gp12Empty, .gp12Wake, .gp12Timer, .nextGP13Zero, .nextGP13One,
                                  .panelData, .panelEmpty, .panelShort, .panelSecond, .panelZeros, .panelHPD,
                                  .panelEmptyCycle, .panelShortCycle, .panelEmptyWait, .panelShortWait,
                                  .panelEmptyZero, .panelShortZero, .panelEmptyOne, .panelShortOne,
                                  .panelEmptyGP12Zero, .panelShortGP12Zero, .panelEmptyGP12One, .panelShortGP12One,
                                  .panelEmptyHPD, .panelShortHPD, .panelEmptyModes, .panelShortModes,
                                  .panelTiming, .panelModes, .panelModeLimit, .panelSetMode,
                                  .modeWrites, .modeFirst, .modeDSI, .modeReady, .swapBegin, .swapLayer, .swapEnd,
                                  .swapSelect, .swapNotify, .plane, .planeLow, .planeHigh, .planePitch,
                                  .swapTables, .swapLTM, .swapFirst, .swapWrites, .swapReturn, .swapPending,
                                  .swapStatus, .swapCrop, .secondBegin, .secondLayer, .secondSame, .secondNew, .secondTimer,
                                  .displayIRQ, .displayZero, .displayBit3, .displayBit10, .displayBit11, .displayBit20,
                                  .displayBit30, .displayBit31, .displayDSI, .displayRequest, .displayPlane, .displayTables,
                                  .displayReturned, .displayNew, .displaySame, .displayThird, .displayThirdZero,
                                  .displayThirdIRQ, .displayCycle] + streams
        var gfxRestriction: Bool { self == .gfxRestrict || self == .gfxStackPage }
        var gfxAction: VPhoneGFXFIFO.Action? {
            switch self {
            case .gfxASCReceive: .receive
            case .gfxASCReply: .reply
            default: gfxInboxLevel != nil ? .reply : nil
            }
        }
        var gfxInboxLevel: Bool? {
            switch self {
            case .gfxASCHeld: false
            case .gfxASCIRQ, .gfxASCClaimRead: true
            default: gfxEvent != nil ? true : nil
            }
        }
        var gfxEvent: VPhoneASCIOP.GFXEvent? {
            switch self {
            case .gfxASCAdjacent: .adjacent
            case .gfxASCEvent, .gfxASCStatus: .nonempty
            default: gfxReceivesHello ? .nonempty : nil
            }
        }
        var gfxReadsStatus: Bool { self == .gfxASCStatus || gfxReceivesHello }
        var gfxReceivesHello: Bool { self == .gfxASCInbox || gfxMapStep != nil }
        var gfxMapStep: VPhoneGFXFIFO.MapStep? {
            switch self {
            case .gfxMapCounter: .counter
            case .gfxMapStatus: .status
            case .gfxMapSend: .send
            case .gfxMapReply: .reply
            case .gfxMapVector: .vector
            default: nil
            }
        }
        var gfxFIFOEnabled: Bool { self == .gfxASCFIFO || gfxAction != nil }
        // Keep the DCP data layout, timer delivery, FIFO and display selections independent.
        var gfxIOProfile: VPhoneASCIOP.Profile? {
            switch self {
            case .gfxASCControl, .gfxASCTimer: .control
            case .gfxASCIPI: .ipi
            case .gfxASCMailbox, .gfxASCAON0, .gfxASCAON1, .gfxASCCPU, .gfxASCSVC: .mailbox
            default: gfxFIFOEnabled ? .gfxFIFO : nil
            }
        }
        var gfxTimer: Bool { gfxIOProfile != nil && self != .gfxASCControl }
        var gfxCPU: Bool { self == .gfxASCCPU || gfxSVCLimit != nil }
        var gfxSVCLimit: Int? {
            switch self {
            case .gfxASCSVC: 1
            default: gfxFIFOEnabled ? 4 : nil
            }
        }
        var gfxAON: UInt32? {
            switch self {
            case .gfxASCAON0, .gfxASCCPU, .gfxASCSVC: 0
            case .gfxASCAON1: 1
            default: gfxFIFOEnabled ? 0 : nil
            }
        }
        var gfxInputs: VPhoneGFXPlatform.Inputs? {
            switch self {
            case .gfxWrapperInput: .wrapper
            case .gfxCPUInput: .cpu
            case .gfxMMIOMap: .both
            default: gfxIOProfile != nil ? .both : nil
            }
        }
        var gfxShadowTables: Bool { self == .gfxShadow || self == .gfxShadowFault || gfxInputs != nil }
        var gfxGuard: Bool {
            [.gfxEnter, .gfxStack, .gfxExit, .gfxReturn, .gfxDispatch].contains(self) || gfxRestriction || gfxShadowTables
        }
        var gfxTuned: Bool { self == .gfxTuning || self == .gfxNested || gfxGuard }
        var gfxSetup: Bool { self == .gfxVectors || gfxTuned }
        var gfxMemory: Bool { self == .memory || gfxSetup }
        var extendedLock: Bool { self == .lock || self == .tables || gfxMemory }
        var initialAON: UInt32? {
            switch self {
            case .aon0, .display: 0
            case .aon1: 1
            default: monitorExclusive ? 0 : nil
            }
        }
        var mailboxControl: Bool { self == .mailbox || initialAON != nil }
        var inboxLine: VPhoneASCIOP.InboxLine? {
            switch self {
            case .adjacent: .adjacent
            case .inbox, .epmap: .nonempty
            case .event165, .edge165, .heap165, .delayed165, .ack165: .first
            case .event166, .edge166, .heap166, .delayed166, .ack166: .second
            default: startsServices ? .nonempty : nil
            }
        }
        enum Delay { case exchange, acknowledgement }
        var delay: Delay? {
            switch self {
            case .ack165, .ack166: .acknowledgement
            case .delayed165, .delayed166: .exchange
            default: nil
            }
        }
        var heapIRQ: Bool {
            self == .heap165 || self == .heap166 || delay != nil || self == .adjacent || inboxLine == .nonempty
        }
        var displayStep: VPhoneDCPDisplayIRQ.Step? {
            switch self {
            case .displayDSI: .dsi
            case .displayRequest: .request
            case .displayPlane: .plane
            case .displayTables: .tables
            case .displayReturned: .returned
            case .displaySame, .displayNew, .displayThird, .displayThirdZero,
                 .displayThirdIRQ, .displayCycle: .reply
            default: isStream ? .reply : nil
            }
        }
        var displayInput: VPhoneDCPDisplayIRQ.Input? {
            switch self {
            case .displayIRQ: .unanswered
            case .displayZero: .zero
            case .displayBit3: .bit3
            case .displayBit10: .bit10
            case .displayBit11: .bit11
            case .displayBit20: .bit20
            case .displayBit30: .bit30
            case .displayBit31: .bit31
            default: displayStep == nil ? nil : .bit10
            }
        }
        var secondSwap: Bool {
            self == .secondBegin || self == .secondLayer || self == .secondSame || self == .secondNew ||
                self == .secondTimer || displayInput != nil
        }
        var isStream: Bool { Self.streams.contains(self) }
        var offStep: VPhoneDCPDisplayIRQ.OffStep? {
            switch self {
            case .displayOffZero: .zero
            case .displayOffIRQ: .bit10
            case .displayOffRead: .read
            case .displayOffControls: .controls
            case .displayOffStatus: .status
            default: offTail == nil ? nil : .status
            }
        }
        var shortPanelReset: VPhoneDCPDSIPanel.Mode? {
            switch self {
            case .panelEmptyCycle, .panelEmptyWait, .panelEmptyZero, .panelEmptyOne,
                 .panelEmptyGP12Zero, .panelEmptyGP12One, .panelEmptyHPD, .panelEmptyModes: .empty
            case .panelShortCycle, .panelShortWait, .panelShortZero, .panelShortOne,
                 .panelShortGP12Zero, .panelShortGP12One, .panelShortHPD, .panelShortModes: .short
            default: nil
            }
        }
        var sleepGP13: VPhoneDCPSMC.Response? {
            switch self {
            case .displayOffGP13, .panelEmptyWait, .panelShortWait: .observe
            case .displayOffGP13Zero, .panelEmptyZero, .panelShortZero: .zero
            case .displayOffGP13One, .panelEmptyOne, .panelShortOne: .one
            default: sleepGP12 == nil ? nil : .zero
            }
        }
        var sleepGP12: VPhoneDCPSMC.Response? {
            switch self {
            case .displayOffGP12Zero, .panelEmptyGP12Zero, .panelShortGP12Zero,
                 .panelEmptyHPD, .panelShortHPD, .panelEmptyModes, .panelShortModes: .zero
            case .displayOffGP12One, .panelEmptyGP12One, .panelShortGP12One: .one
            default: offPerformance == nil ? nil : .zero
            }
        }
        var offPerformance: VPhoneDCPPerformance.Swap? {
            switch self {
            case .displayOffSelect: .select
            case .displayOffNotify, .displayOffReply, .displayOffHPDPending, .displayOffHPD: .notify
            default: requestsWake ? .notify : nil
            }
        }
        var requestsWake: Bool { self == .displayOffOn || wakePMGR }
        var wakePMGR: Bool { self == .displayOffOnPMGR || wakePerformance != nil }
        var wakePerformance: VPhoneDCPPerformance.Swap? {
            switch self {
            case .displayOffOnSelect: .select
            case .displayOffOnNotify: .notify
            default: wakePipe == nil ? nil : .notify
            }
        }
        var wakePipe: VPhoneDCPWakeSequence.Step? {
            switch self {
            case .displayOffOnRead: .read
            case .displayOffOnWrites: .writes
            case .displayOffOnRestore: .restore
            case .displayOffOnSwap: .swap
            case .displayOffOnProgram: .program
            case .displayOffOnSize: .size
            case .displayOffOnACD38: .acd38
            case .displayOffOnACD7C: .acd7c
            case .displayOffOnTables: .tables
            case .displayOffOnPower: .power
            case .displayOffOnHeld: .held
            case .displayOffOnClear: .clear
            case .displayOffOnZero: .zero
            case .displayOffOnEight: .eight
            case .displayOffOnTiming: .timing
            default: wakeGP13 == nil ? nil : .gp13
            }
        }
        var wakeGP13: VPhoneDCPSMC.Response? {
            switch self {
            case .displayOffOnGP13: .observe
            case .displayOffOnGP13Zero: .zero
            case .displayOffOnGP13One: .one
            default: receivesWake ? .zero : nil
            }
        }
        var receivesWake: Bool { self == .displayOffOnReply || queriesWakeHPD }
        var queriesWakeHPD: Bool { self == .displayOffOnHPDPending || self == .displayOffOnHPD || queriesWakeTiming }
        var queriesWakeTiming: Bool { self == .displayOffOnTimingsPending || queriesWakeColor }
        var queriesWakeColor: Bool { self == .displayOffOnColorsPending || self == .displayOffOnModes || setsWakeMode }
        var setsWakeMode: Bool { self == .displayOffOnSet || wakeGP12 != nil }
        var wakeDSIRestart: VPhoneDCPDSI.Restart? {
            guard wakeGP12 != nil else { return nil }
            return self == .displayOffOnDSIZero ? .zero : .retained
        }
        var wakeGP12: VPhoneDCPSMC.Response? {
            switch self {
            case .displayOffOnDSIZero, .displayOffOnGP12: .observe
            case .displayOffOnGP12Zero: .zero
            case .displayOffOnGP12One: .one
            default: wakeNextGP13 == nil ? nil : .zero
            }
        }
        var wakeNextGP13: VPhoneDCPSMC.Response? {
            switch self {
            case .displayOffOnNextGP13: .observe
            case .displayOffOnNextGP13Zero: .zero
            case .displayOffOnNextGP13One: .one
            default: wakePanel == nil ? nil : .zero
            }
        }
        var wakePanel: VPhoneDCPDSI.WakePanel? {
            switch self {
            case .displayOffOnPanelSetup: .setup
            case .displayOffOnPanelCommand: .command
            case .displayOffOnPanelBounds: .bounds
            case .displayOffOnPanelOn: .on
            default: wakeModeInput == nil ? nil : .on
            }
        }
        var wakeModeInput: VPhoneDCPWakeSequence.Mode? {
            switch self {
            case .displayOffOnModeWrites: .writes
            case .displayOffOnModeFirst: .firstZero
            case .displayOffOnModePending: .bothZero
            default: receivesWakeMode ? .bothZero : nil
            }
        }
        var receivesWakeMode: Bool { self == .displayOffOnModeReply || plansRedraw }
        var plansRedraw: Bool { Self.redrawModes.contains(self) }
        var plansNext: Bool { Self.nextModes.contains(self) }
        var queriesRedraw: Bool { Self.redrawQueries.contains(self) }
        private var repeatsRedraw: Bool { self == .displayOffOnFrames || queriesRedraw }
        var redrawIRQ: VPhoneDCPDisplayIRQ.Input? {
            switch self {
            case .displayOffOnNextIdle: nil
            case .displayOffOnNextZero: .zero
            default: plansNext ? .bit10 : nil
            }
        }
        func nextTables(_ index: Int) -> VPhoneDCPSwapTables.Mode? {
            if index > 1 { return repeatsRedraw ? .repeated : nil }
            return switch self {
            case .displayOffOnNextWrites: .wakeSecondWrites
            case .displayOffOnNextPending, .displayOffOnNext: .wakeSecond
            default: repeatsRedraw ? .wakeSecond : nil
            }
        }
        func receivesRedraw(_ index: Int) -> Bool {
            switch index {
            case 0: self == .displayOffOnFrame || plansNext
            case 1: self == .displayOffOnNext || repeatsRedraw
            case 2...: repeatsRedraw
            default: false
            }
        }
        var redrawTables: VPhoneDCPSwapTables.Mode? {
            switch self {
            case .displayOffOnFrameWrites: .wakeWrites
            case .displayOffOnFrameFirst: .wakeFirst
            case .displayOffOnFramePending, .displayOffOnFrame: .wake
            default: plansNext ? .wake : nil
            }
        }
        func seriesBeforeWake(_ total: VPhoneDCPAFK.Series) throws -> VPhoneDCPAFK.Series {
            guard plansRedraw else { return total }
            if repeatsRedraw {
                if queriesRedraw && total.rawValue < 3 {
                    throw VPhoneT8110Error("Expected a DCP redraw before the final HPD query")
                }
                guard queriesRedraw || total.rawValue >= 5, let pair = VPhoneDCPAFK.Series(rawValue: 2) else {
                    throw VPhoneT8110Error("Expected two DCP swaps before shutdown and at least three after wake")
                }
                return pair
            }
            guard let initial = VPhoneDCPAFK.Series(rawValue: total.rawValue - (plansNext ? 2 : 1)) else {
                throw VPhoneT8110Error("Expected two or more DCP swaps before the first wake layer")
            }
            return initial
        }
        func pendingWakeQuery(redrawIndex: Int?) -> VPhoneDCPAFK.Operation? {
            // Publishing the first SWAP_BEGIN archives the last pre-wake
            // swap. The index is already zero while its reply is pending.
            switch (self, redrawIndex) {
            case (.displayOffOnHPDPending, nil): .hpd
            case (.displayOffOnTimingsPending, nil): .timing
            case (.displayOffOnColorsPending, nil): .color
            case (.displayOffOnBeginPending, 0): .swapBegin
            case (.displayOffOnRedrawHPDPending, .some): .hpd
            case (.displayOffOnRedrawTimingsPending, .some): .timing
            case (.displayOffOnRedrawColorsPending, .some): .color
            default: nil
            }
        }
        var offPMGR: VPhoneDCPPMGR.Off? {
            switch self {
            case .displayOffAV: .disable
            case .displayOffAVReset: .reset
            case .displayOffAVPulse: .pulse
            case .displayOffAVCycle, .displayOffAVWait: .cycle
            default: isStream && sleepGP13 != nil ? .cycle : nil
            }
        }
        var offPorts: Bool { self == .displayOffPorts || offPMGR != nil }
        var offSleep: Bool { self == .displayOffSleep || offPorts }
        var offLinkTimer: Bool { self == .displayOffLinkTimer || offSleep }
        var offLink: Bool { self == .displayOffLink || offLinkTimer }
        var tailZero: Bool { self == .displayOffTailZero || offLink }
        var powerTable: VPhoneDCPPowerTable.Input? {
            switch self {
            case .displayOffTableFirst: .first
            case .displayOffTableLast: .last
            case .displayOffTableZero: .zero
            default: tailZero ? .last : nil
            }
        }
        var offTail: VPhoneDCPDisplayIRQ.OffTail? {
            switch self {
            case .displayOffDSI: .dsi
            case .displayOffMode: .mode
            case .displayOffMasks: .masks
            case .displayOffBankZero: .bankZero
            case .displayOffBankIdle, .displayOffBankTimer: .bankIdle
            case .displayOffBankEcho: .bankEcho
            case .displayOffBankPrior: .bankPrior
            case .displayOffBankControl: .bankControl
            case .displayOffBankWrites: .bankWrites
            case .displayOffM3Zero: .m3Zero
            case .displayOffM3Echo: .m3Echo
            case .displayOffM3Cycle: .m3Cycle
            default: powerTable == nil ? nil : .m3Cycle
            }
        }
        var series: VPhoneDCPAFK.Series { isStream ? .stream : .cycle }
        func swapCount(in series: VPhoneDCPAFK.Series) -> Int {
            switch self {
            case .displayCycle: series.rawValue
            case _ where isStream: series.rawValue
            case .displayThird, .displayThirdZero, .displayThirdIRQ: 3
            default: secondSwap ? 2 : 1
            }
        }
        var repeatInput: VPhoneDCPDisplayIRQ.Input? {
            switch self {
            case .displayThirdZero: .zero
            case .displayThirdIRQ, .displayCycle: .bit10
            default: isStream ? .bit10 : nil
            }
        }
        var matchesLayer: Bool { self == .swapStatus || self == .swapCrop || secondSwap }
        var returnStep: VPhoneDCPPerformance.Swap? {
            switch self {
            case .swapReturn: .select
            case .swapPending: .notify
            default: matchesLayer ? .notify : nil
            }
        }
        var tableMode: VPhoneDCPSwapTables.Mode? {
            switch self {
            case .swapTables: .tables
            case .swapLTM: .ltm
            case .swapFirst: .firstZero
            case .swapWrites: .bothZero
            default: returnStep == nil ? nil : .bothZero
            }
        }
        var placement: VPhoneDCPBootLayer.Placement? {
            switch self {
            case .plane: .standard
            case .planeLow: .low
            case .planeHigh: .high
            case .planePitch: .pitch
            case .swapCrop: .crop
            default: tableMode == nil ? nil : .standard
            }
        }
        var swapPerformance: VPhoneDCPPerformance.Swap? {
            switch self {
            case .swapSelect: .select
            case .swapNotify: .notify
            default: placement == nil ? nil : .notify
            }
        }
        var modeSet: VPhoneDCPPipe.ModeSet? {
            switch self {
            case .modeWrites: .writes
            case .modeFirst: .firstZero
            case .modeDSI: .bothZero
            case .modeReady, .swapBegin, .swapLayer, .swapEnd: .panel
            default: swapPerformance == nil ? nil : .panel
            }
        }
        var panelInput: VPhoneDCPDSIPanel.Mode? {
            switch self {
            case .panelData: .dataPort
            case .panelEmpty: .empty
            case .panelShort: .short
            case .panelSecond: .second
            case .panelZeros, .panelHPD, .panelTiming, .panelModes, .panelModeLimit, .panelSetMode: .zeros
            default: shortPanelReset ?? (modeSet == nil ? nil : .zeros)
            }
        }
        var nextGP13: VPhoneDCPSMC.Response? {
            switch self {
            case .gp12Timer: .observe
            case .nextGP13Zero: .zero
            case .nextGP13One: .one
            default: panelInput == nil ? nil : .zero
            }
        }
        var timerDelivery: VPhoneDCPTimerDelivery.Mode? {
            if self == .gp12Wake { return .wake }
            return nextGP13 == nil ? nil : .event
        }
        var gp12: VPhoneDCPSMC.Response? {
            switch self {
            case .dsiPorts: .observe
            case .gp12Zero: .zero
            case .gp12One, .gp12Empty: .one
            default: timerDelivery == nil ? nil : .zero
            }
        }
        var dsi: VPhoneDCPDSI.Mode? {
            switch self {
            case .dsiSetup: .setup
            case .dsiHeld: .held
            case .dsiWaiting: .waiting
            case .dsiPartial: .partial
            case .dsiStop: .stop
            default: gp12 == nil ? nil : .ports
            }
        }
        var avSlot: Bool { self == .gp13PMGR || dsi != nil }
        var gp13: VPhoneDCPSMC.Response? {
            switch self {
            case .m3PTD: .observe
            case .gp13Zero: .zero
            case .gp13One: .one
            default: avSlot ? .zero : nil
            }
        }
        var timing: VPhoneDCPPipeProgram.Timing? {
            switch self {
            case .m3Setup: .setup
            case .m3Zero: .zero
            case .m3Eight, .m3PMGR: .eight
            default: gp13 == nil ? nil : .eight
            }
        }
        var programming: VPhoneDCPPipeProgram.Mode? {
            switch self {
            case .pipeRestore: .restore
            case .pipeProgram: .tables
            case .resetHeld: .held
            case .resetClear: .clear
            default: timing == nil ? nil : .clear
            }
        }
        var adsVersion: VPhoneDCPADS.Version? {
            switch self {
            case .adsZero: .zero
            case .adsExpected: .expected
            default: programming == nil ? nil : .expected
            }
        }
        var pioDMA: VPhoneDCPPipe.PIODMA? {
            switch self {
            case .pioBusy: .busy
            case .pioIdle: .idle
            case .pioSecond: .second
            case .pioThird: .third
            default: adsVersion == nil ? nil : .idle
            }
        }
        var tunableMode: VPhoneDCPTunables.Mode? {
            switch self {
            case .pipeTunables: .trace
            case .pipeReadback: .lastWrite
            case .pipeZero: .zero
            case .pipeSnapshot: .snapshot
            case .pipeTables: .tables
            case .pipeBlocks: .blocks
            default: pioDMA == nil ? nil : .blocks
            }
        }
        var pipeRevision: VPhoneDCPPipe.Revision? {
            switch self {
            case .pipeA0: .a0
            case .pipeE4, .pipeEmpty, .pipeCanvas, .pipeIdle, .pipeBlank: .e4
            default: tunableMode == nil ? nil : .e4
            }
        }
        var displayPower: Bool { self == .panelPMGR || pipeRevision != nil }
        var afkOpening: VPhoneDCPAFK.Opening? {
            switch self {
            case .afkBuffer, .afkStart, .afkDiscover: .reference
            case .afkIBoot: .iBoot
            default: afkOperation == nil ? nil : .iBoot
            }
        }
        var afkOperation: VPhoneDCPAFK.Operation? {
            switch self {
            case .afkHPD: .hpd
            case .afkPanel: .panelOn
            default: displayPower ? .panelOn : nil
            }
        }
        var postsLayer: Bool { self == .swapLayer || self == .swapEnd || swapPerformance != nil }
        func afkCommand(_ sequence: UInt16, swaps: Int, total: Int) -> VPhoneDCPAFK.Operation? {
            if sequence == 0 { return afkOperation }
            if sequence >= 11 {
                if self == .displayResume, sequence < 14 {
                    return [VPhoneDCPAFK.Operation.hpd, .timing, .color][Int(sequence) - 11]
                }
                let last = 5 + swaps * 3 + (self == .displayResume ? 3 : 0)
                if Int(sequence) >= last {
                    let tail: Self = self == .displayResume ? .displayModes : self
                    let step = Int(sequence) - last
                    if queriesRedraw {
                        let index = step - 7 - 3 * (total - swaps)
                        if index >= 0 {
                            let color = self == .displayOffOnRedrawColorsPending || self == .displayOffOnRedrawModes
                            switch index {
                            case 0: return .hpd
                            case 1 where color || self == .displayOffOnRedrawTimingsPending: return .timing
                            case 2 where color: return .color
                            default: return nil
                            }
                        }
                    }
                    if repeatsRedraw, step >= 10 {
                        return [VPhoneDCPAFK.Operation.swapBegin, .swapLayer, .swapEnd][(step - 10) % 3]
                    }
                    switch (tail, step) {
                    case (.displayOff, 0), (.displayOffTimer, 0): return .panelOff
                    case (_, 0) where offStep != nil: return .panelOff
                    case (.displayHPD, 0), (.displayModes, 0): return .hpd
                    case (.displayOffHPD, 1), (.displayOffHPDPending, 1): return .hpd
                    case (_, 1) where requestsWake: return .hpd
                    case (_, 2) where requestsWake: return .panelOn
                    case (_, 3) where queriesWakeHPD: return .hpd
                    case (_, 4) where queriesWakeTiming: return .timing
                    case (_, 5) where queriesWakeColor: return .color
                    case (_, 6) where setsWakeMode: return .setMode
                    case (_, 7) where plansRedraw: return .swapBegin
                    case (_, 8) where plansRedraw: return .swapLayer
                    case (_, 9) where self == .displayOffOnPlane || redrawTables != nil: return .swapEnd
                    case (_, 10) where plansNext && self != .displayOffOnNextIRQ: return .swapBegin
                    case (_, 11) where plansNext: return .swapLayer
                    case (_, 12) where plansNext: return .swapEnd
                    case (.displayModes, 1): return .timing
                    case (.displayModes, 2): return .color
                    default: return nil
                    }
                }
                switch (sequence - 11) % 3 {
                case 0: return .swapBegin
                case 1: return .swapLayer
                default: return .swapEnd
                }
            }
            if secondSwap, sequence >= 8 {
                switch sequence {
                case 8: return .swapBegin
                case 9 where self != .secondBegin: return .swapLayer
                case 10 where self != .secondBegin && self != .secondLayer: return .swapEnd
                default: return nil
                }
            }
            let commands: [VPhoneDCPAFK.Operation] = [.hpd, .timing, .color, .setMode, .swapBegin, .swapLayer, .swapEnd]
            let limit = switch self {
            case .panelHPD, .panelEmptyHPD, .panelShortHPD: 1
            case .panelTiming: 2
            case .panelModes, .panelEmptyModes, .panelShortModes: 3
            case .panelModeLimit, .panelSetMode: 4
            case .swapBegin: 5
            case .swapLayer: 6
            case _ where postsLayer: 7
            default: modeSet == nil ? 0 : 4
            }
            return sequence <= limit ? commands[Int(sequence) - 1] : nil
        }
        var afkLink: VPhoneDCPAFKLink? {
            switch self {
            case .systemWake: .system
            case .bootDisplay, .bootMailbox, .bootIO, .bootWake, .smcInit: .boot
            default: afkOpening == nil ? nil : .boot
            }
        }
        var displayEndpoint: UInt8? {
            switch self {
            case .ep32: 0x20
            case .ep55, .shared, .start, .iomfbWake: 0x37
            default: afkLink?.rawValue
            }
        }
        var startAtWait: Bool { self == .bootWake || self == .systemWake || self == .iomfbWake }
        var displayBank: Bool { self == .bootIO || startAtWait || self == .smcInit || serviceLayout == .afk }
        var collectsLogs: Bool { self == .logs || displayEndpoint != nil }
        var serviceLayout: VPhoneDCPServiceMemory.Layout {
            if afkOpening != nil { return .afk }
            if self == .smcInit { return .smc }
            if self == .shared || self == .start { return .iomfb }
            return self == .syslog || collectsLogs ? .syslog : .report
        }
        var usesSyslog: Bool { serviceLayout != .report }
        var requestsPower: Bool { self == .power || usesSyslog }
        var acknowledgesIOReport: Bool { self == .ioreport || requestsPower }
        var usesBuffers: Bool { self == .buffers || acknowledgesIOReport }
        var startsServices: Bool { self == .servicesEdge || self == .services || usesBuffers }
        var edge: Bool { startsServices ? self == .servicesEdge : self == .edge165 || self == .edge166 || heapIRQ }
        var readDebug: Bool { self == .event || inboxLine != nil }
        var injectIRQ: Bool { self == .irq || readDebug }
        var sendWake: Bool { self == .wake || self == .exchange || self == .heapPeer || injectIRQ }
        var replyEnabled: Bool { self == .reply || sendWake }
        var useHeap: Bool { self == .heap || self == .heapPeer || heapIRQ }
        var emptySnapshot: Bool { self == .snapshot || self == .exchange || self == .allocation || useHeap }
        var useDisplayTarget: Bool { self == .panel || emptySnapshot }
        var fifoEnabled: Bool { self == .fifo || replyEnabled || self == .abort || useDisplayTarget }
        var monitorExclusive: Bool { self == .exclusive || fifoEnabled }
        var physicalTimer: Bool { self == .timer || self == .ipi || mailboxControl }
        var ascControl: Bool { self == .control || physicalTimer }
        var alignData: Bool { self == .aligned || ascControl }
        var useTuning: Bool { self == .icestorm || alignData }
        var linkedBase: Bool { self == .linked || self == .mapped || self == .icestorm }
        var translatedStores: Bool { self == .relocated || self == .mapped || useTuning }
    }

    typealias Redraw = (Int, VPhoneDCPPlane?) throws -> VPhoneDCPBootFrame
    typealias SwapObserver = (VPhoneDCPAFK, VPhoneDCPPlane, VPhoneDCPLiveLink.Redraw?) throws -> Void

    static func run(_ image: VPhoneASCPreload, mode: Mode, board: VPhoneD16Board? = nil,
                    traceEntry: UInt64? = nil, directory: URL? = nil,
                    replaySetup: Bool = false, bootFrames: [VPhoneDCPBootFrame] = [], redraw: Redraw? = nil,
                    didSwap: SwapObserver? = nil, stream: VPhoneDCPAFK.Series? = nil) throws -> VPhoneFirmwareEntry.Observation {
        let series = stream ?? mode.series
        let initialSeries = try mode.seriesBeforeWake(series)
        let swaps = mode.swapCount(in: series)
        let repeated = mode == .displayCycle || mode.isStream
        guard mode != .displayResume || swaps >= 3 else { throw VPhoneT8110Error("Expected at least three DCP swaps") }
        guard !replaySetup || mode == .modeReady,
              stream == nil || mode.isStream, didSwap == nil || redraw != nil,
              (redraw != nil) == (repeated && !bootFrames.isEmpty),
              bootFrames.isEmpty || (mode == .swapStatus && bootFrames.count == 1) ||
              ((mode == .secondNew || mode == .displayNew || repeated) && bootFrames.count == 2 &&
               bootFrames[0].ram === bootFrames[1].ram) else {
            throw VPhoneT8110Error("Unexpected DCP boot frames")
        }
        // Recover the store from this image's own fault in a fresh VM.
        // No guest address or page change is accepted from the command line.
        var restriction: VPhoneGFXMappingChange?
        if mode.gfxRestriction {
            let observation = try run(image, mode: .gfxDispatch)
            guard observation.stop == "guardedTableWrite", observation.changedTextPages == 0,
                  let pending = observation.gfxGuard?.pending, pending.kind == .text else {
                throw VPhoneT8110Error("Missing GFX table write control")
            }
            restriction = pending
        }
        let base = mode.linkedBase ? image.base : VPhoneASCPreload.isolatedBase
        let pages = try VPhoneASCPreload.Mapping(text: image.codeBytes, count: image.memory.count, alignData: mode.alignData)
        let profile: VPhoneASCIOP.Profile = mode.fifoEnabled ? .fifo :
            (mode.mailboxControl ? .mailbox : (mode == .ipi ? .ipi : .control))
        let capacity: VPhoneASCIOP.LogCapacity
        if mode.isStream { capacity = .displayStream(series) }
        else if swaps > 2 { capacity = .displaySequence }
        else if mode == .panelSetMode || mode.modeSet != nil || mode.shortPanelReset != nil {
            capacity = .displayCommands
        } else { capacity = .standard }
        let io: VPhoneASCIOP?
        if let gfxProfile = mode.gfxIOProfile {
            io = try VPhoneASCIOP(board?.devices["gfx-asc"], profile: gfxProfile)
        } else {
            io = try mode.ascControl ? VPhoneASCIOP(board?.devices["dcp"], profile: profile, capacity: capacity) : nil
        }
        let smc = try mode == .bootMailbox || mode.displayBank ? VPhoneDCPSMC(board?.devices["smc"]) : nil
        var display = try mode == .display || mode.monitorExclusive ?
            VPhoneDCPDisplayIO(board?.devices["disp0"], dcp: board?.devices["dcp"], emptySnapshot: mode.emptySnapshot) : nil
        if mode.displayBank {
            display?.bank = try VPhoneDCPDisplayBank(board?.devices["disp0"], timing: mode.timing != nil,
                                                     dsiPorts: mode.dsi == .ports,
                                                     extended: swaps > 2 || mode == .displayOffTimer ||
                                                         mode == .displayOffBankTimer || mode.offLinkTimer,
                                                     series: series, restartDSI: mode.wakeDSIRestart != nil)
        }
        if mode.displayPower { display?.pmgr = try VPhoneDCPPMGR(board, avSlot: mode.avSlot) }
        if let revision = mode.pipeRevision {
            guard let board else { throw VPhoneT8110Error("Missing DCP display board") }
            let state: VPhoneDCPPipe.State = switch mode {
            case .pipeEmpty: .empty
            case .pipeCanvas: .canvas(board)
            case .pipeIdle: .canvas(board, .idle)
            case .pipeBlank: .canvas(board, .blank)
            default: mode.tunableMode == nil ? .revisionOnly : .canvas(board, .blank)
            }
            display?.pipe = try VPhoneDCPPipe(board.devices["disp0"], revision: revision, state: state,
                                             tunableMode: mode.tunableMode, pioDMA: mode.pioDMA,
                                             programming: mode.programming, timing: mode.timing, series: initialSeries,
                                             powerTable: mode.powerTable, tailZero: mode.tailZero,
                                             wakeStep: mode.wakePipe)
            if let version = mode.adsVersion { display?.ads = try VPhoneDCPADS(board, version: version) }
            if let dsi = mode.dsi { display?.dsi = try VPhoneDCPDSI(board, mode: dsi) }
            if mode == .m3PMGR || mode.gp13 != nil {
                display?.performance = try VPhoneDCPPerformance(board, notify: mode.gp13 != nil, series: initialSeries)
            }
        }
        let heap = try mode.useHeap ? VPhoneDCPHeap(image: image, base: base + UInt64(pages.mappedBytes)) : nil
        let service = try mode.usesBuffers ?
            VPhoneDCPServiceMemory(image: image, heap: heap, mapper: board?.dartMappers["mapper-dcp"],
                                   layout: mode.serviceLayout) : nil
        let heapEnd = pages.mappedBytes + (heap?.size ?? 0)
        let size = heapEnd + (service?.mappedSize ?? 0)
        let extraBytes = size - pages.mappedBytes
        let data = pages.writable
        guard pages.executableBytes > image.entryOffset + pages.prefix, !data.isEmpty,
              let storage = mmap(nil, size, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0),
              storage != MAP_FAILED else { throw VPhoneT8110Error("Unavailable ASC memory") }
        defer { munmap(storage, size) }
        let payload = storage + pages.prefix
        let physical = base + UInt64(pages.prefix)
        let tables: VPhoneGFXTableWindow?
        switch mode {
        case .tables: tables = try VPhoneGFXTableWindow(image)
        case _ where mode.gfxMemory:
            let platform = try mode.gfxInputs.map { try VPhoneGFXPlatform(board?.devices["gfx-asc"], inputs: $0) }
            tables = try VPhoneGFXTableWindow(image, guestBase: physical, platform: platform)
        default: tables = nil
        }
        let panel: VPhoneDCPDisplayTarget?
        if mode.useDisplayTarget {
            guard let directory else { throw VPhoneT8110Error("Missing board firmware directory") }
            panel = try VPhoneDCPDisplayTarget(directory: directory, image: image)
        } else { panel = nil }
        var initial = panel?.preload ?? tables?.preload ?? image.memory
        try heap?.install(in: &initial)
        initial.copyBytes(to: payload.assumingMemoryBound(to: UInt8.self), count: initial.count)
        sys_icache_invalidate(storage, pages.executableBytes)
        let writableStart = mode != .first ? pages.executableBytes : data.lowerBound
        guard mprotect(storage, size, PROT_READ) == 0,
              mprotect(storage + writableStart, data.upperBound + extraBytes - writableStart, PROT_READ | PROT_WRITE) == 0 else {
            throw VPhoneT8110Error("Cannot protect ASC code and data")
        }
        let projections = try mode.gfxShadowTables ? VPhoneGFXShadowMemory() : nil
        try requireHV(hv_vm_create(nil), "create isolated ASC")
        defer { withExtendedLifetime(projections) { _ = hv_vm_destroy() } }
        try requireHV(hv_vm_map(storage, base, size, UInt64(HV_MEMORY_READ)), "ASC image")
        defer { hv_vm_unmap(base, size) }
        try requireHV(hv_vm_protect(base, pages.executableBytes, UInt64(HV_MEMORY_READ | HV_MEMORY_EXEC)), "ASC text")
        try requireHV(hv_vm_protect(base + UInt64(data.lowerBound), data.count + extraBytes,
                                   UInt64(HV_MEMORY_READ | HV_MEMORY_WRITE)), "ASC data")
        let alias = mode == .tables ? tables : nil
        if let alias {
            guard alias.base < base, alias.count <= base - alias.base else { throw VPhoneT8110Error("Overlapping GFX tables") }
            try requireHV(hv_vm_map(payload + alias.offset, alias.base, alias.count, UInt64(HV_MEMORY_READ | HV_MEMORY_WRITE)),
                          "GFX page-table alias")
        }
        defer { if let alias { hv_vm_unmap(alias.base, alias.count) } }
        // Register cleanup only after the single mapping succeeds. Keep
        // the storage alive through VM destruction even on an early exit.
        try projections?.map()
        defer { projections?.unmap() }
        let target = VPhoneFirmwareEntry.Target.asc(mode, image, payload)
        let log = service?.syslogBase.map {
            UnsafeRawBufferPointer(start: storage + Int($0 - base), count: VPhoneDCPSyslog.byteCount)
        }
        let channel = service?.iomfbBase.map {
            UnsafeMutableRawBufferPointer(start: storage + Int($0 - base), count: VPhoneDCPIOMFB.sharedSize)
        }
        let smcPage = service?.smcBase.map {
            UnsafeRawBufferPointer(start: storage + Int($0 - base), count: VPhoneDeviceRAM.pageSize)
        }
        let rings = mode != .afkBuffer ? service?.afkBase.map {
            UnsafeMutableRawBufferPointer(start: storage + Int($0 - base), count: VPhoneDCPAFK.bufferSize)
        } : nil
        let page = VPhoneDeviceRAM.pageSize
        var framebuffers = [VPhoneDeviceRAM]()
        var mappedPages = [UInt64]()
        var supplied = 0
        defer {
            for framebuffer in framebuffers { hv_vm_unmap(framebuffer.base, framebuffer.size) }
            for ipa in mappedPages { hv_vm_unmap(ipa, page) }
        }
        func prepareLayer(_ afk: VPhoneDCPAFK, _ previous: VPhoneDCPPlane?) throws -> VPhoneDCPBootLayer {
            guard mode.postsLayer, let board, let service, service.afkBase != nil,
                  afk.canPost(.swapLayer), let timing = afk.timing else {
                throw VPhoneT8110Error("Missing active DCP swap or layer storage")
            }
            if !bootFrames.isEmpty {
                guard supplied < swaps, supplied == afk.priorCount,
                      supplied == 0 || afk.previousSwap?.layer == bootFrames[(supplied - 1) % bootFrames.count].layer else {
                    throw VPhoneT8110Error("Unexpected rendered boot layer order")
                }
                let binding = bootFrames[supplied % bootFrames.count]
                let bootFrame = try redraw?(supplied, previous) ?? binding
                let layer = bootFrame.layer
                let address = layer.surface.address
                guard bootFrame.ram === binding.ram, bootFrame.pages == binding.pages, layer == binding.layer,
                      address >= base + UInt64(size), layer.surface.width == timing.width,
                      layer.surface.height == timing.height else {
                    throw VPhoneT8110Error("Rendered layer conflicts with the DCP image or active timing")
                }
                try bootFrame.validate()
                if supplied >= bootFrames.count {
                    supplied += 1
                    return layer
                }
                // Alias the actual render pages in DCP IOVA order. Keep
                // partial mappings accounted for on every error path.
                try bootFrame.ram.withReadOnlyMapping { bytes in
                    for (index, range) in bootFrame.pages.enumerated() {
                        let offset = Int(range.lowerBound - bootFrame.ram.base)
                        let pointer = UnsafeMutableRawPointer(mutating: bytes + offset)
                        let ipa = address + UInt64(index * page)
                        try requireHV(hv_vm_map(pointer, ipa, page, UInt64(HV_MEMORY_READ)), "map rendered DCP boot page")
                        mappedPages.append(ipa)
                    }
                }
                supplied += 1
                return layer
            }
            if afk.priorCount >= 2 {
                let index = afk.priorCount % 2
                guard afk.priorCount < swaps, framebuffers.count == 2,
                      afk.previousSwap?.layer.surface.address == framebuffers[1 - index].base,
                      let prior = afk.earlierSwaps.last?.layer,
                      prior.surface.address == framebuffers[index].base, prior.mappedBytes == framebuffers[index].size else {
                    throw VPhoneT8110Error("Missing alternating DCP boot layer mapping")
                }
                return prior
            }
            var address = base + UInt64(size)
            if let previous = afk.previousSwap {
                guard mode.secondSwap, framebuffers.count == 1, let first = framebuffers.first,
                      previous.layer.surface.address == first.base, previous.layer.mappedBytes == first.size else {
                    throw VPhoneT8110Error("Missing first DCP boot layer mapping")
                }
                if mode == .secondSame || mode == .displaySame { return previous.layer }
                address = first.base + UInt64(first.size)
            } else if !framebuffers.isEmpty { throw VPhoneT8110Error("Unexpected DCP layer reuse") }
            let layer = try VPhoneDCPBootLayer(address: address, width: timing.width, height: timing.height,
                                               dcp: board.dartMappers["mapper-dcp"], display: board.dartMappers["mapper-disp0"],
                                               placement: mode.placement ?? .standard)
            let ram = try VPhoneDeviceRAM(base: layer.surface.address, size: layer.mappedBytes)
            try ram.withReadOnlyMapping { bytes in
                try requireHV(hv_vm_map(UnsafeMutableRawPointer(mutating: bytes), ram.base, ram.size,
                                       UInt64(HV_MEMORY_READ)), "read-only DCP boot layer")
            }
            framebuffers.append(ram)
            return layer
        }
        return try VPhoneFirmwareEntry.observe(target, member: image.tag,
                                               ipa: physical + UInt64(image.entryOffset), physical: physical,
                                               virtual: image.base, codeEnd: base + UInt64(pages.executableBytes),
                                               gfx: mode.gfxSetup ? tables.map {
                                                   VPhoneGFXEntry($0, restriction: restriction, projections: projections)
                                               } : nil,
                                               io: io, smc: smc, display: display, service: service, syslog: log,
                                               channel: channel, rings: rings, smcPage: smcPage, traceEntry: traceEntry,
                                               series: series, prepareLayer: prepareLayer,
                                               replayFrames: replaySetup || !bootFrames.isEmpty,
                                               redrawLayers: redraw != nil, didSwap: didSwap) {
            let changed = try initial.withUnsafeBytes { raw in
                let page = VPhoneDeviceRAM.pageSize
                guard memcmp(payload, raw.baseAddress!, image.codeBytes) == 0 else {
                    throw VPhoneT8110Error("Unexpected ASC code change")
                }
                return stride(from: pages.executableBytes, to: data.upperBound, by: page).filter {
                    memcmp(storage + $0, raw.baseAddress! + ($0 - pages.prefix), page) != 0
                }.count
            }
            var result = VPhoneFirmwareEntry.Changes(data: changed)
            result.panel = panel
            if let heap {
                let page = VPhoneDeviceRAM.pageSize
                result.heap = heap
                result.heapPages = Data(count: page).withUnsafeBytes { zero in
                    stride(from: pages.mappedBytes, to: heapEnd, by: page).filter {
                        memcmp(storage + $0, zero.baseAddress!, page) != 0
                    }.count
                }
            }
            if let service {
                let report = UnsafeRawBufferPointer(start: storage + heapEnd, count: service.reportSize)
                result.reportNonzeroBytes = report.count(where: { $0 != 0 })
                if service.syslogBase != nil {
                    let page = UnsafeRawBufferPointer(start: storage + heapEnd + service.reportSize,
                                                      count: VPhoneDeviceRAM.pageSize)
                    result.logNonzeroBytes = page.prefix(VPhoneDCPSyslog.byteCount).count(where: { $0 != 0 })
                    result.logPaddingChanged = page.dropFirst(VPhoneDCPSyslog.byteCount).contains(where: { $0 != 0 })
                }
                if let shared = service.iomfbBase {
                    let start = storage + Int(shared - base)
                    let page = VPhoneDeviceRAM.pageSize
                    result.displayPages = Data(count: page).withUnsafeBytes { zero in
                        stride(from: 0, to: VPhoneDCPIOMFB.sharedSize, by: page).filter {
                            memcmp(start + $0, zero.baseAddress!, page) != 0
                        }.map { $0 / page }
                    }
                }
            }
            if let alias = tables {
                let tables = payload + alias.offset
                let page = VPhoneDeviceRAM.pageSize
                result.tables = alias
                result.tablePages = image.memory.withUnsafeBytes { raw in
                    stride(from: 0, to: alias.count, by: page).filter {
                        memcmp(tables + $0, raw.baseAddress! + alias.offset + $0, page) != 0
                    }.count
                }
                result.firstDescriptor = "0x" + String(tables.load(as: UInt64.self), radix: 16)
            }
            return result
        }
    }
}
