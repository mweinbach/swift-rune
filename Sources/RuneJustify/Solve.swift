private func cube(_ x: Double) -> Double { x * x * x }

private func overflowCost(_ residual: Double, _ mode: Mode) -> Double {
    mode == .balanced ? 1e6 + residual * residual * 1e4 : 1e4 + residual * residual * 100
}

private func fit(_ p: Paragraph, _ start: Int, _ end: Int, _ width: Double,
                 _ o: Options, emergency: Bool) -> Line {
    let gaps = p.opportunities(start, end)
    let natural = p.natural(start, end)
    let last = end == p.count
    let hanging = max(p.endHangs[end - 1] * o.hanging, (p.endProtrusions?[end - 1] ?? 0) * o.protrusion)
    let opening = p.startProtrusions.map { $0[start] * o.protrusion } ?? (p.startHangs[start] * o.opening)
    let target = width + hanging + opening
    let delta = last && natural <= target ? 0 : target - natural
    let spaceBudget = gaps * p.space * (delta >= 0 ? o.stretch : o.shrink)
    let trackBudget = p.characters(start, end) * o.tracking
    let capacity = spaceBudget + trackBudget
    let ratio = capacity == 0 ? 0 : min(1, abs(delta) / capacity)
    let signed = delta < 0 ? -ratio : ratio
    var wordSpacing = gaps > 0 ? signed * spaceBudget / gaps : 0
    var residual = delta - signed * capacity
    let strain: Double
    if emergency && delta > 0 {
        strain = 100 * cube(delta / max(p.space, capacity + min(width * o.emergencyStretch, gaps * p.space)))
    } else if o.mode == .balanced {
        strain = 100 * cube(ratio + abs(residual) / max(capacity, gaps * p.space, p.space))
    } else {
        strain = 100 * cube(ratio)
    }
    var cost = 1 + strain * (delta < 0 ? o.compressionPenalty : 1)
    if last && start > 0 {
        let missing = max(0, o.lastLine * width - natural)
        switch o.ending {
        case .fit:
            let flex = max(p.space, gaps * p.space * o.stretch + trackBudget)
            cost += o.widowPenalty / 300 * min(10_000, 100 * cube(missing / flex))
        case .soft:
            cost += o.widowPenalty * (missing / width) * (missing / width)
        }
    }

    // A loose line can finish flush in balanced mode. The shrink limit is always hard.
    var relaxed = false
    if o.mode == .balanced && gaps > 0 && residual != 0 {
        let spacing = max(-p.space * o.shrink, wordSpacing + residual / gaps)
        let adjustment = spacing - wordSpacing
        relaxed = abs(adjustment) > 1e-9
        residual -= adjustment * gaps
        if abs(residual) < 1e-9 { residual = 0 }
        wordSpacing = spacing
    }
    if abs(residual) > 0.01 {
        cost += overflowCost(residual, residual < 0 ? o.mode : .strict)
    }
    if o.mode == .balanced && o.emergencyStretch > 0 && !emergency &&
        (delta > capacity * 1.2599210498948732 + 0.01 || abs(residual) > 0.01) {
        cost = .infinity
    }
    let fullness = delta == 0 ? 0 : delta / capacity
    let fitness = fullness < -0.5 ? 0 : fullness <= 0.5 ? 1 : fullness <= 1 ? 2 : 3
    return Line(start: start, end: end, width: width, natural: natural, wordSpacing: wordSpacing,
                tracking: signed * o.tracking, hanging: hanging, opening: opening, residual: residual,
                relaxed: relaxed, last: last, fitness: fitness, cost: cost)
}

private func targetCount(_ p: Paragraph, _ widths: [Double], _ lines: LineCount?) throws -> Int {
    switch lines {
    case nil: return 0
    case .exactly(let count):
        guard count > 0 else { throw Invalid.lineCount }
        return count <= p.count ? count : 0
    case .ragged:
        var count = 0
        var start = 0
        while start < p.count {
            var end = start + 1
            let width = widths[min(count, widths.count - 1)]
            while end < p.count && p.natural(start, end + 1) <= width { end += 1 }
            count += 1
            start = end
        }
        return count
    }
}

/// Choose breaks for the entire paragraph. The last width repeats for subsequent
/// lines. The first viable pass wins, with emergency scoring only if necessary.
public func solve(_ p: Paragraph, measure: [Double], options o: Options = Options()) throws -> Layout {
    guard !measure.isEmpty, measure.allSatisfy({ $0.isFinite && $0 > 0 }) else { throw Invalid.measure }
    let target = try targetCount(p, measure, o.lines)
    let fractions = [o.shrink, o.lastLine, o.hanging, o.opening, o.protrusion]
    let numeric = [o.stretch, o.tracking, o.compressionPenalty, o.emergencyStretch, o.adjacentPenalty, o.widowPenalty]
    guard fractions.allSatisfy({ (0...1).contains($0) }),
          numeric.allSatisfy({ $0.isFinite && $0 >= 0 }) else { throw Invalid.policy }
    if p.isEmpty { return Layout(lines: [], cost: 0, candidates: 0) }
    guard p.space.isFinite, p.space > 0 else { throw Invalid.space }

    // Each break retains the cheapest path for every next width and previous
    // fitness class. Equal widths beyond the final measure share a state.
    let classes = o.adjacentPenalty == 0 ? 1 : 4
    let rows = target > 0 ? target + 1 : min(measure.count, p.count + 1)
    let openRows = target > 0 ? target : rows
    let states = rows * classes
    let widest = measure.max()!
    let maxOpening = p.startProtrusions.map { ($0.max() ?? 0) * o.protrusion }
        ?? ((p.startHangs.max() ?? 0) * o.opening)
    let monotone = p.isMonotone(o)
    let balanced = o.mode == .balanced && o.emergencyStretch > 0
    let terminal = (p.count * states + target * classes)..<((p.count + 1) * states)
    var candidates = 0
    var previous = [Int](repeating: 0, count: terminal.upperBound)
    for emergency in [false, true] {
        var costs = [Double](repeating: .infinity, count: previous.count)
        costs[classes == 4 ? 1 : 0] = 0
        var reachable = [0]
        for end in 1...p.count {
            let destination = end * states
            for start in reachable.reversed() {
                var lastFit: Line?
                for row in 0..<openRows {
                    let base = start * states + row * classes
                    guard costs[base..<(base + classes)].contains(where: { $0.isFinite }) else { continue }
                    let line = fit(p, start, end, measure[min(row, measure.count - 1)], o, emergency: emergency)
                    lastFit = line
                    candidates += 1
                    let slot = destination + min(row + 1, rows - 1) * classes + (classes == 4 ? line.fitness : 0)
                    for f in 0..<classes {
                        let jump = start > 0 && abs(f - line.fitness) > 1
                        let cost = costs[base + f] + line.cost + (jump ? o.adjacentPenalty : 0)
                        if cost < costs[slot] {
                            costs[slot] = cost
                            previous[slot] = base + f
                        }
                    }
                }
                // Earlier starts are even wider. Only prune if the widest available
                // measure and maximum optical opening still cannot improve the tight states.
                if monotone, let line = lastFit {
                    let bound = line.residual + (widest - line.width) + maxOpening - line.opening
                    if bound < -0.01 {
                        if balanced && !emergency { break }
                        let floor = 1 + overflowCost(bound, o.mode)
                        if (min(1, rows - 1)...min(end, rows - 1)).allSatisfy({
                            costs[destination + $0 * classes] <= floor
                        }) { break }
                    }
                }
            }
            if costs[destination..<(destination + states)].contains(where: { $0.isFinite }) {
                reachable.append(end)
            }
        }
        guard let best = terminal.min(by: { costs[$0] < costs[$1] }), costs[best].isFinite else { continue }
        var slot = best
        var breaks = 0
        while slot >= states {
            breaks += 1
            slot = previous[slot]
        }
        slot = best
        var lines: [Line] = []
        lines.reserveCapacity(breaks)
        while slot >= states {
            let source = previous[slot]
            let width = measure[min(source % states / classes, measure.count - 1)]
            var line = fit(p, source / states, slot / states, width, o, emergency: emergency)
            if line.start > 0 && abs(source % classes - line.fitness) > 1 { line.cost += o.adjacentPenalty }
            lines.append(line)
            slot = source
        }
        lines.reverse()
        return Layout(lines: lines, cost: costs[best], candidates: candidates)
    }
    throw Invalid.measure
}
