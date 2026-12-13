import Foundation

// MARK: - Android Native Text Selection Overlay State Machine (platform/android/selection.rs + selection_jni.rs)

/// Kind of active touch text selection reported by Rune (`runtime::selection::touch_ui::TouchSelectionKind`).
public enum AndroidTouchSelectionKind: Equatable, Sendable {
    /// Collapsed caret inside a focused editable text field.
    case fieldCaret
    /// Non-empty selection range inside an editable text field.
    case fieldRange
    /// Non-empty selection range over read-only selectable text.
    case selectableRange
}

/// Anchor segment for one selection handle in logical dp (`runtime::selection::touch_ui::HandleAnchor`).
public struct AndroidHandleAnchor: Equatable, Sendable {
    public var x: Float
    public var top: Float
    public var bottom: Float
    public var visible: Bool

    public init(x: Float = 0, top: Float = 0, bottom: Float = 0, visible: Bool = false) {
        self.x = x
        self.top = top
        self.bottom = bottom
        self.visible = visible
    }
}

/// Live touch-selection geometry snapshot sampled from Rune after a frame
/// (`runtime::selection::touch_ui::TouchSelectionSnapshot`).
public struct AndroidTouchSelectionSnapshot: Equatable, Sendable {
    public var kind: AndroidTouchSelectionKind
    public var revision: UInt64
    public var start: AndroidHandleAnchor
    public var end: AndroidHandleAnchor?
    /// Content bounding box `[left, top, right, bottom]` in logical dp.
    public var contentRect: SIMD4<Float>
    public var canSelectAll: Bool

    public init(
        kind: AndroidTouchSelectionKind,
        revision: UInt64 = 0,
        start: AndroidHandleAnchor = AndroidHandleAnchor(),
        end: AndroidHandleAnchor? = nil,
        contentRect: SIMD4<Float> = .zero,
        canSelectAll: Bool = true
    ) {
        self.kind = kind
        self.revision = revision
        self.start = start
        self.end = end
        self.contentRect = contentRect
        self.canSelectAll = canSelectAll
    }
}

/// Which native selection handle `PopupWindow` is being dragged (`selection::HandleKind`).
public enum AndroidSelectionHandleKind: Int32, Equatable, Sendable {
    case start = 0
    case end = 1
    case caret = 2

    public static func fromJni(_ code: Int32) -> AndroidSelectionHandleKind? {
        AndroidSelectionHandleKind(rawValue: code)
    }
}

/// Visible handle anchor segment in window points (logical dp) (`selection::HandlePose`).
public struct AndroidHandlePose: Equatable, Sendable {
    public var x: Float
    public var top: Float
    public var bottom: Float

    public init(x: Float, top: Float, bottom: Float) {
        self.x = x
        self.top = top
        self.bottom = bottom
    }

    public static func fromAnchor(_ anchor: AndroidHandleAnchor) -> AndroidHandlePose? {
        anchor.visible ? AndroidHandlePose(x: anchor.x, top: anchor.top, bottom: anchor.bottom) : nil
    }

    public var midY: Float {
        (top + bottom) * 0.5
    }

    public func scaled(by scale: Float) -> AndroidHandlePose {
        AndroidHandlePose(x: x * scale, top: top * scale, bottom: bottom * scale)
    }
}

/// JNI action codes passed by `RuneSelectionOverlay` (`selection::TOOLBAR_*`).
public enum AndroidToolbarActionCode {
    /// ActionMode was dismissed without selecting an item.
    public static let dismissed: Int32 = 0
    /// `android.R.id.cut`
    public static let cut: Int32 = 1
    /// `android.R.id.copy`
    public static let copy: Int32 = 2
    /// `android.R.id.paste`
    public static let paste: Int32 = 3
    /// `android.R.id.selectAll`
    public static let selectAll: Int32 = 4
    public static let learnSpelling: Int32 = 5
    public static let suggestionBase: Int32 = 100
    public static let maxSuggestions = 5
}

/// Bitmask of enabled standard actions in Android's floating `ActionMode` toolbar
/// (`selection::ToolbarActions`).
public struct AndroidToolbarActions: OptionSet, Equatable, Sendable {
    public let rawValue: UInt32

    public init(rawValue: UInt32) {
        self.rawValue = rawValue
    }

    public static let none = AndroidToolbarActions([])
    public static let cut = AndroidToolbarActions(rawValue: 1 << 0)
    public static let copy = AndroidToolbarActions(rawValue: 1 << 1)
    public static let paste = AndroidToolbarActions(rawValue: 1 << 2)
    public static let selectAll = AndroidToolbarActions(rawValue: 1 << 3)
    public static let learnSpelling = AndroidToolbarActions(rawValue: 1 << 4)
    // Keeps suggestion-only menus live in the original OptionSet-based
    // public mode. Native actions and suggestion IDs travel separately.
    fileprivate static let suggestions = AndroidToolbarActions(rawValue: 1 << 5)

    public var bits: Int32 {
        Int32(bitPattern: rawValue)
    }

    /// Extracts standard Android text toolbar actions from a Rune text `PopupMenu`.
    /// `canSelectAll` suppresses Select All when the target field is empty.
    public static func fromPopupMenu(_ menu: PopupMenu, canSelectAll: Bool) -> AndroidToolbarActions {
        func isEnabled(_ id: String) -> Bool { AndroidToolbarMenu.item(id, in: menu)?.enabled == true }

        var actions: AndroidToolbarActions = []
        if isEnabled("cut") { actions.insert(.cut) }
        if isEnabled("copy") { actions.insert(.copy) }
        if isEnabled("paste") { actions.insert(.paste) }
        if isEnabled("learn-spelling") { actions.insert(.learnSpelling) }
        if canSelectAll && isEnabled("select-all") { actions.insert(.selectAll) }
        return actions
    }

    /// Maps a JNI `AndroidToolbarActionCode` back to Rune's `PopupMenuItem` id.
    public static func actionId(forCode code: Int32) -> String? {
        switch code {
        case AndroidToolbarActionCode.cut: return "cut"
        case AndroidToolbarActionCode.copy: return "copy"
        case AndroidToolbarActionCode.paste: return "paste"
        case AndroidToolbarActionCode.selectAll: return "select-all"
        case AndroidToolbarActionCode.learnSpelling: return "learn-spelling"
        case 100...104: return "suggestion-\(code - AndroidToolbarActionCode.suggestionBase)"
        default: return nil
        }
    }
}

/// The title and ID of each enabled spelling suggestion stay paired even
/// when a custom text menu omits a slot or disables an earlier replacement.
public struct AndroidToolbarMenu: Equatable, Sendable {
    public private(set) var actions: AndroidToolbarActions
    public private(set) var suggestions: [String] = []
    public private(set) var suggestionCodes: [Int32] = []
    public private(set) var learnLabel: String?
    public var isEmpty: Bool { actions.isEmpty && suggestions.isEmpty }

    public init(actions: AndroidToolbarActions = .none) { self.actions = actions }

    fileprivate static func item(_ id: String, in menu: PopupMenu) -> PopupMenuItem? {
        for entry in menu.entries {
            switch entry {
            case .item(let value): if value.id == id { return value }
            case .submenu(_, let sub, let enabled):
                if enabled, let found = item(id, in: sub) { return found }
            case .separator: break
            }
        }
        return nil
    }

    public static func fromPopupMenu(_ menu: PopupMenu, canSelectAll: Bool) -> Self {
        var result = Self(actions: .fromPopupMenu(menu, canSelectAll: canSelectAll))
        for slot in 0..<AndroidToolbarActionCode.maxSuggestions {
            guard let option = item("suggestion-\(slot)", in: menu), option.enabled, !option.title.isEmpty else { continue }
            result.suggestions.append(option.title)
            result.suggestionCodes.append(AndroidToolbarActionCode.suggestionBase + Int32(slot))
        }
        if let learn = item("learn-spelling", in: menu), learn.enabled, !learn.title.isEmpty {
            result.learnLabel = learn.title
        }
        return result
    }

    fileprivate var modeActions: AndroidToolbarActions {
        suggestions.isEmpty ? actions : actions.union(.suggestions)
    }
}

/// Complete desired state of Android's native selection overlay in logical dp (`selection::Presentation`).
public struct AndroidSelectionPresentation: Equatable, Sendable {
    public var start: AndroidHandlePose?
    public var end: AndroidHandlePose?
    public var caret: AndroidHandlePose?
    public var magnifier: Vec2?
    public var toolbarActions: AndroidToolbarActions
    public var toolbarSuggestions: [String]
    public var toolbarSuggestionCodes: [Int32]
    public var toolbarLearnLabel: String?
    /// Content rect `[left, top, right, bottom]` in logical dp that the floating `ActionMode`
    /// avoids covering, extended down to the foot of any visible 48dp handle target.
    public var toolbarRect: SIMD4<Float>

    public init(
        start: AndroidHandlePose? = nil,
        end: AndroidHandlePose? = nil,
        caret: AndroidHandlePose? = nil,
        magnifier: Vec2? = nil,
        toolbarActions: AndroidToolbarActions = .none,
        toolbarSuggestions: [String] = [],
        toolbarSuggestionCodes: [Int32] = [],
        toolbarLearnLabel: String? = nil,
        toolbarRect: SIMD4<Float> = .zero
    ) {
        self.start = start
        self.end = end
        self.caret = caret
        self.magnifier = magnifier
        self.toolbarActions = toolbarActions
        self.toolbarSuggestions = toolbarSuggestions
        self.toolbarSuggestionCodes = toolbarSuggestionCodes
        self.toolbarLearnLabel = toolbarLearnLabel
        self.toolbarRect = toolbarRect
    }

    /// Converts all logical dp geometry in this presentation to physical view pixels using `scale`
    /// (`selection_jni::apply_presentation_bridge`).
    public func scaledToPixels(scale rawScale: Float) -> AndroidSelectionPresentation {
        let s = (rawScale.isFinite && rawScale > 0) ? rawScale : 1.0
        return AndroidSelectionPresentation(
            start: start?.scaled(by: s),
            end: end?.scaled(by: s),
            caret: caret?.scaled(by: s),
            magnifier: magnifier.map { Vec2($0.x * s, $0.y * s) },
            toolbarActions: toolbarActions,
            toolbarSuggestions: toolbarSuggestions,
            toolbarSuggestionCodes: toolbarSuggestionCodes,
            toolbarLearnLabel: toolbarLearnLabel,
            toolbarRect: toolbarRect * s
        )
    }
}

/// Explicit mode of the Android text-selection overlay (`selection::Mode`).
public enum AndroidSelectionMode: Equatable, Sendable {
    /// No handles, no magnifier, no toolbar.
    case hidden
    /// Showing the collapsed field caret handle, optionally with the floating toolbar.
    case caret(
        revision: UInt64,
        caret: AndroidHandlePose?,
        hideAt: Double?,
        attempt: AttemptToken,
        toolbar: AndroidToolbarActions,
        contentRect: SIMD4<Float>
    )
    /// Showing a range selection's start/end handles, optionally with the floating toolbar.
    case range(
        start: AndroidHandlePose?,
        end: AndroidHandlePose?,
        toolbar: AndroidToolbarActions,
        contentRect: SIMD4<Float>
    )
    /// Actively dragging a handle: toolbar hidden, magnifier tracking the active line.
    case dragging(
        handle: AndroidSelectionHandleKind,
        reopenToolbar: Bool,
        start: AndroidHandlePose?,
        end: AndroidHandlePose?,
        caret: AndroidHandlePose?,
        magnifier: Vec2?,
        lastPos: Vec2
    )
}

/// Complete host-side selection overlay state machine (`selection::State`).
public struct AndroidSelectionState: Equatable, Sendable {
    public var mode: AndroidSelectionMode
    internal var seq: Seq
    internal var dismissedCaretRev: UInt64?
    public var suspended: Bool
    internal var menuMetadata = AndroidToolbarMenu()
    internal var restoreToolbar: Bool
    internal var lastApplied: AndroidSelectionPresentation

    public init() {
        self.mode = .hidden
        self.seq = Seq()
        // Revision 0 is pre-dismissed so an auto-focused field on launch shows no handle until
        // the user taps it.
        self.dismissedCaretRev = 0
        self.suspended = false
        self.restoreToolbar = false
        self.lastApplied = AndroidSelectionPresentation()
    }

    /// Seconds until the caret handle auto-hide timer comes due, if armed and unsuspended.
    public func wakeAfterSeconds(now: Double) -> Double? {
        guard !suspended else { return nil }
        if case .caret(_, _, .some(let due), _, _, _) = mode {
            return max(0.0, due - now)
        }
        return nil
    }

    /// Computes the desired native overlay presentation from the current mode.
    public func presentation() -> AndroidSelectionPresentation {
        if suspended {
            return AndroidSelectionPresentation()
        }
        switch mode {
        case .hidden:
            return AndroidSelectionPresentation()
        case .caret(_, let caret, _, _, let toolbar, let contentRect):
            let anyVisible = caret != nil || AndroidSelection.rectNonEmpty(contentRect)
            let actions = anyVisible ? toolbar : .none
            let rect = actions.isEmpty
                ? SIMD4<Float>.zero
                : AndroidSelection.toolbarAvoidanceRect(base: contentRect, handles: [nil, nil, caret])
            return AndroidSelectionPresentation(
                start: nil,
                end: nil,
                caret: caret,
                magnifier: nil,
                toolbarActions: actions.subtracting(.suggestions),
                toolbarSuggestions: actions.contains(.suggestions) ? menuMetadata.suggestions : [],
                toolbarSuggestionCodes: actions.contains(.suggestions) ? menuMetadata.suggestionCodes : [],
                toolbarLearnLabel: actions.contains(.learnSpelling) ? menuMetadata.learnLabel : nil,
                toolbarRect: rect
            )
        case .range(let start, let end, let toolbar, let contentRect):
            let anyVisible = start != nil || end != nil || AndroidSelection.rectNonEmpty(contentRect)
            let actions = anyVisible ? toolbar : .none
            let rect = actions.isEmpty
                ? SIMD4<Float>.zero
                : AndroidSelection.toolbarAvoidanceRect(base: contentRect, handles: [start, end, nil])
            return AndroidSelectionPresentation(
                start: start,
                end: end,
                caret: nil,
                magnifier: nil,
                toolbarActions: actions.subtracting(.suggestions),
                toolbarSuggestions: actions.contains(.suggestions) ? menuMetadata.suggestions : [],
                toolbarSuggestionCodes: actions.contains(.suggestions) ? menuMetadata.suggestionCodes : [],
                toolbarLearnLabel: actions.contains(.learnSpelling) ? menuMetadata.learnLabel : nil,
                toolbarRect: rect
            )
        case .dragging(_, _, let start, let end, let caret, let magnifier, _):
            return AndroidSelectionPresentation(
                start: start,
                end: end,
                caret: caret,
                magnifier: magnifier,
                toolbarActions: .none,
                toolbarRect: .zero
            )
        }
    }
}

/// Inputs driving `AndroidSelection.step(_:event:)` (`selection::Event`).
public enum AndroidSelectionEvent: Equatable, Sendable {
    /// Post-frame synchronization with Rune's live selection geometry and any newly taken text menu.
    case sync(now: Double, snapshot: AndroidTouchSelectionSnapshot?, menu: AndroidToolbarActions?)
    case syncMenu(now: Double, snapshot: AndroidTouchSelectionSnapshot?, menu: AndroidToolbarMenu?)
    /// Clock tick checking whether the 4-second caret handle timeout has elapsed.
    case tick(now: Double)
    /// Finger grabbed a native handle `PopupWindow` at `(x, y)` in logical dp.
    case handleGrab(handle: AndroidSelectionHandleKind, x: Float, y: Float)
    /// Finger dragged the grabbed handle to `(x, y)` in logical dp.
    case handleMove(x: Float, y: Float)
    /// Finger released (or cancelled) the grabbed handle.
    case handleRelease(now: Double)
    /// Finger tapped the collapsed caret handle without dragging.
    case caretHandleTapped(now: Double)
    /// User picked a floating `ActionMode` item (`AndroidToolbarActionCode.cut...selectAll`).
    case toolbarAction(code: Int32, now: Double)
    /// Android dismissed the floating `ActionMode` externally.
    case toolbarDismissed(now: Double)
    /// Activity paused or surface destroyed.
    case suspend
    /// Activity resumed with a live surface.
    case resume
}

/// Declarative side effects returned by `AndroidSelection.step(_:event:)` (`selection::Effect`).
public enum AndroidSelectionEffect: Equatable, Sendable {
    case grabHandle(handle: AndroidSelectionHandleKind, x: Float, y: Float)
    case moveHandle(x: Float, y: Float)
    case releaseHandle
    case resolveTextMenu(String?)
    case requestTextMenu
    case apply(AndroidSelectionPresentation)
}

/// Pure state machine and geometry helpers for Android's native text-selection overlay
/// (`platform/android/selection.rs` + `selection_jni.rs`).
public enum AndroidSelection {
    /// Minimum touch target size (in logical dp) of each handle `PopupWindow` (48dp x 48dp), and
    /// how far below a visible handle's caret foot the floating toolbar's content rect extends.
    public static let handleTargetDp: Float = 48.0

    /// Duration (in seconds) the collapsed field caret handle stays visible after a tap.
    public static let caretHandleTimeoutSeconds: Double = 4.0

    /// JNI method signature for `RuneView.updateSelectionUi`.
    public static let updateSelectionUiSignature: String = "(ZFFFZFFFZFFFZFFI[Ljava/lang/String;Ljava/lang/String;FFFF)V"

    @inline(__always)
    internal static func rectNonEmpty(_ r: SIMD4<Float>) -> Bool {
        r[2] > r[0] || r[3] > r[1]
    }

    /// Builds the floating `ActionMode` avoidance rect: starts with the visible selection box and
    /// extends downwards to `bottom + handleTargetDp` for every visible handle so the toolbar never
    /// overlaps the 48dp handle targets.
    public static func toolbarAvoidanceRect(
        base: SIMD4<Float>,
        handles: [AndroidHandlePose?]
    ) -> SIMD4<Float> {
        var acc: SIMD4<Float>? = rectNonEmpty(base) ? base : nil
        for case let h? in handles {
            let foot = h.bottom + handleTargetDp
            if let a = acc {
                acc = SIMD4<Float>(min(a[0], h.x), min(a[1], h.top), max(a[2], h.x), max(a[3], foot))
            } else {
                acc = SIMD4<Float>(h.x, h.top, h.x, foot)
            }
        }
        return acc ?? .zero
    }

    /// Combines a runtime wake delay with the selection overlay's caret auto-hide delay, picking
    /// the earlier finite wake (`host::merge_wake`).
    public static func mergeWake(_ frameWake: Double?, _ selectionWake: Double?) -> Double? {
        switch (frameWake, selectionWake) {
        case (.some(let a), .some(let b)): return min(a, b)
        case (.some(let a), .none): return a
        case (.none, .some(let b)): return b
        case (.none, .none): return nil
        }
    }

    private static func emitPresentationIfChanged(
        _ state: inout AndroidSelectionState,
        effects: inout Effects<AndroidSelectionEffect>
    ) {
        let next = state.presentation()
        if next != state.lastApplied {
            state.lastApplied = next
            effects.push(.apply(next))
        }
    }

    /// Pure transition function for the Android selection overlay state machine (`selection::step`).
    public static func step(
        _ state: inout AndroidSelectionState,
        event: AndroidSelectionEvent
    ) -> Effects<AndroidSelectionEffect> {
        var effects = Effects<AndroidSelectionEffect>.none
        switch event {
        case .suspend:
            switch state.mode {
            case .caret(_, _, _, _, let toolbar, _) where !toolbar.isEmpty:
                state.restoreToolbar = true
            case .range(_, _, let toolbar, _) where !toolbar.isEmpty:
                state.restoreToolbar = true
            case .dragging(_, let reopenToolbar, _, _, _, _, _):
                if reopenToolbar {
                    state.restoreToolbar = true
                }
                state.mode = .hidden
                effects.push(.releaseHandle)
            default:
                break
            }
            state.suspended = true
            emitPresentationIfChanged(&state, effects: &effects)

        case .resume:
            state.suspended = false
            emitPresentationIfChanged(&state, effects: &effects)

        case .tick(let now):
            if case .caret(let revision, _, .some(let due), _, let toolbar, _) = state.mode,
               toolbar.isEmpty,
               now >= due {
                state.dismissedCaretRev = revision
                state.mode = .hidden
                emitPresentationIfChanged(&state, effects: &effects)
            }

        case .handleGrab(let handle, let x, let y):
            let hadToolbar: Bool
            switch state.mode {
            case .caret(_, _, _, _, let toolbar, _), .range(_, _, let toolbar, _):
                hadToolbar = !toolbar.isEmpty
            case .hidden, .dragging:
                hadToolbar = false
            }
            if hadToolbar {
                effects.push(.resolveTextMenu(nil))
            }
            let pos = Vec2(x, y)
            let start: AndroidHandlePose?
            let end: AndroidHandlePose?
            let caret: AndroidHandlePose?
            let mag: Vec2?
            switch state.mode {
            case .range(let s, let e, _, _):
                let active: AndroidHandlePose?
                switch handle {
                case .start: active = s
                case .end: active = e
                case .caret: active = nil
                }
                start = s
                end = e
                caret = nil
                mag = active.map { Vec2($0.x, $0.midY) } ?? pos
            case .caret(_, let c, _, _, _, _):
                start = nil
                end = nil
                caret = c
                mag = c.map { Vec2($0.x, $0.midY) } ?? pos
            case .dragging(_, _, let s, let e, let c, let m, _):
                start = s
                end = e
                caret = c
                mag = m ?? pos
            case .hidden:
                start = nil
                end = nil
                caret = nil
                mag = pos
            }
            state.restoreToolbar = false
            state.mode = .dragging(
                handle: handle,
                reopenToolbar: handle != .caret,
                start: start,
                end: end,
                caret: caret,
                magnifier: mag,
                lastPos: pos
            )
            effects.push(.grabHandle(handle: handle, x: x, y: y))
            emitPresentationIfChanged(&state, effects: &effects)

        case .handleMove(let x, let y):
            if case .dragging(let handle, let reopenToolbar, let start, let end, let caret, let magnifier, _) = state.mode {
                state.mode = .dragging(
                    handle: handle,
                    reopenToolbar: reopenToolbar,
                    start: start,
                    end: end,
                    caret: caret,
                    magnifier: magnifier,
                    lastPos: Vec2(x, y)
                )
                effects.push(.moveHandle(x: x, y: y))
            }

        case .handleRelease(let now):
            guard case .dragging(let handle, let reopenToolbar, let start, let end, let caret, _, _) = state.mode else {
                return effects
            }
            effects.push(.releaseHandle)
            switch handle {
            case .caret:
                let attempt = state.seq.nextAttempt()
                let rect = caret.map { SIMD4<Float>($0.x, $0.top, $0.x, $0.bottom) } ?? .zero
                let revision = state.dismissedCaretRev.map { $0 &+ 1 } ?? 1
                state.mode = .caret(
                    revision: revision,
                    caret: caret,
                    hideAt: now + caretHandleTimeoutSeconds,
                    attempt: attempt,
                    toolbar: .none,
                    contentRect: rect
                )
            case .start, .end:
                let rect = toolbarAvoidanceRect(base: .zero, handles: [start, end, nil])
                state.mode = .range(
                    start: start,
                    end: end,
                    toolbar: .none,
                    contentRect: rect
                )
                if reopenToolbar {
                    state.restoreToolbar = true
                    effects.push(.requestTextMenu)
                }
            }
            emitPresentationIfChanged(&state, effects: &effects)

        case .caretHandleTapped(let now):
            if case .caret(let revision, let caret, _, _, let toolbar, let contentRect) = state.mode {
                if toolbar.isEmpty {
                    effects.push(.requestTextMenu)
                } else {
                    let attempt = state.seq.nextAttempt()
                    state.mode = .caret(
                        revision: revision,
                        caret: caret,
                        hideAt: now + caretHandleTimeoutSeconds,
                        attempt: attempt,
                        toolbar: .none,
                        contentRect: contentRect
                    )
                    effects.push(.resolveTextMenu(nil))
                    emitPresentationIfChanged(&state, effects: &effects)
                }
            }

        case .toolbarAction(let code, let now):
            if let id = AndroidToolbarActions.actionId(forCode: code) {
                switch state.mode {
                case .caret(let revision, let caret, _, _, _, let contentRect):
                    let attempt = state.seq.nextAttempt()
                    state.mode = .caret(
                        revision: revision,
                        caret: caret,
                        hideAt: now + caretHandleTimeoutSeconds,
                        attempt: attempt,
                        toolbar: .none,
                        contentRect: contentRect
                    )
                case .range(let start, let end, _, let contentRect):
                    state.mode = .range(
                        start: start,
                        end: end,
                        toolbar: .none,
                        contentRect: contentRect
                    )
                case .hidden, .dragging:
                    break
                }
                if code == AndroidToolbarActionCode.selectAll {
                    state.restoreToolbar = true
                }
                effects.push(.resolveTextMenu(id))
                emitPresentationIfChanged(&state, effects: &effects)
            } else {
                return step(&state, event: .toolbarDismissed(now: now))
            }

        case .toolbarDismissed(let now):
            let hadToolbar: Bool
            switch state.mode {
            case .caret(let revision, let caret, let hideAt, let attempt, let toolbar, let contentRect):
                let was = !toolbar.isEmpty
                hadToolbar = was
                if was {
                    let nextAttempt = state.seq.nextAttempt()
                    state.mode = .caret(
                        revision: revision,
                        caret: caret,
                        hideAt: now + caretHandleTimeoutSeconds,
                        attempt: nextAttempt,
                        toolbar: .none,
                        contentRect: contentRect
                    )
                } else {
                    state.mode = .caret(
                        revision: revision,
                        caret: caret,
                        hideAt: hideAt,
                        attempt: attempt,
                        toolbar: .none,
                        contentRect: contentRect
                    )
                }
            case .range(let start, let end, let toolbar, let contentRect):
                hadToolbar = !toolbar.isEmpty
                state.mode = .range(start: start, end: end, toolbar: .none, contentRect: contentRect)
            case .hidden, .dragging:
                hadToolbar = false
            }
            state.restoreToolbar = false
            if hadToolbar {
                effects.push(.resolveTextMenu(nil))
            }
            emitPresentationIfChanged(&state, effects: &effects)

        case .sync(let now, let snapshot, let actions):
            return step(&state, event: .syncMenu(now: now, snapshot: snapshot, menu: actions.map(AndroidToolbarMenu.init)))

        case .syncMenu(let now, let snapshot, let menu):
            guard let snap = snapshot else {
                state.menuMetadata = AndroidToolbarMenu()
                let hadToolbar: Bool
                switch state.mode {
                case .caret(_, _, _, _, let toolbar, _), .range(_, _, let toolbar, _):
                    hadToolbar = !toolbar.isEmpty
                case .hidden, .dragging:
                    hadToolbar = false
                }
                if case .dragging = state.mode {
                    effects.push(.releaseHandle)
                }
                if hadToolbar || menu != nil {
                    effects.push(.resolveTextMenu(nil))
                }
                state.restoreToolbar = false
                state.mode = .hidden
                emitPresentationIfChanged(&state, effects: &effects)
                return effects
            }

            let menuActions = menu.flatMap { $0.isEmpty ? nil : $0.modeActions }
            if let menu, !menu.isEmpty { state.menuMetadata = menu }

            // While dragging a handle, update handle poses and magnifier position; keep toolbar hidden.
            if case .dragging(let handle, let reopenToolbar, _, _, _, _, let lastPos) = state.mode {
                switch snap.kind {
                case .fieldCaret:
                    let nextCaret = AndroidHandlePose.fromAnchor(snap.start)
                    let nextMag = nextCaret.map { Vec2($0.x, $0.midY) } ?? lastPos
                    state.mode = .dragging(
                        handle: handle,
                        reopenToolbar: reopenToolbar,
                        start: nil,
                        end: nil,
                        caret: nextCaret,
                        magnifier: nextMag,
                        lastPos: lastPos
                    )
                case .fieldRange, .selectableRange:
                    let nextStart = AndroidHandlePose.fromAnchor(snap.start)
                    let nextEnd = snap.end.flatMap(AndroidHandlePose.fromAnchor)
                    let active: AndroidHandlePose?
                    switch handle {
                    case .start, .caret: active = nextStart
                    case .end: active = nextEnd
                    }
                    let nextMag = active.map { Vec2($0.x, $0.midY) } ?? lastPos
                    state.mode = .dragging(
                        handle: handle,
                        reopenToolbar: reopenToolbar,
                        start: nextStart,
                        end: nextEnd,
                        caret: nil,
                        magnifier: nextMag,
                        lastPos: lastPos
                    )
                }
                emitPresentationIfChanged(&state, effects: &effects)
                return effects
            }

            switch snap.kind {
            case .fieldCaret:
                let caret = AndroidHandlePose.fromAnchor(snap.start)
                if let actions = menuActions {
                    state.restoreToolbar = false
                    state.dismissedCaretRev = nil
                    let attempt = state.seq.nextAttempt()
                    state.mode = .caret(
                        revision: snap.revision,
                        caret: caret,
                        hideAt: nil,
                        attempt: attempt,
                        toolbar: actions,
                        contentRect: snap.contentRect
                    )
                } else if case .caret(let revision, _, let hideAt, let attempt, let toolbar, _) = state.mode {
                    if revision != snap.revision {
                        state.dismissedCaretRev = nil
                        let nextAttempt = state.seq.nextAttempt()
                        state.mode = .caret(
                            revision: snap.revision,
                            caret: caret,
                            hideAt: now + caretHandleTimeoutSeconds,
                            attempt: nextAttempt,
                            toolbar: .none,
                            contentRect: snap.contentRect
                        )
                    } else if toolbar.isEmpty, let due = hideAt, now >= due {
                        state.dismissedCaretRev = revision
                        state.mode = .hidden
                    } else {
                        state.mode = .caret(
                            revision: revision,
                            caret: caret,
                            hideAt: hideAt,
                            attempt: attempt,
                            toolbar: toolbar,
                            contentRect: snap.contentRect
                        )
                    }
                } else if state.dismissedCaretRev != snap.revision {
                    let attempt = state.seq.nextAttempt()
                    state.mode = .caret(
                        revision: snap.revision,
                        caret: caret,
                        hideAt: now + caretHandleTimeoutSeconds,
                        attempt: attempt,
                        toolbar: .none,
                        contentRect: snap.contentRect
                    )
                } else {
                    state.mode = .hidden
                }
                if state.restoreToolbar && !state.suspended {
                    state.restoreToolbar = false
                    effects.push(.requestTextMenu)
                }

            case .fieldRange, .selectableRange:
                let start = AndroidHandlePose.fromAnchor(snap.start)
                let end = snap.end.flatMap(AndroidHandlePose.fromAnchor)
                let prevToolbar: AndroidToolbarActions
                if case .range(_, _, let toolbar, _) = state.mode {
                    prevToolbar = toolbar
                } else {
                    prevToolbar = .none
                }
                let toolbar = menuActions ?? prevToolbar
                state.mode = .range(
                    start: start,
                    end: end,
                    toolbar: toolbar,
                    contentRect: snap.contentRect
                )
                if menuActions != nil {
                    state.restoreToolbar = false
                } else if state.restoreToolbar && !state.suspended {
                    state.restoreToolbar = false
                    effects.push(.requestTextMenu)
                }
            }
            emitPresentationIfChanged(&state, effects: &effects)
        }
        return effects
    }
}
