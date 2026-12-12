import Foundation

// Run with swift DSCUnmatchedRevert.swift /path/to/vphone-cli. There is deliberately
// no cache file. A request that matches nothing must not read or rewrite the cache.
guard CommandLine.arguments.count == 2 else {
    print("Pass the vphone-cli executable to test")
    exit(2)
}
let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
defer { try? FileManager.default.removeItem(at: directory) }
let url = directory.appendingPathComponent("undo.json")
let record: [String: Any] = [
    "PatchID": "dyld-boot-arm64e_x1_bootstrap", "Chunk": "dyld_shared_cache_arm64e",
    "FileOffset": 16384, "VMA": 0x180004000, "Original": Data(count: 16).base64EncodedString(),
]
let original = try JSONSerialization.data(withJSONObject: ["Records": [record]])
try original.write(to: url)
for flags in [[], ["--dry-run"]] {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: CommandLine.arguments[1])
    process.arguments = ["cfw", "patch-dsc-revert", directory.path, "--undo-log", url.path, "--patch", "missing"] + flags
    try process.run()
    process.waitUntilExit()
    let files = try FileManager.default.contentsOfDirectory(atPath: directory.path)
    let unchanged = try Data(contentsOf: url) == original
    guard process.terminationStatus == 0, files == [url.lastPathComponent], unchanged else {
        throw CocoaError(.fileReadCorruptFile, userInfo: [NSLocalizedDescriptionKey: "Unmatched revert failed or changed the undo log"])
    }
}
print("Unmatched revert and dry run left the log untouched without opening a cache")
