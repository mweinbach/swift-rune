#if !os(WASI)
import Foundation

/// Protocol validation happens on the connection worker. A malformed
/// notification is silent, but an invalid JSON-RPC envelope receives an
/// error even when no recognizable id is available.
enum InspectionParseResult: Sendable {
    case ignored
    case reply(Data)
    case request(InspectionRequest)

    static func parse(_ line: Data) -> Self {
        guard !line.allSatisfy({ [9, 10, 13, 32].contains($0) }) else { return .ignored }
        var id: InspectionID?
        func failure(_ code: InspectionErrorCode, _ message: String) -> Self {
            if id == nil && code != .invalidRequest && code != .parse { return .ignored }
            return .reply(InspectionWire.failure(id: id ?? .null, code: code, message: message))
        }
        guard line.count <= RuneInspectionProtocol.maxRequestBytes else {
            return failure(.invalidRequest, "request exceeds \(RuneInspectionProtocol.maxRequestBytes) bytes")
        }
        guard String(data: line, encoding: .utf8) != nil else { return failure(.parse, "parse error: invalid UTF-8") }
        let raw: Any
        do { raw = try JSONSerialization.jsonObject(with: line, options: .fragmentsAllowed) }
        catch { return failure(.parse, "parse error: \(error.localizedDescription)") }
        guard let object = raw as? InspectionObject else {
            return failure(.invalidRequest, raw is [Any] ? "batch requests are not supported" : "request must be a JSON object")
        }
        do {
            if let rawID = object["id"] { id = try InspectionID(rawID) }
            guard object["jsonrpc"] as? String == "2.0" else {
                return failure(.invalidRequest, "request \"jsonrpc\" must be \"2.0\"")
            }
            guard let name = object["method"] as? String else {
                return failure(.invalidRequest, "request \"method\" must be a string")
            }
            let rawParams = object["params"] ?? NSNull()
            guard rawParams is NSNull || rawParams is InspectionObject else {
                return failure(.invalidParams, "request \"params\" must be a JSON object")
            }
            let params = InspectionParameters(name: name, fields: rawParams as? InspectionObject ?? [:])
            return .request(try params.request(id: id))
        } catch let error as InspectionFailure {
            return failure(error.code, error.message)
        } catch {
            return failure(.invalidParams, error.localizedDescription)
        }
    }
}

struct InspectionParameters {
    typealias Contract = RuneInspectionProtocol
    let name: String
    let fields: InspectionObject

    subscript(_ key: String) -> Any? {
        guard let value = fields[key], !(value is NSNull) else { return nil }
        return value
    }

    func string(_ key: String, rejectNUL: Bool = false) throws -> String? {
        guard let value = self[key] else { return nil }
        guard let value = value as? String, !value.isEmpty, !rejectNUL || !value.utf8.contains(0) else {
            let prefix = key == "window" ? "" : "\(name) "
            throw InspectionFailure("\(prefix)\"\(key)\" must be a non-empty string")
        }
        return value
    }

    func bool(_ key: String) throws -> Bool? {
        guard let value = self[key] else { return nil }
        guard HeadlessRunner.isJSONBool(value), let bool = value as? Bool else {
            throw InspectionFailure("\"\(key)\" must be a boolean")
        }
        return bool
    }

    func number(_ raw: Any?) -> Double? {
        guard let raw, !HeadlessRunner.isJSONBool(raw), let number = raw as? NSNumber, number.doubleValue.isFinite else {
            return nil
        }
        return number.doubleValue
    }

    func number(_ key: String, range: ClosedRange<Double>, default fallback: Double? = nil) throws -> Double? {
        guard self[key] != nil else { return fallback }
        guard let value = number(self[key]), range.contains(value) else {
            throw InspectionFailure("\(name) \"\(key)\" must be a finite number between \(range.lowerBound) and \(range.upperBound)")
        }
        return value
    }

    func unsigned(_ key: String, range: ClosedRange<UInt64> = 0...UInt64.max) throws -> UInt64? {
        guard let raw = self[key] else { return nil }
        guard !HeadlessRunner.isJSONBool(raw), let number = raw as? NSNumber,
              let value = UInt64(number.stringValue), range.contains(value) else {
            let description = range == 0...UInt64.max
                ? "a non-negative integer" : "an integer in \(range.lowerBound)...\(range.upperBound)"
            throw InspectionFailure("\(name) \"\(key)\" must be \(description)")
        }
        return value
    }

    func allowKeys() throws -> [String] {
        guard let value = self["allowKeys"] else { return [] }
        guard let raw = value as? [Any] else {
            throw InspectionFailure("\"allowKeys\" must be an array of non-empty strings")
        }
        guard raw.count <= Contract.maxAllowKeys else {
            throw InspectionFailure("\"allowKeys\" length \(raw.count) exceeds limit of \(Contract.maxAllowKeys)")
        }
        guard let keys = value as? [String], keys.allSatisfy({ !$0.isEmpty && !$0.utf8.contains(0) }) else {
            throw InspectionFailure("\"allowKeys\" entries must be non-empty strings without NUL bytes")
        }
        return keys
    }

    func request(id: InspectionID?) throws -> InspectionRequest {
        guard Contract.methods.contains(name) else {
            throw InspectionFailure("unknown method \(name.debugDescription), supported methods are \(Contract.methods.joined(separator: ", "))",
                                    code: .methodNotFound)
        }
        let window = try ["hello", "windows", "quit"].contains(name) ? nil : string("window")
        let drivesFrame = ["input", "action", "clock", "window.resize", "window.appearance"].contains(name)
        let awaitFrame = try drivesFrame ? bool("awaitFrame") ?? true : false
        var timeout = Contract.defaultWaitTimeout
        if drivesFrame || name == "wait" {
            timeout = try number("timeout", range: 0...Contract.maxWaitTimeout) ?? timeout
        }
        return InspectionRequest(id: id, window: window, method: try method(), awaitFrame: awaitFrame, timeout: timeout)
    }

    private func method() throws -> InspectionMethod {
        switch name {
        case "hello": return .hello
        case "windows": return .windows
        case "tree": return .tree
        case "tree.diff": return .treeDiff(since: try unsigned("sinceRevision"), allowKeys: try allowKeys())
        case "find": return .find(try find())
        case "action": return .action(try action())
        case "capture.save":
            let budget = UInt64(Runecap.minBytes)...UInt64(Runecap.maxDecodeBytes)
            return .captureSave(path: try output(extensions: ["runecap"]),
                                maxBytes: try unsigned("maxBytes", range: budget).map(Int.init) ?? Runecap.defaultMaxBytes,
                                allowKeys: try allowKeys(), buildID: try string("buildId", rejectNUL: true))
        case "snap": return .snap(path: try output(extensions: ["png"]), rect: try rect())
        case "input": return try input()
        case "wait":
            let condition = try InspectionWait(key: string("key"), text: string("text"), idle: bool("idle") ?? false,
                                               frame: unsigned("frame"))
            guard condition.key != nil || condition.text != nil || condition.idle || condition.frame != nil else {
                throw InspectionFailure("wait requires at least one condition: \"key\", \"text\", \"idle\": true, or \"frame\"")
            }
            return .wait(condition)
        case "clock":
            let mode = try string("mode")
            let selected = mode.flatMap(InspectionClockMode.init(rawValue:))
            guard mode == nil || selected != nil else { throw InspectionFailure("clock \"mode\" must be \"wall\" or \"virtual\"") }
            let advance = try number("advance", range: 0...Contract.maxClockAdvance)
            guard selected != .wall || advance == nil else {
                throw InspectionFailure("clock cannot combine \"mode\": \"wall\" with \"advance\"")
            }
            return .clock(mode: selected, advance: advance)
        case "window.resize":
            guard let width = try number("width", range: 1...16_384),
                  let height = try number("height", range: 1...16_384) else {
                throw InspectionFailure("window.resize requires \"width\" and \"height\"")
            }
            return .resize(width: Float(width), height: Float(height))
        case "window.appearance": return .appearance(try appearance())
        case "window.foreground": return .foreground(confirm: try bool("confirm") ?? false)
        case "record.start": return .recordStart(try recordStart())
        case "record.stop": return .recordStop
        case "quit": return .quit(confirm: try bool("confirm") ?? false)
        default: throw InspectionFailure("unknown method \(name.debugDescription)", code: .methodNotFound)
        }
    }

    private func find() throws -> InspectionQuery {
        let query = try InspectionQuery(
            role: string("role"), key: string("key"), testID: string("testId"),
            label: string("label"), text: string("text"), within: string("within"),
            nth: unsigned("nth"), limit: Int(unsigned("limit", range: 1...100) ?? 20))
        guard [query.role, query.key, query.testID, query.label, query.text].contains(where: { $0 != nil }) else {
            throw InspectionFailure("find requires at least one selector: \"role\", \"key\", \"testId\", \"label\", or \"text\"")
        }
        return query
    }

    private func action() throws -> InspectionAction {
        guard let revision = try unsigned("revision") else {
            throw InspectionFailure("action requires a non-negative integer \"revision\"")
        }
        let target: InspectionAction.Target
        switch try (unsigned("nodeId", range: 1...UInt64(UInt32.max)), string("key")) {
        case (.some(let id), nil): target = .nodeID(UInt32(id))
        case (nil, .some(let key)): target = .key(key)
        default: throw InspectionFailure("action requires exactly one of \"nodeId\" or \"key\"")
        }
        guard let action = try string("action"), let kind = InspectionAction.Kind(rawValue: action) else {
            throw InspectionFailure("expected an action from \(Contract.actions.joined(separator: ", "))")
        }
        let customID = try string("customId")
        guard kind != .custom || customID != nil else {
            throw InspectionFailure("action \"custom\" requires a non-empty string \"customId\"")
        }
        return .init(revision: revision, target: target, kind: kind, customID: customID)
    }

    private func input() throws -> InspectionMethod {
        let paced = try bool("paced") ?? false
        let events: [InspectionObject]
        if let raw = fields["events"] {
            guard let list = raw as? [InspectionObject] else {
                throw InspectionFailure("input \"events\" must be an array of script event objects")
            }
            events = list
        } else if let raw = fields["event"] {
            guard let item = raw as? InspectionObject else { throw InspectionFailure("input \"event\" must be a script event object") }
            events = [item]
        } else {
            let item = fields.filter { !["window", "awaitFrame", "paced", "timeout"].contains($0.key) }
            guard !item.isEmpty else { throw InspectionFailure("input requires a script event object, \"event\", or \"events\"") }
            events = [item]
        }
        let expanded = try HeadlessRunner.parseScript(items: events, maxEvents: Contract.maxInputEvents, allowFileIO: false)
        if paced, let first = expanded.first, let last = expanded.last {
            let span = max(last.t - first.t, 0)
            guard span.isFinite && span <= Contract.maxPacedInputSpan else {
                throw InspectionFailure("paced input span \(span)s exceeds the \(Contract.maxPacedInputSpan)s limit")
            }
        }
        return .input(events: expanded, paced: paced)
    }

    private func appearance() throws -> InspectionAppearance {
        let scheme = try string("scheme")
        let parsed = scheme.flatMap(InspectionAppearance.Scheme.init(rawValue:))
        guard scheme == nil || parsed != nil else {
            throw InspectionFailure("window.appearance \"scheme\" must be \"light\", \"dark\", or \"system\"")
        }
        let patch = try InspectionAppearance(
            scheme: parsed, reduceMotion: bool("reduceMotion"), reduceTransparency: bool("reduceTransparency"),
            increaseContrast: bool("increaseContrast"), textScale: number("textScale", range: 0.25...5).map(Float.init))
        guard patch.scheme != nil || patch.textScale != nil || patch.reduceMotion != nil ||
                patch.reduceTransparency != nil || patch.increaseContrast != nil else {
            throw InspectionFailure("window.appearance requires a scheme, accessibility preference or textScale")
        }
        return patch
    }

    private func rect() throws -> InspectionRect? {
        guard let raw = self["rect"] else { return nil }
        guard let values = raw as? [Any], values.count == 4 else {
            throw InspectionFailure("snap \"rect\" must be an array of 4 finite numbers [x, y, width, height]")
        }
        let rect = values.compactMap { number($0).map(Float.init) }
        guard rect.count == 4, rect.allSatisfy(\.isFinite) else {
            throw InspectionFailure("snap \"rect\" must contain 4 finite numbers [x, y, width, height]")
        }
        guard rect[2] > 0, rect[3] > 0 else { throw InspectionFailure("snap \"rect\" width and height must be positive") }
        return .init(x: rect[0], y: rect[1], width: rect[2], height: rect[3])
    }

    private func output(extensions: [String]) throws -> String {
        guard let path = try string("path") else { throw InspectionFailure("\(name) requires a non-empty string \"path\"") }
        try InspectionOutput.validate(path, method: name, extensions: extensions)
        return path
    }

    private func recordStart() throws -> InspectionRecordConfig {
        typealias Format = InspectionRecordConfig.Format
        let path = try output(extensions: Format.allCases.map(\.rawValue))
        guard let format = Format(rawValue: (path as NSString).pathExtension.lowercased()) else {
            throw InspectionFailure("unsupported recording format")
        }
        let fps = try number("fps", range: 1...60) ?? 30
        let duration = try number("maxDuration", range: 0.1...300) ?? 60
        let frames = try unsigned("maxFrames", range: 1...18_000) ?? min(18_000, UInt64(ceil(duration * fps)))
        return try .init(path: path, format: format, fps: fps, maxDuration: duration, maxFrames: frames,
                         maxBytes: unsigned("maxBytes", range: 65_536...536_870_912) ?? 134_217_728,
                         seekable: bool("seekable") ?? false)
    }
}
#endif
