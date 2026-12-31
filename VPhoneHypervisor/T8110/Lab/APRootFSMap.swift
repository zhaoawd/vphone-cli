import CryptoKit
import Foundation

/// H32 input inventory. Mount, signature acceptance and process lifetime require guest evidence.
struct VPhoneAPRootFSMap: Encodable {
    let profile = "D16AP H32 24A437 offline APFS root filesystem inputs"
    let ans: VPhoneANSLayout
    let cpuCount: Int
    let diskBytes: UInt64
    let partition: VPhoneAPFSInodeTable.Partition
    let apfsBlockBytes: Int
    let volumes: [VPhoneAPFSInodeTable.VolumeInfo]
    let rootDeviceArgument: String
    let snapshotName: String
    let snapshotMatchesRootHash: Bool
    let systemTreeSHA256: String
    let systemTreeMatchesRootHash: Bool
    let rootHash: RootHash
    let firmwareSystemVolume: RootHash
    let rootHashMatchesFirmware: Bool
    let allVolumes: TrustCache
    let cryptex: TrustCache
    let missingCryptexEntries: Int
    let allVolumesMatchFirmwareEntries: Bool
    let cryptexMatchesFirmwareEntries: Bool

    struct RootHash: Encodable {
        let bytes: Int
        let sha256: String
        let digests: [String]

        init(_ data: Data) throws {
            guard data.count == 208, data.word(0) == 2, data.word(8) == 1, data.word(12) == 32 else {
                throw VPhoneT8110Error("Expected a v2 root hash with 32-byte digests")
            }
            bytes = data.count
            sha256 = data.sha256
            digests = [16, 80, 144].map { offset in data[offset ..< offset + 32].hexString }
        }
    }

    struct TrustCache: Encodable {
        let bytes: Int
        let sha256: String
        let entryCount: Int
        private enum CodingKeys: CodingKey { case bytes, sha256, entryCount }
        let entries: Set<Data>

        init(_ data: Data) throws {
            guard data.count >= 24, data.word(0) == 2,
                  data.count == 24 + Int(data.word(20)) * 24 else {
                throw VPhoneT8110Error("Expected a v2 trust cache with a complete record array")
            }
            bytes = data.count
            sha256 = data.sha256
            entryCount = Int(data.word(20))
            // Compare all 24 bytes of each record, including its flags and type.
            entries = Set(stride(from: 24, to: bytes, by: 24).map { data[$0 ..< $0 + 24] })
            guard entries.count == entryCount else { throw VPhoneT8110Error("Duplicate trust cache entry") }
        }
    }

    init(directory: URL, board: VPhoneD16Board) throws {
        ans = board.storage
        cpuCount = board.cpuTypes.count
        let metadata = try VPhoneAPFSInodeTable.readVolumeMetadata(
            imageAt: directory.appendingPathComponent("Disk.img"), volume: .role(VPhoneAPFSInodeTable.roleSystem))
        guard let gpt = metadata.partition, gpt.sectorBytes == 4096,
              gpt.firstLBA <= gpt.lastLBA, gpt.lastLBA < metadata.imageBytes / gpt.sectorBytes,
              metadata.imageBytes.isMultiple(of: gpt.sectorBytes),
              let snapshots = metadata.snapshotTreeBlock, snapshots.count == VPhoneAPFSSnapshot.blockSize,
              let name = snapshots.withUnsafeBytes({ VPhoneAPFSSnapshot.scan($0).snapshotName }) else {
            throw VPhoneT8110Error("Expected 4 KiB GPT and a System snapshot name in the snapshot metadata root")
        }
        diskBytes = metadata.imageBytes
        partition = gpt
        apfsBlockBytes = metadata.rootTreeBlock.count
        volumes = metadata.volumes
        // XNU synthesizes the APFS volume devices after opening the physical store.
        rootDeviceArgument = "rd=disk0s\(gpt.number)"
        snapshotName = name
        systemTreeSHA256 = metadata.rootTreeBlock.sha256

        func read(_ name: String) throws -> Data {
            try Data(contentsOf: directory.appendingPathComponent(name))
        }
        let firmware = try VPhoneD16Firmware(manifest: read("BuildManifest.plist"))
        func payload(_ component: String) throws -> Data {
            guard let path = firmware.components[component] else { throw VPhoneT8110Error("Missing \(component)") }
            let image = try read(path)
            try firmware.verify(image, component: component)
            return try VPhoneD16Firmware.decoded(image) { Data(buffer: $0) }
        }
        let raw = try read("root_hash.raw")
        let original = try payload("SystemVolume")
        rootHash = try RootHash(raw)
        firmwareSystemVolume = try RootHash(original)
        rootHashMatchesFirmware = raw == original
        snapshotMatchesRootHash = name == "com.apple.os.update-" + rootHash.digests[0].uppercased()
        systemTreeMatchesRootHash = systemTreeSHA256 == rootHash.digests[0]

        allVolumes = try TrustCache(read("all_volumes.trustcache.raw"))
        cryptex = try TrustCache(read("cryptex.trustcache.raw"))
        missingCryptexEntries = cryptex.entries.subtracting(allVolumes.entries).count
        let systemCache = try TrustCache(payload("StaticTrustCache"))
        let systemCryptex = try TrustCache(payload("Cryptex1,SystemTrustCache"))
        let appCryptex = try TrustCache(payload("Cryptex1,AppTrustCache"))
        let expectedCryptex = systemCryptex.entries.union(appCryptex.entries)
        cryptexMatchesFirmwareEntries = cryptex.entries == expectedCryptex
        allVolumesMatchFirmwareEntries = allVolumes.entries == expectedCryptex.union(systemCache.entries)
    }
}

private extension Data {
    func word(_ offset: Int) -> UInt32 {
        withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self)) }
    }
    var sha256: String { Data(SHA256.hash(data: self)).hexString }
    var hexString: String { map { String(format: "%02x", $0) }.joined() }
}
