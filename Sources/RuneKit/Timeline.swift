#if !RuneKitCoreOnly || RuneKitTimeline
import Foundation
import Rune

public enum TimelineKeyAction: Equatable, Sendable {
    case zoomIn, zoomOut, fit, stepFrames(Int64), jumpStart, jumpEnd, toggleSnap, escape
}

public func decodeTimelineKey(_ event: KeyEvent) -> TimelineKeyAction? {
    let mods = event.mods
    guard !mods.alt else { return nil }
    switch decodeZoomPanKey(event) {
    case .zoomIn: return .zoomIn
    case .zoomOut: return .zoomOut
    case .fit: return .fit
    case nil: break
    }
    guard !mods.ctrl && !mods.cmd else { return nil }
    switch event.key {
    case .arrowLeft: return .stepFrames(mods.shift ? -10 : -1)
    case .arrowRight: return .stepFrames(mods.shift ? 10 : 1)
    case .home: return .jumpStart
    case .end: return .jumpEnd
    case .text("s"), .text("S"): return .toggleSnap
    case .escape: return .escape
    default: return nil
    }
}

public func trackHeaderElKey(_ key: String, _ trackID: String) -> String { "\(key):header:\(trackID)" }

/// A frame-accurate, two-axis virtualized timeline. Bind to application-owned state
/// with `Timeline(\App.timeline).build(app.timeline, size: size, kit: kit)`.
public struct Timeline<State> {
    private let lens: Headless.Lens<TimelineState>
    private var key = "timeline"
    private var label = "Timeline"
    private var headerWidth = TimelineDefaults.headerWidth
    private var rulerHeight = TimelineDefaults.rulerHeight
    private var readOnly = false
    private var showTimecode = true
    private var validator: DragValidator?
    private var header: ((TimelineTrack, Int, Kit) -> El<State>)?
    private var transaction: ((inout State, TimelineDragTransaction, inout Tx) -> Void)?
    private var playhead: ((inout State, Int64, inout Tx) -> Void)?

    public init(_ keyPath: WritableKeyPath<State, TimelineState>) { lens = .init(keyPath) }
    public init(lens: Headless.Lens<TimelineState>) { self.lens = lens }
    public init(get: @escaping (State) -> TimelineState, set: @escaping (inout State, TimelineState) -> Void) {
        self.lens = .init(get: get, set: set)
    }

    public func key(_ key: String) -> Self { var c = self; c.key = key; return c }
    public func label(_ label: String) -> Self { var c = self; c.label = kitNonblank(label) ?? "Timeline"; return c }
    public func readOnly(_ on: Bool = true) -> Self { var c = self; c.readOnly = on; return c }
    public func showTimecode(_ on: Bool) -> Self { var c = self; c.showTimecode = on; return c }
    public func headerWidth(_ width: Float) -> Self {
        var c = self
        if width.isFinite && width >= 40 { c.headerWidth = width }
        return c
    }
    public func rulerHeight(_ height: Float) -> Self {
        var c = self
        if height.isFinite && height >= 16 { c.rulerHeight = height }
        return c
    }
    public func trackHeader(_ render: @escaping (TimelineTrack, Int, Kit) -> El<State>) -> Self {
        var c = self; c.header = render; return c
    }
    public func validateDrag(_ check: @escaping DragValidator) -> Self {
        var c = self; c.validator = check; return c
    }
    public func onTransaction(_ f: @escaping (inout State, TimelineDragTransaction, inout Tx) -> Void) -> Self {
        var c = self; c.transaction = f; return c
    }
    public func onPlayhead(_ f: @escaping (inout State, Int64, inout Tx) -> Void) -> Self {
        var c = self; c.playhead = f; return c
    }

    private func keyboard(_ state: inout State, _ event: KeyEvent, _ tx: inout Tx) -> Bool {
        guard let action = decodeTimelineKey(event) else { return false }
        var emitted: [TimelineDragTransaction] = []
        var frame: Int64?
        let handled = lens.update(&state) { tl -> Bool in
            switch action {
            case .zoomIn:
                if tl.zoomBy(Double(ImageZoomMath.step)) { tx.instant() }
            case .zoomOut:
                if tl.zoomBy(1 / Double(ImageZoomMath.step)) { tx.instant() }
            case .fit:
                if tl.fitContent() { tx.instant() }
            case .jumpStart:
                tl.setPlayhead(0)
                frame = 0
            case .jumpEnd:
                tl.setPlayhead(tl.contentEndFrame)
                frame = tl.playhead
            case .stepFrames(let n):
                tl.setPlayhead(tl.playhead.timelineAdding(n))
                frame = tl.playhead
            case .toggleSnap:
                tl.snapConfig.enabled.toggle()
                tx.announce(tl.snapConfig.enabled ? "Timeline snapping enabled" : "Timeline snapping disabled")
            case .escape:
                if tl.phase == .idle {
                    guard tl.clearSelection() else { return false }
                    tx.announce("Cleared clip selection")
                    tx.liveOnly()
                } else {
                    let before = tl.playhead
                    emitted = tl.cancelInteraction(&tx)
                    if before != tl.playhead { frame = tl.playhead }
                    tx.announce("Cancelled timeline edit")
                }
            }
            return true
        }
        if let frame {
            if action != .escape { tx.liveOnly() }
            playhead?(&state, frame, &tx)
        }
        for item in emitted { transaction?(&state, item, &tx) }
        return handled
    }

    private func interactivePane(_ pane: El<State>, ruler: Bool) -> El<State> {
        pane.onWheel { state, event, tx in
            lens.update(&state) { $0.handleWheel(event, tx: &tx) }
        }.onMagnify { state, event, tx in
            lens.update(&state) { $0.handleMagnify(event, tx: &tx) }
        }.onDrag { state, drag, tx in
            if drag.phase == .down { tx.focus(key, ring: false) }
            var frame: Int64?
            let emitted = lens.update(&state) { tl -> [TimelineDragTransaction] in
                let before = tl.playhead
                let event = ruler ? tl.rulerEvent(drag) : tl.laneEvent(drag, readOnly: readOnly, mods: tx.mods)
                let emitted = tl.stepInteraction(event, tx: &tx, validator: validator)
                if before != tl.playhead { frame = tl.playhead }
                return emitted
            }
            if let frame { playhead?(&state, frame, &tx) }
            for item in emitted { transaction?(&state, item, &tx) }
        }
    }

    private func defaultHeader(_ track: TimelineTrack, _ kit: Kit) -> El<State> {
        let flags = (track.locked ? "L" : "") + (track.muted ? "M" : "") + (track.solo ? "S" : "")
        let accent = track.tone == .accent ? kit.c.borderFocus : track.tone.color(kit)
        let label: El<State> = text(track.name).font(kit.ty.smallMedium)
            .color(track.locked ? kit.c.textMuted : kit.c.textBase).truncate()
        let name: El<State> = row().gap(6).centerY().minW(0).grow()
            .child(el().size(3, 18).radius(1.5).bg(accent).shrink()).child(label)
        var body: El<State> = row().sizeFull().px(8).gap(6).centerY().justifyBetween().child(name)
        if !flags.isEmpty { body = body.child(text(flags).font(kit.ty.mono).color(kit.c.textFaint).shrink()) }
        return body
    }

    private func headers(_ tl: TimelineState, _ kit: Kit, width: Float, height: Float) -> El<State> {
        var corner: El<State> = row().key("\(key):corner").size(width, height).centerY().px(8).gap(6)
            .justifyBetween().bg(kit.c.layer01).borderSides(bottom: 1, color: kit.c.borderMuted).clipSoft(0)
        if showTimecode {
            // The wrapper preserves Swift's earlier timecode target. Its child
            // carries the addressable readout and fixed-size live text.
            let readout: El<State> = text(tl.playheadText.get()).key("\(key):playhead-readout")
                .wFull().h(16).font(kit.ty.mono).color(kit.c.textBase).liveText(tl.playheadText)
            corner = corner.child(el().key("\(key):timecode").minW(0).grow().h(16).child(readout))
            corner = corner.child(text(tl.readoutText.get()).key("\(key):delta-readout")
                .w(60).h(16).shrink().font(kit.ty.mono).color(kit.c.textAccent).liveText(tl.readoutText))
        }
        var pane: El<State> = el().key("\(key):headers").size(width, tl.viewport.viewportSize.y).clipSoft(0)
        for (index, track, y) in tl.visibleBands {
            let content = header?(track, index, kit) ?? defaultHeader(track, kit)
            let item: El<State> = el().key(trackHeaderElKey(key, track.id)).role(.rowHeader).label(track.name)
                .absolute(x: 0, y: y).size(width, track.height).clipSoft(0).child(content)
            pane = pane.child(item)
        }
        return col().key("\(key):header-col").w(width).bg(kit.c.layer01).child(corner).child(pane)
    }

    private func cursor(_ tl: TimelineState) -> Cursor {
        if tl.interaction.isPanning { return .grabbing }
        if case .draggingClip(_, let kind, _) = tl.phase {
            if case .move = kind { return .grabbing }
            return .resizeEw
        }
        return tl.hoveredClip == nil ? .default : .grab
    }

    public func build(_ state: TimelineState, size: Vec2, kit: Kit) -> El<State> {
        let w = size.x.isFinite ? max(1, size.x) : 1
        let h = size.y.isFinite ? max(1, size.y) : 1
        let width = max(40, min(headerWidth, w * 0.5))
        let height = max(16, min(rulerHeight, h * 0.5))
        let lane = Vec2(max(1, w - width), max(1, h - height))
        state.surfaces.prepare(lane, kit: kit, rulerHeight: height)
        state.syncLiveShapes()
        var ruler: El<State> = el().key("\(key):ruler").role(.slider).roleDescription("time ruler")
            .label("Timeline ruler").size(lane.x, height).clipSoft(0).cursor(.pointer)
            .child(canvasLive(state.rulerShape).key("\(key):ruler-canvas")
                .absolute(x: 0, y: 0).size(lane.x, height).a11yHidden())
        for tick in state.visibleRulerTicks() where tick.major && tick.x >= -8 && tick.x <= lane.x - 12 {
            ruler = ruler.child(text("\(tick.frame)f").key("\(key):tick:\(tick.frame)")
                .font(kit.ty.small).color(kit.c.textMuted).absolute(x: tick.x.rounded() + 4, y: 2).a11yHidden())
        }
        var lanes: El<State> = el().key("\(key):lanes").role(.group).roleDescription("timeline lanes")
            .label("Timeline lanes").size(lane.x, lane.y).clipSoft(0).cursor(cursor(state))
            .child(canvasLive(state.lanesShape).key("\(key):lanes-canvas")
                .absolute(x: 0, y: 0).size(lane.x, lane.y).a11yHidden())
            .child(canvasLive(state.overlayShape).key("\(key):overlay-canvas")
                .absolute(x: 0, y: 0).size(lane.x, lane.y).a11yHidden())
        lanes = lanes.onPointerMoveLocal { (app: inout State, event: PointerEvent, tx: inout Tx) in
            tx.liveOnly()
            guard !event.pressing else { return }
            lens.update(&app) { tl in
                if tl.phase == .idle { tl.updateHover(event.x, event.y) }
            }
        }.onHoverChange { app, inside, tx in
            tx.liveOnly()
            if !inside { lens.update(&app) { $0.clearHover() } }
        }
        let right: El<State> = col().key("\(key):lane-col").w(lane.x).clipSoft(0)
            .child(interactivePane(ruler, ruler: true))
            .child(interactivePane(lanes, ruler: false))
        let hint = "\(state.tracks.count) tracks, \(state.clips.count) clips. Ctrl/Cmd+scroll to zoom about cursor, "
            + "drag clips or edges to edit, hold Alt to bypass snap, Shift to ripple trim."
        return row().key(key).role(.group).roleDescription("timeline").label(label).description(hint)
            .focusable().clipSoft(0).size(w, h).bg(kit.c.bgBase).onKey(keyboard)
            .child(headers(state, kit, width: width, height: height)).child(right)
    }
}
#endif
