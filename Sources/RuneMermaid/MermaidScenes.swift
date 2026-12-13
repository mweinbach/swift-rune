import Foundation
import Rune
import RunePerf

/// Built scenes, kept by source, style and hover, so a diagram rebuilt with nothing new costs a
/// lookup, and a diagram streaming in builds each line held to the one before (`rune_mermaid::scenes`).
///
/// The cache keeps at most `cacheLen` scenes and about `cacheBytes`, the least recently used
/// going first, and compares keys whole, so sources whose hashes collide never share a scene.
/// A streaming source drops the shorter strings of the line it is growing, so however long a line
/// runs it never pushes out the line before it, which each of its strings holds to.
/// Each window keeps its own cache. At rest it retains only the scenes used
/// in that window's last commit.
enum MermaidScenes {
    /// Scenes kept at most.
    static let cacheLen = 24
    /// Estimated bytes of scenes kept, unless one scene alone is larger.
    static let cacheBytes = 4 << 20
    static let staleCommits: UInt64 = 2_048
    static let memoryGauge = MemoryGauge.heap("rune.mermaid.scenes")
    /// How many uncached lines back a growing build replays synchronously to keep small diagrams and
    /// multi-line streaming chunks deterministic without stalling a frame on a large cold burst or tab
    /// switch (upstream `MAX_HELD_LINES`).
    static let maxHeldLines = 12

    /// A built scene shared by reference, as upstream's `Rc<Scene>`: every cache hit hands out
    /// the same instance, so `MermaidDrawingModel.sameLayout` can compare identity.
    final class Shared: Sendable {
        let scene: MermaidScene
        #if os(WASI) && RUNE_BROWSER_ASSETS
        private let source: String
        init(_ scene: MermaidScene, source: String) {
            self.scene = scene
            self.source = source
        }
        #else
        init(_ scene: MermaidScene) { self.scene = scene }
        #endif

        func svg(_ style: MermaidTheme, framed: Bool) -> String {
            #if os(WASI) && RUNE_BROWSER_ASSETS
            (try? MermaidBrowser.svg(source, style: style, framed: framed).get()) ?? ""
            #else
            MermaidSVG.render(scene, paint: style, framed: framed)
            #endif
        }
    }

    /// A scene (or why it could not be built) and, for one built growing, what its layouts leave
    /// for the next build to hold to.
    struct Built: Sendable {
        var result: Result<Shared, MermaidError>
        var memory: SteadyMemory?

        var shared: Shared? { try? result.get() }
        var scene: MermaidScene? { shared?.scene }

        init(result: Result<Shared, MermaidError>, memory: SteadyMemory?) {
            self.result = result
            self.memory = memory
        }

        #if !os(WASI) || !RUNE_BROWSER_ASSETS
        init(scene: MermaidScene?, memory: SteadyMemory?) {
            if let s = scene {
                self.result = .success(Shared(s))
            } else {
                self.result = .failure(.internalError)
            }
            self.memory = memory
        }
        #endif
    }

    /// What a scene is kept by (`scenes::Lookup`).
    struct Lookup: Sendable {
        /// Narrows the search; `Entry.matches` compares every field.
        var hash: UInt64
        let src: String
        let style: MermaidTheme
        let hover: (MermaidHover, Color)?
        let growing: Bool
        /// Layout measures labels in the app's fonts.
        let fontEpoch: UInt64
        let webGeneration: UInt64

        init(
            src: String,
            style: MermaidTheme,
            hover: (MermaidHover, Color)?,
            growing: Bool,
            hash: UInt64? = nil,
            fontEpoch: UInt64? = nil,
            webGeneration: UInt64? = nil
        ) {
            let epoch = fontEpoch ?? TextMeasure.currentFontEpoch
            self.src = src
            self.style = style
            self.hover = hover
            self.growing = growing
            self.fontEpoch = epoch
            self.webGeneration = webGeneration ?? webModuleGeneration()
            if let h = hash {
                self.hash = h
            } else {
                var hasher = Hasher()
                hasher.combine(src)
                hasher.combine(style)
                if let (mode, color) = hover {
                    hasher.combine(true)
                    hasher.combine(mode)
                    hasher.combine(color)
                } else {
                    hasher.combine(false)
                }
                hasher.combine(growing)
                hasher.combine(epoch)
                hasher.combine(self.webGeneration)
                self.hash = UInt64(bitPattern: Int64(hasher.finalize()))
            }
        }

        /// Whether `self` and `other` differ only in source.
        func sameButSource(_ other: Lookup) -> Bool {
            fontEpoch == other.fontEpoch && webGeneration == other.webGeneration && sameButSourceAndEpoch(other)
        }

        func sameButSourceAndEpoch(_ other: Lookup) -> Bool {
            growing == other.growing
                && MermaidScenes.sameHover(hover, other.hover)
                && MermaidScenes.sameStyle(style, other.style)
        }
    }

    private static func sameHover(_ a: (MermaidHover, Color)?, _ b: (MermaidHover, Color)?) -> Bool {
        switch (a, b) {
        case (.none, .none): return true
        case let (.some(lhs), .some(rhs)): return lhs.0 == rhs.0 && lhs.1 == rhs.1
        default: return false
        }
    }

    /// Equal exactly where `MermaidTheme`'s hash is: a NaN width matches itself, and the minimum
    /// scale compares by bits.
    static func sameStyle(_ a: MermaidTheme, _ b: MermaidTheme) -> Bool {
        func widthBits(_ w: Float) -> UInt32 {
            w == 0.0 ? 0 : (w.isNaN ? Float.nan.bitPattern : w.bitPattern)
        }
        func rest(_ s: MermaidTheme) -> MermaidTheme {
            var copy = s
            copy.maxWidth = 0.0
            copy.minScale = 0.0
            return copy
        }
        return rest(a) == rest(b)
            && widthBits(a.maxWidth) == widthBits(b.maxWidth)
            && a.minScale.bitPattern == b.minScale.bitPattern
    }

    private struct Entry: Sendable {
        let hash: UInt64
        let src: String
        let style: MermaidTheme
        let hover: (MermaidHover, Color)?
        let growing: Bool
        let fontEpoch: UInt64
        let webGeneration: UInt64
        let built: Built
        let bytes: Int
        /// When it was last looked up or kept, in `Cache.clock` ticks.
        var used: UInt64
        /// The commit that last used it (`Rune.commitGeneration()`).
        var commit: UInt64

        var key: Lookup {
            Lookup(src: src, style: style, hover: hover, growing: growing, hash: hash, fontEpoch: fontEpoch, webGeneration: webGeneration)
        }

        func matches(_ k: Lookup) -> Bool {
            hash == k.hash && src == k.src && key.sameButSource(k)
        }

        /// A fresh layout replaces the same source or a prefix on the same
        /// growing line, even if the font epoch has advanced.
        func superseded(by k: Lookup) -> Bool {
            guard key.sameButSourceAndEpoch(k) else { return false }
            if src == k.src { return true }
            guard k.growing, k.src.utf8.count > src.utf8.count else { return false }
            let kBytes = k.src.utf8
            let sBytes = src.utf8
            guard kBytes.starts(with: sBytes) else { return false }
            let tailStart = kBytes.index(kBytes.startIndex, offsetBy: sBytes.count)
            return !kBytes[tailStart...].contains(UInt8(ascii: "\n"))
        }
    }

    struct Cache: Sendable {
        private var entries: [Entry] = []
        private(set) var bytes: Int = 0
        var builds = 0
        private var clock: UInt64 = 0
        private var gauge = MemoryLease.empty(gauge: MermaidScenes.memoryGauge)

        init() {}

        var trackedBytes: Int64 { gauge.bytes }

        private mutating func syncGauge() {
            if !isKnownUniquelyReferenced(&gauge) {
                gauge = MemoryLease.empty(gauge: MermaidScenes.memoryGauge)
            }
            gauge.set(Int64(bytes))
        }

        var count: Int { entries.count }

        /// Whether `k` has a scene kept, without marking it used.
        func contains(_ k: Lookup) -> Bool {
            entries.contains { $0.matches(k) }
        }

        /// The scene kept for `k`, marked as just used.
        mutating func get(_ k: Lookup, at now: UInt64 = runtimeCommitGeneration()) -> Built? {
            guard let i = entries.firstIndex(where: { $0.matches(k) }) else { return nil }
            clock &+= 1
            entries[i].used = clock
            entries[i].commit = now
            return entries[i].built
        }

        mutating func insert(_ k: Lookup, _ built: Built) {
            let b = MermaidScenes.builtBytes(src: k.src, built: built)
            insertSized(k, built, bytes: b)
        }

        /// Keeps `built` for `k`, estimated at `bytes`, making room for it.
        mutating func insertSized(
            _ k: Lookup, _ built: Built, bytes: Int, at now: UInt64 = runtimeCommitGeneration()
        ) {
            entries.removeAll { $0.superseded(by: k) }
            recount()
            if now > 0 && self.bytes > MermaidScenes.cacheBytes / 2 {
                removeStale(at: now)
                recount()
            }
            while !entries.isEmpty &&
                    (entries.count >= MermaidScenes.cacheLen || self.bytes > MermaidScenes.cacheBytes - bytes) {
                var oldestIdx = 0
                var oldestUsed = entries[0].used
                for idx in 1..<entries.count {
                    if entries[idx].used < oldestUsed {
                        oldestUsed = entries[idx].used
                        oldestIdx = idx
                    }
                }
                let removed = entries[oldestIdx]
                entries[oldestIdx] = entries[entries.count - 1]
                entries.removeLast()
                self.bytes -= removed.bytes
            }
            clock &+= 1
            self.bytes += bytes
            entries.append(Entry(
                hash: k.hash,
                src: k.src,
                style: k.style,
                hover: k.hover,
                growing: k.growing,
                fontEpoch: k.fontEpoch,
                webGeneration: k.webGeneration,
                built: built,
                bytes: bytes,
                used: clock,
                commit: now
            ))
            syncGauge()
        }

        private mutating func removeStale(at now: UInt64) {
            entries.removeAll {
                $0.commit != 0 && now > $0.commit && now - $0.commit > MermaidScenes.staleCommits
            }
        }

        /// Rest keeps just the last commit. A periodic trim also keeps recent
        /// layouts warm while the window continues to render.
        mutating func rest(at now: UInt64 = runtimeCommitGeneration()) {
            entries = entries.filter { now > 0 && $0.commit == now }
            recount()
        }

        mutating func trimUnused(at now: UInt64) {
            removeStale(at: now)
            if entries.isEmpty {
                entries = []
            } else if entries.capacity > max(entries.count * 2, 4) * 2 {
                entries = entries.map { $0 }
            }
            recount()
        }

        mutating func clear() {
            entries.removeAll()
            bytes = 0
            clock = 0
            syncGauge()
        }

        private mutating func recount() {
            bytes = entries.reduce(0) { $0 + $1.bytes }
            syncGauge()
        }
    }

    private static func opPointsCount(_ op: CanvasOp) -> Int {
        switch op {
        case let .fill(points, _), let .stroke(points, _, _, _, _):
            return points.count
        }
    }

    private static func shapesBytes(_ shapes: [Shape]) -> Int {
        var bytes = shapes.count * MemoryLayout<Shape>.stride
        for shape in shapes {
            bytes += shape.ops.count * MemoryLayout<Shape.Op>.stride
            for case let .fillDiagram(spec, _, _, budget) in shape.ops {
                bytes += spec.heapBytes
                if budget != nil { bytes += MemoryLayout<PathBudget>.stride }
            }
        }
        return bytes
    }

    /// About how many bytes a kept scene holds (`scenes::built_bytes`).
    private static func builtBytes(src: String, built: Built) -> Int {
        let sceneBytes = built.scene.map(sceneBytesFor) ?? 0
        return MemoryLayout<Entry>.size + src.utf8.count + sceneBytes + (built.memory?.heapBytes() ?? 0)
    }

    static func sceneBytesFor(_ s: MermaidScene) -> Int {
        let titleBytes = s.title?.utf8.count ?? 0
        let piecesBytes = s.pieces.reduce(0) { acc, p in
            acc + MemoryLayout<ScenePiece>.stride + p.key.utf8.count + shapesBytes(p.shapes)
        }
        let labelsBytes = s.labels.reduce(0) { acc, l in
            acc + MemoryLayout<CanvasLabel>.stride + l.text.utf8.count
        }
        let keysBytes = s.labelKeys.reduce(0) { acc, k in
            acc + MemoryLayout<LabelKey>.stride + k.key.utf8.count
        }
        let hoversBytes = s.hovers.reduce(0) { acc, h in
            acc + MemoryLayout<HoverSpot>.stride
                + h.key.utf8.count
                + shapesBytes(h.shapes)
                + h.labels.count * MemoryLayout<Int>.stride
        }
        let opsBytes = s.ops.reduce(0) { acc, op in
            acc + MemoryLayout<CanvasOp>.stride + opPointsCount(op) * MemoryLayout<Vec2>.stride
        }
        return MemoryLayout<MermaidScene>.size
            + titleBytes
            + piecesBytes
            + labelsBytes
            + keysBytes
            + hoversBytes
            + opsBytes
    }

    static func scenesSlot() -> RuntimeSlot<Cache> {
        runtimeSlotWithTrim(Cache.init, rest: { $0.rest(at: $1) }, trim: { $0.trimUnused(at: $1) })
    }

    static var buildCount: Int {
        get { scenesSlot().value.builds }
        set { scenesSlot().value.builds = newValue }
    }

    static func withCache<R>(_ body: (inout Cache) -> R) -> R {
        scenesSlot().withValue(body)
    }

    static func clearCache() {
        withCache {
            $0.clear()
            $0.builds = 0
        }
    }

    static func restScenes() {
        withCache { $0.rest() }
    }

    private static func cached(_ key: Lookup) -> Built? {
        withCache { $0.get(key) }
    }

    /// The first text measurement may initialize the font database. Any
    /// other change during layout could have mixed two sets of metrics.
    static func settledEpoch(_ before: UInt64, _ after: UInt64) -> UInt64? {
        before == after || (before == 0 && after == 1) ? after : nil
    }

    static func cacheBuilt(_ key: Lookup, _ built: Built) {
        if case .failure(.moduleUnavailable) = built.result { return }
        guard key.webGeneration == webModuleGeneration(),
              let epoch = settledEpoch(key.fontEpoch, TextMeasure.currentFontEpoch) else { return }
        let settled = epoch == key.fontEpoch ? key : Lookup(
            src: key.src, style: key.style, hover: key.hover, growing: key.growing, fontEpoch: epoch
        )
        withCache { $0.insert(settled, built) }
    }

    /// `source`'s scene, from the cache or built and kept; held to `prev` when it is `.some`.
    static func built(
        _ source: String,
        theme: MermaidTheme,
        hover: (MermaidHover, Color)?,
        prev: SteadyMemory?? = nil
    ) -> Built {
        let key = Lookup(src: source, style: theme, hover: hover, growing: prev != nil)
        if let hit = cached(key) {
            return hit
        }
        let b = build(source, theme: theme, hover: hover, prev: prev)
        cacheBuilt(key, b)
        return b
    }

    static func build(
        _ source: String,
        theme: MermaidTheme,
        hover: (MermaidHover, Color)?,
        prev: SteadyMemory??
    ) -> Built {
        buildCount += 1
        #if os(WASI) && RUNE_BROWSER_ASSETS
        return MermaidBrowser.scene(source, style: theme, hover: hover, previous: prev)
        #else
        func makeScene() -> Result<MermaidScene, MermaidError> {
            tryRenderScene(source, theme: theme, hover: hover)
        }

        switch prev {
        case .none:
            return Built(result: makeScene().map(Shared.init), memory: nil)
        case let .some(prevMem):
            let held = prevMem?.size ?? .zero
            let (rawResult, mutMem) = SteadyLayout.build(prev: prevMem, makeScene)
            let finalResult: Result<Shared, MermaidError> = rawResult.map { s in
                var copy = s
                copy.size = Vec2(max(s.size.x, held.x), max(s.size.y, held.y))
                return Shared(copy)
            }
            var mem = mutMem
            mem.size = (try? finalResult.get().scene.size) ?? held
            return Built(result: finalResult, memory: mem)
        }
        #endif
    }

    static func tryGrowing(
        _ source: String,
        theme: MermaidTheme,
        hover: (MermaidHover, Color)?
    ) -> Result<Shared, MermaidError> {
        growingBuilt(source, theme: theme, hover: hover).result
    }

    static func growingBuilt(
        _ source: String,
        theme: MermaidTheme,
        hover: (MermaidHover, Color)?
    ) -> Built {
        let trimmed = trimTrailingWhitespace(source)
        if let hit = cached(Lookup(src: trimmed, style: theme, hover: hover, growing: true)) {
            return hit
        }
        #if os(WASI) && RUNE_BROWSER_ASSETS
        if !MermaidBrowser.isReady || MermaidBrowser.usesWorker {
            return built(trimmed, theme: theme, hover: hover, prev: .some(nil))
        }
        #endif
        var chain: [String] = [trimmed]
        var prev: SteadyMemory? = nil
        var truncated = false
        while let last = chain.last, let nl = last.lastIndex(where: { $0 == "\n" || $0 == "\r\n" }) {
            let shorter = trimTrailingWhitespace(String(last[..<nl]))
            if let hit = cached(Lookup(src: shorter, style: theme, hover: hover, growing: true)) {
                prev = hit.memory
                break
            }
            if chain.count >= maxHeldLines {
                truncated = true
                break
            }
            chain.append(shorter)
        }
        let last = chain[0]
        // On a large cold burst with no cached prefix within `maxHeldLines`, nobody ever saw the
        // earlier intermediate lines: keep only `before` (the line right before `last`, cached for
        // subsequent tokens on `last`'s line) so a burst never replays dozens of throwaway layouts.
        let prefixes = truncated && chain.count > 2 ? chain[1..<2] : chain[1...]
        for s in prefixes.reversed() {
            let key = s == prefixes.first ? Lookup(src: s, style: theme, hover: hover, growing: true) : nil
            let b = build(s, theme: theme, hover: hover, prev: .some(prev))
            if let key { cacheBuilt(key, b) }
            prev = b.memory
        }
        return built(last, theme: theme, hover: hover, prev: .some(prev))
    }

    static func growing(
        _ source: String,
        theme: MermaidTheme,
        hover: (MermaidHover, Color)?
    ) -> MermaidScene? {
        try? tryGrowing(source, theme: theme, hover: hover).get().scene
    }

    private static func trimTrailingWhitespace(_ s: String) -> String {
        var end = s.endIndex
        while end > s.startIndex {
            let before = s.index(before: end)
            if s[before].isWhitespace {
                end = before
            } else {
                break
            }
        }
        return String(s[..<end])
    }
}
