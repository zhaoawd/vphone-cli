import Foundation
import IcliKit

enum GuestAPI {}

@main
enum AutoLockTests {
    static func main() throws {
        var checks = 0, failures = 0
        func expect(_ condition: Bool, _ label: String) {
            checks += 1
            if !condition { failures += 1; print("FAIL: \(label)") }
        }

        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let userPlist = tmpDir.appendingPathComponent("UserSettings.plist").path
        let effectivePlist = tmpDir.appendingPathComponent("EffectiveUserSettings.plist").path
        let sentinel = Data("profiled owns this file".utf8)
        try sentinel.write(to: URL(fileURLWithPath: userPlist))
        GuestLockScreenIdle.settingsPath = effectivePlist

        var submitted: [Int] = []
        let applyEffective: (Int) throws -> Void = { target in
            submitted.append(target)
            let data = try PropertyListSerialization.data(
                fromPropertyList: ["restrictedValue": ["maxInactivity": ["value": target]]],
                format: .binary, options: 0
            )
            try data.write(to: URL(fileURLWithPath: effectivePlist), options: .atomic)
        }
        GuestLockScreenIdle.submitAutoLock = applyEffective

        // Initially absent
        let desc0 = GuestLockScreenIdle.describe()
        expect(desc0["auto_lock_seconds"] is NSNull, "initial auto_lock_seconds is null")
        expect(desc0["never"] as? Bool == false, "initial never is false")

        // Set to 1800 seconds
        let res1800 = try GuestLockScreenIdle.setAutoLockSeconds(1800)
        expect(res1800["auto_lock_seconds"] as? Int == 1800, "res1800 auto_lock_seconds is 1800")
        expect(res1800["never"] as? Bool == false, "res1800 never is false")
        expect(res1800["requested_auto_lock_seconds"] as? Int == 1800, "res1800 requested is 1800")

        let desc1800 = GuestLockScreenIdle.describe()
        expect(desc1800["auto_lock_seconds"] as? Int == 1800, "describe auto_lock_seconds is 1800")

        // Set to Never (0 seconds)
        let resNever = try GuestLockScreenIdle.setAutoLockSeconds(0)
        expect(resNever["never"] as? Bool == true, "resNever never is true")
        expect(resNever["auto_lock_seconds"] as? Int == Int(Int32.max), "resNever value is Int32.max")

        let descNever = GuestLockScreenIdle.describe()
        expect(descNever["never"] as? Bool == true, "describe never is true")

        // Set to 60 seconds (clamping removal test)
        let res60 = try GuestLockScreenIdle.setAutoLockSeconds(60)
        expect(res60["auto_lock_seconds"] as? Int == 60, "res60 auto_lock_seconds is 60")
        expect(res60["never"] as? Bool == false, "res60 never is false")

        // Invalid negative value throws
        var threwNegative = false
        do {
            _ = try GuestLockScreenIdle.setAutoLockSeconds(-1)
        } catch {
            threwNegative = true
        }
        expect(threwNegative, "negative seconds throws")

        expect(submitted == [1800, Int(Int32.max), 60], "submit the normalized value exactly once per valid call")
        let lastEffective = try Data(contentsOf: URL(fileURLWithPath: effectivePlist))
        GuestLockScreenIdle.submitAutoLock = { _ in }
        do {
            _ = try GuestLockScreenIdle.setAutoLockSeconds(300)
            expect(false, "an ignored change must fail")
        } catch IcliError.failed(let message) {
            expect(message.contains("did not apply"), "readback detects an ignored request")
        }
        expect(try Data(contentsOf: URL(fileURLWithPath: effectivePlist)) == lastEffective, "no direct effective settings write")
        GuestLockScreenIdle.submitAutoLock = { _ in throw IcliError.unavailable("fixture") }
        do {
            _ = try GuestLockScreenIdle.setAutoLockSeconds(60)
            expect(false, "propagate service failure even if the previous value matches")
        } catch IcliError.unavailable(let message) {
            expect(message == "fixture", "preserve service failure")
        }
        expect(try Data(contentsOf: URL(fileURLWithPath: userPlist)) == sentinel, "daemon leaves profiled user settings untouched")
        GuestLockScreenIdle.submitAutoLock = applyEffective

        // Exercise the same request handler that executeDevice calls.
        let neverRequest = try GuestAPI.setAutoLock(["never": true])
        expect(neverRequest["never"] as? Bool == true, "never:true request")
        let zeroRequest = try GuestAPI.setAutoLock(["seconds": 0])
        expect(zeroRequest["auto_lock_seconds"] as? Int == Int(Int32.max), "seconds:0 request")
        let secondsRequest = try GuestAPI.setAutoLock(["seconds": 1800])
        expect(secondsRequest["auto_lock_seconds"] as? Int == 1800, "seconds:1800 request")
        let beforeInvalidUser = try Data(contentsOf: URL(fileURLWithPath: userPlist))
        let beforeInvalidEffective = try Data(contentsOf: URL(fileURLWithPath: effectivePlist))
        let invalidRequests: [[String: Any]] = [
            [:], ["never": false], ["never": 1], ["never": "true"],
            ["seconds": true], ["seconds": 1.5], ["seconds": "60"],
            ["seconds": -1], ["seconds": Int64(Int32.max) + 1],
            ["seconds": NSNull(), "never": true],
        ]
        let submissionsBeforeInvalid = submitted
        for params in invalidRequests {
            var rejected = false
            do { _ = try GuestAPI.setAutoLock(params) }
            catch GuestAPIError.invalidRequest { rejected = true }
            catch { }
            expect(rejected, "invalid request rejected as invalidRequest: \(params)")
            expect(try Data(contentsOf: URL(fileURLWithPath: userPlist)) == beforeInvalidUser
                && Data(contentsOf: URL(fileURLWithPath: effectivePlist)) == beforeInvalidEffective,
                   "invalid request leaves both files unchanged")
        }

        expect(submitted == submissionsBeforeInvalid, "invalid RPC requests never reach profiled")

        // Exercise the actual method declaration and admission before the
        // production setter: an undeclared `never` would otherwise be lost.
        let area = GuestMethodArea.make(DeviceMethod.self) { method, params in
            precondition(method == .displayAutoLockSet)
            return try GuestAPI.setAutoLock(params)
        }
        let throughDispatch = try GuestMethodArea.dispatch([area], method: "display.auto_lock.set", params: ["never": true])
        expect(throughDispatch["never"] as? Bool == true, "never survives declared admission and reaches setter")
        let catalog = GuestMethodArea.catalog([area])["methods"] as! [[String: Any]]
        let setter = catalog.first { $0["name"] as? String == "display.auto_lock.set" }!
        let fields = setter["params"] as! [[String: Any]]
        expect(fields.contains { $0["name"] as? String == "never" && $0["type"] as? String == "boolean" }, "never is discoverable")
        expect(fields.first { $0["name"] as? String == "seconds" }?["required"] as? Bool == false, "seconds is optional when never is used")

        print("auto-lock tests: \(checks) checks, \(failures) failures")
        exit(failures == 0 ? 0 : 1)
    }
}
