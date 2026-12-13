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
        reducedMotion: Bool,
        unit: RevealUnit = .word
    )
    case tick(now: Double)
    case shift(Double)
}

internal enum WordRevealEffect: Equatable, Sendable {
    case started(Double)
}

/// Timing belongs to a scheduled unit. Later chunks can have a different
/// duration, even if the two chunks are still fading together.
internal struct FadingUnit: Equatable, Sendable {
    var startTime: Double
    let startByte: UInt32
    let fade: Float

    init(_ byte: UInt32, _ start: Double, _ fade: Float) {
        self.startTime = start
        self.startByte = byte
        self.fade = fade
    }

    func alpha(at now: Double) -> Float {
        guard fade > 0 else { return now >= startTime ? 1 : 0 }
        let x = Float((now - startTime) / Double(fade))
        let inv = 1 - min(max(x, 0), 1)
        return 1 - inv * inv * inv
    }

    func finished(at now: Double) -> Bool {
        fade <= 0 ? now >= startTime : now - startTime >= Double(fade)
    }
}

internal struct WordRevealFade: Equatable, Sendable {
    let words: [FadingUnit]

    /// Finished words have already left the phase. An exclusive UTF-8 end
    /// equal to this boundary is therefore fully opaque.
    var firstFadingByte: Int? { words.first.map { Int($0.startByte) } }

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
        return lo == 0 ? 1 : words[lo - 1].alpha(at: now)
    }

    /// An earlier, longer fade may outlast a later one.
    func remaining(at now: Double) -> Float {
        words.reduce(0) { max($0, 1 - $1.alpha(at: now)) }
    }

    /// Scheduled starts are ordered, but a later unit with a shorter
    /// duration can already have nonzero alpha while an earlier one rounds to zero.
    func visibleCutoff(now: Double) -> Int? {
        words.first { $0.alpha(at: now) <= 0 }.map { Int($0.startByte) }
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
    case fading(shown: Int, words: [FadingUnit])

    var isFading: Bool {
        if case .fading = self { return true }
        return false
    }

    var shownBytes: Int {
        switch self {
        case let .idle(shown), let .fading(shown, _):
            return shown
        }
    }

    func caughtUp(endBytes: Int) -> Bool {
        !isFading && shownBytes == endBytes
    }

    var fade: WordRevealFade? {
        if case let .fading(_, words) = self {
            return WordRevealFade(words: words)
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
            if case .fading(let shown, var words) = self {
                Self.pruneFinished(&words, now: now)
                self = words.isEmpty ? .idle(shown: shown) : .fading(shown: shown, words: words)
            }
            return []
        case let .shift(delta):
            if case .fading(let shown, var words) = self {
                for i in words.indices {
                    words[i].startTime += delta
                }
                self = .fading(shown: shown, words: words)
            }
            return []
        case let .commit(content, fade, arrival, chain, now, reducedMotion, unit):
            return applyCommit(
                content: content,
                fade: fade,
                arrival: arrival,
                chain: chain,
                now: now,
                reducedMotion: reducedMotion,
                unit: unit
            )
        }
    }

    private mutating func applyCommit(
        content: String,
        fade: Float,
        arrival: WordRevealArrival,
        chain: WordRevealChain?,
        now: Double,
        reducedMotion: Bool,
        unit: RevealUnit
    ) -> [WordRevealEffect] {
        var words: [FadingUnit]
        let from: Int
        let effectiveFade = reducedMotion ? min(fade, 0.15) : fade
        switch arrival {
        case .kept:
            words = self.fade?.words ?? []
            from = shownBytes
        case .entering:
            words = []
            from = 0
        case .landed, .replaced:
            words = []
            from = content.utf8.count
        }
        Self.pruneFinished(&words, now: now)

        var effects: [WordRevealEffect] = []
        let contentLen = content.utf8.count
        if contentLen > from && effectiveFade > 0 {
            let starts = unit == .word ? Self.wordStarts(in: content, fromUTF8Byte: from)
                : Self.graphemeStarts(in: content, fromUTF8Byte: from)
            let own = words.last.map { max($0.startTime, now) } ?? now
            let chainAt = chain.map { $0.start(now: now, fade: effectiveFade) } ?? now
            let tick = unit == .word ? 0.0055 : Double(Float(0.004))
            let queued = Int(max(0.0, chainAt - now) / tick)
            let pending = words.count(where: { $0.startTime > now }) + starts.count + queued
            let stagger: Double
            if reducedMotion {
                stagger = 0.0
            } else if unit == .grapheme {
                // Short runs retain the word cadence. A long burst starts
                // all its units within 450 ms, including any queued starts.
                let k = min(Float(pending) / 48, 1)
                let base = Double(0.020 + (0.004 - 0.020) * k)
                stagger = pending > 1 ? min(base, 0.45 / Double(pending)) : base
            } else {
                let k = min(max(Float(pending) / 24.0, 0.0), 1.0)
                stagger = Double(0.020 + (0.0055 - 0.020) * k)
            }
            let appendingBurst = unit == .grapheme && words.last.map { $0.startTime >= now } == true
            var tn = chainAt > own ? chainAt + stagger : (appendingBurst ? own + stagger : own)
            for b in starts {
                words.append(FadingUnit(b, tn, effectiveFade))
                tn += stagger
            }
            if chain != nil, let last = words.last {
                effects.append(.started(last.startTime))
            }
        }

        if words.isEmpty {
            self = .idle(shown: contentLen)
        } else {
            self = .fading(shown: contentLen, words: words)
        }
        return effects
    }

    /// Drops the leading words that have finished fading at `now` (`prune_finished`). Their
    /// alpha is already 1, so removing them changes no byte's alpha.
    internal static func pruneFinished(_ words: inout [FadingUnit], now: Double) {
        // A finished interior entry still delimits the preceding unit's byte range.
        let done = words.firstIndex { !$0.finished(at: now) } ?? words.count
        if done > 0 { words.removeFirst(done) }
    }

    internal static func graphemeStarts(in string: String, fromUTF8Byte from: Int) -> [UInt32] {
        guard from >= 0, from < string.utf8.count else { return [] }
        // The last chunk may end inside a cluster in the combined text.
        // Advance to the next complete boundary, preserving the full string's
        // grapheme context (including regional-indicator pairs).
        var index = string.utf8.index(string.startIndex, offsetBy: from)
        while index < string.endIndex, index.samePosition(in: string) == nil {
            string.utf8.formIndex(after: &index)
        }
        var starts: [UInt32] = []
        while index < string.endIndex {
            if !string[index].isWhitespace {
                let byte = string.utf8.distance(from: string.startIndex, to: index)
                starts.append(UInt32(clamping: byte))
            }
            string.formIndex(after: &index)
        }
        return starts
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
    var byByte: WordRevealFade?
    var time: Double = 0

    func alpha(for glyph: PositionedGlyph) -> Float {
        if let byByte {
            return byByte.alpha(atUTF8Byte: UInt32(clamping: glyph.utf8Offset), now: time)
        }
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
    var unit: RevealUnit = .word
    var snaps: Bool = false
}

/// Runtime storage for active `El.reveal(wordFade:)` text nodes and the window's reveal chain.
internal struct WordRevealStore: Sendable {
    var fps: Float = 0
    var wake: Double?
    var fading = false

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

    var interactionBytes: Int {
        var bytes = InteractionHeap.table(phases) + PaintKeep.bytes(revealsKept)
        bytes += InteractionHeap.table(texts) + InteractionHeap.table(parentIds) + InteractionHeap.table(born)
        for case let .fading(_, words) in phases.values { bytes += PaintKeep.bytes(words) }
        return bytes
    }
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
        wake = nil
        fading = false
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
            let arrival: WordRevealArrival
            // The retained text is the last committed prefix, including bytes that
            // have yet to finish fading. Comparing UTF-8 directly also detects
            // truncation, a split scalar and canonically equivalent rewrites.
            if cut || snapped || entry.snaps ||
                (prevPhase != nil && !entry.text.utf8.starts(with: (texts[entry.id] ?? "").utf8)) {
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
                reducedMotion: reducedMotion,
                unit: entry.unit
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
        now: Double,
        identityBytes: Bool = false
    ) -> WordFadeMask? {
        guard let phase = phases[id],
              let fade = phase.fade,
              !fade.words.isEmpty,
              !text.isEmpty else {
            return nil
        }
        // In a by-line layout each glyph carries its original UTF-8 cluster
        // offset. Bidi runs, marks and ligatures can cross a selection rectangle.
        if identityBytes { return WordFadeMask(rects: [], byByte: fade, time: now) }
        let textLen = text.utf8.count
        var entries: [(rect: SIMD4<Float>, alpha: Float)] = []
        for idx in fade.words.indices {
            let w = fade.words[idx]
            let a = w.alpha(at: now)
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

extension Runtime {
    /// Decide before the previous node and virtual-row indices are replaced.
    /// A row scrolled into the window was already part of the list. New text
    /// inserted into a continuously mounted row still gets its own entrance.
    internal func prepareRevealSnaps(_ pass: MeasurePassResult, indices: [Int], concealing: Bool) {
        var replaced: [String: Bool] = [:]
        func isQuietRow(_ key: String, list: String) -> Bool {
            guard let previous = virtualSelectionSources[list], previous.places.index(of: key) != nil,
                  let current = pass.virtualExpansion.selectionSources[list] else { return false }
            if let changed = replaced[list] { return !changed }
            // A filter that removed every visible key presents a new view.
            let changed = previous.keys != current.keys && !previous.mounted.contains { row in
                guard previous.keys.indices.contains(row) else { return false }
                let key = previous.keys[row]
                return current.places.index(of: key) != nil
            }
            replaced[list] = changed
            return !changed
        }
        for i in indices {
            let node = pass.nodes[i]
            if concealing || node.isHidden || nodeIndexById[node.nodeId].map({ flatNodes[$0].isHidden }) == true {
                pass.snappedWordReveals.insert(i)
                continue
            }
            guard !virtualSelectionSources.isEmpty else { continue }
            var child = i
            while nodeIndexById[pass.nodes[child].nodeId] == nil, let parent = pass.nodes[child].parentIndex {
                if pass.nodes[parent].el.virtualEstimate != nil,
                   let key = pass.nodes[child].el.storageKeyId,
                   isQuietRow(key, list: pass.nodes[parent].path) {
                    pass.snappedWordReveals.insert(i)
                    break
                }
                child = parent
            }
        }
    }

    /// Maximum active fade under a growth row, excluding paused clocks.
    internal func subtreeRevealRemaining(at root: Int) -> Float {
        guard cxSettings.viewTimeScale > 0, !wordRevealStore.phases.isEmpty,
              flatNodes.indices.contains(root) else { return 0 }
        var remaining: Float = 0
        var i = root
        while i < flatNodes.count && (i == root || (flatNodes[i].parentIndex ?? -1) >= root) {
            let id = flatNodes[i].nodeId
            if let fade = wordRevealStore.phases[id]?.fade {
                let scale = scene.store.nodeTimeScale(id)
                if scale > 0 {
                    let now = scale == 1 ? lastScaledAnimNow : scene.store.nodeTime(id)
                    remaining = max(remaining, fade.remaining(at: now))
                    if remaining >= 0.999 { return 1 }
                }
            }
            i += 1
        }
        return remaining
    }
}
