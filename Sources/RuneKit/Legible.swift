import Rune

/// Composite in linear light on an opaque surface. A non-finite opacity carries no ink.
internal func opaqueOver(_ foreground: Color, _ fill: Color) -> Color {
    let a = foreground.a.isFinite ? min(1, max(0, foreground.a)) : 0
    return (a < 1 ? fill.mix(with: foreground, t: a) : foreground).alpha(1)
}

internal func ratioOver(_ foreground: Color, _ fill: Color) -> Float {
    opaqueOver(foreground, fill).contrastRatio(with: fill)
}

internal func worstContrast(_ foreground: Color, _ fills: [Color]) -> Float {
    guard let base = fills.first?.alpha(1) else { return .infinity }
    return fills.reduce(Float.infinity) { min($0, ratioOver(foreground, opaqueOver($1, base))) }
}

private func minContrastOpaque(_ fg: Color, _ fills: [Color]) -> Float {
    fills.reduce(Float.infinity) { min($0, fg.contrastRatio(with: $1)) }
}

private func luminance(_ color: Color) -> Double {
    let y = Double(color.luminance)
    return y.isFinite ? min(1, max(0, y)) : 0
}

/// Interpolate toward black or white in OKLab. Clipping RGB components independently
/// changes the hue of saturated colors, so reduce chroma at fixed lightness instead.
private struct InkPath {
    let start: [Float]
    let end: [Float]

    init(_ from: Color, _ to: Color) {
        start = from.toOKLab()
        end = to.toOKLab()
    }

    func color(_ fraction: Float) -> Color {
        func component(_ i: Int) -> Float { start[i] + (end[i] - start[i]) * fraction }
        let l = min(1, max(0, component(0)))
        let a = component(1), b = component(2)
        let alpha = min(1, max(0, component(3)))
        func inGamut(_ color: Color, tolerance: Float = 0) -> Bool {
            let bounds = (-tolerance)...(1 + tolerance)
            return bounds.contains(color.r) && bounds.contains(color.g) && bounds.contains(color.b)
        }
        let color = Color.fromOKLabUnclamped([l, a, b, alpha])
        if inGamut(color, tolerance: 1e-5) {
            return Color(r: min(1, max(0, color.r)), g: min(1, max(0, color.g)), b: min(1, max(0, color.b)), a: alpha)
        }
        var best = Color.fromOKLab([l, 0, 0, alpha])
        var low: Float = 0, high: Float = 1
        for _ in 0..<24 {
            let mid = (low + high) * 0.5
            let candidate = Color.fromOKLabUnclamped([l, a * mid, b * mid, alpha])
            if inGamut(candidate) {
                best = candidate
                low = mid
            } else {
                high = mid
            }
        }
        return best
    }

    func search(from: Float = 0, until reached: (Color) -> Bool) -> (low: Float, high: Float) {
        var low = from, high: Float = 1
        for _ in 0..<24 {
            let mid = (low + high) * 0.5
            if reached(color(mid)) { high = mid } else { low = mid }
        }
        return (low, high)
    }

    func nearest(on fills: [Color], tight: Bool, until reached: (Color) -> Bool) -> Color {
        let (low, high) = search(until: reached)
        let candidate = color(high)
        if tight {
            let other = color(low)
            if minContrastOpaque(other, fills) > minContrastOpaque(candidate, fills) { return other }
        }
        return candidate
    }
}

/// Return opaque text meeting a WCAG contrast floor where possible. Prefer the original
/// lightness direction and fall back to the strongest achievable contrast on this fill.
public func legible(_ foreground: Color, _ fill: Color, min minimum: Float) -> Color {
    let surface = fill.alpha(1)
    let fg = opaqueOver(foreground, surface)
    guard minimum.isFinite && minimum > 1 && fg.contrastRatio(with: surface) < minimum else { return fg }
    func pole(_ dark: Bool) -> Color { dark ? .black : .white }
    let ownSide = fg.luminance <= surface.luminance
    let same = pole(ownSide).contrastRatio(with: surface)
    let other = pole(!ownSide).contrastRatio(with: surface)
    let dark = same >= min(minimum, other) ? ownSide : !ownSide
    let end = pole(dark)
    let reach = end.contrastRatio(with: surface)
    guard reach >= minimum else { return end }
    let path = InkPath(fg, end)
    let start: Float = dark == ownSide ? 0 : path.search { ($0.luminance <= surface.luminance) == dark }.low
    let goal = min(minimum * 1.01, reach)
    return path.color(path.search(from: start) { $0.contrastRatio(with: surface) >= goal }.high)
}

/// Sorted WCAG inequalities give disjoint allowed luminance intervals, including those
/// between a light and a dark surface. Solve in Double to retain very narrow intervals.
internal enum ContrastWindows {
    static func windows(_ sorted: [Double], minimum: Double) -> [ClosedRange<Double>] {
        var output: [ClosedRange<Double>] = []
        var lower = 0.0
        for y in sorted {
            let upper = min((y + 0.05) / minimum - 0.05, 1)
            if lower <= upper { output.append(lower...upper) }
            lower = max(lower, (y + 0.05) * minimum - 0.05)
        }
        if lower <= 1 { output.append(lower...1) }
        return output
    }

    static func feasible(_ sorted: [Double], _ minimum: Double) -> Bool {
        var lower = 0.0
        for y in sorted {
            if lower <= min((y + 0.05) / minimum - 0.05, 1) { return true }
            lower = max(lower, (y + 0.05) * minimum - 0.05)
        }
        return lower <= 1
    }

    static func highestReach(_ sorted: [Double], cap: Double) -> Double {
        var low = 1.0, high = max(1, cap)
        for _ in 0..<36 {
            let mid = (low + high) * 0.5
            if feasible(sorted, mid) { low = mid } else { high = mid }
        }
        return low
    }
}

/// Keep passing ink unchanged. Otherwise choose the closest in-gamut ink that works on
/// every surface, or maximize its worst contrast when the requested floor is impossible.
public func legibleOnAll(_ foreground: Color, _ fills: [Color], min minimum: Float) -> Color {
    guard let base = fills.first?.alpha(1), minimum.isFinite, minimum > 1,
          worstContrast(foreground, fills) < minimum else { return foreground }
    let resolved = fills.map { opaqueOver($0, base) }
    let start = opaqueOver(foreground, base)
    let sorted = resolved.map(luminance).sorted()
    let goal = min(Double(minimum), 21) * 1.01
    let tight = !ContrastWindows.feasible(sorted, goal)
    let reach = tight ? ContrastWindows.highestReach(sorted, cap: goal) : goal
    let y = luminance(start)
    let windows = ContrastWindows.windows(sorted, minimum: reach)
    if windows.contains(where: { $0.contains(y) }) { return start }

    let darker = windows.last(where: { $0.upperBound < y }).map { interval in
        InkPath(start, .black).nearest(on: resolved, tight: tight) { luminance($0) <= interval.upperBound }
    }
    let lighter = windows.first(where: { $0.lowerBound > y }).map { interval in
        InkPath(start, .white).nearest(on: resolved, tight: tight) { luminance($0) >= interval.lowerBound }
    }
    let best: Color
    if let darker, let lighter {
        let from = start.toOKLab()
        func distance(_ candidate: Color) -> Float {
            let to = candidate.toOKLab()
            let l = to[0] - from[0], a = to[1] - from[1], b = to[2] - from[2]
            return (l * l + a * a + b * b).squareRoot()
        }
        best = distance(darker) <= distance(lighter) ? darker : lighter
    } else {
        best = darker ?? lighter ?? start
    }
    if tight && minContrastOpaque(start, resolved) >= minContrastOpaque(best, resolved) { return start }
    return best
}
