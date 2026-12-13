import Foundation
import RuneMotion

// MARK: - Snapshot Across Retries (`rune::memo::snapshot`)

/// Deprecated no-op handle kept for source compatibility; `MemoSnapshot` scopes strictly per commit (`memo::snapshot`).
public final class MemoSnapshotHistory: @unchecked Sendable {
    public init() {}
}

struct SnapshotKey: Hashable, @unchecked Sendable {
    let name: String
    let typeId: ObjectIdentifier
}

final class MemoSnapshotSession: @unchecked Sendable {
    var seenInCommit: [SnapshotKey: Any] = [:]

    func value<T>(key: String, current: T) -> T {
        let sk = SnapshotKey(name: key, typeId: ObjectIdentifier(T.self))
        if let frozen = seenInCommit[sk] as? T {
            return frozen
        }
        seenInCommit[sk] = current
        return current
    }
}

/// Scoped snapshot state across settle retries within a single commit (`rune::memo::snapshot`).
public enum MemoSnapshot {
    @TaskLocal static var currentSession: MemoSnapshotSession?

    /// Runs `body` inside a fresh per-commit snapshot scope; freezes the first value seen per key for this commit only.
    public static func enter<R>(
        history: MemoSnapshotHistory? = nil,
        _ body: () throws -> R
    ) rethrows -> R {
        _ = history
        let session = MemoSnapshotSession()
        return try $currentSession.withValue(session, operation: body)
    }

    /// Freezes the first value seen for `key` within the active commit scope (`memo::snapshot`).
    public static func snapshot<T>(_ key: String, _ value: T) -> T {
        guard let session = currentSession else { return value }
        return session.value(key: key, current: value)
    }
}

/// Free function matching `rune::memo::snapshot`.
public func snapshot<T>(_ key: String, _ value: T) -> T {
    MemoSnapshot.snapshot(key, value)
}

// MARK: - Memo Scope & Geometry Reads (`rune::memo`)

/// Cached layout & caret geometry exposed to `Cx.layout`, `Cx.layoutSize`, `Cx.windowLayout`, and `Cx.caret`.
public struct MemoElementGeometry: Sendable, Equatable {
    public var rect: MotionRect
    public var windowRect: MotionRect
    public var caretRect: MotionRect?
    public var selectionBoxes: [[Float]]?
    public var anchorPlacement: (side: Side, align: Align)?
    public var fieldSelectionBoxes: [[Float]]?

    public init(
        rect: MotionRect,
        windowRect: MotionRect? = nil,
        caretRect: MotionRect? = nil,
        selectionBoxes: [[Float]]? = nil,
        anchorPlacement: (side: Side, align: Align)? = nil,
        fieldSelectionBoxes: [[Float]]? = nil
    ) {
        self.rect = rect
        self.windowRect = windowRect ?? rect
        self.caretRect = caretRect
        self.selectionBoxes = selectionBoxes
        self.anchorPlacement = anchorPlacement
        self.fieldSelectionBoxes = fieldSelectionBoxes
    }

    public static func == (lhs: MemoElementGeometry, rhs: MemoElementGeometry) -> Bool {
        lhs.rect == rhs.rect
            && lhs.windowRect == rhs.windowRect
            && lhs.caretRect == rhs.caretRect
            && lhs.selectionBoxes == rhs.selectionBoxes
            && lhs.anchorPlacement?.side == rhs.anchorPlacement?.side
            && lhs.anchorPlacement?.align == rhs.anchorPlacement?.align
            && lhs.fieldSelectionBoxes == rhs.fieldSelectionBoxes
    }
}

/// Shared by the memo builders and dependency checks in a single synchronous layout pass.
final class MemoGeometry {
    enum Query: Hashable {
        case layout(String)
        case window(String)
        case caret(String)
    }

    private let resolve: (Query) -> MotionRect?
    private let selection: () -> [[Float]]?
    private let resolveAnchor: (String) -> (Side, Align)?
    private let resolveFieldSelection: (String) -> [[Float]]?
    private var answers: [Query: MotionRect?] = [:]
    private var anchorAnswers: [String: (Side, Align)?] = [:]
    private var fieldSelectionAnswers: [String: [[Float]]?] = [:]
    private lazy var selectionAnswer = selection()
    /// The `Cx.windowSize` a memo's `.windowSize` read is checked against (`Seen::window_size`);
    /// `nil` outside a runtime.
    var windowSize: Vec2?
    var viewportMetrics: ViewportMetrics?
    var wallClock: ViewWallClock?

    func withWallClock(_ clock: ViewWallClock) -> Self {
        wallClock = clock
        return self
    }
    var pixelScale: Float = 1

    /// Sets the window size reads are checked against and returns `self` (`61151c174`).
    @discardableResult
    func withWindowSize(_ size: Vec2, metrics: ViewportMetrics? = nil, scale: Float = 1) -> MemoGeometry {
        pixelScale = max(1, scale)
        viewportMetrics = metrics ?? ViewportMetrics(windowSize: size)
        windowSize = size
        return self
    }

    init(
        resolve: @escaping (Query) -> MotionRect?,
        selection: @escaping () -> [[Float]]?,
        anchorPlacement: @escaping (String) -> (Side, Align)? = { _ in nil },
        fieldSelection: @escaping (String) -> [[Float]]? = { _ in nil }
    ) {
        self.resolve = resolve
        self.selection = selection
        self.resolveAnchor = anchorPlacement
        self.resolveFieldSelection = fieldSelection
    }

    convenience init(_ geometry: [String: MemoElementGeometry] = [:]) {
        self.init(
            resolve: { query in
                switch query {
                case .layout(let key): return geometry[key]?.rect
                case .window(let key): return geometry[key]?.windowRect
                case .caret(let key): return geometry[key]?.caretRect
                }
            },
            selection: { geometry[MemoScope.selectionRectsKey]?.selectionBoxes },
            anchorPlacement: { key in
                guard let p = geometry[key]?.anchorPlacement else { return nil }
                return (p.side, p.align)
            },
            fieldSelection: { key in geometry[key]?.fieldSelectionBoxes }
        )
    }

    subscript(_ query: Query) -> MotionRect? {
        if let answer = answers[query] { return answer }
        let answer = resolve(query)
        answers.updateValue(answer, forKey: query)
        return answer
    }

    func anchorPlacement(for key: String) -> (Side, Align)? {
        if let answer = anchorAnswers[key] { return answer }
        let answer = resolveAnchor(key)
        anchorAnswers.updateValue(answer, forKey: key)
        return answer
    }

    func fieldSelection(for key: String) -> [[Float]]? {
        if let answer = fieldSelectionAnswers[key] { return answer }
        let answer = resolveFieldSelection(key)
        fieldSelectionAnswers.updateValue(answer, forKey: key)
        return answer
    }

    var selectionBoxes: [[Float]]? { selectionAnswer }
}

/// Dynamic dependency recorded inside a `memo` or `region` build (`rune::memo::Read`).
public enum MemoRead: Sendable, Equatable {
    case layout(key: String, rect: MotionRect?)
    case layoutWith(key: String, tag: UInt64, matchesRect: @Sendable (MotionRect?) -> Bool)
    case windowLayout(key: String, rect: MotionRect?)
    case windowLayoutWith(key: String, tag: UInt64, matchesRect: @Sendable (MotionRect?) -> Bool)
    case layoutSize(key: String, size: Vec2?)
    case anchorPlacement(key: String, side: Side?, align: Align?)
    case caret(key: String, rect: MotionRect?)
    case selectionRects(boxes: [[Float]])
    case fieldSelectionRects(key: String, boxes: [[Float]])
    case tracked(cellId: UInt64, version: UInt64)

    @_disfavoredOverload
    public static func tracked(cellId: UInt32, version: UInt64) -> Self {
        .tracked(cellId: UInt64(cellId), version: version)
    }

    /// A `Cx.windowSize` read, and the content size in view points it returned (`61151c174`).
    case windowSize(width: Float, height: Float)
    case windowWidth(Float)
    case windowHeight(Float)
    case visibleViewport(SIMD4<Float>)
    case unoccludedViewportSize(Vec2)
    case keyboardResizesViewport(Bool)
    case clockGeneration(UInt64)
    case wallWake(Duration)

    internal var readsWindowMetrics: Bool { !windowAxes.isEmpty }

    internal var windowAxes: WindowReadAxes {
        switch self {
        case .windowWidth: return .width
        case .windowHeight: return .height
        case .windowSize, .visibleViewport, .unoccludedViewportSize, .keyboardResizesViewport: return .both
        default: return []
        }
    }

    public static func == (lhs: MemoRead, rhs: MemoRead) -> Bool {
        switch (lhs, rhs) {
        case let (.layout(k1, r1), .layout(k2, r2)): return k1 == k2 && r1 == r2
        case let (.layoutWith(k1, t1, _), .layoutWith(k2, t2, _)): return k1 == k2 && t1 == t2
        case let (.windowLayout(k1, r1), .windowLayout(k2, r2)): return k1 == k2 && r1 == r2
        case let (.windowLayoutWith(k1, t1, _), .windowLayoutWith(k2, t2, _)): return k1 == k2 && t1 == t2
        case let (.layoutSize(k1, s1), .layoutSize(k2, s2)): return k1 == k2 && s1 == s2
        case let (.anchorPlacement(k1, s1, a1), .anchorPlacement(k2, s2, a2)): return k1 == k2 && s1 == s2 && a1 == a2
        case let (.caret(k1, r1), .caret(k2, r2)): return k1 == k2 && r1 == r2
        case let (.selectionRects(b1), .selectionRects(b2)): return b1 == b2
        case let (.fieldSelectionRects(k1, b1), .fieldSelectionRects(k2, b2)): return k1 == k2 && b1 == b2
        case let (.tracked(c1, v1), .tracked(c2, v2)): return c1 == c2 && v1 == v2
        case let (.clockGeneration(a), .clockGeneration(b)): return a == b
        case let (.wallWake(a), .wallWake(b)): return a == b
        case let (.visibleViewport(a), .visibleViewport(b)): return a == b
        case let (.unoccludedViewportSize(a), .unoccludedViewportSize(b)): return a == b
        case let (.keyboardResizesViewport(a), .keyboardResizesViewport(b)): return a == b
        case let (.windowWidth(a), .windowWidth(b)), let (.windowHeight(a), .windowHeight(b)): return a == b
        case let (.windowSize(w1, h1), .windowSize(w2, h2)): return w1 == w2 && h1 == h2
        default: return false
        }
    }

    public func matches(_ geometry: [String: MemoElementGeometry]) -> Bool {
        matches(MemoGeometry(geometry))
    }

    func matches(_ geometry: MemoGeometry) -> Bool {
        switch self {
        case .layout(let key, let prev):
            return Self.rectsMatch(prev, geometry[.layout(key)], tolerance: 0.5)
        case .layoutWith(let key, _, let matchesRect):
            return matchesRect(geometry[.layout(key)])
        case .windowLayout(let key, let prev):
            return Self.rectsMatch(prev, geometry[.window(key)], tolerance: 0.5)
        case .windowLayoutWith(let key, _, let matchesRect):
            return matchesRect(geometry[.window(key)])
        case .layoutSize(let key, let prev):
            return prev == geometry[.layout(key)]?.size
        case .anchorPlacement(let key, let side, let align):
            let cur = geometry.anchorPlacement(for: key)
            return cur?.0 == side && cur?.1 == align
        case .caret(let key, let prev):
            return prev == geometry[.caret(key)]
        case .selectionRects(let boxes):
            let next = geometry.selectionBoxes ?? []
            return !SelectionRectsMath.boxesMoved(boxes, next)
        case .fieldSelectionRects(let key, let boxes):
            let next = geometry.fieldSelection(for: key) ?? []
            return !SelectionRectsMath.boxesMoved(boxes, next)
        case .tracked(let cellId, let recordedVer):
            return recordedVer != .max && TrackedIDGenerator.version(for: cellId) == recordedVer
        case .clockGeneration(let generation):
            return geometry.wallClock.map { $0.generation == generation } ?? true
        case .wallWake(let deadline):
            return geometry.wallClock.map { $0.now < deadline } ?? true
        case .visibleViewport(let rect):
            return geometry.viewportMetrics.map { $0.visible == rect } ?? true
        case .unoccludedViewportSize(let size):
            return geometry.viewportMetrics.map { $0.unoccluded == size } ?? true
        case .keyboardResizesViewport(let resizes):
            return geometry.viewportMetrics.map { $0.keyboardResizes == resizes } ?? true
        case .windowWidth(let width): return geometry.windowSize.map { $0.x == width } ?? true
        case .windowHeight(let height): return geometry.windowSize.map { $0.y == height } ?? true
        case .windowSize(let width, let height):
            // `Seen::window_size == size`; geometry built outside a runtime knows no window.
            guard let seen = geometry.windowSize else { return true }
            return seen.x == width && seen.y == height
        }
    }

    private static func rectsMatch(_ a: MotionRect?, _ b: MotionRect?, tolerance: Float) -> Bool {
        switch (a, b) {
        case (.none, .none):
            return true
        case (.some(let ra), .some(let rb)):
            return abs(ra.left - rb.left) <= tolerance
                && abs(ra.top - rb.top) <= tolerance
                && abs(ra.right - rb.right) <= tolerance
                && abs(ra.bottom - rb.bottom) <= tolerance
        default:
            return false
        }
    }

    internal func sameTarget(as other: MemoRead) -> Bool {
        switch (self, other) {
        case let (.layout(k1, _), .layout(k2, _)): return k1 == k2
        case let (.layoutWith(k1, _, _), .layoutWith(k2, _, _)): return k1 == k2
        case let (.windowLayout(k1, _), .windowLayout(k2, _)): return k1 == k2
        case let (.windowLayoutWith(k1, _, _), .windowLayoutWith(k2, _, _)): return k1 == k2
        case let (.layoutSize(k1, _), .layoutSize(k2, _)): return k1 == k2
        case let (.anchorPlacement(k1, _, _), .anchorPlacement(k2, _, _)): return k1 == k2
        case let (.caret(k1, _), .caret(k2, _)): return k1 == k2
        case (.selectionRects, .selectionRects), (.clockGeneration, .clockGeneration): return true
        case let (.wallWake(a), .wallWake(b)): return a == b
        case let (.fieldSelectionRects(k1, _), .fieldSelectionRects(k2, _)): return k1 == k2
        case let (.tracked(c1, _), .tracked(c2, _)): return c1 == c2
        case (.windowWidth, .windowWidth), (.windowHeight, .windowHeight),
             (.windowSize, .windowSize), (.visibleViewport, .visibleViewport),
             (.unoccludedViewportSize, .unoccludedViewportSize),
             (.keyboardResizesViewport, .keyboardResizesViewport): return true
        default: return false
        }
    }
}

enum MemoRegionWarningsStore {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var warnings: [String] = []

    static func recordIfMismatch<State>(id: String, reused: El<State>, rebuild: () -> El<State>) {
        #if DEBUG
        var fresh = rebuild()
        if !id.hasPrefix("cached:") && fresh.keyId == nil {
            fresh = fresh.key(id)
        }
        var a: [String] = []
        var b: [String] = []
        describeTree(reused, parent: "", into: &a)
        describeTree(fresh, parent: "", into: &b)
        let n = Swift.max(a.count, b.count)
        for i in 0..<n {
            let lhs = i < a.count ? a[i] : nil
            let rhs = i < b.count ? b[i] : nil
            if lhs != rhs {
                let prefix = "rune: region \"\(id)\" "
                lock.lock()
                if !warnings.contains(where: { $0.hasPrefix(prefix) }) {
                    let msg = "\(prefix)was reused, but building it again gives something else at element \(i): reused \(lhs.map { "\"\($0)\"" } ?? "(none)"), built \(rhs.map { "\"\($0)\"" } ?? "(none)"). It reads state that isn't Tracked."
                    warnings.append(msg)
                }
                lock.unlock()
                if let scope = MemoScope.current,
                   !scope.regionWarnings.contains(where: { $0.hasPrefix(prefix) }) {
                    let msg = "\(prefix)was reused, but building it again gives something else at element \(i): reused \(lhs.map { "\"\($0)\"" } ?? "(none)"), built \(rhs.map { "\"\($0)\"" } ?? "(none)"). It reads state that isn't Tracked."
                    scope.regionWarnings.append(msg)
                }
                break
            }
        }
        #endif
    }

    static func all() -> [String] {
        lock.lock()
        defer { lock.unlock() }
        return warnings
    }

    static func clear() {
        lock.lock()
        defer { lock.unlock() }
        warnings.removeAll()
    }

    private static func describeTree<State>(_ el: El<State>, parent: String, into out: inout [String]) {
        let keySeg = el.keyId ?? "#"
        let path = "\(parent)/\(keySeg)"
        let txtColorHex = el.textColor?.hex() ?? "default"
        let shownPlain = el.isSecure ? el.plainText.map { _ in "[redacted]" } : el.plainText
        let txtDesc = shownPlain.map { "\"\($0)\"(\(txtColorHex),\(el.textStyle.size)/\(el.textStyle.weight))" } ?? "none"
        let roleDesc = el.role.rawValue
        out.append("\(path) \(roleDesc) bg=\(el.background.hex()) op=\(el.opacity) size=(\(el.layout.width),\(el.layout.height)) txt=\(txtDesc)")
        for child in el.children {
            describeTree(child, parent: path, into: &out)
        }
    }
}

final class MemoBuildScope: @unchecked Sendable {
    let cache: MemoCache
    let envHash: UInt64
    let geometry: MemoGeometry
    let pass: UInt64
    // Shared across the row's nested memos but never part of an
    // element's authored key. Defer encoding until a memo is requested.
    var virtualRow: (list: String, key: String)?
    var prefixStack: [String] = []
    var seenScopedIds: Set<MemoEntryID> = []
    fileprivate var cachedSlotIndex: [MemoDigestScope: Int] = [:]
    var readFrames: [MemoReadSet] = []
    var topLevelReads = MemoReadSet()
    var recordWebRows = false
    var nestedFrames: [[MemoEntryID]] = []
    var allTouchedScopedIds: Set<MemoEntryID> = []
    var regionWarnings: [String] = []
    // An explicit stale-memo probe must rebuild every descendant. The
    // automatic region check verifies only the region's own inputs and
    // respects the version boundary of any nested named memo.
    enum VerificationPass { case normal, checkRegionInputs, rebuild }
    var verificationPass = VerificationPass.normal
    var isVerificationDryRun: Bool {
        get { verificationPass != .normal }
        set { verificationPass = newValue ? .rebuild : .normal }
    }
    var sawPortal = false
    #if DEBUG
    let threadVerification = MemoThreadVerification.current
    var verificationState: Any?
    #endif
    /// A `Cx.windowSize` read was made or replayed in this scope (`Replayed::window_size`).
    var windowReadAxes: WindowReadAxes = []

    init(cache: MemoCache, envHash: UInt64, geometry: MemoGeometry, pass: UInt64) {
        self.cache = cache
        self.envHash = envHash
        self.geometry = geometry
        self.pass = pass
    }

    func scopedId(for id: String) -> String {
        let local: String
        if prefixStack.isEmpty { local = id }
        else if prefixStack.count == 1 { local = prefixStack[0] + "/" + id }
        else { local = (prefixStack + [id]).joined(separator: "/") }
        guard let row = virtualRow else { return local }
        // Keep the exact UTF-8 scoped key, including separators in authored
        // list and row keys, outside the user-visible memo namespace.
        let owner = "\(row.list.utf8.count):\(row.list):\(row.key)"
        return "\0v\(owner.utf8.count):\(owner)/\(local)"
    }

    func resetForVirtualRow() {
        virtualRow = nil
        windowReadAxes = []
        sawPortal = false
        prefixStack.removeAll(keepingCapacity: true)
        seenScopedIds.removeAll(keepingCapacity: true)
        cachedSlotIndex.removeAll(keepingCapacity: true)
        readFrames.removeAll(keepingCapacity: true)
        topLevelReads.removeAll(keepingCapacity: true)
        nestedFrames.removeAll(keepingCapacity: true)
        allTouchedScopedIds.removeAll(keepingCapacity: true)
        regionWarnings.removeAll(keepingCapacity: true)
    }

    /// A patched view or virtual row may throw after creating memos. Rewind
    /// only its scope so the startup builder can use the very same IDs. The
    /// ordinary view path never needs to take a checkpoint.
    func attemptingHotBuild<R>(_ body: () throws -> R) rethrows -> R {
        let seen = seenScopedIds
        let touched = allTouchedScopedIds
        let slots = cachedSlotIndex
        let reads = readFrames
        let topReads = topLevelReads
        let nested = nestedFrames
        let warnings = regionWarnings
        let portal = sawPortal
        let size = windowReadAxes
        let tracked = TrackedRecorder.pause()
        TrackedRecorder.resume(tracked)
        do {
            return try body()
        } catch {
            for id in allTouchedScopedIds.subtracting(touched) { cache.invalidateEntry(id) }
            seenScopedIds = seen
            allTouchedScopedIds = touched
            cachedSlotIndex = slots
            readFrames = reads
            topLevelReads = topReads
            nestedFrames = nested
            regionWarnings = warnings
            sawPortal = portal
            windowReadAxes = size
            TrackedRecorder.resume(tracked)
            throw error
        }
    }

    func record(_ read: MemoRead) {
        if case .wallWake(let deadline) = read, !isVerificationDryRun {
            geometry.wallClock?.request(deadline)
        }
        windowReadAxes.formUnion(read.windowAxes)
        if case .tracked(let id, let version) = read {
            TrackedRecorder.record(id: id, version: version)
        }
        if readFrames.isEmpty {
            topLevelReads.immediate.append(read)
        } else {
            readFrames[readFrames.count - 1].immediate.append(read)
        }
    }

    func recordNested(_ childId: MemoEntryID) {
        guard !nestedFrames.isEmpty else { return }
        nestedFrames[nestedFrames.count - 1].append(childId)
    }
}

/// Active build scope and environment hashing for `memo`, `region`, and `Cx` layout reads.
public enum MemoScope {
    @TaskLocal static var current: MemoBuildScope?
    private static let lastWarningsLock = NSLock()
    nonisolated(unsafe) private static var lastWarnings: [String] = []

    static var activeCache: MemoCache? { current?.cache }
    public static var activeCacheObject: AnyObject? { current?.cache }
    static var activeEnvHash: UInt64 { current?.envHash ?? currentEnvironmentHash() }
    static var isInsideMemo: Bool { !(current?.readFrames.isEmpty ?? true) }

    public static func environmentHash(
        systemDark: Bool,
        pixelScale: Float,
        reducedMotion: Bool,
        srgbBlend: Bool,
        accent: Color? = nil,
        focusColor: Color? = nil,
        selectionColor: Color? = nil,
        chromeInsets: [Float] = [0, 0, 0, 0],
        scrollerOverlay: Bool = true,
        hoverNone: Bool = false,
        touchControls: Bool = false,
        safeAreaInsets: SIMD4<Float> = .zero,
        reducedTransparency: Bool = false,
        languagesGen: UInt64 = 0,
        pointerMode: UInt8 = 0,
        themeRevision: UInt64 = 0
    ) -> UInt64 {
        var h = Hasher()
        h.combine(systemDark)
        h.combine(pixelScale.bitPattern)
        h.combine(reducedMotion)
        h.combine(reducedTransparency)
        h.combine(languagesGen)
        h.combine(pointerMode)
        h.combine(themeRevision)
        h.combine(srgbBlend)
        h.combine(accent)
        h.combine(focusColor)
        h.combine(selectionColor)
        for v in chromeInsets { h.combine(v.bitPattern) }
        h.combine(scrollerOverlay)
        h.combine(hoverNone)
        h.combine(touchControls)
        h.combine(safeAreaInsets)
        return UInt64(bitPattern: Int64(h.finalize()))
    }

    static func currentEnvironmentHash() -> UInt64 {
        environmentHash(
            systemDark: true,
            pixelScale: 2.0,
            reducedMotion: false,
            srgbBlend: Theme.blendsSrgb()
        )
    }

    final class TouchedIdsBox {
        var ids: Set<MemoEntryID> = []
        var reads = MemoReadSet()
        var trackedReads = TrackedReads()
        var windowReadAxes: WindowReadAxes = []
    }

    /// Runs `body` inside an active `MemoScope` backed by `cache`.
    public static func enter<R>(
        cache: MemoCache,
        envHash: UInt64,
        geometry: [String: MemoElementGeometry] = [:],
        _ body: () throws -> R
    ) rethrows -> R {
        let pass = cache.advancePass()
        let scope = MemoBuildScope(cache: cache, envHash: envHash, geometry: MemoGeometry(geometry), pass: pass)
        defer {
            cache.setViewReads(scope.topLevelReads, pass: pass)
            lastWarningsLock.lock()
            lastWarnings = scope.regionWarnings
            lastWarningsLock.unlock()
        }
        return try $current.withValue(scope, operation: body)
    }

    static func enterCollectingTouched<R>(
        cache: MemoCache,
        envHash: UInt64,
        geometry: MemoGeometry = MemoGeometry(),
        touchedIdsOut: TouchedIdsBox,
        _ body: () throws -> R
    ) rethrows -> R {
        let pass = cache.advancePass()
        let scope = MemoBuildScope(cache: cache, envHash: envHash, geometry: geometry, pass: pass)
        defer {
            cache.setViewReads(scope.topLevelReads, pass: pass)
            lastWarningsLock.lock()
            lastWarnings = scope.regionWarnings
            lastWarningsLock.unlock()
            touchedIdsOut.ids = scope.allTouchedScopedIds
            touchedIdsOut.windowReadAxes = scope.windowReadAxes
        }
        return try $current.withValue(scope, operation: body)
    }

    /// Binds one reusable `MemoBuildScope` for an entire indexed virtual list pass so each
    /// row resets the active scope in place instead of pushing/popping `@TaskLocal` per row.
    static func withVirtualListScope<R>(
        cache: MemoCache,
        envHash: UInt64,
        geometry: MemoGeometry = MemoGeometry(),
        pass: UInt64,
        _ body: (MemoBuildScope) throws -> R
    ) rethrows -> R {
        let scope = MemoBuildScope(cache: cache, envHash: envHash, geometry: geometry, pass: pass)
        return try $current.withValue(scope) {
            try body(scope)
        }
    }

    /// Runs `body` inside an active `MemoScope` backed by `cache` reusing `pass` without advancing `passCounter`.
    static func enterVirtualRow<R>(
        cache: MemoCache,
        envHash: UInt64,
        geometry: MemoGeometry = MemoGeometry(),
        pass: UInt64,
        touchedIdsOut: TouchedIdsBox? = nil,
        _ body: () throws -> R
    ) rethrows -> R {
        let scope = MemoBuildScope(cache: cache, envHash: envHash, geometry: geometry, pass: pass)
        let (out, tracked): (R, TrackedReads) = try $current.withValue(scope) {
            try trackedReads(body)
        }
        if let touchedIdsOut {
            touchedIdsOut.ids = scope.allTouchedScopedIds
            touchedIdsOut.reads = scope.topLevelReads
            touchedIdsOut.trackedReads = tracked
            touchedIdsOut.windowReadAxes = scope.windowReadAxes
        }
        return out
    }

    static func recordedWarnings() -> [String] {
        lastWarningsLock.lock()
        defer { lastWarningsLock.unlock() }
        return lastWarnings
    }

    static func readLayout(_ key: String) -> [Float]? {
        let rect = current?.geometry[.layout(key)]
        current?.record(.layout(key: key, rect: rect))
        return rect.map { [$0.left, $0.top, $0.width, $0.height] }
    }

    static func readWindowLayout(_ key: String) -> [Float]? {
        let rect = current?.geometry[.window(key)]
        current?.record(.windowLayout(key: key, rect: rect))
        return rect.map { [$0.left, $0.top, $0.width, $0.height] }
    }

    static func peekLayoutRect(_ key: String, window: Bool) -> [Float]? {
        let rect = window ? current?.geometry[.window(key)] : current?.geometry[.layout(key)]
        return rect.map { [$0.left, $0.top, $0.width, $0.height] }
    }

    static func recordLayoutRead(_ read: MemoRead) {
        current?.record(read)
    }

    static func makeLayoutWithRead<T: Equatable>(
        _ key: String,
        window: Bool,
        rect: [Float]?,
        _ transform: @escaping ([Float]) -> T
    ) -> (read: MemoRead, value: T?) {
        let initial = rect.map(transform)
        let tag = MemoReadTag.next()
        let box = UncheckedMotionPredicateBox { nextRect in
            let next = nextRect.map { transform([$0.left, $0.top, $0.width, $0.height]) }
            return next == initial
        }
        let read: MemoRead = window
            ? .windowLayoutWith(key: key, tag: tag) { box.matches($0) }
            : .layoutWith(key: key, tag: tag) { box.matches($0) }
        return (read, initial)
    }

    static func readLayoutWith<T: Equatable & Sendable>(
        _ key: String,
        _ transform: @escaping @Sendable ([Float]) -> T,
        into reads: inout [MemoRead]
    ) -> T? {
        let rect = current?.geometry[.layout(key)]
        let initial = rect.map { transform([$0.left, $0.top, $0.width, $0.height]) }
        let tag = MemoReadTag.next()
        let entry: MemoRead = .layoutWith(key: key, tag: tag) { nextRect in
            let next = nextRect.map { transform([$0.left, $0.top, $0.width, $0.height]) }
            return next == initial
        }
        current?.record(entry)
        reads.append(entry)
        return initial
    }

    static func readLayoutWith<T: Equatable & Sendable>(
        _ key: String,
        _ transform: @escaping @Sendable ([Float]) -> T
    ) -> T? {
        var ignored: [MemoRead] = []
        return readLayoutWith(key, transform, into: &ignored)
    }

    static func readWindowLayoutWith<T: Equatable & Sendable>(
        _ key: String,
        _ transform: @escaping @Sendable ([Float]) -> T,
        into reads: inout [MemoRead]
    ) -> T? {
        let rect = current?.geometry[.window(key)]
        let initial = rect.map { transform([$0.left, $0.top, $0.width, $0.height]) }
        let tag = MemoReadTag.next()
        let entry: MemoRead = .windowLayoutWith(key: key, tag: tag) { nextRect in
            let next = nextRect.map { transform([$0.left, $0.top, $0.width, $0.height]) }
            return next == initial
        }
        current?.record(entry)
        reads.append(entry)
        return initial
    }

    static func readWindowLayoutWith<T: Equatable & Sendable>(
        _ key: String,
        _ transform: @escaping @Sendable ([Float]) -> T
    ) -> T? {
        var ignored: [MemoRead] = []
        return readWindowLayoutWith(key, transform, into: &ignored)
    }

    static func readLayoutSize(_ key: String) -> [Float]? {
        let size = current?.geometry[.layout(key)]?.size
        current?.record(.layoutSize(key: key, size: size))
        return size.map { [$0.x, $0.y] }
    }

    static func readCaret(_ key: String) -> [Float]? {
        let rect = current?.geometry[.caret(key)]
        current?.record(.caret(key: key, rect: rect))
        return rect.map { [$0.left, $0.top, $0.width, $0.height] }
    }

    static let selectionRectsKey = "\u{1}selection"

    /// Builds a subtree-scoped lookup key (`layout_read::scoped_key`).
    public static func scopedKey(_ scope: String, _ key: String) -> String {
        scope.isEmpty ? key : "\(scope)\u{0}\(key)"
    }

    static func readSelectionRects(fallback: [[Float]]) -> [[Float]] {
        let boxes = current?.geometry.selectionBoxes ?? fallback
        current?.record(.selectionRects(boxes: boxes))
        return boxes
    }

    static func readAnchorPlacement(_ key: String) -> (Side, Align)? {
        let placement = current?.geometry.anchorPlacement(for: key)
        current?.record(.anchorPlacement(key: key, side: placement?.0, align: placement?.1))
        return placement
    }

    static func readFieldSelectionRects(_ key: String, fallback: [[Float]]) -> [[Float]] {
        let boxes = current?.geometry.fieldSelection(for: key) ?? fallback
        current?.record(.fieldSelectionRects(key: key, boxes: boxes))
        return boxes
    }

    static func readLayoutIn(_ scope: String, _ key: String) -> [Float]? {
        readLayout(scopedKey(scope, key))
    }

    static func readLayoutInWith<T: Equatable & Sendable>(
        _ scope: String,
        _ key: String,
        _ transform: @escaping @Sendable ([Float]) -> T
    ) -> T? {
        readLayoutWith(scopedKey(scope, key), transform)
    }

    static func readLayoutSizeIn(_ scope: String, _ key: String) -> [Float]? {
        readLayoutSize(scopedKey(scope, key))
    }

    static func readWindowLayoutIn(_ scope: String, _ key: String) -> [Float]? {
        readWindowLayout(scopedKey(scope, key))
    }

    static func readWindowLayoutInWith<T: Equatable & Sendable>(
        _ scope: String,
        _ key: String,
        _ transform: @escaping @Sendable ([Float]) -> T
    ) -> T? {
        readWindowLayoutWith(scopedKey(scope, key), transform)
    }
}

private final class UncheckedMotionPredicateBox: @unchecked Sendable {
    private let fn: (MotionRect?) -> Bool

    init(_ fn: @escaping (MotionRect?) -> Bool) {
        self.fn = fn
    }

    func matches(_ nextRect: MotionRect?) -> Bool {
        fn(nextRect)
    }
}

private enum MemoReadTag {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var counter: UInt64 = 1

    static func next() -> UInt64 {
        lock.lock()
        defer { lock.unlock() }
        let out = counter
        counter &+= 1
        return out
    }
}

// MARK: - Free Layout Read Helpers & Cx Extensions

public func layoutRect(_ key: String) -> [Float]? {
    MemoScope.readLayout(key)
}

public func layoutWith<T: Equatable & Sendable>(
    _ key: String,
    _ transform: @escaping @Sendable ([Float]) -> T
) -> T? {
    MemoScope.readLayoutWith(key, transform)
}

public func layoutSize(_ key: String) -> [Float]? {
    MemoScope.readLayoutSize(key)
}

public func windowLayout(_ key: String) -> [Float]? {
    MemoScope.readWindowLayout(key)
}

public func windowLayoutWith<T: Equatable & Sendable>(
    _ key: String,
    _ transform: @escaping @Sendable ([Float]) -> T
) -> T? {
    MemoScope.readWindowLayoutWith(key, transform)
}

/// Subtree-scoped `layout(_:)` outside `Cx` (`rune::memo::layout_in`).
public func layoutIn(_ scope: String, _ key: String) -> [Float]? {
    MemoScope.readLayoutIn(scope, key)
}

/// Subtree-scoped `layoutWith(_:_:)` outside `Cx` (`rune::memo::layout_in_with`).
public func layoutInWith<T: Equatable & Sendable>(
    _ scope: String,
    _ key: String,
    _ transform: @escaping @Sendable ([Float]) -> T
) -> T? {
    MemoScope.readLayoutInWith(scope, key, transform)
}

/// Subtree-scoped `layoutSize(_:)` outside `Cx` (`rune::memo::layout_size_in`).
public func layoutSizeIn(_ scope: String, _ key: String) -> [Float]? {
    MemoScope.readLayoutSizeIn(scope, key)
}

/// Subtree-scoped `windowLayout(_:)` outside `Cx` (`rune::memo::window_layout_in`).
public func windowLayoutIn(_ scope: String, _ key: String) -> [Float]? {
    MemoScope.readWindowLayoutIn(scope, key)
}

/// Subtree-scoped `windowLayoutWith(_:_:)` outside `Cx` (`rune::memo::window_layout_in_with`).
public func windowLayoutInWith<T: Equatable & Sendable>(
    _ scope: String,
    _ key: String,
    _ transform: @escaping @Sendable ([Float]) -> T
) -> T? {
    MemoScope.readWindowLayoutInWith(scope, key, transform)
}

/// Resolved `(Side, Align)` placement of an anchored overlay outside `Cx` (`rune::memo::anchor_placement`).
public func anchorPlacement(_ key: String) -> (Side, Align)? {
    MemoScope.readAnchorPlacement(key)
}

public func caretRect(_ key: String) -> [Float]? {
    MemoScope.readCaret(key)
}

/// Active `El.selectable` line rects `[x, y, width, height]` inside a `memo` or view pass.
public func selectionRects() -> [[Float]] {
    MemoScope.readSelectionRects(fallback: [])
}

extension Cx {
    /// Last rendered `[x, y, width, height]` caret rect of text field `.key(key)`.
    public func caret(_ key: String) -> [Float]? {
        envState.reads.caretRead = true
        let scoped = MemoScope.readCaret(key)
        return caretRectForKey(envState.caret, key: key) ?? scoped
    }

    /// Line boxes `[x, y, width, height]` of the active `El.selectable` text selection in
    /// post-scroll window points (`Cx::selection_rects`). Triggers re-evaluation when boxes appear,
    /// disappear, or move by > 0.5 pt.
    public func selectionRects() -> [[Float]] {
        envState.reads.selectionRectsRead = true
        let boxes = MemoScope.isInsideMemo
            ? MemoScope.readSelectionRects(fallback: envState.selectionRects)
            : envState.selectionRects
        envState.reads.layoutReads.append(.selectionRects(boxes: boxes))
        return boxes
    }

    /// Registers `SelectionMark` slices saved via `SelectedText.mark()` so custom highlight boxes
    /// remain drawn after selection clears (`Cx::mark_texts`).
    public mutating func markTexts<Marks: Sequence>(_ marks: Marks) where Marks.Element == SelectionMark {
        envState.markedTexts.append(contentsOf: marks)
    }

    public mutating func markTexts(_ marks: [SelectionMark]) {
        guard !marks.isEmpty else { return }
        envState.markedTexts.append(contentsOf: marks)
    }
}

// MARK: - Digest, Cached, RegionWith & Warnings

/// Computes a deterministic 64-bit digest for `cached(_:build:)` (`memo::digest`).
public func memoDigest(_ parts: AnyHashable...) -> UInt64 {
    var h = Hasher()
    for p in parts { h.combine(p) }
    return UInt64(bitPattern: Int64(h.finalize()))
}

/// A two-lane digest for pure-data trees. Both lanes consume the original values, so callers
/// never have to reduce an existing pair to a single hash before memoizing it.
public func memoDigest128(_ parts: AnyHashable...) -> (UInt64, UInt64) {
    func hash(_ lane: UInt8) -> UInt64 {
        var hasher = Hasher()
        hasher.combine(lane)
        for part in parts { hasher.combine(part) }
        return UInt64(UInt(bitPattern: hasher.finalize()))
    }
    #if _pointerBitWidth(_32)
    return (hash(0) | hash(2) << 32, hash(1) | hash(3) << 32)
    #else
    return (hash(0), hash(1))
    #endif
}

/// Preserve the Swift one-lane overload independently of Rune's digest pairs.
internal enum CachedDigest: Hashable, Sendable {
    case single(UInt64)
    case pair(UInt64, UInt64)
}

/// A repeated digest is counted independently under each memo, retained region,
/// virtual row and parent cached occurrence. Hash components separately so
/// path separators and either end of a list/row tuple stay unambiguous.
internal struct MemoDigestScope: Hashable, Sendable {
    let parent: UInt64
    let digest: CachedDigest

    init(_ digest: CachedDigest, in scope: MemoBuildScope?) {
        self.digest = digest
        guard let scope, !scope.prefixStack.isEmpty || scope.virtualRow != nil else {
            parent = 0
            return
        }
        func hash(_ lane: UInt32) -> UInt64 {
            var hasher = Hasher()
            hasher.combine(lane)
            hasher.combine(scope.prefixStack)
            if let row = scope.virtualRow {
                hasher.combine(row.list)
                hasher.combine(row.key)
            }
            return UInt64(UInt(bitPattern: hasher.finalize()))
        }
        #if _pointerBitWidth(_32)
        parent = hash(0) | hash(1) << 32
        #else
        parent = hash(0)
        #endif
    }

    static func next(_ digest: CachedDigest) -> MemoEntryID {
        let scope = MemoScope.current
        let key = Self(digest, in: scope)
        let index = scope?.cachedSlotIndex[key] ?? 0
        scope?.cachedSlotIndex[key] = index + 1
        return .digest(key, occurrence: index)
    }
}

/// Both the live cache and the nested/virtual keep lists use this representation.
/// Warm digest lookups never render the numeric key as a string.
internal enum MemoEntryID: Hashable, Sendable, ExpressibleByStringLiteral {
    case named(String)
    case digest(MemoDigestScope, occurrence: Int)

    init(stringLiteral value: String) { self = .named(value) }

    var name: String? {
        guard case .named(let value) = self else { return nil }
        return value
    }

    var stringBytes: Int { name?.utf8.count ?? 0 }

    /// Used only while building a miss. A memo nested inside cached content
    /// needs a private path segment, hidden from public element identities.
    var childPathComponent: String {
        switch self {
        case .named(let value): return value
        case .digest(let key, let index):
            switch key.digest {
            case .single(let a): return "\0d\(a):\(index)"
            case .pair(let a, let b): return "\0p\(a):\(b):\(index)"
            }
        }
    }
}

/// Returns diagnostics recorded by `region` / `regionWith` during cached hits (`memo::region_warnings`).
public func regionWarnings() -> [String] {
    MemoRegionWarningsStore.all()
}

/// Clears accumulated `regionWarnings()` diagnostics.
public func clearRegionWarnings() {
    MemoRegionWarningsStore.clear()
}

/// Caches an `El<State>` subtree keyed by a 64-bit `digest`, preserving index paths across unkeyed siblings (`memo::cached`).
public func cached<State>(
    _ digest: UInt64,
    cache: MemoCache? = nil,
    build: () -> El<State>
) -> El<State> {
    let targetCache = cache ?? MemoScope.activeCache ?? .shared
    let key = CachedDigest.single(digest)
    return targetCache.getOrBuildMemo(
        rawId: "", numericId: MemoDigestScope.next(key), deps: key, build: build
    ).element
}

/// Caches a pure-data subtree by both digest lanes and its occurrence in the current pass.
/// Identical sibling digests retain independent entries and preserve authored element keys.
public func cached<State>(
    _ digest: (UInt64, UInt64),
    cache: MemoCache? = nil,
    build: () -> El<State>
) -> El<State> {
    let targetCache = cache ?? MemoScope.activeCache ?? .shared
    let key = CachedDigest.pair(digest.0, digest.1)
    return targetCache.getOrBuildMemo(
        rawId: "", numericId: MemoDigestScope.next(key), deps: key, build: build
    ).element
}

extension Runtime {
    /// Evicts cached memo entries matching `prefix` and schedules a view commit (`memo::evict_prefix`).
    public func invalidateMemos(byPrefix prefix: String) {
        memo.evictPrefix(prefix)
        markNeedsCommit()
    }

    /// Marks the tree dirty at the current clock. The next frame advances any new layout tracks
    /// through its elapsed time, as in Rust’s `invalidate()` followed by `frame(dt)`.
    /// Other windows observing the model also rebuild after an explicit
    /// invalidation, including changes inside a reference held by the model.
    public func invalidate() {
        invalidate(at: currentTime)
        if let peer = sharedStateLink as? SharedStatePeer<State> {
            peer.shared.notifyOthers(from: peer)
        }
    }

    /// Updates dark/light mode (`Runtime::set_system_dark`).
    public func setSystemDark(_ dark: Bool) {
        systemDark = dark
    }
}
