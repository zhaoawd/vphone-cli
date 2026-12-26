import Foundation

/// Read-only inventory for an AP handoff. No physical addresses, platform state
/// or signed boot objects are inferred from a restore archive.
struct VPhoneD16BootPlan: Encodable {
    struct Field: Encodable {
        let bytes: Int
        let template: Bool
        let zero: Bool
    }

    private enum CodingKeys: CodingKey { case images, payloadBytes, fields, storage }
    let images: [String: VPhoneD16BootImage]
    let payloadBytes: [String: Int]
    let fields: [String: Field]
    let storage: [String: String]
    let payloads: [String: Data]

    init(directory: URL) throws {
        let firmware = try VPhoneD16Firmware(manifest: Data(contentsOf: directory.appendingPathComponent("BuildManifest.plist")))
        guard firmware.components["StaticTrustCache"] == "Firmware/043-69531-657.dmg.aea.trustcache" else {
            throw VPhoneT8110Error("Unexpected D16AP system trust cache")
        }
        let names = ["Ap,SecurePageTableMonitor", "Ap,TrustedExecutionMonitor", "KernelCache"]
        var decoded: [String: Data] = [:]
        var layouts: [String: VPhoneD16BootImage] = [:]
        for key in names + ["StaticTrustCache", "DeviceTree"] {
            guard let path = firmware.components[key] else { throw VPhoneT8110Error("Missing \(key)") }
            let container = try Data(contentsOf: directory.appendingPathComponent(path))
            try firmware.verify(container, component: key)
            decoded[key] = try VPhoneD16Firmware.decoded(container) { bytes in
                guard !bytes.isEmpty, bytes.count <= VPhoneDeviceRAM.transferLimit else {
                    throw VPhoneT8110Error("Invalid \(key) payload size")
                }
                if names.contains(key) {
                    layouts[key] = try VPhoneD16BootImage(UnsafeRawBufferPointer(bytes), fileset: key == "KernelCache")
                }
                return Data(buffer: bytes)
            }
        }
        guard let tree = decoded["DeviceTree"] else { throw VPhoneT8110Error("Missing device tree") }
        fields = try tree.withUnsafeBytes {
            try VPhoneD16Board.bootFields($0.bindMemory(to: UInt8.self))
        }
        images = layouts
        payloads = decoded
        payloadBytes = decoded.mapValues(\.count)
        storage = firmware.components.filter { ["OS", "SystemVolume", "Cryptex1,SystemOS", "Cryptex1,AppOS"].contains($0.key) }
    }
}
