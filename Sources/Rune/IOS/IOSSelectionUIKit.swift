#if canImport(UIKit) && os(iOS)
import UIKit

/// UIEditMenuInteraction owns menu hit testing and system dismissal. The
/// handles themselves are passive UIKit views. RuneIOSView routes each touch
/// through the same reducer used by the portable selection tests.
@MainActor
final class IOSSelectionUIKit: NSObject, UIEditMenuInteractionDelegate {
    @MainActor private final class Handle {
        let stem = UIView(frame: .zero)
        let dot = UIView(frame: .zero)

        init(in parent: UIView) {
            for view in [stem, dot] {
                view.isUserInteractionEnabled = false
                view.isAccessibilityElement = false
                view.isHidden = true
                parent.addSubview(view)
            }
            dot.layer.cornerRadius = CGFloat(IOSFieldTouch.handleDiameter) * 0.5
        }

        func place(_ anchor: TouchHandleAnchor?, above: Bool, in parent: UIView) {
            guard let a = anchor, a.visible else {
                stem.isHidden = true
                dot.isHidden = true
                return
            }
            let width = CGFloat(IOSFieldTouch.stemWidth)
            let size = CGFloat(IOSFieldTouch.handleDiameter)
            let x = CGFloat(a.x)
            stem.frame = CGRect(x: x - width / 2, y: CGFloat(a.top),
                                width: width, height: CGFloat(max(2, a.bottom - a.top)))
            dot.frame = CGRect(x: x - size / 2,
                               y: above ? CGFloat(a.top) - size * 0.85 : CGFloat(a.bottom) - size * 0.15,
                               width: size, height: size)
            for view in [stem, dot] {
                view.backgroundColor = parent.tintColor
                view.isHidden = false
                parent.bringSubviewToFront(view)
            }
        }

        func remove() {
            stem.removeFromSuperview()
            dot.removeFromSuperview()
        }
    }

    private weak var parent: UIView?
    private var start: Handle?
    private var end: Handle?
    private var loupe: UITextLoupeSession?
    private var interaction: UIEditMenuInteraction?
    private var presentation: IOSEditMenu.Presentation?
    private var generation: UInt64 = 0
    private weak var alert: UIAlertController?
    let onPick: (IOSEditAction) -> Void
    let onDismiss: () -> Void
    let onShake: (IOSEditAction?) -> Void

    init(in parent: UIView, onPick: @escaping (IOSEditAction) -> Void,
         onDismiss: @escaping () -> Void, onShake: @escaping (IOSEditAction?) -> Void) {
        self.parent = parent
        self.onPick = onPick
        self.onDismiss = onDismiss
        self.onShake = onShake
        super.init()
    }

    private func handles(_ pose: IOSHandleOverlayPose, secure: Bool) {
        guard let parent else { return }
        if pose.start != nil && start == nil { start = Handle(in: parent) }
        if pose.end != nil && end == nil { end = Handle(in: parent) }
        start?.place(pose.start, above: true, in: parent)
        end?.place(pose.end, above: false, in: parent)
        if let point = pose.loupe, !secure {
            let location = CGPoint(x: CGFloat(point.x), y: CGFloat(point.y))
            if let loupe {
                loupe.move(to: location, withCaretRect: .zero, trackingCaret: false)
            } else {
                loupe = UITextLoupeSession.begin(at: location, fromSelectionWidgetView: nil, in: parent)
            }
        } else {
            loupe?.invalidate()
            loupe = nil
        }
    }

    private func dismissMenu() {
        presentation = nil
        generation &+= 1
        interaction?.dismissMenu()
    }

    private func present(_ value: IOSEditMenu.Presentation) {
        guard let parent, parent.window != nil else { return }
        let menu: UIEditMenuInteraction
        if let interaction {
            menu = interaction
        } else {
            menu = UIEditMenuInteraction(delegate: self)
            parent.addInteraction(menu)
            interaction = menu
        }
        generation &+= 1
        presentation = value
        let point = value.anchor.source
        let config = UIEditMenuConfiguration(identifier: NSNumber(value: generation),
            sourcePoint: CGPoint(x: CGFloat(point.x), y: CGFloat(point.y)))
        menu.presentEditMenu(with: config)
    }

    private func isCurrent(_ configuration: UIEditMenuConfiguration) -> Bool {
        presentation != nil && (configuration.identifier as? NSNumber)?.uint64Value == generation
    }

    func editMenuInteraction(_ interaction: UIEditMenuInteraction, menuFor configuration: UIEditMenuConfiguration,
                             suggestedActions: [UIMenuElement]) -> UIMenu? {
        guard isCurrent(configuration), let presentation else { return nil }
        let current = generation
        let actions = presentation.actions.ordered.map { action in
            UIAction(title: action.nativeTitle) { [weak self] _ in
                guard let self, self.generation == current else { return }
                self.presentation = nil
                self.generation &+= 1
                self.onPick(action)
            }
        }
        return UIMenu(children: actions)
    }

    func editMenuInteraction(_ interaction: UIEditMenuInteraction,
                             targetRectFor configuration: UIEditMenuConfiguration) -> CGRect {
        guard isCurrent(configuration), let r = presentation?.anchor.rect else { return .null }
        return CGRect(x: CGFloat(r.x), y: CGFloat(r.y), width: CGFloat(r.z), height: CGFloat(r.w))
    }

    func editMenuInteraction(_ interaction: UIEditMenuInteraction,
                             willDismissMenuFor configuration: UIEditMenuConfiguration,
                             animator: any UIEditMenuInteractionAnimating) {
        guard isCurrent(configuration) else { return }
        let current = generation
        animator.addCompletion { [weak self] in
            guard let self, self.generation == current, self.presentation != nil else { return }
            self.presentation = nil
            self.onDismiss()
        }
    }

    private func shake(undo: Bool, redo: Bool) {
        guard let parent else { return }
        var responder: UIResponder? = parent
        while let r = responder, !(r is UIViewController) { responder = r.next }
        guard var vc = (responder as? UIViewController) ?? parent.window?.rootViewController else {
            onShake(undo ? .undo : nil)
            return
        }
        while let next = vc.presentedViewController, !next.isBeingDismissed { vc = next }
        guard vc.viewIfLoaded?.window != nil, vc.presentedViewController == nil else {
            onShake(nil)
            return
        }
        let title = undo ? NSLocalizedString("Undo Typing", comment: "Shake to undo")
                         : NSLocalizedString("Redo Typing", comment: "Shake to redo")
        let panel = UIAlertController(title: title, message: nil, preferredStyle: .alert)
        func add(_ choice: IOSEditAction?) {
            let label = choice?.nativeTitle ?? NSLocalizedString("Cancel", comment: "Cancel shake to undo")
            panel.addAction(UIAlertAction(title: label, style: choice == nil ? .cancel : .default) {
                [weak self, weak panel] _ in
                guard let self, let panel, self.alert === panel else { return }
                self.alert = nil
                self.onShake(choice)
            })
        }
        if undo { add(.undo) }
        if redo { add(.redo) }
        add(nil)
        alert = panel
        vc.present(panel, animated: true)
    }

    func apply(_ changes: IOSSelectionChanges, secure: Bool) {
        if let pose = changes.overlay { handles(pose, secure: secure) }
        switch changes.menu {
        case .present(let next): present(next)
        case .move(let next):
            presentation = next
            interaction?.updateVisibleMenuPosition(animated: true)
        case .dismiss: dismissMenu()
        case nil: break
        }
        switch changes.shake {
        case let .present(undo, redo): shake(undo: undo, redo: redo)
        case .dismiss:
            alert?.dismiss(animated: false)
            alert = nil
        case nil: break
        }
    }

    func tearDown() {
        dismissMenu()
        if let interaction { parent?.removeInteraction(interaction) }
        interaction = nil
        loupe?.invalidate()
        loupe = nil
        alert?.dismiss(animated: false)
        alert = nil
        start?.remove()
        end?.remove()
        start = nil
        end = nil
    }
}

private extension IOSEditAction {
    var nativeTitle: String {
        let label: RuneLabel = switch self {
        case .cut: .cut
        case .copy: .copy
        case .paste: .paste
        case .selectAll: .selectAll
        case .undo: .undo
        case .redo: .redo
        }
        return RuneLabels.shared.label(for: label)
    }
}
#endif
