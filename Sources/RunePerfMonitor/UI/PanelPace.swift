import Rune

enum PaceTier: String, Hashable, Sendable { case calm, slipping, lagging }

/// Effective refresh headroom measured by p95 work time. Sparse app redraws
/// on an idle display do not reduce an otherwise healthy pace estimate.
struct DisplayPace: Equatable, Sendable {
    let targetHz: UInt32
    let vsyncMs: Double
    let paceHz: UInt32
    let tier: PaceTier
    let p95Ms: Double?

    var primary: String {
        tier == .calm ? "\(targetHz) Hz" : "\(paceHz)/\(targetHz) Hz"
    }

    func tooltip(_ activity: Activity, breaches: Int, capture: Capture, workBudgetMs: Double? = nil) -> String {
        let work = workBudgetMs ?? vsyncMs
        let distinct = work.isFinite && work > 0 && abs(work - vsyncMs) >= 0.05
        var result = tier == .calm ? "Display pace · \(targetHz) Hz (full refresh)"
            : "Display pace · \(paceHz) of \(targetHz) Hz (\(tier.rawValue))"
        result += "\nVsync \(format1(vsyncMs)) ms"
        if distinct { result += " · Work \(format1(work)) ms" }
        if let p95Ms { result += " · p95 \(format1(p95Ms)) ms" }
        switch activity {
        case .rest: result += "\nCadence: Rest (window idle)"
        case .idle: result += "\nCadence: Idle (0 draws/s)"
        case .active(let hz) where hz.isFinite: result += "\nCadence: \(wholeHz(hz)) draws/s on demand"
        case .active: result += "\nCadence: Active on demand"
        case .phantomWake(let hz) where hz.isFinite: result += "\nPhantom wake: \(wholeHz(hz)) unchanged wakes/s"
        case .phantomWake: result += "\nPhantom wake"
        case .unknown: result += "\nCadence: Warming up"
        }
        if breaches > 0 {
            result += distinct ? "\n\(breaches) over \(format1(work)) ms work budget" : "\n\(breaches) over budget"
        }
        if capture != .live {
            result += breaches > 0 ? " · " : "\n"
            result += capture == .frozen ? "Frozen" : "Armed"
        }
        return result
    }
}

func binRepMs(_ bin: BinMetrics?) -> Double? {
    guard let bin, bin.lowerMs.isFinite, bin.lowerMs >= 0 else { return nil }
    guard let upper = bin.upperExclusiveMs, upper.isFinite && upper >= bin.lowerMs else { return bin.lowerMs }
    return (bin.lowerMs + upper) * 0.5
}

func resolveTargetRefresh(_ displayHz: Double?) -> (targetHz: UInt32, vsyncMs: Double) {
    let raw = displayHz.flatMap { $0.isFinite && $0 > 0 ? $0 : nil } ?? 60
    let target = UInt32(min(1_000, max(1, raw.rounded())))
    return (target, 1_000 / Double(target))
}

func computeDisplayPace(displayHz: Double?, count: Int, p95: BinMetrics?) -> DisplayPace {
    let (target, vsync) = resolveTargetRefresh(displayHz)
    let work = count > 0 ? binRepMs(p95) : nil
    let pace: UInt32
    if let work, work > vsync { pace = max(1, min(target - 1, UInt32(1_000 / work))) }
    else { pace = target }
    let tier: PaceTier = pace == target ? .calm : (pace * 4 >= target * 3 ? .slipping : .lagging)
    return DisplayPace(targetHz: target, vsyncMs: vsync, paceHz: pace, tier: tier, p95Ms: work)
}

extension PanelView {
    func paceCluster(_ keyPrefix: String, compact: Bool, showNotes: Bool) -> Element {
        let ink = switch pace.tier {
        case .calm: theme.textChrome
        case .slipping: theme.amber
        case .lagging: theme.vermilion
        }
        let breaches = window.latency.breaches
        let note = compact ? PanelType.metaMed : PanelType.headerNoteMed
        var cluster = row().key(keyPrefix + "-pace").gap(5).itemsBaseline().shrink(0)
            .help(pace.tooltip(window.activity, breaches: breaches, capture: window.capture,
                                workBudgetMs: window.latency.budgetMs))
            .helpDelay(0).helpSide(.top)
            .child(ltr(pace.primary, compact ? PanelType.metaMed : PanelType.headerValue, ink))
        if showNotes {
            if pace.tier == .lagging && breaches > 0 {
                cluster = cluster.child(ltr("· \(breaches) over", note, theme.vermilion))
            }
            if case .phantomWake(let hz) = window.activity {
                cluster = cluster.child(ltr("· Wake \(wholeHz(hz))/s", note, theme.amber))
            }
            if window.capture == .frozen {
                cluster = cluster.child(ltr("· Frozen", note, theme.textMuted))
            } else if window.capture == .armedTrigger {
                cluster = cluster.child(ltr("· Armed", note, theme.amber))
            }
        }
        return cluster
    }

    func rendererChip(_ key: String) -> Element {
        let label = renderer.isCpu ? "CPU" : "GPU"
        return row().key(key).h(16).px(5).rounded(3).bg(theme.surface2)
            .border(0.5, theme.borderWeak).center().shrink(0)
            .help(label + " renderer").helpDelay(0).helpSide(.top)
            .child(ltr(label, PanelType.chip, theme.textMuted))
    }
}
