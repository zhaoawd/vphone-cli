/// Observations of synchronous frame exchange. The watchdog remains a
/// fixed wall limit. Neither callback duration grants replay credit.
struct VPhoneDCPStreamTiming: Encodable {
    struct Callbacks: Encodable {
        private(set) var count = 0
        private(set) var totalNanoseconds: UInt64 = 0
        private(set) var maximumNanoseconds: UInt64 = 0
        private(set) var slowestFrame: Int?

        mutating func record(_ duration: UInt64) {
            count += 1
            totalNanoseconds += duration
            if count == 1 || duration > maximumNanoseconds {
                maximumNanoseconds = duration
                slowestFrame = count
            }
        }
    }

    struct TimerSample: Encodable {
        enum Step: String, Encodable { case firstReply, lastReply, program, wait, claim, disable, sleep }
        let step: Step
        let elapsedNanoseconds, control: UInt64
        let compareTicksFromStart, remainingTicks: Int64?
        let claims, disables: Int

        init(step: Step, elapsedNanoseconds: UInt64, control: UInt64, compare: UInt64?, start: UInt64, now: UInt64,
             claims: Int, disables: Int) {
            self.step = step
            self.elapsedNanoseconds = elapsedNanoseconds
            self.control = control
            // Use the same wrap-aware counter arithmetic as the timer.
            compareTicksFromStart = compare.map { Int64(bitPattern: $0 &- start) }
            remainingTicks = compare.map { Int64(bitPattern: $0 &- now) }
            self.claims = claims
            self.disables = disables
        }
    }

    let limitMilliseconds: Int
    var layers = Callbacks()
    var replies = Callbacks()
    var timerSamples = [TimerSample]()
    var sleepTicks: Int?
    var elapsedNanoseconds: UInt64 = 0
    var threadNanoseconds: UInt64 = 0
    var vcpuNanoseconds: UInt64?
    var runs = 0
}
