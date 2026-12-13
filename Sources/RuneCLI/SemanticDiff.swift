import Foundation
import Rune

struct SemanticDiff: Equatable {
    var expectedRevision: UInt64
    var actualRevision: UInt64
    var kind: String
    var captureID: UInt64
    var staticName: String?
    var changedFields: [String]

    var detail: String {
        switch kind {
        case "removed": "capture node #\(captureID) present in expected snapshot is missing"
        case "added": "unexpected capture node #\(captureID) added"
        default: "capture node #\(captureID) changed fields: \(changedFields.joined(separator: ", "))"
        }
    }

    var json: [String: Any] {
        ["expectedRevision": expectedRevision, "actualRevision": actualRevision,
         "kind": kind, "captureId": captureID, "staticName": CLIJSON.optional(staticName),
         "changedFields": changedFields, "detail": detail]
    }

    static func compare(_ expected: Runecap.SemanticSnapshot, _ actual: Runecap.SemanticSnapshot) -> Self? {
        var left = expected
        var right = actual
        left.nodes.sort { $0.id < $1.id }
        right.nodes.sort { $0.id < $1.id }
        guard let diff = left.firstDivergence(from: right) else { return nil }
        return Self(expectedRevision: diff.expectedRevision, actualRevision: diff.actualRevision,
                    kind: diff.kind, captureID: UInt64(diff.captureID), staticName: diff.staticName, changedFields: diff.changedFields)
    }

    /// Fixture plans can use sparse node representations. Compare the raw
    /// allowlisted fields so an absent field remains distinct from JSON null.
    static func compare(_ expected: Any, _ actual: Any) throws -> Self? {
        typealias Object = [String: Any]
        func nodes(_ snapshot: Object) -> [UInt64: Object] {
            var table: [UInt64: Object] = [:]
            for item in snapshot["nodes"] as? [Any] ?? [] {
                if let node = item as? Object, let key = CLIJSON.unsigned(node["id"]) { table[key] = node }
            }
            return table
        }
        let left = expected as? Object ?? [:], right = actual as? Object ?? [:]
        let old = nodes(left), new = nodes(right)
        func diff(_ kind: String, id: UInt64, node: Object, fields: [String] = []) -> Self {
            Self(expectedRevision: CLIJSON.unsigned(left["revision"]) ?? 0, actualRevision: CLIJSON.unsigned(right["revision"]) ?? 0,
                 kind: kind, captureID: id, staticName: node["name"] as? String, changedFields: fields)
        }
        for id in old.keys.sorted() where new[id] == nil {
            return diff("removed", id: id, node: old[id] ?? [:])
        }
        let ordered = new.keys.sorted()
        for id in ordered where old[id] == nil {
            return diff("added", id: id, node: new[id] ?? [:])
        }
        let keys = [("p", "parent"), ("role", "role"), ("name", "static_name"),
                    ("r", "rect"), ("o", "opacity"), ("f", "flags")]
        for id in ordered {
            guard let a = old[id], let b = new[id] else { continue }
            var fields: [String] = []
            for (key, field) in keys {
                switch (a[key], b[key]) {
                case (nil, nil): break
                case let (before?, after?):
                    // serde_json compares floating-point zeroes numerically,
                    // including inside rect arrays, but distinguishes 0 from 0.0.
                    let x = try CLIJSON.encode(before, pretty: false, normalizeSignedZero: true)
                    let y = try CLIJSON.encode(after, pretty: false, normalizeSignedZero: true)
                    if !x.utf8.elementsEqual(y.utf8) { fields.append(field) }
                default: fields.append(field)
                }
            }
            if !fields.isEmpty { return diff("updated", id: id, node: b, fields: fields) }
        }
        return nil
    }
}
