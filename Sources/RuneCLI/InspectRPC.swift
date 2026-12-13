import Foundation
import Rune

struct InspectCompatibility {
    typealias Object = [String: Any]
    typealias Wire = RuneInspectionProtocol
    enum Severity: Equatable { case warning, incompatible }
    let severity: Severity
    let message: String

    static func sameRevision(_ first: String, _ second: String) -> Bool {
        let a = first.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let b = second.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if a.isEmpty || b.isEmpty || a == b { return true }
        guard [a, b].allSatisfy({ (7...40).contains($0.utf8.count) && $0.allSatisfy(\.isHexDigit) }) else { return false }
        return a.hasPrefix(b) || b.hasPrefix(a)
    }

    static func short(_ value: String) -> String {
        if value.isEmpty { return "unknown" }
        return value.count > 10 && value.allSatisfy(\.isHexDigit) ? String(value.prefix(9)) : value
    }

    static func check(_ hello: Object, method: String? = nil) -> Self? {
        if let name = hello["protocol"] as? String, name != Wire.name {
            return Self(severity: .incompatible, message: "unexpected inspect protocol \(name.debugDescription) (client expects \(Wire.name.debugDescription))")
        }
        let server = (hello["runeRev"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let revision = short(server), client = short(Wire.runeRevision)
        let version = CLIJSON.unsigned(hello["version"]).flatMap(UInt32.init(exactly:))
        let minimum = CLIJSON.unsigned(hello["minVersion"]).flatMap(UInt32.init(exactly:)) ?? version
        if let version, let minimum {
            if minimum > Wire.version {
                return Self(severity: .incompatible, message: "inspect protocol mismatch. Server \(revision) requires v\(minimum)…v\(version). Client \(client) supports v\(Wire.minimumVersion)…v\(Wire.version).")
            }
            if version < Wire.minimumVersion {
                return Self(severity: .incompatible, message: "inspect protocol mismatch. Server \(revision) speaks v\(version). Client \(client) requires at least v\(Wire.minimumVersion).")
            }
        }
        if let method, let items = hello["methods"] as? [Any] {
            let names = items.compactMap { $0 as? String }
            if !names.isEmpty && !names.contains(method) {
                return Self(severity: .incompatible, message: "Server \(revision) does not support \(method.debugDescription). Supported methods include \(names.joined(separator: ", ")).")
            }
        }
        if let version, version != Wire.version {
            return Self(severity: .warning, message: "inspect protocol skew. Server \(revision) speaks v\(version) and client \(client) supports v\(Wire.version).")
        }
        if !sameRevision(server, Wire.runeRevision) {
            return Self(severity: .warning, message: "rune inspect revision mismatch. Client \(client) differs from server \(revision).")
        }
        if let package = hello["runeVersion"] as? String, !package.isEmpty, package != Wire.runeVersion {
            return Self(severity: .warning, message: "rune inspect version mismatch. Client v\(Wire.runeVersion) differs from server v\(package).")
        }
        return nil
    }

    static func error(method: String, payload: Object, hello: Object?) throws -> CLIError {
        let code = CLIJSON.number(payload["code"])?.intValue ?? 0
        var message = "\(method) failed (\(code)): \(payload["message"] as? String ?? "unknown error")"
        if let data = payload["data"], !(data is NSNull) { message += " (\(try CLIJSON.encode(data, pretty: false)))" }
        if [-32600, -32601, -32602].contains(code), let hello {
            if let hint = check(hello, method: method) { message += ". " + hint.message }
            else if code == -32601, hello["runeRev"] as? String == nil {
                message += ". The server did not report runeRev. Check that the app and CLI use matching versions."
            }
        }
        return CLIError(CLIJSON.terminal(message))
    }
}

extension InspectCommand {
    static func rpc(_ method: String, _ params: Object = [:]) -> Object {
        ["jsonrpc": "2.0", "id": 1, "method": method, "params": params]
    }

    static func buckets(_ params: Object) -> [[Object]]? {
        if let awaitFrame = params["awaitFrame"], !(awaitFrame is NSNull),
           CLIJSON.number(awaitFrame) != nil || awaitFrame as? Bool != true { return nil }
        if let timeout = params["timeout"], !(timeout is NSNull) {
            guard let value = CLIJSON.number(timeout)?.doubleValue, (0...RuneInspectionProtocol.maxWaitTimeout).contains(value) else {
                return nil
            }
        }
        guard let events = params["events"] as? [Object], events.count > 1 else { return nil }
        var groups: [Double: [Object]] = [:]
        for event in events {
            let time: Double
            if let raw = event["t"], !(raw is NSNull) {
                guard let value = CLIJSON.number(raw)?.doubleValue, (0...86_400).contains(value) else { return nil }
                time = value
            } else { time = 0 }
            groups[time, default: []].append(event)
        }
        guard groups.count > 1 else { return nil }
        return groups.keys.sorted().compactMap { groups[$0] }
    }

    /// Group equal timestamps stably and wait for one presentation per group.
    /// All groups share the request timeout, including transport latency.
    static func forward(_ method: String, params: Object, send: Forward) throws -> Object {
        guard method == "input", let timeline = buckets(params) else { return try send(rpc(method, params)) }
        let started = ProcessInfo.processInfo.systemUptime
        let timeout = CLIJSON.number(params["timeout"])?.doubleValue
        var dispatched: UInt64 = 0
        var response: Object = [:]
        for events in timeline {
            var step: Object = ["events": events, "awaitFrame": true]
            step["window"] = params["window"]
            if let timeout { step["timeout"] = max(0, timeout - (ProcessInfo.processInfo.systemUptime - started)) }
            response = try send(rpc(method, step))
            if response["error"] != nil { return response }
            let result = response["result"] as? Object
            let n = CLIJSON.unsigned(result?["dispatched"]) ?? 0
            dispatched = dispatched > UInt64.max - n ? .max : dispatched + n
        }
        if var result = response["result"] as? Object {
            result["dispatched"] = dispatched
            result["steps"] = timeline.count
            response["result"] = result
        }
        return response
    }

    func execute(stdin: () throws -> Data, forward: Forward, warning: (String) -> Void = { _ in }) throws -> Any {
        let params = try params(stdin: stdin)
        var hello: Object?
        if method != "hello" {
            hello = try forward(Self.rpc("hello"))["result"] as? Object
            if let hello, let report = InspectCompatibility.check(hello, method: method) { warning(report.message) }
        }
        let response = try Self.forward(method, params: params, send: forward)
        if let error = response["error"] as? Object {
            throw try InspectCompatibility.error(method: method, payload: error, hello: hello)
        }
        guard let result = response["result"] else { throw CLIError("invalid JSON-RPC reply, missing both result and error") }
        if method == "hello", let meta = result as? Object, let report = InspectCompatibility.check(meta) {
            warning(report.message)
        }
        return result
    }
}
