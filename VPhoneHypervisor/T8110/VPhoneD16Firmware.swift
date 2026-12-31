import CryptoKit
import Foundation

struct VPhoneT8110Error: Error, CustomStringConvertible {
    let description: String

    init(_ message: String) { description = message }
}

/// One firmware release. Its runtime driver ABI still needs measurement.
struct VPhoneD16Firmware {
    static let required = [
        "DeviceTree", "KernelCache", "Ap,SecurePageTableMonitor", "Ap,TrustedExecutionMonitor",
        "GFX", "DCP", "ANS", "SEP",
    ]
    let components: [String: String]
    let treePath: String
    private let digests: [String: Data]

    init(manifest: Data) throws {
        typealias Dictionary = [String: Any]
        let plist = try PropertyListSerialization.propertyList(from: manifest, format: nil)
        guard let root = plist as? Dictionary,
              root["ProductVersion"] as? String == "27.0",
              root["ProductBuildVersion"] as? String == "24A437",
              (root["SupportedProductTypes"] as? [String])?.contains("iPhone14,4") == true,
              let identities = root["BuildIdentities"] as? [Dictionary]
        else { throw VPhoneT8110Error("Expected iPhone14,4 iOS 27.0 (24A437)") }

        let matching = identities.filter { entry in
            let info = entry["Info"] as? Dictionary
            return entry["ApBoardID"] as? String == "0x08"
                && entry["ApChipID"] as? String == "0x8110"
                && info?["DeviceClass"] as? String == "d16ap"
                && info?["Variant"] as? String == "Customer Upgrade Install (IPSW)"
        }
        guard matching.count == 1, let entries = matching[0]["Manifest"] as? [String: Dictionary],
              let digest = entries["DeviceTree"]?["Digest"] as? Data, digest.count == SHA384.Digest.byteCount
        else { throw VPhoneT8110Error("Expected one D16AP Customer upgrade identity with a device tree digest") }

        let paths = entries.compactMapValues { ($0["Info"] as? Dictionary)?["Path"] as? String }
        guard let path = paths["DeviceTree"], path == "Firmware/all_flash/DeviceTree.d16ap.im4p",
              paths["KernelCache"] == "kernelcache.release.iphone14",
              paths["GFX"] == "Firmware/agx/armfw_g14p.im4p",
              paths["DCP"] == "Firmware/dcp/iphone14d1ydcp.im4p",
              paths["ANS"] == "Firmware/ansf.t8110.release.im4p",
              paths["SEP"] == "Firmware/all_flash/sep-firmware.d16.RELEASE.im4p",
              paths["Ap,SecurePageTableMonitor"] == "Firmware/sptm.t8110.release.im4p",
              paths["Ap,TrustedExecutionMonitor"] == "Firmware/txm.iphoneos.release.im4p"
        else { throw VPhoneT8110Error("Unexpected D16AP firmware component") }
        components = paths
        treePath = path
        digests = entries.compactMapValues { $0["Digest"] as? Data }
    }

    func verifyTree(_ im4p: Data) throws {
        try verify(im4p, component: "DeviceTree")
    }

    func verify(_ data: Data, component: String) throws {
        let storage = ["StaticTrustCache", "Cryptex1,SystemTrustCache", "Cryptex1,AppTrustCache", "SystemVolume"]
        guard Self.required.contains(component) || storage.contains(component) || component == "iBoot",
              let digest = digests[component],
              digest.count == SHA384.Digest.byteCount, Data(SHA384.hash(data: data)) == digest else {
            throw VPhoneT8110Error("\(component) differs from the Customer upgrade manifest or lacks a SHA-384 digest")
        }
    }

    static func decoded<T>(_ image: Data, _ body: (UnsafeBufferPointer<UInt8>) throws -> T) throws -> T {
        var count = 0
        let decoded = image.withUnsafeBytes {
            vphone_fw_decode_raw_or_im4p($0.bindMemory(to: UInt8.self).baseAddress, $0.count, &count)
        }
        guard let bytes = decoded else { throw VPhoneT8110Error("Could not decode IM4P") }
        defer { free(bytes) }
        return try body(UnsafeBufferPointer(start: bytes, count: count))
    }
}
