import Foundation

/// Read only the public trace fields. Scripts may contain nested event
/// payloads that are deliberately omitted from the static action summary.
public func parseActionScriptJSON(_ raw: String) throws -> [ActionStep] {
    try requirePreview(raw.utf8.count <= PreviewLimits.maxManifestBytes,
                       "script JSON size exceeds maximum \(PreviewLimits.maxManifestBytes)")
    do {
        return try JSONDecoder().decode(ActionScript.self, from: Data(raw.utf8)).actions
    } catch let error as PreviewError {
        throw error
    } catch {
        throw PreviewError.diagnostic("invalid action script JSON: \(error)")
    }
}

private struct ActionScript: Decodable {
    var actions: [ActionStep] = []

    enum Keys: String, CodingKey { case events }

    init(from decoder: Decoder) throws {
        var list: any UnkeyedDecodingContainer
        if let array = try? decoder.unkeyedContainer() {
            list = array
        } else {
            let object = try decoder.container(keyedBy: Keys.self)
            list = try object.nestedUnkeyedContainer(forKey: .events)
        }
        if let count = list.count {
            actions.reserveCapacity(min(count, PreviewLimits.maxActions))
        }
        while !list.isAtEnd {
            let index = list.currentIndex
            try requirePreview(index < PreviewLimits.maxActions, "script exceeds maximum \(PreviewLimits.maxActions) events")
            let fields = try list.decode([String: TraceField].self)
            actions.append(try summarizeEvent(fields, index: index))
        }
    }
}

private struct TraceField: Decodable {
    var text: String?
    var number: Double?
    var isNull: Bool

    init(from decoder: Decoder) throws {
        let value = try decoder.singleValueContainer()
        text = try? value.decode(String.self)
        number = try? value.decode(Double.self)
        isNull = value.decodeNil()
    }
}

private func summarizeEvent(_ obj: [String: TraceField], index: Int) throws -> ActionStep {
    var time = 0.0
    if let raw = obj["t"], !raw.isNull {
        guard let t = raw.number else { throw PreviewError.diagnostic("script event [\(index)] \"t\" must be a number") }
        try requirePreview((0...86_400).contains(t), "script event [\(index)] \"t\" must be in 0...86400 seconds")
        time = t
    }
    let target = ["target", "key", "focus_key", "path", "selector", "window"].lazy.compactMap { obj[$0]?.text }.first
    return ActionStep(index: index, tSecs: time, kind: bound(actionKind(obj)),
                      target: target.map(bound), detail: actionDetail(obj).map(bound))
}

private func actionKind(_ obj: [String: TraceField]) -> String {
    for key in ["type", "kind", "action", "event"] {
        if let text = obj[key]?.text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty { return text }
    }
    let known = [
        "mark", "click", "press", "release", "move", "drag", "scroll", "wheel", "text", "paste", "resize",
        "prefer", "wait", "trigger", "focus_key", "shortcut", "physical", "modifier", "hold", "menu", "power",
        "open_url", "focus",
    ]
    if let key = known.first(where: { obj[$0] != nil }) { return key }
    if obj["key"] != nil || (obj["x"] != nil && obj["y"] != nil) { return "tap" }
    return obj["window"] != nil ? "window" : "tap"
}

private func actionDetail(_ obj: [String: TraceField]) -> String? {
    if let mark = obj["mark"]?.text { return "mark: \(mark)" }
    if let name = obj["name"]?.text { return "key: \(name)" }
    if let chord = (obj["shortcut"] ?? obj["chord"])?.text { return "shortcut: \(chord)" }
    if let text = obj["text"]?.text { return "text: \(String(reflecting: text))" }
    func coordinate(_ key: String) -> String? {
        guard let n = obj[key]?.number, n.isFinite else { return nil }
        return String(format: "%.0f", n)
    }
    if let x = coordinate("x"), let y = coordinate("y") { return "(\(x), \(y))" }
    if let dx = coordinate("dx"), let dy = coordinate("dy") { return "delta (\(dx), \(dy))" }
    if let w = coordinate("w"), let h = coordinate("h") { return "\(w)x\(h)" }
    return obj["detail"]?.text
}

private func bound(_ text: String) -> String {
    guard text.utf8.count > PreviewLimits.maxTextFieldBytes || text.utf8.contains(0) else { return text }
    return boundSlow(text)
}

/// Strip NUL first so a removed byte never displaces a valid scalar at
/// the byte limit. Work is bounded even for large individual event values.
@inline(never)
private func boundSlow(_ raw: String) -> String {
    let limit = PreviewLimits.maxTextFieldBytes
    var cleaned = String()
    cleaned.reserveCapacity(min(raw.utf8.count, limit))
    for value in raw.unicodeScalars where value.value != 0 {
        if value.utf8.count > limit - cleaned.utf8.count { break }
        cleaned.unicodeScalars.append(value)
    }
    return cleaned
}
