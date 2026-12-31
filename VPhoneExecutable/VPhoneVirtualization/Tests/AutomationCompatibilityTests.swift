import Foundation

/// Check the shared client-facing RPC declarations independently of the
/// source-to-catalog checks in VPhoneDaemon/Tests/run-methods-tests.sh.
@main
enum VPhoneAutomationCompatibilityTests {
    struct Failure: Error, CustomStringConvertible {
        let description: String
        init(_ message: String) { description = message }
    }

    // Keep this contract independent of either checkout. "!" marks required
    // inputs and "?" marks results that can be absent on individual replies.
    // Hidden results and the contents of nested objects are outside this test.
    static let selector = "text:string,identifier:string,role:string,match:string,index:integer,path:array"
    static let shared: [String: (params: String, result: String)] = [
        "accessibility.tree": (
            "nested:boolean,max_elements:integer,visible_only:boolean,clickable_only:boolean,limit:integer,max_depth:integer,timeout_ms:integer",
            "action_eligible:boolean?,count:integer,elapsed_ms:number?,elements:array?,filtering_applied:boolean?,foreground_after:object?,"
                + "foreground_before:object?,format:string?,limits:object?,native_exception:string?,parent_checks:object?,pid:integer?,"
                + "queries:integer?,readiness:object?,relationship_source:string?,roots:array?,runtime:object?,source:string?,status:string?,"
                + "switches_after_restore:object?,switches_before:object?,symbols:object?,truncated:boolean?,truncation_reasons:array?"
        ),
        "apps.foreground": ("-", "bundle_id:string,name:string,pid:integer,source:string,verified:boolean"),
        "clipboard.get": ("-", "change_count:integer,has_image:boolean,has_text:boolean,image:object?,items:integer,method:string,text:string,types:array"),
        "display.capture_active": (
            "sample_only:boolean",
            "attribution_limit:string?,available:boolean,base64:string?,capture_content_verified:boolean?,color_profile_verified:boolean?,"
                + "color_space:string?,format:string?,height:integer?,identity_binding:string?,orientation_mapping_verified:boolean?,"
                + "pixel_format:string?,png_bitmap:string?,reason:string?,render_finished_uptime:number?,render_started_uptime:number?,"
                + "renderer:string?,renderer_status:string?,resized:boolean?,rotation_applied:integer?,row_bytes:integer?,source:object?,"
                + "source_after:object?,source_attempts:integer?,state:string?,surface_bytes:integer?,width:integer?"
        ),
        "display.metrics": ("-", "available:boolean,bounds:object?,display_id:integer?,point_scale:number?,reason:string,reference_bounds:object?,source:string"),
        "input.key": ("name:string!", "dispatched:boolean,key:string"),
        "input.paste": ("text:string!", "method:string,sent:integer"),
        "input.tap": ("x:number!,y:number!", "x:number,y:number"),
        "input.type": ("text:string!,delay_ms:number", "method:string,sent:integer"),
        "ui.element.attributes": (selector, "enabled:boolean,focused:boolean,frame:object,identifier:string,label:string,path:array,pid:integer,role:string,value:string"),
        "ui.element.focus": (selector, "focused:boolean,label:string,pid:integer,role:string"),
        "ui.element_at": ("x:number!,y:number!", "element:object?,foreground_pid:integer?,owner_bundle_id:string?,owner_relation:string?,pid:integer?,source:string?,x:number?,y:number?"),
    ]

    static func fields(_ cell: String, _ method: String) throws -> [String: String] {
        if cell == "-" { return [:] }
        var fields: [String: String] = [:]
        for field in cell.split(separator: ",", omittingEmptySubsequences: false) {
            let parts = field.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
            guard parts.count == 2, !parts[0].isEmpty, !parts[1].isEmpty, fields[String(parts[0])] == nil else {
                throw Failure("\(method): invalid or duplicate field \(field)")
            }
            // The open-object marker concerns nested keys only.
            let type = parts[1]
            fields[String(parts[0])] = String(type.hasSuffix("*") ? type.dropLast() : type)
        }
        return fields
    }

    static func check(_ catalog: String) throws -> Bool {
        var seen: Set<String> = []
        var observation = false
        for line in catalog.split(whereSeparator: \.isNewline) {
            let columns = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            let method = columns[0]
            guard let expected = shared[method] else { continue }
            guard columns.count == 6, seen.insert(method).inserted else { throw Failure("\(method): invalid or duplicate row") }
            guard columns[1] == "never" else { throw Failure("\(method): changed force policy") }
            let params = try fields(columns[2], method)
            let result = try fields(columns[4], method)
            let inputs = try fields(expected.params, method)
            for (name, type) in inputs {
                guard params[name] == type || (type.hasSuffix("!") && params[name] == String(type.dropLast())) else {
                    throw Failure("\(method): expected parameter \(name):\(type), got \(params[name] ?? "missing")")
                }
            }
            for (name, type) in params where type.hasSuffix("!") && inputs[name] == nil {
                throw Failure("\(method): new required parameter \(name)")
            }
            for (name, type) in try fields(expected.result, method) {
                guard result[name] == type || (type.hasSuffix("?") && result[name] == String(type.dropLast())) else {
                    throw Failure("\(method): expected result \(name):\(type), got \(result[name] ?? "missing")")
                }
            }
            if method == "ui.element.attributes", params["observation"] != nil || result["observation"] != nil {
                guard params["observation"] == "boolean", result["observation"] == "object?" else {
                    throw Failure("\(method): expected optional observation input and result together")
                }
                observation = true
            }
        }
        let missing = Set(shared.keys).subtracting(seen)
        guard missing.isEmpty else { throw Failure("missing methods: \(missing.sorted().joined(separator: ", "))") }
        return observation
    }

    static func selfTest() throws {
        let legacy = shared.map { "\($0.key)\tnever\t\($0.value.params)\t-\t\($0.value.result)\tread" }.joined(separator: "\n")
        let extended = legacy
            .replacingOccurrences(of: "\(selector)\t-\tenabled:", with: "\(selector),observation:boolean\t-\tobservation:object?*,enabled:")
            .replacingOccurrences(of: "x:number!,y:number!", with: "y:number!,x:number!,extra:string")
            .replacingOccurrences(of: "name:string!", with: "name:string")
            .replacingOccurrences(of: "base64:string?", with: "base64:string")
            .replacingOccurrences(of: "key:string", with: "key:string,extra:string?")
        guard try !check(legacy), try check(extended) else { throw Failure("observation detection failed") }
        for (from, to, reason) in [
            ("apps.foreground", "apps.other", "missing methods"),
            ("apps.foreground\tnever", "apps.foreground\talways", "changed force policy"),
            (",delay_ms:number", "", "expected parameter"),
            ("delay_ms:number", "delay_ms:number!", "expected parameter"),
            ("delay_ms:number", "delay_ms:string", "expected parameter"),
            ("apps.foreground\tnever\t-", "apps.foreground\tnever\textra:string!", "new required parameter"),
            ("dispatched:boolean", "dispatched:boolean?", "expected result"),
            ("base64:string,", "", "expected result"),
            ("point_scale:number?", "point_scale:string?", "expected result"),
            ("observation:object?*,", "", "expected optional observation"),
            (",observation:boolean", "", "expected optional observation"),
            ("observation:boolean", "observation:string", "expected optional observation"),
        ] {
            do { _ = try check(extended.replacingOccurrences(of: from, with: to)) }
            catch let error as Failure where error.description.contains(reason) { continue }
            throw Failure("missed incompatible change \(from) -> \(to)")
        }
    }

    static func main() {
        var target = "catalog self-test"
        do {
            try selfTest()
            for path in CommandLine.arguments.dropFirst() {
                target = path
                let observation = try check(String(contentsOfFile: path, encoding: .utf8))
                print("PASS \(path): \(shared.count) shared methods, observation \(observation ? "declared" : "absent") (catalog only, no device validation)")
            }
        } catch {
            FileHandle.standardError.write(Data("FAIL \(target): \(error)\n".utf8))
            exit(1)
        }
    }
}
