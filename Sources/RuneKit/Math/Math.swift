import Foundation
import Rune

// MARK: - Public Types (`crates/rune-kit/src/math/mod.rs`)

/// A rendered math bitmap ready to paint, with monotonic identity for memo keys.
public struct RenderedMath: Sendable {
    public let id: UInt64
    public let pixels: Pixels
    public let widthPt: Float
    public let heightPt: Float
    /// The baseline below the bitmap's top edge, in logical points.
    public let baselinePt: Float
    /// The clear safety margin around the ink, in logical points.
    public let marginPt: Float
    internal let byteLen: Int

    internal init(
        id: UInt64,
        pixels: Pixels,
        widthPt: Float,
        heightPt: Float,
        baselinePt: Float,
        marginPt: Float,
        byteLen: Int
    ) {
        self.id = id
        self.pixels = pixels
        self.widthPt = widthPt
        self.heightPt = heightPt
        self.baselinePt = baselinePt
        self.marginPt = marginPt
        self.byteLen = byteLen
    }
}

/// Non-blocking cache lookup status for a math formula.
public enum MathStatus: Sendable {
    case ready(RenderedMath)
    case pending
    case failed
}

/// Configuration for display math rendering (`KitMath.displayMath`).
public struct MathOptions: Sendable, Equatable, Hashable {
    public var bodyPt: Float
    public var ink: Color
    public var scale: Float
    public var wideFade: Float
    public var availWidth: Float?
    public var scrollWide: Bool

    public init(
        bodyPt: Float = 14.0,
        ink: Color = .white,
        scale: Float = 2.0,
        wideFade: Float = 24.0,
        availWidth: Float? = nil,
        scrollWide: Bool = false
    ) {
        self.bodyPt = bodyPt
        self.ink = ink
        self.scale = scale
        self.wideFade = wideFade
        self.availWidth = availWidth
        self.scrollWide = scrollWide
    }
}

public typealias Math = KitMath
public typealias MathClient = KitMath.Client

// MARK: - Runtime State & Worker

private final class MathRuntimeStore: @unchecked Sendable {
    static let shared = MathRuntimeStore()

    private let cacheLock = NSLock()
    private var cacheInitialized = false
    private var cacheStorage = MathCache()

    private let clientLock = NSLock()
    private var clients: [WeakClient] = []

    private let atomicLock = NSLock()
    private var generationValue: UInt64 = 0
    #if os(WASI)
    private var baseEpoch: UInt64 = 0
    var baseURLEpoch: UInt64 { atomicLock.withLock { baseEpoch } }
    func advanceBaseURL() { atomicLock.withLock { baseEpoch &+= 1 } }
    #endif
    private var nextIdValue: UInt64 = 1

    private let proofLock = NSLock()
    private var proofSandbox: MathSandbox?
    private var proofSandboxAttempted = false

    private struct WeakClient {
        weak var ref: KitMath.Client?
    }

    func generation() -> UInt64 {
        atomicLock.lock()
        let v = generationValue
        atomicLock.unlock()
        return v
    }

    func bumpGeneration() {
        atomicLock.lock()
        generationValue &+= 1
        atomicLock.unlock()
    }

    func nextId() -> UInt64 {
        atomicLock.lock()
        let id = nextIdValue
        nextIdValue &+= 1
        atomicLock.unlock()
        return id
    }

    func registerClient(_ client: KitMath.Client) {
        clientLock.lock()
        clients.removeAll { $0.ref == nil }
        clients.append(WeakClient(ref: client))
        clientLock.unlock()
    }

    func allClientsResting() -> Bool {
        clientLock.lock()
        clients.removeAll { $0.ref == nil }
        let live = clients.compactMap(\.ref)
        clientLock.unlock()
        return live.allSatisfy { $0.isResting }
    }

    func wakeAllClients() {
        clientLock.lock()
        clients.removeAll { $0.ref == nil }
        let live = clients.compactMap(\.ref)
        clientLock.unlock()
        for c in live {
            c.invokeWaker()
        }
    }

    func withCache<R>(_ body: (inout MathCache) -> R) -> R {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        cacheInitialized = true
        return body(&cacheStorage)
    }

    func withCacheIfInitialized<R>(_ body: (inout MathCache) -> R) -> R? {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        guard cacheInitialized else { return nil }
        return body(&cacheStorage)
    }

    func clearProofSandbox() {
        let dropped = proofLock.withLock {
            defer { proofSandbox = nil; proofSandboxAttempted = false }
            return proofSandbox
        }
        withExtendedLifetime(dropped) {}
    }

    func evalWireSync(_ source: String) -> [UInt8]? {
        proofLock.lock()
        defer { proofLock.unlock() }
        if !proofSandboxAttempted {
            proofSandboxAttempted = true
            proofSandbox = MathSandbox()
        }
        return proofSandbox?.evalWire(source)
    }

    func renderSync(_ source: String, bodyPt: Float, ink: Color, scale: Float) -> RenderedMath? {
        let trimmed = mathTrim(source)
        guard !trimmed.isEmpty && trimmed.utf8.count <= WasmSandboxLimits.maxInputBytes else {
            return nil
        }
        proofLock.lock()
        if !proofSandboxAttempted {
            proofSandboxAttempted = true
            proofSandbox = MathSandbox()
        }
        let rast = proofSandbox?.renderOne(trimmed, bodyPt: bodyPt, ink: ink, scale: scale)
        proofLock.unlock()
        guard let r = rast else { return nil }
        return RenderedMath(
            id: nextId(),
            pixels: r.pixels,
            widthPt: r.widthPt,
            heightPt: r.heightPt,
            baselinePt: r.baselinePt,
            marginPt: r.marginPt,
            byteLen: r.byteLen
        )
    }
}

// MARK: - Execution-Local Row Collector (WASI-safe)

internal final class MathExecutionRowsState {
    var collecting: [[(String, UInt64)]] = []
    var rows: MathRows { runtimeSlot { MathRows() }.value }
}

// MARK: - KitMath Public + Internal Facade

/// Sandboxed, off-UI-thread LaTeX math rendering for closed ```` ```latex ```` / ```` ```math ````
/// Markdown fences, `$$` paragraphs, and inline `$…$`, `\(…\)`, `$$…$$` (`rune_kit::math`).
public enum KitMath: Sendable {
    /// Sources a full worker queue refused, sent as it drains (each at most 16 KiB of TeX).
    internal static let maxWaiting = 1024
    /// Tight vertical padding around display math (on top of Markdown's block margins).
    internal static let displayPadY: Float = 2.0

    /// One window's (or view's) part in display math: its own wake when a render finishes, its own
    /// record of which finishes it has seen, and its say in when cached bitmaps may go.
    public final class Client: @unchecked Sendable {
        private let lock = NSLock()
        private var wakerCallback: (@Sendable () -> Void)?
        private var seen: UInt64
        private var resting: Bool = false

        public init() {
            self.seen = MathRuntimeStore.shared.generation()
            MathRuntimeStore.shared.registerClient(self)
        }

        /// This window's waker, called when a background render finishes.
        public func setWaker(_ waker: Waker) {
            lock.lock()
            wakerCallback = { [waker] in waker.wake() }
            lock.unlock()
        }

        /// Convenience closure overload for setting this window's wake callback.
        public func setWaker(_ wake: @escaping @Sendable () -> Void) {
            lock.lock()
            wakerCallback = wake
            lock.unlock()
        }

        /// True once after renders finished since this window last asked: its view should commit, so
        /// rows that drew those sources (and only those, `KitMath.version`) build again. Also sends
        /// renders a full worker queue held back.
        public func changed() -> Bool {
            KitMath.pumpWaiting()
            let now = MathRuntimeStore.shared.generation()
            lock.lock()
            let prev = seen
            seen = now
            lock.unlock()
            return prev != now
        }

        /// This window shows math again (after `rest()`).
        public func hold() {
            lock.lock()
            resting = false
            lock.unlock()
        }

        /// This window shows no math now. Cached bitmaps go only once every window rests: another
        /// window's rows still draw them.
        public func rest() {
            lock.lock()
            resting = true
            lock.unlock()
            if MathRuntimeStore.shared.allClientsResting() {
                let dropped = MathRuntimeStore.shared.withCacheIfInitialized { cache in
                    let dropped = cache.takeBitmaps()
                    let kept = Set(cache.entries.keys.map(\.source))
                    cache.finished.retain { kept.contains(TextUTF8Key($0)) }
                    return dropped
                }
                withExtendedLifetime(dropped) {}
                #if !os(WASI)
                MathBackgroundWorker.shared.requestRest()
                #endif
                MathRuntimeStore.shared.clearProofSandbox()
                MathRaster.clearFontStore()
            }
        }

        fileprivate var isResting: Bool {
            lock.lock()
            let r = resting
            lock.unlock()
            return r
        }

        fileprivate func invokeWaker() {
            lock.lock()
            let cb = wakerCallback
            lock.unlock()
            cb?()
        }
    }

    internal static var executionRows: MathExecutionRowsState {
        runeExecutionLocal(forKey: "rune.kit.math.rows", create: MathExecutionRowsState.init)
    }

    /// Builds `body` (a row of a host's own memo, under its `key`), noting which display math it
    /// drew that is still rendering, for `KitMath.version`.
    public static func collect<R>(_ key: String, _ body: () throws -> R) rethrows -> R {
        let state = executionRows
        let id = currentRuntimeId() ?? 0
        let rows = runtimeSlot { MathRows() }
        state.collecting.append([])
        let out: R
        do { out = try body() }
        catch {
            state.collecting.removeLast()
            throw error
        }
        var waiting = state.collecting.removeLast()
        if waiting.count > 1 {
            waiting.sort { lhs, rhs in
                if !TextUTF8Key.equalBytes(lhs.0, rhs.0) {
                    return lhs.0.utf8.lexicographicallyPrecedes(rhs.0.utf8)
                }
                return lhs.1 < rhs.1
            }
            var deduped: [(String, UInt64)] = []
            deduped.reserveCapacity(waiting.count)
            for item in waiting {
                if deduped.last.map({ !TextUTF8Key.equalBytes($0.0, item.0) }) ?? true {
                    deduped.append(item)
                }
            }
            waiting = deduped
        }
        if !state.collecting.isEmpty {
            state.collecting[state.collecting.count - 1].append(contentsOf: waiting)
        }
        rows.value.setWaiting(key, waiting, runtimeID: id)
        return out
    }

    /// The display-math version of the row `collect` built under `key`, for the host memo's key:
    /// it moves only when a source that row drew while it was still rendering finishes. A bitmap
    /// leaving the cache never moves it.
    public static func version(_ key: String) -> UInt64 {
        #if os(WASI)
        let epoch = MathRuntimeStore.shared.baseURLEpoch
        #else
        let epoch: UInt64 = 0
        #endif
        return version(key, baseURLEpoch: epoch)
    }

    static func version(_ key: String, baseURLEpoch: UInt64) -> UInt64 {
        let rows = runtimeSlot { MathRows() }
        let rowVersion = rows.value.version(key, runtimeID: currentRuntimeId() ?? 0) { waiting in
            MathRuntimeStore.shared.withCacheIfInitialized { cache in
                cache.finished.advance(&waiting)
            } ?? false
        }
        return rowVersion &+ ((baseURLEpoch << 32) | (baseURLEpoch >> 32))
    }

    /// Browser math fetches its guest and font pack from this directory on
    /// first use. The default is "math/". Native builds use package resources.
    public static func setWebMathBaseURL(_ baseURL: String) {
        #if os(WASI)
        let result = MathBrowserWorker.reactor.setBaseURL(baseURL, now: MathBrowserWorker.now)
        guard result.changed else { return }
        MathRaster.clearFontStore()
        let store = MathRuntimeStore.shared
        let cleared = store.withCacheIfInitialized { $0.clearFailed() } ?? false
        if result.hadPriorState || cleared {
            store.advanceBaseURL()
            notifyClients()
        }
        #endif
    }

    /// Whether a fenced code block's info-string language names display math (`latex` or `math`).
    public static func isMathFence(_ lang: String?) -> Bool {
        guard let l = lang else { return false }
        return l.utf8.count == 5 && asciiEqualsIgnoreCase(l, "latex")
            || l.utf8.count == 4 && asciiEqualsIgnoreCase(l, "math")
    }

    /// Fast ASCII check for whether `src` might contain a `latex` or `math` code fence.
    public static func mayHaveMathFence(_ src: String) -> Bool {
        guard src.contains("```") || src.contains("~~~") else {
            return false
        }
        return asciiContainsIgnoreCase(src, "latex") || asciiContainsIgnoreCase(src, "math")
    }

    /// Fast check for whether `src` might hold any math: a `latex` or `math` fence, or `$`, `\(` or `\[`.
    public static func mayHaveMath(_ src: String) -> Bool {
        mayHaveInlineMath(src) || mayHaveMathFence(src)
    }

    internal static func mayHaveInlineMath(_ src: String) -> Bool {
        src.contains("$") || src.contains("\\(") || src.contains("\\[")
    }

    /// The TeX of inline math as written (`$…$`, `\(…\)`, `$$…$$`): `$$` keeps display style, the
    /// others set text style, as KaTeX's inline mode does.
    internal static func inlineTex(_ raw: String) -> String? {
        let inner: Substring
        let display: Bool
        if raw.hasPrefix("$$") && raw.hasSuffix("$$") && raw.utf8.count >= 4 {
            let start = raw.index(raw.startIndex, offsetBy: 2)
            let end = raw.index(raw.endIndex, offsetBy: -2)
            inner = raw[start..<end]
            display = true
        } else if raw.hasPrefix("\\(") && raw.hasSuffix("\\)") && raw.utf8.count >= 4 {
            let start = raw.index(raw.startIndex, offsetBy: 2)
            let end = raw.index(raw.endIndex, offsetBy: -2)
            inner = raw[start..<end]
            display = false
        } else if raw.hasPrefix("$") && raw.hasSuffix("$") && raw.utf8.count >= 2 {
            let start = raw.index(after: raw.startIndex)
            let end = raw.index(before: raw.endIndex)
            inner = raw[start..<end]
            display = false
        } else {
            return nil
        }
        let trimmed = mathTrim(String(inner))
        guard !trimmed.isEmpty else { return nil }
        return display ? trimmed : "\\textstyle \(trimmed)"
    }

    /// `pollOrEnqueue` for inline math as written (`raw`, delimiters and all) at `bodyPt`.
    internal static func pollInline(_ raw: String, bodyPt: Float, ink: Color, scale: Float) -> MathStatus {
        guard let tex = inlineTex(raw) else { return .failed }
        return pollOrEnqueue(tex, bodyPt: bodyPt, ink: ink, scale: scale)
    }

    /// Whether `source` currently has a ready rendered math bitmap in the cache.
    internal static func isRendered(_ source: String) -> Bool {
        let trimmed = mathTrim(source)
        guard !trimmed.isEmpty else { return false }
        return MathRuntimeStore.shared.withCacheIfInitialized { cache in
            cache.renderedSrcs[TextUTF8Key(trimmed)] != nil
        } ?? false
    }

    /// Looks up `(source, bodyPt, ink, scale)` without blocking the UI thread, enqueueing a
    /// background render on the first miss. A source still rendering is noted for the row being
    /// built (`collect`).
    internal static func pollOrEnqueue(
        _ source: String,
        bodyPt: Float,
        ink: Color,
        scale: Float
    ) -> MathStatus {
        let trimmed = mathTrim(source)
        guard !trimmed.isEmpty && trimmed.utf8.count <= WasmSandboxLimits.maxInputBytes else {
            return .failed
        }
        #if os(WASI)
        if MathBrowserWorker.reactor.assetsFailed { return .failed }
        #endif
        pumpWaiting()
        let key = MathKey(src: trimmed, bodyPt: bodyPt, ink: ink, scale: scale)
        let commit = commitGeneration()

        let (cachedStatus, seen, dropped): (MathStatus?, UInt64, [RenderedMath]) = MathRuntimeStore.shared.withCache { cache in
            cache.commit = max(cache.commit, commit)
            let seen = cache.finished.get(key.src)
            if let hit = cache.hit(key, commit: commit) { return (hit, seen, []) }
            return (nil, seen, cache.insertReturningEvicted(key, entry: .pending))
        }
        withExtendedLifetime(dropped) {}
        let status: MathStatus
        if let existing = cachedStatus {
            status = existing
        } else if sendJob(key: key, emPt: bodyPt, ink: ink, scale: scale) {
            status = .pending
        } else {
            status = MathRuntimeStore.shared.withCache { cache in
                if cache.waiting.count < maxWaiting {
                    cache.waiting.pushBack(MathWaitingJob(key: key, emPt: bodyPt, ink: ink, scale: scale))
                    return .pending
                }
                cache.removeEntry(key)
                return .failed
            }
        }

        if case .pending = status {
            let state = executionRows
            if !state.collecting.isEmpty {
                state.collecting[state.collecting.count - 1].append((key.src, seen))
            }
        }
        return status
    }

    /// Builds the display-math element for a ready `RenderedMath`, honouring `availWidth`,
    /// `scrollWide`, and `wideFade` (`mod.rs:376-410`).
    internal static func view<State>(
        _ source: String,
        rendered: RenderedMath,
        wideFade: Float,
        availWidth: Float?,
        scrollWide: Bool
    ) -> El<State> {
        let img: El<State> = el()
            .key("math")
            .role(.image)
            .label(mathTrim(source))
            .size(rendered.widthPt, rendered.heightPt)
            .pixels(rendered.pixels)

        let needsScroll: Bool
        if let avail = availWidth {
            needsScroll = rendered.widthPt > avail
        } else {
            needsScroll = scrollWide
        }

        if !needsScroll {
            return col()
                .dir(.ltr)
                .wFull()
                .py(displayPadY)
                .center()
                .child(img)
        }
        var scroller: El<State> = col().key("scroll").wFull().scrollX()
        if wideFade > 0.0 {
            scroller = scroller.scrollEdgeFade(wideFade)
        }
        return col()
            .dir(.ltr)
            .wFull()
            .py(displayPadY)
            .child(scroller.child(img))
    }

    /// Non-blocking display-math builder: returns the display-math element once rendered, or `nil`
    /// while pending or if the source fails to render.
    public static func displayMath<State>(
        _ source: String,
        options: MathOptions = MathOptions()
    ) -> El<State>? {
        guard case .ready(let rendered) = pollOrEnqueue(
            source,
            bodyPt: options.bodyPt,
            ink: options.ink,
            scale: options.scale
        ) else {
            return nil
        }
        return view(
            source,
            rendered: rendered,
            wideFade: options.wideFade,
            availWidth: options.availWidth,
            scrollWide: options.scrollWide
        )
    }

    /// Non-blocking inline-math builder for `$…$`, `\(…\)`, or `$$…$$`: returns an `InlineImage`
    /// positioned on the line's baseline once rendered, or `nil` while pending or on failure.
    public static func inlineMath(
        _ raw: String,
        bodyPt: Float = 14.0,
        ink: Color = .white,
        scale: Float = 2.0
    ) -> InlineImage? {
        guard case .ready(let r) = pollInline(raw, bodyPt: bodyPt, ink: ink, scale: scale) else {
            return nil
        }
        let m = r.marginPt
        return InlineImage.new(
            pixels: r.pixels,
            width: r.widthPt - 2.0 * m,
            ascent: r.baselinePt - m,
            descent: r.heightPt - r.baselinePt - m
        ).bleed(m)
    }

    /// Synchronous host-sandbox helper for proof/fuzz harnesses (never called from the UI).
    public static func evalWireForProof(_ source: String) -> [UInt8]? {
        MathRuntimeStore.shared.evalWireSync(mathTrim(source))
    }

    /// Synchronous end-to-end math render (Wasm sandbox -> `RM01` wire decode -> font raster).
    public static func renderSync(
        _ source: String,
        bodyPt: Float = 14.0,
        ink: Color = .white,
        scale: Float = 2.0
    ) -> RenderedMath? {
        MathRuntimeStore.shared.renderSync(source, bodyPt: bodyPt, ink: ink, scale: scale)
    }

    // MARK: - Internal Job Dispatch & Completion

    internal static func finishJob(key: MathKey, rendered: MathRaster.Rasterized?) {
        let entry: MathCacheEntry
        if let r = rendered {
            entry = .ready(RenderedMath(
                id: MathRuntimeStore.shared.nextId(),
                pixels: r.pixels,
                widthPt: r.widthPt,
                heightPt: r.heightPt,
                baselinePt: r.baselinePt,
                marginPt: r.marginPt,
                byteLen: r.byteLen
            ))
        } else {
            entry = .failed
        }
        let dropped = MathRuntimeStore.shared.withCache { cache in
            let evicted = cache.insertReturningEvicted(key, entry: entry)
            cache.finished.record(key.src)
            return evicted
        }
        withExtendedLifetime(dropped) {}
        notifyClients()
    }

    static func notifyClients() {
        MathRuntimeStore.shared.bumpGeneration()
        MathRuntimeStore.shared.wakeAllClients()
    }

    static func failWaiting() {
        let waiting = MathRuntimeStore.shared.withCacheIfInitialized { $0.waiting.drainAll() } ?? []
        for job in waiting { finishJob(key: job.key, rendered: nil) }
    }

    static func pumpWaiting() {
        while true {
            let nextJob: MathWaitingJob? = MathRuntimeStore.shared.withCacheIfInitialized { cache in
                cache.waiting.popFront()
            } ?? nil
            guard let job = nextJob else { return }
            if !sendJob(key: job.key, emPt: job.emPt, ink: job.ink, scale: job.scale) {
                MathRuntimeStore.shared.withCache { cache in
                    cache.waiting.pushFront(job)
                }
                return
            }
        }
    }

    #if os(WASI)
    internal static func abandonWebJobs(_ keys: [MathKey]) {
        MathRuntimeStore.shared.withCacheIfInitialized { cache in
            let cancelled = cache.waiting.drainAll().map(\.key) + keys
            for key in cancelled {
                if case .pending = cache.entries[key]?.entry { cache.removeEntry(key) }
            }
        }
        MathRaster.clearFontStore()
    }
    #endif

    private static func sendJob(key: MathKey, emPt: Float, ink: Color, scale: Float) -> Bool {
        #if !os(WASI)
        return MathBackgroundWorker.shared.enqueue(key: key, emPt: emPt, ink: ink, scale: scale)
        #else
        let worker = MathBrowserWorker.reactor
        if worker.enabled {
            let request = MathWaitingJob(key: key, emPt: emPt, ink: ink, scale: scale)
            return worker.enqueue(request, now: MathBrowserWorker.now)
        }
        // Standalone WASI commands have no browser to drive asynchronous jobs.
        let rendered = MathRuntimeStore.shared.renderSync(key.src, bodyPt: emPt, ink: ink, scale: scale)
        let rast = rendered.map {
            MathRaster.Rasterized(
                pixels: $0.pixels,
                widthPt: $0.widthPt,
                heightPt: $0.heightPt,
                baselinePt: $0.baselinePt,
                marginPt: $0.marginPt,
                byteLen: $0.byteLen
            )
        }
        finishJob(key: key, rendered: rast)
        return true
        #endif
    }

    /// Test helper to inspect whether the global cache holds any ready bitmaps.
    internal static var readyEntryCountForTest: Int {
        MathRuntimeStore.shared.withCacheIfInitialized { cache in
            cache.entries.values.reduce(0) { acc, item in
                if case .ready = item.entry { return acc + 1 }
                return acc
            }
        } ?? 0
    }
}

// MARK: - ASCII & Whitespace Helpers

internal func mathTrim(_ s: String) -> String {
    let scalars = s.unicodeScalars
    guard let first = scalars.firstIndex(where: { !$0.properties.isWhitespace }),
          let last = scalars.lastIndex(where: { !$0.properties.isWhitespace })
    else {
        return ""
    }
    return String(scalars[first...last])
}

@inline(__always)
private func asciiLower(_ b: UInt8) -> UInt8 {
    (b >= 65 && b <= 90) ? (b + 32) : b
}

private func asciiEqualsIgnoreCase(_ s: String, _ needle: StaticString) -> Bool {
    needle.withUTF8Buffer { nb in
        let sb = s.utf8
        guard sb.count == nb.count else { return false }
        var si = sb.startIndex
        for i in 0..<nb.count {
            if asciiLower(sb[si]) != nb[i] { return false }
            si = sb.index(after: si)
        }
        return true
    }
}

private func asciiContainsIgnoreCase(_ s: String, _ needle: StaticString) -> Bool {
    let bytes = Array(s.utf8)
    return needle.withUTF8Buffer { nb in
        let n = nb.count
        guard bytes.count >= n else { return false }
        for i in 0...(bytes.count - n) {
            var match = true
            for j in 0..<n {
                if asciiLower(bytes[i + j]) != nb[j] {
                    match = false
                    break
                }
            }
            if match { return true }
        }
        return false
    }
}
