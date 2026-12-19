import CoreGraphics
import Foundation
import Synchronization
import Virtualization
import VPhoneCoreKit

/// Host-side virtual-camera server.
///
/// Opens a vsock connection to the guest on port 1338 (separate from the
/// vphoned control channel on 1339) and pushes raw BGRA frames at a fixed
/// rate. vphoned receives frames on that port and publishes them to the
/// frame file of each guest camera the frame names; libvcamcaptured
/// consumes them inside cameracaptured.
///
/// Wire format (one frame, length-prefixed):
///   uint32 LE  total_payload_length
///   uint32 LE  header_json_length
///   bytes      header JSON (UTF-8), keys: w, h, bpr, fmt, ts, cams
///   bytes      raw pixel data, exactly `bpr * h` bytes
///
/// `cams` lists the guest cameras the frame feeds (0 = Back, 1 = Front).
/// Each source holding a side runs its own producer; a source holding both
/// sides sends each frame once with `[0, 1]`.
///
/// The header carries the format so the receiver doesn't have to
/// assume; for now the producers fix width/height/bpr/fmt at
/// 1280x720 BGRA. Future producers may emit different formats.
private final class VPhoneCameraGenerationFence: Sendable {
    private struct State {
        var token: UInt64 = 0
        var writingFD: Int32?
    }

    private let state = Mutex(State())
    var token: UInt64 { state.withLock { $0.token } }

    func invalidate() {
        state.withLock {
            $0.token &+= 1
            if let fd = $0.writingFD {
                // A partially written length-prefixed frame ends this connection.
                // The guest discards it on EOF. The next frame needs a fresh socket.
                shutdown(fd, SHUT_WR)
            }
        }
    }

    func write(fd: Int32, token: UInt64, _ body: () -> Bool) -> Bool {
        let current = state.withLock {
            guard $0.token == token else { return false }
            $0.writingFD = fd
            return true
        }
        guard current else { return true } // Cancelled before writing any bytes.
        let ok = body()
        return state.withLock {
            $0.writingFD = nil
            return ok && $0.token == token
        }
    }
}

@MainActor
final class VPhoneCameraServer {
    enum SourceKind: String {
        case image
        case off
        case testPattern
        case videoFile // .mov / .mp4 / .m4v via AVAssetReader
        case systemCamera
    }

    nonisolated static let vsockPort: UInt32 = 1338
    nonisolated static let defaultWidth: Int = 1280
    nonisolated static let defaultHeight: Int = 720
    nonisolated static let defaultFPS: Double = 30.0
    nonisolated static let pixelFormat: UInt32 = 0x4247_5241 // 'BGRA' — kCMPixelFormat_32BGRA

    /// The VM's camera sources and the guest camera sides each feeds.
    private(set) var sourceList = VPhoneCameraSourceList()
    /// Source index -> why its producer could not be built or started.
    private(set) var unavailable: [Int: String] = [:]
    private(set) var isConnected = false

    var isStreaming: Bool {
        timer != nil
    }

    var canStream: Bool {
        isConnected && !sourceList.sources.isEmpty
    }

    /// What makes two sources the same producer. Rotation is not part of
    /// it: it is applied to the running producer.
    private struct ProducerKey: Hashable {
        let kind: VPhoneCameraSource.Kind
        let cameraDeviceID: String?
        let videoPath: String?

        init(_ source: VPhoneCameraSource) {
            kind = source.kind
            cameraDeviceID = source.cameraDeviceID
            videoPath = source.videoPath
        }
    }

    private struct Slot {
        let key: ProducerKey
        let producer: VPhoneFrameProducer
    }

    private var transport: VPhoneGuestTransport?
    private var connection: VPhoneGuestSocketConnection?
    private var connectionFD: Int32 = -1
    /// Source index -> its producer, only for sources holding a side.
    private var producers: [Int: Slot] = [:]
    /// Transient automation presentation source (`camera_present`), feeding both sides.
    private var presentationProducer: (any VPhoneFrameProducer)?
    private var presentationKind: SourceKind = .off
    private var timer: DispatchSourceTimer?
    private var leaseTimer: DispatchSourceTimer?
    private var leaseTTLMs: Int?
    private var leaseDeadlineUptime: TimeInterval?
    private var leaseExpired = false
    /// Keeps App Nap from throttling the frame timer while the VM window is
    /// in the background.
    private var streamingActivity: NSObjectProtocol?
    private var connectionAttemptToken: UInt64 = 0
    private var framePending = false
    private(set) var currentGeneration = ""
    private(set) var currentRole = "neutral"
    private(set) var presentationID = ""
    private var fps = VPhoneCameraServer.defaultFPS
    private var wireFrameIndex: UInt64 = 0
    private var mayRetainQR = false
    private let fence = VPhoneCameraGenerationFence()

    private let producerQueue = DispatchQueue(
        label: "com.vphone.camera.producer",
        qos: .userInteractive,
    )

    var onConnectionStateChange: ((Bool) -> Void)?

    // MARK: - Lifecycle

    func connect(transport: VPhoneGuestTransport) {
        self.transport = transport
        attemptConnect()
    }

    func disconnect() {
        connectionAttemptToken &+= 1
        stopStreaming()
        connectionFD = -1
        // The connection owns the underlying descriptor (either VZ or Unix FD).
        // Pending frame sends use their own dup.
        connection?.close()
        connection = nil
        if isConnected {
            isConnected = false
            onConnectionStateChange?(false)
        }
    }

    // MARK: - Sources

    /// Makes `list` the VM's sources. A source keeps the producer of an old
    /// source with the same kind, camera and file, matched in order among
    /// them; any other source holding a side gets a new producer, started
    /// while streaming. Leftover producers stop.
    func setSources(_ list: VPhoneCameraSourceList) {
        if list.sources != sourceList.sources {
            fence.invalidate()
        }
        if presentationProducer != nil {
            stopStreaming()
        }
        var pool: [ProducerKey: [Slot]] = [:]
        for index in producers.keys.sorted() {
            if let slot = producers[index] {
                pool[slot.key, default: []].append(slot)
            }
        }
        var kept: [Int: Slot] = [:]
        var failed: [Int: String] = [:]
        var fresh: [Int] = []
        for (index, source) in list.sources.enumerated() {
            guard !source.cams.isEmpty else {
                print("[camera] camera source \(index) has no side; not started")
                continue
            }
            let key = ProducerKey(source)
            if let slot = pool[key]?.first {
                pool[key]?.removeFirst()
                (slot.producer as? VPhoneSystemCameraProducer)?.setRotation(Self.rotation(of: source))
                kept[index] = slot
                continue
            }
            do {
                kept[index] = try Slot(key: key, producer: Self.makeProducer(for: source))
                fresh.append(index)
            } catch {
                print("[camera] camera source \(index) is unavailable: \(error.localizedDescription)")
                failed[index] = error.localizedDescription
            }
        }
        for slot in pool.values.joined() {
            slot.producer.stop()
        }
        sourceList = list
        producers = kept
        unavailable = failed
        if list.sources.isEmpty {
            stopStreaming()
        } else if isStreaming {
            start(fresh)
            if producers.isEmpty { stopStreaming() }
        }
    }

    /// Sets the rotation of the system camera source at `index` and of its
    /// running producer.
    func setRotation(_ rotation: VPhoneCameraRotation, forSourceAt index: Int) {
        var sources = sourceList.sources
        guard sources.indices.contains(index), sources[index].kind == .systemCamera else { return }
        sources[index].rotation = rotation.rawValue
        sourceList = VPhoneCameraSourceList(sources)
        (producers[index]?.producer as? VPhoneSystemCameraProducer)?.setRotation(rotation)
    }

    nonisolated static func rotation(of source: VPhoneCameraSource) -> VPhoneCameraRotation {
        VPhoneCameraRotation(rawValue: source.rotation ?? 0) ?? .upright
    }

    private static func makeProducer(for source: VPhoneCameraSource) throws -> VPhoneFrameProducer {
        switch source.kind {
        case .systemCamera:
            return try VPhoneSystemCameraProducer(
                width: defaultWidth,
                height: defaultHeight,
                deviceID: source.cameraDeviceID,
                rotation: rotation(of: source),
            )
        case .testPattern:
            return VPhoneTestPatternProducer(width: defaultWidth, height: defaultHeight)
        case .videoFile:
            let path = source.videoPath ?? ""
            guard path.hasPrefix("/") else {
                throw VPhoneVideoFileProducer.error("The video file path \"\(path)\" is not an absolute path.")
            }
            let url = URL(fileURLWithPath: path)
            try VPhoneVideoFileProducer.checkReadable(url)
            return try VPhoneVideoFileProducer(url: url, width: defaultWidth, height: defaultHeight)
        }
    }

    /// Starts the producers of the sources at `indexes`. One that fails to
    /// start is dropped and marked unavailable; the others keep streaming.
    private func start(_ indexes: [Int]) {
        for index in indexes {
            guard let slot = producers[index] else { continue }
            do {
                try slot.producer.start()
            } catch {
                print("[camera] camera source \(index) failed to start: \(error.localizedDescription)")
                slot.producer.stop()
                producers[index] = nil
                unavailable[index] = error.localizedDescription
            }
        }
    }

    /// Present a still image under a fresh generation/role at a given FPS.
    ///
    /// Returns whether the host source was established and streaming (re)started.
    /// It does NOT prove the guest consumed the frame — the two-level transport
    /// receipt (vphoned published + libvcamcaptured observed) is assembled by the
    /// host-control layer via the guest `camera.receipt` RPC, and only that
    /// may report `ok=true` to the caller (invariant #7).
    func present(imagePath: String, generation: String, role: String, fps: Double) -> Bool {
        let producer: VPhoneFrameProducer
        do {
            producer = try VPhoneStillImageProducer(
                url: URL(fileURLWithPath: imagePath),
                width: Self.defaultWidth, height: Self.defaultHeight)
        } catch {
            print("[camera] present: failed to load \(imagePath): \(error)")
            return false
        }
        return beginPresentation(producer, sourceKind: .image,
                                 generation: generation, role: role, fps: fps)
    }

    /// Present a looping video under a fresh generation/role at a given FPS.
    func present(videoPath: String, generation: String, role: String, fps: Double) -> Bool {
        let producer: VPhoneFrameProducer
        do {
            producer = try VPhoneVideoFileProducer(
                url: URL(fileURLWithPath: videoPath),
                width: Self.defaultWidth, height: Self.defaultHeight)
        } catch {
            print("[camera] present: failed to load \(videoPath): \(error)")
            return false
        }
        return beginPresentation(producer, sourceKind: .videoFile,
                                 generation: generation, role: role, fps: fps)
    }

    func presentNeutral(generation: String, fps: Double, preserveLeaseExpired: Bool = false) -> Bool {
        beginPresentation(VPhoneNeutralFrameProducer(width: Self.defaultWidth, height: Self.defaultHeight),
                          sourceKind: .image, generation: generation, role: "neutral", fps: fps,
                          preserveLeaseExpired: preserveLeaseExpired)
    }

    private func beginPresentation(_ producer: any VPhoneFrameProducer,
                                   sourceKind: SourceKind,
                                   generation: String, role: String, fps: Double,
                                   preserveLeaseExpired: Bool = false) -> Bool {
        guard isConnected else { return false }
        stopStreaming()
        do {
            try producer.start()
        } catch {
            print("[camera] present: failed to start producer: \(error)")
            return false
        }
        presentationProducer = producer
        presentationKind = sourceKind
        currentGeneration = generation
        presentationID = UUID().uuidString
        currentRole = role
        if !preserveLeaseExpired { leaseExpired = false }
        if role == "qr" { mayRetainQR = true }
        self.fps = min(30.0, max(1.0, fps))
        wireFrameIndex = 0
        scheduleStreamingTimer(interval: 1.0 / self.fps)
        print("[camera] present gen=\(generation) role=\(role) fps=\(self.fps)")
        return isConnected
    }

    /// Arm or renew a host-side lease watchdog for the active presentation. When
    /// the deadline elapses without renewal or stop, clears the lease and invokes
    /// `onExpire` on the main actor so QR presentations downgrade to neutral and
    /// release `.latencyCritical` streaming activity even if the client died.
    @discardableResult
    func armLease(
        generation: String,
        presentationID: String,
        ttlMs: Int,
        onExpire: @escaping @MainActor (_ generation: String, _ presentationID: String) -> Void,
    ) -> Bool {
        guard timer != nil, currentGeneration == generation, self.presentationID == presentationID, ttlMs > 0 else {
            return false
        }
        clearLease()
        leaseTTLMs = ttlMs
        leaseDeadlineUptime = ProcessInfo.processInfo.systemUptime + Double(ttlMs) / 1000.0
        leaseExpired = false
        let watchdog = DispatchSource.makeTimerSource(queue: .main)
        watchdog.schedule(deadline: .now() + .milliseconds(ttlMs), leeway: .milliseconds(5))
        watchdog.setEventHandler { [weak self] in
            guard let self else { return }
            guard self.currentGeneration == generation, self.presentationID == presentationID else { return }
            self.clearLease()
            self.leaseExpired = true
            print("[camera] lease expired gen=\(generation) presentation=\(presentationID)")
            onExpire(generation, presentationID)
        }
        leaseTimer = watchdog
        watchdog.resume()
        return true
    }

    private func clearLease() {
        leaseTimer?.cancel()
        leaseTimer = nil
        leaseTTLMs = nil
        leaseDeadlineUptime = nil
    }

    /// Stop host production only if `generation` owns the source. The guest
    /// retains its last copied frame; this does not present a neutral image.
    func stop(generation: String) -> Bool {
        guard currentGeneration == generation else { return false }
        stopStreaming()
        // Preserve unsafe retained QR state until a neutral frame is acknowledged.
        return true
    }

    private var activeSourceKind: SourceKind {
        if presentationProducer != nil {
            return presentationKind
        }
        guard timer != nil, let index = producers.keys.sorted().first,
              sourceList.sources.indices.contains(index)
        else {
            return .off
        }
        switch sourceList.sources[index].kind {
        case .systemCamera: return .systemCamera
        case .videoFile: return .videoFile
        case .testPattern: return .testPattern
        }
    }

    /// Host-side publish snapshot for one generation (§8.1). The guest-observed
    /// half is added by the host-control layer from the guest `camera.receipt` reply.
    func hostStatus(generation: String) -> [String: Any] {
        let kind = activeSourceKind
        var status: [String: Any] = [
            "source": kind.rawValue,
            "role": kind == .off && mayRetainQR ? "qr" : currentRole,
            "generation": currentGeneration,
            "presentation_id": presentationID,
            "streaming": timer != nil,
            "connected": isConnected,
            // Retain the legacy field; it counts scheduled ticks, not completed writes.
            "host_published_frame_index": Int(wireFrameIndex),
            "host_scheduled_frame_index": Int(wireFrameIndex),
            "host_frame_index_semantics": "scheduled_tick",
            "matches_requested": currentGeneration == generation,
            "lease_active": leaseDeadlineUptime != nil,
            "lease_expired": leaseExpired,
        ]
        if let ttl = leaseTTLMs {
            status["lease_ttl_ms"] = ttl
        }
        if let deadline = leaseDeadlineUptime {
            status["lease_remaining_ms"] = max(0, Int(((deadline - ProcessInfo.processInfo.systemUptime) * 1000.0).rounded()))
        }
        return status
    }

    func confirmCopied(generation: String, presentationID: String) {
        guard currentGeneration == generation, self.presentationID == presentationID else { return }
        if currentRole == "neutral" { mayRetainQR = false }
    }

    // MARK: - Streaming

    func startStreaming() {
        guard canStream, timer == nil else { return }
        // Rebuild what could not open before (a restored file, a reconnected
        // camera), so Start Streaming retries every Unavailable source.
        setSources(sourceList)
        start(producers.keys.sorted())
        guard !producers.isEmpty else {
            print("[camera] streaming not started — no camera source could start")
            return
        }
        fps = Self.defaultFPS
        fence.invalidate()
        scheduleStreamingTimer(interval: 1.0 / Self.defaultFPS)
        print("[camera] streaming started — \(producers.count) of \(sourceList.sources.count) source(s) running")
    }

    private func scheduleStreamingTimer(interval: Double) {
        // Timer fires on the main queue so MainActor-isolated state
        // (producers, connectionFD) can be read directly without tripping
        // Swift 6's strict-concurrency isolation check. The frame
        // production + send is then hopped onto producerQueue so
        // BGRA generation doesn't run on the UI thread.
        let t = DispatchSource.makeTimerSource(queue: DispatchQueue.main)
        t.schedule(deadline: .now(), repeating: interval, leeway: .milliseconds(2))
        t.setEventHandler { [weak self] in
            guard let self else { return }
            let jobs: [(any VPhoneFrameProducer, [Int])] = if let presentationProducer {
                [(presentationProducer, [0, 1])]
            } else {
                producers.keys.sorted().compactMap { index in
                    producers[index].map { ($0.producer, sourceList.sources[index].cams) }
                }
            }
            guard !jobs.isEmpty, !framePending, connectionFD >= 0 else { return }
            let sourceFD = connectionFD
            let fd = dup(sourceFD)
            guard fd >= 0 else { handleDisconnect(); return }
            var timeout = timeval(tv_sec: 5, tv_usec: 0)
            guard fcntl(fd, F_SETNOSIGPIPE, 1) != -1,
                  setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout,
                             socklen_t(MemoryLayout<timeval>.size)) == 0
            else {
                close(fd)
                handleDisconnect()
                return
            }
            framePending = true
            let connectionToken = connectionAttemptToken
            let sourceToken = fence.token
            let fence = self.fence
            let generation = currentGeneration
            let role = currentRole
            let presentationID = self.presentationID
            wireFrameIndex &+= 1
            let frameIndex = wireFrameIndex
            let q = producerQueue
            q.async { [weak self] in
                var ok = true
                for (producer, cams) in jobs where ok {
                    guard fence.token == sourceToken else { break }
                    if let frame = producer.nextFrame() {
                        ok = Self.send(
                            fd: fd,
                            fence: fence,
                            sourceToken: sourceToken,
                            frame: frame,
                            cams: cams,
                            generation: generation,
                            role: role,
                            frameIndex: frameIndex,
                            presentationID: presentationID,
                        )
                    }
                }
                close(fd)
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    framePending = false
                    if !ok, connectionAttemptToken == connectionToken, connectionFD == sourceFD {
                        handleDisconnect()
                    }
                }
            }
        }
        timer = t
        streamingActivity = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiated, .latencyCritical],
            reason: "Streaming camera frames to the guest",
        )
        t.resume()
    }

    func stopStreaming() {
        clearLease()
        fence.invalidate()
        presentationProducer?.stop()
        presentationProducer = nil
        presentationKind = .off
        currentGeneration = ""
        presentationID = ""
        for slot in producers.values {
            slot.producer.stop()
        }
        timer?.cancel()
        timer = nil
        if let activity = streamingActivity {
            ProcessInfo.processInfo.endActivity(activity)
            streamingActivity = nil
        }
        print("[camera] streaming stopped")
    }

    /// Mark the current connection dead and start reconnecting. Called when
    /// a write fails with EPIPE — the most common case is vphoned auto-update
    /// killing its server-side socket while the host is streaming.
    private func handleDisconnect() {
        print("[camera] disconnect detected, will reconnect")
        connectionFD = -1
        connection?.close()
        connection = nil
        if isConnected {
            isConnected = false
            onConnectionStateChange?(false)
        }
        // Note: streaming timer continues running but ticks no-op until
        // connectionFD becomes valid again.
        attemptConnect()
    }

    // MARK: - Connect

    private func attemptConnect() {
        guard let transport else { return }
        connectionAttemptToken &+= 1
        let attemptToken = connectionAttemptToken
        transport.connect(toPort: Self.vsockPort) {
            [weak self] (result: Result<VPhoneGuestSocketConnection, any Error>) in
            Task { @MainActor in
                guard let self else { return }
                guard self.connectionAttemptToken == attemptToken else { return }
                switch result {
                case let .success(conn):
                    self.connection = conn
                    self.connectionFD = conn.fileDescriptor
                    self.isConnected = true
                    print("[camera] connected on vsock port \(Self.vsockPort)")
                    self.onConnectionStateChange?(true)
                    // An existing streaming timer resumes sending on this
                    // connection. Do not reopen a source the user stopped.
                case let .failure(error):
                    print("[camera] connect failed: \(error). Retrying in 3s.")
                    DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) { [weak self] in
                        Task { @MainActor in
                            guard let self else { return }
                            guard self.connectionAttemptToken == attemptToken else { return }
                            self.attemptConnect()
                        }
                    }
                }
            }
        }
    }

    // MARK: - Wire

    @discardableResult
    private nonisolated static func send(
        fd: Int32,
        fence: VPhoneCameraGenerationFence,
        sourceToken: UInt64,
        frame: VPhoneCameraFrame,
        cams: [Int],
        generation: String = "",
        role: String = "test",
        frameIndex: UInt64 = 0,
        presentationID: String = "",
    ) -> Bool {
        // header
        let headerDict: [String: Any] = [
            "w": frame.width,
            "h": frame.height,
            "bpr": frame.bytesPerRow,
            "fmt": Self.pixelFormat,
            "ts": frame.timestampNS,
            "cams": cams,
            "gen": generation,
            "role": role,
            "fi": frameIndex,
            "presentation_id": presentationID,
        ]
        guard
            let headerData = try? JSONSerialization.data(withJSONObject: headerDict, options: [])
        else { return false }
        let totalLen = UInt32(4 + headerData.count + frame.pixels.count)
        let headerLen = UInt32(headerData.count)
        var prefix = Data()
        prefix.append(contentsOf: withUnsafeBytes(of: totalLen.littleEndian) { Array($0) })
        prefix.append(contentsOf: withUnsafeBytes(of: headerLen.littleEndian) { Array($0) })
        // Prefix, header and pixels form one length-prefixed frame.
        var out = Data(capacity: Int(totalLen) + 4)
        out.append(prefix)
        out.append(headerData)
        out.append(frame.pixels)
        return fence.write(fd: fd, token: sourceToken) {
            out.withUnsafeBytes { bytes in
                guard let base = bytes.baseAddress else { return false }
                var written = 0
                while written < bytes.count {
                    let n = write(fd, base.advanced(by: written), bytes.count - written)
                    if n < 0 && errno == EINTR { continue }
                    guard n > 0 else {
                        if n < 0 { print("[camera] write errno=\(errno)") }
                        return false
                    }
                    written += n
                }
                return true
            }
        }
    }
}
