import Foundation

/// Work for UIKit is collected separately from runtime mutations. Presenting
/// a menu or alert can immediately call back into its view's delegate.
struct IOSSelectionChanges: Equatable, Sendable {
    enum Menu: Equatable, Sendable {
        case present(IOSEditMenu.Presentation), move(IOSEditMenu.Presentation), dismiss
    }
    enum Shake: Equatable, Sendable {
        case present(undo: Bool, redo: Bool), dismiss
    }

    var overlay: IOSHandleOverlayPose?
    var menu: Menu?
    var shake: Shake?
    var cancelAppTouches = false
    var needsFrame = false
}

@MainActor
final class IOSSelectionDriver<State> {
    private let runtime: Runtime<State>
    private var field = IOSFieldTouch()
    private var menu = IOSEditMenu()
    private var undo = IOSUndoGesture()
    private var floatingField: String?
    private var changes = IOSSelectionChanges()

    init(runtime: Runtime<State>) {
        self.runtime = runtime
        runtime.textMenus = true
    }

    func takeChanges() -> IOSSelectionChanges {
        defer { changes = IOSSelectionChanges() }
        return changes
    }

    private var caret: SIMD4<Float> {
        guard let r = runtime.focusedCaretRect() else { return SIMD4(0, 0, 2, 18) }
        return SIMD4(r.left, r.top, r.width, r.height)
    }

    private func target(_ snapshot: TouchSelectionSnapshot?,
                        _ actions: IOSEditMenuActions) -> IOSEditMenu.Presentation {
        let anchor = IOSEditMenuAnchor(snapshot: snapshot, caret: caret, viewport: runtime.windowViewport())
        return .init(anchor: anchor, actions: actions)
    }

    private func show(_ popup: PopupMenu, snapshot: TouchSelectionSnapshot?, at now: Double) {
        let available = IOSEditMenuActions.fromPopup(popup, canSelectAll: snapshot?.canSelectAll == true)
        apply(.show(target(snapshot, available), pendingPopup: true), at: now)
    }

    private func requestMenu(at now: Double) {
        let snapshot = runtime.touchSelectionSnapshot()
        if runtime.openSelectionTextMenu(), let popup = runtime.takeTextMenu() {
            show(popup, snapshot: snapshot, at: now)
        } else if let i = runtime.focusedInputNodeIndex(), runtime.flatNodes[i].el.fieldMenuDisabled {
            apply(.hide, at: now)
        } else {
            let available = IOSEditMenuActions.live(IOSEditActions.context(of: runtime))
            apply(.show(target(snapshot, available), pendingPopup: false), at: now)
        }
    }

    private func apply(_ event: IOSEditMenu.Event, at now: Double) {
        for effect in menu.step(event) {
            switch effect {
            case .present(let presentation): changes.menu = .present(presentation)
            case .move(let presentation):
                if case .present = changes.menu { changes.menu = .present(presentation) }
                else { changes.menu = .move(presentation) }
            case .dismiss: changes.menu = .dismiss
            case .resolvePopup(let id):
                if runtime.resolveTextMenu(id) { changes.needsFrame = true }
            case .perform(let action):
                if IOSEditActions.perform(action, in: runtime, at: now) { changes.needsFrame = true }
            }
        }
    }

    private func apply(_ event: IOSFieldTouch.Event, at now: Double, alreadyHasMenu: Bool = false) {
        for effect in field.step(event) {
            switch effect {
            case .grab(let handle, let p):
                if runtime.touchHandleGrab(handle, windowX: p.x, windowY: p.y) { changes.needsFrame = true }
            case .drag(let p):
                if runtime.touchHandleDrag(windowX: p.x, windowY: p.y) { changes.needsFrame = true }
            case .release:
                runtime.touchHandleRelease()
                changes.needsFrame = true
            case .moveFloating(let p):
                guard let path = floatingField, path == runtime.focusedPath else { continue }
                let offset = IOSTextInputBridge.closestUTF16Offset(in: runtime, to: p)
                if IOSTextInputBridge.setSelection(in: runtime, utf16Range: offset..<offset, at: now) {
                    changes.needsFrame = true
                }
            case .hideMenu: apply(.hide, at: now)
            case .requestMenu:
                if !alreadyHasMenu { requestMenu(at: now) }
            case .update(let pose):
                changes.overlay = pose
            }
        }
    }

    private func applyUndo(_ event: IOSUndoGesture.Event, at now: Double) {
        for effect in undo.step(event) {
            switch effect {
            case .claimTouches:
                apply(.cancelAll, at: now)
                floatingField = nil
                changes.cancelAppTouches = true
            case .perform(let action):
                if IOSEditActions.perform(action, in: runtime, at: now) { changes.needsFrame = true }
            case .toggleMenu:
                let available = IOSEditMenuActions.live(IOSEditActions.context(of: runtime), history: true)
                apply(.toggle(target(runtime.touchSelectionSnapshot(), available)), at: now)
            case .presentShake(let undo, let redo):
                changes.shake = .present(undo: undo, redo: redo)
            case .dismissShake: changes.shake = .dismiss
            }
        }
    }

    /// Called after a successful frame, including a CPU-rendered frame.
    func synchronize(at now: Double) {
        if floatingField != nil && floatingField != runtime.focusedPath { endFloating(at: now) }
        let snapshot = runtime.touchSelectionSnapshot()
        let popup = runtime.takeTextMenu()
        apply(.sync(snapshot), at: now, alreadyHasMenu: popup != nil)
        if let popup {
            show(popup, snapshot: snapshot, at: now)
        } else if let visible = menu.visible, !field.isManipulating {
            let history = visible.actions.contains(.undo) || visible.actions.contains(.redo)
            var available = IOSEditMenuActions.live(IOSEditActions.context(of: runtime), history: history)
            // A runtime popup might disallow an otherwise viable action.
            if menu.pendingPopup { available.formIntersection(visible.actions) }
            apply(.sync(target(snapshot, available)), at: now)
        }
    }

    func routeTouch(id: UInt64, phase: TouchPhase, point: Vec2, at now: Double,
                    contactTime: Double? = nil) -> Bool {
        let hadThree = undo.claimsTouches
        applyUndo(.touch(id, phase, point, contactTime ?? now), at: now)
        if hadThree || undo.claimsTouches { return true }
        let previous = field.claims(id)
        let event: IOSFieldTouch.Event = switch phase {
        case .started: .began(id, point)
        case .moved: .moved(id, point)
        case .ended: .ended(id, point)
        case .cancelled: .cancelled(id)
        }
        apply(event, at: now)
        return previous || field.claims(id)
    }

    func beginFloating(_ point: Vec2, at now: Double) {
        guard let path = runtime.focusedPath, let doc = IOSTextInputBridge.snapshot(of: runtime),
              !doc.isSecure, point.x.isFinite && point.y.isFinite else { return }
        floatingField = path
        let box = IOSTextInputBridge.caretRect(in: runtime, atUTF16Offset: doc.selectedUTF16.upperBound)
        apply(.beginFloating(point, caret: SIMD4(box.left, box.top, box.width, box.height)), at: now)
    }

    func updateFloating(_ point: Vec2, at now: Double) {
        guard floatingField != nil, floatingField == runtime.focusedPath else { endFloating(at: now); return }
        apply(.updateFloating(point), at: now)
    }

    func endFloating(at now: Double) {
        floatingField = nil
        apply(.endFloating, at: now)
    }

    func picked(_ action: IOSEditAction, at now: Double) {
        guard menu.visible?.actions.ordered.contains(action) == true else { return }
        apply(.picked(action), at: now)
    }

    func dismissed(at now: Double) { apply(.dismissed, at: now) }

    func motionEnded(subtype: Int, at now: Double) {
        let context = IOSEditActions.context(of: runtime)
        applyUndo(.motionEnded(subtype: subtype, now: now, undo: IOSEditActions.canPerform(.undo, in: context),
                               redo: IOSEditActions.canPerform(.redo, in: context)), at: now)
    }

    func resolveShake(_ action: IOSEditAction?, at now: Double) {
        applyUndo(.shakeResolved(action), at: now)
    }

    func cancelAll(at now: Double) {
        floatingField = nil
        apply(.cancelAll, at: now)
        applyUndo(.cancelAll, at: now)
    }
}
