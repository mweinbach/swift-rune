import Foundation
import RuneMotion

/// How a revealing text node arrived on a commit (`runtime/motion/reveal_phase.rs`).
internal enum WordRevealArrival: Equatable, Sendable {
    case kept
    case landed
    case entering
    case replaced
}

internal enum WordRevealEvent: Sendable {
    case commit(
        content: String,
        fade: Float,
        arrival: WordRevealArrival,
        chain: WordRevealChain?,
        now: Double,
        reducedMotion: Bool
    )
    case tick(now: Double)
    case shift(Double)
}

internal enum WordRevealEffect: Equatable, Sendable {
    case started(Double)
}

internal struct WordRevealFade: Equatable, Sendable {
    let words: [(startByte: UInt32, startTime: Double)]
    let fade: Float

    static func == (lhs: WordRevealFade, rhs: WordRevealFade) -> Bool {
        lhs.fade == rhs.fade && lhs.words.count == rhs.words.count &&
            zip(lhs.words, rhs.words).allSatisfy { $0.startByte == $1.startByte && $0.startTime == $1.startTime }
    }

    /// Opacity factor `[0, 1]` for the word containing `byte` at scaled clock `now`.
    func alpha(atUTF8Byte byte: UInt32, now: Double) -> Float {
        var lo = 0
        var hi = words.count
        while lo < hi {
            let mid = (lo + hi) >> 1
            if words[mid].startByte <= byte {
                lo = mid + 1
            } else {
                hi = mid
            }
        }
        guard lo > 0 else { return 1.0 }
        let t0 = words[lo - 1].startTime
        if fade <= 0 {
            return now >= t0 ? 1.0 : 0.0
        }
        let x = Float((now - t0) / Double(fade))
        let clamped = min(max(x, 0), 1)
        let inv = 1.0 - clamped
        return 1.0 - inv * inv * inv
    }

    var latestStart: Double {
        words.last?.startTime ?? 0.0
    }
}

/// Cross-text word-reveal queue for a window's clock (`RevealChain` in `reveal_phase.rs`).
internal struct WordRevealChain: Equatable, Sendable {
    private(set) var until: Double = 0.0

    func start(now: Double, fade: Float) -> Double {
        if until - now > Double(fade) {
            return now
        }
        return max(until, now)
    }

    mutating func started(at t: Double) {
        until = max(until, t)
    }
}

/// Per-node streaming word-reveal state machine (`RevealPhase` in `reveal_phase.rs`).
internal enum WordRevealPhase: Equatable, Sendable {
    case idle(shown: Int)
    case fading(shown: Int, words: [(startByte: UInt32, startTime: Double)], fade: Float)

    static func == (lhs: WordRevealPhase, rhs: WordRevealPhase) -> Bool {
        switch (lhs, rhs) {
        case let (.idle(a), .idle(b)):
            return a == b
        case let (.fading(sa, wa, fa), .fading(sb, wb, fb)):
            guard sa == sb && fa == fb && wa.count == wb.count else { return false }
            return zip(wa, wb).allSatisfy { $0.startByte == $1.startByte && $0.startTime == $1.startTime }
        default:
            return false
        }
    }

    var isFading: Bool {
        if case .fading = self { return true }
        return false
    }

    var shownBytes: Int {
        switch self {
        case let .idle(shown), let .fading(shown, _, _):
            return shown
        }
    }

    func caughtUp(endBytes: Int) -> Bool {
        !isFading && shownBytes == endBytes
    }

    var fade: WordRevealFade? {
        if case let .fading(_, words, fade) = self {
            return WordRevealFade(words: words, fade: fade)
        }
        return nil
    }

    @discardableResult
    mutating func step(_ event: WordRevealEvent) -> [WordRevealEffect] {
        switch event {
        case let .tick(now):
            // Drop the words that have finished: their alpha is 1 whatever their entry says,
            // so `alpha` reads 1 for every byte before the first still-fading word. Only once
            // every word has shown does the phase go back to `idle`: the front of the list
            // leaving alone would move `shown` backwards.
            if case .fading(let shown, var words, let fade) = self {
                Self.pruneFinished(&words, now: now, fade: fade)
                self = words.isEmpty ? .idle(shown: shown) : .fading(shown: shown, words: words, fade: fade)
            }
            return []
        case let .shift(delta):
            if case .fading(let shown, var words, let fade) = self {
                for i in words.indices {
                    words[i].startTime += delta
                }
                self = .fading(shown: shown, words: words, fade: fade)
            }
            return []
        case let .commit(content, fade, arrival, chain, now, reducedMotion):
            return applyCommit(
                content: content,
                fade: fade,
                arrival: arrival,
                chain: chain,
                now: now,
                reducedMotion: reducedMotion
            )
        }
    }

    private mutating func applyCommit(
        content: String,
        fade: Float,
        arrival: WordRevealArrival,
        chain: WordRevealChain?,
        now: Double,
        reducedMotion: Bool
    ) -> [WordRevealEffect] {
        var words: [(startByte: UInt32, startTime: Double)]
        let from: Int
        let effectiveFade: Float = (reducedMotion && fade > 0) ? 0.15 : fade
        // The fade the kept words were given (which may differ from this commit's).
        var wasFade = effectiveFade
        switch arrival {
        case .kept:
            switch self {
            case let .idle(shown):
                words = []
                from = shown
            case let .fading(shown, existing, was):
                words = existing
                from = shown
                wasFade = was
            }
        case .entering:
            words = []
            from = 0
        case .landed, .replaced:
            words = []
            from = content.utf8.count
        }
        // Finished words are fully shown whatever the list says, so dropping them (under the
        // longer of the two fades, which is opaque under both) bounds the list to the words
        // still fading and leaves every byte's alpha where it was (upstream 0fe180b4b).
        Self.pruneFinished(&words, now: now, fade: max(wasFade, effectiveFade))

        var effects: [WordRevealEffect] = []
        let contentLen = content.utf8.count
        if contentLen > from && effectiveFade > 0 {
            let starts = Self.wordStarts(in: content, fromUTF8Byte: from)
            let own = words.last.map { max($0.startTime, now) } ?? now
            let chainAt = chain.map { $0.start(now: now, fade: effectiveFade) } ?? now
            let queued = Int(max(0.0, chainAt - now) / 0.0055)
            let pending = words.filter { $0.startTime > now }.count + starts.count + queued
            let stagger: Double
            if reducedMotion {
                stagger = 0.0
            } else {
                let k = min(max(Float(pending) / 24.0, 0.0), 1.0)
                stagger = Double(0.020 + (0.0055 - 0.020) * k)
            }
            var tn = chainAt > own ? (chainAt + stagger) : own
            for b in starts {
                words.append((b, tn))
                tn += stagger
            }
            if chain != nil, let last = words.last {
                effects.append(.started(last.startTime))
            }
        }

        if words.isEmpty {
            self = .idle(shown: contentLen)
        } else {
            self = .fading(shown: contentLen, words: words, fade: effectiveFade)
        }
        return effects
    }

    /// Drops the leading words that have finished fading at `now` (`prune_finished`). Their
    /// alpha is already 1, so removing them changes no byte's alpha.
    internal static func pruneFinished(_ words: inout [(startByte: UInt32, startTime: Double)], now: Double, fade: Float) {
        var done = 0
        if fade <= 0 {
            while done < words.count && now >= words[done].startTime { done += 1 }
        } else {
            while done < words.count && now - words[done].startTime >= Double(fade) { done += 1 }
        }
        if done > 0 {
            words.removeFirst(done)
        }
    }

    internal static func wordStarts(in string: String, fromUTF8Byte from: Int) -> [UInt32] {
        guard from < string.utf8.count else { return [] }
        let startIdx = string.utf8.index(string.startIndex, offsetBy: from)
        var out: [UInt32] = []
        // The character just before `from` says whether a new word can start there: an SSE
        // chunk that splits a word (`"hel"` then `"lo"`) continues the word already fading
        // rather than restarting its fade mid-word (upstream 0fe180b4b).
        var prevSpace = string.unicodeScalars[..<startIdx].last.map { $0.properties.isWhitespace } ?? true
        var byteOffset = from
        for scalar in string[startIdx...].unicodeScalars {
            let isSpace = scalar.properties.isWhitespace
            if !isSpace && prevSpace {
                out.append(UInt32(byteOffset))
            }
            prevSpace = isSpace
            byteOffset += scalar.utf8.count
        }
        return out
    }
}

/// Precomputed per-word reveal opacity mask mapped into element-local shaped coordinates.
internal struct WordFadeMask {
    var rects: [(rect: SIMD4<Float>, alpha: Float)]

    func alpha(for glyph: PositionedGlyph) -> Float {
        guard !rects.isEmpty else { return 1.0 }
        let cx = glyph.rect.x + glyph.rect.z * 0.5
        let cy = glyph.rect.y + glyph.rect.w * 0.5
        for entry in rects {
            let r = entry.rect
            if cx >= r.x - 0.5 && cx <= r.x + r.z + 0.5 && cy >= r.y - 0.5 && cy <= r.y + r.w + 0.5 {
                return entry.alpha
            }
        }
        return 1.0
    }
}

/// Commit payload describing one `El.reveal(wordFade:)` node.
internal struct WordRevealCommitEntry {
    var id: NodeId
    var parentId: NodeId? = nil
    var text: String
    var fade: Float
    var nodeTime: Double
    var timeScaled: Bool
}

/// Runtime storage for active `El.reveal(wordFade:)` text nodes and the window's reveal chain.
internal struct WordRevealStore: Sendable {
    /// Reveal states kept for texts that left the tree, newest first: a keyed child that comes back
    /// under its old path still shows its words (r349). One that never comes back would otherwise
    /// keep its entry for the window's life, so only this many stay and the oldest leave
    /// (`prune::REVEALS_KEPT`, r364).
    internal static let REVEALS_KEPT: Int = 64

    internal var phases: [NodeId: WordRevealPhase] = [:]
    private var texts: [NodeId: String] = [:]
    private var parentIds: [NodeId: NodeId] = [:]
    /// The reveal states `phases` keeps for texts that have left the tree, newest first, at most
    /// `REVEALS_KEPT` of them (`Runtime::reveals_kept`).
    internal private(set) var revealsKept: [NodeId] = []
    /// When each state was first created; upstream orders a batch that left together by its
    /// monotonically allocated `NodeId`, newest first, which Swift's path-hashed ids can't express.
    private var born: [NodeId: UInt64] = [:]
    private var nextBorn: UInt64 = 0
    internal var chain = WordRevealChain()

    /// Per-id side tables the store keeps alongside `phases` (the Swift analogue of the paths
    /// upstream keeps mapped while they hold reveal state); each is bounded with `phases`.
    internal var sideTableCounts: (texts: Int, parentIds: Int, born: Int) {
        (texts.count, parentIds.count, born.count)
    }

    func hasActiveFades(timeScaleOf: (NodeId) -> Float) -> Bool {
        phases.contains { id, phase in
            phase.isFading && timeScaleOf(id) > 0.0
        }
    }

    mutating func reset() {
        phases.removeAll(keepingCapacity: true)
        texts.removeAll(keepingCapacity: true)
        parentIds.removeAll(keepingCapacity: true)
        revealsKept.removeAll(keepingCapacity: true)
        born.removeAll(keepingCapacity: true)
        chain = WordRevealChain()
    }

    mutating func prune(exitedIds: [NodeId]) {
        guard !exitedIds.isEmpty else { return }
        for id in exitedIds where !revealsKept.contains(id) {
            forget(id)
        }
    }

    /// Caps orphaned reveal states that are no longer mounted in `mountedIds` to `REVEALS_KEPT` (`#1216`).
    mutating func capOrphans(mountedIds: Set<NodeId>) {
        guard !phases.isEmpty else {
            revealsKept.removeAll(keepingCapacity: true)
            return
        }
        var orphans = Set<NodeId>()
        for id in phases.keys where !mountedIds.contains(id) {
            orphans.insert(id)
        }
        boundKept(orphans: orphans)
    }

    private mutating func forget(_ id: NodeId) {
        phases.removeValue(forKey: id)
        texts.removeValue(forKey: id)
        parentIds.removeValue(forKey: id)
        born.removeValue(forKey: id)
    }

    /// Keeps the newest `REVEALS_KEPT` states of texts that left (`orphans`) and drops the rest,
    /// the oldest first (`prune_exited`, `commit/prune.rs:46-62`). Ones already kept are older
    /// than any that left with this commit.
    private mutating func boundKept(orphans: Set<NodeId>) {
        let kept = revealsKept.filter { orphans.contains($0) && phases[$0] != nil }
        let keptSet = Set(kept)
        var gone = orphans.filter { !keptSet.contains($0) && phases[$0] != nil }
            .sorted { (born[$0] ?? 0) > (born[$1] ?? 0) }
        gone.append(contentsOf: kept)
        if gone.count > Self.REVEALS_KEPT {
            for id in gone[Self.REVEALS_KEPT...] { forget(id) }
            gone.removeSubrange(Self.REVEALS_KEPT...)
        }
        revealsKept = gone
    }

    mutating func commit(
        entries: [WordRevealCommitEntry],
        presentIds: Set<NodeId>,
        retainIds: Set<NodeId>,
        prevMountedIds: Dictionary<NodeId, Int>.Keys,
        cut: Bool,
        instant: Bool,
        snapped: Bool,
        unprompted: Bool = false,
        reducedMotion: Bool
    ) {
        if cut {
            chain = WordRevealChain()
        }
        for entry in entries {
            if let pid = entry.parentId {
                parentIds[entry.id] = pid
            }
            let wasMounted = prevMountedIds.contains(entry.id)
            let prevPhase = phases[entry.id]
            if prevPhase == nil {
                born[entry.id] = nextBorn
                nextBorn &+= 1
            }
            let prevShown: Int = {
                switch prevPhase {
                case let .idle(s), let .fading(s, _, _): return s
                case nil: return 0
                }
            }()
            let utf8Len = entry.text.utf8.count
            let validBoundary: Bool = {
                guard prevShown <= utf8Len else { return false }
                let idx = entry.text.utf8.index(entry.text.startIndex, offsetBy: prevShown)
                return idx.samePosition(in: entry.text) != nil
            }()
            let arrival: WordRevealArrival
            // `snapped`: this commit snaps its own changes (`Tx.instant`, `Tx.settle`), so a live
            // text's rewrite shows whole. An unprompted commit snaps layout but still fades
            // appended words (upstream 0fe180b4b `commit_reveal(snapped)`).
            if cut || snapped || utf8Len < prevShown || !validBoundary {
                arrival = .replaced
            } else if prevPhase != nil {
                arrival = .kept
            } else if !wasMounted && !unprompted {
                // `mounted_late`: a text entering on a commit some input caused fades in from
                // none; one an unprompted commit brought lands whole (`commit_reveal`).
                arrival = .entering
            } else {
                arrival = .landed
            }

            var phase = prevPhase ?? .idle(shown: 0)
            let effects = phase.step(.commit(
                content: entry.text,
                fade: entry.fade,
                arrival: arrival,
                chain: entry.timeScaled ? nil : chain,
                now: entry.nodeTime,
                reducedMotion: reducedMotion
            ))
            for eff in effects {
                if case let .started(t) = eff {
                    chain.started(at: t)
                }
            }
            phases[entry.id] = phase
            texts[entry.id] = entry.text
        }

        if !phases.isEmpty {
            let currentParentIds = parentIds
            let previouslyKept = Set(revealsKept)
            var orphans: Set<NodeId> = []
            let keep: (NodeId) -> Bool = { id in
                if retainIds.contains(id) { return true }
                // A state that outlived its node keeps waiting for the child's return (r349), while
                // it is one of the newest `REVEALS_KEPT` that left (r364, below).
                if previouslyKept.contains(id) {
                    orphans.insert(id)
                    return true
                }
                // An instant parent unmount retains its child's reveal state across omission (`apply.rs:630`).
                if instant, let pid = currentParentIds[id], !presentIds.contains(pid) {
                    orphans.insert(id)
                    return true
                }
                return false
            }
            phases = phases.filter { keep($0.key) }
            texts = texts.filter { phases.keys.contains($0.key) }
            parentIds = parentIds.filter { phases.keys.contains($0.key) }
            born = born.filter { phases.keys.contains($0.key) }
            boundKept(orphans: orphans)
        }
    }

    mutating func tick(timeForNode: (NodeId) -> Double) {
        guard !phases.isEmpty else { return }
        for id in Array(phases.keys) {
            guard var phase = phases[id] else { continue }
            phase.step(.tick(now: timeForNode(id)))
            phases[id] = phase
        }
    }

    func mask(
        for id: NodeId,
        text: String,
        shaped: ShapedText,
        textSystem: TextSystem,
        pixelScale: Float,
        now: Double
    ) -> WordFadeMask? {
        guard let phase = phases[id],
              let fade = phase.fade,
              !fade.words.isEmpty,
              !text.isEmpty else {
            return nil
        }
        let textLen = text.utf8.count
        var entries: [(rect: SIMD4<Float>, alpha: Float)] = []
        for idx in fade.words.indices {
            let w = fade.words[idx]
            let a = fade.alpha(atUTF8Byte: w.startByte, now: now)
            if a >= 0.9999 { continue }
            let lo = min(Int(w.startByte), textLen)
            let rawHi = (idx + 1 < fade.words.count) ? Int(fade.words[idx + 1].startByte) : textLen
            let hi = min(rawHi, textLen)
            guard lo < hi else { continue }
            for r in textSystem.selectionRects(in: shaped, utf8Range: lo..<hi, pixelScale: pixelScale) {
                entries.append((r, a))
            }
        }
        guard !entries.isEmpty else { return nil }
        return WordFadeMask(rects: entries)
    }
}
