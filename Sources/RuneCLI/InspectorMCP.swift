import Foundation
import Rune

/// Stateless protocol translation. The stdio loop separately owns framing
/// and performs an optional compatibility check for the whole session.
struct InspectorMCP {
    typealias Object = [String: Any]
    let client: InspectClient

    static let methods = [
        "rune_windows": "windows", "rune_tree": "tree", "rune_tree_diff": "tree.diff",
        "rune_action": "action", "rune_input": "input", "rune_capture_save": "capture.save",
        "rune_snap": "snap", "rune_wait": "wait", "rune_clock": "clock",
    ]

    static func eventSchema() -> Object {
        let types = [
            "move", "down", "up", "tap", "click", "double-click", "double-tap", "triple-click",
            "secondary-down", "secondary-up", "secondary-click", "drag", "type", "key", "key-up",
            "shortcut", "wheel", "scroll", "fling", "magnify", "rotate", "smart-magnify",
            "pointer-motion", "paste", "ime", "resize", "menu-pick", "menu-cancel", "file-dialog",
            "file-dialog-cancel", "mark",
        ]
        var properties: Object = [
            "type": ["type": "string", "enum": types] as Object,
            "button": ["type": "string", "enum": ["primary", "secondary", "middle", "back", "forward"]] as Object,
            "phase": ["type": "string", "enum": ["began", "moved", "ended"]] as Object,
            "hold": ["type": ["number", "string"]], "paste": ["type": ["string", "object"]],
            "drag_files": ["type": ["string", "object"]], "drop_files": ["type": "object"],
        ]
        for name in ["x", "y", "dx", "dy", "delta", "degrees"] { properties[name] = ["type": "number"] }
        for name in ["t", "dur", "gap", "every"] { properties[name] = ["type": "number", "minimum": 0] as Object }
        for name in ["key", "to", "text", "name", "code", "chord", "mods", "shortcut", "physical", "modifier", "focus_key", "preedit", "commit"] {
            properties[name] = ["type": "string"]
        }
        for name in ["repeat", "shift", "ctrl", "alt", "cmd", "logo", "precise", "notch", "momentum", "down", "focus", "ring"] {
            properties[name] = ["type": "boolean"]
        }
        return ["type": "object", "properties": properties, "additionalProperties": true]
    }

    static func catalog() -> Object {
        let string = ["type": "string"]
        let integer: Object = ["type": "integer", "minimum": 0]
        let allowKeys: Object = ["type": "array", "items": string]
        func tool(_ name: String, _ description: String, _ properties: Object? = nil, required: [String] = []) -> Object {
            var schema: Object = ["type": "object"]
            schema["properties"] = properties
            if !required.isEmpty { schema["required"] = required }
            return ["name": name, "description": description, "inputSchema": schema]
        }
        let events: Object = [
            "type": "array", "items": eventSchema(),
            "description": #"Ordered array of Rune script event objects (up to 4096 expanded events). Supports pointer (move, down, up, tap, click, double-click, triple-click, secondary-down, secondary-up, secondary-click, drag, wheel, scroll, fling, magnify, rotate, smart-magnify, pointer-motion), keyboard/text (type, key, key-up, shortcut, paste, ime), and shorthand keys (shortcut, physical, modifier, hold, paste, focus, focus_key, drag_files, drop_files, prefer, text_scale). Optional "t" (seconds) paces multi-step gestures across frames."#,
        ]
        let input: Object = [
            "window": ["type": "string", "description": "Target window key (defaults to primary window)."],
            "events": events,
            "event": ["type": "object", "description": #"Single script event object (alternative to "events")."#],
            "awaitFrame": ["type": "boolean", "description": "Wait until the next presented frame after dispatching (default: true)."],
            "timeout": ["type": "number", "minimum": 0, "maximum": 300,
                        "description": "Frame-wait timeout in seconds (0..=300, default: 10)."] as Object,
        ]
        let action: Object = [
            "action": string, "window": string, "key": string, "customId": string, "revision": integer,
            "nodeId": ["type": "integer", "minimum": 1] as Object, "awaitFrame": ["type": "boolean"], "timeout": ["type": "number"],
        ]
        let snapRect: Object = ["type": "array", "minItems": 4, "maxItems": 4, "items": ["type": "number"]]
        let tools = [
            tool("rune_windows", "List open windows with their frame count and semantic tree revision.", [:]),
            tool("rune_tree", "Inspect a window's full element tree and record its semantic revision.", ["window": string]),
            tool("rune_tree_diff", "Return a privacy-safe incremental semantic tree delta from sinceRevision.",
                 ["window": string, "sinceRevision": integer, "allowKeys": allowKeys]),
            tool("rune_action", "Dispatch a revision-fenced semantic accessibility action; rejects stale revisions.",
                 action, required: ["revision", "action"]),
            tool("rune_input", #"Inject synthetic pointer, wheel, keyboard, text, IME, modifier, or file-drop script events into a window. When multiple events in "events" carry distinct increasing "t" timestamps and awaitFrame is true, each timestamp step is dispatched across its own presented frame."#, input),
            tool("rune_capture_save", "Save a bounded, privacy-safe observed diagnostic .runecap bundle off the UI thread.",
                 ["path": string, "window": string, "buildId": string, "maxBytes": ["type": "integer"], "allowKeys": allowKeys], required: ["path"]),
            tool("rune_snap", "Capture a window PNG screenshot off the UI thread.",
                 ["path": string, "window": string, "rect": snapRect], required: ["path"]),
            tool("rune_wait", "Wait for a deterministic element/text/idle/frame condition."),
            tool("rune_clock", "Switch or advance a window's virtual frame clock."),
        ]
        return ["tools": tools]
    }

    static func error(_ id: Any, _ code: Int, _ message: String) -> Object {
        ["jsonrpc": "2.0", "id": id, "error": ["code": code, "message": message] as Object]
    }

    static func handle(_ raw: Any, forward: InspectCommand.Forward) -> Object? {
        guard let request = raw as? Object else { return error(NSNull(), -32600, "request must be a JSON object") }
        let method = request["method"] as? String ?? ""
        guard let id = request["id"], !method.hasPrefix("notifications/") else { return nil }
        func result(_ value: Object) -> Object { ["jsonrpc": "2.0", "id": id, "result": value] }
        switch method {
        case "initialize":
            return result(["protocolVersion": "2024-11-05", "capabilities": ["tools": Object()],
                           "serverInfo": ["name": "rune-inspect-mcp", "version": RuneInspectionProtocol.runeVersion]])
        case "ping": return result([:])
        case "tools/list": return result(catalog())
        case "tools/call":
            let params = request["params"] as? Object
            guard let name = params?["name"] as? String else { return error(id, -32602, "tools/call requires string \"name\"") }
            guard let rpc = methods[name] else { return error(id, -32602, "unknown tool \(name.debugDescription)") }
            let rawArgs = params?["arguments"] ?? NSNull()
            guard rawArgs is NSNull || rawArgs is Object else {
                return error(id, -32602, "tools/call \"arguments\" must be a JSON object or null")
            }
            let message: String, isError: Bool
            do {
                let response = try InspectCommand.forward(rpc, params: rawArgs as? Object ?? [:], send: forward)
                let failed = response["error"] != nil
                message = try CLIJSON.encode(response[failed ? "error" : "result"] ?? NSNull())
                isError = failed
            } catch {
                message = error.localizedDescription
                isError = true
            }
            return result(["content": [["type": "text", "text": message]], "isError": isError])
        default: return error(id, -32601, "unsupported MCP method \(method.debugDescription)")
        }
    }

    func run() throws {
        var checked = false
        func reply(_ line: Data) throws {
            if line.allSatisfy({ [9, 10, 13, 32].contains($0) }) { return }
            let request: Any
            do { request = try JSONSerialization.jsonObject(with: line, options: .fragmentsAllowed) }
            catch {
                RuneCLI.writeLine(try CLIJSON.encode(Self.error(NSNull(), -32700, "parse error: \(error.localizedDescription)"), pretty: false))
                return
            }
            if !checked, let method = (request as? Object)?["method"] as? String,
               ["initialize", "tools/call"].contains(method),
               let meta = try? client.call("hello") as? Object {
                checked = true
                if let hint = InspectCompatibility.check(meta) {
                    RuneCLI.writeLine("rune: warning: " + CLIJSON.terminal(hint.message), to: .standardError)
                }
            }
            if let response = Self.handle(request, forward: client.sendRPC) {
                RuneCLI.writeLine(try CLIJSON.encode(response, pretty: false))
            }
        }
        var pending = Data()
        while true {
            let data = FileHandle.standardInput.availableData
            if data.isEmpty { break }
            for chunk in data.split(separator: 10, omittingEmptySubsequences: false).enumerated() {
                if chunk.offset > 0 {
                    try reply(pending)
                    pending.removeAll(keepingCapacity: true)
                }
                guard chunk.element.count <= RuneInspectionProtocol.maxRequestBytes - pending.count else {
                    throw CLIError("MCP request line exceeds 1 MiB")
                }
                pending.append(contentsOf: chunk.element)
            }
        }
        try reply(pending)
    }
}
