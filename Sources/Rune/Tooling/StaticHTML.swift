// crates/rune/src/runtime/web/export/snapshot.rs
import Foundation

public struct StaticHTMLOptions: Equatable, Sendable {
    public static let defaultMaxBytes = 512 * 1024
    public var maxBytes: Int
    /// When false, a secure subtree is replaced with an inert empty box.
    /// Its text, attributes and children are always redacted.
    public var excludeSecure: Bool
    public var includeScrollMetadata: Bool

    public init(maxBytes: Int = Self.defaultMaxBytes, excludeSecure: Bool = true, includeScrollMetadata: Bool = true) {
        self.maxBytes = maxBytes
        self.excludeSecure = excludeSecure
        self.includeScrollMetadata = includeScrollMetadata
    }

    public func maxBytes(_ limit: Int) -> Self {
        var copy = self
        copy.maxBytes = limit
        return copy
    }

    public func excludeSecure(_ exclude: Bool) -> Self {
        var copy = self
        copy.excludeSecure = exclude
        return copy
    }

    public func includeScrollMetadata(_ include: Bool) -> Self {
        var copy = self
        copy.includeScrollMetadata = include
        return copy
    }
}

public enum StaticHTMLError: Error, CustomStringConvertible, Equatable, Sendable {
    case empty
    case exceedsMaxBytes(actual: Int, maxBytes: Int)

    public var description: String {
        switch self {
        case .empty: return "no visible laid-out elements to snapshot"
        case let .exceedsMaxBytes(actual, limit):
            return "static HTML snapshot is \(actual) bytes, exceeding max_bytes cap of \(limit)"
        }
    }
}

/// A script-free first frame, ready for the same handoff as --html.
public struct StaticHTMLSnapshot: Equatable, Sendable {
    public let body: String
    public let css: String
    public let elementCount: Int
    public let viewport: Vec2
    public let scrollY: Float
    public let scrollX: [(path: String, offset: Float)]
    public let redactedSecureCount: Int

    static let styleOpen = "<style data-rune-static>"
    static let styleClose = "</style>"
    static var wrapperBytes: Int { styleOpen.utf8.count + styleClose.utf8.count }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.body == rhs.body && lhs.css == rhs.css && lhs.elementCount == rhs.elementCount &&
            lhs.viewport == rhs.viewport && lhs.scrollY == rhs.scrollY &&
            lhs.scrollX.elementsEqual(rhs.scrollX, by: ==) && lhs.redactedSecureCount == rhs.redactedSecureCount
    }

    public var byteLength: Int { styleTag().utf8.count + body.utf8.count }
    public func styleTag() -> String { Self.styleOpen + ToolingHTML.escapeStaticCSS(css) + Self.styleClose }
    public func toFragment() -> String { styleTag() + body }
    public func intoTemplate(_ template: String) -> String { ToolingHTML.fill(template: template, css: css, body: body) }
}

extension ToolingHTML {
    static func escapeStaticCSS(_ css: String) -> String {
        guard css.utf8.contains(where: { $0 == 60 || $0 == 0 || $0 == 10 || $0 == 13 }) else { return css }
        var escaped = ""
        escaped.reserveCapacity(css.utf8.count)
        for scalar in css.unicodeScalars {
            switch scalar.value {
            case 60: escaped += "\\3c "
            case 0, 10, 13: continue
            default: escaped.unicodeScalars.append(scalar)
            }
        }
        return escaped
    }
}

extension Tx {
    /// Capture the last committed scene during this transaction, in order
    /// with other reads. Use liveOnly() in a persistence-only callback.
    public mutating func snapshotStaticHTML<State>(
        _ options: StaticHTMLOptions = .init(),
        _ body: @escaping (inout State, Result<StaticHTMLSnapshot, StaticHTMLError>, inout Tx) -> Void
    ) {
        queuedReads.append(OrderedPickRead(.staticHTML(options) { value, result, tx in
            guard var state = value as? State else { return false }
            body(&state, result, &tx)
            value = state
            return true
        }))
    }

    public mutating func snapshotStaticHTMLErased(
        _ options: StaticHTMLOptions = .init(),
        _ body: @escaping (inout StateAccess, Result<StaticHTMLSnapshot, StaticHTMLError>, inout Tx) -> Void
    ) {
        queuedReads.append(OrderedPickRead(.staticHTML(options, Self.eraseRead(body))))
    }
}

extension AppHandle {
    public func snapshotStaticHTML(
        _ options: StaticHTMLOptions = .init(),
        _ body: @escaping (inout State, Result<StaticHTMLSnapshot, StaticHTMLError>, inout Tx) -> Void
    ) {
        updateIf { _, tx in
            tx.snapshotStaticHTML(options, body)
            return false
        }
    }
}

/// Check lower bounds before allocating rich-text markup. Once the
/// responsive rules are known, count the exact bytes of CSS and body.
final class HTMLSnapshotBudget {
    let options: StaticHTMLOptions
    let scrollAttribute: String
    var failure: StaticHTMLError?
    private var reserved: Int
    private var ruleBytes = 0
    var scrollX: [(path: String, offset: Float)] = []

    init(_ options: StaticHTMLOptions, scrollY: Float) {
        self.options = options
        self.scrollAttribute = options.includeScrollMetadata && scrollY > 0
            ? " data-rune-scroll-y=\"\(HTMLCSSExporter.num(scrollY))\"" : ""
        reserved = StaticHTMLSnapshot.wrapperBytes + HTMLPageExporter.baseCSS.utf8.count + scrollAttribute.utf8.count
    }

    private func check(_ count: Int) -> Bool {
        guard failure == nil else { return false }
        guard count <= options.maxBytes else {
            failure = .exceedsMaxBytes(actual: count, maxBytes: options.maxBytes)
            return false
        }
        return true
    }

    func fits(_ bytes: Int) -> Bool { check(reserved + bytes) }
    func reserve(_ bytes: Int) -> Bool {
        guard fits(bytes) else { return false }
        reserved += bytes
        return true
    }

    func addRule(name: String, text: String) {
        ruleBytes += 3 + name.utf8.count + ToolingHTML.escapeStaticCSS(text).utf8.count
    }

    func checkPage(body: String) -> Bool {
        check(StaticHTMLSnapshot.wrapperBytes + HTMLPageExporter.baseCSS.utf8.count + ruleBytes + body.utf8.count)
    }
}

extension Runtime {
    /// Read the current committed view. No frame, layout, poll or animation
    /// step runs as part of capturing a snapshot.
    public func snapshotStaticHTML(_ options: StaticHTMLOptions = .init()) throws(StaticHTMLError) -> StaticHTMLSnapshot {
        guard !flatNodes.isEmpty else { throw .empty }
        let scroll = pageScrollY.isFinite ? max(0, pageScrollY) : 0
        let budget = HTMLSnapshotBudget(options, scrollY: scroll)
        let tree = exportHTMLSnapshot(stageOnly: false, budget: budget)
        if let failure = budget.failure { throw failure }
        guard !tree.nodes.isEmpty else { throw .empty }
        let width: Float = viewport.x.isFinite && viewport.x > 0 ? viewport.x : 1
        let page = HTMLPageExporter.pageWithCount([(width, tree.nodes)], budget: budget)
        if let failure = budget.failure { throw failure }
        let snapshot = StaticHTMLSnapshot(body: page.body, css: page.css, elementCount: page.elementCount,
                                          viewport: viewport, scrollY: scroll, scrollX: budget.scrollX,
                                          redactedSecureCount: tree.omittedSecureNodes)
        let bytes = snapshot.byteLength
        guard bytes <= options.maxBytes else { throw .exceedsMaxBytes(actual: bytes, maxBytes: options.maxBytes) }
        return snapshot
    }
}

extension WebApp {
    /// Persist the complete first frame in the browser's localStorage.
    public static func storeStaticHTML(_ storageKey: String, _ snapshot: StaticHTMLSnapshot,
                                       in store: any StringStore = LocalStorage()) throws {
        guard !storageKey.isEmpty else { throw StringStoreError("static HTML storage key must not be empty") }
        try store.set(storageKey, value: snapshot.toFragment()).get()
    }

    public static func loadStaticHTML(_ storageKey: String, from store: any StringStore = LocalStorage()) -> String? {
        guard !storageKey.isEmpty, let value = try? store.get(storageKey).get(), !value.isEmpty else { return nil }
        return value
    }

    public static func clearStaticHTML(_ storageKey: String, from store: any StringStore = LocalStorage()) {
        guard !storageKey.isEmpty else { return }
        _ = store.remove(storageKey)
    }
}
