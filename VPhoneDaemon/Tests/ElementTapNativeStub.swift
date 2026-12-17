import Foundation
import IcliKit

public func vp_display_layout_for_application(_ bundle: String) -> [String: Any] {
    let (w, h) = TestIcli.primary
    let sideways = [90, 270].contains(TestIcli.degrees)
    let rawOrientation = [0: 1, 180: 2, 270: 3, 90: 4][TestIcli.degrees] ?? 1
    let bounds: [String: Any] = ["x": 0.0, "y": 0.0, "width": sideways ? h : w, "height": sideways ? w : h]
    let reference: [String: Any] = ["x": 0.0, "y": 0.0, "width": w, "height": h]
    return [
        "available": true,
        "geometry_available": true,
        "monitors": [[
            "available": true,
            "geometry_available": true,
            "monitor_source": "default_main",
            "display_id": 1,
            "bounds": bounds,
            "reference_bounds": reference,
            "point_scale": 3.0,
            "interface_orientation": rawOrientation,
            "elements_available": true,
            "elements_truncated": false,
            "application_scenes": [[
                "bundle_id": bundle,
                "identifier": "test-scene",
                "frame": bounds,
                "reference_frame": reference,
            ]],
        ]],
    ]
}

public func vp_element_tap_display() -> [String: Any] {
    var report = TestIcli.display
    if report["dual_display"] as? Bool == true, report["display_id"] == nil {
        report["display_id"] = report["name"] as? String == "inner" ? 7 : 1
    }
    return report
}

public func vp_element_tap_application_frame(_ pid: Int32) -> [String: Any] {
    precondition(pid == 123 || pid == Int32(TestIcli.springboardPID))
    let sideways = [90, 270].contains(TestIcli.degrees)
    let width = TestIcli.display["width"] as? Double ?? 466
    let height = TestIcli.display["height"] as? Double ?? 678
    let result = TestIcli.appFrame ?? ["x": 0.0, "y": 0.0,
        "width": sideways ? height : width, "height": sideways ? width : height]
    TestIcli.afterFrameRead?()
    return result
}

public func vp_element_tap_in_context(_ pid: Int32, _ element: [String: Any]) -> [String: Any] {
    precondition(pid == 123 || pid == Int32(TestIcli.springboardPID))
    if TestIcli.failInjection { return ["error": "context tap failed"] }
    TestIcli.injected.append((element["x"] as! Double, element["y"] as! Double))
    return ["tapped": true]
}

public func vp_springboard_pid() -> Int32 { Int32(TestIcli.springboardPID) }

public func vp_ax_display_element_at(_ pid: Int32, _ displayID: UInt32, _ x: Double, _ y: Double,
                                     _ width: Double, _ height: Double, _ degrees: Int32, _ fixedSpace: Bool) -> [String: Any] {
    TestIcli.afterQuery?()
    return ["source": "ax", "pid": Int(pid), "element": TestIcli.elements.first ?? [:],
            "x": x, "y": y, "test_display_id": Int(displayID), "test_fixed_space": fixedSpace]
}

public func vp_ax_elements_json(_ pid: Int32, _ maxElements: Int32) -> UnsafeMutablePointer<CChar>? {
    TestIcli.afterQuery?()
    let dict: [String: Any] = [
        "pid": Int(pid),
        "elements": TestIcli.elements,
        "count": TestIcli.elements.count,
        "truncated": TestIcli.truncated,
        "source": "ax"
    ]
    guard let data = try? JSONSerialization.data(withJSONObject: dict),
          let json = String(data: data, encoding: .utf8)
    else { return nil }
    return strdup(json)
}

public func vp_ax_element_at_json(_ pid: Int32, _ x: Double, _ y: Double) -> UnsafeMutablePointer<CChar>? {
    let dict: [String: Any] = [
        "source": "ax",
        "pid": Int(pid),
        "element": TestIcli.elements.first ?? [:],
        "x": x,
        "y": y
    ]
    guard let data = try? JSONSerialization.data(withJSONObject: dict),
          let json = String(data: data, encoding: .utf8)
    else { return nil }
    return strdup(json)
}

public func vp_icli_ax_elements(_ pid: Int32, _ maxElements: Int32) -> String? {
    TestIcli.afterQuery?()
    let dict: [String: Any] = [
        "pid": Int(pid),
        "elements": TestIcli.elements,
        "count": TestIcli.elements.count,
        "truncated": TestIcli.truncated,
        "source": "ax",
    ]
    guard let data = try? JSONSerialization.data(withJSONObject: dict) else { return nil }
    return String(data: data, encoding: .utf8)
}

public func vp_icli_ax_element_at(_ pid: Int32, _ x: Double, _ y: Double) -> String? {
    let dict: [String: Any] = [
        "source": "ax",
        "pid": Int(pid),
        "element": TestIcli.elements.first ?? [:],
        "x": x,
        "y": y,
    ]
    guard let data = try? JSONSerialization.data(withJSONObject: dict) else { return nil }
    return String(data: data, encoding: .utf8)
}

public func vp_ax_element(_ pid: Int32, _ selector: [String: Any], _ operation: [String: Any]) -> [AnyHashable: Any]? {
    nil
}

public func vp_ax_system_alert(_ foregroundPID: Int32, _ action: String, _ button: String?) -> [AnyHashable: Any]? {
    ["present": false, "pid": 0, "owner_bundle_id": "", "title": "", "message": "", "buttons": [], "tapped": false]
}
