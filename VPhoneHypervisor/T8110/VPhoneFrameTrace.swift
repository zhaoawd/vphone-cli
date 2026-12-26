import Foundation

/// Replay schema for translated operations. No opaque guest work packet
/// is assumed to have the same structure as this file.
struct VPhoneFrameTrace: Codable {
    enum Origin: String, Codable { case synthetic, normalized }
    var version: Int
    let origin: Origin
    let ramBase: UInt64
    var ramSize: Int
    let regions: [VPhoneCaptureRegion]
    let contexts: UInt64
    let context: UInt16
    let target: VPhoneBGRASurface
    let layers: [VPhoneRenderLayer]
    let displayBank: Int
    let displayTTBR: UInt32
    var displayAddress: UInt64
}

/// Prepare and publish on the vCPU owner. Only a VPhoneRenderInput needs
/// to leave this thread. Display input must alias the entire render target.
final class VPhoneFrameMemory {
    struct Submission {
        let input: VPhoneRenderInput
        let destination: VPhoneDMA.Destination
        fileprivate let scanout: VPhoneDMA.Mapping
        fileprivate let owner: VPhoneDeviceRAM
    }

    let trace: VPhoneFrameTrace
    let bus: VPhoneD16Bus
    let ram: VPhoneDeviceRAM
    let bankBase: UInt64
    let stream: UInt32
    private let gpu: VPhoneDMA
    private let display: VPhoneDMA

    init(_ trace: VPhoneFrameTrace, board: VPhoneD16Board) throws {
        guard trace.version == 1, (1 ... (256 << 20)).contains(trace.ramSize),
              (1 ... 32).contains(trace.layers.count),
              let mapper = board.dartMappers["mapper-disp0"],
              let bank = board.devices[mapper.controller]?.windows.first(where: { $0.index == trace.displayBank })
        else { throw VPhoneT8110Error("Invalid frame schema, memory size or display bank") }
        _ = try trace.target.byteCount()
        var budget = VPhoneDeviceRAM.transferLimit
        for layer in trace.layers {
            budget -= try layer.source.byteCount()
            guard budget >= 0 else { throw VPhoneT8110Error("Frame inputs exceed the replay budget") }
        }
        self.trace = trace
        bankBase = bank.base
        stream = mapper.stream
        ram = try VPhoneDeviceRAM(base: trace.ramBase, size: trace.ramSize)
        for span in try VPhoneCaptureRegion.validated(trace.regions) { try ram.store(span.data, at: span.address) }
        bus = try VPhoneD16Bus(board: board)
        gpu = VPhoneDMA(ram, .uat(contexts: trace.contexts, context: trace.context))
        display = try bus.client(mapper: "mapper-disp0", bank: trace.displayBank, ram: ram)
    }

    func configureDisplay() throws {
        try bus.write(bankBase + 0x1400 + UInt64(stream) * 4, size: 4, value: UInt64(trace.displayTTBR))
        try bus.write(bankBase + 0x1000 + UInt64(stream) * 4, size: 4, value: 1)
        try bus.write(bankBase + 0xC00, size: 4, value: 1 << stream)
    }

    func prepare() throws -> Submission {
        let count = try trace.target.byteCount()
        let destination = try gpu.destination(at: trace.target.address, count: count)
        let scanout = try display.mapping(at: trace.displayAddress, count: count)
        guard destination.ranges == scanout.ranges else { throw VPhoneT8110Error("Mismatched scanout backing pages") }
        let pixels = try trace.layers.map {
            try gpu.capture(at: $0.source.address, count: $0.source.byteCount()).data
        }
        let input = try VPhoneRenderInput(target: trace.target, layers: trace.layers, pixels: pixels)
        return Submission(input: input, destination: destination, scanout: scanout, owner: ram)
    }

    func publish(_ submission: Submission, bytes: Data) throws -> Data {
        guard submission.owner === ram else { throw VPhoneT8110Error("Foreign frame submission") }
        try submission.scanout.validate()
        try submission.destination.commit(bytes)
        let frame = try display.capture(at: trace.displayAddress, count: bytes.count)
        guard frame.ranges == submission.destination.ranges, frame.data == bytes else {
            throw VPhoneT8110Error("Display and GPU disagree after completion")
        }
        return frame.data
    }
}
