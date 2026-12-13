import Foundation
import Rune
import RuneKit
#if canImport(Darwin)
import Darwin
#endif

public final class LabActionBox: @unchecked Sendable {
    private let lock = NSLock()
    private var fn: (@Sendable () -> Void)?
    private var intFn: (@Sendable (Int) -> Void)?

    public init(_ fn: (@Sendable () -> Void)? = nil) {
        self.fn = fn
    }

    public func set(_ fn: @escaping @Sendable () -> Void) {
        lock.lock()
        self.fn = fn
        lock.unlock()
    }

    public func setInt(_ fn: @escaping @Sendable (Int) -> Void) {
        lock.lock()
        self.intFn = fn
        lock.unlock()
    }

    public func call() {
        lock.lock()
        let copy = fn
        lock.unlock()
        copy?()
    }

    public func call(_ value: Int) {
        lock.lock()
        let copyInt = intFn
        let copy = fn
        lock.unlock()
        if let copyInt {
            copyInt(value)
        } else {
            copy?()
        }
    }
}

public final class LabRetainer: @unchecked Sendable {
    private let lock = NSLock()
    private var controller: LabController?

    public init() {}

    public func hold(_ controller: LabController) {
        lock.lock()
        self.controller = controller
        lock.unlock()
    }

    public func release() {
        lock.lock()
        self.controller = nil
        lock.unlock()
    }
}

public struct PickerState: Sendable {
    public var displayIndex: Int
    public var displayName: String
    public var bounds: Vec2
    public var underlay: Bool
    public var lastPointer: Vec2?
    public var selectionStart: Vec2?
    public var selectionEnd: Vec2?
    public var cancelled: Bool = false
    let pointer = Live(Vec2(160, 100))
    private var selectionAtPress: (Vec2?, Vec2?)?

    mutating func dragSelection(_ drag: Drag) {
        if drag.phase == .down { selectionAtPress = (selectionStart, selectionEnd) }
        if drag.isCancelled {
            if let selectionAtPress { (selectionStart, selectionEnd) = selectionAtPress }
            selectionAtPress = nil
            return
        }
        selectionStart = drag.startLocal
        selectionEnd = drag.local
        if drag.phase == .up { selectionAtPress = nil }
    }

    public init(
        displayIndex: Int = 0,
        displayName: String = "Primary",
        bounds: Vec2 = Vec2(1440, 900),
        underlay: Bool = false,
        lastPointer: Vec2? = nil,
        selectionStart: Vec2? = nil,
        selectionEnd: Vec2? = nil,
        cancelled: Bool = false
    ) {
        self.displayIndex = displayIndex
        self.displayName = displayName
        self.bounds = bounds
        self.underlay = underlay
        self.lastPointer = lastPointer
        self.selectionStart = selectionStart
        self.selectionEnd = selectionEnd
        self.cancelled = cancelled
    }
}

public struct OverlayLabEdgeSlot: Sendable, Equatable {
    public let label: String
    public let edge: ScreenEdge
    public let align: OverlayAlign
    public let margin: Float
    public let inset: Float

    public init(label: String, edge: ScreenEdge, align: OverlayAlign, margin: Float, inset: Float) {
        self.label = label
        self.edge = edge
        self.align = align
        self.margin = margin
        self.inset = inset
    }
}

public final class LabWindowBox: @unchecked Sendable {
    private let lock = NSLock()
    private var handle: WindowHandle?

    public init() {}

    public func set(_ handle: WindowHandle) {
        lock.lock()
        self.handle = handle
        lock.unlock()
    }

    public func get() -> WindowHandle? {
        lock.lock()
        defer { lock.unlock() }
        return handle
    }
}

public struct NativeWindowState: Sendable {
    public var excludeFromCapture: Bool = true
    public var undecoratedShadow: Bool = true
    public var noActivate: Bool = false
    public var toolWindow: Bool = false
    public var windowBox: LabWindowBox = LabWindowBox()

    public init(
        excludeFromCapture: Bool = true,
        undecoratedShadow: Bool = true,
        noActivate: Bool = false,
        toolWindow: Bool = false,
        windowBox: LabWindowBox = LabWindowBox()
    ) {
        self.excludeFromCapture = excludeFromCapture
        self.undecoratedShadow = undecoratedShadow
        self.noActivate = noActivate
        self.toolWindow = toolWindow
        self.windowBox = windowBox
    }
}

public struct PillState: Sendable {
    public var expanded: Bool = false
    public var inputMode: OverlayInput = .regions
    public var clickCount: UInt32 = 0
    public var offset: Vec2 = .zero
    public var dragStartOffset: Vec2 = .zero
    public var pointerPos: Vec2 = Vec2(130, 32)
    public var pickerActive: Bool = false
    public var edgeSlot: Int = 0
    public var hovered: String = ""
    public var workArea: String = ""
    public var candidates: Bool = false
    public var candidateStep: Int = 0
    public var onShowPicker: LabActionBox = LabActionBox()
    public var onCycleEdge: LabActionBox = LabActionBox()
    public var onInjectPointer: LabActionBox = LabActionBox()
    var onHide = LabActionBox()

    mutating func advanceEdge() {
        edgeSlot = (edgeSlot + 1) % RuneOverlayLabApp.edgeSlots.count
        let slot = RuneOverlayLabApp.edgeSlots[edgeSlot]
        hovered = workArea.isEmpty ? slot.label : "\(slot.label) · \(workArea)"
    }

    public init(
        expanded: Bool = false,
        inputMode: OverlayInput = .regions,
        clickCount: UInt32 = 0,
        offset: Vec2 = .zero,
        pointerPos: Vec2 = Vec2(130, 32),
        pickerActive: Bool = false,
        edgeSlot: Int = 0,
        hovered: String = "",
        workArea: String = "",
        candidates: Bool = false,
        candidateStep: Int = 0,
        onShowPicker: LabActionBox = LabActionBox(),
        onCycleEdge: LabActionBox = LabActionBox(),
        onInjectPointer: LabActionBox = LabActionBox()
    ) {
        self.expanded = expanded
        self.inputMode = inputMode
        self.clickCount = clickCount
        self.offset = offset
        self.dragStartOffset = offset
        self.pointerPos = pointerPos
        self.pickerActive = pickerActive
        self.edgeSlot = edgeSlot
        self.hovered = hovered
        self.workArea = workArea
        self.candidates = candidates
        self.candidateStep = candidateStep
        self.onShowPicker = onShowPicker
        self.onCycleEdge = onCycleEdge
        self.onInjectPointer = onInjectPointer
    }
}

public struct UnderlayState: Sendable {
    public var clicks: UInt32 = 0

    public init(clicks: UInt32 = 0) {
        self.clicks = clicks
    }
}

public struct LabSceneState: Sendable {
    public enum Mode: Sendable {
        case pill
        case picker
        case underlay
        case candidates
        case nativeWindow
    }

    public var mode: Mode = .pill
    var compact = false
    public var pill: PillState = PillState()
    public var picker: PickerState = PickerState(bounds: Vec2(460, 320), underlay: false)
    public var underlay: UnderlayState = UnderlayState()
    public var nativeWindow: NativeWindowState = NativeWindowState()

    public init() {}
}

public final class LabController: @unchecked Sendable {
    public let displays: [DisplayInfo]
    public let pickers: [OverlayHandle<PickerState>]
    public let pill: OverlayHandle<PillState>
    public let excludeFromCapture: Bool
    public let underlay: Bool

    private let onPickerRequested: (() -> Void)?
    private let onQuitRequested: (() -> Void)?

    public init(
        displays: [DisplayInfo],
        pickers: [OverlayHandle<PickerState>],
        pill: OverlayHandle<PillState>,
        excludeFromCapture: Bool = true,
        underlay: Bool = false,
        onPickerRequested: (() -> Void)? = nil,
        onQuitRequested: (() -> Void)? = nil
    ) {
        self.displays = displays
        self.pickers = pickers
        self.pill = pill
        self.excludeFromCapture = excludeFromCapture
        self.underlay = underlay
        self.onPickerRequested = onPickerRequested
        self.onQuitRequested = onQuitRequested
    }

    public func showPill() {
        for p in pickers { p.hide() }
        pill.show()
        pill.update { $0.pickerActive = false }
    }

    public func showPicker(updatePillState: Bool = true) {
        pill.hide()
        if updatePillState {
            pill.update { $0.pickerActive = true }
        }
        for p in pickers {
            p.update {
                $0.cancelled = false
                $0.selectionStart = nil
                $0.selectionEnd = nil
            }
            p.show()
        }
        pickers.first?.requestKeys()
        onPickerRequested?()
    }

    public func hideAll() {
        pill.hide()
        for p in pickers { p.hide() }
    }

    public func setPillInput(_ input: OverlayInput) {
        pill.setInput(input)
        pill.update { $0.inputMode = input }
    }

    public func setExpanded(_ expanded: Bool) {
        pill.update { $0.expanded = expanded }
    }

    public func applyEdgePlacement(slotIndex: Int) {
        let count = RuneOverlayLabApp.edgeSlots.count
        let idx = ((slotIndex % count) + count) % count
        let slot = RuneOverlayLabApp.edgeSlots[idx]
        pill.place(edge: slot.edge, margin: slot.margin)
        pill.setAlign(slot.align, inset: slot.inset)
        pill.setPlacement(.edge(slot.edge, margin: slot.margin, align: slot.align, inset: slot.inset))
    }

    public func cycleEdge(slotIndex: Int? = nil, updatePillState: Bool = true) {
        let idx: Int
        if updatePillState {
            var nextIdx = 0
            pill.update { state in
                state.edgeSlot = (slotIndex ?? (state.edgeSlot + 1)) % RuneOverlayLabApp.edgeSlots.count
                let slot = RuneOverlayLabApp.edgeSlots[state.edgeSlot]
                state.hovered = state.workArea.isEmpty ? slot.label : "\(slot.label) · \(state.workArea)"
                nextIdx = state.edgeSlot
            }
            idx = nextIdx
        } else {
            idx = slotIndex ?? 0
        }
        applyEdgePlacement(slotIndex: idx)
    }

    public func injectPointerDemo(updatePillState: Bool = true) {
        if updatePillState {
            pill.update { $0.hovered = "Injecting cross-thread pointer sweep..." }
        }
        let handle = pill
        Thread.detachNewThread {
            let steps: [(Float, Float)] = [(120.0, 68.0), (220.0, 68.0), (340.0, 68.0)]
            for (x, y) in steps {
                handle.sendPointer(.move(x: x, y: y))
                Thread.sleep(forTimeInterval: 0.09)
            }
            let (x, y) = steps[2]
            handle.sendPointer(.down(x: x, y: y, button: .primary))
            handle.sendPointer(.up(x: x, y: y, button: .primary))
            handle.sendPointer(.leave)
        }
    }

    public func handleCommand(_ rawCommand: String) -> String {
        let cmd = rawCommand.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch cmd {
        case "show", "pill":
            showPill()
            return "ok:pill"
        case "picker":
            showPicker()
            return "ok:picker"
        case "hide":
            hideAll()
            return "ok:hidden"
        case "hit", "regions":
            setPillInput(.regions)
            return "ok:regions"
        case "all":
            setPillInput(.all)
            return "ok:all"
        case "none":
            setPillInput(.none)
            return "ok:none"
        case "expand":
            setExpanded(true)
            return "ok:expanded"
        case "collapse":
            setExpanded(false)
            return "ok:collapsed"
        case "status":
            let winNum = pill.windowNumber.map(String.init) ?? "none"
            let excl = "\(pill.captureExclusion)"
            return "pillVisible=\(pill.isVisible) pickers=\(pickers.count) excludeFromCapture=\(excludeFromCapture) windowNumber=\(winNum) captureExclusion=\(excl)"
        case "quit":
            hideAll()
            onQuitRequested?()
            return "ok:quit"
        default:
            return "err:unknown:\(cmd)"
        }
    }
}

@main
public enum RuneOverlayLabApp {
    public static let blueColor = Color(r: 0.25, g: 0.55, b: 1.0, a: 1.0)
    public static let darkColor = Color(r: 0.055, g: 0.065, b: 0.085, a: 0.97)

    public static let edgeSlots: [OverlayLabEdgeSlot] = [
        OverlayLabEdgeSlot(label: "Top · Center", edge: .top, align: .center, margin: 40.0, inset: 0.0),
        OverlayLabEdgeSlot(label: "Top · Start", edge: .top, align: .start, margin: 16.0, inset: 16.0),
        OverlayLabEdgeSlot(label: "Top · End", edge: .top, align: .end, margin: 16.0, inset: 16.0),
        OverlayLabEdgeSlot(label: "Bottom · Start", edge: .bottom, align: .start, margin: 16.0, inset: 16.0),
        OverlayLabEdgeSlot(label: "Bottom · Center", edge: .bottom, align: .center, margin: 40.0, inset: 0.0),
        OverlayLabEdgeSlot(label: "Bottom · End", edge: .bottom, align: .end, margin: 16.0, inset: 16.0),
    ]

    public static let candidateSets: [[String]] = [
        ["1. hi", "2. ok"],
        ["1. candidate", "2. completion", "3. composition", "4. confirm"],
        [
            "1. Short",
            "2. A much longer candidate entry that wraps cleanly inside max_size",
            "3. Multi-monitor DPI fit",
            "4. CPU & GPU parity",
            "5. Click to cycle",
        ],
    ]

    public static func formatWorkArea(_ display: DisplayInfo) -> String {
        let ((wx, wy), (ww, wh)) = display.workArea()
        let ((dx, dy), (dw, dh)) = (display.position, display.size)
        return "work_area (\(wx),\(wy)) \(ww)×\(wh) / display (\(dx),\(dy)) \(dw)×\(dh)"
    }

    public static func dragHandle<State>() -> El<State> {
        func dot() -> El<State> {
            el().size(3, 3).rounded(1.5).bg(Color.white.alpha(0.55))
        }
        return row()
            .key("drag-handle")
            .label("Drag overlay")
            .hit(true)
            .windowDrag()
            .cursor(.grab)
            .p(8)
            .gap(3)
            .rounded(14)
            .center()
            .child(col().gap(3).child(dot()).child(dot()).child(dot()))
            .child(col().gap(3).child(dot()).child(dot()).child(dot()))
    }

    public static func renderNativeWindow<State>(
        _ s: NativeWindowState,
        mutate: @escaping (@escaping (inout NativeWindowState) -> Void, inout State) -> Void
    ) -> El<State> {
        let captureLabel = s.excludeFromCapture ? "Capture: Excluded" : "Capture: Visible"
        let flags = "borderless · undecorated_shadow=\(s.undecoratedShadow) · no_activate=\(s.noActivate) · tool_window=\(s.toolWindow)"
        let titleBar: El<State> = row()
            .wFull()
            .gap(8)
            .itemsCenter()
            .child(
                el()
                    .key("window-drag")
                    .grow(1)
                    .windowDrag()
                    .child(text("Native window · WindowsWindowOptions + exclude_from_capture").color(.white))
            )
            .child(
                el()
                    .key("close-window")
                    .hit(true)
                    .p(6)
                    .rounded(8)
                    .bg(blueColor.alpha(0.16))
                    .label("Close window")
                    .child(text("×").color(.white))
                    .onClick { _, tx in tx.requestQuit() }
            )
        let toggleBtn: El<State> = el()
            .key("toggle-capture")
            .hit(true)
            .p(10)
            .rounded(12)
            .bg(blueColor.alpha(0.22))
            .label(captureLabel)
            .child(text(captureLabel).color(.white))
            .onClick { state in
                var nextExclude = true
                var box: LabWindowBox?
                mutate({ nw in
                    nw.excludeFromCapture.toggle()
                    nextExclude = nw.excludeFromCapture
                    box = nw.windowBox
                }, &state)
                box?.get()?.setExcludeFromCapture(nextExclude)
                RuneStandardIO.error("overlay-lab window exclude_from_capture=\(nextExclude)\n")
            }
        return col()
            .key("native-window-root").traceByPosition()
            .sizeFull()
            .bg(darkColor)
            .p(20)
            .gap(12)
            .child(titleBar)
            .child(text(flags).color(blueColor))
            .child(row().gap(8).child(toggleBtn))
    }

    public static func renderCandidates<State>(
        _ s: PillState,
        rendererKind: RendererKind = .gpu,
        mutate: @escaping (@escaping (inout PillState) -> Void, inout State) -> Void
    ) -> El<State> {
        let items = candidateSets[s.candidateStep % candidateSets.count]
        let mode = rendererKind == .cpu ? "CPU" : "GPU"
        var card: El<State> = col()
            .key("candidates-card")
            .hit(true)
            .p(10)
            .gap(4)
            .rounded(10)
            .bg(darkColor)
            .border(1, blueColor.alpha(0.45))
            .onClick { state in
                mutate({ $0.candidateStep = ($0.candidateStep + 1) % candidateSets.count }, &state)
            }
            .child(text("Candidates (\(mode) · click to resize)").color(blueColor))
        for line in items {
            card = card.child(text(line).wrap(.wrap).color(.white))
        }
        return card
    }

    public static func currentDisplays() -> [DisplayInfo] {
        systemDisplays()
    }

    public static func renderUnderlay<State>(
        _ s: UnderlayState,
        mutate: @escaping (@escaping (inout UnderlayState) -> Void, inout State) -> Void
    ) -> El<State> {
        let t = Tok.theme(dark: true)
        let label: El<State> = text("Underlay clicks: \(s.clicks)")
            .font(Tok.Typography.title)
            .color(t.text)
        return col()
            .key("underlay-root")
            .sizeFull()
            .center()
            .bg(Color.srgb(0.05, 0.08, 0.14, 0.92))
            .onClick { state in
                mutate({ $0.clicks &+= 1 }, &state)
            }
            .child(label)
    }

    public static func renderPicker<State>(
        _ s: PickerState,
        mutate: @escaping (@escaping (inout PickerState) -> Void, inout State) -> Void
    ) -> El<State> {
        let t = Tok.theme(dark: true)
        let bgColor = s.underlay ? Color.srgb(0.05, 0.07, 0.13, 0.42) : Color.srgb(0, 0, 0, 0.14)
        let pointerLabel = s.lastPointer.map { "(\(Int($0.x)), \(Int($0.y)))" } ?? "move pointer"

        var root: El<State> = el()
            .key("picker-root-\(s.displayIndex)")
            .sizeFull()
            .bg(bgColor)
            .hit(true)
            .onPointerMove { state, ptr, tx in
                mutate({ $0.lastPointer = ptr.local }, &state)
                tx.liveOnly()
            }
            .onDrag { state, drag, tx in
                mutate({ $0.dragSelection(drag) }, &state)
                tx.instant()
            }

        if let p0 = s.selectionStart, let p1 = s.selectionEnd {
            let left = min(p0.x, p1.x)
            let top = min(p0.y, p1.y)
            let w = max(2, abs(p1.x - p0.x))
            let h = max(2, abs(p1.y - p0.y))
            root = root.child(
                el()
                    .key("selection-box")
                    .pin(top: top, left: left)
                    .w(w)
                    .h(h)
                    .rounded(6)
                    .bg(Tok.accent(0, dark: true).alpha(0.18))
                    .border(2, Tok.accent(0, dark: true))
            )
        }

        let headingText: El<State> = text("Display Picker #\(s.displayIndex) — \(s.displayName)")
            .font(Tok.Typography.title)
            .color(t.text)
        let captionText: El<State> = text("Drag to select region • Esc to return to pill • \(pointerLabel)")
            .font(Tok.Typography.monoCaption)
            .color(t.textSecondary)
        let banner: El<State> = col()
            .key("picker-banner")
            .pin(top: 28, left: 28)
            .p(14)
            .gap(6)
            .rounded(12)
            .bg(t.card.alpha(0.94))
            .border(1, t.cardBorder)
            .child(headingText)
            .child(captionText)

        return root.child(banner)
    }

    // The compact controls share the dashboard's handles and actions. They are
    // available both as real overlays and via the named "lab" scene window.
    static func compactPill<State>(
        _ s: PillState, renderer: RendererKind,
        mutate: @escaping (@escaping (inout PillState) -> Void, inout State) -> Void
    ) -> El<State> {
        if s.candidates { return renderCandidates(s, rendererKind: renderer, mutate: mutate) }
        func chip(_ label: String, _ action: @escaping (inout PillState) -> Void) -> El<State> {
            el().key(label).hit(true).p(10).rounded(16).bg(blueColor.alpha(0.16))
                .child(text(label).color(.white))
                .onHover { state, inside, _ in
                    if inside { mutate({ $0.hovered = label }, &state) }
                }
                .onPress { state in mutate(action, &state) }
        }
        func showPicker(_ state: inout PillState) {
            state.pickerActive = true
            state.onShowPicker.call()
        }
        var chips: El<State> = row().key("pill").p(8).gap(4).rounded(28).bg(darkColor)
            .child(dragHandle())
            .child(chip("Area", showPicker))
            .child(chip("Window", showPicker))
            .child(chip("Screen", showPicker))
            .child(chip("iPhone") { $0.expanded.toggle() })
        if s.expanded { chips = chips.child(chip("Route") { $0.expanded = false }) }
        chips = chips.child(chip("Paste") { $0.expanded.toggle() })
            .child(chip("Inject") {
                $0.hovered = "Injecting cross-thread pointer sweep..."
                $0.onInjectPointer.call()
            })
            .child(chip("Edge") {
                $0.advanceEdge()
                $0.onCycleEdge.call($0.edgeSlot)
            })
            .child(chip("×") { $0.onHide.call() })
        var status = s.hovered.isEmpty ? s.workArea : s.hovered
        if renderer == .cpu { status = status.isEmpty ? "CPU layered" : "CPU layered · " + status }
        return col().sizeFull().center().gap(8).child(chips).child(text(status).color(blueColor))
    }

    static func compactPicker<State>(
        _ s: PickerState,
        mutate: @escaping (@escaping (inout PickerState) -> Void, inout State) -> Void
    ) -> El<State> {
        var root: El<State> = el().sizeFull().hit(true).bg(blueColor.alpha(0.06))
            .onPointerMoveLocal { state, event, tx in
                mutate({ $0.pointer.set(event.window) }, &state)
                tx.liveOnly()
            }
            .onDrag { state, drag, tx in
                mutate({ $0.dragSelection(drag) }, &state)
                tx.instant()
            }
            .child(text("Drag an area · Escape to close").color(.white).pin(top: 24, left: 24))
            .child(el().size(8, 8).rounded(4).bg(blueColor).pin(top: 0, left: 0).liveOffset(s.pointer))
        if let a = s.selectionStart, let b = s.selectionEnd {
            root = root.child(el().key("selection").size(abs(b.x - a.x), abs(b.y - a.y))
                .border(2, blueColor).bg(blueColor.alpha(0.12))
                .pin(top: min(a.y, b.y), left: min(a.x, b.x)))
        }
        return root
    }

    public static func renderPill<State>(
        _ s: PillState,
        rendererKind: RendererKind = .gpu,
        mutate: @escaping (@escaping (inout PillState) -> Void, inout State) -> Void
    ) -> El<State> {
        if s.candidates {
            return renderCandidates(s, rendererKind: rendererKind, mutate: mutate)
        }
        let t = Tok.theme(dark: true)
        let cardW: Float = s.expanded ? 390 : 320
        let cardH: Float = s.expanded ? 128 : 68
        let modeBadge: String
        switch s.inputMode {
        case .regions: modeBadge = "HIT-ONLY"
        case .all: modeBadge = "ALL"
        case .none: modeBadge = "NONE"
        case .legacy: modeBadge = "LEGACY"
        }

        let header: El<State> = row()
            .wFull()
            .gap(6)
            .itemsCenter()
            .justifyBetween()
            .child(
                row()
                    .gap(6)
                    .itemsCenter()
                    .child(dragHandle())
                    .child(text("Overlay Lab").font(Tok.Typography.label).color(t.text))
            )
            .child(
                row()
                    .gap(4)
                    .itemsCenter()
                    .child(
                        row()
                            .key("Inject")
                            .role(.button)
                            .label("Inject")
                            .hit(true)
                            .px(6)
                            .h(22)
                            .center()
                            .rounded(8)
                            .bg(blueColor.alpha(0.16))
                            .onClick { state in
                                var box: LabActionBox?
                                mutate({ p in
                                    p.hovered = "Injecting cross-thread pointer sweep..."
                                    box = p.onInjectPointer
                                }, &state)
                                box?.call()
                            }
                            .child(text("Inject").size(11).color(.white))
                    )
                    .child(
                        row()
                            .key("Edge")
                            .role(.button)
                            .label("Edge")
                            .hit(true)
                            .px(6)
                            .h(22)
                            .center()
                            .rounded(8)
                            .bg(blueColor.alpha(0.16))
                            .onClick { state in
                                var box: LabActionBox?
                                var nextSlot = 0
                                mutate({ p in
                                    p.advanceEdge()
                                    nextSlot = p.edgeSlot
                                    box = p.onCycleEdge
                                }, &state)
                                box?.call(nextSlot)
                            }
                            .child(text("Edge").size(11).color(.white))
                    )
                    .child(
                        row()
                            .key("mode-badge")
                            .px(8)
                            .h(22)
                            .center()
                            .rounded(999)
                            .bg(Tok.accent(0, dark: true).alpha(0.2))
                            .child(text(modeBadge).size(11).color(t.text))
                    )
            )

        var card: El<State> = col()
            .key("pill-card")
            .hit(true)
            .pin(top: max(8, 24 + s.offset.y), left: max(8, 24 + s.offset.x))
            .w(cardW)
            .h(cardH)
            .p(12)
            .gap(10)
            .rounded(16)
            .bg(t.card.alpha(0.94))
            .border(1, t.cardBorder)
            .onDrag { state, drag, tx in
                mutate({ p in
                    p.offset = Vec2(
                        p.dragStartOffset.x + drag.delta.x,
                        p.dragStartOffset.y + drag.delta.y
                    )
                }, &state)
                tx.instant()
            }
            .onDragEnd { state, _, _ in
                mutate({ $0.dragStartOffset = $0.offset }, &state)
            }
            .child(header)

        if s.expanded {
            let expandedRow: El<State> = row()
                .wFull()
                .gap(8)
                .itemsCenter()
                .child(
                    row()
                        .key("btn-toggle-expand")
                        .role(.button)
                        .label("Collapse")
                        .hit(true)
                        .h(28)
                        .px(10)
                        .center()
                        .rounded(8)
                        .bg(t.hover)
                        .onClick { state in
                            mutate({ $0.expanded = false }, &state)
                        }
                        .child(text("Collapse").size(12).color(t.text))
                )
                .child(
                    row()
                        .key("btn-picker")
                        .role(.button)
                        .label("Picker")
                        .hit(true)
                        .h(28)
                        .px(10)
                        .center()
                        .rounded(8)
                        .bg(Tok.accent(0, dark: true))
                        .onClick { state in
                            var box: LabActionBox?
                            mutate({ p in
                                p.pickerActive = true
                                box = p.onShowPicker
                            }, &state)
                            box?.call()
                        }
                        .child(text("Picker").size(12).color(.white))
                )
                .child(
                    text("Ptr (\(Int(s.pointerPos.x)), \(Int(s.pointerPos.y)))")
                        .size(11)
                        .color(t.textSecondary)
                )
            card = card.child(expandedRow)
        } else {
            let collapsedRow: El<State> = row()
                .wFull()
                .justifyBetween()
                .itemsCenter()
                .child(text("Drag me • clicks \(s.clickCount)").size(11).color(t.textSecondary))
                .child(
                    row()
                        .key("btn-expand")
                        .role(.button)
                        .label("Expand")
                        .hit(true)
                        .h(20)
                        .px(8)
                        .center()
                        .rounded(6)
                        .bg(t.hover)
                        .onClick { state in
                            mutate({
                                $0.expanded = true
                                $0.clickCount &+= 1
                            }, &state)
                        }
                        .child(text("Expand").size(11).color(t.text))
                )
            card = card.child(collapsedRow)
        }

        let baseStatus = !s.hovered.isEmpty ? s.hovered : s.workArea
        let statusLine: String
        if rendererKind == .cpu {
            statusLine = baseStatus.isEmpty ? "CPU layered" : "CPU layered · \(baseStatus)"
        } else {
            statusLine = baseStatus
        }

        var canvas: El<State> = el()
            .key("pill-canvas")
            .sizeFull()
            .bg(.transparent)
            .onPointerMove { state, ptr, tx in
                mutate({ $0.pointerPos = ptr.local }, &state)
                tx.liveOnly()
            }
            .child(card)

        if !statusLine.isEmpty {
            canvas = canvas.child(
                text(statusLine)
                    .key("pill-status")
                    .pin(top: max(8, 24 + s.offset.y) + cardH + 6, left: max(8, 24 + s.offset.x))
                    .size(11)
                    .color(blueColor)
            )
        }

        return canvas
    }

    public static func underlayView(_ s: UnderlayState, _ cx: inout Cx<UnderlayState>) -> El<UnderlayState> {
        renderUnderlay(s) { edit, state in
            edit(&state)
        }
    }

    public static func pickerView(_ s: PickerState, _ cx: inout Cx<PickerState>) -> El<PickerState> {
        renderPicker(s) { edit, state in
            edit(&state)
        }
    }

    public static func pillView(_ s: PillState, _ cx: inout Cx<PillState>) -> El<PillState> {
        renderPill(s, rendererKind: cx.rendererKind()) { edit, state in
            edit(&state)
        }
    }

    public static func nativeWindowView(_ s: NativeWindowState, _ cx: inout Cx<NativeWindowState>) -> El<NativeWindowState> {
        renderNativeWindow(s) { edit, state in
            edit(&state)
        }
    }

    public static func sceneView(_ s: LabSceneState, _ cx: inout Cx<LabSceneState>) -> El<LabSceneState> {
        let kind = cx.rendererKind()
        switch s.mode {
        case .pill:
            if s.compact {
                return compactPill(s.pill, renderer: kind) { edit, state in edit(&state.pill) }
            }
            return renderPill(s.pill, rendererKind: kind) { edit, state in
                edit(&state.pill)
            }
        case .picker:
            if s.compact {
                return compactPicker(s.picker) { edit, state in edit(&state.picker) }
            }
            return renderPicker(s.picker) { edit, state in
                edit(&state.picker)
            }
        case .underlay:
            return renderUnderlay(s.underlay) { edit, state in
                edit(&state.underlay)
            }
        case .candidates:
            return renderCandidates(s.pill, rendererKind: kind) { edit, state in
                edit(&state.pill)
            }
        case .nativeWindow:
            return renderNativeWindow(s.nativeWindow) { edit, state in
                edit(&state.nativeWindow)
            }
        }
    }

    public static func makeNativeWindowSpecs(
        excludeFromCapture: Bool = ProcessInfo.processInfo.environment["OVERLAY_LAB_INCLUDE_IN_CAPTURE"] == nil,
        noActivate: Bool = ProcessInfo.processInfo.environment["OVERLAY_LAB_NO_ACTIVATE"] != nil,
        toolWindow: Bool = ProcessInfo.processInfo.environment["OVERLAY_LAB_TOOL_WINDOW"] != nil,
        autoQuitSeconds: Double? = ProcessInfo.processInfo.environment["OVERLAY_LAB_SECONDS"].flatMap(Double.init)
    ) -> [AnyWindowSpec] {
        let windowBox = LabWindowBox()
        var app = App<NativeWindowState>(
            title: "Overlay lab native window",
            size: Vec2(480, 180),
            dark: true,
            state: NativeWindowState(
                excludeFromCapture: excludeFromCapture,
                undecoratedShadow: true,
                noActivate: noActivate,
                toolWindow: toolWindow,
                windowBox: windowBox
            ),
            view: nativeWindowView
        )
        let handle = app.handle()
        if let seconds = autoQuitSeconds, seconds > 0 {
            app = app.setup { _ in
                Thread.detachNewThread {
                    Thread.sleep(forTimeInterval: seconds)
                    handle.quit()
                }
            }
        }
        let configured = WindowOptions(alwaysOnTop: true, borderless: true)
            .windows(
                WindowsWindowOptions(
                    noActivate: noActivate,
                    toolWindow: toolWindow,
                    undecoratedShadow: true
                )
            )
        return [
            AppWindowSpec.fromApp("native-window", app)
                .configuredOptions(configured)
                .excludeFromCapture(excludeFromCapture)
                .onCreated { windowHandle in
                    windowBox.set(windowHandle)
                }
                .boxed()
        ]
    }

    public static func makeUnderlayWindows(
        displays: [DisplayInfo] = currentDisplays(),
        nativeWindow: Bool = ProcessInfo.processInfo.environment["OVERLAY_LAB_NATIVE_WINDOW"] != nil,
        autoQuitSeconds: Double? = ProcessInfo.processInfo.environment["OVERLAY_LAB_SECONDS"].flatMap(Double.init)
    ) -> [AnyWindowSpec] {
        let primary = displays.first(where: \.primary) ?? displays.first
        let baseOptions: WindowOptions
        if let display = primary {
            baseOptions = WindowOptions(
                borderless: true,
                position: display.position,
                physicalSize: display.size
            )
        } else {
            baseOptions = WindowOptions(borderless: true)
        }

        let configured: ConfiguredWindowOptions
        if nativeWindow {
            configured = ConfiguredWindowOptions(
                options: baseOptions,
                native: MacWindowOptions(
                    shadow: false,
                    level: 24,
                    collectionBehavior: 1 | 16 | 64 | 256,
                    excludeFromCapture: true
                ),
                windows: WindowsWindowOptions(undecoratedShadow: true)
            )
        } else {
            configured = ConfiguredWindowOptions(options: baseOptions)
        }

        let size = primary.map { Vec2(Float(max(1, $0.size.0)), Float(max(1, $0.size.1))) } ?? Vec2(680, 160)
        var app = App<UnderlayState>(
            title: "Overlay lab underlay",
            size: size,
            dark: true,
            state: UnderlayState(),
            view: underlayView
        )
        let handle = app.handle()
        if let seconds = autoQuitSeconds, seconds > 0 {
            app = app.setup { _ in
                Thread.detachNewThread {
                    Thread.sleep(forTimeInterval: seconds)
                    handle.quit()
                }
            }
        }

        var window = AppWindowSpec.fromApp("underlay", app)
            .configuredOptions(configured)
        if nativeWindow {
            window = window.excludeFromCapture(true)
        }
        return [window.boxed()]
    }

    public static func makeLab(
        displays: [DisplayInfo] = currentDisplays(),
        excludeFromCapture: Bool = ProcessInfo.processInfo.environment["OVERLAY_LAB_INCLUDE_IN_CAPTURE"] == nil,
        underlay: Bool = ProcessInfo.processInfo.environment["OVERLAY_LAB_UNDERLAY"] != nil,
        cpuOverlay: Bool = false,
        candidatesMode: Bool = false,
        compact: Bool = false,
        onQuit: (() -> Void)? = nil
    ) -> LabController {
        let resolvedDisplays = displays.isEmpty ? [DisplayInfo()] : displays
        let overlayRenderer: RendererKind = cpuOverlay ? .cpu : .gpu
        var pickerBox: [OverlayHandle<PickerState>] = []
        var pillHandleRef: OverlayHandle<PillState>? = nil
        let showPickerAction = LabActionBox()
        let cycleEdgeAction = LabActionBox()
        let injectPointerAction = LabActionBox()
        let hideAction = LabActionBox()
        let primaryWorkArea = (resolvedDisplays.first(where: \.primary) ?? resolvedDisplays.first).map(formatWorkArea) ?? ""

        let pillOptions = OverlayOptions(
            placement: .edge(.top, margin: 40),
            display: .underPointer,
            followPointer: true,
            level: .aboveOverlays,
            excludeFromCapture: excludeFromCapture,
            keyPolicy: .nonActivating,
            input: .regions,
            prewarm: true,
            interactive: true
        )
        var pillConfigured = OverlaySpec<PillState>(
            name: "Rune pill",
            size: candidatesMode ? .zero : (compact ? Vec2(680, 160) : Vec2(340, 180)),
            edge: .top,
            margin: 40,
            interactive: true,
            options: pillOptions,
            makeState: {
                var state = PillState(
                    workArea: primaryWorkArea,
                    candidates: candidatesMode,
                    onShowPicker: showPickerAction,
                    onCycleEdge: cycleEdgeAction,
                    onInjectPointer: injectPointerAction
                )
                state.onHide = hideAction
                return state
            },
            view: { state, cx in
                if compact {
                    return compactPill(state, renderer: cx.rendererKind()) { edit, state in edit(&state) }
                }
                return pillView(state, &cx)
            }
        )
        .configured(pillOptions)
        .renderer(overlayRenderer)
        .onCreated { created in
            RuneStandardIO.error(
                "overlay-lab pill created (windowNumber: \(String(describing: created.windowNumber)), captureExclusion: \(created.capabilities.captureExclusion))\n"
            )
        }
        if candidatesMode {
            pillConfigured = pillConfigured.sizing(.fit).maxSize((420.0, 320.0))
        }

        let pillHandle = pillConfigured.makeHandle()
        pillHandleRef = pillHandle

        for (idx, display) in resolvedDisplays.enumerated() {
            RuneStandardIO.error(
                "overlay-lab display \(String(describing: display.name)) \(formatWorkArea(display)) scale=\(display.scale)\n"
            )
            let bounds = Vec2(Float(max(1, display.size.0)), Float(max(1, display.size.1)))
            let displayName = display.name ?? "Display \(idx + 1)"
            let displayTarget: DisplayTarget = display.id.map { .id($0) } ?? .index(idx)
            let opts = OverlayOptions(
                placement: .fullDisplay,
                display: displayTarget,
                followPointer: false,
                level: .aboveStatus,
                excludeFromCapture: excludeFromCapture,
                keyPolicy: compact ? .onDemand : .activating,
                input: .all,
                prewarm: true,
                interactive: true
            )
            let pickerHandle = OverlaySpec<PickerState>(
                name: "Rune picker",
                size: bounds,
                interactive: true,
                options: opts,
                makeState: {
                    PickerState(
                        displayIndex: idx,
                        displayName: displayName,
                        bounds: bounds,
                        underlay: underlay
                    )
                },
                view: { state, cx in
                    if compact { return compactPicker(state) { edit, state in edit(&state) } }
                    return pickerView(state, &cx)
                }
            )
            .configured(opts)
            .renderer(overlayRenderer)
            .onCreated { created in
                RuneStandardIO.error(
                    "overlay-lab picker-\(idx) created (windowNumber: \(String(describing: created.windowNumber)), captureExclusion: \(created.capabilities.captureExclusion))\n"
                )
            }
            .onKey { state, event, _ in
                if event.key == .escape {
                    state.cancelled = true
                    for h in pickerBox { h.hide() }
                    pillHandleRef?.show()
                    pillHandleRef?.update { $0.pickerActive = false }
                    return true
                }
                return false
            }
            .makeHandle()
            pickerBox.append(pickerHandle)
        }

        let controller = LabController(
            displays: resolvedDisplays,
            pickers: pickerBox,
            pill: pillHandle,
            excludeFromCapture: excludeFromCapture,
            underlay: underlay,
            onQuitRequested: onQuit
        )
        hideAction.set { [weak controller] in controller?.pill.hide() }
        showPickerAction.set { [weak controller] in
            controller?.showPicker(updatePillState: false)
        }
        cycleEdgeAction.setInt { [weak controller] slotIndex in
            controller?.cycleEdge(slotIndex: slotIndex, updatePillState: false)
        }
        injectPointerAction.set { [weak controller] in
            controller?.injectPointerDemo(updatePillState: false)
        }
        return controller
    }

    public static func makeApp(
        arguments: [String] = Array(CommandLine.arguments.dropFirst()),
        displays: [DisplayInfo]? = nil
    ) -> App<LabSceneState> {
        let parsed = ToolingArgs.parse(arguments)
        let isHeadless = parsed.isHeadlessRequested
        let cpuOverlay = arguments.contains("--cpu")
        let candidatesMode = arguments.contains("--candidates")
        let compact = parsed.windowName == "lab" || arguments.contains("--compact")
        let env = ProcessInfo.processInfo.environment
        let excludeFromCapture = env["OVERLAY_LAB_INCLUDE_IN_CAPTURE"] == nil
        let underlay = env["OVERLAY_LAB_UNDERLAY"] != nil
        let startWithPicker = env["OVERLAY_LAB_PICKER"] != nil
        let autoQuitSeconds = env["OVERLAY_LAB_SECONDS"].flatMap(Double.init)
        let controlPath = env["OVERLAY_LAB_CONTROL"]

        var initial = LabSceneState()
        initial.compact = compact
        var app = App<LabSceneState>(
            title: compact ? "Overlay lab" : "Overlay Lab",
            size: Vec2(680, 160),
            dark: true,
            state: initial,
            view: sceneView
        )
        .windowless(true)
        .accessory(true)
        if compact {
            #if os(Linux)
            // Rust loads these Linux fallback faces for the unbundled lab.
            app = app.families(["DejaVu Sans, Noto Sans, sans-serif", "DejaVu Sans Mono, monospace"])
            #else
            app = app.families(["sans-serif", "monospace"])
            #endif
        }

        let commands = app.handle()
        let retainer = LabRetainer()

        app = app.onQuit { _, _ in
            retainer.release()
        }

        if !isHeadless {
            app = app.setup { _ in
                let lab = makeLab(
                    displays: displays ?? currentDisplays(),
                    excludeFromCapture: excludeFromCapture,
                    underlay: underlay,
                    cpuOverlay: cpuOverlay,
                    candidatesMode: candidatesMode,
                    compact: compact,
                    onQuit: { commands.quit() }
                )
                retainer.hold(lab)

                #if os(macOS)
                let shouldShowPill = (controlPath == nil || controlPath?.isEmpty == true)
                #else
                let shouldShowPill = true
                #endif

                if startWithPicker {
                    lab.showPicker()
                } else if shouldShowPill {
                    lab.showPill()
                }

                if let seconds = autoQuitSeconds, seconds > 0 {
                    Thread.detachNewThread {
                        Thread.sleep(forTimeInterval: 0.75)
                        RuneStandardIO.error(
                            "overlay-lab window=\(String(describing: lab.pill.windowNumber)) capture=\(lab.pill.captureExclusion)\n"
                        )
                        Thread.sleep(forTimeInterval: seconds)
                        lab.hideAll()
                        retainer.release()
                        commands.quit()
                    }
                }

                if let controlPath, !controlPath.isEmpty {
                    startControlSocket(at: controlPath, lab: lab)
                }
            }
        }

        return app
            .scene("pill") { s, _ in
                s.mode = .pill
                s.pill = PillState(expanded: false, inputMode: .regions, clickCount: 1)
            }
            .scene("expanded") { s, _ in
                s.mode = .pill
                s.pill = PillState(expanded: true, inputMode: .all, clickCount: 3)
            }
            .scene("picker") { s, _ in
                s.mode = .picker
                s.picker = PickerState(
                    displayIndex: 0,
                    displayName: "Primary",
                    bounds: Vec2(680, 160),
                    underlay: false,
                    lastPointer: Vec2(210, 100),
                    selectionStart: s.compact ? Vec2(140, 100) : Vec2(140, 60),
                    selectionEnd: s.compact ? Vec2(700, 420) : Vec2(560, 140)
                )
                // The named preview starts before the first pointer move.
                // Keep the native overlay's live pointer seed independent.
                if s.compact { s.picker.pointer.set(.zero) }
            }
            .scene("underlay") { s, _ in
                s.mode = .underlay
                s.underlay = UnderlayState(clicks: 2)
            }
            .scene("hit-only") { s, _ in
                s.mode = .pill
                s.pill = PillState(expanded: false, inputMode: .regions, clickCount: 0, offset: Vec2(18, 12))
            }
            .scene("work-area") { s, _ in
                s.mode = .pill
                s.pill = PillState(
                    expanded: false,
                    inputMode: .regions,
                    edgeSlot: 5,
                    workArea: "Bottom · End · work_area (0,0) 1920×1032 / display (0,0) 1920×1080"
                )
            }
            .scene("pointer-inject") { s, _ in
                s.mode = .pill
                s.pill = PillState(
                    expanded: false,
                    inputMode: .regions,
                    hovered: "Injected · OverlayHandle::screen_to_local + send_pointer"
                )
            }
            .scene("candidates") { s, _ in
                s.mode = .candidates
                s.pill = PillState(candidates: true, candidateStep: 2)
            }
            .scene("native-window") { s, _ in
                s.mode = .nativeWindow
                s.nativeWindow = NativeWindowState(excludeFromCapture: true, undecoratedShadow: true)
            }
    }

    private static func startControlSocket(at path: String, lab: LabController) {
        #if canImport(Darwin)
        Thread.detachNewThread {
            unlink(path)
            let fd = socket(AF_UNIX, SOCK_STREAM, 0)
            guard fd >= 0 else { return }
            defer { close(fd) }

            var addr = sockaddr_un()
            addr.sun_family = sa_family_t(AF_UNIX)
            let maxLen = MemoryLayout.size(ofValue: addr.sun_path)
            let bytes = Array(path.utf8.prefix(maxLen - 1))
            withUnsafeMutableBytes(of: &addr.sun_path) { raw in
                for (i, b) in bytes.enumerated() {
                    raw[i] = b
                }
                raw[bytes.count] = 0
            }
            let bindRes = withUnsafePointer(to: &addr) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                    bind(fd, sa, socklen_t(MemoryLayout<sockaddr_un>.size))
                }
            }
            guard bindRes == 0, listen(fd, 8) == 0 else { return }

            while true {
                let client = accept(fd, nil, nil)
                if client < 0 { continue }
                var buf = [UInt8](repeating: 0, count: 1024)
                let n = read(client, &buf, buf.count)
                if n > 0, let text = String(bytes: buf[0..<n], encoding: .utf8) {
                    for line in text.split(separator: "\n") {
                        let reply = lab.handleCommand(String(line)) + "\n"
                        _ = reply.withCString { cstr in
                            write(client, cstr, strlen(cstr))
                        }
                    }
                }
                close(client)
            }
        }
        #else
        _ = path
        _ = lab
        #endif
    }

    static func labWindow(arguments: [String], displays: [DisplayInfo]? = nil) -> AnyWindowSpec {
        AppWindowSpec.fromApp("lab", makeApp(arguments: arguments, displays: displays))
            .options(WindowOptions().transparent(true)).boxed()
    }

    @MainActor
    public static func main() throws {
        let args = Array(CommandLine.arguments.dropFirst())
        let parsed = ToolingArgs.parse(args)
        if ProcessInfo.processInfo.environment["OVERLAY_LAB_UNDERLAY"] != nil {
            try RuneMultiWindow.runWindowsWithArgs(arguments: args) { (displays: [DisplayInfo]) in
                makeUnderlayWindows(displays: displays)
            }
            return
        }
        if ProcessInfo.processInfo.environment["OVERLAY_LAB_NATIVE_WINDOW"] != nil {
            try RuneMultiWindow.runWindows(makeNativeWindowSpecs(), arguments: args)
            return
        }
        if parsed.windowName == "lab" || parsed.listWindows || args.contains("--compact") {
            try RuneMultiWindow.runWindowsWithArgs(options: RunOptions(accessory: true), arguments: args) {
                (displays: [DisplayInfo]) in
                [labWindow(arguments: args, displays: displays)]
            }
        } else {
            try RuneApp.run(makeApp(arguments: args), arguments: args)
        }
    }
}
