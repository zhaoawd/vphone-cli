import Foundation

/// On-disk metadata for each invocation of the original lab command.
struct VPhoneDCPRecord: Codable {
    struct Sample: Codable {
        let uptimeNanoseconds: UInt64
        let user, system, idle, nice: UInt32
        let thermalState: Int
        let load1: Double
    }

    let executable: String
    let arguments: [String]
    let samples: [Sample]
    let exitStatus: Int32
}
