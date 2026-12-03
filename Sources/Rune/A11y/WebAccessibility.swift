import Foundation
import RuneMotion

private enum WebAccessibilityJSONError: Error {
    case nonFiniteNumber
}

/// Direct UTF-8 JSON serializer for `WebAccessibilityPatch`. Matches Foundation's JSON
/// representation (`withoutEscapingSlashes`, shortest finite decimal / integer output,
/// strict non-finite rejection) without `JSONEncoder`'s per-field Codable overhead.
private struct WebAccessibilityJSONWriter: AccessibilityDumpFields {
    var bytes: [UInt8] = []
    private var needsComma = false

    init(capacity: Int = 0) {
        if capacity > 0 { bytes.reserveCapacity(capacity) }
    }

    mutating func beginObject() {
        bytes.append(0x7B) // {
        needsComma = false
    }

    mutating func endObject() {
        bytes.append(0x7D) // }
    }

    mutating func beginArray() {
        bytes.append(0x5B) // [
        needsComma = false
    }

    mutating func endArray() {
        bytes.append(0x5D) // ]
    }

    @inline(__always)
    mutating func writeCommaIfNeeded() {
        if needsComma { bytes.append(0x2C) } // ,
        needsComma = true
    }

    mutating func writeKey(_ key: String) {
        writeCommaIfNeeded()
        writeString(key)
        bytes.append(0x3A) // :
    }

    mutating func writeASCIIKey(_ key: StaticString) {
        writeCommaIfNeeded()
        bytes.append(0x22)
        key.withUTF8Buffer { bytes.append(contentsOf: $0) }
        bytes.append(0x22)
        bytes.append(0x3A)
    }

    mutating func writeFieldKey(_ field: AccessibilityDumpField) {
        writeCommaIfNeeded()
        bytes.append(0x22)
        bytes.append(contentsOf: field.rawValue.utf8)
        bytes.append(0x22)
        bytes.append(0x3A)
    }

    mutating func writeString(_ value: String) {
        bytes.append(0x22) // "
        var s = value
        s.withUTF8 { utf8 in
            var start = 0
            let count = utf8.count
            for i in 0..<count {
                let b = utf8[i]
                if b < 0x20 || b == 0x22 || b == 0x5C {
                    if i > start {
                        bytes.append(contentsOf: utf8[start..<i])
                    }
                    switch b {
                    case 0x22: bytes.append(0x5C); bytes.append(0x22) // \"
                    case 0x5C: bytes.append(0x5C); bytes.append(0x5C) // \\
                    case 0x08: bytes.append(0x5C); bytes.append(0x62) // \b
                    case 0x0C: bytes.append(0x5C); bytes.append(0x66) // \f
                    case 0x0A: bytes.append(0x5C); bytes.append(0x6E) // \n
                    case 0x0D: bytes.append(0x5C); bytes.append(0x72) // \r
                    case 0x09: bytes.append(0x5C); bytes.append(0x74) // \t
                    default:
                        let hex: (UInt8) -> UInt8 = { $0 < 10 ? 0x30 &+ $0 : 0x61 &+ ($0 &- 10) }
                        bytes.append(0x5C); bytes.append(0x75) // \u
                        bytes.append(0x30); bytes.append(0x30) // 00
                        bytes.append(hex(b >> 4)); bytes.append(hex(b & 0x0F))
                    }
                    start = i + 1
                }
            }
            if start < count {
                bytes.append(contentsOf: utf8[start..<count])
            }
        }
        bytes.append(0x22) // "
    }

    mutating func writeBool(_ value: Bool) {
        if value {
            bytes.append(contentsOf: [0x74, 0x72, 0x75, 0x65]) // true
        } else {
            bytes.append(contentsOf: [0x66, 0x61, 0x6C, 0x73, 0x65]) // false
        }
    }

    mutating func writeNull() {
        bytes.append(contentsOf: [0x6E, 0x75, 0x6C, 0x6C]) // null
    }

    mutating func writeInt(_ value: Int) {
        writeInt64(Int64(value))
    }

    mutating func writeInt64(_ value: Int64) {
        if value == 0 {
            bytes.append(0x30)
            return
        }
        var magnitude: UInt64
        if value < 0 {
            bytes.append(0x2D) // -
            magnitude = UInt64(bitPattern: 0 &- value)
        } else {
            magnitude = UInt64(value)
        }
        var digits = (UInt8(0), UInt8(0), UInt8(0), UInt8(0), UInt8(0),
                      UInt8(0), UInt8(0), UInt8(0), UInt8(0), UInt8(0),
                      UInt8(0), UInt8(0), UInt8(0), UInt8(0), UInt8(0),
                      UInt8(0), UInt8(0), UInt8(0), UInt8(0), UInt8(0))
        withUnsafeMutableBytes(of: &digits) { raw in
            var idx = 20
            while magnitude > 0 {
                idx -= 1
                raw[idx] = 0x30 &+ UInt8(magnitude % 10)
                magnitude /= 10
            }
            bytes.append(contentsOf: raw[idx..<20])
        }
    }

    mutating func writeDouble(_ raw: Double) throws(WebAccessibilityJSONError) {
        guard raw.isFinite else { throw .nonFiniteNumber }
        let value = raw == 0 ? 0.0 : raw
        if value >= -9_007_199_254_740_992.0 && value <= 9_007_199_254_740_992.0 && value.rounded(.towardZero) == value {
            writeInt64(Int64(value))
            return
        }
        // Fast path for exact tenths (rounded accessibility bounds and scroll coordinates).
        let scaled = value * 10.0
        if scaled >= -900_719_925_474_099.0 && scaled <= 900_719_925_474_099.0 {
            let nearest = scaled.rounded()
            if nearest / 10.0 == value {
                let tenth = Int64(nearest)
                if tenth < 0 { bytes.append(0x2D) }
                let absTenth = tenth < 0 ? UInt64(bitPattern: 0 &- tenth) : UInt64(tenth)
                writeInt64(Int64(absTenth / 10))
                let frac = UInt8(absTenth % 10)
                if frac != 0 {
                    bytes.append(0x2E) // .
                    bytes.append(0x30 &+ frac)
                }
                return
            }
        }
        bytes.append(contentsOf: String(value).utf8)
    }

    mutating func writeFloat(_ raw: Float) throws(WebAccessibilityJSONError) {
        guard raw.isFinite else { throw .nonFiniteNumber }
        #if canImport(ObjectiveC)
        try writeDouble(Double(raw))
        #else
        let value = raw == 0 ? Float(0) : raw
        if value >= -16_777_216.0 && value <= 16_777_216.0 && value.rounded(.towardZero) == value {
            writeInt64(Int64(value))
            return
        }
        let scaled = value * 10.0
        if scaled >= -1_677_721.0 && scaled <= 1_677_721.0 {
            let nearest = scaled.rounded()
            if nearest / 10.0 == value {
                let tenth = Int64(nearest)
                if tenth < 0 { bytes.append(0x2D) }
                let absTenth = tenth < 0 ? UInt64(bitPattern: 0 &- tenth) : UInt64(tenth)
                writeInt64(Int64(absTenth / 10))
                let frac = UInt8(absTenth % 10)
                if frac != 0 {
                    bytes.append(0x2E)
                    bytes.append(0x30 &+ frac)
                }
                return
            }
        }
        bytes.append(contentsOf: String(value).utf8)
        #endif
    }

    mutating func writeBounds(_ bounds: SIMD4<Float>) throws(WebAccessibilityJSONError) {
        bytes.append(0x5B) // [
        try writeFloat(bounds.x)
        bytes.append(0x2C)
        try writeFloat(bounds.y)
        bytes.append(0x2C)
        try writeFloat(bounds.z)
        bytes.append(0x2C)
        try writeFloat(bounds.w)
        bytes.append(0x5D) // ]
    }

    // MARK: - AccessibilityDumpFields

    mutating func set(_ field: AccessibilityDumpField, _ value: String) throws(WebAccessibilityJSONError) {
        writeFieldKey(field)
        writeString(value)
    }

    mutating func set(_ field: AccessibilityDumpField, _ value: Bool) throws(WebAccessibilityJSONError) {
        writeFieldKey(field)
        writeBool(value)
    }

    mutating func set(_ field: AccessibilityDumpField, _ value: Int) throws(WebAccessibilityJSONError) {
        writeFieldKey(field)
        writeInt(value)
    }

    mutating func set(_ field: AccessibilityDumpField, _ value: Float) throws(WebAccessibilityJSONError) {
        writeFieldKey(field)
        try writeFloat(value)
    }

    mutating func set(_ field: AccessibilityDumpField, _ value: [String]) throws(WebAccessibilityJSONError) {
        writeFieldKey(field)
        bytes.append(0x5B)
        for i in value.indices {
            if i > 0 { bytes.append(0x2C) }
            writeString(value[i])
        }
        bytes.append(0x5D)
    }

    mutating func set(_ field: AccessibilityDumpField, _ value: [Double]) throws(WebAccessibilityJSONError) {
        writeFieldKey(field)
        bytes.append(0x5B)
        for i in value.indices {
            if i > 0 { bytes.append(0x2C) }
            try writeDouble(value[i])
        }
        bytes.append(0x5D)
    }

    mutating func set(_ field: AccessibilityDumpField, _ value: [Int]) throws(WebAccessibilityJSONError) {
        writeFieldKey(field)
        bytes.append(0x5B)
        for i in value.indices {
            if i > 0 { bytes.append(0x2C) }
            writeInt(value[i])
        }
        bytes.append(0x5D)
    }

    mutating func setRange(_ range: A11yRange) throws(WebAccessibilityJSONError) {
        writeFieldKey(.range)
        bytes.append(0x5B)
        try writeDouble(range.value)
        bytes.append(0x2C)
        try writeDouble(range.min)
        bytes.append(0x2C)
        try writeDouble(range.max)
        bytes.append(0x2C)
        if let step = range.step { try writeDouble(step) } else { writeNull() }
        bytes.append(0x5D)
    }

    mutating func setFont(_ font: WebDocumentAccessibilityNode.Font) throws(WebAccessibilityJSONError) {
        writeFieldKey(.font)
        let outerComma = needsComma
        beginObject()
        try font.write(to: &self)
        endObject()
        needsComma = outerComma
    }
}

private struct WebAccessibilityPatchNode {
    let semantic: AccessibilityNode
    let path: String
    let bounds: SIMD4<Float>
    var runs: [WebA11yRun]? = nil

    func write(to writer: inout WebAccessibilityJSONWriter) throws(WebAccessibilityJSONError) {
        writer.beginObject()
        writer.writeFieldKey(.bounds)
        try writer.writeBounds(bounds)
        try AccessibilityDump.writeShallow(semantic, isRoot: false, forBrowser: true, syntheticPath: path, to: &writer)
        if let runs { try writer.writeRuns(runs) }
        writer.endObject()
    }
}

extension WebAccessibilityJSONWriter {
    /// `"runs":[{"text","rect"?,"href"?,"path"?,"link"?,"description"?}]` for `positionedText` (4713dca96).
    fileprivate mutating func writeRuns(_ runs: [WebA11yRun]) throws(WebAccessibilityJSONError) {
        writeASCIIKey("runs")
        bytes.append(0x5B)
        for i in runs.indices {
            if i > 0 { bytes.append(0x2C) }
            let run = runs[i]
            bytes.append(0x7B)
            bytes.append(contentsOf: Array("\"text\":".utf8))
            writeString(run.text)
            if let rect = run.rect, rect.count == 4 {
                bytes.append(contentsOf: Array(",\"rect\":".utf8))
                try writeBounds(SIMD4(rect[0], rect[1], rect[2], rect[3]))
            }
            if let href = run.href {
                bytes.append(contentsOf: Array(",\"href\":".utf8))
                writeString(href)
            }
            if let path = run.path {
                bytes.append(contentsOf: Array(",\"path\":".utf8))
                writeString(path)
            }
            if let link = run.link {
                bytes.append(contentsOf: Array(",\"link\":".utf8))
                writeInt(link)
            }
            if let description = run.description {
                bytes.append(contentsOf: Array(",\"description\":".utf8))
                writeString(description)
            }
            bytes.append(0x7D)
        }
        bytes.append(0x5D)
    }
}

/// Keep patch collections in their concrete types all the way to the encoder. The full
/// browser snapshot and announcements still share the ordinary Foundation dump schema.
struct WebAccessibilityPatch {
    var removed: [String]?
    var children: [String: [String]]?
    fileprivate var local: Bool?
    fileprivate var nodes: [WebAccessibilityPatchNode]?
    fileprivate var bounds: [String: SIMD4<Float>]?

    init(removed: [String]? = nil, children: [String: [String]]? = nil) {
        self.removed = removed
        self.children = children
    }

    func encodePacket(_ fields: [String: Any]) throws -> Data {
        #if canImport(ObjectiveC)
        // Darwin Foundation raises an Objective-C exception for nonfinite numbers.
        guard JSONSerialization.isValidJSONObject(fields) else { throw CocoaError(.propertyListWriteInvalid) }
        #endif
        guard removed != nil || children != nil || nodes != nil || bounds != nil || local != nil else {
            return try JSONSerialization.data(withJSONObject: fields)
        }
        let estimated = (nodes?.count ?? 0) * 192 + (bounds?.count ?? 0) * 64 + (removed?.count ?? 0) * 40 + (children?.count ?? 0) * 64 + 64
        var writer = WebAccessibilityJSONWriter(capacity: estimated)
        writer.beginObject()
        if let removed {
            writer.writeASCIIKey("removed")
            writer.bytes.append(0x5B)
            for i in removed.indices {
                if i > 0 { writer.bytes.append(0x2C) }
                writer.writeString(removed[i])
            }
            writer.bytes.append(0x5D)
        }
        if let children {
            writer.writeASCIIKey("children")
            writer.bytes.append(0x7B)
            var firstParent = true
            for (parent, list) in children {
                if !firstParent { writer.bytes.append(0x2C) }
                firstParent = false
                writer.writeString(parent)
                writer.bytes.append(0x3A)
                writer.bytes.append(0x5B)
                for i in list.indices {
                    if i > 0 { writer.bytes.append(0x2C) }
                    writer.writeString(list[i])
                }
                writer.bytes.append(0x5D)
            }
            writer.bytes.append(0x7D)
        }
        if let local {
            writer.writeASCIIKey("local")
            writer.writeBool(local)
        }
        if let nodes {
            writer.writeASCIIKey("nodes")
            writer.bytes.append(0x5B)
            for i in nodes.indices {
                if i > 0 { writer.bytes.append(0x2C) }
                try nodes[i].write(to: &writer)
            }
            writer.bytes.append(0x5D)
        }
        if let bounds {
            writer.writeASCIIKey("bounds")
            writer.bytes.append(0x7B)
            var firstBound = true
            for (path, rect) in bounds {
                if !firstBound { writer.bytes.append(0x2C) }
                firstBound = false
                writer.writeString(path)
                writer.bytes.append(0x3A)
                try writer.writeBounds(rect)
            }
            writer.bytes.append(0x7D)
        }
        writer.endObject()
        var result = Data(writer.bytes)
        guard !fields.isEmpty else { return result }
        let rest = try JSONSerialization.data(withJSONObject: fields, options: .withoutEscapingSlashes)
        result.removeLast() // Closing brace of the nonempty patch object.
        result.append(0x2C) // Comma between the two sets of members.
        result.append(rest.dropFirst()) // Skip the opening brace of the remaining object.
        return result
    }
}

/// Keeps a per-mount semantic mirror. A parent's movement carries its DOM children, so only
/// changes to their parent-relative bounds need to cross the WASM boundary.
final class WebAccessibilityProjection {
    private final class Entry {
        var semantic: AccessibilityNode
        var bounds: SIMD4<Float>
        var children: [String]
        var runs: [WebA11yRun]?
        var geometryRange: Range<Int> = 0..<0
        var visited: UInt64

        init(_ semantic: AccessibilityNode, bounds: SIMD4<Float>, children: [String], visited: UInt64) {
            self.semantic = semantic
            self.bounds = bounds
            self.children = children
            self.visited = visited
        }
    }

    private struct Geometry {
        var path: String
        var runtimeIndex: Int
        var parent: Int?
        var origin: SIMD2<Float>
        var bounds: SIMD4<Float>
        var scrolls: Bool
        var entry: Entry?
    }

    private var entries: [String: Entry] = [:]
    private var generation: UInt64 = 0
    private var geometry: [Geometry] = []
    private var previousGeometry: [Geometry] = []
    private var deferred: [String: (old: Range<Int>, root: Int, offsets: [Int])] = [:]
    private var lastWebRead: AccessibilityProjectionCache.ReadStamp?
    private var uniqueMirrorPaths = true
    private var flatCount = 0
    private var canUpdateGeometry = false
    private var rootPath: String?
    private var legacyPrevious: AccessibilityNode?
    private var viewport = Vec2.zero
    private var documentMode = false
    private var lastCommit: UInt64?
    private var lastLive: UInt64?
    private var lastFocus: String?
    private var lastLink: Int?
    private var lastScroll: [String: Vec2] = [:]
    private var moving = false
    private var lastBuild: Double = 0
    private var lastZoom: Float = 1.0
    private var lastRootDir: String?
    private var lastRootLang: String?
    private var spokenCount: UInt32?
    private var patches = false
    private var flushDemanded = false
    /// `positionedText` runs by runtime path, and the digest of their drawn sizes and scales
    /// (`sync.rs::positioned_digest`): zero-commit `liveScale` zoom still refreshes the mirror.
    private var positionedRuns: [String: [WebA11yRun]] = [:]
    private var positionedDigest: Int = 0
    private var legacyRuns: [String: [WebA11yRun]] = [:]

    func enablePatches() {
        patches = true
        legacyPrevious = nil
        lastCommit = nil
    }

    /// Marks an immediate consumer-demanded flush (`ScheduleEvent::ConsumerDemand`, `#1803`).
    func demandFlush() {
        flushDemanded = true
    }

    /// Dispatches a custom accessibility action registered via `El.a11yAction` (`#2588`).
    @MainActor
    static func performCustomAction<State>(
        path: String,
        actionID: String,
        in runtime: Runtime<State>,
        at now: Double
    ) -> Bool {
        guard let index = runtime.nodeByPath[path] else { return false }
        let model = runtime.flatNodes[index]
        let el = model.el
        guard !model.effectiveInert, !el.a11yDisabled, !el.isA11yHidden, el.opacity > 0.01 else { return false }
        guard let entry = el.handlers.onA11yActions.first(where: { $0.name == actionID }) else { return false }
        var tx = runtime.makeTx(at: now)
        entry.handler(&runtime.state, &tx)
        runtime.applyTx(tx, at: now)
        runtime.dirtyCommit(at: now, why: CommitWhy.input)
        return true
    }

    /// Routes a mirrored inline link (`<path>#link-<k>`): document anchors, then `positionedText`
    /// link runs (`a11y_link`, upstream 4713dca96). `nil` when `path` names no mirrored link.
    @MainActor
    static func performLinkAction<State>(
        _ path: String,
        action: AccessibilityAction,
        in runtime: Runtime<State>,
        at now: Double
    ) -> Bool? {
        if let handled = WebAccessibilityDocument(runtime)?.performLinkAction(path, action: action, at: now) {
            return handled
        }
        guard runtime.nodeByPath[path] == nil, let marker = path.range(of: "#link-", options: .backwards),
              let k = Int(path[marker.upperBound...]), let index = runtime.nodeByPath[String(path[..<marker.lowerBound])]
        else { return nil }
        let model = runtime.flatNodes[index]
        let el = model.el
        guard let pt = el._cold?.positionedTextPayload, !pt.isEmpty else { return nil }
        guard el.textLinks.indices.contains(k), !el.isSecure, runtime.a11yAllowed(index), !el.a11yDisabled,
              !model.effectiveInert else { return false }
        var ancestor: Int? = index
        while let i = ancestor {
            let n = runtime.flatNodes[i]
            if n.el.isA11yHidden || n.el.opacity <= 0.01 { return false }
            ancestor = n.parentIndex
        }
        let link = el.textLinks[k]
        guard !WebA11yPositionedRuns.slice(pt.text, link.byteRange).isEmpty else { return false }
        switch action {
        case .focus where el.focusable && runtime.canFocusIndex(index):
            runtime.setFocus(path: model.path, keyboard: true, at: now)
            runtime.focusedLinkIndex = k
            runtime.focusedKey = link.id
            runtime.dirtyCommit(at: now)
        case .press:
            guard let onLink = el.handlers.onLink else { return false }
            var tx = runtime.makeTx(at: now)
            onLink(&runtime.state, link.id, &tx)
            runtime.applyTx(tx, at: now)
            runtime.dirtyCommit(at: now, why: CommitWhy.input)
        default: return false
        }
        return true
    }

    /// The page already moved this DOM scroller. Ignore only its echoed X offset; programmatic
    /// scrolls and any independent Y movement still update the mirror.
    func acknowledgeDocumentScroll(_ path: String, x: Float) {
        guard patches, documentMode, entries[path] != nil else { return }
        var cached = lastScroll[path] ?? .zero
        cached.x = x
        lastScroll[path] = cached
        if let entry = entries[path] {
            entry.semantic.scrollX = x
            entry.semantic.webDocument?.scrollX = x
        }
    }

    /// An app defers initial DOM creation until idle. During continuous scrolling, geometry-only
    /// updates follow at most every 150 ms. The host makes one final pull after scrolling stops.
    func deferredPull<State>(_ runtime: Runtime<State>) -> Int {
        guard !flushDemanded else { return 0 }
        guard patches, !runtime.isPageMode, runtime.focusedPath == lastFocus, runtime.focusedLinkIndex == lastLink,
              runtime.a11yAnnouncement.count == (spokenCount ?? 0) else { return 0 }
        guard let lastCommit else { return -2 }
        let elapsed = runtime.currentTime - lastBuild
        if lastCommit == runtime.commitCount, lastLive == runtime.accessibilityLiveRevision,
           viewport == runtime.viewport, lastZoom == runtime.zoom(), lastScroll != runtime.scrollOffsets,
           elapsed >= 0, elapsed < 0.15 { return -1 }
        return 0
    }

    /// Strips combobox, popup, autocomplete, expanded, range and active-descendant metadata from
    /// secure inputs in the web mirror (`#2304`).
    private static func sanitizeSecureSubtree(_ node: inout AccessibilityNode, ancestorSecure: Bool = false) {
        let secure = ancestorSecure || node.isSecure
        if secure {
            node.value = nil
            node.textSelection = nil
            node.activeDescendant = nil
            node.isExpanded = nil
            node.range = nil
        }
        for i in node.children.indices {
            sanitizeSecureSubtree(&node.children[i], ancestorSecure: secure)
        }
    }

    func update<State>(_ runtime: Runtime<State>) -> Data? {
        flushDemanded = false
        let doc = WebAccessibilityDocument(runtime)
        let zoom = max(1e-3, runtime.zoom())
        let size = doc.map { Vec2($0.width * zoom, $0.height * zoom) } ?? Vec2(runtime.viewport.x * zoom, runtime.viewport.y * zoom)
        let rootDir: String = (runtime.flatNodes.first?.flow == .rtl) ? "rtl" : "ltr"
        let rootLang: String? = runtime.systemLanguages().first.flatMap { $0.isEmpty ? nil : $0 }
        let reset = lastCommit == nil || viewport != size || documentMode != (doc != nil) || lastZoom != zoom
        let positioned = Self.positionedText(runtime, zoom: zoom)
        let positionedChanged = positioned.digest != positionedDigest
        let commit = runtime.commitCount
        let live = runtime.accessibilityLiveRevision
        let focused = runtime.focusedPath
        let link = runtime.focusedLinkIndex
        let animating = runtime.isAnimating
        let now = runtime.currentTime
        // Follow ongoing motion at the upstream 100 ms cadence, including its final settled pose.
        let follow = animating != moving || (animating && (now < lastBuild || now - lastBuild >= 0.1))
        let rootMetaChanged = lastRootDir != rootDir || lastRootLang != rootLang
        let changed = reset || lastCommit != commit || lastLive != live || lastFocus != focused || lastLink != link ||
            lastScroll != runtime.scrollOffsets || follow || rootMetaChanged || positionedChanged
        let spoken = runtime.a11yAnnouncement
        var packet: [String: Any] = [:]
        var patch = WebAccessibilityPatch()
        if spoken.count != spokenCount, let words = spoken.words {
            packet["announcement"] = ["text": words.text, "live": words.politeness.rawValue]
        }
        guard changed || !packet.isEmpty else { return nil }

        if !changed && patches {
            spokenCount = spoken.count
            return try? JSONSerialization.data(withJSONObject: packet)
        }
        let geometryOnly = patches && !reset && !rootMetaChanged && !positionedChanged && lastCommit == commit && lastLive == live &&
            lastFocus == focused && lastLink == link && doc == nil && canUpdateGeometry &&
            flatCount == runtime.flatNodes.count && geometryDelta(runtime, zoom: zoom, patch: &patch)
        if !geometryOnly {
            positionedRuns = positioned.runs
            deferred.removeAll(keepingCapacity: true)
            let reuse = patches && !reset && doc == nil && lastFocus == focused && lastLink == link &&
                uniqueMirrorPaths && !geometry.isEmpty && !runtime.virtualLists.isEmpty && runtime.linkBoxesByPath.isEmpty &&
                lastWebRead != nil &&
                lastWebRead == runtime.accessibilityProjectionCache?.completedRead
            var root = runtime.accessibilitySnapshot(securePaths: [], deferredBranch: reuse ? { path, base, previousRoot, offsets in
                guard let bounds = self.entries[path]?.geometryRange, bounds.count == offsets.count,
                      bounds.upperBound <= self.geometry.count else { return false }
                // A presentational ancestor can promote or omit part of a subtree. Only
                // reuse its mirror when the last publication contains exactly these raw slots.
                let old = self.geometry[bounds]
                if !zip(old, offsets).allSatisfy({ record, offset in record.runtimeIndex == previousRoot + offset }) {
                    // More than one accessibility update can observe the same mounted layout.
                    // Its old physical indices may differ from the preceding layout's span.
                    for (record, offset) in zip(old, offsets) {
                        let currentPath = runtime.flatNodes[base + offset].path
                        guard record.path.utf8.elementsEqual(currentPath.utf8) else { return false }
                    }
                }
                self.deferred[path] = (bounds, base, offsets)
                return true
            } : nil)
            let path = root.runtimePath ?? root.id
            if path != rootPath && !deferred.isEmpty {
                deferred.removeAll(keepingCapacity: true)
                root = runtime.accessibilitySnapshot()
            }
            doc?.project(&root)
            if !positionedRuns.isEmpty { Self.stripPositionedRuns(&root, runs: positionedRuns) }
            Self.sanitizeSecureSubtree(&root)
            if abs(zoom - 1.0) > 1e-4 {
                Self.scaleSubtree(&root, by: zoom)
            }
            lastWebRead = runtime.accessibilityProjectionCache?.completedRead
            if !patches {
                if reset || root != legacyPrevious || !packet.isEmpty || rootMetaChanged || positioned.runs != legacyRuns {
                    packet["root"] = rootDictionary(root)
                }
                legacyPrevious = root
                legacyRuns = positioned.runs
            } else if reset || rootPath != path {
                delta(root, runtime: runtime, zoom: zoom, replace: true, patch: &patch)
                packet["root"] = rootDictionary(root)
            } else {
                delta(root, runtime: runtime, zoom: zoom, replace: false, patch: &patch)
            }
            rootPath = path
        }
        if packet["root"] != nil {
            packet["width"] = size.x
            packet["height"] = size.y
            packet["dir"] = rootDir
            if let rootLang { packet["lang"] = rootLang }
            if doc != nil { packet["document"] = true }
        } else if rootMetaChanged {
            if lastRootDir != rootDir { packet["dir"] = rootDir }
            if lastRootLang != rootLang { packet["lang"] = rootLang ?? "" }
        }
        viewport = size
        documentMode = doc != nil
        lastZoom = zoom
        lastRootDir = rootDir
        lastRootLang = rootLang
        lastCommit = commit
        lastLive = live
        lastFocus = focused
        lastLink = link
        lastScroll = runtime.scrollOffsets
        positionedDigest = positioned.digest
        moving = animating
        lastBuild = now
        spokenCount = spoken.count
        guard !packet.isEmpty || patch.local != nil else { return nil }
        do {
            return try patch.encodePacket(packet)
        } catch {
            // The next pull must start from a complete snapshot after a failed transfer.
            lastCommit = nil
            return nil
        }
    }

    /// The DOM mirror places `positionedText` lines itself (`runs`), so native AccessKit-style
    /// text-run children and the duplicate whole-text label never reach the browser.
    private static func stripPositionedRuns(_ node: inout AccessibilityNode, runs: [String: [WebA11yRun]]) {
        if let path = node.runtimePath, runs[path] != nil {
            node.children.removeAll()
            node.label = nil
            node.value = nil
            return
        }
        for i in node.children.indices { stripPositionedRuns(&node.children[i], runs: runs) }
    }

    /// Full-snapshot dictionary with `positionedText` runs attached by path.
    private func rootDictionary(_ root: AccessibilityNode) -> [String: Any] {
        var dict = AccessibilityDump.dictionary(from: root, isRoot: true, forBrowser: true)
        guard !positionedRuns.isEmpty else { return dict }
        func attach(_ node: inout [String: Any]) {
            if let path = node["path"] as? String, let runs = positionedRuns[path] {
                node["runs"] = WebA11yPositionedRuns.json(runs)
            }
            if var children = node["children"] as? [[String: Any]] {
                for i in children.indices { attach(&children[i]) }
                node["children"] = children
            }
        }
        attach(&dict)
        return dict
    }

    /// Mirror runs for every visible, non-secure `positionedText` (`tree.rs` positioned branch):
    /// a view box scales source coordinates to the drawn box, otherwise drawn scale times zoom.
    static func positionedText<State>(_ runtime: Runtime<State>, zoom: Float) -> (runs: [String: [WebA11yRun]], digest: Int) {
        var runs: [String: [WebA11yRun]] = [:]
        var hasher: Hasher? = nil
        let presented = runtime.presentedRectByPath
        for model in runtime.flatNodes {
            guard let pt = model.el._cold?.positionedTextPayload, !pt.isEmpty else { continue }
            let el = model.el
            if el.isSecure || el.isA11yHidden { continue }
            let path = model.path
            let z = runtime.presentedScales[path] ?? Vec2(1, 1)
            let frame = presented[path] ?? model.targetRect
            let pad = el.layout.padding
            let w = max(0, frame.width - (pad.left + pad.right) * z.x) * zoom
            let h = max(0, frame.height - (pad.top + pad.bottom) * z.y) * zoom
            let scale: [Float] = pt.viewBox != nil
                ? pt.scaleFor(contentW: w, contentH: h)
                : [z.x * zoom, z.y * zoom]
            var list = WebA11yPositionedRuns.runs(path: path, text: pt, links: el.textLinks, scale: scale)
            if pad.left != 0 || pad.top != 0 {
                let dx = pad.left * z.x * zoom, dy = pad.top * z.y * zoom
                for i in list.indices {
                    guard let r = list[i].rect else { continue }
                    list[i].rect = [((r[0] + dx) * 10).rounded() / 10, ((r[1] + dy) * 10).rounded() / 10, r[2], r[3]]
                }
            }
            if hasher == nil { hasher = Hasher() }
            hasher?.combine(path)
            hasher?.combine(pt.id)
            hasher?.combine(scale)
            hasher?.combine(w)
            hasher?.combine(h)
            if !list.isEmpty { runs[path] = list }
        }
        return (runs, hasher?.finalize() ?? 0)
    }

    private static func scaleSubtree(_ node: inout AccessibilityNode, by zoom: Float) {
        node.frame = .fromXYWH(
            ((node.frame.left * zoom) * 10).rounded() / 10,
            ((node.frame.top * zoom) * 10).rounded() / 10,
            ((node.frame.width * zoom) * 10).rounded() / 10,
            ((node.frame.height * zoom) * 10).rounded() / 10
        )
        if var font = node.webDocument?.font {
            font.size *= zoom
            font.lineHeight *= zoom
            font.tracking *= zoom
            node.webDocument?.font = font
        }
        for i in node.children.indices {
            scaleSubtree(&node.children[i], by: zoom)
        }
    }

    private func roundedBounds(_ frame: MotionRect, zoom: Float = 1.0) -> SIMD4<Float> {
        let xywh = SIMD4(frame.x * zoom, frame.y * zoom, frame.width * zoom, frame.height * zoom)
        return (xywh * 10).rounded(.toNearestOrAwayFromZero) / 10
    }

    /// Scrolling and motion between commits change presented geometry while leaving the committed
    /// roles, labels, relations and child order intact. Synthesized terminal/link children use the
    /// complete semantic projection because their bounds also depend on their text geometry.
    private func geometryDelta<State>(_ runtime: Runtime<State>, zoom: Float, patch: inout WebAccessibilityPatch) -> Bool {
        // A virtual refill can replace mounted nodes; reproject their semantics if that happens.
        for record in geometry where runtime.flatNodes[record.runtimeIndex].path != record.path { return false }
        var bounds: [String: SIMD4<Float>] = [:]
        var nodes: [WebAccessibilityPatchNode] = []
        let presented = runtime.presentedRectByPath
        let slots = presented.indexedValues(at: runtime.layoutCommitGen)
        for index in geometry.indices {
            let record = geometry[index]
            let path = record.path
            let indexInMount = record.runtimeIndex
            let frame: MotionRect
            if let slots {
                frame = slots[indexInMount] ?? runtime.flatNodes[indexInMount].targetRect
            } else {
                frame = presented[path] ?? runtime.flatNodes[indexInMount].targetRect
            }
            let rect = roundedBounds(frame, zoom: zoom)
            let parent = record.parent.map { geometry[$0].origin } ?? .zero
            let local = rect - SIMD4(parent.x, parent.y, 0, 0)
            geometry[index].origin = SIMD2(rect.x, rect.y)
            let moved = local != record.bounds
            if moved {
                geometry[index].bounds = local
                record.entry?.bounds = local
            }
            if record.scrolls, let entry = record.entry {
                let offset = runtime.scrollOffsets[path] ?? .zero
                let maximum = runtime.scrollMaxExtents[path]?.y
                if entry.semantic.scrollX != offset.x || entry.semantic.scrollY != offset.y ||
                    entry.semantic.scrollYMax != maximum {
                    entry.semantic.scrollX = offset.x
                    entry.semantic.scrollY = offset.y
                    entry.semantic.scrollYMax = maximum
                    nodes.append(WebAccessibilityPatchNode(semantic: entry.semantic, path: path, bounds: local, runs: entry.runs))
                    continue
                }
            }
            if moved { bounds[path] = local }
        }
        if !bounds.isEmpty { patch.bounds = bounds }
        if !nodes.isEmpty { patch.nodes = nodes }
        if !bounds.isEmpty || !nodes.isEmpty { patch.local = true }
        return true
    }

    private func delta<State>(_ root: AccessibilityNode, runtime: Runtime<State>, zoom: Float, replace: Bool, patch: inout WebAccessibilityPatch) {
        var nodes: [WebAccessibilityPatchNode] = []
        var bounds: [String: SIMD4<Float>] = [:]
        var children: [String: [String]] = [:]
        var visitedCount = 0
        generation &+= 1
        let generation = self.generation
        swap(&geometry, &previousGeometry)
        geometry.removeAll(keepingCapacity: true)
        flatCount = runtime.flatNodes.count
        canUpdateGeometry = true
        let presented = runtime.presentedRectByPath
        let slots = presented.indexedValues(at: runtime.layoutCommitGen)
        @inline(__always) func currentRect(_ flat: Int, path: String) -> MotionRect {
            if let slots { return slots[flat] ?? runtime.flatNodes[flat].targetRect }
            return presented[path] ?? runtime.flatNodes[flat].targetRect
        }

        func copyBranch(_ branch: (old: Range<Int>, root: Int, offsets: [Int]), parent: Int?, origin: SIMD2<Float>) {
            let source = branch.old.lowerBound
            let shift = geometry.count - source
            for i in branch.old {
                var record = previousGeometry[i]
                let flat = branch.root + branch.offsets[i - source]
                record.runtimeIndex = flat
                record.parent = i == source ? parent : record.parent.map { $0 + shift }
                let frame = currentRect(flat, path: record.path)
                let rect = roundedBounds(frame, zoom: zoom)
                let inherited = i == source ? origin : record.parent.map { geometry[$0].origin } ?? .zero
                let local = rect - SIMD4(inherited.x, inherited.y, 0, 0)
                record.origin = SIMD2(rect.x, rect.y)
                record.bounds = local
                geometry.append(record)
                // Only complete real-node geometry is eligible for branch reuse.
                let entry = record.entry!
                entry.visited = generation
                if entry.bounds != local { bounds[record.path] = local }
                entry.bounds = local
                entry.geometryRange = (entry.geometryRange.lowerBound + shift)..<(entry.geometryRange.upperBound + shift)
            }
        }

        func visit(_ node: AccessibilityNode, path: String, parent: Int?, parentOrigin: SIMD2<Float>) {
            // The full snapshot rounds absolute positions to tenths before positioning a child.
            // Use the same rounding order so nested motion cannot drift by a tenth on each level.
            // An authored key can coincide with a generated link or terminal path.
            // A synthesized or already visited occurrence follows normal delta ordering.
            if let branch = deferred[path], node.runtimePath != nil, !node.children.isEmpty,
               previousGeometry[branch.old].allSatisfy({ $0.entry?.visited != generation }) {
                copyBranch(branch, parent: parent, origin: parentOrigin)
                visitedCount += branch.old.count
                return
            }
            visitedCount += 1
            let flat = node.runtimePath.flatMap { runtime.nodeByPath[$0] }
            // If a newly named parent promotes a reused group's children into its
            // own semantic order, the children still carry this frame's actual bounds.
            let rect: SIMD4<Float>
            if !deferred.isEmpty, let flat {
                rect = roundedBounds(currentRect(flat, path: path), zoom: zoom)
            } else {
                // `node.frame` is already scaled by `zoom` in `scaleSubtree` when `zoom != 1`.
                rect = roundedBounds(node.frame, zoom: 1.0)
            }
            let local = rect - SIMD4(parentOrigin.x, parentOrigin.y, 0, 0)
            let geometryIndex = geometry.count
            if let realPath = node.runtimePath, let flat {
                geometry.append(Geometry(path: realPath, runtimeIndex: flat, parent: parent, origin: SIMD2(rect.x, rect.y),
                                         bounds: local, scrolls: node.scrollY != nil))
            } else {
                canUpdateGeometry = false
            }
            var shallow = node
            shallow.label = AccessibilityDump.resolvedName(for: node)
            shallow.children = []
            shallow.frame = .zero
            let prior = entries[path]
            let runs = node.runtimePath.flatMap { positionedRuns[$0] }
            let previousChildren = prior?.children ?? []
            // Most children keep their position when virtual rows cross the viewport.
            // Only allocate a replacement order after seeing the first different path.
            var changedChildren: [String]? = nil
            if previousChildren.count != node.children.count {
                changedChildren = []
                changedChildren?.reserveCapacity(node.children.count)
            }
            for (index, child) in node.children.enumerated() {
                let id = child.runtimePath ?? "\(path)#a11y-\(index)"
                if changedChildren == nil && id != previousChildren[index] {
                    changedChildren = Array(previousChildren.prefix(index))
                    changedChildren?.reserveCapacity(node.children.count)
                }
                changedChildren?.append(id)
                visit(child, path: id, parent: geometryIndex, parentOrigin: SIMD2(rect.x, rect.y))
            }
            let entry: Entry
            if let prior {
                entry = prior
                prior.visited = generation
                if prior.semantic != shallow || prior.runs != runs {
                    prior.semantic = shallow
                    prior.runs = runs
                    if !replace { nodes.append(WebAccessibilityPatchNode(semantic: shallow, path: path, bounds: local, runs: runs)) }
                } else if !replace && prior.bounds != local {
                    bounds[path] = local
                }
                prior.bounds = local
                if let changedChildren {
                    prior.children = changedChildren
                    if !replace { children[path] = changedChildren }
                }
            } else {
                let order = changedChildren ?? []
                entry = Entry(shallow, bounds: local, children: order, visited: generation)
                entry.runs = runs
                entries[path] = entry
                if !replace {
                    nodes.append(WebAccessibilityPatchNode(semantic: shallow, path: path, bounds: local, runs: runs))
                    if !order.isEmpty { children[path] = order }
                }
            }
            entry.geometryRange = geometryIndex..<geometry.count
            if flat != nil { geometry[geometryIndex].entry = entry }
        }
        visit(root, path: root.runtimePath ?? root.id, parent: nil, parentOrigin: .zero)
        previousGeometry.removeAll(keepingCapacity: true)
        deferred.removeAll(keepingCapacity: true)
        let removed = entries.compactMap { path, entry in entry.visited == generation ? nil : path }
        for path in removed { entries.removeValue(forKey: path) }
        uniqueMirrorPaths = visitedCount == entries.count
        if !replace {
            if !removed.isEmpty { patch.removed = removed }
            if !children.isEmpty { patch.children = children }
            if !nodes.isEmpty { patch.nodes = nodes }
            if !bounds.isEmpty { patch.bounds = bounds }
            if !bounds.isEmpty || !nodes.isEmpty || !removed.isEmpty || !children.isEmpty { patch.local = true }
        }
    }
}

// MARK: - Web Accessibility Mirror Scheduler (`runtime/web/a11y/schedule.rs`, `#1803`, `#1864`)

/// Explicit scheduling state machine for deferred / off-rAF web accessibility mirror updates.
public enum WebA11yScheduleState: Sendable, Equatable, Hashable {
    case clean
    case scrollDefer(attempt: AttemptToken, since: Double, due: Double)
    case idlePending(attempt: AttemptToken, forced: Bool)

    public static let scrollSettleSeconds: Double = 0.150
    public static let idleTimeoutSeconds: Double = 0.100
    public static let scrollMaxDeferSeconds: Double = 0.750
}

public enum WebA11yScheduleEvent: Sendable, Equatable, Hashable {
    case frame(now: Double, document: Bool, dirty: Bool, scrolling: Bool, nonVirtualCommit: Bool)
    case settleDue(attempt: AttemptToken, now: Double, scrolling: Bool)
    case idleDue(attempt: AttemptToken, now: Double, scrolling: Bool)
    case consumerDemand
}

public enum WebA11yScheduleEffect: Sendable, Equatable, Hashable {
    case flushNow
    case scheduleSettle(attempt: AttemptToken, delaySeconds: Double)
    case scheduleIdle(attempt: AttemptToken, timeoutSeconds: Double)
    case cancelTimers
}

public enum WebA11yScheduler {
    public static func step(
        seq: inout Seq,
        state: inout WebA11yScheduleState,
        event: WebA11yScheduleEvent
    ) -> Effects<WebA11yScheduleEffect> {
        let settle = WebA11yScheduleState.scrollSettleSeconds
        let idleTimeout = WebA11yScheduleState.idleTimeoutSeconds
        let maxDefer = WebA11yScheduleState.scrollMaxDeferSeconds

        switch event {
        case .consumerDemand:
            if state == .clean {
                return .one(.flushNow)
            }
            state = .clean
            return .two(.cancelTimers, .flushNow)

        case .frame(_, document: true, let dirty, _, _):
            let wasPending = state != .clean
            state = .clean
            switch (wasPending, dirty) {
            case (false, false): return .none
            case (true, false): return .one(.cancelTimers)
            case (false, true): return .one(.flushNow)
            case (true, true): return .two(.cancelTimers, .flushNow)
            }

        case .frame(let now, document: false, let dirty, let scrolling, let nonVirtualCommit):
            if scrolling {
                if !dirty && state == .clean { return .none }
                if case .idlePending(_, forced: true) = state { return .none }
                if case .scrollDefer(let attempt, let since, let due) = state {
                    let cap = since + maxDefer
                    if now >= cap {
                        let next = seq.nextAttempt()
                        state = .idlePending(attempt: next, forced: true)
                        return .one(.scheduleIdle(attempt: next, timeoutSeconds: idleTimeout))
                    }
                    let nextDue = min(now + settle, cap)
                    if now < due {
                        state = .scrollDefer(attempt: attempt, since: since, due: nextDue)
                        return .none
                    }
                    let next = seq.nextAttempt()
                    state = .scrollDefer(attempt: next, since: since, due: nextDue)
                    return .one(.scheduleSettle(attempt: next, delaySeconds: max(0, nextDue - now)))
                }
                let attempt = seq.nextAttempt()
                state = .scrollDefer(attempt: attempt, since: now, due: now + settle)
                return .one(.scheduleSettle(attempt: attempt, delaySeconds: settle))
            }
            if !dirty {
                if state == .clean { return .none }
                state = .clean
                return .one(.cancelTimers)
            }
            switch state {
            case .clean:
                let attempt = seq.nextAttempt()
                state = .idlePending(attempt: attempt, forced: false)
                return .one(.scheduleIdle(attempt: attempt, timeoutSeconds: idleTimeout))
            case .idlePending:
                return .none
            case .scrollDefer(_, let since, let due):
                let cap = since + maxDefer
                if now >= cap {
                    let attempt = seq.nextAttempt()
                    state = .idlePending(attempt: attempt, forced: true)
                    return .one(.scheduleIdle(attempt: attempt, timeoutSeconds: idleTimeout))
                } else if nonVirtualCommit || now >= due {
                    let attempt = seq.nextAttempt()
                    state = .idlePending(attempt: attempt, forced: false)
                    return .one(.scheduleIdle(attempt: attempt, timeoutSeconds: idleTimeout))
                } else {
                    return .none
                }
            }

        case .settleDue(let attempt, let now, let scrolling):
            guard case .scrollDefer(let expected, let since, let due) = state, attempt == expected else {
                return .none
            }
            let cap = since + maxDefer
            if now >= cap {
                let next = seq.nextAttempt()
                state = .idlePending(attempt: next, forced: true)
                return .one(.scheduleIdle(attempt: next, timeoutSeconds: idleTimeout))
            } else if scrolling {
                let nextDue = min(now + settle, cap)
                let next = seq.nextAttempt()
                state = .scrollDefer(attempt: next, since: since, due: nextDue)
                return .one(.scheduleSettle(attempt: next, delaySeconds: max(0, nextDue - now)))
            } else if now < due {
                let next = seq.nextAttempt()
                state = .scrollDefer(attempt: next, since: since, due: due)
                return .one(.scheduleSettle(attempt: next, delaySeconds: max(0, due - now)))
            } else {
                let next = seq.nextAttempt()
                state = .idlePending(attempt: next, forced: false)
                return .one(.scheduleIdle(attempt: next, timeoutSeconds: idleTimeout))
            }

        case .idleDue(let attempt, let now, let scrolling):
            guard case .idlePending(let expected, let forced) = state, attempt == expected else {
                return .none
            }
            if scrolling && !forced {
                let next = seq.nextAttempt()
                state = .scrollDefer(attempt: next, since: now, due: now + settle)
                return .one(.scheduleSettle(attempt: next, delaySeconds: settle))
            }
            state = .clean
            return .one(.flushNow)
        }
    }
}

// MARK: - Keyed Incremental Mirror Patcher (`runtime/web/a11y/patch.rs`)

/// WAI-ARIA metadata mirrored on web accessibility items (`#1982`, `#2089`, `#2404`, `#2580`, `#2586`).
public struct WebA11yMirrorAria: Sendable, Equatable, Hashable {
    public var multiselectable: Bool = false
    public var required: Bool = false
    public var multiline: Bool = false
    public var readOnly: Bool = false
    public var invalid: Bool = false
    public var roleDescription: String? = nil
    public var placeholder: String? = nil
    public var hasPopup: HasPopup? = nil
    public var orientation: Orientation? = nil
    public var autoComplete: AutoComplete? = nil
    public var current: Current? = nil
    public var controls: String? = nil
    public var owns: String? = nil
    public var rowCount: Int? = nil
    public var columnCount: Int? = nil
    public var rowIndex: Int? = nil
    public var columnIndex: Int? = nil
    public var listStart: Int? = nil

    public init() {}
}

/// Inline text / link run inside a mirrored paragraph (`runtime/web/a11y/text.rs`).
public struct WebA11yRun: Sendable, Equatable, Hashable {
    public var text: String
    public var href: String?
    public var path: String?
    public var link: Int?
    public var description: String?
    /// Optional `[x, y, w, h]` box in CSS pixels relative to the parent item's content origin
    /// (set for `positionedText` lines and inline links, upstream 4713dca96).
    public var rect: [Float]?

    public init(text: String, href: String? = nil, path: String? = nil, link: Int? = nil, description: String? = nil,
                rect: [Float]? = nil) {
        self.text = text
        self.href = href
        self.path = path
        self.link = link
        self.description = description
        self.rect = rect
    }

    public var isPlain: Bool { href == nil && path == nil && link == nil && rect == nil }
}

/// Flat semantic mirror item keyed by `"{tag}:{path}"` (with `\u{001F}{customAction}` suffix when present).
public struct WebA11yMirrorItem: Sendable, Equatable {
    public var kind: String
    public var path: String
    public var rect: [Float]
    public var fontSize: Float = 0
    public var level: UInt32? = nil
    public var expanded: Bool? = nil
    public var text: String = ""
    public var runs: [WebA11yRun] = []
    public var tag: String? = nil
    public var role: String? = nil
    public var parent: Int? = nil
    public var id: String? = nil
    public var href: String? = nil
    public var selectable: Bool = false
    public var description: String = ""
    public var value: String = ""
    public var pressed: String? = nil
    public var selected: Bool? = nil
    public var checked: String? = nil
    /// 1-based `(position, size)`; a `nil` size (unknown virtual total, upstream 42b15002b)
    /// serializes as `-1` (`aria-setsize="-1"`).
    public var setPosition: (Int, Int?)? = nil
    public var live: String? = nil
    public var range: [Double]? = nil
    public var valueText: String = ""
    public var disabled: Bool = false
    public var busy: Bool = false
    public var scroll: [Float]? = nil
    public var aria = WebA11yMirrorAria()
    public var dir: String? = nil
    public var customAction: String? = nil
    /// Test selector identifier (`El.testId`, upstream 320e59160).
    public var testId: String? = nil
    /// Secure password textbox marker (`sec: true` in web automation mode; value stays empty).
    public var secure: Bool = false

    public init(kind: String, path: String, rect: [Float]) {
        self.kind = kind
        self.path = path
        self.rect = rect
    }

    public var htmlTag: String {
        switch kind {
        case "group", "textbox": return tag ?? "div"
        case "heading": return "h\(level ?? 2)"
        case "button": return "button"
        case "link": return "a"
        case "image", "progressbar", "scroll_x": return "div"
        default: return "p"
        }
    }

    public var domKey: String {
        if let ca = customAction {
            return "\(htmlTag):\(path)\u{001F}\(ca)"
        }
        return "\(htmlTag):\(path)"
    }

    public static func == (lhs: WebA11yMirrorItem, rhs: WebA11yMirrorItem) -> Bool {
        lhs.kind == rhs.kind && lhs.path == rhs.path && lhs.rect == rhs.rect
            && lhs.fontSize == rhs.fontSize && lhs.level == rhs.level && lhs.expanded == rhs.expanded
            && lhs.text == rhs.text && lhs.runs == rhs.runs && lhs.tag == rhs.tag && lhs.role == rhs.role
            && lhs.parent == rhs.parent && lhs.id == rhs.id && lhs.href == rhs.href
            && lhs.selectable == rhs.selectable && lhs.description == rhs.description && lhs.value == rhs.value
            && lhs.pressed == rhs.pressed && lhs.selected == rhs.selected && lhs.checked == rhs.checked
            && lhs.setPosition?.0 == rhs.setPosition?.0 && lhs.setPosition?.1 == rhs.setPosition?.1
            && lhs.live == rhs.live && lhs.range == rhs.range && lhs.valueText == rhs.valueText
            && lhs.disabled == rhs.disabled && lhs.busy == rhs.busy && lhs.scroll == rhs.scroll
            && lhs.aria == rhs.aria && lhs.dir == rhs.dir && lhs.customAction == rhs.customAction
            && lhs.testId == rhs.testId && lhs.secure == rhs.secure
    }
}

/// Keyed incremental patch state (`runtime/web/a11y/patch.rs::PatchState`).
public struct WebA11yPatchState: Sendable {
    private var sent: [String: WebA11yMirrorItem] = [:]
    private var orders: [String: [String]] = [:]
    private var rootDir: String?
    private var rootLang: String?

    public init() {}

    @inline(__always)
    private static func cleanZero(_ v: Float) -> Float { v == 0 ? 0 : v }

    @inline(__always)
    private static func round1(_ v: Float) -> Float { (v * 10).rounded() / 10 }

    /// Computes compact `{ "p": 1, "dir"?, "lang"?, "d"?, "u"?, "o"? }` diff JSON against previous state.
    public mutating func diff(
        items: [WebA11yMirrorItem],
        rootDir nextRootDir: String? = nil,
        rootLang nextRootLang: String?? = nil
    ) -> [String: Any]? {
        let keys = items.map(\.domKey)
        var newSent: [String: WebA11yMirrorItem] = [:]
        newSent.reserveCapacity(items.count)
        var newOrders: [String: [String]] = [:]
        var keyParent: [String: String] = [:]
        var upsertOrder: [String] = []
        upsertOrder.reserveCapacity(items.count)

        for (idx, raw) in items.enumerated() {
            let key = keys[idx]
            let parentKey = raw.parent.map { keys[$0] } ?? ""
            let parentOrigin: (Float, Float) = raw.parent.map { p in
                let r = items[p].rect
                return (r.count > 0 ? r[0] : 0, r.count > 1 ? r[1] : 0)
            } ?? (0, 0)
            var normalized = raw
            normalized.parent = nil
            if raw.rect.count == 4 {
                normalized.rect = [
                    Self.cleanZero(Self.round1(raw.rect[0] - parentOrigin.0)),
                    Self.cleanZero(Self.round1(raw.rect[1] - parentOrigin.1)),
                    Self.cleanZero(raw.rect[2]),
                    Self.cleanZero(raw.rect[3]),
                ]
            }
            if let oldParent = keyParent.updateValue(parentKey, forKey: key) {
                newOrders[oldParent]?.removeAll { $0 == key }
            } else {
                upsertOrder.append(key)
            }
            newSent[key] = normalized
            newOrders[parentKey, default: []].append(key)
        }

        let removed = sent.keys.filter { newSent[$0] == nil }.sorted()
        var upserts: [[String: Any]] = []
        for key in upsertOrder {
            guard let next = newSent[key], sent[key] != next else { continue }
            upserts.append(Self.serialize(next))
        }
        var changedOrders: [String: [String]] = [:]
        for (parentKey, children) in newOrders where orders[parentKey] != children {
            changedOrders[parentKey] = children
        }

        sent = newSent
        orders = newOrders

        let dirChanged = nextRootDir != nil && rootDir != nextRootDir
        if let nextRootDir { rootDir = nextRootDir }
        let langChanged: Bool
        if let nextRootLang {
            langChanged = rootLang != nextRootLang
            rootLang = nextRootLang
        } else {
            langChanged = false
        }

        if removed.isEmpty && upserts.isEmpty && changedOrders.isEmpty && !dirChanged && !langChanged {
            return nil
        }
        var patch: [String: Any] = ["p": 1]
        if dirChanged, let nextRootDir { patch["dir"] = nextRootDir }
        if langChanged, let nextRootLang { patch["lang"] = nextRootLang ?? "" }
        if !removed.isEmpty { patch["d"] = removed }
        if !upserts.isEmpty { patch["u"] = upserts }
        if !changedOrders.isEmpty { patch["o"] = changedOrders }
        return patch
    }

    private static func serialize(_ item: WebA11yMirrorItem) -> [String: Any] {
        var obj: [String: Any] = [
            "k": item.kind,
            "p": item.path,
            "r": item.rect,
        ]
        if item.fontSize != 0 { obj["s"] = item.fontSize }
        if let l = item.level { obj["l"] = l }
        if let x = item.expanded { obj["x"] = x }
        if !item.text.isEmpty { obj["t"] = item.text }
        if !item.description.isEmpty { obj["d"] = item.description }
        if !item.value.isEmpty { obj["v"] = item.value }
        if let pr = item.pressed { obj["pr"] = pr }
        if let se = item.selected { obj["se"] = se }
        if let c = item.checked { obj["c"] = c }
        if let n = item.setPosition { obj["n"] = [n.0, n.1 ?? -1] }
        if let lv = item.live { obj["lv"] = lv }
        if let rg = item.range { obj["rg"] = rg }
        if !item.valueText.isEmpty { obj["vt"] = item.valueText }
        if item.disabled { obj["dis"] = true }
        if item.busy { obj["b"] = true }
        if let g = item.tag { obj["g"] = g }
        if let o = item.role { obj["o"] = o }
        if let id = item.id { obj["i"] = id }
        if let h = item.href { obj["h"] = h }
        if item.selectable { obj["e"] = true }
        if let sc = item.scroll { obj["sc"] = sc }
        if item.aria.multiselectable { obj["ms"] = true }
        if item.aria.required { obj["rq"] = true }
        if item.aria.multiline { obj["ml"] = true }
        if item.aria.readOnly { obj["ro"] = true }
        if item.aria.invalid { obj["inv"] = true }
        if let rd = item.aria.roleDescription { obj["rd"] = rd }
        if let ph = item.aria.placeholder { obj["ph"] = ph }
        if let hp = item.aria.hasPopup { obj["hp"] = hp.rawValue }
        if let or = item.aria.orientation { obj["or"] = or.rawValue }
        if let ac = item.aria.autoComplete { obj["ac"] = ac.rawValue }
        if let cu = item.aria.current { obj["cu"] = cu.rawValue }
        if let ct = item.aria.controls { obj["ct"] = ct }
        if let ow = item.aria.owns { obj["ow"] = ow }
        if let rc = item.aria.rowCount { obj["rc"] = rc }
        if let cc = item.aria.columnCount { obj["cc"] = cc }
        if let ri = item.aria.rowIndex { obj["ri"] = ri }
        if let ci = item.aria.columnIndex { obj["ci"] = ci }
        if let st = item.aria.listStart { obj["st"] = st }
        if let dir = item.dir { obj["dir"] = dir }
        if let ca = item.customAction { obj["ca"] = ca }
        if let ti = item.testId { obj["ti"] = ti }
        if item.secure { obj["sec"] = true }
        if !item.runs.isEmpty {
            obj["u"] = item.runs.map { r -> [String: Any] in
                var ro: [String: Any] = ["t": r.text]
                if let h = r.href { ro["h"] = h }
                if let p = r.path { ro["p"] = p }
                if let i = r.link { ro["i"] = i }
                if let d = r.description { ro["d"] = d }
                if let rect = r.rect { ro["r"] = rect }
                return ro
            }
        }
        return obj
    }
}

#if os(WASI)
@MainActor @_cdecl("rune_web_enable_accessibility_patches")
func runeWebEnableAccessibilityPatches() { RuneWebReactor.session?.enableAccessibilityPatches() }

@MainActor @_cdecl("rune_web_accessibility")
func runeWebAccessibility() -> Int {
    let delay = RuneWebReactor.session?.deferredAccessibility() ?? 0
    return delay == 0 ? runeWebFlushAccessibility() : delay
}

@MainActor @_cdecl("rune_web_flush_accessibility")
func runeWebFlushAccessibility() -> Int {
    guard let data = RuneWebReactor.session?.takeAccessibility(),
          let bytes = RuneWebReactor.reserve(data.count) else { return 0 }
    data.copyBytes(to: bytes.assumingMemoryBound(to: UInt8.self), count: data.count)
    return data.count
}
#endif
