import Foundation
import Hypervisor
import os

/// First exits from unmodified firmware. The caller owns the VM mappings.
/// No device is attached and no unknown operation receives a response.
enum VPhoneH26FirmwareEntry {
    enum Target {
        case asc(VPhoneH26ASCEntry.Mode, VPhoneASCPreload, UnsafeMutableRawPointer)
        case application(bootArgs: UInt64, mode: VPhoneAPEntry.Mode,
                         ramBase: UInt64, ramSize: Int, ramPointer: UnsafeRawPointer,
                         mmio: VPhoneAPMMIO?, shadow: VPhoneAPShadow?)
    }

    struct Changes {
        var data = 0
        var text = 0
        var tables: VPhoneH26GFXTableWindow?
        var panel: VPhoneDCPDisplayTarget?
        var heap: VPhoneDCPHeap?
        var heapPages: Int?
        var reportNonzeroBytes: Int?
        var logNonzeroBytes: Int?
        var logPaddingChanged: Bool?
        var displayPages: [Int]?
        var tablePages: Int?
        var firstDescriptor: String?
        var gfxUAT: VPhoneGFXUATLayout.Report?
    }

    struct GFXTranslation: Encodable {
        let x3, x24: String
        let pc, vectors: VPhoneH26GFXWalk
    }

    struct MailboxSend: Encodable {
        let pc, syndrome, guestSyndrome, guestFaultPC: String
    }

    struct Wait: Encodable {
        let link: String?
        let irqMasked, fiqMasked: Bool
    }

    struct Observation: Encodable {
        let member: String
        let resetIPA: String
        let stop: String
        let pc: String
        let pcOffset: Int?
        let syndrome: String?
        let systemRegister: String?
        let handledWrites: [String]
        let handledReads: [String]
        let permissionSlots: Int
        let rejectedPermissionWrite: String?
        let sprrConfig: String?
        let dataStores: [VPhoneASCPreload.DataStore]
        let tuningProfile: String?
        let initialAON, finalAON, preLLCFlush: UInt32?
        let contextPointer: UInt64?
        let io: [VPhoneASCIOP.Access]?
        let gfxCPUIO: [VPhoneH26GFXCPUIO.Access]?
        let gfxFenderIO: [VPhoneGFXFenderIO.Access]?
        let gfxSGXIO: [VPhoneGFXSGXIO.Access]?
        let gfxSGXKicks: VPhoneGFXSGXIO.KickSummary?
        var gfxG14Bridge: VPhoneGFXG14Bridge.Report?
        let smc: VPhoneDCPSMC?
        let pendingIO: VPhoneASCIOP.Pending?
        let afk: VPhoneDCPAFK?
        let afkProgress: VPhoneDCPAFK.Progress?
        let displayTiming: VPhoneDCPBootCycle.HostTiming?
        let displayIO: [VPhoneDCPDisplayIO.Access]?
        let displayBank: VPhoneDCPDisplayBank?
        let displayPMGR: VPhoneDCPPMGR?
        let performance: VPhoneDCPPerformance?
        let pipe: VPhoneDCPPipe?
        let ads: VPhoneDCPADS?
        let dsi: VPhoneDCPDSI?
        let panel: VPhoneDCPDisplayTarget?
        let heap: VPhoneDCPHeap?
        let heapPages: Int?
        let service: VPhoneDCPServiceMemory?
        let reportNonzeroBytes: Int?
        let syslog: VPhoneDCPSyslog?
        let logNonzeroBytes: Int?
        let logPaddingChanged: Bool?
        let displayPages: [Int]?
        let command: VPhoneDCPCommand.Report?
        let allocation: VPhoneDCPVectorObserver.Entry?
        let fifoIO: [VPhoneASCFIFOTrace.Access]?
        let pendingPair: VPhoneASCFIFOTrace.Pair?
        let fifoMask: UInt32?
        let firstSend: MailboxSend?
        let replyAtWaitPC: String?
        let displayWakePC: String?
        let helloReadBeforeWait: Bool?
        let wait: Wait?
        let dataAbort: VPhoneDCPVectorObserver.Report?
        let observedSVCs: Int?
        let crash: VPhoneRTKitCrash?
        let diagnostics: [VPhoneDCPVectorObserver.Diagnostic]?
        let toAP: [VPhoneASCMailbox.Message]?
        let receivedByAP, sentByAP: [VPhoneASCMailbox.Message]?
        let receivedByIOP: [VPhoneASCMailbox.Message]?
        let readingByIOP: VPhoneASCMailbox.Message?
        let pendingForIOP: Int?
        let endpointMap: VPhoneRTKitEndpointMap?
        let requestedSystemEndpoints: [UInt8]?
        let power: VPhoneASCFIFOTrace.Power?
        let mailboxIRQ: [Bool]?
        let observedMDSCR: String?
        let physicalTimerControl: UInt64?
        let timerDelivery: VPhoneDCPTimerDelivery?
        let counterReads: Int
        let counterTicks: UInt64?
        let counterReturnPC: String?
        let counterLoop: VPhoneDCPExclusive.Trace?
        let exclusive: VPhoneExclusiveMonitor.Counts?
        let osLocked: Bool?
        let accessIPA: String?
        let guestSyndrome: String
        let guestFaultPC: String
        let guestFaultAddress: String
        let vectorBase: String
        let translationTable: String
        let translationTable1: String
        let tables: VPhoneH26GFXTableWindow?
        let tablePages: Int?
        let firstDescriptor: String?
        let translationControl: String
        let gfxTranslation: GFXTranslation?
        let gfxSetup: VPhoneH26GFXVectorSetup?
        let gfxGuard: VPhoneH26GFXGuardCPU.Report?
        let gfxUAT: VPhoneGFXUATLayout.Report?
        let coldResets: Int?
        let mmu: Bool
        var apSysRegs: VPhoneAPSysRegs.Report?
        let apMMIO: [VPhoneAPMMIO.Access]?
        let changedDataPages: Int
        let changedTextPages: Int
    }

    /// Locate `__rtk_unexpected_reset` (`b .`) dynamically from the boot
    /// resume-flag comparison against `0xbaadf1ac` (`LDR Xt, lit; CMP; B.EQ`).
    private static func findUnexpectedResetOffset(in image: VPhoneASCPreload) -> Int? {
        let limit = min(image.codeBytes, 0x2000)
        guard limit >= 12 else { return nil }
        for offset in stride(from: 0, to: limit - 12, by: 4) {
            let ldr = image.memory.u32(offset)
            guard (ldr & 0xFF00_0000) == 0x5800_0000 else { continue }
            var litImm = Int((ldr >> 5) & 0x7_FFFF)
            if litImm & 0x4_0000 != 0 { litImm -= 0x8_0000 }
            let litOffset = offset + litImm * 4
            guard litOffset >= 0, litOffset <= image.codeBytes - 8, litOffset.isMultiple(of: 8),
                  image.memory.u64(litOffset) == 0x0000_0000_BAAD_F1AC else { continue }
            let beq = image.memory.u32(offset + 8)
            guard (beq & 0xFF00_001F) == 0x5400_0000 else { continue }
            var brImm = Int((beq >> 5) & 0x7_FFFF)
            if brImm & 0x4_0000 != 0 { brImm -= 0x8_0000 }
            let target = (offset + 8) + brImm * 4
            guard target >= 0, target <= image.codeBytes - 4,
                  image.memory.u32(target) == 0x1400_0000 else { continue }
            return target
        }
        return nil
    }

    static func observe(_ target: Target, member: String, ipa: UInt64, physical: UInt64,
                        virtual: UInt64?, codeEnd: UInt64, gfx initialGFX: VPhoneH26GFXEntry? = nil,
                        gfxCPU initialGFXCPU: VPhoneH26GFXCPUIO? = nil,
                        gfxFender initialGFXFender: VPhoneGFXFenderIO? = nil,
                        gfxSGX initialGFXSGX: VPhoneGFXSGXIO? = nil,
                        gfxUAT: VPhoneGFXUATLayout? = nil,
                        gfxG14Bridge: VPhoneGFXG14Bridge? = nil,
                        haltStateBuffer: UnsafeMutableRawPointer? = nil,
                        onHaltState: ((UInt32) -> Void)? = nil,
                        stageAGXDoorbell: ((Int) throws -> Void)? = nil,
                        onMidStreamPreQuiesce: (() throws -> Void)? = nil,
                        onColdResetWake: (() throws -> Void)? = nil,
                        io initial: VPhoneASCIOP? = nil,
                        smc initialSMC: VPhoneDCPSMC? = nil,
                        display initialDisplay: VPhoneDCPDisplayIO? = nil,
                        service: VPhoneDCPServiceMemory? = nil,
                        syslog: UnsafeRawBufferPointer? = nil,
                        channel: UnsafeMutableRawBufferPointer? = nil,
                        rings: UnsafeMutableRawBufferPointer? = nil,
                        smcPage: UnsafeRawBufferPointer? = nil,
                        traceEntry: UInt64? = nil,
                        series: VPhoneDCPAFK.Series = .cycle,
                        prepareLayer: ((VPhoneDCPAFK, VPhoneDCPPlane?) throws -> VPhoneDCPBootLayer)? = nil,
                        redrawLayers: Bool = false, didSwap: VPhoneH26ASCEntry.SwapObserver? = nil,
                        changedPages: () throws -> Changes) throws -> Observation {
        var io = initial
        var gfx = initialGFX
        var gfxCPU = initialGFXCPU
        var gfxFender = initialGFXFender
        var gfxSGX = initialGFXSGX
        var guarded: VPhoneH26GFXGuardCPU?
        var smc = initialSMC
        var display = initialDisplay
        var fifo: VPhoneASCFIFOTrace?
        var pendingPair: VPhoneASCFIFOTrace.Pair?
        var firstSend: MailboxSend?
        var vectorObserver: VPhoneDCPVectorObserver?
        var reply = false
        var discover = false
        var services = false
        var requestsPower = false
        var acceptGFXCrashlog = false
        var acceptGFXNotification = false
        var gfxQuiesce = false
        var gfxWake = false
        var gfxBadReset = false
        var gfxGPUCompletionIRQ = false
        var gfxEndpoints = [UInt8]()
        let agxInitMessage = gfxUAT?.initMessage
        let agxDoorbells = gfxUAT?.doorbellMessages ?? []
        let haltStateVA = gfxUAT?.hostHaltStateVA
        var haltWatchpointArmed = false
        var haltStatesSeen = [UInt32]()
        var hostHaltWaited = false
        var peerMode: VPhoneH26ASCEntry.Mode?
        var delay: VPhoneH26ASCEntry.Mode.Delay?
        var helloReadBeforeWait: Bool?
        var replyAtWaitPC: String?
        var displayWakePC: String?
        var injectIRQ = false
        var edge = false
        var inboxLine: VPhoneASCIOP.InboxLine?
        var observedMDSCR: UInt64?
        var levels = [Bool]()
        if case let .asc(mode, _, _) = target, mode.fifoEnabled || mode.gfxASCFIFOEnabled {
            fifo = try .init(logLimit: mode.gfxAGXStreamFrameCount > 8 ? 2048 : nil)
            if mode.fifoEnabled {
                delay = mode.delay
                services = mode.startsServices
                requestsPower = mode.requestsPower
                peerMode = mode
                discover = mode == .epmap || services
                reply = mode.replyEnabled && delay == nil
                injectIRQ = mode.injectIRQ
                edge = mode.edge
                inboxLine = mode.inboxLine
                if mode.sendWake { try fifo?.wake() }
            } else if mode.gfxRTKitReplyEnabled {
                services = mode.gfxRTKitServicesEnabled
                acceptGFXCrashlog = mode.gfxRTKitPowerEnabled
                acceptGFXNotification = mode.gfxAGXAcceptNotificationEnabled
                requestsPower = mode.gfxRTKitPowerEnabled
                gfxQuiesce = mode.gfxUATIdleEnabled
                gfxWake = mode.gfxUATWakeEnabled
                gfxBadReset = mode == .gfxUATWakeBadReset
                gfxGPUCompletionIRQ = mode.gfxGPUCompletionIRQEnabled
                gfxEndpoints = mode.gfxRTKitEndpoints
                discover = mode.gfxRTKitEPMAPEnabled
                reply = true
                injectIRQ = mode.gfxRTKitIRQEnabled
                edge = mode.gfxRTKitInboxLine != nil
                inboxLine = mode.gfxRTKitInboxLine
                if mode.gfxRTKitWakeEnabled { try fifo?.wake() }
            }
        }
        var pendingIO: VPhoneASCIOP.Pending?
        var cpu: hv_vcpu_t = 0
        var cpuActive = false
        var pointer: UnsafeMutablePointer<hv_vcpu_exit_t>?
        try requireHV(hv_vcpu_create(&cpu, &pointer, nil), "create firmware CPU")
        cpuActive = true
        let activeCPU = OSAllocatedUnfairLock<hv_vcpu_t?>(initialState: cpu)
        defer {
            activeCPU.withLock { $0 = nil }
            if cpuActive { hv_vcpu_destroy(cpu) }
        }
        guard pointer != nil else { throw VPhoneT8110Error("No firmware exit information") }
        func system(_ register: hv_sys_reg_t) throws -> UInt64 {
            var value: UInt64 = 0
            try requireHV(hv_vcpu_get_sys_reg(cpu, register, &value), "read firmware system register")
            return value
        }
        func hex(_ number: UInt64) -> String { "0x" + String(number, radix: 16) }
        try requireHV(hv_vcpu_set_sys_reg(cpu, HV_SYS_REG_SCTLR_EL1, system(HV_SYS_REG_SCTLR_EL1) & ~1), "firmware reset MMU")
        try requireHV(hv_vcpu_set_reg(cpu, HV_REG_PC, ipa), "set firmware PC")
        try requireHV(hv_vcpu_set_reg(cpu, HV_REG_CPSR, 0x3C5), "set firmware EL1h")
        let setup: Bool
        var apSysRegs: VPhoneAPSysRegs?
        var apMMIO: VPhoneAPMMIO?
        var apGuard: VPhoneAPGuardCPU?
        var apGuardStop: String?
        var apGuardFaultInstruction: UInt32?
        var apGuardFaultPTE: UInt64?
        var apGuardSystemRegister: String?
        var apGuardPanicMessage: String?
        var apSetMIDR = false
        var apSetCPACR = false
        var apTimeoutMs: Int?
        switch target {
        case let .asc(mode, _, _): setup = mode != .first
        case let .application(bootArgs, mode, ramBase, ramSize, ramPointer, mmio, shadow):
            setup = mode != .first
            apMMIO = mmio
            if mode == .mmuVA41 { apTimeoutMs = 20 }
            else if mode == .sptmReady || mode == .uatHandoff { apTimeoutMs = 80 }
            else if mode.extendedBudget { apTimeoutMs = 30000 }
            else if mode == .iommu || mode == .txm || mode == .txmRun || mode.isXNUOrLater { apTimeoutMs = 4000 }
            try requireHV(hv_vcpu_set_sys_reg(cpu, HV_SYS_REG_MPIDR_EL1, 0x8000_0000), "boot MPIDR")
            if mode.useT8110MIDR {
                try requireHV(hv_vcpu_set_sys_reg(cpu, HV_SYS_REG_MIDR_EL1, VPhoneAPSysRegs.t8110BlizzardMIDR), "boot MIDR")
                apSetMIDR = true
            }
            if mode.enableFP {
                try requireHV(hv_vcpu_set_sys_reg(cpu, HV_SYS_REG_CPACR_EL1, 0x30_0000), "boot CPACR FPEN")
                apSetCPACR = true
            }
            if let profile = mode.apSysRegsProfile {
                apSysRegs = VPhoneAPSysRegs(profile)
            }
            if mode.observeVectors {
                let readVBARVA = mode.keepShadowOnExit ? VPhoneAPGuardCPU.findSPTMReadVBARVA(
                    ramBase: ramBase, ramSize: ramSize, ramPointer: ramPointer,
                    physical: physical, virtual: virtual, codeEnd: codeEnd) : nil
                apGuard = VPhoneAPGuardCPU(cpu: cpu, ramBase: ramBase, ramSize: ramSize,
                                           ramPointer: ramPointer, shadow: shadow,
                                           keepShadowOnExit: mode.keepShadowOnExit,
                                           allowGuestSyncVectors: mode.allowGuestSyncVectors,
                                           useShadowCache: mode.useShadowCache,
                                           sptmReadVBARVA: readVBARVA)
            }
            try requireHV(hv_vcpu_set_reg(cpu, HV_REG_X0, bootArgs), "boot_args")
        }
        var apVTimerOffset: UInt64 = 0
        var apLastHostTick: UInt64 = 0
        if case let .application(_, mode, _, _, _, _, _) = target, mode.handleVTimer {
            apLastHostTick = mach_absolute_time()
            apVTimerOffset = apLastHostTick &- VPhoneAPSysRegs.initialGuestTimebase
            try requireHV(hv_vcpu_set_vtimer_offset(cpu, apVTimerOffset), "AP vtimer offset")
        }
        let queue = DispatchQueue(label: "vphone.firmware.entry")
        let timeout = DispatchSource.makeTimerSource(queue: queue)
        // Only the synchronous display experiment waits for another
        // process to run the AP and render between firmware invocations.
        let isGFXMap: Bool
        let isLiveDualVM: Bool
        let isStreamMultiFrame: Bool
        let isLongStream: Bool
        let isMidStreamPowerReset: Bool
        if case let .asc(mode, _, _) = target {
            isGFXMap = mode.gfxPlatformAddresses
            isLiveDualVM = mode == .gfxAGXG14MultiFrameDCPLive || mode == .gfxAGXG14StreamLiveDCP ||
                mode == .gfxAGXG14StreamWrapLiveDCP || mode.gfxH22RuntimeIntegrationEnabled ||
                mode.gfxH23MultiprocessWorkersEnabled
            isStreamMultiFrame = mode.gfxAGXStreamFrameCount > 2 || mode == .gfxAGXG14HVPowerReset ||
                mode == .gfxAGXG14HVWorkersReset
            isLongStream = mode.gfxAGXStreamFrameCount > 8
            isMidStreamPowerReset = mode == .gfxAGXG14HVPowerReset || mode == .gfxAGXG14HVWorkersReset
        } else {
            isGFXMap = false
            isLiveDualVM = false
            isStreamMultiFrame = false
            isLongStream = false
            isMidStreamPowerReset = false
        }
        let swaps = peerMode?.swapCount(in: series) ?? 1
        let isolatedBudget = apTimeoutMs ?? (peerMode == .displayStream ? 5000 + 50 * series.additionalSwaps :
            (isLiveDualVM ? (isLongStream ? 120000 : (isStreamMultiFrame ? 30000 : 15000)) :
                (isLongStream ? 60000 : (isStreamMultiFrame ? 15000 : (isGFXMap ? 5000 : (peerMode?.collectsLogs == true ? 1000 : 200))))))
        let milliseconds = didSwap == nil ? isolatedBudget :
            15000 + VPhoneDCPBootCycle.HostTiming.millisecondsPerSwap * series.additionalSwaps
        var displayTiming = peerMode == .displayCycle && didSwap == nil ?
            VPhoneDCPBootCycle.HostTiming(limitMilliseconds: milliseconds, redraw: redrawLayers) : nil
        var runs = 0
        let threadStart = displayTiming == nil ? 0 : clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
        let started = DispatchTime.now()
        var deadline = started + .milliseconds(milliseconds)
        func reschedule(_ elapsed: UInt64) {
            deadline = started + .nanoseconds(Int(elapsed))
            timeout.schedule(deadline: deadline, repeating: .milliseconds(10))
        }
        timeout.schedule(deadline: deadline, repeating: .milliseconds(10))
        timeout.setEventHandler {
            if var id = activeCPU.withLock({ $0 }) {
                hv_vcpus_exit(&id, 1)
            }
        }
        timeout.resume()
        defer { timeout.cancel(); queue.sync {} }
        var permissions = VPhoneSPRR()
        var timer = VPhoneASCPhysicalTimer()
        let panelInput = peerMode?.panelInput
        var delivery = peerMode?.timerDelivery.map { VPhoneDCPTimerDelivery($0, panel: panelInput != nil) }
        let displayInput = peerMode?.displayInput
        let displayStep = peerMode?.displayStep
        var observedSwaps = 0
        var displayUnmasked = false
        var counterReads = 0
        var counterLimit = false
        var counterStart: UInt64?
        var counterEnd: UInt64 = 0, counterReturn: UInt64 = 0
        var loop: VPhoneDCPExclusive.Trace?
        var monitor: VPhoneExclusiveMonitor?
        var counterRepeats = 0
        var rejected: String?
        var debug = VPhoneAPDebug()
        var tuning: VPhoneIcestormTuning?
        if case let .asc(mode, _, _) = target, mode.useTuning || mode.gfxTuned {
            tuning = .init(aon: mode.initialAON, modelIdle: mode.displayBank || mode.gfxUATIdleEnabled)
        }
        var writes: [String] = []
        var reads: [String] = []
        var apSysRegOps = 0
        var stores: [VPhoneASCPreload.DataStore] = []
        // IOReport sends repeated notices. Each inbox entry can trigger
        // another MDSCR_EL1 read in the IOP's interrupt handler.
        let isGFXRTKitIRQ: Bool
        let apRegisterLimit: Int
        switch target {
        case let .asc(mode, _, _):
            isGFXRTKitIRQ = mode.gfxRTKitIRQEnabled
            apRegisterLimit = 0
        case let .application(_, mode, _, _, _, _, _):
            isGFXRTKitIRQ = false
            if mode.extendedBudget { apRegisterLimit = 2_000_000 }
            else if mode == .sptmReady || mode == .uatHandoff || mode == .iommu || mode == .txm || mode == .txmRun || mode.isXNUOrLater { apRegisterLimit = 65536 }
            else if mode == .gxf || mode == .cpuLock { apRegisterLimit = 4096 }
            else if mode.apSysRegsProfile != nil && mode != .pacStall { apRegisterLimit = 256 }
            else { apRegisterLimit = 0 }
        }
        let registerLimit = apRegisterLimit > 0 ? apRegisterLimit :
            (swaps > 2 ? 2048 + 80 * series.additionalSwaps : (peerMode?.postsLayer == true || isLongStream ? 1024 :
            (delivery != nil || isStreamMultiFrame ? 512 : (peerMode?.acknowledgesIOReport == true || isGFXRTKitIRQ ? 256 : 32))))
        let command = try peerMode == .start ? VPhoneDCPCommand.start() : nil
        var coldResets = 0
        var unexpectedResetTrap: UInt64?
        func performColdReset(unexpected: Bool, image: VPhoneASCPreload) throws {
            activeCPU.withLock { $0 = nil }
            queue.sync {}
            if cpuActive {
                hv_vcpu_destroy(cpu)
                cpuActive = false
            }
            try requireHV(hv_vcpu_create(&cpu, &pointer, nil), "recreate firmware CPU for cold reset")
            cpuActive = true
            let currentCPU = cpu
            activeCPU.withLock { $0 = currentCPU }
            guard pointer != nil else { throw VPhoneT8110Error("No firmware exit information after cold reset") }
            try requireHV(hv_vcpu_set_sys_reg(cpu, HV_SYS_REG_SCTLR_EL1, system(HV_SYS_REG_SCTLR_EL1) & ~1), "cold reset MMU")
            try requireHV(hv_vcpu_set_reg(cpu, HV_REG_PC, ipa), "cold reset PC")
            try requireHV(hv_vcpu_set_reg(cpu, HV_REG_CPSR, 0x3C5), "cold reset EL1h")
            permissions = VPhoneSPRR()
            gfx?.resetForColdResume()
            try guarded?.prepareColdReset(newCPU: cpu)
            if !unexpected { try fifo?.beginWakeHandshake() }
            coldResets += 1
            if unexpected {
                guard let targetOffset = Self.findUnexpectedResetOffset(in: image) else {
                    throw VPhoneT8110Error("Missing GFX unexpected-reset loop target")
                }
                let trapAddress = physical + UInt64(targetOffset)
                try requireHV(hv_vcpu_set_trap_debug_exceptions(cpu, true), "observe GFX unexpected reset")
                try requireHV(hv_vcpu_set_sys_reg(cpu, HV_SYS_REG_DBGBVR0_EL1, trapAddress), "watch GFX unexpected reset")
                try requireHV(hv_vcpu_set_sys_reg(cpu, HV_SYS_REG_MDSCR_EL1, 0xA000), "enable GFX unexpected reset watch")
                try requireHV(hv_vcpu_set_sys_reg(cpu, HV_SYS_REG_DBGBCR0_EL1, 0x1E3), "arm GFX unexpected reset breakpoint")
                unexpectedResetTrap = trapAddress
            }
        }
        var pc: UInt64 = 0
        execution: while true {
            // Observe a completed drain even when the peer immediately
            // refills the FIFO at the same exit.
            if services, fifo?.messagesForIOP == 0, smc?.hasReply != true, gfxSGX?.hasPendingGPUIRQ != true {
                _ = io?.inboxIRQ(pending: false, line: inboxLine, edge: edge)
            }
            if delay == .acknowledgement { try fifo?.receiveHello() }
            if reply { try fifo?.replyToHello() }
            if discover { try fifo?.replyToMap() }
            if services { try fifo?.startSystemEndpoints() }
            if let service {
                try fifo?.replyToBuffer(service)
                try fifo?.configureSyslog(service)
                try fifo?.offerDisplayMemory(service)
                try fifo?.offerAFKMemory(service, rings: rings.map(UnsafeRawBufferPointer.init), series: series)
                if peerMode == .afkDiscover || peerMode?.afkOpening == .iBoot, let rings {
                    let second = display?.performance?.previous != nil
                    let returned = display?.performance?.returnNotification != nil
                    // Wait for both PTD and DSI after the second submission.
                    // The no-IRQ and zero-status controls keep the 1/0 pair.
                    if !second || (returned && display?.dsi?.panel?.swapCommand == .sent) {
                        let unchanged = (fifo?.afk?.priorCount ?? 0) >= 2 && fifo?.afk?.repeatIRQ == false
                        let match = peerMode?.matchesLayer == true && returned && (!second || unchanged)
                        try fifo?.receiveAFK(rings, mode: match ? .matchLayer : .normal)
                    }
                }
                if let command, let channel {
                    try fifo?.sendDisplayCommand(command, service, channel)
                    try fifo?.receiveDisplayAck(command)
                }
            }
            if peerMode?.acknowledgesIOReport == true { try fifo?.acknowledgeIOReport() }
            if acceptGFXCrashlog, case let .asc(_, image, _) = target, let shared = image.sharedData {
                let start = physical + UInt64(shared.offset)
                try fifo?.acceptGFXCrashlog(builtIn: start ..< start + UInt64(shared.size))
            }
            if acceptGFXNotification { try fifo?.acceptGraphicsNotification() }
            if requestsPower { try fifo?.advancePower() }
            if gfxQuiesce { try fifo?.acceptQuiesceAck() }
            if gfxWake { try fifo?.advanceWakeHandshake(endpoints: gfxEndpoints) }
            if peerMode?.collectsLogs == true, let syslog { try fifo?.collectSyslog(syslog) }
            if let endpoint = peerMode?.displayEndpoint, peerMode?.startAtWait == false {
                try fifo?.startDisplayEndpoint(endpoint)
            }
            for endpoint in gfxEndpoints {
                try fifo?.startGraphicsEndpoint(endpoint)
            }
            if let agxInitMessage,
               gfxEndpoints.allSatisfy({ ep in
                   fifo?.receivedByIOP.contains(.init(endpoint: 0, data: 5 << 52 | UInt64(ep) << 32 | 2)) == true
               }) {
                try fifo?.sendGraphicsMessage(agxInitMessage, endpoint: 0x20)
            }
            if let link = peerMode?.afkLink {
                try fifo?.beginAFK(link, opening: peerMode?.afkOpening ?? .reference)
            }
            let smcIRQ = smc?.hasReply == true && io?.canReceive(on: .smc) == true
            let mailboxPending = smcIRQ || fifo?.requestIRQ == true
            let timerActive = delivery != nil && (fifo?.afk?.phase == .requestingPower || delivery?.waitingForSwapTimer == true)
            let timerIRQ = timerActive && !mailboxPending && delivery?.pending(timer, now: mach_absolute_time()) == true &&
                io?.canReceive(on: .timer) == true
            let displayIRQ = !mailboxPending && !timerIRQ && display?.pipe?.currentIRQ?.pending == true
            let gpuIRQ = !mailboxPending && !timerIRQ && !displayIRQ && gfxSGX?.hasPendingGPUIRQ == true
            let mailboxLine = smcIRQ ? VPhoneASCIOP.InboxLine.smc : inboxLine
            let activeLine = displayIRQ ? .display : (timerIRQ ? .timer : (gpuIRQ ? .gpu : mailboxLine))
            let pendingIRQ = mailboxPending || timerIRQ || displayIRQ || gpuIRQ
            if injectIRQ {
                let level = io?.inboxIRQ(pending: pendingIRQ, line: activeLine, edge: edge) == true
                if levels.last != level { levels.append(level) }
                try requireHV(hv_vcpu_set_pending_interrupt(cpu, HV_INTERRUPT_TYPE_IRQ, level), "IOP inbox IRQ")
            }
            if case let .application(_, mode, _, _, _, _, _) = target, mode.handleVTimer {
                let preRunHost = mach_absolute_time()
                if apLastHostTick != 0 {
                    apVTimerOffset &+= (preRunHost &- apLastHostTick)
                    try requireHV(hv_vcpu_set_vtimer_offset(cpu, apVTimerOffset), "AP vtimer host-exit pause")
                }
                let inGuarded = apSysRegs?.guarded == true
                let cntvCtl = try system(HV_SYS_REG_CNTV_CTL_EL0)
                let cntvCval = try system(HV_SYS_REG_CNTV_CVAL_EL0)
                let nowCnt = preRunHost &- apVTimerOffset
                let timerFired = (cntvCtl & 3) == 1 && nowCnt >= cntvCval
                // Defer normal-EL1 timer FIQ delivery while executing inside guarded mode (SPTM/TXM);
                // keep the host vtimer masked so it does not spin, and deliver immediately upon gexit.
                try requireHV(hv_vcpu_set_vtimer_mask(cpu, timerFired || inGuarded), "AP vtimer mask")
                try requireHV(hv_vcpu_set_pending_interrupt(cpu, HV_INTERRUPT_TYPE_FIQ, timerFired && !inGuarded), "AP vtimer FIQ")
            }
            try requireHV(hv_vcpu_run(cpu), "run isolated firmware entry")
            runs += 1
            if apLastHostTick != 0 {
                apLastHostTick = mach_absolute_time()
            }
            try requireHV(hv_vcpu_get_reg(cpu, HV_REG_PC, &pc), "firmware PC")
            guard let event = pointer?.pointee else { throw VPhoneT8110Error("No firmware exit information") }
            if event.reason == HV_EXIT_REASON_CANCELED, DispatchTime.now() < deadline {
                continue
            }
            if event.reason == HV_EXIT_REASON_VTIMER_ACTIVATED,
               case let .application(_, mode, _, _, _, _, _) = target, mode.handleVTimer {
                let inGuarded = apSysRegs?.guarded == true
                try requireHV(hv_vcpu_set_vtimer_mask(cpu, true), "mask AP vtimer")
                try requireHV(hv_vcpu_set_pending_interrupt(cpu, HV_INTERRUPT_TYPE_FIQ, !inGuarded), "AP vtimer FIQ")
                continue
            }
            let opCount = apSysRegs?.profile.cpuLock == true ? apSysRegOps : (writes.count + reads.count)
            guard setup, opCount < registerLimit, stores.count < 1024,
                  event.reason == HV_EXIT_REASON_EXCEPTION else { break }
            let fault = event.exception
            let translated = try system(HV_SYS_REG_SCTLR_EL1) & 1 != 0
            if translated {
                switch target {
                case let .asc(mode, image, _):
                    guard mode.translatedStores || (gfx != nil && fault.syndrome >> 26 == 0x18) ||
                          (guarded != nil && fault.syndrome >> 26 == 0x30) ||
                          (haltWatchpointArmed && fault.syndrome >> 26 == 0x34) ||
                          (guarded?.usesShadowTables == true && fault.syndrome >> 26 == 0x24) ||
                          ((gfxQuiesce || !agxDoorbells.isEmpty) && fault.syndrome >> 26 == 1),
                          pc >= image.base, pc - image.base < codeEnd - physical else { break execution }
                case let .application(_, mode, _, _, _, _, _):
                    guard mode.allowTranslated else { break execution }
                    let inPhysical = pc >= physical && pc < codeEnd
                    let inVirtual = virtual.map { pc >= $0 && pc - $0 < codeEnd - physical } ?? false
                    let inPayloadVA = mode.executablePayloads && pc >= 0xFFFF_FF80_0000_0000
                    guard inPhysical || inVirtual || inPayloadVA else { break execution }
                }
            } else if pc < physical || pc >= codeEnd { break }
            if let apGuard, translated, !apGuard.armed, fault.syndrome >> 26 == 0x18 {
                let vbar = try system(HV_SYS_REG_VBAR_EL1)
                if let virtual, vbar >= virtual, vbar - virtual < codeEnd - physical {
                    try apGuard.armIfNeeded(vbar: vbar, system: system)
                }
            }
            if let apGuard, apGuard.armed, fault.syndrome >> 26 == 0x30, var sysRegs = apSysRegs {
                let beforeReads = reads.count, beforeWrites = writes.count
                let action = try apGuard.handleBreakpoint(pc: pc, sysRegs: &sysRegs,
                                                          sprrEL0: permissions.el0, sprrEL1: permissions.el1,
                                                          reads: &reads, writes: &writes, system: system)
                apSysRegs = sysRegs
                if reads.count > beforeReads {
                    apSysRegOps += 1
                    apSysRegs?.noteRead()
                    if sysRegs.profile.cpuLock, reads.count > 512 { reads.removeLast() }
                }
                if writes.count > beforeWrites {
                    apSysRegOps += 1
                    apSysRegs?.noteWrite()
                    if sysRegs.profile.cpuLock, writes.count > 512 { writes.removeLast() }
                }
                switch action {
                case .resumed: continue
                case let .stop(reason, _, faultInstruction, faultPTE, regName, panicMessage):
                    apGuardStop = reason
                    apGuardFaultInstruction = faultInstruction
                    apGuardFaultPTE = faultPTE
                    apGuardSystemRegister = regName
                    apGuardPanicMessage = panicMessage
                    break execution
                }
            }
            if translated, apMMIO != nil, fault.syndrome >> 26 == 0x24 {
                let access = vphone_mmio_access(fault.syndrome)
                let widthOK = (access.width == 8 && access.sf) ||
                    (apMMIO?.hasUART == true && (access.width == 4 || access.width == 1))
                guard access.valid, !access.sse, widthOK else { break }
                let operand = hv_reg_t(rawValue: HV_REG_X0.rawValue + access.reg)
                var raw: UInt64 = 0
                if access.store, access.reg != 31 {
                    try requireHV(hv_vcpu_get_reg(cpu, operand, &raw), "AP MMIO write operand")
                }
                guard let value = apMMIO?.access(ipa: fault.physical_address, width: access.width,
                                                 write: access.store ? raw : nil) else { break }
                if !access.store, access.reg != 31 {
                    try requireHV(hv_vcpu_set_reg(cpu, operand, value), "AP MMIO read result")
                }
                try requireHV(hv_vcpu_set_reg(cpu, HV_REG_PC, pc + 4), "commit AP MMIO access")
                continue
            }
            if haltWatchpointArmed, translated, fault.syndrome >> 26 == 0x34,
               let haltStateVA, let haltStateBuffer, case let .asc(mode, image, _) = target {
                guard fault.virtual_address == haltStateVA, guarded?.active != true else { break }
                let state = UInt32(littleEndian: haltStateBuffer.load(as: UInt32.self))
                if mode == .gfxAGXHaltWait {
                    haltStatesSeen.append(state)
                    onHaltState?(state)
                    hostHaltWaited = true
                    break
                }
                guard (mode == .gfxAGXHaltRecover || mode == .gfxAGXG14FaultRecover ||
                       mode == .gfxAGXG14NonMMUFaultRecover), pc.isMultiple(of: 4),
                      pc - image.base <= UInt64(image.codeBytes - 4) else { break }
                let word = image.memory.u32(Int(pc - image.base))
                // Match 32-bit unsigned-offset LDR Wt, [Xn, #imm12] polling RegionD[+0x4c00].
                guard word & 0xFFC0_0000 == 0xB940_0000 else { break }
                let rt = word & 31
                let rn = (word >> 5) & 31
                let imm = UInt64(((word >> 10) & 0xFFF) * 4)
                guard rt != 31, rn != 31 else { break }
                var baseAddress: UInt64 = 0
                try requireHV(hv_vcpu_get_reg(cpu, hv_reg_t(rawValue: HV_REG_X0.rawValue + rn), &baseAddress),
                              "read halt poll base")
                guard baseAddress &+ imm == haltStateVA else { break }
                let reply: UInt32
                if state == 1, haltStatesSeen.isEmpty {
                    reply = 2
                } else if state == 3, haltStatesSeen == [1] {
                    reply = 0
                } else {
                    break
                }
                haltStatesSeen.append(state)
                onHaltState?(state)
                haltStateBuffer.storeBytes(of: reply.littleEndian, as: UInt32.self)
                try requireHV(hv_vcpu_set_reg(cpu, hv_reg_t(rawValue: HV_REG_X0.rawValue + rt), UInt64(reply)),
                              "deliver host halt recovery state")
                if reply == 0 {
                    try requireHV(hv_vcpu_set_sys_reg(cpu, HV_SYS_REG_DBGWCR0_EL1, 0), "disarm halt watchpoint")
                    try requireHV(hv_vcpu_set_sys_reg(cpu, HV_SYS_REG_DBGWVR0_EL1, 0), "clear halt watchpoint")
                    haltWatchpointArmed = false
                }
                try requireHV(hv_vcpu_set_reg(cpu, HV_REG_PC, pc + 4), "advance halt poll load")
                continue
            }
            if let guarded, translated, fault.syndrome >> 26 == 0x30 {
                if try guarded.breakpoint(pc, system: system) { continue }
                break
            }
            if let guarded, translated, fault.syndrome >> 26 == 0x24, fault.syndrome & 64 != 0,
               try guarded.tableStore(pc: pc, syndrome: fault.syndrome, far: fault.virtual_address,
                                      ipa: fault.physical_address, system: system) {
                continue
            }
            if let guarded, translated, !guarded.active, fault.syndrome >> 26 == 0x24,
               case let .asc(mode, _, _) = target, mode == .gfxMMIOMap {
                try guarded.recordMMIOAccess(pc: pc, syndrome: fault.syndrome, far: fault.virtual_address,
                                             ipa: fault.physical_address, system: system)
                break
            }
            if let vectorObserver, translated,
               try vectorObserver.handle(pc: pc, esr: fault.syndrome, wakeStoreObserved: display?.pipe?.wake?.afterTiming != nil,
                                         wakeModePosted: fifo?.afk?.wakeResult == 0 &&
                                             (fifo?.afk?.phase == .settingMode || fifo?.afk?.wakeModeResult != nil)) {
                if vectorObserver.report != nil { break }
                continue
            }
            if let monitor, translated,
               try monitor.handle(esr: fault.syndrome, pc: pc, ipa: fault.physical_address) { continue }
            // Delay this peer's response to the first WFI. Resume just
            // once, only when the reply raises an enabled inbox IRQ.
            // Leave WFE, masked inboxes and subsequent waits observable.
            if let delay, translated, replyAtWaitPC == nil, fault.syndrome >> 26 == 1,
               fault.syndrome & 3 == 0, let inboxLine, fifo?.messagesForIOP == 0 {
                helloReadBeforeWait = fifo?.awaitingReply
                if delay == .acknowledgement && helloReadBeforeWait != true { break }
                try fifo?.replyToHello()
                guard fifo?.requestIRQ == true, io?.inboxIRQ(pending: true, line: inboxLine, edge: edge) == true else { break }
                replyAtWaitPC = hex(pc)
                try requireHV(hv_vcpu_set_reg(cpu, HV_REG_PC, pc + 4), "resume DCP on inbox IRQ")
                continue
            }
            // The second experiment starts the endpoint after the IOP
            // goes idle. Wake only for a new, deliverable mailbox IRQ.
            if translated, peerMode?.startAtWait == true, let endpoint = peerMode?.displayEndpoint,
               displayWakePC == nil, tuning?.contextPointer != nil, fault.syndrome >> 26 == 1,
               fault.syndrome & 3 == 0, let inboxLine, fifo?.messagesForIOP == 0 {
                try fifo?.startDisplayEndpoint(endpoint)
                guard fifo?.requestIRQ == true,
                      io?.inboxIRQ(pending: true, line: inboxLine, edge: edge) == true else { break }
                displayWakePC = hex(pc)
                try requireHV(hv_vcpu_set_reg(cpu, HV_REG_PC, pc + 4), "wake DCP for STARTEP")
                continue
            }
            if translated, gfxQuiesce, fifo?.power == .online, fault.syndrome >> 26 == 1,
               fault.syndrome & 3 == 0, !pendingIRQ, let inboxLine, fifo?.messagesForIOP == 0,
               fifo?.sentByAP.contains(.init(endpoint: 0, data: VPhoneASCFIFOTrace.quiesceRequest)) == false,
               gfxEndpoints.allSatisfy({ ep in
                   fifo?.receivedByIOP.contains(.init(endpoint: 0, data: 5 << 52 | UInt64(ep) << 32 | 2)) == true
               }),
               (agxInitMessage.map { fifo?.receivedByIOP.contains(.init(endpoint: 0x20, data: $0)) == true } ?? true),
               (!isMidStreamPowerReset || (
                   (fifo?.sentByAP.count(where: { $0.endpoint == 0x21 }) ?? 0) == 1 &&
                   (fifo?.receivedByIOP.count(where: { $0.endpoint == 0x21 }) ?? 0) == 1 &&
                   gfxSGX?.hasPendingKick != true &&
                   gfxSGX?.hasPendingPreempt != true &&
                   gfxG14Bridge?.renderedFrameCount == 1
               )) {
                if isMidStreamPowerReset {
                    try onMidStreamPreQuiesce?()
                }
                try fifo?.requestQuiesce()
                guard fifo?.requestIRQ == true,
                      io?.inboxIRQ(pending: true, line: inboxLine, edge: edge) == true else { break }
                try requireHV(hv_vcpu_set_reg(cpu, HV_REG_PC, pc + 4), "wake GFX for IOP quiesce")
                continue
            }
            if translated, gfxWake, coldResets == 0, fifo?.power == .quiesced,
               guarded?.report.shadow?.sharedRegionLinked == false,
               fault.syndrome >> 26 == 1, fault.syndrome & 3 == 0, !pendingIRQ,
               case let .asc(_, image, _) = target {
                var status: UInt64 = 0
                try requireHV(hv_vcpu_get_reg(cpu, HV_REG_CPSR, &status), "read quiesced CPSR")
                guard status & 0xC0 == 0xC0 else { break }
                try performColdReset(unexpected: false, image: image)
                try onColdResetWake?()
                continue
            }
            if translated, gfxBadReset, coldResets == 1, fifo?.power == .online,
               guarded?.report.shadow?.sharedRegionLinked == true,
               fault.syndrome >> 26 == 1, fault.syndrome & 3 == 0, !pendingIRQ,
               fifo?.messagesForIOP == 0,
               case let .asc(_, image, _) = target {
                try performColdReset(unexpected: true, image: image)
                continue
            }
            if translated, !agxDoorbells.isEmpty, let agxInitMessage, fifo?.power == .online, fault.syndrome >> 26 == 1,
               fault.syndrome & 3 == 0, !pendingIRQ, let inboxLine, fifo?.messagesForIOP == 0,
               (!gfxWake || coldResets >= 1 || (isMidStreamPowerReset && (fifo?.sentByAP.count(where: { $0.endpoint == 0x21 }) ?? 0) == 0)),
               fifo?.receivedByIOP.contains(.init(endpoint: 0x20, data: agxInitMessage)) == true {
                let sentCount = fifo?.sentByAP.count(where: { $0.endpoint == 0x21 }) ?? 0
                let receivedCount = fifo?.receivedByIOP.count(where: { $0.endpoint == 0x21 }) ?? 0
                let allowBusyDoorbell: Bool
                if case let .asc(mode, _, _) = target, sentCount == 1, let pipe = mode.gfxPreemptPipe {
                    switch pipe {
                    case .cdm: allowBusyDoorbell = gfxSGX?.hasPendingCDMKick == true
                    case .ta: allowBusyDoorbell = gfxSGX?.hasPendingVDMKick == true
                    case .render3D: allowBusyDoorbell = gfxSGX?.hasPending3DKick == true
                    }
                } else {
                    allowBusyDoorbell = false
                }
                let gpuBusy = (gfxSGX?.hasPendingKick == true || gfxSGX?.hasPendingPreempt == true) && !allowBusyDoorbell
                let waitingForRecovery = sentCount > 0 && haltWatchpointArmed
                if sentCount < agxDoorbells.count, sentCount == receivedCount, !gpuBusy, !waitingForRecovery {
                    if sentCount == 0, let haltStateVA, !haltWatchpointArmed {
                        // Arm 4-byte EL1 load-only hardware watchpoint on RegionD[+0x4c00] (BAS=0xF, LSC=01, PAC=01, E=1).
                        try requireHV(hv_vcpu_set_sys_reg(cpu, HV_SYS_REG_DBGWVR0_EL1, haltStateVA),
                                      "arm halt state watchpoint address")
                        try requireHV(hv_vcpu_set_sys_reg(cpu, HV_SYS_REG_DBGWCR0_EL1, 0x1EB),
                                      "arm halt state watchpoint control")
                        haltWatchpointArmed = true
                    }
                    try stageAGXDoorbell?(sentCount)
                    try fifo?.sendGraphicsMessage(agxDoorbells[sentCount], endpoint: 0x21,
                                                  allowMultiple: sentCount > 0)
                    guard fifo?.requestIRQ == true,
                          io?.inboxIRQ(pending: true, line: inboxLine, edge: edge) == true else { break }
                    try requireHV(hv_vcpu_set_reg(cpu, HV_REG_PC, pc + 4), "wake GFX for AGX doorbell")
                    continue
                }
            }
            if translated, gfxGPUCompletionIRQ, fifo?.power == .online, fault.syndrome >> 26 == 1,
               fault.syndrome & 3 == 0, !pendingIRQ, fifo?.messagesForIOP == 0,
               io?.canReceive(on: .gpu) == true,
               (gfxSGX?.hasPendingPreempt == true || gfxSGX?.hasPendingKick == true) {
                let cdmPreemptSlots = gfxSGX?.takePendingCDMPreemptSlots() ?? []
                let vdmPreemptSlots = gfxSGX?.takePendingVDMPreemptSlots() ?? []
                let r3dPreemptSlots = gfxSGX?.takePending3DPreemptSlots() ?? []
                if !cdmPreemptSlots.isEmpty || !vdmPreemptSlots.isEmpty || !r3dPreemptSlots.isEmpty {
                    if !cdmPreemptSlots.isEmpty {
                        var preemptMask: UInt64 = 0
                        for slot in cdmPreemptSlots { preemptMask |= UInt64(1) << UInt64(slot) }
                        gfxSGX?.raiseCDMPreemptCompletionIRQ(slotMask: preemptMask)
                    }
                    if !vdmPreemptSlots.isEmpty {
                        var preemptMask: UInt64 = 0
                        for slot in vdmPreemptSlots { preemptMask |= UInt64(1) << UInt64(slot) }
                        gfxSGX?.raiseTAPreemptCompletionIRQ(slotMask: preemptMask)
                    }
                    if !r3dPreemptSlots.isEmpty {
                        var preemptMask: UInt64 = 0
                        for slot in r3dPreemptSlots { preemptMask |= UInt64(1) << UInt64(slot) }
                        gfxSGX?.raise3DPreemptCompletionIRQ(slotMask: preemptMask)
                    }
                    if gfxSGX?.hasPendingGPUIRQ == true {
                        guard io?.inboxIRQ(pending: true, line: .gpu, edge: edge) == true else { break }
                        try requireHV(hv_vcpu_set_reg(cpu, HV_REG_PC, pc + 4), "wake GFX for GPU preempt completion IRQ")
                        continue
                    }
                }
                let cdmKicks = gfxSGX?.takePendingCDMKicks() ?? []
                let vdmKicks = gfxSGX?.takePendingVDMKicks() ?? []
                let r3dKicks = gfxSGX?.takePending3DKicks() ?? []
                var cdmMask: UInt64 = 0
                var vdmMask: UInt64 = 0
                var r3dMask: UInt64 = 0
                var faultMMUInfo: UInt64?
                var nonMMUFaultInfo: UInt64?
                var rejected = false
                for kick in cdmKicks {
                    if let bridge = gfxG14Bridge {
                        switch bridge.executeCDMKick(registers: kick.registers) {
                        case .completed:
                            cdmMask |= UInt64(1) << UInt64(kick.slot)
                        case let .pageFault(mmuFaultInfo, _):
                            faultMMUInfo = mmuFaultInfo
                        case let .nonMMUFault(faultInfo, _):
                            nonMMUFaultInfo = faultInfo
                        case .rejected:
                            rejected = true
                        }
                    } else {
                        cdmMask |= UInt64(1) << UInt64(kick.slot)
                    }
                    if faultMMUInfo != nil || nonMMUFaultInfo != nil || rejected { break }
                }
                if let mmuFaultInfo = faultMMUInfo {
                    gfxSGX?.raiseGPUFaultIRQ(mmuFaultInfo: mmuFaultInfo)
                    guard io?.inboxIRQ(pending: true, line: .gpu, edge: edge) == true else { break }
                    try requireHV(hv_vcpu_set_reg(cpu, HV_REG_PC, pc + 4), "wake GFX for GPU page-fault IRQ")
                    continue
                }
                if let nonMMUFaultInfo {
                    gfxSGX?.raiseNonMMUGPUFaultIRQ(faultInfo: nonMMUFaultInfo)
                    guard io?.inboxIRQ(pending: true, line: .gpu, edge: edge) == true else { break }
                    try requireHV(hv_vcpu_set_reg(cpu, HV_REG_PC, pc + 4), "wake GFX for GPU non-MMU fault IRQ")
                    continue
                }
                if rejected { break }
                for kick in vdmKicks {
                    if let bridge = gfxG14Bridge, !bridge.handleVDMKick(registers: kick.registers) {
                        rejected = true
                        break
                    }
                    vdmMask |= UInt64(1) << UInt64(kick.slot)
                }
                if rejected { break }
                for kick in r3dKicks {
                    if let bridge = gfxG14Bridge, !bridge.handle3DKick(registers: kick.registers) {
                        rejected = true
                        break
                    }
                    r3dMask |= UInt64(1) << UInt64(kick.slot)
                }
                if rejected { break }
                if cdmMask != 0 { gfxSGX?.raiseCDMCompletionIRQ(slotMask: cdmMask) }
                if vdmMask != 0 { gfxSGX?.raiseTACompletionIRQ(slotMask: vdmMask) }
                if r3dMask != 0 { gfxSGX?.raise3DCompletionIRQ(slotMask: r3dMask) }
                if gfxSGX?.hasPendingGPUIRQ == true {
                    guard io?.inboxIRQ(pending: true, line: .gpu, edge: edge) == true else { break }
                    try requireHV(hv_vcpu_set_reg(cpu, HV_REG_PC, pc + 4), "wake GFX for GPU completion IRQ")
                    continue
                }
            }
            if translated, let service, service.smcBase != nil, tuning?.contextPointer != nil,
               fault.syndrome >> 26 == 1, fault.syndrome & 3 == 0, !pendingIRQ,
               io?.canReceive(on: .smc) == true {
                var offered = smc?.offerBuffer(service) == true
                if !offered, let response = peerMode?.gp13, let smcPage {
                    offered = smc?.offerGP13(smcPage, response: response) == true
                }
                if !offered, let response = peerMode?.gp12, let smcPage {
                    offered = smc?.offerGP12(smcPage, response: response) == true
                }
                if !offered, let response = peerMode?.nextGP13, let smcPage, let delivery,
                   delivery.claims > 0, delivery.disables == delivery.claims {
                    offered = smc?.offerNextGP13(smcPage, response: response) == true
                }
                if offered {
                    try requireHV(hv_vcpu_set_reg(cpu, HV_REG_PC, pc + 4), "wake DCP for SMC reply")
                    continue
                }
            }
            // At the first idle exit following each SWAP_END, inspect
            // the programmed addresses before delivering another IRQ.
            if translated, let didSwap, fault.syndrome >> 26 == 1, fault.syndrome & 3 == 0, !pendingIRQ,
               let afk = fifo?.afk, afk.phase == .endReply, afk.priorCount == observedSwaps {
                let plane = display?.pipe?.updates.last?.plane ?? display?.pipe?.secondPlane ?? display?.pipe?.plane
                guard let rings, let progress = afk.progress(in: UnsafeRawBufferPointer(rings)), afk.drained(progress),
                      let plane, display?.performance?.priorCount == observedSwaps,
                      display?.performance?.returnNotification != nil else {
                    throw VPhoneT8110Error("Incomplete idle display swap")
                }
                try didSwap(afk, plane)
                observedSwaps += 1
            }
            if translated, let displayInput, fault.syndrome >> 26 == 1, fault.syndrome & 3 == 0, !pendingIRQ,
               let afk = fifo?.afk, afk.phase == .endReply, afk.sequence == 8, afk.endResult == 0,
               display?.pipe?.displayIRQ == nil {
                guard displayUnmasked, io?.canReceive(on: .display) == true, display?.performance?.returnNotification != nil,
                      display?.pipe?.beginDisplayIRQ(displayInput, step: displayStep) == true else {
                    throw VPhoneT8110Error("Missing DCP display IRQ setup after SWAP_END")
                }
                try requireHV(hv_vcpu_set_reg(cpu, HV_REG_PC, pc + 4), "wake DCP for display IRQ")
                continue
            }
            if translated, let input = peerMode?.repeatInput, fault.syndrome >> 26 == 1, fault.syndrome & 3 == 0,
               !pendingIRQ, let afk = fifo?.afk, afk.phase == .endReply, afk.priorCount >= 1,
               afk.priorCount + 1 < swaps, display?.pipe?.updates.count == afk.priorCount - 1 {
                guard afk.canPost(.swapBegin), displayUnmasked, io?.canReceive(on: .display) == true,
                      display?.performance?.priorCount == afk.priorCount, display?.performance?.returnNotification != nil,
                      display?.dsi?.panel?.swapCommand == .sent,
                      display?.pipe?.beginRepeatIRQ(input, after: afk.priorCount + 1) == true else {
                    throw VPhoneT8110Error("Unqualified DCP display IRQ after a repeated SWAP_END")
                }
                try requireHV(hv_vcpu_set_reg(cpu, HV_REG_PC, pc + 4), "wake DCP for repeated display IRQ")
                continue
            }
            if translated, peerMode == .secondTimer, fault.syndrome >> 26 == 1, fault.syndrome & 3 == 0, !pendingIRQ,
               let afk = fifo?.afk, afk.phase == .endReply, afk.endResult == 0 {
                guard delivery?.waitAfterSwap(sequence: afk.sequence) == true else {
                    throw VPhoneT8110Error("Invalid DCP post-swap timer state")
                }
            }
            let waitForTimer = delivery?.waitingForSwapTimer == true
            if translated, !waitForTimer, let rings, tuning?.contextPointer != nil,
               fault.syndrome >> 26 == 1, fault.syndrome & 3 == 0, !pendingIRQ,
               let afk = fifo?.afk, let operation = peerMode?.afkCommand(afk.sequence, swaps: swaps),
               afk.canPost(operation), io?.canReceive(on: .nonempty) == true {
                // A newly claimed IRQ may already have an entry but its
                // plane starts only after this layer's SWAP_END.
                let previous = display?.pipe?.updates.last(where: { $0.plane != nil })?.plane ??
                    display?.pipe?.secondPlane ?? display?.pipe?.plane
                var layer: VPhoneDCPBootLayer?
                if operation == .swapLayer, let prepareLayer {
                    if var timing = displayTiming {
                        // While the vCPU is out, reserve at most one layer.
                        // Return the unused part before re-entering the guest.
                        let start = DispatchTime.now().uptimeNanoseconds
                        if redrawLayers { reschedule(try timing.beginLayer(at: start - started.uptimeNanoseconds)) }
                        layer = try prepareLayer(afk, previous)
                        let end = DispatchTime.now().uptimeNanoseconds
                        try timing.recordLayer(end - start)
                        if redrawLayers {
                            guard end - started.uptimeNanoseconds < timing.deadlineNanoseconds else {
                                throw VPhoneT8110Error("DCP cycle exceeded its deadline during host redraw")
                            }
                            reschedule(timing.deadlineNanoseconds)
                        }
                        displayTiming = timing
                    } else {
                        layer = try prepareLayer(afk, previous)
                    }
                }
                var repeatIRQ = false
                if operation == .swapBegin, afk.priorCount >= 1, let input = peerMode?.repeatInput {
                    guard display?.pipe?.updates.count == afk.priorCount, let irq = display?.pipe?.updates.last?.irq,
                          irq.input == input, !irq.pending, input == .zero ? irq.log.count == 5 : irq.commandReady else {
                        throw VPhoneT8110Error("Incomplete DCP display IRQ before SWAP_BEGIN")
                    }
                    repeatIRQ = input == .bit10
                }
                guard try fifo?.sendAFK(operation, in: rings, layer: layer, repeatIRQ: repeatIRQ) == true else { break }
                if operation == .setMode, let input = peerMode?.modeSet, display?.pipe?.beginModeSet(input) != true {
                    throw VPhoneT8110Error("SET_MODE without initialized pipe")
                }
                if operation == .swapEnd, afk.previousSwap == nil, let input = peerMode?.swapPerformance,
                   display?.performance?.beginSwap(input) != true {
                    throw VPhoneT8110Error("SWAP_END without prior PTD notification")
                }
                if operation == .swapEnd, afk.priorCount == 1, displayStep?.programsPlane == true {
                    guard display?.dsi?.panel?.swapCommand == .issued, display?.performance?.beginSecondSwap() == true else {
                        throw VPhoneT8110Error("Second SWAP_END without display command and first PTD return")
                    }
                }
                if operation == .swapEnd, afk.repeatIRQ {
                    guard display?.pipe?.currentIRQ?.commandReady == true, display?.dsi?.panel?.swapCommand == .sent,
                          display?.performance?.beginFollowingSwap(after: afk.priorCount) == true else {
                        throw VPhoneT8110Error("Repeated SWAP_END without display IRQ and prior PTD return")
                    }
                }
                try requireHV(hv_vcpu_set_reg(cpu, HV_REG_PC, pc + 4), "wake DCP for boot display command")
                continue
            }
            // Start only at an idle WFI after the gP12 reply. Recheck the
            // counter after waiting, including in the wake-only control.
            if translated, timerActive || waitForTimer, fault.syndrome >> 26 == 1, fault.syndrome & 3 == 0, !mailboxPending,
               smc?.gp12?.notification == 0x80, smc?.gp12?.status == 0,
               io?.canReceive(on: .timer) == true,
               let deadline = delivery?.deadline(timer, now: mach_absolute_time()) {
                if deadline > mach_absolute_time() { _ = mach_wait_until(deadline) }
                if delivery?.resume(timer, now: mach_absolute_time()) == true {
                    try requireHV(hv_vcpu_set_reg(cpu, HV_REG_PC, pc + 4), "resume DCP on physical timer expiry")
                    continue
                }
            }
            let smcWindow = smc?.window
            let toSMC = smcWindow.map { fault.physical_address >= $0.base && fault.physical_address - $0.base < $0.size } == true
            if translated, fifo != nil, guarded?.active != true, let window = toSMC ? smcWindow : io?.window, case let .asc(_, image, _) = target,
               pc.isMultiple(of: 4), pc - image.base <= UInt64(image.codeBytes - 4),
               let pair = VPhoneASCPair(word: image.memory.u32(Int(pc - image.base)), syndrome: fault.syndrome),
               fault.physical_address >= window.base, fault.physical_address - window.base <= window.size - 16,
               fault.physical_address.isMultiple(of: 16) {
                func reg(_ field: UInt32) -> hv_reg_t { hv_reg_t(rawValue: HV_REG_X0.rawValue + field) }
                func read(_ field: UInt32) throws -> UInt64 {
                    var value: UInt64 = 0
                    try requireHV(hv_vcpu_get_reg(cpu, reg(field), &value), "read IOP pair operand")
                    return value
                }
                guard try read(pair.base) == fault.virtual_address, fault.virtual_address.isMultiple(of: 16) else { break }
                let request = try VPhoneASCFIFOTrace.Pair(offset: fault.physical_address - window.base,
                                                           first: pair.store ? read(pair.first) : nil,
                                                           second: pair.store ? read(pair.second) : nil)
                if toSMC {
                    guard smc?.send(request) == true else {
                        pendingPair = request
                        break
                    }
                    try requireHV(hv_vcpu_set_reg(cpu, HV_REG_PC, pc + 4), "commit DCP to SMC send")
                    continue
                }
                let transfer = smc?.receive(request).map { ($0.data, UInt64($0.endpoint)) } ?? fifo?.transfer(request)
                guard let values = transfer else {
                    pendingPair = request
                    break
                }
                if !pair.store {
                    try requireHV(hv_vcpu_set_reg(cpu, reg(pair.first), values.0), "return IOP payload")
                    try requireHV(hv_vcpu_set_reg(cpu, reg(pair.second), values.1), "return IOP endpoint")
                } else if firstSend == nil {
                    firstSend = try MailboxSend(pc: hex(pc), syndrome: hex(fault.syndrome),
                                                guestSyndrome: hex(system(HV_SYS_REG_ESR_EL1)),
                                                guestFaultPC: hex(system(HV_SYS_REG_ELR_EL1)))
                    if case let .asc(mode, _, _) = target, mode == .abort || mode.useDisplayTarget, monitor != nil {
                        var site = traceEntry
                        let allocation = mode == .allocation || mode == .heap
                        if allocation {
                            guard let section = image.sections["__lcxx_override"], section.size >= 8 else {
                                throw VPhoneT8110Error("Missing DCP allocator entry")
                            }
                            site = UInt64(section.offset)
                        }
                        vectorObserver = try VPhoneDCPVectorObserver(cpu: cpu, vectors: system(HV_SYS_REG_VBAR_EL1),
                                                                     text: image.codeBytes, traceEntry: site,
                                                                     allocation: allocation, series: series)
                    }
                }
                try requireHV(hv_vcpu_set_reg(cpu, HV_REG_PC, pc + 4), "commit IOP pair")
                continue
            }
            if translated, fault.syndrome == 0x9200_0046, display?.pipe?.swapTables != nil,
               case let .asc(_, image, _) = target, pc.isMultiple(of: 4),
               image.codeBytes >= 4, pc - image.base <= UInt64(image.codeBytes - 4),
               let operation = VPhoneARM64PostIndex(word: image.memory.u32(Int(pc - image.base)), syndrome: fault.syndrome) {
                let base = hv_reg_t(rawValue: HV_REG_X0.rawValue + operation.base)
                let data = hv_reg_t(rawValue: HV_REG_X0.rawValue + operation.data)
                var address: UInt64 = 0, operand: UInt64 = 0
                try requireHV(hv_vcpu_get_reg(cpu, base, &address), "read DCP post-index base")
                guard let next = operation.writeback(base: address, far: fault.virtual_address) else { break }
                try requireHV(hv_vcpu_get_reg(cpu, data, &operand), "read DCP post-index data")
                guard display?.pipe?.access(ipa: fault.physical_address, write: UInt32(truncatingIfNeeded: operand),
                                            postIndex: true) != nil else { break }
                try requireHV(hv_vcpu_set_reg(cpu, base, next), "commit DCP post-index writeback")
                try requireHV(hv_vcpu_set_reg(cpu, HV_REG_PC, pc + 4), "advance DCP post-index store")
                continue
            }
            if translated, display != nil || gfxCPU != nil || gfxSGX != nil, guarded?.active != true,
               case let .asc(_, image, _) = target,
               pc.isMultiple(of: 4), image.codeBytes >= 4, pc - image.base <= UInt64(image.codeBytes - 4),
               let operation = VPhoneARM64PreIndex(word: image.memory.u32(Int(pc - image.base)),
                                                   syndrome: fault.syndrome,
                                                   allow32Bit: gfxSGX?.profile == .submitG14Preempt) {
                let base = hv_reg_t(rawValue: HV_REG_X0.rawValue + operation.base)
                let data = hv_reg_t(rawValue: HV_REG_X0.rawValue + operation.data)
                var address: UInt64 = 0, operand: UInt64 = 0
                try requireHV(hv_vcpu_get_reg(cpu, base, &address), "read DCP indexed base")
                guard operation.matches(base: address, far: fault.virtual_address) else { break }
                if operation.store, operation.data != 31 {
                    try requireHV(hv_vcpu_get_reg(cpu, data, &operand), "read DCP indexed store")
                }
                let response: UInt64?
                if operation.width == 4 {
                    response = gfxSGX?.access(ipa: fault.physical_address, width: 4,
                                              write: operation.store ? (operand & 0xFFFF_FFFF) : nil)
                } else {
                    response = display?.access(ipa: fault.physical_address, write: operation.store ? operand : nil,
                                               tuning: tuning) ??
                        gfxCPU?.access(ipa: fault.physical_address, write: operation.store ? operand : nil, tuning: tuning) ??
                        gfxSGX?.access(ipa: fault.physical_address, width: 8, write: operation.store ? operand : nil)
                }
                guard let value = response else { break }
                if !operation.store {
                    try requireHV(hv_vcpu_set_reg(cpu, data, value), "return DCP indexed load")
                }
                try requireHV(hv_vcpu_set_reg(cpu, base, fault.virtual_address), "commit DCP pre-index writeback")
                try requireHV(hv_vcpu_set_reg(cpu, HV_REG_PC, pc + 4), "advance DCP indexed access")
                continue
            }
            if translated, io != nil, guarded?.active != true, fault.syndrome >> 25 == 0x49, fault.syndrome & 0x7FBF == 6 {
                let access = vphone_mmio_access(fault.syndrome)
                guard access.valid, !access.sse, (access.width == 4 && !access.sf) || (access.width == 8 && access.sf) else { break }
                let operand = hv_reg_t(rawValue: HV_REG_X0.rawValue + access.reg)
                var raw: UInt64 = 0
                if access.store, access.reg != 31 {
                    try requireHV(hv_vcpu_get_reg(cpu, operand, &raw), "ASC register write operand")
                }
                let write = access.store ? UInt32(truncatingIfNeeded: raw) : nil
                let modeCommand = display?.pipe?.modeCommandEnabled == true
                let afterReturn = displayStep == .reply && display?.performance?.previous != nil &&
                    display?.performance?.returnNotification != nil
                let panelStep: VPhoneDCPDSIPanel.Display? = afterReturn ? .afterReturn :
                    (display?.pipe?.displayIRQ?.commandReady == true ? .afterIRQ : nil)
                let result: UInt64?
                if !access.store, access.width == 4, let status = smc?.status(ipa: fault.physical_address) {
                    result = UInt64(status)
                } else if access.width == 4, let write, smc?.signal(ipa: fault.physical_address, value: write) == true {
                    display?.dsi?.enableCommand(smc?.gp12, empty: peerMode == .gp12Empty)
                    if let panelInput { display?.dsi?.enablePanel(smc?.nextGP13, mode: panelInput) }
                    result = UInt64(write)
                } else if !access.store, access.width == 4, let io, fault.physical_address == io.window.base + 0x4120 {
                    result = smc?.readReplyStatus().map(UInt64.init)
                } else if let request = io?.pending(ipa: fault.physical_address, width: access.width,
                                             store: access.store ? raw : nil),
                   (0x4110 ... 0x4114).contains(request.offset) || (0x4810 ... 0x4828).contains(request.offset) ||
                   ((smc != nil || gfxQuiesce) && request.offset == 0x8114) {
                    result = fifo?.access(request)
                } else if let value = display?.performance?.access(ipa: fault.physical_address,
                                                                  width: Int(access.width), write: access.store ? raw : nil) {
                    if peerMode?.placement != nil, display?.performance?.swapNotification != nil,
                       display?.pipe?.plane == nil, display?.pipe?.beginPlane(tables: peerMode?.tableMode) != true {
                        throw VPhoneT8110Error("PTD notification without completed mode programming")
                    }
                    if display?.performance?.previous != nil, display?.performance?.swapNotification != nil,
                       display?.pipe?.secondPlane == nil, display?.pipe?.beginSecondPlane(tables: displayStep?.tablesMode) != true {
                        throw VPhoneT8110Error("Second PTD notification without first plane and display IRQ")
                    }
                    if let count = display?.performance?.priorCount, count >= 2,
                       display?.performance?.swapNotification != nil, display?.pipe?.updates.last?.plane == nil,
                       display?.pipe?.beginRepeatPlane(after: count) != true {
                        throw VPhoneT8110Error("Repeated PTD notification without matching display IRQ")
                    }
                    result = value
                } else if access.width == 8 {
                    result = display?.access(ipa: fault.physical_address, write: access.store ? raw : nil, tuning: tuning) ??
                        gfxCPU?.access(ipa: fault.physical_address, write: access.store ? raw : nil, tuning: tuning) ??
                        gfxSGX?.access(ipa: fault.physical_address, width: access.width, write: access.store ? raw : nil)
                } else if let value = display?.bank?.access(ipa: fault.physical_address, write: write) {
                    result = UInt64(value)
                } else if let value = display?.pmgr?.access(ipa: fault.physical_address, write: write) {
                    result = UInt64(value)
                } else if access.width == 4, let value = display?.ads?.access(ipa: fault.physical_address, write: write) {
                    result = UInt64(value)
                } else if access.width == 4, let value = display?.dsi?.access(ipa: fault.physical_address, write: write,
                                                                             modeCommand: modeCommand, display: panelStep) {
                    result = UInt64(value)
                } else if let value = display?.pipe?.access(ipa: fault.physical_address, write: write) {
                    if let step = peerMode?.returnStep, display?.performance?.returnStep == nil,
                       display?.pipe?.activeTablesComplete == true,
                       display?.performance?.beginReturn(step) != true {
                        throw VPhoneT8110Error("Completed swap tables without the swap PTD notification")
                    }
                    result = UInt64(value)
                } else if access.width == 4, let value = gfxFender?.access(ipa: fault.physical_address, write: write) {
                    result = UInt64(value)
                } else if access.width == 4,
                          let value = gfxSGX?.access(ipa: fault.physical_address, width: access.width,
                                                     write: write.map(UInt64.init)) {
                    result = value
                } else if !access.store, let activeLine,
                          let event = io?.claimInbox(ipa: fault.physical_address, line: activeLine, pending: pendingIRQ) {
                    if timerIRQ, delivery?.claim() != true { break execution }
                    if displayIRQ, display?.pipe?.claimDisplayIRQ(event) != true { break execution }
                    result = UInt64(event)
                } else if !access.store, let drained = io?.drainInbox(ipa: fault.physical_address, pending: pendingIRQ) {
                    result = UInt64(drained)
                } else {
                    result = io?.access(ipa: fault.physical_address, write: write).map(UInt64.init)
                    // Check the registration operands at the single-bit unmask,
                    // independent of firmware addresses and AP interrupt numbers.
                    if displayInput != nil, !displayUnmasked, let io, access.width == 4, write == 4,
                       result == 4, fault.physical_address == io.window.base + 0xA80, fifo?.afk?.phase == .requestingPower {
                        var source: UInt64 = 0, index: UInt64 = 0
                        try requireHV(hv_vcpu_get_reg(cpu, HV_REG_X1, &source), "read DCP display IRQ source")
                        try requireHV(hv_vcpu_get_reg(cpu, HV_REG_X20, &index), "read DCP display IRQ index")
                        displayUnmasked = source == VPhoneASCIOP.InboxLine.display.rawValue && index == 0
                    }
                }
                guard let value = result else {
                    if case let .asc(mode, _, _) = target, let guarded, !guarded.active {
                        if mode == .gfxAGXInit, let gfxUAT, fault.physical_address >= gfxUAT.fenderPhysical,
                           fault.physical_address - gfxUAT.fenderPhysical < UInt64(VPhoneGFXUATLayout.pageSize) {
                            try guarded.recordMMIOAccess(pc: pc, syndrome: fault.syndrome, far: fault.virtual_address,
                                                         ipa: fault.physical_address, system: system)
                        } else if mode == .gfxAGXReady, let gfxCPU, fault.physical_address >= gfxCPU.base,
                                  fault.physical_address - gfxCPU.base < gfxCPU.size {
                            try guarded.recordMMIOAccess(pc: pc, syndrome: fault.syndrome, far: fault.virtual_address,
                                                         ipa: fault.physical_address, system: system)
                        } else if mode.gfxRecordSGXMMIOFault, let gfxUAT,
                                  let sgxPA = gfxUAT.sgxCorePhysical,
                                  ((fault.physical_address >= sgxPA &&
                                    fault.physical_address - sgxPA < VPhoneGFXSGXIO.apertureSize) ||
                                   (gfxFender.map {
                                       fault.physical_address >= $0.base &&
                                           fault.physical_address - $0.base < $0.size
                                   } ?? false)) {
                            try guarded.recordMMIOAccess(pc: pc, syndrome: fault.syndrome, far: fault.virtual_address,
                                                         ipa: fault.physical_address, system: system)
                        }
                    }
                    pendingIO = io?.pending(ipa: fault.physical_address, width: access.width, store: access.store ? raw : nil)
                    break
                }
                if !access.store, access.reg != 31 {
                    try requireHV(hv_vcpu_set_reg(cpu, operand, value), "ASC register read result")
                }
                try requireHV(hv_vcpu_set_reg(cpu, HV_REG_PC, pc + 4), "commit ASC register access")
                continue
            }
            if case let .asc(mode, image, storage) = target, !mode.alignData, fault.physical_address >= physical,
               let store = image.dataStore(offset: fault.physical_address - physical, syndrome: fault.syndrome) {
                if translated {
                    guard fault.virtual_address >= image.base,
                          fault.virtual_address - image.base == fault.physical_address - physical else { break }
                }
                var value: UInt64 = 0
                if store.reg != 31 {
                    let source = hv_reg_t(rawValue: HV_REG_X0.rawValue + store.reg)
                    try requireHV(hv_vcpu_get_reg(cpu, source, &value), "ASC store operand")
                }
                withUnsafeBytes(of: value.littleEndian) {
                    (storage + store.offset).copyMemory(from: $0.baseAddress!, byteCount: store.width)
                }
                stores.append(store)
                try requireHV(hv_vcpu_set_reg(cpu, HV_REG_PC, pc + 4), "commit mixed-page data store")
                continue
            }
            guard let register = VPhoneARM64SysRegister(esr: fault.syndrome) else { break }
            if translated, register.read, gfx?.breakpoint == nil,
               case let .asc(mode, image, payload) = target, mode.gfxTuned {
                try gfx?.observe(cpu: cpu, image: image, nested: mode == .gfxNested, system: system)
                if mode.gfxGuard, let gfx {
                    guarded = try VPhoneH26GFXGuardCPU(cpu: cpu, mode: mode, image: image, payload: payload, gfx: gfx,
                                                   permissions: permissions, physical: physical, uat: gfxUAT,
                                                   system: system)
                }
            }
            if guarded?.active == true, register.read { break }
            let operand = hv_reg_t(rawValue: HV_REG_X0.rawValue + register.gpr)
            if register.read {
                let response: UInt64?
                switch target {
                case .application:
                    if apSysRegs?.profile.sprrExtended == true, let perm = permissions.readAP(register) {
                        response = perm
                    } else {
                        let apGuestNow = apLastHostTick != 0 ? (apLastHostTick &- apVTimerOffset) : mach_absolute_time()
                        response = debug.read(register) ?? apSysRegs?.read(register, now: apGuestNow)
                    }
                case let .asc(mode, _, _) where (mode.readDebug || mode.gfxRTKitReadDebug) && translated &&
                    register.op0 == 2 && register.op1 == 0 && register.crn == 0 && register.crm == 2 && register.op2 == 2:
                    let control = try system(HV_SYS_REG_MDSCR_EL1)
                    observedMDSCR = control
                    response = control
                case let .asc(mode, _, _) where mode.physicalTimer && translated &&
                    (register.isPhysicalTimer || register.isPhysicalCounter):
                    if register.isPhysicalCounter {
                        guard counterReads < (swaps > 2 ? 8192 + 256 * series.additionalSwaps : 4096) else {
                            counterLimit = true
                            break execution
                        }
                        let link = hv_reg_t(rawValue: HV_REG_X0.rawValue + 30)
                        let previous = counterReturn
                        try requireHV(hv_vcpu_get_reg(cpu, link, &counterReturn), "counter return address")
                        counterRepeats = previous == counterReturn ? counterRepeats + 1 : 1
                        if loop == nil, counterRepeats == 64, display != nil,
                           case let .asc(_, image, payload) = target,
                           let operation = try VPhoneDCPExclusive.find(cpu: cpu, image: image, payload: payload,
                                                                     physical: physical, link: counterReturn) {
                            loop = try operation.inspect()
                            if mode.monitorExclusive { monitor = try operation.monitor() }
                        }
                        counterReads += 1
                        counterEnd = mach_absolute_time()
                        if counterStart == nil { counterStart = counterEnd }
                        response = timer.read(register, now: counterEnd)
                    } else {
                        response = timer.read(register, now: mach_absolute_time())
                    }
                case .asc: response = translated ? tuning?.read(register) : nil
                }
                guard let value = response else { break }
                if register.gpr != 31 {
                    try requireHV(hv_vcpu_set_reg(cpu, operand, value), "firmware system register result")
                }
                if !register.isPhysicalCounter || counterReads == 1 {
                    if apSysRegs?.profile.cpuLock != true || reads.count < 512 {
                        reads.append(register.name)
                    }
                }
                if case .application = target {
                    apSysRegOps += 1
                    apSysRegs?.noteRead()
                    try apGuard?.ensureDebugEnabled(system: system)
                }
            } else {
                var value: UInt64 = 0
                if register.gpr != 31 {
                    try requireHV(hv_vcpu_get_reg(cpu, operand, &value), "firmware system register operand")
                }
                switch target {
                case let .asc(mode, _, _) where mode.physicalTimer && translated &&
                    guarded?.active != true && register.isPhysicalTimer:
                    if delivery != nil, !timer.accessed, register.op2 == 1, value == 0,
                       case let .asc(_, image, payload) = target {
                        var object: UInt64 = 0
                        try requireHV(hv_vcpu_get_reg(cpu, HV_REG_X19, &object), "read DCP timer object address")
                        let bytes = UnsafeRawBufferPointer(start: payload, count: image.memory.count)
                        guard delivery?.register(object, base: image.base, image: bytes) == true else {
                            throw VPhoneT8110Error("Unknown DCP timer registration")
                        }
                    }
                    guard timer.write(register, value: value, now: mach_absolute_time()) else { break execution }
                    if register.op2 == 1, timer.control == 0 { delivery?.disabled() }
                case let .asc(_, image, payload) where translated && gfx?.setup.complete == false:
                    guard try gfx?.record(register, value: value, config: permissions.config,
                                          image: image, physical: physical, payload: payload,
                                          system: system) == true else { break execution }
                    if let guarded, guarded.awaitingResumeReattach, let currentGFX = gfx, currentGFX.setup.complete {
                        try gfx?.observeResume(cpu: cpu, address: guarded.el1Vectors, system: system)
                        try guarded.reattachAfterColdResume(gfx: currentGFX, permissions: permissions, system: system)
                    }
                case .asc where translated && guarded?.active == true:
                    guard try guarded?.write(register, value: value, system: system) == true else { break execution }
                case .asc where translated:
                    guard tuning?.write(register, value: value) == true else { break execution }
                case let .asc(mode, _, _) where mode == .permissions || mode.extendedLock:
                    guard register.isPermissionWrite || register.permissionSlot != nil else { break execution }
                    do {
                        if mode.extendedLock, register.isPermissionWrite,
                           register.op2 == 0, value == 0xf3 {
                            try permissions.lockGFX(register, value: value)
                        } else {
                            try permissions.write(register, value: value)
                        }
                    } catch {
                        rejected = hex(value)
                        break execution
                    }
                case .asc:
                    guard writes.count < 3, register.isPermissionWrite else { break execution }
                    try permissions.write(register, value: value)
                case let .application(_, mode, _, _, _, _, _):
                    if mode.sprrEnabled && register.isPermissionWrite {
                        if apSysRegs?.profile.sprrExtended == true {
                            try permissions.writeAP(register, value: value, guarded: apSysRegs?.guarded == true,
                                                    allowNormalEL1Perm: mode.allowNormalSPRRPerm)
                            if apGuard?.shadow != nil, apSysRegs?.guarded == true,
                               register.op2 == 0, value == 0xFF {
                                // Activate nG=1 GL1 shadow right before SPTM's `tlbi vmalle1` (+0xad18c),
                                // eliminating all prior nG=0 global TLB entries before TXM dispatch.
                                try apGuard?.activateShadow(sprr0: 0, sprr1: permissions.el1,
                                                            armLowerVector: false, system: system)
                            } else if mode.allowNormalSPRRPerm, apGuard?.shadow?.active == true,
                                      apSysRegs?.guarded == false, register.op2 == 6 {
                                // Normal-EL1 XNU updated SPRR_PERM_EL1 (e.g. zalloc_ro_mut toggling index 2).
                                try apGuard?.activateShadow(sprr0: 0, sprr1: permissions.el1, guarded: false,
                                                            armLowerVector: false, system: system)
                            }
                        } else {
                            try permissions.write(register, value: value)
                        }
                    } else if apSysRegs?.write(register, value: value,
                                               now: apLastHostTick != 0 ? (apLastHostTick &- apVTimerOffset) : mach_absolute_time()) == true {
                        if apSysRegs?.guarded == true {
                            if register.isVBARGL1 {
                                try requireHV(hv_vcpu_set_sys_reg(cpu, HV_SYS_REG_VBAR_EL1, value), "sync active VBAR_GL1")
                                try apGuard?.updateVBAR(value)
                            } else if register.isELRGL1 {
                                try requireHV(hv_vcpu_set_sys_reg(cpu, HV_SYS_REG_ELR_EL1, value), "sync active ELR_GL1")
                            } else if register.isSPSRGL1 {
                                try requireHV(hv_vcpu_set_sys_reg(cpu, HV_SYS_REG_SPSR_EL1, value), "sync active SPSR_GL1")
                                if let elrGL1 = apSysRegs?.elrGL1, elrGL1 != 0 {
                                    try requireHV(hv_vcpu_set_sys_reg(cpu, HV_SYS_REG_ELR_EL1, elrGL1), "sync active ELR_GL1")
                                }
                                if (value & 0xF) == 0, apGuard?.shadow != nil {
                                    try apGuard?.armNextERET(from: pc, system: system)
                                }
                            }
                        }
                    } else if !debug.write(register, value: value) { break execution }
                    try apGuard?.ensureDebugEnabled(system: system)
                }
                if apSysRegs?.profile.cpuLock != true || writes.count < 512 {
                    writes.append(register.name)
                }
                if case .application = target {
                    apSysRegOps += 1
                    apSysRegs?.noteWrite()
                }
            }
            try requireHV(hv_vcpu_set_reg(cpu, HV_REG_PC, pc + 4), "commit firmware register access")
            if register.isPhysicalCounter { try monitor?.afterCounter(pc + 4) }
        }
        if var timing = displayTiming {
            let elapsed = DispatchTime.now().uptimeNanoseconds - started.uptimeNanoseconds
            let thread = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - threadStart
            var vcpu: UInt64 = 0
            try requireHV(hv_vcpu_get_exec_time(cpu, &vcpu), "measure DCP execution")
            timing.finish(elapsed: elapsed, thread: thread, vcpu: vcpu, runs: runs)
            displayTiming = timing
        }
        if haltWatchpointArmed {
            try requireHV(hv_vcpu_set_sys_reg(cpu, HV_SYS_REG_DBGWCR0_EL1, 0), "cleanup halt watchpoint control")
            try requireHV(hv_vcpu_set_sys_reg(cpu, HV_SYS_REG_DBGWVR0_EL1, 0), "cleanup halt watchpoint address")
            haltWatchpointArmed = false
        }
        try vectorObserver?.close()
        try apGuard?.close()
        try guarded?.close()
        try gfx?.close(cpu)
        try monitor?.close()
        guard let exit = pointer?.pointee else { throw VPhoneT8110Error("No firmware exit information") }
        let kind: String
        var syndrome: String?
        var systemRegister: String?
        var access: String?
        var wait: Wait?
        switch exit.reason {
        case HV_EXIT_REASON_EXCEPTION:
            let esr = exit.exception.syndrome
            syndrome = hex(esr)
            let finalOpCount = apSysRegs?.profile.cpuLock == true ? apSysRegOps : (writes.count + reads.count)
            switch esr >> 26 & 63 {
            case _ where finalOpCount >= registerLimit: kind = "registerLimit"
            case _ where stores.count >= 1024: kind = "storeLimit"
            case 0x30 where vectorObserver?.report != nil: kind = "guestDataAbort"
            case 0x30 where unexpectedResetTrap == pc: kind = "unexpectedReset"
            case 0x34 where hostHaltWaited: kind = "hostHaltWait"
            case 0x30 where apGuardStop != nil:
                kind = apGuardStop!
                systemRegister = apGuardSystemRegister
            case 0x30 where gfx != nil:
                kind = guarded?.stop ?? (gfx?.breakpoint == pc ? "guestSynchronous" : "unexpectedDebugExit")
            case 1:
                kind = "wait"
                if case let .asc(_, image, _) = target {
                    var link: UInt64 = 0, status: UInt64 = 0
                    let x30 = hv_reg_t(rawValue: HV_REG_X0.rawValue + 30)
                    try requireHV(hv_vcpu_get_reg(cpu, x30, &link), "read wait link")
                    try requireHV(hv_vcpu_get_reg(cpu, HV_REG_CPSR, &status), "read wait interrupt masks")
                    let inText = link >= image.base && link - image.base < image.codeBytes && link.isMultiple(of: 4)
                    wait = Wait(link: inText ? hex(link) : nil, irqMasked: status & 0x80 != 0, fiqMasked: status & 64 != 0)
                }
            case 0x18:
                kind = counterLimit ? "counterLimit" : (esr & 1 != 0 ? "systemRead" : "systemWrite")
                systemRegister = VPhoneARM64SysRegister(esr: esr)?.name
            case 0x20:
                kind = "instructionAbort"
                access = hex(exit.exception.physical_address)
            case 0x24:
                if io?.inboxLimit == true { kind = "inboxLimit" }
                else if pendingIO != nil && io?.logFull == true { kind = "iopLogLimit" }
                else { kind = esr & 64 != 0 ? "memoryWrite" : "memoryRead" }
                access = hex(exit.exception.physical_address)
            default: kind = "exception"
            }
        case HV_EXIT_REASON_CANCELED: kind = "deadline"
        case HV_EXIT_REASON_VTIMER_ACTIVATED: kind = "timer"
        default: kind = "other"
        }
        let offset = [physical, virtual].compactMap { $0 }.compactMap { start in
            pc >= start && pc - start < codeEnd - physical ? Int(pc - start) : nil
        }.first
        let changes = try changedPages()
        let tcr = try system(HV_SYS_REG_TCR_EL1)
        let root = try system(HV_SYS_REG_TTBR1_EL1)
        let vectors = try system(HV_SYS_REG_VBAR_EL1)
        let mmu = try system(HV_SYS_REG_SCTLR_EL1) & 1 != 0
        var crash: VPhoneRTKitCrash?
        var diagnostics: [VPhoneDCPVectorObserver.Diagnostic]?
        if case let .asc(mode, image, payload) = target, traceEntry == nil,
           mode == .abort || mode.useDisplayTarget || mode.gfxUATEnabled {
            let runtime = Data(bytes: payload, count: image.memory.count)
            crash = VPhoneRTKitCrash.find(in: runtime, original: image.memory, text: image.codeBytes)
            if mode == .abort || mode.useDisplayTarget {
                diagnostics = VPhoneDCPVectorObserver.diagnostics(image, payload: payload)
            }
        }
        var gfxTranslation: GFXTranslation?
        if case let .asc(mode, _, payload) = target, mode.gfxMemory, mmu, let window = changes.tables,
           let virtual, pc >= virtual, vectors >= virtual, offset != nil {
            // Inspect only the two branch operands used by the synchronous
            // exception vector and the terminal guest table snapshot.
            var x3: UInt64 = 0, x24: UInt64 = 0
            try requireHV(hv_vcpu_get_reg(cpu, HV_REG_X3, &x3), "read GFX x3")
            try requireHV(hv_vcpu_get_reg(cpu, HV_REG_X24, &x24), "read GFX x24")
            let tables = Data(bytes: payload + window.offset, count: window.count)
            func walk(_ address: UInt64) throws -> VPhoneH26GFXWalk {
                try VPhoneH26GFXWalk(address: address, control: tcr, root: root, base: window.base, tables: tables)
            }
            gfxTranslation = try GFXTranslation(x3: hex(x3), x24: hex(x24), pc: walk(pc), vectors: walk(vectors))
        }
        var result: VPhoneDCPCommand.Report?
        if let command, let channel, fifo?.sentByAP.contains(.init(endpoint: 55, data: command.word)) == true {
            result = command.inspect(channel)
        }
        let apReport: VPhoneAPSysRegs.Report? = try apSysRegs.map {
            let shadowInfo = apGuard?.shadow
            return try $0.report(midr: apSetMIDR ? system(HV_SYS_REG_MIDR_EL1) : nil,
                                 cpacr: apSetCPACR ? system(HV_SYS_REG_CPACR_EL1) : nil,
                                 sctlr: system(HV_SYS_REG_SCTLR_EL1),
                                 mair: system(HV_SYS_REG_MAIR_EL1),
                                 txmSVCCount: shadowInfo != nil ? apGuard?.txmSVCCount : nil,
                                 guestSyncVectorsForwarded: apGuard.flatMap { $0.guestSyncVectorsForwarded > 0 ? $0.guestSyncVectorsForwarded : nil },
                                 shadowRebuilds: shadowInfo.map(\.rebuilds),
                                 shadowPagesUsed: shadowInfo.map(\.lastPagesUsed),
                                 faultInstruction: apGuardFaultInstruction,
                                 faultPTE: apGuardFaultPTE,
                                 panicMessage: apGuardPanicMessage,
                                 uartText: apMMIO?.uartText)
        }
        return try Observation(member: member, resetIPA: hex(ipa),
                               stop: kind, pc: hex(pc), pcOffset: offset, syndrome: syndrome,
                               systemRegister: systemRegister, handledWrites: writes, handledReads: reads,
                               permissionSlots: permissions.slots.compactMap { $0 }.count,
                               rejectedPermissionWrite: rejected, sprrConfig: permissions.config == 0 ? nil : hex(permissions.config),
                               dataStores: stores, tuningProfile: tuning == nil ? nil : "m1-icestorm",
                               initialAON: tuning?.initialAON, finalAON: tuning?.aon, preLLCFlush: tuning?.preLLCFlush,
                               contextPointer: tuning?.contextPointer, io: io?.log, gfxCPUIO: gfxCPU?.log,
                               gfxFenderIO: gfxFender?.log, gfxSGXIO: gfxSGX?.log, gfxSGXKicks: gfxSGX?.kickSummary,
                               gfxG14Bridge: gfxG14Bridge?.report(registers: gfxSGX?.registers ?? [:]), smc: smc,
                               pendingIO: pendingIO, afk: fifo?.afk,
                               afkProgress: rings.flatMap { fifo?.afk?.progress(in: UnsafeRawBufferPointer($0)) },
                               displayTiming: displayTiming,
                               displayIO: display?.log,
                               displayBank: display?.bank, displayPMGR: display?.pmgr, performance: display?.performance,
                               pipe: display?.pipe, ads: display?.ads, dsi: display?.dsi,
                               panel: changes.panel,
                               heap: changes.heap, heapPages: changes.heapPages,
                               service: service, reportNonzeroBytes: changes.reportNonzeroBytes,
                               syslog: fifo?.syslog, logNonzeroBytes: changes.logNonzeroBytes,
                               logPaddingChanged: changes.logPaddingChanged,
                               displayPages: changes.displayPages, command: result,
                               allocation: traceEntry == nil ? vectorObserver?.observed : nil,
                               fifoIO: fifo?.log, pendingPair: pendingPair, fifoMask: fifo == nil ? nil : io?.fifoMask,
                               firstSend: firstSend, replyAtWaitPC: replyAtWaitPC, displayWakePC: displayWakePC,
                               helloReadBeforeWait: helloReadBeforeWait, wait: wait,
                               dataAbort: vectorObserver?.report, observedSVCs: vectorObserver?.calls,
                               crash: crash, diagnostics: diagnostics,
                               toAP: fifo?.pendingMessages(),
                               receivedByAP: fifo?.receivedByAP, sentByAP: fifo?.sentByAP,
                               receivedByIOP: fifo?.receivedByIOP, readingByIOP: fifo?.readingByIOP,
                               pendingForIOP: fifo?.messagesForIOP, endpointMap: discover ? fifo?.map : nil,
                               requestedSystemEndpoints: fifo?.requestedSystemEndpoints,
                               power: requestsPower ? fifo?.power : nil,
                               mailboxIRQ: injectIRQ ? levels : nil,
                               observedMDSCR: observedMDSCR.map(hex),
                               physicalTimerControl: timer.accessed ? timer.control : nil,
                               timerDelivery: delivery,
                               counterReads: counterReads,
                               counterTicks: counterStart.map { counterEnd &- $0 },
                               counterReturnPC: counterStart == nil ? nil : hex(counterReturn),
                               counterLoop: loop, exclusive: monitor?.counts,
                               osLocked: debug.locked, accessIPA: access,
                               guestSyndrome: hex(system(HV_SYS_REG_ESR_EL1)), guestFaultPC: hex(system(HV_SYS_REG_ELR_EL1)),
                               guestFaultAddress: hex(system(HV_SYS_REG_FAR_EL1)), vectorBase: hex(vectors),
                               translationTable: hex(system(HV_SYS_REG_TTBR0_EL1)), translationTable1: hex(root),
                               tables: changes.tables, tablePages: changes.tablePages, firstDescriptor: changes.firstDescriptor,
                               translationControl: hex(tcr), gfxTranslation: gfxTranslation, gfxSetup: gfx?.setup,
                               gfxGuard: guarded?.report, gfxUAT: changes.gfxUAT,
                               coldResets: coldResets == 0 ? nil : coldResets,
                               mmu: mmu, apSysRegs: apReport, apMMIO: apMMIO?.log,
                               changedDataPages: changes.data,
                               changedTextPages: changes.text)
    }
}
