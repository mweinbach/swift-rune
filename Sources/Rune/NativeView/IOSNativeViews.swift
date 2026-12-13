#if os(iOS)
import UIKit
import QuartzCore

extension NativeView {
    /// Attach application-owned UIKit children to this view. Direct children
    /// fill the logical slot and keep their size when the slot is clipped.
    @MainActor public var containerView: UIView? { (ensureBacking() as? IOSNativeViewBacking)?.container }
}

private extension CGRect {
    init(_ placement: SIMD4<Double>) {
        self.init(x: placement.x, y: placement.y, width: placement.z, height: placement.w)
    }
}

@MainActor
private class IOSPassthroughView: UIView {
    var slotMask = NativeViewMask()
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        if slotMask.occludes(x: Double(point.x), y: Double(point.y)) { return nil }
        let hit = super.hitTest(point, with: event)
        return hit === self ? nil : hit
    }

    static func holdsResponder(_ view: UIView) -> Bool {
        view.isFirstResponder || view.subviews.contains { holdsResponder($0) }
    }
}

@MainActor
private final class IOSNativeViewBody: IOSPassthroughView {
    weak var owner: IOSNativeViewBacking?

    func resizeContent() {
        for child in subviews where child.frame != bounds { child.frame = bounds }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        resizeContent()
    }

    override func didAddSubview(_ subview: UIView) {
        super.didAddSubview(subview)
        subview.frame = bounds
        owner?.update()
    }

    override func willRemoveSubview(_ subview: UIView) {
        super.willRemoveSubview(subview)
        owner?.update(removing: subview)
    }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        // UIKit delivers keys here only if a child left them unhandled.
        var remaining = presses
        for press in presses {
            guard let key = press.key, key.keyCode == .keyboardTab,
                  key.modifierFlags.isDisjoint(with: [.command, .control, .alternate]),
                  let slot = owner?.slot, slot.inWindow else { continue }
            remaining.remove(press)
            slot.tabbedOut(backward: key.modifierFlags.contains(.shift))
        }
        if !remaining.isEmpty { super.pressesBegan(remaining, with: event) }
    }
}

@MainActor
final class IOSNativeViewBacking: NativeViewBacking {
    fileprivate weak var slot: NativeView?
    fileprivate let clip = IOSPassthroughView(frame: .zero)
    private let body = IOSNativeViewBody(frame: .zero)
    var container: UIView { body }
    var handle: UnsafeMutableRawPointer? { Unmanaged.passUnretained(body).toOpaque() }
    var inWindow: Bool { clip.window != nil && !clip.isHidden }
    var hasSubviews: Bool { !body.subviews.isEmpty }
    fileprivate var holdsResponder: Bool { IOSPassthroughView.holdsResponder(clip) }

    init(_ slot: NativeView) {
        self.slot = slot
        body.owner = self
        clip.clipsToBounds = true
        clip.isHidden = true
        clip.addSubview(body)
    }

    fileprivate func update(removing: UIView? = nil) {
        slot?.updatePlacement(attached: inWindow, occupied: body.subviews.contains { $0 !== removing })
    }

    fileprivate func enter(_ direction: NativeFocusDirection) -> Bool {
        guard inWindow && clip.isUserInteractionEnabled else { return false }
        var candidates: [UIView] = []
        func visit(_ view: UIView) {
            for child in view.subviews where !child.isHidden {
                if candidates.count == 256 { return }
                if child.canBecomeFirstResponder { candidates.append(child) }
                else { visit(child) }
            }
        }
        visit(body)
        if candidates.isEmpty, let first = body.subviews.first { candidates.append(first) }
        if direction == .backward { candidates.reverse() }
        for candidate in candidates {
            if candidate.becomeFirstResponder() || holdsResponder { return true }
        }
        return false
    }

    fileprivate func apply(_ state: NativeViewAppliedState, in host: UIView, inbox: NativeFocusInbox) {
        if clip.superview !== host { host.addSubview(clip) }
        slot?.bind(inbox)
        clip.frame = CGRect(state.clipFrame)
        clip.slotMask = state.mask
        state.mask.install(on: clip.layer)
        clip.alpha = CGFloat(state.alpha)
        clip.isUserInteractionEnabled = state.hitEnabled
        clip.accessibilityElementsHidden = !state.hitEnabled
        clip.accessibilityIgnoresInvertColors = state.ignoresInvertColors
        body.accessibilityIgnoresInvertColors = state.ignoresInvertColors
        let inner = CGRect(state.innerFrame)
        if body.frame != inner {
            body.frame = inner
            body.resizeContent()
        }
        body.layer.cornerRadius = CGFloat(state.radius)
        body.layer.cornerCurve = state.continuous ? .continuous : .circular
        body.layer.masksToBounds = state.radius > 0
        clip.isHidden = false
        update()
    }

    fileprivate func detach(from host: UIView, inbox: NativeFocusInbox?) {
        guard clip.superview === host else { return }
        if let inbox { slot?.unbind(inbox) }
        clip.isHidden = true
        clip.removeFromSuperview()
        update()
    }
}

@MainActor
final class IOSNativeViews {
    private let host = IOSPassthroughView(frame: .zero)
    private var shown: [NativeViewAppliedState] = []
    private var mounted: [NativeViewId: IOSNativeViewBacking] = [:]
    private weak var inbox: NativeFocusInbox?
    private var sequence: UInt64 = 0

    var accessibleChildren: [Any] {
        shown.filter(\.hitEnabled).compactMap { mounted[$0.viewId]?.clip }
    }

    /// Keep a geometry update in the same Core Animation transaction as
    /// the corresponding drawable. Static placements add no GPU wait.
    func present(_ source: any NativeViewWindowSource, in view: UIView, scale: Float, layer: CAMetalLayer?,
                 submit: (Bool) -> Void) {
        let draws = source.nativeViews()
        if draws.isEmpty && shown.isEmpty && source.nativeViewState?.focus.hasPendingCommand != true {
            submit(false)
            return
        }
        let indices = NativeViewDraw.lastIndices(draws)
        let next = indices.map { NativeViewAppliedState(draws[$0], scale: scale) }
        let changed = next != shown || host.superview !== view || host.frame != view.bounds ||
            shown.contains { mounted[$0.viewId]?.clip.superview !== host }
        var reclaim = false
        if changed {
            let prior = layer?.presentsWithTransaction
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer?.presentsWithTransaction = true
            submit(true)
            if !next.isEmpty {
                host.frame = view.bounds
                host.autoresizingMask = [.flexibleWidth, .flexibleHeight]
                if host.superview !== view { view.addSubview(host) }
            }
            let ids = Set(next.map(\.viewId))
            for (id, previous) in mounted where !ids.contains(id) {
                if previous.clip.superview === host && previous.holdsResponder { reclaim = true }
                previous.detach(from: host, inbox: inbox)
            }
            var now: [NativeViewId: IOSNativeViewBacking] = [:]
            var order: [UIView] = []
            shown.removeAll(keepingCapacity: true)
            inbox = source.nativeViewState?.inbox
            for (index, state) in zip(indices, next) {
                guard let inbox, let view = draws[index].view,
                      let backing = view.ensureBacking() as? IOSNativeViewBacking else { continue }
                if !state.hitEnabled && backing.holdsResponder { reclaim = true }
                backing.apply(state, in: host, inbox: inbox)
                now[state.viewId] = backing
                order.append(backing.clip)
                shown.append(state)
            }
            mounted = now
            if host.subviews != order { order.forEach { host.bringSubviewToFront($0) } }
            if shown.isEmpty { host.removeFromSuperview() }
            CATransaction.commit()
            if let prior { layer?.presentsWithTransaction = prior }
        } else { submit(false) }
        if let command = source.takeNativeViewFocusCommand() {
            schedule(command, in: view, detached: reclaim)
        } else if reclaim {
            schedule(.reclaim(view: nil), in: view, detached: true)
        }
    }

    private func schedule(_ command: NativeResponderCommand, in view: UIView, detached: Bool) {
        sequence &+= 1
        let token = sequence
        DispatchQueue.main.async { [weak self, weak view] in
            guard let self, sequence == token, let view, view.window != nil else { return }
            switch command {
            case let .enter(id, direction, seq):
                if mounted[id]?.enter(direction) == true {
                    inbox?.push(.entered(view: id, seq: seq))
                } else {
                    if detached || IOSPassthroughView.holdsResponder(host) { view.becomeFirstResponder() }
                    inbox?.push(.refused(view: id, seq: seq))
                }
            case let .reclaim(id):
                let scope: UIView = id.flatMap { mounted[$0]?.clip } ?? host
                if detached || IOSPassthroughView.holdsResponder(scope) { view.becomeFirstResponder() }
            }
        }
    }

    func detach() {
        sequence &+= 1
        for previous in mounted.values { previous.detach(from: host, inbox: inbox) }
        mounted.removeAll()
        shown.removeAll()
        inbox = nil
        host.removeFromSuperview()
    }
}
#endif
