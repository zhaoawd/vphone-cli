import Foundation
import IcliKit
import VphonedNative

/// Keep icli's foreground decision, including hidden apps and verified Home screens.
/// Only fill in a missing shell identity after a complete, non-focal RunningBoard scan.
public func frontmostApp() -> [String: Any] {
    let raw = IcliLaunch.frontmostApp()
    guard GuestAPI.isUnverifiedShell(raw),
          let rb = raw["runningboard"] as? [String: Any],
          rb["reason"] as? String == "no_focal_app", rb["handle_error"] == nil,
          (rb["focal"] as? [String] ?? []).isEmpty,
          let handles = rb["handles"] as? Int, handles > 0 else { return raw }
    let lock = lockState()
    guard lock["locked"] as? Bool == false, lock["screen_off"] as? Bool == false else { return raw }
    let pid = vp_springboard_pid()
    guard pid > 1 else { return raw }
    var result = raw
    result["verified"] = true
    result["source"] = "runningboard"
    result["pid"] = Int(pid)
    return result
}
