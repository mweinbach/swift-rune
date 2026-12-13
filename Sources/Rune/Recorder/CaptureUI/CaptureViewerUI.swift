import Foundation
import RuneMotion

extension CaptureViewer {
    /// Drive a player from a shell event, applying only the wake effects here.
    @discardableResult
    public mutating func dispatch(_ event: Event, tx: inout Tx) -> Bool {
        var redraw = false
        for effect in dispatch(event) {
            switch effect {
            case .redraw: redraw = true
            case .wakeAt(let due): tx.wakeAt(due)
            }
        }
        return redraw
    }

    @discardableResult
    public mutating func poll(_ now: Double, tx: inout Tx) -> Bool {
        guard case .playing(let token, let due, _) = loaded?.playback, now >= due else { return false }
        return dispatch(.timerDue(token, now: now), tx: &tx)
    }

    @discardableResult
    public mutating func key(_ key: KeyEvent, tx: inout Tx) -> Bool {
        guard let loaded else { return false }
        let event: Event
        switch key.key {
        case .arrowLeft: event = key.mods.alt ? .jumpNextSuspicious(-1) : .stepFrame(-1)
        case .arrowRight: event = key.mods.alt ? .jumpNextSuspicious(1) : .stepFrame(1)
        case .home: event = .seekFrame(0)
        case .end: event = .seekFrame(max(0, loaded.analysis.retainedFrameCount - 1))
        case .tab: event = .cycleOverlap
        case .escape: event = .clearSelection
        case .space, .text(" "): event = .togglePlay(now: tx.clock)
        case .text("j"), .text("J"): event = .jumpFirstSuspicious
        case .text("1"): event = .setTab(.deltas)
        case .text("2"): event = .setTab(.semantics)
        case .text("3"): event = .setTab(.diagnostics)
        case .text("t"), .text("T"): event = .toggleTrails
        case .text("u"), .text("U"): event = .toggleUnchanged
        case .text("c"), .text("C"): event = .cycleCadence(now: tx.clock)
        default: return false
        }
        dispatch(event, tx: &tx)
        return true
    }

    #if !os(WASI)
    public mutating func open(_ url: URL) {
        do {
            let cap = try Runecap.read(from: url)
            dispatch(.loadRunecap(cap, sourceLabel: url.lastPathComponent))
        } catch {
            dispatch(.loadError(String(describing: error), sourceLabel: url.lastPathComponent))
        }
    }
    #endif

    /// Embeds the three-pane inspector in arbitrary application state.
    public func view<Host>(_ keyPath: WritableKeyPath<Host, Self>) -> El<Host> {
        let ui = CaptureViewerTheme.ui
        switch state {
        case .empty:
            return col().key("runecap-viewer-empty").wFull().hFull().center().gap(8).p(24).bg(ui.bg)
                .child(text("Offline .runecap viewer").size(18).bold().color(ui.text))
                .child(text("Open a saved .runecap v1 file to inspect frame timing, geometry and semantic changes.")
                    .size(13).color(ui.textSecondary))
        case .error(let label, let message):
            return col().key("runecap-viewer-error").wFull().hFull().center().gap(8).p(24).bg(ui.bg)
                .child(text("Failed to open .runecap bundle").size(18).bold().color(CaptureViewerTheme.jump))
                .child(text(label ?? "In-memory capture").size(12).mono().color(ui.textSecondary))
                .child(text(message).size(13).color(ui.text))
        case .loaded(let loaded):
            return CaptureViewerUI(loaded: loaded, path: keyPath).root()
        }
    }

    public func view() -> El<CaptureViewer> { view(\.self) }
}

struct CaptureViewerUI<Host> {
    typealias T = CaptureViewerTheme
    typealias Event = CaptureViewer.Event
    let loaded: CaptureViewer.Loaded
    let path: WritableKeyPath<Host, CaptureViewer>
    var analysis: CaptureAnalysis { loaded.analysis }
    var cap: Runecap { loaded.analysis.runecap }
    var ui: ThemeTokens { T.ui }

    func root() -> El<Host> {
        let main: El<Host> = row().key("runecap-viewer-main").grow().minH(0).wFull().itemsStretch()
            .child(stage()).child(inspector())
        return col().key("runecap-viewer-root").wFull().hFull().minH(0).bg(ui.bg)
            .child(topBar()).child(main).child(timeline())
    }

    func label(_ title: String, _ color: Color? = nil, size: Float = 12) -> El<Host> {
        text(title).size(size).color(color ?? ui.text).ellipsis()
    }

    func caption(_ title: String, _ color: Color? = nil) -> El<Host> {
        label(title, color ?? ui.textSecondary, size: 11).mono()
    }

    func button(_ id: String, _ title: String, active: Bool = false, _ event: Event) -> El<Host> {
        button(id, title, active: active) { _ in event }
    }

    func button(_ id: String, _ title: String, active: Bool = false,
                action: @escaping (Double) -> Event) -> El<Host> {
        let path = path
        return row().key("runecap-" + id).role(.button).label(title).cursor(.pointer).focusable()
            .h(24).px(8).center().rounded(5)
            .bg(active ? T.selected.alpha(0.17) : ui.controlTrack).hover(ui.hover)
            .child(label(title, active ? T.selected : ui.text, size: 11).bold())
            .onClick { state, tx in
                let event = action(tx.clock)
                state[keyPath: path].dispatch(event, tx: &tx)
            }
    }

    func click(_ element: El<Host>, event: Event) -> El<Host> {
        let path = path
        return element.cursor(.pointer).hover(ui.hover).onClick { state, tx in
            state[keyPath: path].dispatch(event, tx: &tx)
        }
    }

    func pill(_ title: String, _ color: Color) -> El<Host> {
        row().center().px(7).h(19).rounded(10).bg(color.alpha(0.13)).child(label(title, color, size: 11))
    }

    private func topBar() -> El<Host> {
        var bar: El<Host> = row().key("runecap-topbar").wFull().h(38).px(12).gap(7)
            .itemsCenter().bg(ui.card).border(0.5, ui.separator)
            .child(label(loaded.sourceLabel ?? "capture.runecap", size: 14).bold().grow().minW(0))
            .child(pill(cap.privacy.isStrict ? "Strict" : "Allowlist", T.selected))
        if cap.truncation.truncated { bar = bar.child(pill("Truncated", T.moved)) }
        if let first = analysis.initialFocus.target {
            let gap = analysis.initialFocus.geometryGap ? " (gap)" : ""
            bar = bar.child(button("jump-first", "First bad #\(first.observedFrame)\(gap)", active: true,
                                   .jumpFirstSuspicious))
                .child(button("susp-prev", "Prev bad", .jumpNextSuspicious(-1)))
                .child(button("susp-next", "Next bad", .jumpNextSuspicious(1)))
        }
        return bar.child(button("toggle-trails", "Trails", active: loaded.showTrails, .toggleTrails))
            .child(button("toggle-unchanged", "All boxes", active: loaded.showUnchanged, .toggleUnchanged))
    }

    private func stage() -> El<Host> {
        let path = path, loaded = loaded
        let viewport = analysis.viewportPt
        let size = String(format: "%.0f × %.0f pt  ·  %.2f×", viewport.x, viewport.y, cap.identity.deviceScale)
        var hud: El<Host> = row().key("runecap-stage-hud").wFull().h(28).px(12).itemsCenter().gap(8)
            .child(caption(size).grow())
        if let issue = analysis.suspicious(at: loaded.frame).first {
            hud = hud.child(pill(issue.reason.shortLabel, T.jump).key("runecap-stage-susp-pill"))
        }
        var panel: El<Host> = col().key("runecap-stage-col").minW(0).grow().clip().child(hud)
        if analysis.isRewindDisabled {
            panel = panel.child(banner("rewind-off", "Rewind was off. Showing freeze-time semantic bounds."))
        } else if analysis.initialFocus.geometryGap, let issue = analysis.initialFocus.target {
            let oldest = analysis.observedFrameIndex(0)
            let last = analysis.observedFrameIndex(analysis.retainedFrameCount - 1)
            panel = panel.child(banner("gap", "No geometry for #\(issue.observedFrame). Retained #\(oldest)–\(last)."))
        }
        let canvas: El<Host> = canvasWith { size, _ in loaded.stageShape(size) }
        let stage = canvas.key("runecap-stage-canvas").grow().wFull().minH(0).clip()
            .label("Recorded element bounds").onDrag { state, drag, tx in
                guard drag.phase == .down else { return }
                let point = SIMD2(drag.local.x, drag.local.y)
                let size = SIMD2(drag.size.x, drag.size.y)
                state[keyPath: path].dispatch(.stageClick(point: point, stageSize: size), tx: &tx)
            }
        if loaded.cachedDeltas.count > CaptureViewer.Loaded.maxStageBoxes {
            let count = loaded.cachedDeltas.count - CaptureViewer.Loaded.maxStageBoxes
            panel = panel.child(caption("\(count) more changes in this frame", T.moved)
                .key("runecap-stage-omitted-deltas").px(12))
        }
        var footer: El<Host> = row().key("runecap-stage-footer").itemsCenter().h(32).px(12).gap(10)
            .child(caption("Jump", T.jump)).child(caption("Move", T.moved))
            .child(caption("Appear", T.appeared)).child(caption("Gone", T.disappeared))
        if loaded.overlapCandidates.count > 1 {
            footer = footer.child(button("cycle-overlap",
                "Overlap \(loaded.overlapIndex + 1)/\(loaded.overlapCandidates.count)", .cycleOverlap))
        } else {
            footer = footer.child(caption("Click a box to inspect").grow().minW(0))
        }
        return panel.child(stage).child(footer)
    }

    private func banner(_ id: String, _ message: String) -> El<Host> {
        row().key("runecap-banner-" + id).px(12).py(6).wFull().bg(T.moved.alpha(0.10))
            .child(label(message, T.moved, size: 11))
    }

    private func timeline() -> El<Host> {
        let path = path, loaded = loaded
        let count = analysis.retainedFrameCount
        let scrub: El<Host>
        if count > 0 {
            let canvas: El<Host> = canvasWith { size, _ in loaded.timelineShape(size) }
            scrub = canvas.key("runecap-scrub-track").wFull().h(58).rounded(4).clip().bg(T.well)
                .role(.slider).label("Timeline frame scrubber").cursor(.resizeEw)
                .onDrag { state, drag, tx in
                    guard drag.phase != .up, drag.local.x.isFinite, drag.size.x.isFinite else { return }
                    let fraction = min(1, max(0, drag.local.x / max(1, drag.size.x)))
                    let index = min(count - 1, Int(fraction * Float(count)))
                    state[keyPath: path].dispatch(.seekFrame(index), tx: &tx)
                }
        } else {
            scrub = row().key("runecap-timeline-empty").h(58).wFull().center().bg(T.well)
                .child(caption("No retained timeline frames"))
        }
        let playing = loaded.playback.isPlaying
        var bar: El<Host> = row().key("runecap-transport").h(24).wFull().itemsCenter().gap(6)
        bar = bar.child(button("play", playing ? "Pause" : "Play", active: playing) { .togglePlay(now: $0) })
            .child(button("prev", "Prev", .stepFrame(-1))).child(button("next", "Next", .stepFrame(1)))
            .child(button("cadence", loaded.cadence.label) { .cycleCadence(now: $0) })
            .child(caption(readout(), ui.text))
        bar = bar.child(label("Space play   ← → step   Alt + ← → suspicious   J first bad   1 / 2 / 3 tabs",
                              ui.textSecondary, size: 11).grow().minW(0))
        let panel: El<Host> = col().key("runecap-timeline-panel").wFull().h(104).px(12).py(8).gap(6)
            .bg(ui.card).border(0.5, ui.separator).child(scrub).child(bar)
        // The former scrubber describes a different file. Do not leave
        // stale geometry over the empty state during a default exit fade.
        return count == 0 ? panel.instantChanges() : panel
    }

    private func readout() -> String {
        guard let frame = loaded.currentRetainedFrame else { return "0 timeline frames" }
        let observed = analysis.observedFrameIndex(frame)
        let time = String(format: "%+.1f ms", cap.timelineFrames[frame].relMS)
        var dt = "dt —"
        if let ms = analysis.frameIntervalMS(frame) {
            dt = String(format: ms >= Runecap.idleGapThresholdMS ? "idle %.0f ms" : "dt %.2f ms", ms)
        }
        return "\(frame + 1)/\(analysis.retainedFrameCount)  ·  obs #\(observed)  ·  \(time)  ·  \(dt)"
    }
}
