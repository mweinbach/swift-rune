// crates/rune/src/motion_gate/check/scroll.rs
import Foundation

extension MotionGateScroll {
    private typealias Flags = MotionGateSnapFlags
    private typealias Check = MotionGateCheckHelpers

    // Synthetic recordings may supply parent indices directly. Bound the walk
    // just as the general motion checker does for incomplete or cyclic ancestry.
    private static func ancestors(of index: Int, tracks: [MotionGateTrack]) -> [Int] {
        var chain: [Int] = []
        var next = tracks[index].parent
        while let id = next, tracks.indices.contains(id), chain.count < tracks.count {
            chain.append(id)
            next = tracks[id].parent
        }
        return chain
    }

    private static func skipped(_ rec: MotionGateRecording, _ frame: Int) -> Bool {
        if rec.instant.indices.contains(frame), rec.instant[frame] { return true }
        return rec.loads.contains { frame >= $0 && frame - $0 <= 2 }
    }

    /// The ordinary pixel-jitter rule excludes scroll. A pinned footer or
    /// sticky header, however, must not drift out and back during a scroll.
    static func pinnedTailJitter(_ rec: MotionGateRecording, loops: Set<Int>,
                                 out: inout [(Int, MotionGateFinding)]) {
        let threshold = motionGateRule("pinned-tail-jitter")
        let faint = motionGateRule("faint")
        let hz = rec.hz > 0 && rec.hz.isFinite ? rec.hz : 60
        let window = max(2, Int(exactly: (2 * hz).rounded()) ?? 120)
        let pinned = rec.scrollTracks.map { Set($0.lazy.filter(\.pinned).map(\.path)) }
        let userInputs = Set(rec.inputs.lazy.filter { !$0.1.hasPrefix("event") }.map(\.0))
        for (id, track) in rec.tracks.enumerated() {
            let frames = track.frames
            guard !loops.contains(id), track.role != "textbox", frames.count >= 3,
                  frames.contains(where: { $0.1.flags & Flags.scrolling != 0 }) else { continue }
            let parents = ancestors(of: id, tracks: rec.tracks)
            func y(_ index: Int) -> Float {
                if track.paint.indices.contains(index), let exact = track.paint[index]?.exactPx { return exact.y }
                return frames[index].1.rect[1]
            }
            func eligible(_ index: Int) -> Bool {
                let (k, snap) = frames[index]
                if snap.flags & (Flags.exiting | Flags.live | Flags.virtual) != 0 || skipped(rec, k) { return false }
                if track.paint.indices.contains(index), track.paint[index]?.instant == true { return false }
                return !MotionGatePainted.marked(track, frame: k, kind: "pinned-tail-jitter")
                    && !MotionGatePainted.marked(track, frame: k, kind: "pixel-jitter")
            }
            func stableScale(_ index: Int) -> Bool {
                let (k0, previous) = frames[index - 1], (k1, current) = frames[index]
                if abs(current.scale - previous.scale) > 1e-5 { return false }
                for parent in parents {
                    let p = rec.tracks[parent]
                    if let s0 = p.at(k0), let s1 = p.at(k1), abs(s1.scale - s0.scale) > 1e-5 { return false }
                }
                return true
            }
            func visible(_ index: Int) -> Bool {
                let snap = frames[index].1
                return snap.op >= faint && Check.seen(snap, rec.size)
            }
            func anchored(_ index: Int) -> Bool {
                let (k, snap) = frames[index]
                guard snap.flags & Flags.scrolling != 0 else { return false }
                if abs(snap.stuck) > 0.5 { return true }
                guard pinned.indices.contains(k), !pinned[k].isEmpty else { return false }
                return parents.contains { pinned[k].contains(rec.tracks[$0].path) }
            }

            var best: (distance: Float, start: Int, end: Int)?
            // Split on gaps and user input. Include a stationary pre-input
            // sample to catch a jump on frame one, but respect the deceleration
            // phase of a retarget that was already in flight.
            var start = 0
            while start < frames.count {
                let frame = frames[start].0
                guard frame >= rec.start else { start += 1; continue }
                var end = start
                while end + 1 < frames.count, frames[end + 1].0 == frames[end].0 + 1,
                      !userInputs.contains(frames[end + 1].0) { end += 1 }
                var first = start
                if userInputs.contains(frame), start >= 2, frames[start - 1].0 + 1 == frame,
                   frames[start - 2].0 + 2 == frame {
                    let previous = y(start - 1) - y(start - 2)
                    if abs(previous) < 0.1, eligible(start - 1), visible(start - 1) {
                        first -= 1
                    } else if abs(previous) >= 0.1 {
                        while first < end, (y(first + 1) - y(first)) * previous > 0 { first += 1 }
                    }
                }
                while first <= end {
                    guard eligible(first) else { first += 1; continue }
                    var last = first
                    let height = frames[first].1.rect[3]
                    while last < end, eligible(last + 1),
                          abs(frames[last + 1].1.rect[3] - height) <= 0.5, stableScale(last + 1) {
                        last += 1
                    }
                    if last - first >= 2 {
                        // Half the excess path length over net displacement is
                        // exactly the amount of travel in the wrong direction.
                        var distance: Float = 0, count = 0
                        var left = first, leftDistance: Float = 0, leftCount = 0
                        for right in first...last {
                            if right > first { distance += abs(y(right) - y(right - 1)) }
                            if anchored(right) { count += 1 }
                            if right == first { leftCount = count; continue }
                            if !visible(right) { continue }
                            let k = frames[right].0
                            while left < right && (k - frames[left].0 > window || !visible(left)) {
                                left += 1
                                leftDistance += abs(y(left) - y(left - 1))
                                if anchored(left) { leftCount += 1 }
                            }
                            guard left < right, k > rec.start, count > leftCount else { continue }
                            let backtrack = max(0, distance - leftDistance - abs(y(right) - y(left))) / 2
                            if backtrack >= threshold, backtrack > (best?.distance ?? 0) {
                                best = (backtrack, frames[left].0, k)
                            }
                        }
                    }
                    first = last + 1
                }
                start = end + 1
            }
            if let hit = best {
                let detail = String(format: "drifted %.2f px out and back while scrolling over frames %d–%d",
                                    hit.distance, hit.start, hit.end)
                out.append((id, .init(kind: "pinned-tail-jitter", element: motionGateShort(track.path),
                                      frame: hit.start, detail: detail)))
            }
        }
    }

    private struct Pair: Hashable {
        let header: Int
        let body: Int
    }
    private struct Overlap {
        let frame: Int
        let detail: String
        var extra = 0
    }

    /// Find even a fractional strip of body text above a held fold header.
    /// Text behind an opaque header is correctly occluded and may overlap.
    static func foldHeaderOverlap(_ rec: MotionGateRecording, out: inout [MotionGateFinding]) {
        let tracks = rec.tracks
        guard tracks.count >= 3, rec.frames > rec.start + 1,
              tracks.contains(where: { $0.frames.contains { $0.1.stuck > 0.5 } }) else { return }
        let threshold = motionGateRule("fold-header-overlap")
        let parents = tracks.indices.map { Set(ancestors(of: $0, tracks: tracks)) }
        var hits: [Pair: Overlap] = [:]
        for frame in (rec.start + 1)..<rec.frames where !skipped(rec, frame) {
            for (row, track) in tracks.enumerated() {
                guard let snap = track.at(frame), snap.flags & Flags.growing != 0,
                      snap.flags & (Flags.exiting | Flags.virtual) == 0,
                      let previous = track.at(frame - 1), snap.rect[3] < previous.rect[3] - 0.1 else { continue }
                for (header, ht) in tracks.enumerated() where header != row && parents[header].contains(row) {
                    guard let hs = ht.at(frame), hs.stuck > 0.5, hs.flags & Flags.exiting == 0,
                          hs.op >= 0.15, Check.seen(hs, rec.size) else { continue }
                    let h = Check.onWindow(hs.vis, rec.size)
                    guard h[2] > 1, h[3] > 1 else { continue }
                    let paint = ht.paintAt(frame)
                    var scale: Float = 1
                    if let exact = paint?.exactPx, hs.rect[2] > 1 {
                        scale = max(1, (exact.z - exact.x) / hs.rect[2])
                    }
                    let tolerance = threshold / scale
                    for (body, bt) in tracks.enumerated() {
                        guard body != header, body != row, parents[body].contains(row),
                              !parents[body].contains(header), !parents[header].contains(body),
                              let bs = bt.at(frame), bs.flags & (Flags.exiting | Flags.virtual) == 0,
                              bs.op >= 0.15, Check.seen(bs, rec.size),
                              bs.textRect != nil || bs.flags & Flags.text != 0 else { continue }
                        let b = Check.onWindow(bs.textRect ?? bs.vis, rec.size)
                        let width = min(b[0] + b[2], h[0] + h[2]) - max(b[0], h[0])
                        guard width > 1 else { continue }
                        let detail: String
                        if body > header, b[3] >= tolerance, b[1] <= h[1] - tolerance {
                            detail = String(format: "lifted body peeked %.2f px above sticky header %@",
                                            (h[1] - b[1]) * scale, motionGateShort(ht.path))
                        } else if paint?.opaque != true, paint != nil || hs.flags & Flags.text != 0 {
                            let intersection = Check.meet(h, b)
                            guard intersection[2] > 1, intersection[3] >= tolerance else { continue }
                            detail = String(format: "lifted body overlapped sticky header %@ by %.1fx%.1f pt",
                                            motionGateShort(ht.path), intersection[2], intersection[3])
                        } else { continue }
                        let pair = Pair(header: header, body: body)
                        if hits[pair] != nil { hits[pair]?.extra += 1 }
                        else { hits[pair] = Overlap(frame: frame, detail: detail) }
                    }
                }
            }
        }
        let ordered = hits.sorted {
            ($0.value.frame, $0.key.header, $0.key.body) < ($1.value.frame, $1.key.header, $1.key.body)
        }
        for (pair, hit) in ordered {
            let suffix = hit.extra > 0 ? " (and \(hit.extra) later frames)" : ""
            out.append(.init(kind: "fold-header-overlap", element: motionGateShort(tracks[pair.body].path),
                             frame: hit.frame, detail: hit.detail + suffix))
        }
    }
}
