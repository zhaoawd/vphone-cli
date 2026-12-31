import Foundation
import Hypervisor

/// First exits from unmodified firmware. The caller owns the VM mappings.
/// No device is attached and no unknown operation receives a response.
enum VPhoneFirmwareEntry {
    enum Target {
        case asc(VPhoneASCEntry.Mode, VPhoneASCPreload, UnsafeMutableRawPointer)
        case application(bootArgs: UInt64, mode: VPhoneAPEntry.Mode)
    }

    struct Changes {
        var data = 0
        var text = 0
        var tables: VPhoneGFXTableWindow?
        var panel: VPhoneDCPDisplayTarget?
        var heap: VPhoneDCPHeap?
        var heapPages: Int?
        var reportNonzeroBytes: Int?
        var logNonzeroBytes: Int?
        var logPaddingChanged: Bool?
        var displayPages: [Int]?
        var tablePages: Int?
        var firstDescriptor: String?
    }

    struct GFXTranslation: Encodable {
        let x3, x24: String
        let pc, vectors: VPhoneGFXWalk
    }

    struct MailboxSend: Encodable {
        let pc, syndrome, guestSyndrome, guestFaultPC: String
    }

    struct Wait: Encodable {
        let link: String?
        let irqMasked, fiqMasked: Bool
    }

    struct GFXCancellation: Encodable {
        let limitMilliseconds, runs: Int
        let elapsedNanoseconds: UInt64
        let threadNanoseconds, vcpuNanoseconds: UInt64?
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
        let gfxCPUIO: [VPhoneGFXCPUIO.Access]?
        let smc: VPhoneDCPSMC?
        let pendingIO: VPhoneASCIOP.Pending?
        let afk: VPhoneDCPAFK?
        let afkProgress: VPhoneDCPAFK.Progress?
        let beforeWake: VPhoneDCPLiveLink.PowerOff?
        let pendingOffWords: [UInt32]?
        let displayTiming: VPhoneDCPBootCycle.HostTiming?
        let streamTiming: VPhoneDCPStreamTiming?
        let displayIO: [VPhoneDCPDisplayIO.Access]?
        let displayBank: VPhoneDCPDisplayBank?
        let displayPMGR: VPhoneDCPPMGR?
        let performance: VPhoneDCPPerformance?
        let wakePerformance: VPhoneDCPPerformance?
        let pipe: VPhoneDCPPipe?
        let ads: VPhoneDCPADS?
        let dsi: VPhoneDCPDSI?
        let wakeDSI: VPhoneDCPDSI?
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
        let gfxWait: VPhoneGFXFIFO.Wait?
        let observedMDSCR: String?
        let physicalTimerControl: UInt64?
        let timerDelivery: VPhoneDCPTimerDelivery?
        let offPortReads, offNotificationReads: Int?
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
        let tables: VPhoneGFXTableWindow?
        let tablePages: Int?
        let firstDescriptor: String?
        let translationControl: String
        let gfxTranslation: GFXTranslation?
        let gfxSetup: VPhoneGFXVectorSetup?
        let gfxGuard: VPhoneGFXGuardCPU.Report?
        let gfxCancellation: GFXCancellation?
        let mmu: Bool
        let changedDataPages: Int
        let changedTextPages: Int

        // Emit only on request, outside the measured interval. Keep the
        // frame JSON and all success checks independent of the trace.
        func reportFrameTiming() {
            guard ProcessInfo.processInfo.environment["T8110_DCP_TIMING"] == "1" else { return }
            func write(_ name: String, _ timing: some Encodable) {
                guard let data = try? JSONEncoder().encode(timing) else { return }
                var line = Data("DCP \(name) ".utf8)
                line.append(data)
                line.append(10)
                try? FileHandle.standardError.write(contentsOf: line)
            }
            if let displayTiming { write("setup", displayTiming) }
            if let streamTiming { write("stream", streamTiming) }
        }

        var displayStop: String {
            var reason = "at \(pc) (\(stop))"
            if stop == "counterLimit" {
                reason += ", counter reads \(counterReads), return \(counterReturnPC ?? "unknown")"
                if let offPortReads { reason += ", port zero at \(offPortReads)" }
                if let offNotificationReads { reason += ", off notification at \(offNotificationReads)" }
            }
            if let afk { reason += ", AFK \(afk.phase) sequence \(afk.sequence)" }
            if let accessIPA { reason += ", IPA \(accessIPA)" }
            if let pending = pipe?.pending {
                reason += ", display window \(pending.window) +0x\(String(pending.offset, radix: 16)) \(pending.reason)"
                if let store = pending.store { reason += " value 0x\(String(store, radix: 16))" }
            }
            if let pending = dsi?.pending {
                reason += ", DSI +0x\(String(pending.offset, radix: 16))"
                if let store = pending.store { reason += " value 0x\(String(store, radix: 16))" }
            }
            if let off = pipe?.offIRQ {
                reason += ", off IRQ accesses \(off.log.count), power table accesses \(pipe?.powerTable?.accessCount ?? 0)"
                if let timer = timerDelivery {
                    reason += ", timer claims \(timer.claims), disabled \(timer.disables), off start \(timer.offStart ?? -1)"
                }
                if let dsi { reason += ", DSI accesses \(dsi.log.count), full \(dsi.full)" }
            }
            if let timing = displayTiming {
                reason += ", elapsed \(timing.elapsedNanoseconds) ns, limit \(timing.limitMilliseconds) ms"
                if !timing.withinBudget { reason += ", measured time exceeds budget" }
                reason += ", thread \(timing.threadNanoseconds) ns, vCPU \(timing.vcpuNanoseconds) ns in \(timing.runs) runs"
                reason += ", \(timing.layerNanoseconds.count) layer requests in \(timing.totalLayerNanoseconds) ns"
                reason += ", layer credit \(timing.creditedNanoseconds) ns, wait credit \(timing.waitCreditNanoseconds) ns"
            }
            if let timing = streamTiming {
                reason += ", elapsed \(timing.elapsedNanoseconds) ns, stream limit \(timing.limitMilliseconds) ms"
                reason += ", thread \(timing.threadNanoseconds) ns in \(timing.runs) runs"
                if let vcpu = timing.vcpuNanoseconds { reason += ", vCPU \(vcpu) ns" }
                reason += ", \(timing.layers.count) layers in \(timing.layers.totalNanoseconds) ns"
                reason += ", \(timing.replies.count) replies in \(timing.replies.totalNanoseconds) ns"
            }
            return reason
        }
    }

    static func observe(_ target: Target, member: String, ipa: UInt64, physical: UInt64,
                        virtual: UInt64?, codeEnd: UInt64, gfx initialGFX: VPhoneGFXEntry? = nil,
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
                        replayFrames: Bool = false, redrawLayers: Bool = false, didSwap: VPhoneASCEntry.SwapObserver? = nil,
                        changedPages: () throws -> Changes) throws -> Observation {
        var io = initial
        var gfx = initialGFX
        var guarded: VPhoneGFXGuardCPU?
        var smc = initialSMC
        var display = initialDisplay
        var fifo: VPhoneASCFIFOTrace?
        var gfxFIFO: VPhoneGFXFIFO?
        if case let .asc(mode, _, _) = target, mode.gfxFIFOEnabled { gfxFIFO = try VPhoneGFXFIFO() }
        var pendingPair: VPhoneASCFIFOTrace.Pair?
        var firstSend: MailboxSend?
        var vectorObserver: VPhoneDCPVectorObserver?
        var reply = false
        var discover = false
        var services = false
        var peerMode: VPhoneASCEntry.Mode?
        var delay: VPhoneASCEntry.Mode.Delay?
        var helloReadBeforeWait: Bool?
        var replyAtWaitPC: String?
        var displayWakePC: String?
        var injectIRQ = false
        var edge = false
        var inboxLine: VPhoneASCIOP.InboxLine?
        var observedMDSCR: UInt64?
        var levels = [Bool]()
        if case let .asc(mode, _, _) = target, mode.fifoEnabled {
            fifo = try .init()
            delay = mode.delay
            services = mode.startsServices
            peerMode = mode
            discover = mode == .epmap || services
            reply = mode.replyEnabled && delay == nil
            injectIRQ = mode.injectIRQ
            edge = mode.edge
            inboxLine = mode.inboxLine
            if mode.sendWake { try fifo?.wake() }
        }
        var pendingIO: VPhoneASCIOP.Pending?
        var cpu: hv_vcpu_t = 0
        var pointer: UnsafeMutablePointer<hv_vcpu_exit_t>?
        try requireHV(hv_vcpu_create(&cpu, &pointer, nil), "create firmware CPU")
        defer { hv_vcpu_destroy(cpu) }
        guard let pointer else { throw VPhoneT8110Error("No firmware exit information") }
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
        switch target {
        case let .asc(mode, _, _): setup = mode != .first
        case let .application(bootArgs, mode):
            setup = mode != .first
            try requireHV(hv_vcpu_set_sys_reg(cpu, HV_SYS_REG_MPIDR_EL1, 0x8000_0000), "boot MPIDR")
            try requireHV(hv_vcpu_set_reg(cpu, HV_REG_X0, bootArgs), "boot_args")
        }
        let queue = DispatchQueue(label: "vphone.firmware.entry")
        let timeout = DispatchSource.makeTimerSource(queue: queue)
        // Only the synchronous display experiment waits for another
        // process to run the AP and render between firmware invocations.
        let swaps = peerMode?.swapCount(in: series) ?? 1
        let initialSeries = try peerMode?.seriesBeforeWake(series) ?? series
        let initialSwaps = peerMode?.swapCount(in: initialSeries) ?? 1
        let queriesRedraw = peerMode?.queriesRedraw == true
        let mapsGFXDevices, measureGFX: Bool
        if case let .asc(mode, _, _) = target {
            mapsGFXDevices = mode.gfxInputs == .both
            measureGFX = mode.gfxGuard
        } else {
            mapsGFXDevices = false
            measureGFX = false
        }
        let isolatedBudget = peerMode?.isStream == true ? 5000 + 50 * series.additionalSwaps :
            (peerMode?.collectsLogs == true || mapsGFXDevices ? 1000 : 200)
        let milliseconds = didSwap == nil ? isolatedBudget :
            15000 + VPhoneDCPBootCycle.HostTiming.millisecondsPerSwap * series.additionalSwaps
        // Include the DSI setup controls in deadline reports. Raw probes
        // get neither redraw allowance nor scheduler credit.
        let timedDisplay = peerMode?.dsi != nil || peerMode == .modeReady || peerMode?.postsLayer == true
        var displayTiming = timedDisplay && didSwap == nil && swaps <= VPhoneDCPAFK.swapLimit ?
            VPhoneDCPBootCycle.HostTiming(limitMilliseconds: milliseconds, redraw: redrawLayers, replay: replayFrames) : nil
        var streamTiming = didSwap == nil ? nil : VPhoneDCPStreamTiming(limitMilliseconds: milliseconds)
        var runs = 0
        let measureThread = displayTiming != nil || streamTiming != nil || measureGFX
        let threadStart = measureThread ? clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) : 0
        let streamCounterStart = streamTiming == nil ? 0 : mach_absolute_time()
        let started = DispatchTime.now()
        func reschedule(_ elapsed: UInt64) {
            timeout.schedule(deadline: started + .nanoseconds(Int(elapsed)), repeating: .milliseconds(10))
        }
        reschedule(displayTiming?.deadlineNanoseconds ?? UInt64(milliseconds) * 1_000_000)
        timeout.setEventHandler { [cpu] in
            var id = cpu
            hv_vcpus_exit(&id, 1)
        }
        timeout.resume()
        defer { timeout.cancel(); queue.sync {} }
        var permissions = VPhoneSPRR()
        var timer = VPhoneASCPhysicalTimer()
        let panelInput = peerMode?.panelInput
        var delivery = peerMode?.timerDelivery.map { VPhoneDCPTimerDelivery($0, panel: panelInput != nil) }
        func sampleStreamTimer(_ step: VPhoneDCPStreamTiming.TimerSample.Step) {
            guard streamTiming != nil, let delivery else { return }
            switch step {
            case .firstReply, .lastReply, .sleep: break
            case .program:
                guard delivery.sleepTicks == nil, fifo?.afk?.phase == .requestingOff else { return }
            case .wait, .claim, .disable:
                guard delivery.offStart != nil, delivery.sleepTicks == nil else { return }
            }
            let now = mach_absolute_time()
            let elapsed = DispatchTime.now().uptimeNanoseconds - started.uptimeNanoseconds
            let sample = VPhoneDCPStreamTiming.TimerSample(step: step, elapsedNanoseconds: elapsed, control: timer.control,
                                                          compare: timer.compare, start: streamCounterStart, now: now,
                                                          claims: delivery.claims, disables: delivery.disables)
            streamTiming?.timerSamples.append(sample)
            streamTiming?.sleepTicks = delivery.sleepTicks
        }
        let displayInput = peerMode?.displayInput
        let displayStep = peerMode?.displayStep
        var observedSwaps = 0
        var beforeWake: VPhoneDCPLiveLink.PowerOff?
        var wakeModes: VPhoneDCPLiveLink.Wake?
        var beforeRedraw: VPhoneDCPLiveLink.Redraw?
        var displayUnmasked = false
        var counterReads = 0
        var counterBudget = VPhoneDCPCounterBudget(swaps: swaps, series: series, shutdown: peerMode?.offPerformance)
        var offNotificationReads: Int?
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
            tuning = .init(aon: mode.gfxAON ?? mode.initialAON, modelIdle: mode.displayBank)
        }
        var writes: [String] = []
        var reads: [String] = []
        var stores: [VPhoneASCPreload.DataStore] = []
        // IOReport sends repeated notices. Each inbox entry can trigger
        // another MDSCR_EL1 read in the IOP's interrupt handler.
        var registerLimit = swaps > 2 ? 2048 + 80 * series.additionalSwaps : (peerMode?.postsLayer == true ? 1024 :
            (delivery != nil ? 512 : (peerMode?.acknowledgesIOReport == true ? 256 : 32)))
        let command = try peerMode == .start ? VPhoneDCPCommand.start() : nil
        func serviceMailbox() throws {
            if delay == .acknowledgement { try fifo?.receiveHello() }
            if reply { try fifo?.replyToHello() }
            if discover { try fifo?.replyToMap() }
            if services { try fifo?.startSystemEndpoints() }
            if let service {
                try fifo?.replyToBuffer(service)
                try fifo?.configureSyslog(service)
                try fifo?.offerDisplayMemory(service)
                try fifo?.offerAFKMemory(service, rings: rings.map(UnsafeRawBufferPointer.init), series: initialSeries)
                if peerMode == .afkDiscover || peerMode?.afkOpening == .iBoot, let rings {
                    let second = display?.performance?.previous != nil
                    let returned = display?.performance?.returnNotification != nil
                    // Wait for both PTD and DSI after the second submission.
                    // The no-IRQ and zero-status controls keep the 1/0 pair.
                    if !second || (returned && display?.dsi?.panel?.swapCommand == .sent) {
                        let unchanged = (fifo?.afk?.priorCount ?? 0) >= 2 && fifo?.afk?.repeatIRQ == false
                        let match = peerMode?.matchesLayer == true && returned && (!second || unchanged)
                        if fifo?.afk?.phase == .requestingOff, peerMode?.offPerformance == .notify {
                            if peerMode != .displayOffNotify, display?.performance?.offNotification == 1 << 61 {
                                try fifo?.receiveAFK(rings, mode: .notifiedOff)
                            }
                        } else if fifo?.afk?.phase == .requestingWake {
                            if peerMode?.receivesWake == true, display?.performance?.wakeNotification == 1 << 61,
                               display?.pipe?.wake?.afterTiming != nil, let key = smc?.wakeGP13,
                               key.status == 0, key.consumed, key.notification == 0x80 {
                                try fifo?.receiveAFK(rings, mode: .notifiedWake)
                            }
                        } else if fifo?.afk?.wakeResult != nil {
                            if fifo?.afk?.phase == .settingMode, peerMode?.receivesWakeMode == true,
                               display?.pipe?.wake?.modeComplete == true, display?.wakeDSI?.wakePanelReady == true {
                                try fifo?.receiveAFK(rings, mode: .wakeMode)
                                if peerMode?.plansRedraw == true, fifo?.afk?.wakeModeResult == 0,
                                   fifo?.beginRedraw(series) != true {
                                    throw VPhoneT8110Error("Invalid DCP redraw after the wake mode reply")
                                }
                            } else if fifo?.afk?.phase == .settingLayer, fifo?.afk?.redrawIndex != nil,
                                      peerMode != .displayOffOnLayerPending {
                                try fifo?.receiveAFK(rings, mode: .wakeSwap)
                            } else if let afk = fifo?.afk, afk.phase == .endingSwap, let index = afk.redrawIndex,
                                      peerMode?.receivesRedraw(index) == true, display?.wakePerformance?.priorCount == index,
                                      display?.wakePerformance?.returnNotification == 1 << 61,
                                      index == 0 || display?.wakeDSI?.wakeSwapSent == true,
                                      display?.pipe?.redraw?.matches(afk.layer) == true {
                                try fifo?.receiveAFK(rings, mode: .wakeSwap)
                            } else if let afk = fifo?.afk, let query = afk.query,
                                      peerMode?.pendingWakeQuery(redrawIndex: afk.redrawIndex) != query {
                                try fifo?.receiveAFK(rings)
                            }
                        } else if peerMode != .displayOffHPDPending || fifo?.afk?.offResult == nil {
                            try fifo?.receiveAFK(rings, mode: match ? .matchLayer : .normal)
                        }
                    }
                }
                if let command, let channel {
                    try fifo?.sendDisplayCommand(command, service, channel)
                    try fifo?.receiveDisplayAck(command)
                }
            }
            if peerMode?.acknowledgesIOReport == true { try fifo?.acknowledgeIOReport() }
            if peerMode?.requestsPower == true { try fifo?.advancePower() }
            if peerMode?.collectsLogs == true, let syslog { try fifo?.collectSyslog(syslog) }
            if let endpoint = peerMode?.displayEndpoint, peerMode?.startAtWait == false {
                try fifo?.startDisplayEndpoint(endpoint)
            }
            if let link = peerMode?.afkLink {
                try fifo?.beginAFK(link, opening: peerMode?.afkOpening ?? .reference)
            }
        }
        var pc: UInt64 = 0
        execution: while true {
            // Observe a completed drain even when the peer immediately
            // refills the FIFO at the same exit.
            if services, fifo?.messagesForIOP == 0, smc?.hasReply != true {
                _ = io?.inboxIRQ(pending: false, line: inboxLine, edge: edge)
            }
            if fifo?.needsMailboxService == true { try serviceMailbox() }
            let smcIRQ = smc?.hasReply == true && io?.canReceive(on: .smc) == true
            let mailboxPending = smcIRQ || fifo?.requestIRQ == true
            let timingOff = (peerMode == .displayOffTimer || delivery?.offStart != nil) && fifo?.afk?.phase == .requestingOff
            let timingMode = delivery?.wakeStart != nil && fifo?.afk?.phase == .settingMode &&
                display?.pipe?.wake?.modeComplete != true
            let timerActive = delivery != nil && (fifo?.afk?.phase == .requestingPower || timingOff || timingMode ||
                                                   delivery?.waitingForSwapTimer == true)
            let timerIRQ = timerActive && !mailboxPending && delivery?.pending(timer, now: mach_absolute_time()) == true &&
                io?.canReceive(on: .timer) == true
            let displayIRQ = !mailboxPending && !timerIRQ && display?.pipe?.currentIRQ?.pending == true
            let mailboxLine = smcIRQ ? VPhoneASCIOP.InboxLine.smc : inboxLine
            let activeLine = displayIRQ ? .display : (timerIRQ ? .timer : mailboxLine)
            let pendingIRQ = mailboxPending || timerIRQ || displayIRQ
            if injectIRQ {
                let level = io?.inboxIRQ(pending: pendingIRQ, line: activeLine, edge: edge) == true
                if levels.last != level { levels.append(level) }
                try requireHV(hv_vcpu_set_pending_interrupt(cpu, HV_INTERRUPT_TYPE_IRQ, level), "IOP inbox IRQ")
            }
            try requireHV(hv_vcpu_run(cpu), "run isolated firmware entry")
            runs += 1
            try requireHV(hv_vcpu_get_reg(cpu, HV_REG_PC, &pc), "firmware PC")
            let event = pointer.pointee
            guard setup, writes.count + reads.count < registerLimit, stores.count < 1024,
                  event.reason == HV_EXIT_REASON_EXCEPTION else { break }

            let fault = event.exception
            let translated = try system(HV_SYS_REG_SCTLR_EL1) & 1 != 0
            if translated, fault.syndrome >> 26 == 1, case let .asc(mode, image, _) = target,
               let level = mode.gfxInboxLevel, gfxFIFO?.wait == nil, fifo == nil, peerMode == nil,
               pc >= image.base, pc - image.base < codeEnd - physical,
               let guarded, !guarded.active, !guarded.steppingVector, let io {
                var status: UInt64 = 0
                try requireHV(hv_vcpu_get_reg(cpu, HV_REG_CPSR, &status), "read GFX wait interrupt masks")
                guard gfxFIFO?.beginWait(pc: pc, syndrome: fault.syndrome, status: status,
                                         svcs: guarded.report.el1SVCs, io: io, level: level) == true else { break }
                // Re-enter the same WFI once, leaving PC and PSTATE untouched.
                try requireHV(hv_vcpu_set_pending_interrupt(cpu, HV_INTERRUPT_TYPE_IRQ, level), "GFX inbox level")
                continue
            }
            if translated {
                guard case let .asc(mode, image, _) = target,
                      mode.translatedStores || (gfx != nil && fault.syndrome >> 26 == 0x18) ||
                          (guarded != nil && fault.syndrome >> 26 == 0x30) ||
                          (mode.gfxShadowTables && fault.syndrome >> 26 == 0x24),
                      pc >= image.base, pc - image.base < codeEnd - physical else { break }
            } else if pc < physical || pc >= codeEnd { break }
            if let guarded, translated, fault.syndrome >> 26 == 0x30 {
                if try guarded.breakpoint(pc, system: system) { continue }
                break
            }
            if guarded?.steppingVector == true { break }
            if translated, case let .asc(mode, _, _) = target, mode.gfxShadowTables, fault.syndrome >> 26 == 0x24 {
                guard let guarded else { break }
                if guarded.active {
                    guard try guarded.tableStore(pc: pc, syndrome: fault.syndrome, far: fault.virtual_address,
                                                 ipa: fault.physical_address, system: system) else { break }
                    continue
                }
                if mode == .gfxMMIOMap {
                    try guarded.observeWrapper(pc: pc, syndrome: fault.syndrome, far: fault.virtual_address,
                                               ipa: fault.physical_address, system: system)
                    break
                }
                // Do not route GFX exits through the DCP display, SMC or mailbox peer.
                let address = fault.physical_address
                guard mode.gfxIOProfile != nil,
                      let region = try guarded.deviceRegion(far: fault.virtual_address, ipa: address, system: system)
                else { break }
                if region == .cpu {
                    guard try guarded.cpuRead(pc: pc, syndrome: fault.syndrome, far: fault.virtual_address,
                                              ipa: address, tuning: tuning) else { break }
                    continue
                }
                if mode.gfxFIFOEnabled, fault.syndrome == 0x9200_0046 {
                    guard io?.fifoMask == 0x1101,
                          let pair = try guarded.outbox(pc: pc, syndrome: fault.syndrome, far: fault.virtual_address)
                    else { break }
                    let hello = firstSend == nil
                    if hello {
                        guard guarded.report.el1SVCs == 1, gfxFIFO?.send(pair) == true else { break }
                        firstSend = try MailboxSend(pc: hex(pc), syndrome: hex(fault.syndrome),
                                                    guestSyndrome: hex(system(HV_SYS_REG_ESR_EL1)),
                                                    guestFaultPC: hex(system(HV_SYS_REG_ELR_EL1)))
                    } else {
                        guard let step = mode.gfxMapStep, counterReads == 3, guarded.report.el1SVCs == 4,
                              gfxFIFO?.trace.log.count == 9 else { break }
                        guard step != .status, gfxFIFO?.sendMap(pair) == true else {
                            pendingPair = pair
                            break
                        }
                    }
                    try requireHV(hv_vcpu_set_reg(cpu, HV_REG_PC, pc + 4), "advance GFX ASC send")
                    if hello {
                        if let action = mode.gfxAction, try gfxFIFO?.service(action) != true { break }
                    } else if mode.gfxMapStep == .reply || mode.gfxMapStep == .vector {
                        guard try gfxFIFO?.replyToMap() == true else { break }
                    }
                    continue
                }
                if mode.gfxReadsStatus, fault.syndrome == 0x9200_0006 {
                    guard let io, io.gfxEvent == .nonempty, gfxFIFO?.trace.log.count == 6,
                          let pair = try guarded.inbox(pc: pc, syndrome: fault.syndrome, far: fault.virtual_address)
                    else { break }
                    guard mode.gfxReceivesHello, let words = gfxFIFO?.receive(pair, io: io) else {
                        pendingPair = pair
                        break
                    }
                    try requireHV(hv_vcpu_set_reg(cpu, HV_REG_X8, words.0), "return GFX inbox payload")
                    try requireHV(hv_vcpu_set_reg(cpu, HV_REG_X10, words.1), "return GFX inbox endpoint")
                    try requireHV(hv_vcpu_set_reg(cpu, HV_REG_PC, pc + 4), "advance GFX ASC receive")
                    continue
                }
                guard fault.syndrome >> 25 == 0x49, fault.syndrome & 0x7FBF == 6 else { break }
                let access = vphone_mmio_access(fault.syndrome)
                guard access.valid, !access.sse, access.width == 4, !access.sf, address.isMultiple(of: 4) else { break }
                let operand = hv_reg_t(rawValue: HV_REG_X0.rawValue + access.reg)
                var raw: UInt64 = 0
                if access.store, access.reg != 31 {
                    try requireHV(hv_vcpu_get_reg(cpu, operand, &raw), "GFX ASC register operand")
                }
                let write = access.store ? UInt32(truncatingIfNeeded: raw) : nil
                let request = io?.pending(ipa: address, width: access.width, store: access.store ? raw : nil)
                let result: UInt64?
                if let request, request.offset == 0x818, let event = mode.gfxEvent, let gfxFIFO,
                   observedMDSCR != nil, guarded.report.el1SVCs == 4, fault.syndrome == 0x9388_0006 {
                    result = io?.claimGFX(request, event: event, fifo: gfxFIFO)
                    if result != nil {
                        // One event per trial. Only an inbox load may pop the reply.
                        try requireHV(hv_vcpu_set_pending_interrupt(cpu, HV_INTERRUPT_TYPE_IRQ, false), "GFX event claimed")
                    }
                } else if let request, mode.gfxFIFOEnabled, request.offset == 0x4110 || request.offset == 0x4114 {
                    if guarded.report.el1SVCs == 1 {
                        result = gfxFIFO?.access(request)
                    } else if let step = mode.gfxMapStep, step != .counter, counterReads == 3,
                              let io, guarded.report.el1SVCs == 4, fault.syndrome == 0x9389_0006 {
                        result = gfxFIFO?.outboxStatus(request, io: io)
                    } else if mode.gfxReadsStatus, let io, guarded.report.el1SVCs == 4, fault.syndrome == 0x9388_0006 {
                        result = gfxFIFO?.inboxStatus(request, io: io)
                    } else {
                        result = nil
                    }
                } else {
                    result = io?.access(ipa: address, write: write).map(UInt64.init)
                }
                guard let value = result else {
                    pendingIO = request
                    break
                }
                if !access.store, access.reg != 31 {
                    try requireHV(hv_vcpu_set_reg(cpu, operand, value), "return GFX ASC read")
                }
                try requireHV(hv_vcpu_set_reg(cpu, HV_REG_PC, pc + 4), "advance GFX ASC access")
                continue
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
                if !offered, let response = peerMode?.sleepGP13, display?.pmgr?.portStopped == true,
                   let delivery, delivery.portWaitTicks != nil, delivery.claims == delivery.disables, let smcPage {
                    offered = smc?.offerSleepGP13(smcPage, response: response) == true
                    if !offered {
                        offered = smc?.offerSleepGP12(smcPage, response: peerMode?.sleepGP12 ?? .observe) == true
                    }
                }
                if !offered, let response = peerMode?.wakeGP13, fifo?.afk?.phase == .requestingWake,
                   display?.pipe?.wake?.afterTiming != nil, let smcPage {
                    offered = smc?.offerWakeGP13(smcPage, response: response) == true
                }
                if !offered, let response = peerMode?.wakeGP12, fifo?.afk?.phase == .settingMode,
                   fifo?.afk?.wakeResult == 0, display?.wakeDSI?.restartedPortsReady == true, let smcPage {
                    offered = smc?.offerWakeGP12(smcPage, response: response) == true
                }
                if !offered, let response = peerMode?.wakeNextGP13, fifo?.afk?.phase == .settingMode,
                   delivery?.completedWakeEvent == true, display?.wakeDSI?.restartedPortsReady == true, let smcPage {
                    offered = smc?.offerWakeNextGP13(smcPage, response: response) == true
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
                let plane: VPhoneDCPPlane?
                let performance: VPhoneDCPPerformance?
                if let index = afk.redrawIndex {
                    guard observedSwaps == initialSwaps + index, (beforeRedraw != nil) == (index == 0),
                          display?.pipe?.redraw?.matches(afk.layer) == true else {
                        throw VPhoneT8110Error("Missing live DCP plane after wake")
                    }
                    plane = display?.pipe?.redraw?.activePlane
                    performance = display?.wakePerformance
                } else {
                    plane = display?.pipe?.updates.last?.plane ?? display?.pipe?.secondPlane ?? display?.pipe?.plane
                    performance = display?.performance
                }
                guard let rings, let progress = afk.progress(in: UnsafeRawBufferPointer(rings)), afk.drained(progress),
                      let plane, performance?.priorCount == (afk.redrawIndex ?? observedSwaps),
                      performance?.returnNotification == 1 << 61 else {
                    throw VPhoneT8110Error("Incomplete idle display swap")
                }
                if observedSwaps == 0 { sampleStreamTimer(.firstReply) }
                if observedSwaps + 1 == initialSwaps { sampleStreamTimer(.lastReply) }
                let beganReply = DispatchTime.now().uptimeNanoseconds
                try didSwap(afk, plane, beforeRedraw)
                streamTiming?.replies.record(DispatchTime.now().uptimeNanoseconds - beganReply)
                beforeRedraw = nil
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
            if translated, let step = peerMode?.offStep, fault.syndrome >> 26 == 1, fault.syndrome & 3 == 0,
               !pendingIRQ, let afk = fifo?.afk, afk.phase == .requestingOff, display?.pipe?.offIRQ == nil {
                guard afk.priorCount + 1 == initialSwaps, afk.endResult == 0, let rings,
                      let progress = afk.progress(in: UnsafeRawBufferPointer(rings)), afk.drained(progress),
                      displayUnmasked, io?.canReceive(on: .display) == true,
                      display?.performance?.priorCount == initialSwaps - 1, display?.performance?.returnNotification != nil,
                      display?.dsi?.panel?.swapCommand == .sent, display?.pipe?.beginOffIRQ(step) == true else {
                    throw VPhoneT8110Error("Incomplete DCP power request before display IRQ")
                }
                try requireHV(hv_vcpu_set_reg(cpu, HV_REG_PC, pc + 4), "wake DCP for display IRQ during power request")
                continue
            }
            if translated, let input = peerMode?.redrawIRQ, fault.syndrome >> 26 == 1, fault.syndrome & 3 == 0,
               !pendingIRQ, let afk = fifo?.afk, afk.phase == .endReply, let index = afk.redrawIndex,
               afk.priorCount + 1 < swaps, display?.pipe?.redraw?.updates.count == index {
                guard afk.canPost(.swapBegin), displayUnmasked, io?.canReceive(on: .display) == true,
                      display?.wakePerformance?.priorCount == index, display?.wakePerformance?.returnNotification == 1 << 61,
                      display?.pipe?.redraw?.matches(afk.layer) == true,
                      display?.pipe?.beginRedrawIRQ(input, after: index + 1) == true else {
                    throw VPhoneT8110Error("Incomplete DCP redraw before the next display IRQ")
                }
                try requireHV(hv_vcpu_set_reg(cpu, HV_REG_PC, pc + 4), "wake DCP for display IRQ after redraw")
                continue
            }
            // In the resume probe the third IRQ waits for all three
            // query replies. The control sends it at the second SWAP_END.
            let checkPair = peerMode == .displayResume && fifo?.afk?.priorCount == 1
            if translated, let input = peerMode?.repeatInput, fault.syndrome >> 26 == 1, fault.syndrome & 3 == 0,
               !pendingIRQ, let afk = fifo?.afk, afk.phase == (checkPair ? .colorReply : .endReply), afk.priorCount >= 1,
               afk.priorCount + 1 < initialSwaps, display?.pipe?.updates.count == afk.priorCount - 1 {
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
            let hpdCheck: VPhoneDCPAFK.HPDCheck? = checkPair ? .afterPair :
                queriesRedraw && fifo?.afk?.redrawIndex != nil ? .afterRedraw : nil
            if translated, !waitForTimer, let rings, tuning?.contextPointer != nil,
               fault.syndrome >> 26 == 1, fault.syndrome & 3 == 0, !pendingIRQ,
               let afk = fifo?.afk, let operation = peerMode?.afkCommand(afk.sequence, swaps: initialSwaps, total: swaps),
               afk.canPost(operation, hpdCheck: operation == .hpd ? hpdCheck : nil), io?.canReceive(on: .nonempty) == true {
                // A newly claimed IRQ may already have an entry but its
                // plane starts only after this layer's SWAP_END.
                let previous: VPhoneDCPPlane?
                if let redraw = display?.pipe?.redraw {
                    previous = redraw.updates.last(where: { $0.plane != nil })?.plane ?? redraw.plane
                } else {
                    previous = display?.pipe?.updates.last(where: { $0.plane != nil })?.plane ??
                        display?.pipe?.secondPlane ?? display?.pipe?.plane
                }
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
                    } else if streamTiming != nil {
                        let beganLayer = DispatchTime.now().uptimeNanoseconds
                        layer = try prepareLayer(afk, previous)
                        streamTiming?.layers.record(DispatchTime.now().uptimeNanoseconds - beganLayer)
                    } else {
                        layer = try prepareLayer(afk, previous)
                    }
                }
                var repeatIRQ = false
                if operation == .swapBegin, let index = afk.redrawIndex, let input = peerMode?.redrawIRQ {
                    guard display?.pipe?.redraw?.updates.count == index + 1, let irq = display?.pipe?.redraw?.updates.last?.irq,
                          irq.input == input, !irq.pending,
                          input == .zero ? irq.log.count == 5 : irq.commandReady &&
                              (index == 0 ? display?.wakeDSI?.wakeSwapIssued : display?.wakeDSI?.wakeSwapSent) == true else {
                        throw VPhoneT8110Error("Incomplete display IRQ or DSI command after DCP wake")
                    }
                    repeatIRQ = input == .bit10
                } else if operation == .swapBegin, afk.wakeModeResult == nil, afk.priorCount >= 1, let input = peerMode?.repeatInput {
                    guard display?.pipe?.updates.count == afk.priorCount, let irq = display?.pipe?.updates.last?.irq,
                          irq.input == input, !irq.pending, input == .zero ? irq.log.count == 5 : irq.commandReady else {
                        throw VPhoneT8110Error("Incomplete DCP display IRQ before SWAP_BEGIN")
                    }
                    repeatIRQ = input == .bit10
                }
                guard try fifo?.sendAFK(operation, in: rings, layer: layer, repeatIRQ: repeatIRQ,
                                        hpdCheck: operation == .hpd ? hpdCheck : nil) == true else { break }
                if operation == .panelOn, afk.offResult != nil, peerMode?.wakePMGR == true {
                    // The local AFK value still has the drained shutdown
                    // cursors from before sendAFK posted the wake command.
                    if didSwap != nil, peerMode == .displayOffOnModes || peerMode?.plansRedraw == true {
                        beforeWake = try .capture(afk, sleepTicks: delivery?.sleepTicks)
                    }
                    guard display?.dsi?.panel?.offCommand == .portZero, smc?.sleepGP12?.notification == 0x80,
                          display?.performance?.offNotification == 1 << 61, display?.pmgr?.beginWake() == true else {
                        throw VPhoneT8110Error("Missing DCP power-off state before PMGR wake")
                    }
                }
                if operation == .setMode {
                    if afk.wakeResult == 0 {
                        if didSwap != nil, peerMode?.plansRedraw == true {
                            wakeModes = try .capture(afk)
                        }
                        if let restart = peerMode?.wakeDSIRestart {
                            guard display?.wakeDSI == nil, display?.performance?.wakeNotification == 1 << 61,
                                  display?.pipe?.wake?.afterTiming != nil, smc?.wakeGP13?.notification == 0x80,
                                  let next = display?.dsi?.restarted(restart, timing: afk.wakeTiming) else {
                                throw VPhoneT8110Error("Missing display state before DSI restart")
                            }
                            display?.wakeDSI = next
                        }
                    } else if let input = peerMode?.modeSet, display?.pipe?.beginModeSet(input) != true {
                        throw VPhoneT8110Error("SET_MODE without initialized pipe")
                    }
                }
                if didSwap != nil, operation == .swapBegin, afk.phase == .modeReply, afk.redrawSeries != nil {
                    guard let beforeWake, let wakeModes else {
                        throw VPhoneT8110Error("Missing live DCP power transition")
                    }
                    beforeRedraw = try .capture(afk, powerOff: beforeWake, wake: wakeModes)
                }
                if operation == .swapEnd, afk.redrawIndex == 0 {
                    guard display?.wakePerformance == nil, let prior = display?.performance,
                          display?.pipe?.wake?.modeComplete == true, display?.wakeDSI?.wakePanelReady == true,
                          let next = VPhoneDCPPerformance(restarting: prior, after: afk.priorCount, total: series) else {
                        throw VPhoneT8110Error("Missing display power or wake mode before the first redraw")
                    }
                    display?.wakePerformance = next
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
                if operation == .swapEnd, afk.repeatIRQ, let index = afk.redrawIndex {
                    guard display?.pipe?.redraw?.updates.last?.irq.commandReady == true,
                          (index == 1 ? display?.wakeDSI?.wakeSwapIssued : display?.wakeDSI?.wakeSwapSent) == true,
                          display?.wakePerformance?.beginFollowingSwap(after: index) == true else {
                        throw VPhoneT8110Error("Missing wake display command or previous PTD return")
                    }
                } else if operation == .swapEnd, afk.repeatIRQ {
                    guard display?.pipe?.currentIRQ?.commandReady == true, display?.dsi?.panel?.swapCommand == .sent,
                          display?.performance?.beginFollowingSwap(after: afk.priorCount) == true else {
                        throw VPhoneT8110Error("Repeated SWAP_END without display IRQ and prior PTD return")
                    }
                }
                try requireHV(hv_vcpu_set_reg(cpu, HV_REG_PC, pc + 4), "wake DCP for boot display command")
                continue
            }
            let afterBank = peerMode == .displayOffBankTimer && display?.pipe?.offIRQ?.offBankRead == true
            let afterLink = peerMode?.offLinkTimer == true && display?.dsi?.panel?.offCommand == .linkEmpty
            let startOffTimer = (afterBank || afterLink) && delivery?.offStart == nil &&
                translated && !pendingIRQ && fault.syndrome >> 26 == 1 && fault.syndrome & 3 == 0 &&
                fifo?.afk?.phase == .requestingOff
            if startOffTimer, delivery?.waitAfterOff() != true {
                throw VPhoneT8110Error("Incomplete DCP timer state after power-off status read")
            }
            let stopped = !pendingIRQ && display?.pmgr?.portStopped == true
            // Start only at an idle WFI after the gP12 reply. Recheck the
            // counter after waiting, including in the wake-only control.
            if translated, timerActive || waitForTimer || startOffTimer,
               fault.syndrome >> 26 == 1, fault.syndrome & 3 == 0, !mailboxPending,
               smc?.gp12?.notification == 0x80, smc?.gp12?.status == 0,
               io?.canReceive(on: .timer) == true,
               let deadline = delivery?.idleDeadline(timer, now: mach_absolute_time(),
                                                       stopped: stopped, extend: peerMode == .displayOffAVWait ||
                                                           peerMode?.sleepGP13 != nil) {
                sampleStreamTimer(.wait)
                if deadline > mach_absolute_time() { _ = mach_wait_until(deadline) }
                if delivery?.resume(timer, now: mach_absolute_time()) == true {
                    try requireHV(hv_vcpu_set_reg(cpu, HV_REG_PC, pc + 4), "resume DCP on physical timer expiry")
                    continue
                }
            }
            let smcWindow = smc?.window
            let toSMC = smcWindow.map { fault.physical_address >= $0.base && fault.physical_address - $0.base < $0.size } == true
            if translated, fifo != nil, let window = toSMC ? smcWindow : io?.window, case let .asc(_, image, _) = target,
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
                                                                     allocation: allocation, series: series,
                                                                     observesShutdown: peerMode?.offPerformance == .notify)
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
            if translated, display != nil, case let .asc(_, image, _) = target,
               pc.isMultiple(of: 4), image.codeBytes >= 4, pc - image.base <= UInt64(image.codeBytes - 4),
               let operation = VPhoneARM64PreIndex(word: image.memory.u32(Int(pc - image.base)), syndrome: fault.syndrome),
               operation.data != 31 {
                let base = hv_reg_t(rawValue: HV_REG_X0.rawValue + operation.base)
                let data = hv_reg_t(rawValue: HV_REG_X0.rawValue + operation.data)
                var address: UInt64 = 0, operand: UInt64 = 0
                try requireHV(hv_vcpu_get_reg(cpu, base, &address), "read DCP indexed base")
                guard operation.matches(base: address, far: fault.virtual_address) else { break }
                if operation.store {
                    try requireHV(hv_vcpu_get_reg(cpu, data, &operand), "read DCP indexed store")
                }
                guard let value = display?.access(ipa: fault.physical_address, write: operation.store ? operand : nil,
                                                tuning: tuning) else { break }
                if !operation.store {
                    try requireHV(hv_vcpu_set_reg(cpu, data, value), "return DCP indexed load")
                }
                try requireHV(hv_vcpu_set_reg(cpu, base, fault.virtual_address), "commit DCP pre-index writeback")
                try requireHV(hv_vcpu_set_reg(cpu, HV_REG_PC, pc + 4), "advance DCP indexed access")
                continue
            }
            if translated, io != nil, fault.syndrome >> 25 == 0x49, fault.syndrome & 0x7FBF == 6 {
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
                let panelStep: VPhoneDCPDSIPanel.Display?
                if peerMode?.nextTables(1) != nil, display?.pipe?.redraw?.updates.count == 1,
                   display?.pipe?.redraw?.updates.first?.irq.commandReady == true {
                    panelStep = display?.wakePerformance?.priorCount == 1 && display?.wakePerformance?.returnNotification != nil ?
                        .afterWakeReturn : .afterWakeIRQ
                } else if peerMode?.offTail != nil, fifo?.afk?.phase == .requestingOff,
                   display?.pipe?.offIRQ?.offStatusRead == true {
                    if peerMode?.offLink == true, display?.pipe?.powerTable?.tailComplete == true {
                        if peerMode?.offPorts == true, display?.dsi?.panel?.offCommand == .sleepEmpty {
                            panelStep = .afterSleep
                        } else {
                            let sleep = delivery?.canSleep == true || display?.dsi?.panel?.offCommand == .sleepIssued
                            panelStep = peerMode?.offSleep == true && sleep ? .afterOffTimer : .afterOffTable
                        }
                    } else {
                        panelStep = .afterOffIRQ
                    }
                } else if afterReturn {
                    panelStep = .afterReturn
                } else {
                    panelStep = display?.pipe?.displayIRQ?.commandReady == true ? .afterIRQ : nil
                }
                var offTail = panelStep == .afterOffIRQ && display?.dsi?.panel?.offCommand == .empty ? peerMode?.offTail : nil
                let afterPorts: VPhoneDCPPMGR.Off?
                if fifo?.afk?.phase == .requestingOff, display?.dsi?.panel?.offCommand == .portZero {
                    afterPorts = peerMode?.offPMGR
                } else if peerMode?.shortPanelReset != nil, fifo?.afk?.phase == .requestingPower,
                          display?.dsi?.shortPanelStopped == true {
                    afterPorts = .cycle
                } else {
                    afterPorts = nil
                }
                if offTail == .bankIdle, let ticks = delivery?.offTicks { offTail = .poll(ticks) }
                let afterSleep = fifo?.afk?.phase == .requestingOff &&
                    smc?.sleepGP12?.status == 0 && smc?.sleepGP12?.notification == 0x80 ? peerMode?.offPerformance : nil
                let afterWake = fifo?.afk?.phase == .requestingWake && display?.pmgr?.wakeStart != nil ?
                    peerMode?.wakePerformance : nil
                let result: UInt64?
                if !access.store, access.width == 4, let status = smc?.status(ipa: fault.physical_address) {
                    result = UInt64(status)
                } else if access.width == 4, let write, smc?.signal(ipa: fault.physical_address, value: write) == true {
                    if fifo?.afk?.wakeResult == nil {
                        display?.dsi?.enableCommand(smc?.gp12, empty: peerMode == .gp12Empty)
                        if let panelInput { display?.dsi?.enablePanel(smc?.nextGP13, mode: panelInput) }
                    } else if fifo?.afk?.phase == .settingMode, peerMode?.wakeNextGP13 != nil {
                        if let next = smc?.wakeNextGP13 {
                            if let input = peerMode?.wakePanel {
                                guard display?.wakeDSI?.enableWakePanel(input, key: next) == true,
                                      input != .on || delivery?.waitForWakePanel(next) == true else {
                                    throw VPhoneT8110Error("Unqualified DCP panel restart")
                                }
                            }
                        } else {
                            guard delivery?.waitAfterWakeKey(smc?.wakeGP12) == true else {
                                throw VPhoneT8110Error("Unqualified DCP timer after wake gP12")
                            }
                            // The two-swap log can fill before the first DSI
                            // header. Apply the longer series limit only on
                            // entry to the timer experiment.
                            registerLimit = max(registerLimit, 2048)
                        }
                    }
                    result = UInt64(write)
                } else if !access.store, access.width == 4, let io, fault.physical_address == io.window.base + 0x4120 {
                    result = smc?.readReplyStatus().map(UInt64.init)
                } else if let request = io?.pending(ipa: fault.physical_address, width: access.width,
                                             store: access.store ? raw : nil),
                   (0x4110 ... 0x4114).contains(request.offset) || (0x4810 ... 0x4828).contains(request.offset) ||
                   (smc != nil && request.offset == 0x8114) {
                    result = fifo?.access(request)
                } else if let value = display?.wakePerformance?.access(ipa: fault.physical_address,
                                                                     width: Int(access.width), write: access.store ? raw : nil) {
                    if display?.wakePerformance?.swapNotification != nil, let index = display?.wakePerformance?.priorCount {
                        if index == 0, display?.pipe?.redraw == nil,
                           display?.pipe?.beginRedraw(total: series, tables: peerMode?.redrawTables) != true {
                            throw VPhoneT8110Error("Unqualified DCP plane after wake")
                        }
                        if index > 0, display?.pipe?.redraw?.activePlane == nil {
                            guard let tables = peerMode?.nextTables(index),
                                  display?.pipe?.beginRedrawPlane(after: index, tables: tables) == true else {
                                throw VPhoneT8110Error("Missing display IRQ before the next wake plane")
                            }
                        }
                    }
                    result = value
                } else if display?.wakePerformance == nil, let value = display?.performance?.access(ipa: fault.physical_address,
                                                                  width: Int(access.width), write: access.store ? raw : nil,
                                                                  afterSleep: afterSleep, afterWake: afterWake) {
                    if swaps == 2, afterSleep == .notify, access.store,
                       fault.physical_address == display?.performance?.port,
                       display?.performance?.offNotification == 1 << 61 {
                        offNotificationReads = counterReads
                    }
                    if peerMode?.wakePipe != nil, afterWake == .notify, access.store,
                       fault.physical_address == display?.performance?.port {
                        guard display?.performance?.wakeNotification == 1 << 61,
                              display?.pipe?.beginWake() == true else {
                            throw VPhoneT8110Error("Incomplete DCP display state before wake read")
                        }
                    }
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
                    result = display?.access(ipa: fault.physical_address, write: access.store ? raw : nil, tuning: tuning)
                } else if let value = display?.bank?.access(ipa: fault.physical_address, write: write) {
                    result = UInt64(value)
                } else if let value = display?.pmgr?.access(ipa: fault.physical_address, write: write, afterPorts: afterPorts) {
                    result = UInt64(value)
                } else if access.width == 4, let value = display?.ads?.access(ipa: fault.physical_address, write: write) {
                    result = UInt64(value)
                } else if access.width == 4, let value = display?.accessDSI(ipa: fault.physical_address, write: write,
                                                                           modeCommand: modeCommand, display: panelStep) {
                    if panelStep == .afterOffTimer, write == 0x1005 {
                        guard delivery?.recordSleep() == true else {
                            throw VPhoneT8110Error("Missing completed link timer event before DSI sleep")
                        }
                        sampleStreamTimer(.sleep)
                    }
                    if panelStep == .afterSleep {
                        counterBudget.recordPort(display?.dsi?.panel?.offCommand, sleepTicks: delivery?.sleepTicks,
                                                 reads: counterReads)
                    }
                    if let input = peerMode?.wakeModeInput, display?.wakeDSI?.wakePanelReady == true,
                       display?.pipe?.beginWakeModeSet(input) != true {
                        throw VPhoneT8110Error("Missing initial mode or wake program before second SET_MODE stores")
                    }
                    result = UInt64(value)
                } else if let value = display?.pipe?.access(ipa: fault.physical_address, write: write, afterDSI: offTail) {
                    if display?.wakePerformance != nil, display?.wakePerformance?.returnStep == nil,
                       display?.pipe?.redraw?.tablesComplete == true {
                        guard display?.pipe?.redraw?.matches(fifo?.afk?.layer) == true,
                              display?.wakePerformance?.beginReturn(.notify) == true else {
                            throw VPhoneT8110Error("Incomplete DCP wake layer or PTD notification")
                        }
                    } else if display?.wakePerformance == nil, let step = peerMode?.returnStep, display?.performance?.returnStep == nil,
                       display?.pipe?.activeTablesComplete == true,
                       display?.performance?.beginReturn(step) != true {
                        throw VPhoneT8110Error("Completed swap tables without the swap PTD notification")
                    }
                    result = UInt64(value)
                } else if !access.store, let activeLine,
                          let event = io?.claimInbox(ipa: fault.physical_address, line: activeLine, pending: pendingIRQ) {
                    if timerIRQ {
                        guard delivery?.claim() == true else { break execution }
                        sampleStreamTimer(.claim)
                    }
                    if displayIRQ, display?.pipe?.claimDisplayIRQ(event) != true { break execution }
                    result = UInt64(event)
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
                    guarded = try VPhoneGFXGuardCPU(cpu: cpu, mode: mode, image: image, payload: payload, gfx: gfx,
                                                   permissions: permissions, physical: physical, system: system)
                }
            }
            if guarded?.active == true, register.read { break }
            let operand = hv_reg_t(rawValue: HV_REG_X0.rawValue + register.gpr)
            if register.read {
                let response: UInt64?
                switch target {
                case .application: response = debug.read(register)
                case let .asc(mode, _, _) where translated && register.op0 == 2 &&
                    (mode.readDebug || ((mode == .gfxASCClaimRead || mode.gfxEvent != nil) && gfxFIFO?.wait?.level == true &&
                        observedMDSCR == nil && register.gpr == 8)) &&
                    register.op1 == 0 && register.crn == 0 && register.crm == 2 && register.op2 == 2:
                    let control = try system(HV_SYS_REG_MDSCR_EL1)
                    observedMDSCR = control
                    response = control
                case let .asc(mode, _, _) where mode.gfxCPU && translated && register.isPhysicalCounter:
                    guard guarded?.wrapperReady == true, guarded?.cpuReads?.count == 2,
                          register.gpr == 8, counterReads == 0 ||
                              (mode.gfxFIFOEnabled && counterReads == 1 && firstSend != nil) ||
                              gfxFIFO?.mapCounter(after: counterReads, step: mode.gfxMapStep) == true else { break execution }
                    let link = hv_reg_t(rawValue: HV_REG_X0.rawValue + 30)
                    try requireHV(hv_vcpu_get_reg(cpu, link, &counterReturn), "GFX counter return address")
                    counterReads += 1
                    counterEnd = mach_absolute_time()
                    if counterStart == nil { counterStart = counterEnd }
                    response = timer.read(register, now: counterEnd)
                case let .asc(mode, _, _) where mode.physicalTimer && translated &&
                    (register.isPhysicalTimer || register.isPhysicalCounter):
                    if register.isPhysicalCounter {
                        guard counterBudget.permits(counterReads) else {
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
                if !register.isPhysicalCounter || counterReads == 1 { reads.append(register.name) }
            } else {
                var value: UInt64 = 0
                if register.gpr != 31 {
                    try requireHV(hv_vcpu_get_reg(cpu, operand, &value), "firmware system register operand")
                }
                switch target {
                case let .asc(mode, _, _) where mode.gfxTimer && translated && register.isPhysicalTimer:
                    // Only the single observed CNTP_CTL_EL0 disable is part of this experiment.
                    guard guarded?.wrapperReady == true, !timer.accessed, register.op2 == 1, value == 0,
                          timer.write(register, value: value, now: 0) else { break execution }
                case let .asc(mode, _, _) where mode.physicalTimer && translated && register.isPhysicalTimer:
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
                    if register.op2 == 0 || register.op2 == 2 { sampleStreamTimer(.program) }
                    if register.op2 == 1, timer.control == 0 {
                        let previous = delivery?.disables
                        delivery?.disabled()
                        if delivery?.disables != previous { sampleStreamTimer(.disable) }
                    }
                case let .asc(_, image, payload) where translated && gfx?.setup.complete == false:
                    guard try gfx?.record(register, value: value, config: permissions.config,
                                          image: image, physical: physical, payload: payload,
                                          system: system) == true else { break execution }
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
                case let .application(_, mode):
                    if mode == .sprr && register.isPermissionWrite {
                        try permissions.write(register, value: value)
                    } else if !debug.write(register, value: value) { break execution }
                }
                writes.append(register.name)
            }
            try requireHV(hv_vcpu_set_reg(cpu, HV_REG_PC, pc + 4), "commit firmware register access")
            if register.isPhysicalCounter { try monitor?.afterCounter(pc + 4) }
        }
        // Sample only a canceled GFX entry, before model teardown. An
        // unavailable clock must leave the original stop observable.
        var cancellation: GFXCancellation?
        if measureGFX, pointer.pointee.reason == HV_EXIT_REASON_CANCELED {
            let elapsed = DispatchTime.now().uptimeNanoseconds - started.uptimeNanoseconds
            let end = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
            var vcpu: UInt64 = 0
            let measured = hv_vcpu_get_exec_time(cpu, &vcpu) == HV_SUCCESS
            cancellation = .init(limitMilliseconds: milliseconds, runs: runs, elapsedNanoseconds: elapsed,
                                 threadNanoseconds: threadStart > 0 && end >= threadStart ? end - threadStart : nil,
                                 vcpuNanoseconds: measured ? vcpu : nil)
        }
        if var timing = displayTiming {
            let elapsed = DispatchTime.now().uptimeNanoseconds - started.uptimeNanoseconds
            let thread = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - threadStart
            var vcpu: UInt64 = 0
            try requireHV(hv_vcpu_get_exec_time(cpu, &vcpu), "measure DCP execution")
            timing.finish(elapsed: elapsed, thread: thread, vcpu: vcpu, runs: runs)
            displayTiming = timing
        } else if streamTiming != nil {
            streamTiming?.elapsedNanoseconds = DispatchTime.now().uptimeNanoseconds - started.uptimeNanoseconds
            streamTiming?.threadNanoseconds = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - threadStart
            streamTiming?.runs = runs
            var vcpu: UInt64 = 0
            if hv_vcpu_get_exec_time(cpu, &vcpu) == HV_SUCCESS { streamTiming?.vcpuNanoseconds = vcpu }
        }
        try vectorObserver?.close()
        try guarded?.close(system)
        // Keep all GFX traces out of DCP peer and interrupt handling.
        // It is visible to the common reporting code only after execution.
        if let gfxFIFO {
            guard fifo == nil, peerMode == nil else { throw VPhoneT8110Error("Unexpected GFX mailbox peer") }
            fifo = gfxFIFO.trace
        }
        try gfx?.close(cpu)
        try monitor?.close()
        let exit = pointer.pointee
        let kind: String
        var syndrome: String?
        var systemRegister: String?
        var access: String?
        var wait: Wait?
        switch exit.reason {
        case HV_EXIT_REASON_EXCEPTION:
            let esr = exit.exception.syndrome
            syndrome = hex(esr)
            switch esr >> 26 & 63 {
            case _ where writes.count + reads.count >= registerLimit: kind = "registerLimit"
            case _ where stores.count >= 1024: kind = "storeLimit"
            case 0x30 where vectorObserver?.report != nil: kind = "guestDataAbort"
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
        if case let .asc(mode, image, payload) = target, traceEntry == nil, mode == .abort || mode.useDisplayTarget {
            let runtime = Data(bytes: payload, count: image.memory.count)
            crash = VPhoneRTKitCrash.find(in: runtime, original: image.memory, text: image.codeBytes)
            diagnostics = VPhoneDCPVectorObserver.diagnostics(image, payload: payload)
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
            func walk(_ address: UInt64) throws -> VPhoneGFXWalk {
                try VPhoneGFXWalk(address: address, control: tcr, root: root, base: window.base, tables: tables)
            }
            gfxTranslation = try GFXTranslation(x3: hex(x3), x24: hex(x24), pc: walk(pc), vectors: walk(vectors))
        }
        var result: VPhoneDCPCommand.Report?
        if let command, let channel, fifo?.sentByAP.contains(.init(endpoint: 55, data: command.word)) == true {
            result = command.inspect(channel)
        }
        var pendingOffWords: [UInt32]?
        if display?.performance?.offNotification != nil, let afk = fifo?.afk,
           let rings, let cursor = afk.readCursor, let packet = afk.rx?.peek(UnsafeRawBufferPointer(rings), cursor: cursor),
           packet.type == 0, packet.channel == afk.service?.channel,
           ((afk.phase == .requestingOff || afk.phase == .requestingWake ||
               (afk.phase == .settingMode && afk.wakeResult == 0)) && packet.body.count == 44) ||
               ((afk.phase == .settingLayer || afk.phase == .endingSwap) && afk.redrawIndex != nil && packet.body.count == 44) ||
               (afk.phase == .querying && afk.query == .swapBegin && afk.redrawIndex != nil && packet.body.count == 72) ||
               (afk.phase == .querying && afk.query == .hpd && packet.body.count == 64) ||
               (afk.phase == .querying && afk.wakeResult == 0 && (afk.query == .timing || afk.query == .color) &&
                   packet.body.count == 80) {
            pendingOffWords = (0 ..< packet.body.count / 4).map { packet.body.u32(4 * $0) }
        }
        return try Observation(member: member, resetIPA: hex(ipa),
                               stop: kind, pc: hex(pc), pcOffset: offset, syndrome: syndrome,
                               systemRegister: systemRegister, handledWrites: writes, handledReads: reads,
                               permissionSlots: permissions.slots.compactMap { $0 }.count,
                               rejectedPermissionWrite: rejected, sprrConfig: permissions.config == 0 ? nil : hex(permissions.config),
                               dataStores: stores, tuningProfile: tuning == nil ? nil : "m1-icestorm",
                               initialAON: tuning?.initialAON, finalAON: tuning?.aon, preLLCFlush: tuning?.preLLCFlush,
                               contextPointer: tuning?.contextPointer, io: io?.log, gfxCPUIO: guarded?.cpuReads, smc: smc,
                               pendingIO: pendingIO, afk: fifo?.afk,
                               afkProgress: rings.flatMap { fifo?.afk?.progress(in: UnsafeRawBufferPointer($0)) },
                               beforeWake: beforeWake,
                               pendingOffWords: pendingOffWords,
                               displayTiming: displayTiming,
                               streamTiming: streamTiming,
                               displayIO: display?.log,
                               displayBank: display?.bank, displayPMGR: display?.pmgr, performance: display?.performance,
                               wakePerformance: display?.wakePerformance,
                               pipe: display?.pipe, ads: display?.ads, dsi: display?.dsi, wakeDSI: display?.wakeDSI,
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
                               pendingForIOP: fifo?.messagesForIOP,
                               endpointMap: discover || gfxFIFO?.trace.map.pages.isEmpty == false ? fifo?.map : nil,
                               requestedSystemEndpoints: fifo?.requestedSystemEndpoints,
                               power: peerMode?.requestsPower == true ? fifo?.power : nil,
                               mailboxIRQ: injectIRQ ? levels : nil,
                               gfxWait: gfxFIFO?.wait,
                               observedMDSCR: observedMDSCR.map(hex),
                               physicalTimerControl: timer.accessed ? timer.control : nil,
                               timerDelivery: delivery,
                               offPortReads: counterBudget.offPortReads, offNotificationReads: offNotificationReads,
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
                               gfxGuard: guarded?.report, gfxCancellation: cancellation,
                               mmu: mmu, changedDataPages: changes.data,
                               changedTextPages: changes.text)
    }
}
