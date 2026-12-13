import Foundation
#if os(Android)
import Android
#endif
import RuneMotion

// MARK: - Handover & Scroll Sample Types (`motion_gate/check/handovers.rs`, `check/scroll.rs`)

/// One recorded `El.matched` handover on frame `frame`: `from` left the tree as `to` took over.
public struct MotionGateHandover: Sendable, Equatable {
    public var frame: Int
    public var from: String
    public var to: String
    public var fromRect: [Float]
    public var toRect: [Float]

    public init(frame: Int, from: String, to: String, fromRect: [Float], toRect: [Float]) {
        self.frame = frame
        self.from = from
        self.to = to
        self.fromRect = fromRect
        self.toRect = toRect
    }
}

/// Per-frame vertical scroll snapshot recorded for each mounted vertical scroll viewport.
public struct MotionGateScrollSample: Sendable, Equatable {
    public var path: String
    public var offsetY: Float
    public var maxY: Float
    public var pinned: Bool

    public init(path: String, offsetY: Float, maxY: Float, pinned: Bool) {
        self.path = path
        self.offsetY = offsetY
        self.maxY = maxY
        self.pinned = pinned
    }
}

public typealias ScrollSample = MotionGateScrollSample

// MARK: - Matched Handovers Checker (`motion_gate/check/handovers.rs`)

internal enum MotionGateHandovers {
    static let opacityTol: Float = 0.05
    static let firstStepCap: Float = 12.0

    struct FrameTrack: Hashable {
        let frame: Int
        let track: Int
    }

    struct Paired {
        var deaths: Set<FrameTrack> = []
        var births: Set<FrameTrack> = []
    }

    @inline(never)
    private static func mismatch(
        _ h: MotionGateHandover, _ detail: String, out: inout [MotionGateFinding]
    ) {
        out.append(MotionGateFinding(
            kind: "bad-handover", element: motionGateShort(h.from), frame: h.frame,
            detail: "matched handover to \(motionGateShort(h.to)): \(detail)"
        ))
    }

    static func check(_ rec: MotionGateRecording, out: inout [MotionGateFinding]) -> Paired {
        var paired = Paired()
        let rectTol = motionGateRule("bad-handover")
        for h in rec.handovers {
            let k = h.frame
            if k <= rec.start || k == 0 {
                continue
            }
            guard let fi = rec.index[h.from], let src = rec.tracks[fi].at(k - 1) else {
                mismatch(h, "source was not mounted on frame \(k - 1)", out: &out)
                continue
            }
            if rec.tracks[fi].at(k) != nil {
                mismatch(h, "source did not unmount on frame \(k)", out: &out)
                continue
            }
            guard let ti = rec.index[h.to] else {
                mismatch(h, "target never mounted", out: &out)
                continue
            }
            if rec.tracks[ti].at(k - 1) != nil {
                mismatch(h, "target was already mounted before frame \(k)", out: &out)
                continue
            }
            guard let dst = rec.tracks[ti].at(k) else {
                if let born = rec.tracks[ti].frames.first(where: { $0.0 > k })?.0 {
                    mismatch(h, "target arrived \(born - k) frame(s) late (frame \(born) instead of \(k))", out: &out)
                } else {
                    mismatch(h, "target did not mount on frame \(k)", out: &out)
                }
                continue
            }

            var vel = SIMD4<Float>.zero
            if k >= 2, let prev = rec.tracks[fi].at(k - 2) {
                var candidate = SIMD4<Float>.zero
                for i in 0..<4 { candidate[i] = src.rect[i] - prev.rect[i] }
                if (0..<4).contains(where: { abs(candidate[$0]) > 0.5 }) { vel = candidate }
            }
            var expected = vel
            for i in 0..<4 { expected[i] += src.rect[i] }
            let next = rec.tracks[ti].at(k + 1)
            var worst: Float = 0.0
            for a in 0..<4 {
                let err = dst.rect[a] - expected[a]
                if abs(err) <= rectTol {
                    continue
                }
                let smoothStart = next.map { n -> Bool in
                    let nextStep = (n.rect[a] - dst.rect[a]) - vel[a]
                    return err * nextStep > 0.0 && abs(err) <= 0.5 * abs(nextStep) + 1.0 && abs(err) <= firstStepCap
                } ?? false
                if !smoothStart {
                    worst = max(worst, abs(err))
                }
            }
            if worst > 0.0 {
                mismatch(h, String(
                    format: "target jumped %.1f pt from (%.0f,%.0f %.0f×%.0f) to (%.0f,%.0f %.0f×%.0f)", worst,
                    expected[0], expected[1], expected[2], expected[3],
                    dst.rect[0], dst.rect[1], dst.rect[2], dst.rect[3]
                ), out: &out)
                continue
            }
            if abs(dst.op - src.op) > opacityTol {
                mismatch(h, String(format: "opacity jumped %.2f → %.2f", src.op, dst.op), out: &out)
                continue
            }

            paired.deaths.insert(FrameTrack(frame: k, track: fi))
            paired.births.insert(FrameTrack(frame: k, track: ti))
        }
        return paired
    }
}

// MARK: - Excursion Checker (`motion_gate/check/excursion.rs`)

internal enum MotionGateExcursion {
    static let windowSeconds: Double = 2.0

    private static func centerY(_ s: MotionGateSnap) -> Float { s.rect[1] + s.rect[3] * 0.5 }

    // When a centered icon rotates, both sides of its bounding box can grow
    // and shrink without an actual reversal in either direction.
    static func centeredRotation(_ segment: [(Int, MotionGateSnap)]) -> Bool {
        guard let first = segment.first?.1, let last = segment.last?.1 else { return false }
        let (w0, h0) = (first.rect[2], first.rect[3])
        let (w1, h1) = (last.rect[2], last.rect[3])
        guard w0 > 0, h0 > 0, w1 > 0, h1 > 0 else { return false }
        let diagonal = min(hypot(w0, h0), hypot(w1, h1))
        var (minScale, maxScale) = (first.scale, first.scale)
        var (minW, maxW) = (w0, w0)
        var (minH, maxH) = (h0, h0)
        func center(_ s: MotionGateSnap) -> Vec2 {
            Vec2(s.rect[0] + s.rect[2] * 0.5 + (s.scrolled.first ?? 0),
                 centerY(s) + (s.scrolled.count > 1 ? s.scrolled[1] : 0))
        }
        let start = center(first)
        var prev = start
        var travel = Vec2.zero
        for (_, s) in segment.dropFirst() {
            minScale = min(minScale, s.scale)
            maxScale = max(maxScale, s.scale)
            minW = min(minW, s.rect[2])
            maxW = max(maxW, s.rect[2])
            minH = min(minH, s.rect[3])
            maxH = max(maxH, s.rect[3])
            let next = center(s)
            travel.x += abs(next.x - prev.x)
            travel.y += abs(next.y - prev.y)
            prev = next
        }
        guard maxScale - minScale <= 0.01,
              travel.x - abs(prev.x - start.x) <= 0.5,
              travel.y - abs(prev.y - start.y) <= 0.5 else { return false }
        return minW >= min(w0, w1) - 0.25 && minH >= min(h0, h1) - 0.25
            && maxW > max(w0, w1) + 0.5 && maxH > max(h0, h1) + 0.5
            && maxW <= diagonal + 0.5 && maxH <= diagonal + 0.5
    }

    static func maxTrackExcursion(_ rec: MotionGateRecording, _ t: MotionGateTrack) -> (Float, Int, Int)? {
        let fs = t.frames
        guard fs.count >= 3 else { return nil }
        let hz = rec.hz > 0.0 ? rec.hz : 60.0
        let win = Int(max(2.0, (windowSeconds * hz).rounded()))
        let faint = motionGateRule("faint")
        func visible(_ j: Int) -> Bool {
            let s = fs[j].1
            return MotionGateCheckHelpers.seen(s, rec.size)
                && s.op >= faint
                && (s.flags & (MotionGateSnapFlags.live | MotionGateSnapFlags.virtual)) == 0
        }
        var best: (Float, Int, Int)? = nil
        var segStart = 0
        while segStart < fs.count {
            if fs[segStart].0 < rec.start
                || (fs[segStart].1.flags & (MotionGateSnapFlags.live | MotionGateSnapFlags.virtual)) != 0 {
                segStart += 1
                continue
            }
            var segEnd = segStart
            while segEnd + 1 < fs.count {
                let ka = fs[segEnd].0
                let kb = fs[segEnd + 1].0
                if kb != ka + 1
                    || (fs[segEnd + 1].1.flags & (MotionGateSnapFlags.live | MotionGateSnapFlags.virtual)) != 0
                    || MotionGateCheckHelpers.userInputBetween(rec, ka + 1, kb) {
                    break
                }
                segEnd += 1
            }
            let len = segEnd - segStart + 1
            if len >= 3 {
                var tvScr = Array(repeating: Float(0), count: len)
                var tvOwn = Array(repeating: Float(0), count: len)
                var tvSc = Array(repeating: Float(0), count: len)
                for idx in 1..<len {
                    let s0 = fs[segStart + idx - 1].1
                    let s1 = fs[segStart + idx].1
                    let sc0 = s0.scrolled.count > 1 ? s0.scrolled[1] : 0
                    let sc1 = s1.scrolled.count > 1 ? s1.scrolled[1] : 0
                    tvScr[idx] = tvScr[idx - 1] + abs(centerY(s1) - centerY(s0))
                    tvOwn[idx] = tvOwn[idx - 1] + abs((centerY(s1) + sc1) - (centerY(s0) + sc0))
                    tvSc[idx] = tvSc[idx - 1] + abs(sc1 - sc0)
                }
                var a = 0
                for b in 0..<len {
                    if !visible(segStart + b) { continue }
                    let kb = fs[segStart + b].0
                    while a < b && (kb - fs[segStart + a].0 > win || !visible(segStart + a)) {
                        a += 1
                    }
                    if a < b && kb > rec.start && visible(segStart + a) {
                        let sa = fs[segStart + a].1
                        let sb = fs[segStart + b].1
                        let sca = sa.scrolled.count > 1 ? sa.scrolled[1] : 0
                        let scb = sb.scrolled.count > 1 ? sb.scrolled[1] : 0
                        let excScr = max(0.0, (tvScr[b] - tvScr[a]) - abs(centerY(sb) - centerY(sa)))
                        let excOwn = max(0.0, (tvOwn[b] - tvOwn[a]) - abs((centerY(sb) + scb) - (centerY(sa) + sca)))
                        let excSc = max(0.0, (tvSc[b] - tvSc[a]) - abs(scb - sca))
                        let exc = (excOwn > 0.05 || excSc > 0.05) ? excScr : 0.0
                        if best == nil || exc > best!.0 {
                            best = (exc, fs[segStart + a].0, kb)
                        }
                    }
                }
            }
            segStart = segEnd + 1
        }
        return best
    }

    static func check(_ rec: MotionGateRecording, loops: Set<Int>, out: inout [(Int, MotionGateFinding)]) {
        let thresh = motionGateRule("excursion")
        for (i, t) in rec.tracks.enumerated() where !loops.contains(i) {
            guard let (exc, k0, k1) = maxTrackExcursion(rec, t), exc >= thresh else { continue }
            out.append((i, MotionGateFinding(
                kind: "excursion",
                element: motionGateShort(t.path),
                frame: k0,
                detail: String(format: "y excursion %.1f pt over frames %d–%d", exc, k0, k1)
            )))
        }
    }
}

// MARK: - Ink Overlap Checker (`motion_gate/check/overlap.rs`)

internal enum MotionGateOverlap {
    static let minOp: Float = 0.15
    static let minInterArea: Float = 4.0

    struct Pair: Hashable {
        let a: Int
        let b: Int
    }

    static func isAncestor(_ tracks: [MotionGateTrack], anc: Int, node: Int) -> Bool {
        var cur = node
        var hops = 0
        while let p = tracks[cur].parent, p >= 0, p < tracks.count, hops < tracks.count {
            if p == anc { return true }
            cur = p
            hops += 1
        }
        return false
    }

    static func isTooltipTrack(_ tracks: [MotionGateTrack], _ index: Int) -> Bool {
        var i = index
        var hops = 0
        while i >= 0 && i < tracks.count && hops < tracks.count {
            if tracks[i].role == "tooltip" { return true }
            guard let p = tracks[i].parent else { return false }
            i = p
            hops += 1
        }
        return false
    }

    static func inHelpTip(_ rec: MotionGateRecording, frame k: Int, rect r: [Float]) -> Bool {
        guard k >= 0 && k < rec.tips.count, let tip = rec.tips[k] else { return false }
        let ia = MotionGateCheckHelpers.rectArea(MotionGateCheckHelpers.meet(r, tip))
        let ra = MotionGateCheckHelpers.rectArea(r)
        return ra > 0.0 && ia >= 0.8 * ra
    }

    private static func leafInkRect(
        _ rec: MotionGateRecording,
        index i: Int,
        snap s: MotionGateSnap,
        hasChild: Bool,
        frame k: Int
    ) -> [Float]? {
        if s.op < minOp || (s.flags & MotionGateSnapFlags.virtual) != 0 || !MotionGateCheckHelpers.seen(s, rec.size) {
            return nil
        }
        if isTooltipTrack(rec.tracks, i) {
            return nil
        }
        let rect: [Float]
        if let tr = s.textRect {
            rect = MotionGateCheckHelpers.onWindow(tr, rec.size)
        } else if !hasChild && (
            (s.flags & MotionGateSnapFlags.button) != 0
            || ((s.flags & MotionGateSnapFlags.text) != 0 && (rec.tracks[i].paintAt(k)?.paintsBox ?? false))
        ) {
            rect = MotionGateCheckHelpers.onWindow(s.vis, rec.size)
        } else {
            return nil
        }
        if MotionGateCheckHelpers.rectArea(rect) < minInterArea || inHelpTip(rec, frame: k, rect: rect) {
            return nil
        }
        return rect
    }

    private static func occluded(_ rec: MotionGateRecording, frame k: Int, a: Int, b: Int, inter: [Float]) -> Bool {
        guard let pa = rec.tracks[a].paintAt(k), let pb = rec.tracks[b].paintAt(k) else {
            return false
        }
        let low: Int
        let high: Int
        let lowRank: UInt32
        let highRank: UInt32
        if pa.rank <= pb.rank {
            (low, high, lowRank, highRank) = (a, b, pa.rank, pb.rank)
        } else {
            (low, high, lowRank, highRank) = (b, a, pb.rank, pa.rank)
        }
        let ia = MotionGateCheckHelpers.rectArea(inter)
        var anc = rec.tracks[high].parent
        var hops = 0
        while let m = anc, m >= 0, m < rec.tracks.count, hops < rec.tracks.count {
            if m == low || isAncestor(rec.tracks, anc: m, node: low) {
                break
            }
            if let ms = rec.tracks[m].at(k),
               let mp = rec.tracks[m].paintAt(k),
               mp.rank > lowRank,
               mp.rank <= highRank,
               ms.op >= 0.85,
               mp.opaque,
               MotionGateCheckHelpers.rectArea(MotionGateCheckHelpers.meet(ms.vis, inter)) >= 0.9 * ia {
                return true
            }
            anc = rec.tracks[m].parent
            hops += 1
        }
        return false
    }

    static func frameLeaves(_ rec: MotionGateRecording, frame k: Int) -> [(Int, [Float], Float)] {
        var hasChild = Array(repeating: false, count: rec.tracks.count)
        for t in rec.tracks {
            if t.at(k) != nil, let p = t.parent, p >= 0 && p < hasChild.count {
                hasChild[p] = true
            }
        }
        var leaves: [(Int, [Float], Float)] = []
        for (i, t) in rec.tracks.enumerated() {
            guard let s = t.at(k),
                  let r = leafInkRect(rec, index: i, snap: s, hasChild: hasChild[i], frame: k) else {
                continue
            }
            leaves.append((i, r, MotionGateCheckHelpers.rectArea(r)))
        }
        leaves.sort { $0.1[1] < $1.1[1] }
        return leaves
    }

    /// True when `a` and `b` share an ancestor marked with `MotionIntent.composite` on frame `k`,
    /// so their overlap is an intentional layered composition of one visual rather than colliding ink.
    private static func sameComposite(_ rec: MotionGateRecording, frame k: Int, a: Int, b: Int) -> Bool {
        var anc = rec.tracks[a].parent
        var hops = 0
        while let m = anc, m >= 0, m < rec.tracks.count, hops < rec.tracks.count {
            if let mp = rec.tracks[m].paintAt(k),
               mp.intends(.composite),
               isAncestor(rec.tracks, anc: m, node: b) {
                return true
            }
            anc = rec.tracks[m].parent
            hops += 1
        }
        return false
    }

    private static func frameOverlaps(_ rec: MotionGateRecording, frame k: Int, thresh: Float) -> [(Int, Int, [Float], Float)] {
        let leaves = frameLeaves(rec, frame: k)
        var hits: [(Int, Int, [Float], Float)] = []
        for u in 0..<leaves.count {
            let (a, ra, aa) = leaves[u]
            let aBottom = ra[1] + ra[3]
            if u + 1 < leaves.count {
                for v in (u + 1)..<leaves.count {
                    let (b, rb, ab) = leaves[v]
                    if rb[1] >= aBottom { break }
                    if isAncestor(rec.tracks, anc: a, node: b) || isAncestor(rec.tracks, anc: b, node: a) {
                        continue
                    }
                    let inter = MotionGateCheckHelpers.meet(ra, rb)
                    let ia = MotionGateCheckHelpers.rectArea(inter)
                    if ia < minInterArea { continue }
                    let ratio = ia / min(aa, ab)
                    if ratio > thresh
                        && !sameComposite(rec, frame: k, a: a, b: b)
                        && !occluded(rec, frame: k, a: a, b: b, inter: inter) {
                        hits.append((min(a, b), max(a, b), inter, ratio))
                    }
                }
            }
        }
        return hits
    }

    static func overlapFrames(_ rec: MotionGateRecording) -> Int {
        guard rec.start < rec.frames else { return 0 }
        let thresh = motionGateRule("ink-overlap")
        var count = 0
        for k in rec.start..<rec.frames {
            if !frameOverlaps(rec, frame: k, thresh: thresh).isEmpty {
                count += 1
            }
        }
        return count
    }

    static func overlapRects(_ rec: MotionGateRecording, frame k: Int) -> [[Float]] {
        frameOverlaps(rec, frame: k, thresh: motionGateRule("ink-overlap")).map { $0.2 }
    }

    static func check(_ rec: MotionGateRecording, out: inout [MotionGateFinding]) {
        guard rec.start < rec.frames else { return }
        let thresh = motionGateRule("ink-overlap")
        var active: [Pair: (k0: Int, k1: Int, ratio: Float, inter: [Float])] = [:]

        func emit(_ pair: Pair, _ ep: (k0: Int, k1: Int, ratio: Float, inter: [Float])) {
            let frames = ep.k1 - ep.k0 + 1
            let plural = frames == 1 ? "" : "s"
            out.append(MotionGateFinding(
                kind: "ink-overlap",
                element: motionGateShort(rec.tracks[pair.a].path),
                frame: ep.k0,
                detail: String(
                    format: "overlaps %@ by %.0f%% (%.0f pt²) at (%.0f,%.0f) for %d frame%@",
                    motionGateShort(rec.tracks[pair.b].path),
                    100.0 * ep.ratio,
                    MotionGateCheckHelpers.rectArea(ep.inter),
                    ep.inter[0],
                    ep.inter[1],
                    frames,
                    plural
                )
            ))
        }

        for k in rec.start..<rec.frames {
            var seenPairs: Set<Pair> = []
            for (a, b, inter, ratio) in frameOverlaps(rec, frame: k, thresh: thresh) {
                let pair = Pair(a: a, b: b)
                seenPairs.insert(pair)
                if var ep = active[pair] {
                    ep.k1 = k
                    if ratio > ep.ratio {
                        ep.ratio = ratio
                        ep.inter = inter
                    }
                    active[pair] = ep
                } else {
                    active[pair] = (k, k, ratio, inter)
                }
            }
            let ended = active.keys.filter { !seenPairs.contains($0) }
            for pair in ended {
                if let ep = active.removeValue(forKey: pair) {
                    emit(pair, ep)
                }
            }
        }
        for (pair, ep) in active.sorted(by: { $0.value.k0 < $1.value.k0 }) {
            emit(pair, ep)
        }
    }
}

// MARK: - Scroll-Fight & Unpinned Checkers (`motion_gate/check/scroll.rs`)

internal enum MotionGateScroll {
    static let opposeMinOffset: Float = 1.0
    static let opposeMinMax: Float = 0.5
    static let opposeFrames: Int = 2
    static let flipWindowSeconds: Double = 0.5

    static func check(_ rec: MotionGateRecording, out: inout [MotionGateFinding]) {
        guard !rec.scrollTracks.isEmpty else { return }
        let flipPt = motionGateRule("scroll-fight")
        let hz = rec.hz > 0.0 ? rec.hz : 60.0
        let flipWin = Int(max(1.0, (flipWindowSeconds * hz).rounded()))

        var byPath: [String: [(Int, MotionGateScrollSample)]] = [:]
        for (k, frameSamples) in rec.scrollTracks.enumerated() {
            for s in frameSamples {
                byPath[s.path, default: []].append((k, s))
            }
        }
        for path in byPath.keys.sorted() {
            guard let samples = byPath[path], samples.count >= 2 else { continue }
            var opposeStreak = 0
            var prevRun: (dir: Float, travel: Float, end: Int)? = nil
            var curDir: Float = 0
            var curTravel: Float = 0
            var lastMotionFrame = 0

            for idx in 1..<samples.count {
                let (k0, prev) = samples[idx - 1]
                let (k1, cur) = samples[idx]
                if k1 != k0 + 1
                    || k1 <= rec.start
                    || !prev.pinned
                    || !cur.pinned
                    || MotionGateCheckHelpers.userInputBetween(rec, k0, k1) {
                    opposeStreak = 0
                    prevRun = nil
                    curDir = 0
                    curTravel = 0
                    lastMotionFrame = 0
                    continue
                }
                let dMax = cur.maxY - prev.maxY
                let dOff = cur.offsetY - prev.offsetY

                if abs(dMax) >= opposeMinMax
                    && abs(dOff) >= opposeMinOffset
                    && (dMax > 0) != (dOff > 0) {
                    opposeStreak += 1
                    if opposeStreak == opposeFrames {
                        out.append(MotionGateFinding(
                            kind: "scroll-fight",
                            element: motionGateShort(path),
                            frame: k1,
                            detail: String(
                                format: "pinned offset moved %+.1f pt against max %+.1f pt for %d frames",
                                dOff, dMax, opposeStreak
                            )
                        ))
                    }
                } else {
                    opposeStreak = 0
                }

                if abs(dOff) > 0.01 {
                    let sgn: Float = dOff > 0 ? 1.0 : -1.0
                    if curDir == 0.0 || sgn == curDir {
                        curDir = sgn
                        curTravel += abs(dOff)
                    } else {
                        if curTravel >= flipPt {
                            prevRun = (curDir, curTravel, lastMotionFrame)
                        }
                        curDir = sgn
                        curTravel = abs(dOff)
                    }
                    // Count idle time between runs. Only a short reversal
                    // constitutes a fight with the pinned scroll controller.
                    lastMotionFrame = k1
                    if curTravel >= flipPt,
                       let pr = prevRun,
                       pr.dir != curDir,
                       k1 - pr.end <= flipWin,
                       !MotionGateCheckHelpers.userInputBetween(rec, pr.end, k1) {
                        out.append(MotionGateFinding(
                            kind: "scroll-fight",
                            element: motionGateShort(path),
                            frame: k1,
                            detail: String(
                                format: "pinned offset reversed (%+.1f pt then %+.1f pt within %.2f s)",
                                pr.dir * pr.travel,
                                curDir * curTravel,
                                Double(k1 - pr.end) / hz
                            )
                        ))
                        prevRun = nil
                    }
                }
            }
        }
    }

    static func unpinned(_ rec: MotionGateRecording, out: inout [MotionGateFinding]) {
        let tr = rec.tracks
        for t in tr {
            guard let pIdx = t.parent else { continue }
            let parent = tr[pIdx]
            var pinned: Int? = nil
            for (k, s) in t.frames {
                let viewport = parent.at(k).map { v in (0..<4).allSatisfy { abs(v.rect[$0] - s.vis[$0]) < 0.5 } } ?? false
                if !viewport || s.rect[3] <= s.vis[3] + 1.0 {
                    pinned = nil
                    continue
                }
                let below = s.rect[1] + s.rect[3] - (s.vis[1] + s.vis[3])
                if abs(below) < 0.5 {
                    pinned = k
                    continue
                }
                if let p = pinned, k > rec.start && below >= motionGateRule("unpinned")
                    && !MotionGateCheckHelpers.userInputBetween(rec, p, k) {
                    out.append(MotionGateFinding(
                        kind: "unpinned",
                        element: motionGateShort(t.path),
                        frame: k,
                        detail: String(format: "its end, pinned at frame %d, is %.1f pt below the viewport", p, below)
                    ))
                    pinned = nil
                }
            }
        }
    }
}

// MARK: - Transient Dwell Checker (`motion_gate/check/series.rs`)

internal enum MotionGateTransientDwell {
    static func transientDwell(
        _ rec: MotionGateRecording,
        loops: Set<Int>,
        parents: Set<Int>,
        out: inout [MotionGateFinding]
    ) {
        let hz = rec.hz > 0.0 ? rec.hz : 60.0
        let minFrames = Int(max(1.0, (Double(motionGateRule("transient-dwell")) * hz).rounded()))

        for (i, t) in rec.tracks.enumerated() {
            if loops.contains(i) || t.frames.isEmpty || MotionGateOverlap.isTooltipTrack(rec.tracks, i) {
                continue
            }
            // Sub-case A: words change briefly and change again within < 0.12 s.
            if t.words.count >= 2 {
                for idx in 1..<t.words.count {
                    let (k0, old) = t.words[idx - 1]
                    let (k1, new) = t.words[idx]
                    if k0 <= rec.start || k1 <= k0 || k1 - k0 >= minFrames {
                        continue
                    }
                    if MotionGateCheckHelpers.userInputBetween(rec, k0, k1)
                        || MotionGateCheckHelpers.startsWithWords(new, old)
                        || MotionGateCheckHelpers.startsWithWords(old, new)
                        || (!rec.countsRoll && MotionGateCheckHelpers.ticks(old, new)) {
                        continue
                    }
                    let shown = (k0..<k1).contains { k in
                        guard let s = t.at(k) else { return false }
                        return s.op >= 0.35
                            && MotionGateCheckHelpers.seen(s, rec.size)
                            && (s.flags & (MotionGateSnapFlags.live | MotionGateSnapFlags.virtual)) == 0
                    }
                    if shown {
                        out.append(MotionGateFinding(
                            kind: "transient-dwell",
                            element: motionGateShort(t.path),
                            frame: k0,
                            detail: String(
                                format: "\"%@\" changed to \"%@\" after %.0f ms (< 120 ms)",
                                motionGateHead(old, 32),
                                motionGateHead(new, 32),
                                Double(k1 - k0) / hz * 1000.0
                            )
                        ))
                    }
                }
            }

            // Sub-case B: leaf ink track reaches op >= 0.35 after start and drops < 0.15 or unmounts within < 0.12 s.
            if parents.contains(i) {
                continue
            }
            let fs = t.frames
            var j = 0
            while j < fs.count {
                let (kStart, s0) = fs[j]
                let startsNow = kStart > rec.start
                    && s0.op >= 0.35
                    && MotionGateCheckHelpers.seen(s0, rec.size)
                    && (s0.flags & MotionGateSnapFlags.ink) != 0
                    && (s0.flags & (MotionGateSnapFlags.live | MotionGateSnapFlags.virtual)) == 0
                    && (j == 0 || fs[j - 1].0 + 1 != kStart || fs[j - 1].1.op < 0.15 || !MotionGateCheckHelpers.seen(fs[j - 1].1, rec.size))
                if !startsNow {
                    j += 1
                    continue
                }
                var m = j + 1
                var vanishedAt: Int? = nil
                while m < fs.count {
                    if fs[m].0 != fs[m - 1].0 + 1 {
                        vanishedAt = fs[m - 1].0 + 1
                        break
                    }
                    if fs[m].1.op < 0.15 {
                        vanishedAt = fs[m].0
                        break
                    }
                    m += 1
                }
                if vanishedAt == nil && fs[m - 1].0 + 1 < rec.frames {
                    vanishedAt = fs[m - 1].0 + 1
                }
                if let kEnd = vanishedAt,
                   kEnd > kStart,
                   kEnd - kStart < minFrames,
                   !MotionGateCheckHelpers.userInputBetween(rec, max(0, kStart - 1), kEnd),
                   !rec.loads.contains(where: { kStart >= $0 && kStart <= $0 + 2 }),
                   !MotionGateOverlap.inHelpTip(rec, frame: kStart, rect: s0.vis) {
                    out.append(MotionGateFinding(
                        kind: "transient-dwell",
                        element: motionGateShort(t.path),
                        frame: kStart,
                        detail: String(
                            format: "shown for %.0f ms (< 120 ms) from frame %d to %d",
                            Double(kEnd - kStart) / hz * 1000.0,
                            kStart,
                            kEnd
                        )
                    ))
                }
                j = m
            }
        }
    }

    static func transientFlapCount(
        _ rec: MotionGateRecording,
        loops: Set<Int>,
        parents: Set<Int>
    ) -> Int {
        var tmp: [MotionGateFinding] = []
        transientDwell(rec, loops: loops, parents: parents, out: &tmp)
        return tmp.count
    }
}
