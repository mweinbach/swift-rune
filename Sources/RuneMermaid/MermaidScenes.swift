import Foundation
import Rune

/// Built scenes, kept by source, style and hover, so a diagram rebuilt with nothing new costs a
/// lookup, and a diagram streaming in builds each line held to the one before (`rune_mermaid::scenes`).
///
/// The cache keeps at most `cacheLen` scenes and about `cacheBytes`, the least recently used
/// going first, and compares keys whole, so sources whose hashes collide never share a scene.
/// A streaming source drops the shorter strings of the line it is growing, so however long a line
/// runs it never pushes out the line before it, which each of its strings holds to.
/// At thread rest it keeps only what the last commit used.
enum MermaidScenes {
    /// Scenes kept at most.
    static let cacheLen = 32
    /// Estimated bytes of scenes kept, unless one scene alone is larger.
    static let cacheBytes = 8 << 20
    /// How many uncached lines back a growing build replays synchronously to keep small diagrams and
    /// multi-line streaming chunks deterministic without stalling a frame on a large cold burst or tab
    /// switch (upstream `MAX_HELD_LINES`).
    static let maxHeldLines = 12

    /// A built scene shared by reference, as upstream's `Rc<Scene>`: every cache hit hands out
    /// the same instance, so `MermaidDrawingModel.sameLayout` can compare identity.
    final class Shared: Sendable {
        let scene: MermaidScene
        init(_ scene: MermaidScene) { self.scene = scene }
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

        init(scene: MermaidScene?, memory: SteadyMemory?) {
            if let s = scene {
                self.result = .success(Shared(s))
            } else {
                self.result = .failure(.internalError)
            }
            self.memory = memory
        }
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

        init(
            src: String,
            style: MermaidTheme,
            hover: (MermaidHover, Color)?,
            growing: Bool,
            hash: UInt64? = nil,
            fontEpoch: UInt64? = nil
        ) {
            let epoch = fontEpoch ?? TextMeasure.currentFontEpoch
            self.src = src
            self.style = style
            self.hover = hover
            self.growing = growing
            self.fontEpoch = epoch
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
                self.hash = UInt64(bitPattern: Int64(hasher.finalize()))
            }
        }

        /// Whether `self` and `other` differ only in source.
        func sameButSource(_ other: Lookup) -> Bool {
            growing == other.growing
                && fontEpoch == other.fontEpoch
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
        let built: Built
        let bytes: Int
        /// When it was last looked up or kept, in `Cache.clock` ticks.
        var used: UInt64
        /// The commit that last used it (`Rune.commitGeneration()`).
        var commit: UInt64

        var key: Lookup {
            Lookup(src: src, style: style, hover: hover, growing: growing, hash: hash, fontEpoch: fontEpoch)
        }

        func matches(_ k: Lookup) -> Bool {
            hash == k.hash && src == k.src && key.sameButSource(k)
        }

        /// Whether a growing `k` has outgrown this: the same source, a line no shorter, cut short.
        func outgrownBy(_ k: Lookup) -> Bool {
            guard k.growing, k.src.utf8.count > src.utf8.count else { return false }
            let kBytes = k.src.utf8
            let sBytes = src.utf8
            guard kBytes.starts(with: sBytes) else { return false }
            let tailStart = kBytes.index(kBytes.startIndex, offsetBy: sBytes.count)
            return !kBytes[tailStart...].contains(UInt8(ascii: "\n")) && key.sameButSource(k)
        }
    }

    struct Cache: Sendable {
        private var entries: [Entry] = []
        private(set) var bytes: Int = 0
        private var clock: UInt64 = 0

        init() {}

        var count: Int { entries.count }

        /// Whether `k` has a scene kept, without marking it used.
        func contains(_ k: Lookup) -> Bool {
            entries.contains { $0.matches(k) }
        }

        /// The scene kept for `k`, marked as just used.
        mutating func get(_ k: Lookup) -> Built? {
            guard let i = entries.firstIndex(where: { $0.matches(k) }) else { return nil }
            clock &+= 1
            entries[i].used = clock
            entries[i].commit = commitGeneration()
            return entries[i].built
        }

        mutating func insert(_ k: Lookup, _ built: Built) {
            let b = MermaidScenes.builtBytes(src: k.src, built: built)
            insertSized(k, built, bytes: b)
        }

        /// Keeps `built` for `k`, estimated at `bytes`, making room for it.
        mutating func insertSized(_ k: Lookup, _ built: Built, bytes: Int) {
            entries.removeAll { $0.matches(k) || $0.outgrownBy(k) }
            recount()
            while !entries.isEmpty && (entries.count >= MermaidScenes.cacheLen || self.bytes + bytes > MermaidScenes.cacheBytes) {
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
                built: built,
                bytes: bytes,
                used: clock,
                commit: commitGeneration()
            ))
        }

        /// Drops what the last commit didn't use, and the spare room.
        mutating func rest() {
            let now = commitGeneration()
            entries.removeAll { !(now > 0 && $0.commit == now) }
            entries = Array(entries)
            recount()
        }

        mutating func clear() {
            entries.removeAll()
            bytes = 0
            clock = 0
        }

        private mutating func recount() {
            bytes = entries.reduce(0) { $0 + $1.bytes }
        }
    }

    private static func opPointsCount(_ op: CanvasOp) -> Int {
        switch op {
        case let .fill(points, _), let .stroke(points, _, _, _, _):
            return points.count
        }
    }

    private static func shapesBytes(_ shapes: [Shape]) -> Int {
        shapes.reduce(0) { acc, s in
            acc + MemoryLayout<Shape>.stride + s.ops.count * MemoryLayout<Shape.Op>.stride
        }
    }

    /// About how many bytes a kept scene holds (`scenes::built_bytes`).
    private static func builtBytes(src: String, built: Built) -> Int {
        let sceneBytes: Int
        if let s = built.scene {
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
            sceneBytes = MemoryLayout<MermaidScene>.size
                + titleBytes
                + piecesBytes
                + labelsBytes
                + keysBytes
                + hoversBytes
                + opsBytes
        } else {
            sceneBytes = 0
        }
        return MemoryLayout<Entry>.size + src.utf8.count + sceneBytes + (built.memory?.heapBytes() ?? 0)
    }

    private final class ThreadState {
        var cache = Cache()
        var builds = 0
        var restHookRegistered = false
    }

    private static let threadKey = "com.rune.mermaid.scenes.state"

    private static func threadState() -> ThreadState {
        let state = runeExecutionLocal(forKey: threadKey, create: ThreadState.init)
        if !state.restHookRegistered {
            state.restHookRegistered = true
            RuntimeRestHooks.register {
                restScenes()
            }
        }
        return state
    }

    static var buildCount: Int {
        get { threadState().builds }
        set { threadState().builds = newValue }
    }

    static func withCache<R>(_ body: (inout Cache) -> R) -> R {
        let state = threadState()
        return body(&state.cache)
    }

    static func clearCache() {
        let state = threadState()
        state.cache.clear()
        state.builds = 0
    }

    static func restScenes() {
        threadState().cache.rest()
    }

    private static func cached(_ key: Lookup) -> Built? {
        threadState().cache.get(key)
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
        threadState().cache.insert(key, b)
        return b
    }

    static func build(
        _ source: String,
        theme: MermaidTheme,
        hover: (MermaidHover, Color)?,
        prev: SteadyMemory??
    ) -> Built {
        threadState().builds += 1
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
    }

    static func tryGrowing(
        _ source: String,
        theme: MermaidTheme,
        hover: (MermaidHover, Color)?
    ) -> Result<Shared, MermaidError> {
        let trimmed = trimTrailingWhitespace(source)
        if let hit = cached(Lookup(src: trimmed, style: theme, hover: hover, growing: true)) {
            return hit.result
        }
        var chain: [String] = [trimmed]
        var prev: SteadyMemory? = nil
        var truncated = false
        while let last = chain.last, let nl = last.lastIndex(of: "\n") {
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
        let last = chain.removeFirst()
        // On a large cold burst with no cached prefix within `maxHeldLines`, nobody ever saw the
        // earlier intermediate lines: keep only `before` (the line right before `last`, cached for
        // subsequent tokens on `last`'s line) so a burst never replays dozens of throwaway layouts.
        if truncated && chain.count > 1 {
            chain.removeSubrange(1...)
        }
        let before = chain.first
        for s in chain.reversed() {
            let b = build(s, theme: theme, hover: hover, prev: .some(prev))
            if s == before {
                threadState().cache.insert(Lookup(src: s, style: theme, hover: hover, growing: true), b)
            }
            prev = b.memory
        }
        return built(last, theme: theme, hover: hover, prev: .some(prev)).result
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
