import Foundation
import Hypervisor

/// Execute one digest-checked ASC image in its own VM.
/// The host mapping is non-executable. Any mixed or partial guest pages
/// remain read-only and non-executable.
enum VPhoneH26ASCEntry {
    enum Mode: String {
        case first = "entry", setup, permissions, lock, tables, memory
        case gfxVectors = "vectors", gfxTuning = "tuning", gfxNested = "nested"
        case gfxEnter = "enter", gfxStack = "stack", gfxExit = "exit", gfxReturn = "return"
        case gfxDispatch = "dispatch", gfxRestrict = "restrict", gfxStackPage = "stack-page", gfxShadow = "shadow"
        case gfxMMIOMap = "mmio-map"
        case gfxASCControl = "asc-control", gfxASCTimer = "asc-timer", gfxASCIPI = "asc-ipi"
        case gfxASCMailbox = "asc-mailbox", gfxASCAON0 = "asc-aon0", gfxASCAON1 = "asc-aon1"
        case gfxASCCPU = "asc-cpu", gfxASCSVC = "asc-svc", gfxASCFIFO = "asc-fifo"
        case gfxRTKitReply = "rtkit-reply", gfxRTKitWake = "rtkit-wake", gfxRTKitIRQ = "rtkit-irq"
        case gfxRTKitEvent = "rtkit-event", gfxRTKitAdjacent = "rtkit-adjacent"
        case gfxRTKitInbox = "rtkit-inbox", gfxRTKitEPMAP = "rtkit-epmap"
        case gfxRTKitServices = "rtkit-services", gfxRTKitPower = "rtkit-power"
        case gfxRTKitEP32 = "rtkit-ep32", gfxRTKitEP33 = "rtkit-ep33"
        case gfxUATBoot = "uat-boot", gfxAGXBadMsg = "agx-bad-msg", gfxAGXBadMagic = "agx-bad-magic"
        case gfxAGXNoHostMap = "agx-no-host-map", gfxAGXInit = "agx-init"
        case gfxUATIdle = "uat-idle", gfxAGXReady = "agx-ready", gfxAGXPower = "agx-power"
        case gfxAGXIdle = "agx-idle", gfxAGXFWCtrl = "agx-fwctrl"
        case gfxAGXFWCtrlInactive = "agx-fwctrl-inactive", gfxAGXFWCtrlBadSlot = "agx-fwctrl-bad-slot"
        case gfxAGXQuiesce = "agx-quiesce", gfxUATWake = "uat-wake"
        case gfxUATWakeFWCtrl = "uat-wake-fwctrl", gfxUATWakeBadReset = "uat-wake-bad-reset"
        case gfxAGXDoorbellBad = "agx-doorbell-bad", gfxAGXDevCtrlEvent = "agx-devctrl-event"
        case gfxAGXDevCtrlBadCmd = "agx-devctrl-bad-cmd", gfxAGXSubmitTATrap = "agx-submit-ta-trap"
        case gfxAGXGPUMMUTrap = "agx-gpu-mmu-trap", gfxAGXGPUMMUFlush = "agx-gpu-mmu-flush"
        case gfxAGXEarlyWakeGated = "agx-early-wake-gated", gfxAGXEarlyWakeTrap = "agx-early-wake-trap"
        case gfxAGXHaltBadCookie = "agx-halt-bad-cookie", gfxAGXHaltWait = "agx-halt-wait"
        case gfxAGXHaltRecover = "agx-halt-recover"
        case gfxAGXEarlyWakePowerUp = "agx-early-wake-powerup", gfxAGXSubmitTAPowerUp = "agx-submit-ta-powerup"
        case gfxAGXSubmitCLTrap = "agx-submit-cl-trap", gfxAGXSubmitCLWait = "agx-submit-cl-wait"
        case gfxAGXSubmitCLComplete = "agx-submit-cl-complete"
        case gfxAGXSubmitTAKickTrap = "agx-submit-ta-kick-trap", gfxAGXSubmitTAComplete = "agx-submit-ta-complete"
        case gfxAGXSubmit3DTrap = "agx-submit-3d-trap", gfxAGXSubmit3DWait = "agx-submit-3d-wait"
        case gfxAGXSubmit3DComplete = "agx-submit-3d-complete"
        case gfxAGXSubmitTA3DBlocked = "agx-submit-ta-3d-blocked", gfxAGXSubmitTA3DComplete = "agx-submit-ta-3d-complete"
        case gfxAGXG14ComputeBadStream = "agx-g14-compute-bad-stream", gfxAGXG14ComputeExec = "agx-g14-compute-exec"
        case gfxAGXG14DrawBadVDM = "agx-g14-draw-bad-vdm", gfxAGXG14DrawBadTarget = "agx-g14-draw-bad-target"
        case gfxAGXG14DrawRender = "agx-g14-draw-render"
        case gfxAGXG14ChainBlocked = "agx-g14-chain-blocked", gfxAGXG14ChainExec = "agx-g14-chain-exec"
        case gfxAGXG14ChainDCP = "agx-g14-chain-dcp"
        case gfxAGXG14ConcurrentPipes = "agx-g14-concurrent-pipes", gfxAGXG14MultiSlot = "agx-g14-multi-slot"
        case gfxAGXG14MultiFrame = "agx-g14-multi-frame"
        case gfxAGXG14MultiFrameDCPNoIRQ = "agx-g14-multi-frame-dcp-no-irq"
        case gfxAGXG14MultiFrameDCP = "agx-g14-multi-frame-dcp"
        case gfxAGXG14MultiFrameDCPLive = "agx-g14-multi-frame-dcp-live"
        case gfxAGXG14FaultTrap = "agx-g14-fault-trap", gfxAGXG14FaultRecover = "agx-g14-fault-recover"
        case gfxAGXG14PreemptTrap = "agx-g14-preempt-trap", gfxAGXG14PreemptResume = "agx-g14-preempt-resume"
        case gfxAGXG14NonMMUFaultTrap = "agx-g14-nonmmu-fault-trap"
        case gfxAGXG14NonMMUFaultRecover = "agx-g14-nonmmu-fault-recover"
        case gfxAGXG14QueueLifecycle = "agx-g14-queue-lifecycle"
        case gfxAGXG14StreamCycle = "agx-g14-stream-cycle"
        case gfxAGXG14StreamCycleDCP = "agx-g14-stream-cycle-dcp"
        case gfxAGXG14StreamLiveDCP = "agx-g14-stream-live-dcp"
        case gfxAGXG14StreamWrap = "agx-g14-stream-wrap"
        case gfxAGXG14StreamWrapDCP = "agx-g14-stream-wrap-dcp"
        case gfxAGXG14StreamWrapLiveDCP = "agx-g14-stream-wrap-live-dcp"
        case gfxAGXG14TAPreemptTrap = "agx-g14-ta-preempt-trap"
        case gfxAGXG14TAPreemptResume = "agx-g14-ta-preempt-resume"
        case gfxAGXG143DPreemptTrap = "agx-g14-3d-preempt-trap"
        case gfxAGXG143DPreemptResume = "agx-g14-3d-preempt-resume"
        case gfxAGXG14HVSink = "agx-g14-hv-sink"
        case gfxAGXG14HVPowerReset = "agx-g14-hv-power-reset"
        case gfxAGXG14HVWorkers = "agx-g14-hv-workers"
        case gfxAGXG14HVWorkersReset = "agx-g14-hv-workers-reset"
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
        case displayStream = "display-stream"

        static let gfx: [Self] = [.first, .setup, .permissions, .lock, .tables, .memory,
                                  .gfxVectors, .gfxTuning, .gfxNested, .gfxEnter, .gfxStack, .gfxExit,
                                  .gfxReturn, .gfxDispatch, .gfxRestrict, .gfxStackPage, .gfxShadow, .gfxMMIOMap,
                                  .gfxASCControl, .gfxASCTimer, .gfxASCIPI, .gfxASCMailbox, .gfxASCAON0, .gfxASCAON1,
                                  .gfxASCCPU, .gfxASCSVC, .gfxASCFIFO,
                                  .gfxRTKitReply, .gfxRTKitWake, .gfxRTKitIRQ, .gfxRTKitEvent,
                                  .gfxRTKitAdjacent, .gfxRTKitInbox, .gfxRTKitEPMAP,
                                  .gfxRTKitServices, .gfxRTKitPower, .gfxRTKitEP32, .gfxRTKitEP33,
                                  .gfxUATBoot, .gfxAGXBadMsg, .gfxAGXBadMagic, .gfxAGXNoHostMap, .gfxAGXInit,
                                  .gfxUATIdle, .gfxAGXReady, .gfxAGXPower,
                                  .gfxAGXIdle, .gfxAGXFWCtrl, .gfxAGXFWCtrlInactive, .gfxAGXFWCtrlBadSlot,
                                  .gfxAGXQuiesce, .gfxUATWake, .gfxUATWakeFWCtrl, .gfxUATWakeBadReset,
                                  .gfxAGXDoorbellBad, .gfxAGXDevCtrlEvent, .gfxAGXDevCtrlBadCmd,
                                  .gfxAGXSubmitTATrap, .gfxAGXGPUMMUTrap, .gfxAGXGPUMMUFlush,
                                  .gfxAGXEarlyWakeGated, .gfxAGXEarlyWakeTrap,
                                  .gfxAGXHaltBadCookie, .gfxAGXHaltWait, .gfxAGXHaltRecover,
                                  .gfxAGXEarlyWakePowerUp, .gfxAGXSubmitTAPowerUp,
                                  .gfxAGXSubmitCLTrap, .gfxAGXSubmitCLWait, .gfxAGXSubmitCLComplete,
                                  .gfxAGXSubmitTAKickTrap, .gfxAGXSubmitTAComplete,
                                  .gfxAGXSubmit3DTrap, .gfxAGXSubmit3DWait, .gfxAGXSubmit3DComplete,
                                  .gfxAGXSubmitTA3DBlocked, .gfxAGXSubmitTA3DComplete,
                                  .gfxAGXG14ComputeBadStream, .gfxAGXG14ComputeExec,
                                  .gfxAGXG14DrawBadVDM, .gfxAGXG14DrawBadTarget, .gfxAGXG14DrawRender,
                                  .gfxAGXG14ChainBlocked, .gfxAGXG14ChainExec, .gfxAGXG14ChainDCP,
                                  .gfxAGXG14ConcurrentPipes, .gfxAGXG14MultiSlot, .gfxAGXG14MultiFrame,
                                  .gfxAGXG14MultiFrameDCPNoIRQ, .gfxAGXG14MultiFrameDCP, .gfxAGXG14MultiFrameDCPLive,
                                  .gfxAGXG14FaultTrap, .gfxAGXG14FaultRecover,
                                  .gfxAGXG14PreemptTrap, .gfxAGXG14PreemptResume,
                                  .gfxAGXG14NonMMUFaultTrap, .gfxAGXG14NonMMUFaultRecover,
                                  .gfxAGXG14QueueLifecycle,
                                  .gfxAGXG14StreamCycle, .gfxAGXG14StreamCycleDCP, .gfxAGXG14StreamLiveDCP,
                                  .gfxAGXG14StreamWrap, .gfxAGXG14StreamWrapDCP, .gfxAGXG14StreamWrapLiveDCP,
                                  .gfxAGXG14TAPreemptTrap, .gfxAGXG14TAPreemptResume,
                                  .gfxAGXG143DPreemptTrap, .gfxAGXG143DPreemptResume,
                                  .gfxAGXG14HVSink, .gfxAGXG14HVPowerReset,
                                  .gfxAGXG14HVWorkers, .gfxAGXG14HVWorkersReset]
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
                                  .panelTiming, .panelModes, .panelModeLimit, .panelSetMode,
                                  .modeWrites, .modeFirst, .modeDSI, .modeReady, .swapBegin, .swapLayer, .swapEnd,
                                  .swapSelect, .swapNotify, .plane, .planeLow, .planeHigh, .planePitch,
                                  .swapTables, .swapLTM, .swapFirst, .swapWrites, .swapReturn, .swapPending,
                                  .swapStatus, .swapCrop, .secondBegin, .secondLayer, .secondSame, .secondNew, .secondTimer,
                                  .displayIRQ, .displayZero, .displayBit3, .displayBit10, .displayBit11, .displayBit20,
                                  .displayBit30, .displayBit31, .displayDSI, .displayRequest, .displayPlane, .displayTables,
                                  .displayReturned, .displayNew, .displaySame, .displayThird, .displayThirdZero,
                                  .displayThirdIRQ, .displayCycle, .displayStream]
        var gfxRestriction: Bool { self == .gfxRestrict || self == .gfxStackPage }
        var gfxAGXVariant: VPhoneGFXUATLayout.InitDataVariant? {
            switch self {
            case .gfxUATBoot, .gfxUATIdle: .bootOnly
            case .gfxAGXBadMsg: .badMessage
            case .gfxAGXBadMagic: .badMagic
            case .gfxAGXNoHostMap: .hostMapDisabled
            case .gfxAGXInit, .gfxAGXReady, .gfxAGXPower: .minimal
            case .gfxAGXIdle, .gfxAGXQuiesce, .gfxUATWake, .gfxUATWakeBadReset: .fenderPower
            case .gfxAGXFWCtrl, .gfxUATWakeFWCtrl: .fwctrlFlush(context: VPhoneGFXUATLayout.kernelFlushContext, pending: true)
            case .gfxAGXFWCtrlInactive: .fwctrlFlush(context: VPhoneGFXUATLayout.inactiveUserFlushContext, pending: true)
            case .gfxAGXFWCtrlBadSlot: .fwctrlFlush(context: VPhoneGFXUATLayout.kernelFlushContext, pending: false)
            case .gfxAGXDoorbellBad: .badDoorbell
            case .gfxAGXDevCtrlEvent: .deviceControlEvent
            case .gfxAGXDevCtrlBadCmd: .deviceControlBadCommand
            case .gfxAGXSubmitTATrap, .gfxAGXSubmitTAPowerUp: .submitTA
            case .gfxAGXGPUMMUTrap, .gfxAGXGPUMMUFlush: .deviceControlMMUFlush
            case .gfxAGXEarlyWakeGated: .earlyWakeGated
            case .gfxAGXEarlyWakeTrap, .gfxAGXEarlyWakePowerUp: .earlyWake
            case .gfxAGXHaltBadCookie: .hostHaltBadCookie
            case .gfxAGXHaltWait: .hostHaltWait
            case .gfxAGXHaltRecover: .hostHaltRecover
            case .gfxAGXSubmitCLTrap, .gfxAGXSubmitCLWait, .gfxAGXSubmitCLComplete: .submitCompute
            case .gfxAGXSubmitTAKickTrap, .gfxAGXSubmitTAComplete: .submitTAWork
            case .gfxAGXSubmit3DTrap, .gfxAGXSubmit3DWait, .gfxAGXSubmit3DComplete: .submit3D
            case .gfxAGXSubmitTA3DBlocked, .gfxAGXSubmitTA3DComplete: .submitTA3D
            case .gfxAGXG14ComputeBadStream, .gfxAGXG14ComputeExec: .submitG14Compute
            case .gfxAGXG14DrawBadVDM, .gfxAGXG14DrawRender:
                .submitG14Draw(attachmentCacheLines: VPhoneGFXG14Bridge.renderCacheLines)
            case .gfxAGXG14DrawBadTarget:
                .submitG14Draw(attachmentCacheLines: VPhoneGFXG14Bridge.badRenderCacheLines)
            case .gfxAGXG14ChainBlocked, .gfxAGXG14ChainExec, .gfxAGXG14ChainDCP:
                .submitG14Chain
            case .gfxAGXG14ConcurrentPipes: .submitG14ConcurrentPipes
            case .gfxAGXG14MultiSlot: .submitG14MultiSlot
            case .gfxAGXG14MultiFrame: .submitG14MultiFrame
            case .gfxAGXG14MultiFrameDCPNoIRQ, .gfxAGXG14MultiFrameDCP, .gfxAGXG14MultiFrameDCPLive,
                 .gfxAGXG14HVSink, .gfxAGXG14HVPowerReset,
                 .gfxAGXG14HVWorkers, .gfxAGXG14HVWorkersReset:
                .submitG14MultiFrameDoubleBuffered
            case .gfxAGXG14FaultTrap: .submitG14Fault(recover: false)
            case .gfxAGXG14FaultRecover: .submitG14Fault(recover: true)
            case .gfxAGXG14PreemptTrap, .gfxAGXG14PreemptResume: .submitG14Preempt
            case .gfxAGXG14NonMMUFaultTrap: .submitG14NonMMUFault(recover: false)
            case .gfxAGXG14NonMMUFaultRecover: .submitG14NonMMUFault(recover: true)
            case .gfxAGXG14QueueLifecycle: .submitG14QueueLifecycle
            case .gfxAGXG14StreamCycle, .gfxAGXG14StreamCycleDCP, .gfxAGXG14StreamLiveDCP:
                .submitG14Stream(frames: VPhoneGFXG14Bridge.streamFrameCount)
            case .gfxAGXG14StreamWrap, .gfxAGXG14StreamWrapDCP, .gfxAGXG14StreamWrapLiveDCP:
                .submitG14Stream(frames: VPhoneDCPAFK.Series.stream.rawValue)
            case .gfxAGXG14TAPreemptTrap, .gfxAGXG14TAPreemptResume:
                .submitG14TAPreempt
            case .gfxAGXG143DPreemptTrap, .gfxAGXG143DPreemptResume:
                .submitG143DPreempt
            default: nil
            }
        }
        var gfxG14BridgeWorkload: VPhoneGFXG14Bridge.Workload? {
            switch self {
            case .gfxAGXG14ComputeBadStream: .computeBadStream
            case .gfxAGXG14ComputeExec: .compute
            case .gfxAGXG14DrawBadVDM: .drawBadVDM
            case .gfxAGXG14DrawBadTarget: .drawBadTarget
            case .gfxAGXG14DrawRender: .draw
            case .gfxAGXG14ChainBlocked: .chainBlocked
            case .gfxAGXG14ChainExec: .chain
            case .gfxAGXG14ChainDCP: .chainDCP
            case .gfxAGXG14ConcurrentPipes: .concurrentPipes
            case .gfxAGXG14MultiSlot: .multiSlot
            case .gfxAGXG14MultiFrame: .multiFrame
            case .gfxAGXG14MultiFrameDCPNoIRQ: .multiFrameDCPNoIRQ
            case .gfxAGXG14MultiFrameDCP: .multiFrameDCP
            case .gfxAGXG14MultiFrameDCPLive: .multiFrameDCPLive
            case .gfxAGXG14FaultTrap: .faultPage
            case .gfxAGXG14FaultRecover: .faultRecover
            case .gfxAGXG14PreemptTrap: .preemptTrap
            case .gfxAGXG14PreemptResume: .preemptResume
            case .gfxAGXG14NonMMUFaultTrap: .nonMMUFaultTrap
            case .gfxAGXG14NonMMUFaultRecover: .nonMMUFaultRecover
            case .gfxAGXG14QueueLifecycle: .queueLifecycle
            case .gfxAGXG14StreamCycle: .streamCycle
            case .gfxAGXG14StreamCycleDCP: .streamCycleDCP
            case .gfxAGXG14StreamLiveDCP: .streamLiveDCP
            case .gfxAGXG14StreamWrap: .streamWrap
            case .gfxAGXG14StreamWrapDCP: .streamWrapDCP
            case .gfxAGXG14StreamWrapLiveDCP: .streamWrapLiveDCP
            case .gfxAGXG14TAPreemptTrap: .taPreemptTrap
            case .gfxAGXG14TAPreemptResume: .taPreemptResume
            case .gfxAGXG143DPreemptTrap: .render3DPreemptTrap
            case .gfxAGXG143DPreemptResume: .render3DPreemptResume
            case .gfxAGXG14HVSink: .hvSink
            case .gfxAGXG14HVPowerReset: .hvPowerReset
            case .gfxAGXG14HVWorkers: .hvWorkers
            case .gfxAGXG14HVWorkersReset: .hvWorkersReset
            default: nil
            }
        }
        var gfxH22RuntimeIntegrationEnabled: Bool {
            self == .gfxAGXG14HVSink || self == .gfxAGXG14HVPowerReset
        }
        var gfxH23MultiprocessWorkersEnabled: Bool {
            self == .gfxAGXG14HVWorkers || self == .gfxAGXG14HVWorkersReset
        }
        var gfxAGXStreamFrameCount: Int {
            switch self {
            case .gfxAGXG14StreamWrap, .gfxAGXG14StreamWrapDCP, .gfxAGXG14StreamWrapLiveDCP:
                VPhoneDCPAFK.Series.stream.rawValue
            case .gfxAGXG14StreamCycle, .gfxAGXG14StreamCycleDCP, .gfxAGXG14StreamLiveDCP:
                VPhoneGFXG14Bridge.streamFrameCount
            case .gfxAGXG14MultiFrame, .gfxAGXG14MultiFrameDCPNoIRQ, .gfxAGXG14MultiFrameDCP, .gfxAGXG14MultiFrameDCPLive,
                 .gfxAGXG14HVSink, .gfxAGXG14HVPowerReset,
                 .gfxAGXG14HVWorkers, .gfxAGXG14HVWorkersReset:
                2
            default:
                1
            }
        }
        enum PreemptPipe { case cdm, ta, render3D }
        var gfxPreemptPipe: PreemptPipe? {
            switch self {
            case .gfxAGXG14PreemptTrap, .gfxAGXG14PreemptResume: .cdm
            case .gfxAGXG14TAPreemptTrap, .gfxAGXG14TAPreemptResume: .ta
            case .gfxAGXG143DPreemptTrap, .gfxAGXG143DPreemptResume: .render3D
            default: nil
            }
        }
        var gfxPreemptDoorbellWhileBusy: Bool { gfxPreemptPipe != nil }
        enum DCPMultiFrameMode { case noIRQ, displayIRQ, liveStream, displayCycle, liveCycle, displayStream, liveStreamWrap }
        var gfxDCPScanoutEnabled: Bool { self == .gfxAGXG14ChainDCP }
        var gfxDCPMultiFrameScanoutMode: DCPMultiFrameMode? {
            switch self {
            case .gfxAGXG14MultiFrameDCPNoIRQ: .noIRQ
            case .gfxAGXG14MultiFrameDCP: .displayIRQ
            case .gfxAGXG14MultiFrameDCPLive, .gfxAGXG14HVSink, .gfxAGXG14HVPowerReset: .liveStream
            case .gfxAGXG14StreamCycleDCP: .displayCycle
            case .gfxAGXG14StreamLiveDCP: .liveCycle
            case .gfxAGXG14StreamWrapDCP: .displayStream
            case .gfxAGXG14StreamWrapLiveDCP: .liveStreamWrap
            default: nil
            }
        }
        var gfxAGXAcceptNotificationEnabled: Bool {
            self == .gfxAGXDevCtrlEvent || self == .gfxAGXHaltRecover ||
                self == .gfxAGXSubmitCLComplete || self == .gfxAGXSubmitTAComplete ||
                self == .gfxAGXSubmit3DComplete || self == .gfxAGXSubmitTA3DComplete ||
                gfxG14BridgeWorkload != nil
        }
        var gfxGPUCompletionIRQEnabled: Bool {
            self == .gfxAGXSubmitCLComplete || self == .gfxAGXSubmitTAComplete ||
                self == .gfxAGXSubmit3DComplete || self == .gfxAGXSubmitTA3DComplete ||
                gfxG14BridgeWorkload != nil
        }
        var gfxSGXProfile: VPhoneGFXSGXIO.Profile? {
            switch self {
            case .gfxAGXGPUMMUFlush: .mmuFlush
            case .gfxAGXHaltRecover, .gfxAGXEarlyWakePowerUp, .gfxAGXSubmitTAPowerUp,
                 .gfxAGXSubmitCLTrap, .gfxAGXSubmitTAKickTrap: .powerUp
            case .gfxAGXSubmitCLWait, .gfxAGXSubmitCLComplete, .gfxAGXSubmitTAComplete,
                 .gfxAGXSubmit3DTrap, .gfxAGXG14ComputeBadStream, .gfxAGXG14ComputeExec: .submitKick
            case .gfxAGXSubmit3DWait, .gfxAGXSubmit3DComplete,
                 .gfxAGXSubmitTA3DBlocked, .gfxAGXSubmitTA3DComplete: .submit3D
            case .gfxAGXG14DrawBadVDM, .gfxAGXG14DrawBadTarget, .gfxAGXG14DrawRender,
                 .gfxAGXG14ChainBlocked, .gfxAGXG14ChainExec, .gfxAGXG14ChainDCP,
                 .gfxAGXG14ConcurrentPipes, .gfxAGXG14MultiSlot, .gfxAGXG14MultiFrame,
                 .gfxAGXG14MultiFrameDCPNoIRQ, .gfxAGXG14MultiFrameDCP, .gfxAGXG14MultiFrameDCPLive,
                 .gfxAGXG14FaultTrap, .gfxAGXG14PreemptTrap, .gfxAGXG14QueueLifecycle,
                 .gfxAGXG14StreamCycle, .gfxAGXG14StreamCycleDCP, .gfxAGXG14StreamLiveDCP,
                 .gfxAGXG14StreamWrap, .gfxAGXG14StreamWrapDCP, .gfxAGXG14StreamWrapLiveDCP,
                 .gfxAGXG14TAPreemptTrap, .gfxAGXG143DPreemptTrap,
                 .gfxAGXG14HVSink, .gfxAGXG14HVWorkers: .submitG14
            case .gfxAGXG14FaultRecover, .gfxAGXG14NonMMUFaultTrap,
                 .gfxAGXG14HVPowerReset, .gfxAGXG14HVWorkersReset: .submitG14Fault
            case .gfxAGXG14PreemptResume, .gfxAGXG14TAPreemptResume, .gfxAGXG143DPreemptResume: .submitG14Preempt
            case .gfxAGXG14NonMMUFaultRecover: .submitG14NonMMUFault
            default: nil
            }
        }
        var gfxFenderPowerUpEnabled: Bool {
            self == .gfxAGXHaltRecover || self == .gfxAGXEarlyWakePowerUp || self == .gfxAGXSubmitTAPowerUp ||
                self == .gfxAGXSubmitCLTrap || self == .gfxAGXSubmitCLWait || self == .gfxAGXSubmitCLComplete ||
                self == .gfxAGXSubmitTAKickTrap || self == .gfxAGXSubmitTAComplete ||
                self == .gfxAGXSubmit3DTrap || self == .gfxAGXSubmit3DWait || self == .gfxAGXSubmit3DComplete ||
                self == .gfxAGXSubmitTA3DBlocked || self == .gfxAGXSubmitTA3DComplete ||
                gfxG14BridgeWorkload != nil
        }
        var gfxRecordSGXMMIOFault: Bool {
            self == .gfxAGXGPUMMUTrap || self == .gfxAGXSubmitTATrap || self == .gfxAGXEarlyWakeTrap ||
                gfxFenderPowerUpEnabled
        }
        var gfxUATWakeEnabled: Bool {
            self == .gfxUATWake || self == .gfxUATWakeFWCtrl || self == .gfxUATWakeBadReset ||
                self == .gfxAGXG14HVPowerReset || self == .gfxAGXG14HVWorkersReset
        }
        var gfxUATIdleEnabled: Bool { self == .gfxUATIdle || self == .gfxAGXQuiesce || gfxUATWakeEnabled }
        var gfxUATFlushEnabled: Bool {
            self == .gfxAGXFWCtrl || self == .gfxAGXFWCtrlInactive ||
                self == .gfxAGXFWCtrlBadSlot || self == .gfxUATWakeFWCtrl
        }
        var gfxUATCommandsEnabled: Bool { gfxUATIdleEnabled || gfxUATFlushEnabled }
        var gfxFenderProfile: VPhoneGFXFenderIO.Profile? {
            switch self {
            case .gfxAGXReady, .gfxAGXPower: .legacyGFenderCfg
            case .gfxAGXIdle, .gfxAGXFWCtrl, .gfxAGXFWCtrlInactive, .gfxAGXFWCtrlBadSlot,
                 .gfxAGXQuiesce, .gfxUATWake, .gfxUATWakeFWCtrl, .gfxUATWakeBadReset,
                 .gfxAGXDoorbellBad, .gfxAGXDevCtrlEvent, .gfxAGXDevCtrlBadCmd,
                 .gfxAGXSubmitTATrap, .gfxAGXGPUMMUTrap, .gfxAGXGPUMMUFlush,
                 .gfxAGXEarlyWakeGated, .gfxAGXEarlyWakeTrap,
                 .gfxAGXHaltBadCookie, .gfxAGXHaltWait, .gfxAGXHaltRecover,
                 .gfxAGXEarlyWakePowerUp, .gfxAGXSubmitTAPowerUp,
                 .gfxAGXSubmitCLTrap, .gfxAGXSubmitCLWait, .gfxAGXSubmitCLComplete,
                 .gfxAGXSubmitTAKickTrap, .gfxAGXSubmitTAComplete,
                 .gfxAGXSubmit3DTrap, .gfxAGXSubmit3DWait, .gfxAGXSubmit3DComplete,
                 .gfxAGXSubmitTA3DBlocked, .gfxAGXSubmitTA3DComplete,
                 .gfxAGXG14ComputeBadStream, .gfxAGXG14ComputeExec,
                 .gfxAGXG14DrawBadVDM, .gfxAGXG14DrawBadTarget, .gfxAGXG14DrawRender,
                 .gfxAGXG14ChainBlocked, .gfxAGXG14ChainExec, .gfxAGXG14ChainDCP,
                 .gfxAGXG14ConcurrentPipes, .gfxAGXG14MultiSlot, .gfxAGXG14MultiFrame,
                 .gfxAGXG14MultiFrameDCPNoIRQ, .gfxAGXG14MultiFrameDCP, .gfxAGXG14MultiFrameDCPLive,
                 .gfxAGXG14FaultTrap, .gfxAGXG14FaultRecover,
                 .gfxAGXG14PreemptTrap, .gfxAGXG14PreemptResume,
                 .gfxAGXG14NonMMUFaultTrap, .gfxAGXG14NonMMUFaultRecover,
                 .gfxAGXG14QueueLifecycle,
                 .gfxAGXG14StreamCycle, .gfxAGXG14StreamCycleDCP, .gfxAGXG14StreamLiveDCP,
                 .gfxAGXG14StreamWrap, .gfxAGXG14StreamWrapDCP, .gfxAGXG14StreamWrapLiveDCP,
                 .gfxAGXG14TAPreemptTrap, .gfxAGXG14TAPreemptResume,
                 .gfxAGXG143DPreemptTrap, .gfxAGXG143DPreemptResume,
                 .gfxAGXG14HVSink, .gfxAGXG14HVPowerReset,
                 .gfxAGXG14HVWorkers, .gfxAGXG14HVWorkersReset: .fenderPower
            default: nil
            }
        }
        var gfxFenderSleepFlagEnabled: Bool { gfxUATWakeEnabled }
        var gfxCPUClusterConfigEnabled: Bool { self == .gfxAGXPower || gfxFenderProfile == .fenderPower }
        var gfxUATEnabled: Bool { gfxAGXVariant != nil }
        var gfxRTKitEndpoint: UInt8? {
            switch self {
            case .gfxRTKitEP32: 0x20
            case .gfxRTKitEP33: 0x21
            default: nil
            }
        }
        var gfxRTKitEndpoints: [UInt8] {
            if gfxUATEnabled { return [0x20, 0x21] }
            return gfxRTKitEndpoint.map { [$0] } ?? []
        }
        var gfxRTKitPowerEnabled: Bool { self == .gfxRTKitPower || gfxRTKitEndpoint != nil || gfxUATEnabled }
        var gfxRTKitServicesEnabled: Bool { self == .gfxRTKitServices || gfxRTKitPowerEnabled }
        var gfxRTKitEPMAPEnabled: Bool { self == .gfxRTKitEPMAP || gfxRTKitServicesEnabled }
        var gfxRTKitInboxLine: VPhoneASCIOP.InboxLine? {
            switch self {
            case .gfxRTKitAdjacent: .adjacent
            case .gfxRTKitInbox: .nonempty
            default: gfxRTKitEPMAPEnabled ? .nonempty : nil
            }
        }
        var gfxRTKitReadDebug: Bool { self == .gfxRTKitEvent || gfxRTKitInboxLine != nil }
        var gfxRTKitIRQEnabled: Bool { self == .gfxRTKitIRQ || gfxRTKitReadDebug }
        var gfxRTKitWakeEnabled: Bool { self == .gfxRTKitWake || gfxRTKitIRQEnabled }
        var gfxRTKitReplyEnabled: Bool { self == .gfxRTKitReply || gfxRTKitWakeEnabled }
        var gfxASCFIFOEnabled: Bool { self == .gfxASCFIFO || gfxRTKitReplyEnabled }
        var gfxASCSVCEnabled: Bool { self == .gfxASCSVC || gfxASCFIFOEnabled }
        var gfxASCCPUEnabled: Bool { self == .gfxASCCPU || gfxASCSVCEnabled }
        var gfxASCAON: UInt32? {
            switch self {
            case .gfxASCAON0: 0
            case .gfxASCAON1: 1
            default: gfxASCCPUEnabled ? 0 : nil
            }
        }
        var gfxASCMailboxControl: Bool { self == .gfxASCMailbox || gfxASCAON != nil }
        var gfxASCTimerEnabled: Bool { self == .gfxASCTimer || self == .gfxASCIPI || gfxASCMailboxControl }
        var gfxASCControlEnabled: Bool { self == .gfxASCControl || gfxASCTimerEnabled }
        var gfxPlatformAddresses: Bool { self == .gfxMMIOMap || gfxASCControlEnabled }
        var gfxShadowTables: Bool { self == .gfxShadow || gfxPlatformAddresses }
        var gfxGuard: Bool { [.gfxEnter, .gfxStack, .gfxExit, .gfxReturn, .gfxDispatch].contains(self) || gfxShadowTables || gfxRestriction }
        var gfxTuned: Bool { self == .gfxTuning || self == .gfxNested || gfxGuard }
        var gfxSetup: Bool { self == .gfxVectors || gfxTuned }
        var gfxMemory: Bool { self == .memory || gfxSetup }
        var extendedLock: Bool { self == .lock || self == .tables || gfxMemory }
        var dcpInitialAON: UInt32? {
            switch self {
            case .aon0, .display: 0
            case .aon1: 1
            default: monitorExclusive ? 0 : nil
            }
        }
        var initialAON: UInt32? { dcpInitialAON ?? gfxASCAON }
        var mailboxControl: Bool { self == .mailbox || dcpInitialAON != nil }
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
            case .displaySame, .displayNew, .displayThird, .displayThirdZero, .displayThirdIRQ, .displayCycle, .displayStream: .reply
            default: nil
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
        var series: VPhoneDCPAFK.Series { self == .displayStream ? .stream : .cycle }
        func swapCount(in series: VPhoneDCPAFK.Series) -> Int {
            switch self {
            case .displayCycle, .displayStream: series.rawValue
            case .displayThird, .displayThirdZero, .displayThirdIRQ: 3
            default: secondSwap ? 2 : 1
            }
        }
        var repeatInput: VPhoneDCPDisplayIRQ.Input? {
            switch self {
            case .displayThirdZero: .zero
            case .displayThirdIRQ, .displayCycle, .displayStream: .bit10
            default: nil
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
            default: modeSet == nil ? nil : .zeros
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
        func afkCommand(_ sequence: UInt16, swaps: Int) -> VPhoneDCPAFK.Operation? {
            if sequence == 0 { return afkOperation }
            if sequence >= 11 {
                guard Int(sequence) < 5 + swaps * 3 else { return nil }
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
            case .panelHPD: 1
            case .panelTiming: 2
            case .panelModes: 3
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
        var dcpPhysicalTimer: Bool { self == .timer || self == .ipi || mailboxControl }
        var physicalTimer: Bool { dcpPhysicalTimer || gfxASCTimerEnabled }
        var ascControl: Bool { self == .control || dcpPhysicalTimer }
        var alignData: Bool { self == .aligned || ascControl }
        var useTuning: Bool { self == .icestorm || alignData }
        var linkedBase: Bool { self == .linked || self == .mapped || self == .icestorm }
        var translatedStores: Bool { self == .relocated || self == .mapped || useTuning }
    }

    typealias Redraw = (Int, VPhoneDCPPlane?) throws -> VPhoneDCPBootFrame
    typealias SwapObserver = (VPhoneDCPAFK, VPhoneDCPPlane) throws -> Void

    struct ExternalZeroCopyGFXHooks {
        let onFrame0Ready: (VPhoneGFXG14Bridge.RenderedFrame) throws -> Void
        let onFrame1Ready: (VPhoneGFXG14Bridge.RenderedFrame) throws -> Void
    }

    static func run(_ image: VPhoneASCPreload, mode: Mode, board: VPhoneD16Board? = nil,
                    traceEntry: UInt64? = nil, directory: URL? = nil,
                    bootFrames: [VPhoneDCPBootFrame] = [], redraw: Redraw? = nil,
                    didSwap: SwapObserver? = nil, stream: VPhoneDCPAFK.Series? = nil,
                    externalZeroCopyGFX: ExternalZeroCopyGFXHooks? = nil) throws -> VPhoneH26FirmwareEntry.Observation {
        let series = stream ?? mode.series
        let swaps = mode.swapCount(in: series)
        let repeated = mode == .displayCycle || mode == .displayStream
        guard stream == nil || mode == .displayStream, didSwap == nil || redraw != nil,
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
        let io: VPhoneASCIOP?
        if mode.ascControl {
            let profile: VPhoneASCIOP.Profile = mode.fifoEnabled ? .fifo :
                (mode.mailboxControl ? .mailbox : (mode == .ipi ? .ipi : .control))
            let capacity: VPhoneASCIOP.LogCapacity
            if mode == .displayStream { capacity = .displayStream(series) }
            else if swaps > 2 { capacity = .displaySequence }
            else { capacity = mode == .panelSetMode || mode.modeSet != nil ? .displayCommands : .standard }
            io = try VPhoneASCIOP(board?.devices["dcp"], profile: profile, capacity: capacity)
        } else if mode.gfxASCControlEnabled {
            let profile: VPhoneASCIOP.Profile = mode.gfxASCFIFOEnabled ? .fifo :
                (mode.gfxASCMailboxControl ? .mailbox : (mode == .gfxASCIPI ? .ipi : .control))
            io = try VPhoneASCIOP(board?.devices["gfx-asc"], profile: profile,
                                  capacity: mode.gfxAGXStreamFrameCount > 8 ? .displayCommands : .standard,
                                  allowSleepDrain: mode.gfxUATIdleEnabled)
        } else {
            io = nil
        }
        let gfxCPU = try mode.gfxASCCPUEnabled ?
            VPhoneH26GFXCPUIO(device: board?.devices["gfx-asc"],
                           allowErrorStatusReads: mode.gfxUATEnabled,
                           allowClusterConfigRMW: mode.gfxCPUClusterConfigEnabled) : nil
        let gfxFender = try mode.gfxFenderProfile.map {
            try VPhoneGFXFenderIO(sgx: board?.devices["sgx"], profile: $0,
                                  allowSleepFlag: mode.gfxFenderSleepFlagEnabled,
                                  allowPowerUp: mode.gfxFenderPowerUpEnabled,
                                  allowPowerDown: mode == .gfxAGXG14FaultRecover || mode == .gfxAGXG14NonMMUFaultRecover ||
                                      mode == .gfxAGXG14HVPowerReset || mode == .gfxAGXG14HVWorkersReset)
        }
        let gfxSGX = try mode.gfxSGXProfile.map {
            try VPhoneGFXSGXIO(sgx: board?.devices["sgx"], profile: $0,
                               logLimit: mode.gfxAGXStreamFrameCount > 8 ? 20480 :
                                   (mode.gfxAGXStreamFrameCount > 2 ? 4096 : nil))
        }
        let gfxG14Bridge = try mode.gfxG14BridgeWorkload.map {
            try VPhoneGFXG14Bridge(workload: $0)
        }
        // For real-time dual-VM AGX <-> DCP streaming (2-frame H18, 8-frame H20, or 64-frame H21),
        // query boot timing and spawn the concurrent `dcp-live-worker` HV VM before
        // entering the AGX HV VM so each AGX frame `k` (`0 ..< N-1`) is synchronously
        // swapped on `disp0` before AGX Doorbell `k+1` runs.
        var liveDCP: VPhoneDCPLiveDisplay?
        var liveSurface0: VPhoneFrameSurface?
        var liveSurface1: VPhoneFrameSurface?
        var livePresentedFrames = [(frame: VPhoneGFXG14Bridge.RenderedFrame, composited: Data, rect: [Int])]()
        var hvCoordinator: VPhoneT8110RuntimeCoordinator?
        var hvStaleFramePayload: (pixels: Data, surface: VPhoneFrameSurface, staleEpoch: UInt64)?
        if mode == .gfxAGXG14MultiFrameDCPLive || mode == .gfxAGXG14StreamLiveDCP ||
            mode == .gfxAGXG14StreamWrapLiveDCP || mode.gfxH22RuntimeIntegrationEnabled {
            guard let board, let directory else {
                throw VPhoneT8110Error("Missing board or firmware directory for live AGX->DCP streaming")
            }
            let timing = try T8110Lab.bootTiming(directory, board)
            let layer0 = try VPhoneDCPBootLayer(address: 0x9_0001_0000, width: timing.width, height: timing.height,
                                                dcp: board.dartMappers["mapper-dcp"],
                                                display: board.dartMappers["mapper-disp0"])
            let layer1 = try VPhoneDCPBootLayer(address: 0x9_0101_0000, width: timing.width, height: timing.height,
                                                dcp: board.dartMappers["mapper-dcp"],
                                                display: board.dartMappers["mapper-disp0"])
            let liveFrameCount = mode.gfxAGXStreamFrameCount
            guard let liveSeries = VPhoneDCPAFK.Series(rawValue: liveFrameCount) else {
                throw VPhoneT8110Error("Invalid live DCP series length \(liveFrameCount)")
            }
            liveSurface0 = layer0.surface
            liveSurface1 = layer1.surface
            if mode.gfxH22RuntimeIntegrationEnabled {
                let topology = try VPhoneT8110RuntimeTopology(board: board, bootTiming: timing)
                let apBus = try VPhoneD16Bus(board: board)
                let hostSink = VPhoneDisplaySink(width: UInt32(board.width), height: UInt32(board.height))
                // Verify hidden-window capture ownership across the entire dual-VM scanout session.
                hostSink.setUIVisible(false)
                let coordinator = VPhoneT8110RuntimeCoordinator(topology: topology, sink: hostSink)
                try coordinator.powerOnAGXPMGR(bus: apBus)
                try coordinator.startAGXRTKit()
                try coordinator.completeAGXRTKitOnline()
                try coordinator.activateAGXWorkloadEngine()
                try coordinator.powerOnDCPPMGR(bus: apBus)
                try coordinator.completeDCPRTKitOnline()
                try coordinator.completeDCPPanelPowerOn()
                try coordinator.lockDCPDisplayMode(width: Int(timing.width), height: Int(timing.height))
                hvCoordinator = coordinator
            }
            liveDCP = try VPhoneDCPLiveDisplay(directory, firstFrame: 1, series: liveSeries, queries: nil, timing: timing)
        }
        defer {
            liveDCP?.stop()
            hvCoordinator?.sink.invalidate()
        }
        func executeVM() throws -> VPhoneH26FirmwareEntry.Observation {
        let smc = try mode == .bootMailbox || mode.displayBank ? VPhoneDCPSMC(board?.devices["smc"]) : nil
        var display = try mode == .display || mode.monitorExclusive ?
            VPhoneDCPDisplayIO(board?.devices["disp0"], dcp: board?.devices["dcp"], emptySnapshot: mode.emptySnapshot) : nil
        if mode.displayBank {
            display?.bank = try VPhoneDCPDisplayBank(board?.devices["disp0"], timing: mode.timing != nil,
                                                     dsiPorts: mode.dsi == .ports, extended: swaps > 2, series: series)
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
                                             programming: mode.programming, timing: mode.timing, series: series)
            if let version = mode.adsVersion { display?.ads = try VPhoneDCPADS(board, version: version) }
            if let dsi = mode.dsi { display?.dsi = try VPhoneDCPDSI(board, mode: dsi) }
            if mode == .m3PMGR || mode.gp13 != nil {
                display?.performance = try VPhoneDCPPerformance(board, notify: mode.gp13 != nil, series: series)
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
        let uat = try mode.gfxAGXVariant.map {
            try VPhoneGFXUATLayout(physical: physical, sgx: board?.devices["sgx"], variant: $0)
        }
        let tables: VPhoneH26GFXTableWindow?
        switch mode {
        case .tables: tables = try VPhoneH26GFXTableWindow(image)
        case _ where mode.gfxPlatformAddresses:
            guard let device = board?.devices["gfx-asc"] else { throw VPhoneT8110Error("Missing D16AP gfx-asc device") }
            let platform = try VPhoneH26GFXTableWindow.Platform(device: device)
            tables = try VPhoneH26GFXTableWindow(image, guestBase: physical, platform: platform, uat: uat?.patchbayUAT)
        case _ where mode.gfxMemory: tables = try VPhoneH26GFXTableWindow(image, guestBase: physical)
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
        try requireHV(hv_vm_create(nil), "create isolated ASC")
        defer { hv_vm_destroy() }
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
        var uatGptbat: UnsafeMutableRawPointer?
        var uatPPL: UnsafeMutableRawPointer?
        var uatSharedData: UnsafeMutableRawPointer?
        var uatH11Data: UnsafeMutableRawPointer?
        var uatH14Data: UnsafeMutableRawPointer?
        var uatH16Data: UnsafeMutableRawPointer?
        var uatH17Data: UnsafeMutableRawPointer?
        var uatSharedTables: UnsafeMutableRawPointer?
        var uatMapped = [(UInt64, Int)]()
        defer {
            for (ipa, length) in uatMapped.reversed() { hv_vm_unmap(ipa, length) }
            if let uatSharedTables { munmap(uatSharedTables, VPhoneGFXUATLayout.sharedTableBytes) }
            if let uatH17Data { munmap(uatH17Data, VPhoneGFXUATLayout.h17DataBytes) }
            if let uatH16Data { munmap(uatH16Data, VPhoneGFXUATLayout.h16DataBytes) }
            if let uatH14Data { munmap(uatH14Data, VPhoneGFXUATLayout.h14DataBytes) }
            if let uatH11Data { munmap(uatH11Data, VPhoneGFXUATLayout.h11DataBytes) }
            if let uatSharedData { munmap(uatSharedData, VPhoneGFXUATLayout.sharedDataBytes) }
            if let uatPPL { munmap(uatPPL, VPhoneGFXUATLayout.pplSize) }
            if let uatGptbat { munmap(uatGptbat, VPhoneGFXUATLayout.gptbatSize) }
        }
        if let uat {
            func allocUAT(_ size: Int) throws -> UnsafeMutableRawPointer {
                guard let mem = mmap(nil, size, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0),
                      mem != MAP_FAILED else { throw VPhoneT8110Error("Unavailable GFX UAT storage") }
                return mem
            }
            let gptMem = try allocUAT(VPhoneGFXUATLayout.gptbatSize)
            uatGptbat = gptMem
            let pplMem = try allocUAT(VPhoneGFXUATLayout.pplSize)
            uatPPL = pplMem
            let dataMem = try allocUAT(VPhoneGFXUATLayout.sharedDataBytes)
            uatSharedData = dataMem
            let tableMem = try allocUAT(VPhoneGFXUATLayout.sharedTableBytes)
            uatSharedTables = tableMem
            uat.initialPPL.copyBytes(to: pplMem.assumingMemoryBound(to: UInt8.self), count: VPhoneGFXUATLayout.pplSize)
            uat.initialSharedData.copyBytes(to: dataMem.assumingMemoryBound(to: UInt8.self),
                                            count: VPhoneGFXUATLayout.sharedDataBytes)
            uat.sharedTables.copyBytes(to: tableMem.assumingMemoryBound(to: UInt8.self),
                                       count: VPhoneGFXUATLayout.sharedTableBytes)
            guard mprotect(tableMem, VPhoneGFXUATLayout.sharedTableBytes, PROT_READ) == 0 else {
                throw VPhoneT8110Error("Cannot write-protect GFX UAT shared tables")
            }
            let rw = UInt64(HV_MEMORY_READ | HV_MEMORY_WRITE)
            try requireHV(hv_vm_map(gptMem, uat.gptbatBase, VPhoneGFXUATLayout.gptbatSize, rw), "map GFX GPTBAT")
            uatMapped.append((uat.gptbatBase, VPhoneGFXUATLayout.gptbatSize))
            try requireHV(hv_vm_map(pplMem, uat.pplBase, VPhoneGFXUATLayout.pplSize, rw), "map GFX PPL handoff")
            uatMapped.append((uat.pplBase, VPhoneGFXUATLayout.pplSize))
            try requireHV(hv_vm_map(dataMem, uat.sharedDataBase, VPhoneGFXUATLayout.sharedDataBytes, rw), "map GFX shared data")
            uatMapped.append((uat.sharedDataBase, VPhoneGFXUATLayout.sharedDataBytes))
            if let h11Base = uat.h11DataBase, let initialH11 = uat.initialH11Data {
                let h11Mem = try allocUAT(VPhoneGFXUATLayout.h11DataBytes)
                uatH11Data = h11Mem
                initialH11.copyBytes(to: h11Mem.assumingMemoryBound(to: UInt8.self),
                                     count: VPhoneGFXUATLayout.h11DataBytes)
                try requireHV(hv_vm_map(h11Mem, h11Base, VPhoneGFXUATLayout.h11DataBytes, rw), "map GFX H11 shared data")
                uatMapped.append((h11Base, VPhoneGFXUATLayout.h11DataBytes))
            }
            if let h14Base = uat.h14DataBase, let initialH14 = uat.initialH14Data {
                let h14Mem = try allocUAT(VPhoneGFXUATLayout.h14DataBytes)
                uatH14Data = h14Mem
                initialH14.copyBytes(to: h14Mem.assumingMemoryBound(to: UInt8.self),
                                     count: VPhoneGFXUATLayout.h14DataBytes)
                try requireHV(hv_vm_map(h14Mem, h14Base, VPhoneGFXUATLayout.h14DataBytes, rw), "map GFX H14 shared data")
                uatMapped.append((h14Base, VPhoneGFXUATLayout.h14DataBytes))
            }
            if let h16Base = uat.h16DataBase, let initialH16 = uat.initialH16Data {
                let h16Mem = try allocUAT(VPhoneGFXUATLayout.h16DataBytes)
                uatH16Data = h16Mem
                initialH16.copyBytes(to: h16Mem.assumingMemoryBound(to: UInt8.self),
                                     count: VPhoneGFXUATLayout.h16DataBytes)
                try requireHV(hv_vm_map(h16Mem, h16Base, VPhoneGFXUATLayout.h16DataBytes, rw), "map GFX H16 shared data")
                uatMapped.append((h16Base, VPhoneGFXUATLayout.h16DataBytes))
            }
            if let h17Base = uat.h17DataBase, let initialH17 = uat.initialH17Data {
                let h17Mem = try allocUAT(VPhoneGFXUATLayout.h17DataBytes)
                uatH17Data = h17Mem
                initialH17.copyBytes(to: h17Mem.assumingMemoryBound(to: UInt8.self),
                                     count: VPhoneGFXUATLayout.h17DataBytes)
                try requireHV(hv_vm_map(h17Mem, h17Base, VPhoneGFXUATLayout.h17DataBytes, rw), "map GFX H17 shared data")
                uatMapped.append((h17Base, VPhoneGFXUATLayout.h17DataBytes))
            }
            try requireHV(hv_vm_map(tableMem, uat.sharedL2Base, VPhoneGFXUATLayout.sharedTableBytes, UInt64(HV_MEMORY_READ)),
                          "map GFX shared L2/L3 tables")
            uatMapped.append((uat.sharedL2Base, VPhoneGFXUATLayout.sharedTableBytes))
        }
        let target = VPhoneH26FirmwareEntry.Target.asc(mode, image, payload)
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
        var observedHaltStates = [UInt32]()
        let haltStateBuffer = (uat?.hostHaltStateVA != nil)
            ? uatH11Data.map { UnsafeMutableRawPointer($0 + VPhoneGFXUATLayout.h11RegionDHaltStateOffset) }
            : nil
        return try VPhoneH26FirmwareEntry.observe(target, member: image.tag,
                                               ipa: physical + UInt64(image.entryOffset), physical: physical,
                                               virtual: image.base, codeEnd: base + UInt64(pages.executableBytes),
                                               gfx: mode.gfxSetup ? tables.map { VPhoneH26GFXEntry($0, restriction: restriction) } : nil,
                                               gfxCPU: gfxCPU, gfxFender: gfxFender, gfxSGX: gfxSGX, gfxUAT: uat,
                                               gfxG14Bridge: gfxG14Bridge,
                                               haltStateBuffer: haltStateBuffer,
                                               onHaltState: { observedHaltStates.append($0) },
                                               stageAGXDoorbell: { step in
                                                   if step >= 1, let hvCoordinator, hvCoordinator.agxState == .agxColdResetWaking {
                                                       try hvCoordinator.completeAGXRTKitOnline()
                                                       try hvCoordinator.activateAGXWorkloadEngine()
                                                   }
                                                   if step >= 1, mode == .gfxAGXG14HVWorkers,
                                                      let externalZeroCopyGFX, let bridge = gfxG14Bridge {
                                                       guard bridge.renderedFrameCount == step else {
                                                           throw VPhoneT8110Error("Expected AGX Frame \(step) before --gfx-worker Doorbell \(step)")
                                                       }
                                                       try externalZeroCopyGFX.onFrame0Ready(bridge.renderedFrame(at: 0))
                                                   }
                                                   if step >= 1, livePresentedFrames.count < step,
                                                      let liveDCP, let liveSurface0, let liveSurface1,
                                                      let bridge = gfxG14Bridge {
                                                       let priorIndex = step - 1
                                                       guard bridge.renderedFrameCount == step else {
                                                           throw VPhoneT8110Error("Expected AGX Frame \(step) before Doorbell \(step) live DCP swap")
                                                       }
                                                       let frame = try bridge.renderedFrame(at: priorIndex)
                                                       let surface = priorIndex.isMultiple(of: 2) ? liveSurface0 : liveSurface1
                                                       let (composited, rect) = try VPhoneGFXG14Bridge.compositeForBootDisplay(
                                                           agxPixels: frame.pixels, target: surface, sourceAddress: frame.address)
                                                       try liveDCP.present(frame: step, surface: surface, pixels: composited)
                                                       if let hvCoordinator {
                                                           let reply = liveDCP.report.replies[priorIndex]
                                                           _ = try hvCoordinator.publishDCPScanout(
                                                               frameIndex: priorIndex,
                                                               swapID: UInt32(reply.id),
                                                               agxRenderTargetAddress: frame.address,
                                                               dcpLayerAddress: surface.address,
                                                               planeFirstAddress: reply.first,
                                                               planeSecondAddress: reply.second,
                                                               surface: surface,
                                                               pixels: composited)
                                                       }
                                                       livePresentedFrames.append((frame, composited, rect))
                                                   }
                                                   guard let uat else { return }
                                                   if uat.variant.isStream {
                                                       try gfxG14Bridge?.stageStreamFrame(step)
                                                       if let uatH11Data, let uatH14Data, let uatH16Data, let uatH17Data {
                                                           uat.stageStreamFrame(
                                                               step: step,
                                                               h11: UnsafeMutableRawBufferPointer(start: uatH11Data, count: VPhoneGFXUATLayout.h11DataBytes),
                                                               h14: UnsafeMutableRawBufferPointer(start: uatH14Data, count: VPhoneGFXUATLayout.h14DataBytes),
                                                               h16: UnsafeMutableRawBufferPointer(start: uatH16Data, count: VPhoneGFXUATLayout.h16DataBytes),
                                                               h17: UnsafeMutableRawBufferPointer(start: uatH17Data, count: VPhoneGFXUATLayout.h17DataBytes))
                                                       }
                                                   }
                                                   let wptr = uat.doorbellWritePointerValue(step: step).littleEndian
                                                   if let uatH11Data {
                                                       let buf = UnsafeMutableRawBufferPointer(start: uatH11Data,
                                                                                               count: VPhoneGFXUATLayout.h11DataBytes)
                                                       for offset in uat.doorbellWritePointerOffsets(step: step) {
                                                           buf.storeBytes(of: wptr, toByteOffset: offset, as: UInt32.self)
                                                       }
                                                   }
                                                   if let uatH14Data,
                                                      let offset = uat.doorbellH14WritePointerOffset(step: step) {
                                                       UnsafeMutableRawBufferPointer(start: uatH14Data,
                                                                                     count: VPhoneGFXUATLayout.h14DataBytes)
                                                           .storeBytes(of: wptr, toByteOffset: offset, as: UInt32.self)
                                                   }
                                                   if let uatH17Data,
                                                      let offset = uat.doorbellH17WritePointerOffset(step: step) {
                                                       UnsafeMutableRawBufferPointer(start: uatH17Data,
                                                                                     count: VPhoneGFXUATLayout.h17DataBytes)
                                                           .storeBytes(of: wptr, toByteOffset: offset, as: UInt32.self)
                                                   }
                                               },
                                               onMidStreamPreQuiesce: (mode == .gfxAGXG14HVPowerReset || mode == .gfxAGXG14HVWorkersReset) ? {
                                                   if mode == .gfxAGXG14HVWorkersReset {
                                                       guard let externalZeroCopyGFX, let bridge = gfxG14Bridge else {
                                                           throw VPhoneT8110Error("Missing zero-copy hooks in --gfx-worker mid-stream quiesce")
                                                       }
                                                       try externalZeroCopyGFX.onFrame0Ready(bridge.renderedFrame(at: 0))
                                                       return
                                                   }
                                                   guard livePresentedFrames.isEmpty,
                                                         let liveDCP, let liveSurface0,
                                                         let bridge = gfxG14Bridge,
                                                         let hvCoordinator else {
                                                       throw VPhoneT8110Error("Unexpected mid-stream AGX quiesce state")
                                                   }
                                                   let frame0 = try bridge.renderedFrame(at: 0)
                                                   let (composited0, rect0) = try VPhoneGFXG14Bridge.compositeForBootDisplay(
                                                       agxPixels: frame0.pixels, target: liveSurface0, sourceAddress: frame0.address)
                                                   try liveDCP.present(frame: 1, surface: liveSurface0, pixels: composited0)
                                                   let reply0 = liveDCP.report.replies[0]
                                                   let preResetEpoch = hvCoordinator.displayEpoch
                                                   _ = try hvCoordinator.publishDCPScanout(
                                                       frameIndex: 0,
                                                       swapID: UInt32(reply0.id),
                                                       agxRenderTargetAddress: frame0.address,
                                                       dcpLayerAddress: liveSurface0.address,
                                                       planeFirstAddress: reply0.first,
                                                       planeSecondAddress: reply0.second,
                                                       surface: liveSurface0,
                                                       pixels: composited0)
                                                   livePresentedFrames.append((frame0, composited0, rect0))
                                                   hvStaleFramePayload = (composited0, liveSurface0, preResetEpoch)
                                                   try hvCoordinator.beginAGXIdleQuiesce()
                                               } : nil,
                                               onColdResetWake: mode == .gfxAGXG14HVPowerReset ? {
                                                   guard let hvCoordinator,
                                                         let stale = hvStaleFramePayload else {
                                                       throw VPhoneT8110Error("Unexpected AGX cold-reset wake callback state")
                                                   }
                                                   try hvCoordinator.completeAGXIdleQuiesce()
                                                   let epochs = try hvCoordinator.beginAGXColdResetWake(fenceDisplaySink: true)
                                                   guard epochs.agxEpoch == 2, epochs.displayEpoch == 2 else {
                                                       throw VPhoneT8110Error("Expected epoch=2 after cold-reset wake fence")
                                                   }
                                                   // Prove reset invalidates stale pre-reset frame callbacks on VPhoneDisplaySink.
                                                   let acceptedStale = hvCoordinator.trySubmitRawFrameToSink(
                                                       pixels: stale.pixels,
                                                       width: stale.surface.width,
                                                       height: stale.surface.height,
                                                       stride: stale.surface.stride,
                                                       epoch: stale.staleEpoch)
                                                   guard !acceptedStale, hvCoordinator.sink.rejectedFrameCount == 1 else {
                                                       throw VPhoneT8110Error("Stale pre-reset frame callback was not rejected by VPhoneDisplaySink")
                                                   }
                                               } : nil,
                                               io: io, smc: smc, display: display, service: service, syslog: log,
                                               channel: channel, rings: rings, smcPage: smcPage, traceEntry: traceEntry,
                                               series: series, prepareLayer: prepareLayer, redrawLayers: redraw != nil,
                                               didSwap: didSwap) {
            let changed = try initial.withUnsafeBytes { raw in
                let page = VPhoneDeviceRAM.pageSize
                guard memcmp(payload, raw.baseAddress!, image.codeBytes) == 0 else {
                    throw VPhoneT8110Error("Unexpected ASC code change")
                }
                return stride(from: pages.executableBytes, to: data.upperBound, by: page).filter {
                    memcmp(storage + $0, raw.baseAddress! + ($0 - pages.prefix), page) != 0
                }.count
            }
            var result = VPhoneH26FirmwareEntry.Changes(data: changed)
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
            if let uat, let uatGptbat, let uatPPL, let uatSharedData {
                let gpt = Data(bytes: uatGptbat, count: VPhoneGFXUATLayout.gptbatSize)
                let ppl = Data(bytes: uatPPL, count: VPhoneGFXUATLayout.pplSize)
                let shared = Data(bytes: uatSharedData, count: VPhoneGFXUATLayout.sharedDataBytes)
                let h11 = uatH11Data.map { Data(bytes: $0, count: VPhoneGFXUATLayout.h11DataBytes) }
                let h14 = uatH14Data.map { Data(bytes: $0, count: VPhoneGFXUATLayout.h14DataBytes) }
                let h16 = uatH16Data.map { Data(bytes: $0, count: VPhoneGFXUATLayout.h16DataBytes) }
                let h17 = uatH17Data.map { Data(bytes: $0, count: VPhoneGFXUATLayout.h17DataBytes) }
                result.gfxUAT = try uat.report(gptbat: gpt, ppl: ppl, sharedData: shared,
                                               h11Data: h11, h14Data: h14, h16Data: h16, h17Data: h17,
                                               observedHaltStates: observedHaltStates.isEmpty ? nil : observedHaltStates)
            }
            return result
        }
        }
        var observation = try executeVM()
        if let externalZeroCopyGFX, let bridge = gfxG14Bridge, mode.gfxH23MultiprocessWorkersEnabled {
            try externalZeroCopyGFX.onFrame1Ready(bridge.renderedFrame(at: 1))
        }
        // AGX HV VM is fully torn down before booting the isolated DCP VM for live display scanout.
        if mode.gfxDCPScanoutEnabled, let bridge = gfxG14Bridge {
            guard let board, let directory else {
                throw VPhoneT8110Error("Missing board or firmware directory for live AGX->DCP scanout")
            }
            let scanout = try runDCPScanout(bridge: bridge, board: board, directory: directory)
            bridge.attachDCPScanout(scanout)
            if let prior = observation.gfxG14Bridge {
                observation.gfxG14Bridge = prior.with(dcpScanout: scanout)
            }
        }
        if let multiMode = mode.gfxDCPMultiFrameScanoutMode, let bridge = gfxG14Bridge {
            let multiScanout: VPhoneGFXG14Bridge.DCPMultiFrameScanout
            switch multiMode {
            case .noIRQ, .displayIRQ:
                guard let board, let directory else {
                    throw VPhoneT8110Error("Missing board or firmware directory for multi-frame AGX->DCP scanout")
                }
                multiScanout = try runDCPMultiFrameScanout(bridge: bridge, board: board, directory: directory,
                                                           displayIRQ: multiMode == .displayIRQ)
            case .liveStream, .liveCycle, .liveStreamWrap:
                let expectedFrames = mode.gfxAGXStreamFrameCount
                guard let liveDCP, let liveSurface0, let liveSurface1,
                      livePresentedFrames.count == expectedFrames - 1 else {
                    throw VPhoneT8110Error("Missing interleaved live DCP frame handoffs before AGX doorbells")
                }
                let deliveryMode: String = switch multiMode {
                case .liveStreamWrap: "live-stream-wrap"
                case .liveCycle: "live-cycle"
                default: "live-stream"
                }
                multiScanout = try finishLiveDCPMultiFrameScanout(
                    bridge: bridge, liveDCP: liveDCP,
                    surface0: liveSurface0, surface1: liveSurface1,
                    priorFrames: livePresentedFrames,
                    deliveryMode: deliveryMode)
            case .displayCycle, .displayStream:
                guard let board, let directory else {
                    throw VPhoneT8110Error("Missing board or firmware directory for AGX->DCP cycle/stream scanout")
                }
                multiScanout = try runDCPStreamCycleScanout(
                    bridge: bridge, board: board, directory: directory,
                    series: multiMode == .displayStream ? .stream : .cycle)
            }
            bridge.attachDCPMultiFrameScanout(multiScanout)
            var runtimeReport: VPhoneT8110RuntimeCoordinator.Report?
            if let hvCoordinator, let liveDCP, let liveSurface0, let liveSurface1 {
                let finalIdx = mode.gfxAGXStreamFrameCount - 1
                let finalFrame = try bridge.renderedFrame(at: finalIdx)
                let finalSurface = finalIdx.isMultiple(of: 2) ? liveSurface0 : liveSurface1
                let (finalComposited, _) = try VPhoneGFXG14Bridge.compositeForBootDisplay(
                    agxPixels: finalFrame.pixels, target: finalSurface, sourceAddress: finalFrame.address)
                let finalReply = liveDCP.report.replies[finalIdx]
                _ = try hvCoordinator.publishDCPScanout(
                    frameIndex: finalIdx,
                    swapID: UInt32(finalReply.id),
                    agxRenderTargetAddress: finalFrame.address,
                    dcpLayerAddress: finalSurface.address,
                    planeFirstAddress: finalReply.first,
                    planeSecondAddress: finalReply.second,
                    surface: finalSurface,
                    pixels: finalComposited)
                runtimeReport = hvCoordinator.report()
            }
            if let prior = observation.gfxG14Bridge {
                observation.gfxG14Bridge = prior.with(dcpMultiFrameScanout: multiScanout,
                                                      hvRuntimeIntegration: runtimeReport)
            }
        }
        return observation
    }

    private static func runDCPScanout(bridge: VPhoneGFXG14Bridge, board: VPhoneD16Board,
                                      directory: URL) throws -> VPhoneGFXG14Bridge.DCPScanout {
        let agxPixels = try bridge.renderedPixels()
        let timing = try T8110Lab.bootTiming(directory, board)
        let trace = try VPhoneFrameTrace.diagnostic(board, timing: timing)
        let memory = try VPhoneFrameMemory(trace, board: board, reserveDisplayIPC: true)
        try memory.configureDisplay()
        let target = memory.buffers[0].target
        let (composited, layerRect) = try VPhoneGFXG14Bridge.compositeForBootDisplay(agxPixels: agxPixels, target: target)
        let uat = VPhoneDMA(memory.ram, .uat(contexts: trace.contexts, context: trace.context))
        let dest = try uat.destination(at: target.address, count: composited.count)
        try dest.commit(composited)
        let bootFrames = try VPhoneDCPBootFrame.bind(memory, buffers: [(0, dest.ranges)])
        guard bootFrames.count == 1 else { throw VPhoneT8110Error("Expected one DCP boot frame") }
        let dcpObs = try VPhoneASCEntry.run(VPhoneASCPreload.loadDCP(directory), mode: .swapStatus,
                             board: board, directory: directory, bootFrames: bootFrames)
        let planes = try T8110Lab.bootPlanes(dcpObs, bootFrames, displayIRQ: false, cycle: nil)
        guard let plane = planes.planes.first,
              let firstAddress = plane.firstAddress, let secondAddress = plane.secondAddress,
              let endResult = planes.afk.endResult else {
            throw VPhoneT8110Error("Missing programmed DCP Window-0 plane after SWAP_END")
        }
        let readback = try bootFrames[0].read(plane)
        let matched = readback == composited
        guard matched else { throw VPhoneT8110Error("DART-DCP hardware readback differs from AGX-rendered scanout") }
        func hex(_ value: UInt64) -> String { "0x" + String(value, radix: 16) }
        func hex32(_ value: UInt32) -> String { String(format: "0x%08x", value) }
        let cornerX = layerRect[0], cornerY = layerRect[1]
        let centerX = cornerX + (VPhoneGFXG14Bridge.renderWidth / 2) * 16 + 8
        let centerY = cornerY + (VPhoneGFXG14Bridge.renderHeight / 2) * 16 + 8
        let cornerPixel = readback.u32(cornerY * target.stride + cornerX * 4)
        let centerPixel = readback.u32(centerY * target.stride + centerX * 4)
        return VPhoneGFXG14Bridge.DCPScanout(
            dcpStop: dcpObs.stop,
            dcpChangedTextPages: dcpObs.changedTextPages,
            afkPhase: planes.afk.phase.rawValue,
            swapEndResult: endResult,
            planeWrites: plane.writes,
            planeFirstAddress: hex(firstAddress),
            planeSecondAddress: hex(secondAddress),
            displayWidth: target.width,
            displayHeight: target.height,
            displayStride: target.stride,
            checkedBytes: readback.count,
            layerRect: layerRect,
            scanoutCornerPixelBGRA: hex32(cornerPixel),
            scanoutCenterPixelBGRA: hex32(centerPixel),
            scanoutSHA256: VPhoneGFXG14Bridge.sha256Hex(readback),
            bytesMatched: matched)
    }

    private static func runDCPMultiFrameScanout(bridge: VPhoneGFXG14Bridge, board: VPhoneD16Board,
                                                directory: URL, displayIRQ: Bool) throws -> VPhoneGFXG14Bridge.DCPMultiFrameScanout {
        guard bridge.renderedFrameCount == 2 else {
            throw VPhoneT8110Error("Expected two completed AGX frames for double-buffered DCP swap")
        }
        let frame0 = try bridge.renderedFrame(at: 0)
        let frame1 = try bridge.renderedFrame(at: 1)
        guard frame0.address == VPhoneGFXG14Bridge.outputBufferVA,
              frame1.address == VPhoneGFXG14Bridge.outputBuffer2VA,
              frame0.sha256 != frame1.sha256 else {
            throw VPhoneT8110Error("Expected two distinct double-buffered AGX UAT frames")
        }
        let timing = try T8110Lab.bootTiming(directory, board)
        let trace = try VPhoneFrameTrace.diagnostic(board, timing: timing)
        let memory = try VPhoneFrameMemory(trace, board: board, reserveDisplayIPC: true, doubleBuffered: true)
        try memory.configureDisplay()
        guard memory.buffers.count == 2 else { throw VPhoneT8110Error("Expected two DCP display buffers") }
        let target0 = memory.buffers[0].target
        let target1 = memory.buffers[1].target
        let (composited0, rect0) = try VPhoneGFXG14Bridge.compositeForBootDisplay(
            agxPixels: frame0.pixels, target: target0, sourceAddress: frame0.address)
        let (composited1, rect1) = try VPhoneGFXG14Bridge.compositeForBootDisplay(
            agxPixels: frame1.pixels, target: target1, sourceAddress: frame1.address)
        guard rect0 == rect1, composited0 != composited1 else {
            throw VPhoneT8110Error("Expected distinct composited boot display frames")
        }
        let uat = VPhoneDMA(memory.ram, .uat(contexts: trace.contexts, context: trace.context))
        let dest0 = try uat.destination(at: target0.address, count: composited0.count)
        try dest0.commit(composited0)
        let dest1 = try uat.destination(at: target1.address, count: composited1.count)
        try dest1.commit(composited1)
        let bootFrames = try VPhoneDCPBootFrame.bind(memory, buffers: [(0, dest0.ranges), (1, dest1.ranges)])
        guard bootFrames.count == 2 else { throw VPhoneT8110Error("Expected two bound DCP boot frames") }
        let dcpObs = try VPhoneASCEntry.run(VPhoneASCPreload.loadDCP(directory), mode: displayIRQ ? .displayNew : .secondNew,
                             board: board, directory: directory, bootFrames: bootFrames)
        let result = try T8110Lab.bootPlanes(dcpObs, bootFrames, displayIRQ: displayIRQ, cycle: nil)
        guard result.planes.count == (displayIRQ ? 2 : 1),
              let previousSwap = result.afk.previousSwap,
              let swapID1 = result.afk.swapID,
              let endResult1 = result.afk.endResult,
              let endFields = result.afk.endFields,
              let plane0 = result.planes.first,
              let plane0First = plane0.firstAddress,
              let plane0Second = plane0.secondAddress else {
            throw VPhoneT8110Error("Incomplete double-buffered DCP swap sequence")
        }
        let readback0 = try bootFrames[0].read(plane0)
        guard readback0 == composited0 else {
            throw VPhoneT8110Error("DART-DCP readback for Frame 1 differs from AGX-rendered scanout")
        }
        let plane1: VPhoneDCPPlane? = displayIRQ ? result.planes[1] : nil
        let readback1: Data
        if let plane1 {
            readback1 = try bootFrames[1].read(plane1)
        } else {
            readback1 = try bootFrames[1].readSubmitted()
        }
        guard readback1 == composited1 else {
            throw VPhoneT8110Error("DART-DCP readback for Frame 2 differs from AGX-rendered scanout")
        }
        func hex(_ value: UInt64) -> String { "0x" + String(value, radix: 16) }
        func hex32(_ value: UInt32) -> String { String(format: "0x%08x", value) }
        func samplePixels(_ data: Data, target: VPhoneFrameSurface, rect: [Int]) -> (UInt32, UInt32) {
            let cornerX = rect[0], cornerY = rect[1]
            let centerX = cornerX + (VPhoneGFXG14Bridge.renderWidth / 2) * 16 + 8
            let centerY = cornerY + (VPhoneGFXG14Bridge.renderHeight / 2) * 16 + 8
            return (data.u32(cornerY * target.stride + cornerX * 4),
                    data.u32(centerY * target.stride + centerX * 4))
        }
        let (corner0, center0) = samplePixels(readback0, target: target0, rect: rect0)
        let (corner1, center1) = samplePixels(readback1, target: target1, rect: rect1)
        let sha0 = VPhoneGFXG14Bridge.sha256Hex(readback0)
        let sha1 = VPhoneGFXG14Bridge.sha256Hex(readback1)
        guard sha0 != sha1 else { throw VPhoneT8110Error("Double-buffered DCP scanout frames must differ") }
        let swap0 = VPhoneGFXG14Bridge.DCPFrameSwap(
            frameIndex: 0,
            swapID: previousSwap.id,
            sequence: 8,
            agxRenderTargetAddress: hex(frame0.address),
            agxRenderSHA256: frame0.sha256,
            dcpBufferIndex: 0,
            dcpLayerAddress: hex(bootFrames[0].layer.surface.address),
            planeProgrammed: true,
            planeWrites: plane0.writes,
            planeFirstAddress: hex(plane0First),
            planeSecondAddress: hex(plane0Second),
            swapEndResult: 0,
            checkedBytes: readback0.count,
            scanoutCornerPixelBGRA: hex32(corner0),
            scanoutCenterPixelBGRA: hex32(center0),
            scanoutSHA256: sha0,
            bytesMatched: true,
            presentedBeforeNextAGXDoorbell: nil)
        let swap1 = VPhoneGFXG14Bridge.DCPFrameSwap(
            frameIndex: 1,
            swapID: swapID1,
            sequence: result.afk.sequence,
            agxRenderTargetAddress: hex(frame1.address),
            agxRenderSHA256: frame1.sha256,
            dcpBufferIndex: 1,
            dcpLayerAddress: hex(bootFrames[1].layer.surface.address),
            planeProgrammed: plane1 != nil,
            planeWrites: plane1?.writes,
            planeFirstAddress: plane1?.firstAddress.map(hex),
            planeSecondAddress: plane1?.secondAddress.map(hex),
            swapEndResult: endResult1,
            checkedBytes: readback1.count,
            scanoutCornerPixelBGRA: hex32(corner1),
            scanoutCenterPixelBGRA: hex32(center1),
            scanoutSHA256: sha1,
            bytesMatched: true,
            presentedBeforeNextAGXDoorbell: nil)
        return VPhoneGFXG14Bridge.DCPMultiFrameScanout(
            deliveryMode: displayIRQ ? "display-irq" : "no-irq",
            dcpStop: dcpObs.stop,
            dcpChangedTextPages: dcpObs.changedTextPages,
            afkPhase: result.afk.phase.rawValue,
            afkSequence: result.afk.sequence,
            txCursor: result.progress.tx.reader,
            rxCursor: result.progress.rx.reader,
            displayIRQDelivered: result.displayIRQ != nil,
            displayIRQInput: result.displayIRQ?.input.rawValue,
            swapEndWord4: endFields.word4,
            swapEndWord36: endFields.word36,
            programmedPlanes: result.planes.count,
            displayWidth: target0.width,
            displayHeight: target0.height,
            displayStride: target0.stride,
            layerRect: rect0,
            totalCheckedBytes: readback0.count + readback1.count,
            distinctScanoutFrames: sha0 != sha1,
            swaps: [swap0, swap1])
    }

    private static func runDCPStreamCycleScanout(
        bridge: VPhoneGFXG14Bridge, board: VPhoneD16Board, directory: URL, series: VPhoneDCPAFK.Series
    ) throws -> VPhoneGFXG14Bridge.DCPMultiFrameScanout {
        let frameCount = series.rawValue
        guard bridge.renderedFrameCount == frameCount else {
            throw VPhoneT8110Error("Expected \(frameCount) completed AGX frames for DCP display scanout")
        }
        let timing = try T8110Lab.bootTiming(directory, board)
        let trace = try VPhoneFrameTrace.diagnostic(board, timing: timing)
        let memory = try VPhoneFrameMemory(trace, board: board, reserveDisplayIPC: true, doubleBuffered: true)
        try memory.configureDisplay()
        guard memory.buffers.count == 2 else { throw VPhoneT8110Error("Expected two DCP display buffers") }
        let target0 = memory.buffers[0].target
        let target1 = memory.buffers[1].target
        var frames = [VPhoneGFXG14Bridge.RenderedFrame]()
        var compositedFrames = [Data]()
        var layerRect = [Int]()
        frames.reserveCapacity(frameCount)
        compositedFrames.reserveCapacity(frameCount)
        for index in 0 ..< frameCount {
            let frame = try bridge.renderedFrame(at: index)
            let expectedAddr = index.isMultiple(of: 2)
                ? VPhoneGFXG14Bridge.outputBufferVA
                : VPhoneGFXG14Bridge.outputBuffer2VA
            guard frame.address == expectedAddr else {
                throw VPhoneT8110Error("Unexpected AGX render target address for stream frame \(index)")
            }
            let target = index.isMultiple(of: 2) ? target0 : target1
            let (composited, rect) = try VPhoneGFXG14Bridge.compositeForBootDisplay(
                agxPixels: frame.pixels, target: target, sourceAddress: frame.address)
            if index == 0 { layerRect = rect }
            guard rect == layerRect else {
                throw VPhoneT8110Error("Inconsistent composited display rect on frame \(index)")
            }
            frames.append(frame)
            compositedFrames.append(composited)
        }
        let uat = VPhoneDMA(memory.ram, .uat(contexts: trace.contexts, context: trace.context))
        let dest0 = try uat.destination(at: target0.address, count: compositedFrames[0].count)
        try dest0.commit(compositedFrames[0])
        let dest1 = try uat.destination(at: target1.address, count: compositedFrames[1].count)
        try dest1.commit(compositedFrames[1])
        let bootFrames = try VPhoneDCPBootFrame.bind(memory, buffers: [(0, dest0.ranges), (1, dest1.ranges)])
        guard bootFrames.count == 2 else { throw VPhoneT8110Error("Expected two bound DCP boot frames") }
        let cycle = try VPhoneDCPBootCycle(memory, frames: bootFrames, first: 0, series: series)
        let redraw: Redraw = { index, previous in
            let slot = index % 2
            return try cycle.submit(index, buffer: slot, pages: bootFrames[slot].pages,
                                    expected: compositedFrames[index], previous: previous) {
                compositedFrames[index]
            }
        }
        let dcpObs = try VPhoneASCEntry.run(VPhoneASCPreload.loadDCP(directory),
                             mode: series == .stream ? .displayStream : .displayCycle,
                             board: board, directory: directory, bootFrames: bootFrames,
                             redraw: redraw, stream: series == .stream ? .stream : nil)
        let result = try T8110Lab.bootPlanes(dcpObs, bootFrames, displayIRQ: true, cycle: cycle)
        guard result.planes.count == frameCount,
              cycle.checked == frameCount,
              let endFields = result.afk.endFields else {
            throw VPhoneT8110Error("Incomplete \(frameCount)-frame DCP display sequence")
        }
        func hex(_ value: UInt64) -> String { "0x" + String(value, radix: 16) }
        func hex32(_ value: UInt32) -> String { String(format: "0x%08x", value) }
        func samplePixels(_ data: Data, target: VPhoneFrameSurface, rect: [Int]) -> (UInt32, UInt32) {
            let cornerX = rect[0], cornerY = rect[1]
            let centerX = cornerX + (VPhoneGFXG14Bridge.renderWidth / 2) * 16 + 8
            let centerY = cornerY + (VPhoneGFXG14Bridge.renderHeight / 2) * 16 + 8
            return (data.u32(cornerY * target.stride + cornerX * 4),
                    data.u32(centerY * target.stride + centerX * 4))
        }
        var swaps = [VPhoneGFXG14Bridge.DCPFrameSwap]()
        var scanoutSHAs = Set<String>()
        var totalBytes = 0
        swaps.reserveCapacity(frameCount)
        for index in 0 ..< frameCount {
            let slot = index % 2
            let plane = result.planes[index]
            guard let firstAddr = plane.firstAddress, let secondAddr = plane.secondAddress else {
                throw VPhoneT8110Error("Missing programmed DCP plane address on swap \(index + 1)")
            }
            let target = slot == 0 ? target0 : target1
            let composited = compositedFrames[index]
            let (corner, center) = samplePixels(composited, target: target, rect: layerRect)
            let sha = VPhoneGFXG14Bridge.sha256Hex(composited)
            scanoutSHAs.insert(sha)
            totalBytes += composited.count
            swaps.append(VPhoneGFXG14Bridge.DCPFrameSwap(
                frameIndex: index,
                swapID: UInt32(index + 1),
                sequence: UInt16(8 + index * 3),
                agxRenderTargetAddress: hex(frames[index].address),
                agxRenderSHA256: frames[index].sha256,
                dcpBufferIndex: slot,
                dcpLayerAddress: hex(bootFrames[slot].layer.surface.address),
                planeProgrammed: true,
                planeWrites: plane.writes,
                planeFirstAddress: hex(firstAddr),
                planeSecondAddress: hex(secondAddr),
                swapEndResult: 0,
                checkedBytes: composited.count,
                scanoutCornerPixelBGRA: hex32(corner),
                scanoutCenterPixelBGRA: hex32(center),
                scanoutSHA256: sha,
                bytesMatched: true,
                presentedBeforeNextAGXDoorbell: nil))
        }
        return VPhoneGFXG14Bridge.DCPMultiFrameScanout(
            deliveryMode: series == .stream ? "display-stream" : "display-cycle",
            dcpStop: dcpObs.stop,
            dcpChangedTextPages: dcpObs.changedTextPages,
            afkPhase: result.afk.phase.rawValue,
            afkSequence: result.afk.sequence,
            txCursor: result.progress.tx.reader,
            rxCursor: result.progress.rx.reader,
            afkTXWraps: series == .stream ? result.afk.txWraps.count : nil,
            afkRXWraps: series == .stream ? result.afk.rxWraps.count : nil,
            displayIRQDelivered: result.displayIRQ != nil,
            displayIRQInput: result.displayIRQ?.input.rawValue,
            swapEndWord4: endFields.word4,
            swapEndWord36: endFields.word36,
            programmedPlanes: result.planes.count,
            displayWidth: target0.width,
            displayHeight: target0.height,
            displayStride: target0.stride,
            layerRect: layerRect,
            totalCheckedBytes: totalBytes,
            distinctScanoutFrames: scanoutSHAs.count == frameCount,
            swaps: swaps)
    }

    private static func finishLiveDCPMultiFrameScanout(
        bridge: VPhoneGFXG14Bridge,
        liveDCP: VPhoneDCPLiveDisplay,
        surface0: VPhoneFrameSurface,
        surface1: VPhoneFrameSurface,
        priorFrames: [(frame: VPhoneGFXG14Bridge.RenderedFrame, composited: Data, rect: [Int])],
        deliveryMode: String
    ) throws -> VPhoneGFXG14Bridge.DCPMultiFrameScanout {
        let frameCount = priorFrames.count + 1
        guard bridge.renderedFrameCount == frameCount else {
            throw VPhoneT8110Error("Expected \(frameCount) completed AGX frames for live dual-VM DCP streaming")
        }
        // Re-verify the penultimate frame stayed untouched in AGX UAT memory while the final frame rendered.
        let penultimateIndex = frameCount - 2
        let penultimateAgain = try bridge.renderedFrame(at: penultimateIndex)
        let finalFrame = try bridge.renderedFrame(at: frameCount - 1)
        let expectedPenultAddr = penultimateIndex.isMultiple(of: 2)
            ? VPhoneGFXG14Bridge.outputBufferVA
            : VPhoneGFXG14Bridge.outputBuffer2VA
        let expectedFinalAddr = (frameCount - 1).isMultiple(of: 2)
            ? VPhoneGFXG14Bridge.outputBufferVA
            : VPhoneGFXG14Bridge.outputBuffer2VA
        guard penultimateAgain == priorFrames[penultimateIndex].frame,
              penultimateAgain.address == expectedPenultAddr,
              finalFrame.address == expectedFinalAddr,
              penultimateAgain.sha256 != finalFrame.sha256 else {
            throw VPhoneT8110Error("Live AGX UAT double-buffered frames diverged")
        }
        let finalSurface = (frameCount - 1).isMultiple(of: 2) ? surface0 : surface1
        let (finalComposited, finalRect) = try VPhoneGFXG14Bridge.compositeForBootDisplay(
            agxPixels: finalFrame.pixels, target: finalSurface, sourceAddress: finalFrame.address)
        guard finalRect == priorFrames[0].rect else {
            throw VPhoneT8110Error("Inconsistent live composited display rect")
        }
        try liveDCP.present(frame: frameCount, surface: finalSurface, pixels: finalComposited)
        let report = liveDCP.report
        guard report.replies.count == frameCount else {
            throw VPhoneT8110Error("Expected \(frameCount) live DCP swap replies")
        }
        var allFrames = priorFrames
        allFrames.append((finalFrame, finalComposited, finalRect))
        func hex(_ value: UInt64) -> String { "0x" + String(value, radix: 16) }
        func hex32(_ value: UInt32) -> String { String(format: "0x%08x", value) }
        func samplePixels(_ data: Data, surface: VPhoneFrameSurface, rect: [Int]) -> (UInt32, UInt32) {
            let cornerX = rect[0], cornerY = rect[1]
            let centerX = cornerX + (VPhoneGFXG14Bridge.renderWidth / 2) * 16 + 8
            let centerY = cornerY + (VPhoneGFXG14Bridge.renderHeight / 2) * 16 + 8
            return (data.u32(cornerY * surface.stride + cornerX * 4),
                    data.u32(centerY * surface.stride + centerX * 4))
        }
        var swaps = [VPhoneGFXG14Bridge.DCPFrameSwap]()
        var scanoutSHAs = Set<String>()
        swaps.reserveCapacity(frameCount)
        for index in 0 ..< frameCount {
            let entry = allFrames[index]
            let reply = report.replies[index]
            let slot = index % 2
            let surface = slot == 0 ? surface0 : surface1
            let (corner, center) = samplePixels(entry.composited, surface: surface, rect: entry.rect)
            let sha = VPhoneGFXG14Bridge.sha256Hex(entry.composited)
            scanoutSHAs.insert(sha)
            swaps.append(VPhoneGFXG14Bridge.DCPFrameSwap(
                frameIndex: index,
                swapID: UInt32(reply.id),
                sequence: UInt16(reply.sequence),
                agxRenderTargetAddress: hex(entry.frame.address),
                agxRenderSHA256: entry.frame.sha256,
                dcpBufferIndex: slot,
                dcpLayerAddress: hex(surface.address),
                planeProgrammed: true,
                planeWrites: reply.writes,
                planeFirstAddress: hex(reply.first),
                planeSecondAddress: hex(reply.second),
                swapEndResult: reply.endResult,
                checkedBytes: entry.composited.count,
                scanoutCornerPixelBGRA: hex32(corner),
                scanoutCenterPixelBGRA: hex32(center),
                scanoutSHA256: sha,
                bytesMatched: true,
                presentedBeforeNextAGXDoorbell: index + 1 < frameCount))
        }
        let lastReply = report.replies[frameCount - 1]
        return VPhoneGFXG14Bridge.DCPMultiFrameScanout(
            deliveryMode: deliveryMode,
            dcpStop: "wait",
            dcpChangedTextPages: 0,
            afkPhase: "endReply",
            afkSequence: UInt16(lastReply.sequence),
            txCursor: lastReply.txCursor,
            rxCursor: lastReply.rxCursor,
            afkTXWraps: frameCount > 8 ? lastReply.txWraps : nil,
            afkRXWraps: frameCount > 8 ? lastReply.rxWraps : nil,
            displayIRQDelivered: true,
            displayIRQInput: "bit10",
            swapEndWord4: 0,
            swapEndWord36: 0,
            programmedPlanes: frameCount,
            displayWidth: surface0.width,
            displayHeight: surface0.height,
            displayStride: surface0.stride,
            layerRect: finalRect,
            totalCheckedBytes: report.checkedBytes,
            distinctScanoutFrames: scanoutSHAs.count == frameCount,
            swaps: swaps)
    }
}
