#if os(macOS)
import AppKit
import QuartzCore

extension NativeView {
    /// Add application-owned NSViews here. Each direct child is sized to
    /// the full logical placement, even when its visible clip is smaller.
    @MainActor public var containerView: NSView? { (ensureBacking() as? MacNativeViewBacking)?.container }
}

private extension NSRect {
    init(_ placement: SIMD4<Double>) {
        self.init(x: placement.x, y: placement.y, width: placement.z, height: placement.w)
    }
}

@MainActor
private class TransparentNativeHost: NSView {
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        return hit === self ? nil : hit
    }
    nonisolated override func isAccessibilityElement() -> Bool { false }
}

@MainActor
private final class NativeContainer: TransparentNativeHost {
    weak var owner: MacNativeViewBacking?

    override func layout() {
        super.layout()
        for child in subviews where child.frame != bounds { child.frame = bounds }
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        for child in subviews where child.frame != bounds { child.frame = bounds }
    }

    override func didAddSubview(_ subview: NSView) {
        super.didAddSubview(subview)
        subview.frame = bounds
        owner?.sync()
    }

    override func willRemoveSubview(_ subview: NSView) {
        super.willRemoveSubview(subview)
        owner?.sync(removing: subview)
    }
}

@MainActor
private final class NativeTabStop: NSView {
    weak var slot: NativeView?
    var backward = false
    override var acceptsFirstResponder: Bool { true }
    override var canBecomeKeyView: Bool { !isHiddenOrHasHiddenAncestor }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    nonisolated override func isAccessibilityElement() -> Bool { false }

    override func becomeFirstResponder() -> Bool {
        slot?.tabbedOut(backward: backward)
        return true
    }
}

@MainActor
private final class NativeClip: TransparentNativeHost {
    weak var owner: MacNativeViewBacking?
    var interactive = true
    var slotMask = NativeViewMask()
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard interactive && !isHiddenOrHasHiddenAncestor else { return nil }
        let local = convert(point, from: superview)
        if slotMask.occludes(x: local.x, y: local.y) { return nil }
        return super.hitTest(point)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard interactive, !isHiddenOrHasHiddenAncestor,
              owner?.contains(window?.firstResponder) == true else { return false }
        return super.performKeyEquivalent(with: event)
    }

    nonisolated override func accessibilityChildren() -> [Any]? {
        guard Thread.isMainThread else { return nil }
        return MainActor.assumeIsolated {
            MacOSUnsafeSendableBox(interactive && !isHidden ? owner?.container.subviews.map { $0 as Any } : nil)
        }.value
    }

    nonisolated override func accessibilityHitTest(_ point: NSPoint) -> Any? {
        guard Thread.isMainThread, MainActor.assumeIsolated({ interactive && !isHidden }) else { return nil }
        return super.accessibilityHitTest(point)
    }
}

@MainActor
final class MacNativeViewBacking: NativeViewBacking {
    fileprivate weak var slot: NativeView?
    fileprivate let clip = NativeClip(frame: .zero)
    private let body = NativeContainer(frame: .zero)
    private let before = NativeTabStop(frame: .zero)
    private let after = NativeTabStop(frame: .zero)
    var container: NSView { body }
    var handle: UnsafeMutableRawPointer? { Unmanaged.passUnretained(body).toOpaque() }
    var inWindow: Bool { clip.window != nil && !clip.isHidden }
    var hasSubviews: Bool { !body.subviews.isEmpty }

    init(_ slot: NativeView) {
        self.slot = slot
        body.owner = self
        clip.owner = self
        before.slot = slot
        before.backward = true
        after.slot = slot
        for view in [clip as NSView, body as NSView] {
            view.wantsLayer = true
            view.layer?.masksToBounds = true
        }
        clip.isHidden = true
        clip.addSubview(before)
        clip.addSubview(body)
        clip.addSubview(after)
        sync()
    }

    fileprivate func sync(removing: NSView? = nil) {
        let occupied = body.subviews.contains { $0 !== removing }
        slot?.updatePlacement(attached: inWindow, occupied: occupied)
        if removing == nil, occupied && inWindow { _ = linkKeyViews() }
    }

    func contains(_ responder: NSResponder?) -> Bool {
        guard let responder else { return false }
        if let editor = responder as? NSTextView, editor.isFieldEditor,
           let owner = editor.delegate as? NSView, owner.isDescendant(of: body) { return true }
        var node: NSResponder? = responder
        for _ in 0..<128 {
            guard let current = node else { break }
            if current === body || (current as? NSView)?.isDescendant(of: body) == true { return true }
            node = current.nextResponder
        }
        return false
    }

    /// Keep links authored by the client, then add traversal boundaries.
    /// A cycle in a client key loop must not make Tab loop forever.
    private func linkKeyViews() -> [NSView] {
        func gather(_ parent: NSView, preferKeys: Bool, result: inout [NSView]) {
            for child in parent.subviews where !child.isHidden && child.alphaValue > 0.001 {
                if let control = child as? NSControl, !control.isEnabled { continue }
                if preferKeys ? child.canBecomeKeyView : child.acceptsFirstResponder {
                    result.append(child)
                } else { gather(child, preferKeys: preferKeys, result: &result) }
            }
        }
        var candidates: [NSView] = []
        gather(body, preferKeys: true, result: &candidates)
        if candidates.isEmpty { gather(body, preferKeys: false, result: &candidates) }
        let all = Set(candidates.map(ObjectIdentifier.init))
        var successors: [ObjectIdentifier: NSView] = [:]
        var preceded = Set<ObjectIdentifier>()
        for candidate in candidates {
            guard let next = candidate.nextKeyView, candidate !== next, all.contains(ObjectIdentifier(next)) else { continue }
            successors[ObjectIdentifier(candidate)] = next
            preceded.insert(ObjectIdentifier(next))
        }
        var visited = Set<ObjectIdentifier>()
        var chain: [NSView] = []
        for candidate in candidates.filter({ !preceded.contains(ObjectIdentifier($0)) }) + candidates {
            var current: NSView? = candidate
            while let view = current, visited.insert(ObjectIdentifier(view)).inserted {
                chain.append(view)
                current = successors[ObjectIdentifier(view)]
            }
        }
        let loop = [before as NSView] + chain + [after as NSView]
        for (a, b) in zip(loop, loop.dropFirst()) where a.nextKeyView !== b { a.nextKeyView = b }
        return chain
    }

    fileprivate func enter(_ direction: NativeFocusDirection) -> Bool {
        guard let window = clip.window, clip.interactive, !clip.isHiddenOrHasHiddenAncestor else { return false }
        let views = linkKeyViews()
        let ordered = direction == .backward ? Array(views.reversed()) : views
        for view in ordered where window.makeFirstResponder(view) {
            if contains(window.firstResponder) { return true }
        }
        return false
    }

    fileprivate func apply(_ state: NativeViewAppliedState, to host: NSView, inbox: NativeFocusInbox) {
        slot?.bind(inbox)
        if clip.superview !== host {
            clip.removeFromSuperview()
            host.addSubview(clip)
        }
        clip.frame = NSRect(state.clipFrame)
        body.frame = NSRect(state.innerFrame)
        body.layer?.cornerRadius = state.radius
        body.layer?.cornerCurve = state.continuous ? .continuous : .circular
        clip.slotMask = state.mask
        if let layer = clip.layer { state.mask.install(on: layer) }
        clip.alphaValue = state.alpha
        clip.interactive = state.hitEnabled
        clip.isHidden = false
        before.isHidden = !state.hitEnabled
        after.isHidden = !state.hitEnabled
        sync()
    }

    fileprivate func detach(_ host: NSView, inbox: NativeFocusInbox?) {
        guard clip.superview === host else { return }
        if let inbox { slot?.unbind(inbox) }
        clip.isHidden = true
        clip.removeFromSuperview()
        sync()
    }
}

/// The metal drawable and any changed AppKit view geometry are committed
/// atomically. A failed submission leaves the previous arrangement in place.
@MainActor
final class MacNativeViews {
    private let host = TransparentNativeHost(frame: .zero)
    private var shown: [NativeViewAppliedState] = []
    private var mounted: [NativeViewId: MacNativeViewBacking] = [:]
    private weak var inbox: NativeFocusInbox?
    private weak var watched: NSWindow?
    private var observation: NSKeyValueObservation?
    private var applyingFocus = false
    private var lastResponder: NativeViewId?
    private var request: UInt64 = 0

    private func states(_ draws: [NativeViewDraw], scale: Float) -> [(NativeViewDraw, NativeViewAppliedState)] {
        NativeViewDraw.lastIndices(draws).map { (draws[$0], NativeViewAppliedState(draws[$0], scale: scale)) }
    }

    func matches(_ source: (any NativeViewWindowSource)?, in view: NSView, scale: Float) -> Bool {
        if source?.nativeViewState?.focus.hasPendingCommand == true { return false }
        let draws = source?.nativeViews() ?? []
        if draws.isEmpty { return shown.isEmpty }
        guard host.superview === view, host.frame == view.bounds else { return false }
        return states(draws, scale: scale).map(\.1) == shown &&
            shown.allSatisfy { mounted[$0.viewId]?.clip.superview === host }
    }

    func present<T>(_ source: (any NativeViewWindowSource)?, in view: NSView, layer: CALayer,
                    synchronized: Bool, submit: (Bool) -> T?) -> T? {
        let scale = Float(layer.contentsScale)
        let changed = !matches(source, in: view, scale: scale)
        let metal = layer as? CAMetalLayer
        let prior = metal?.presentsWithTransaction ?? false
        var sync = PresentSyncFlag(materials: prior)
        if changed {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            if let needed = sync.setNativeViews(true) { metal?.presentsWithTransaction = needed }
        }
        defer {
            if changed {
                CATransaction.commit()
                if let needed = sync.setNativeViews(false) { metal?.presentsWithTransaction = needed }
            }
        }
        guard let result = submit(synchronized || changed) else { return nil }
        let previous = changed ? mounted.first { _, backing in backing.contains(view.window?.firstResponder) }?.key : nil
        if changed { apply(source, in: view, scale: scale) }
        let displaced = previous.map { id in !shown.contains { $0.viewId == id && $0.hitEnabled } } ?? false
        if let command = source?.takeNativeViewFocusCommand() {
            schedule(command, in: view, displaced: displaced)
        } else if displaced {
            schedule(.reclaim(view: previous), in: view, displaced: true)
        }
        return result
    }

    private func apply(_ source: (any NativeViewWindowSource)?, in view: NSView, scale: Float) {
        guard let state = source?.nativeViewState else { detach(); return }
        let draws = source?.nativeViews() ?? []
        let pending = states(draws, scale: scale)
        if pending.isEmpty { detach(); inbox = state.inbox; return }
        host.frame = view.bounds
        host.autoresizingMask = [.width, .height]
        host.wantsLayer = true
        host.layer?.zPosition = 2
        if host.superview !== view { host.removeFromSuperview(); view.addSubview(host) }
        let keep = Set(pending.map { $0.0.viewId })
        for (id, previous) in mounted where !keep.contains(id) { previous.detach(host, inbox: inbox) }
        inbox = state.inbox
        var next: [NativeViewId: MacNativeViewBacking] = [:]
        var order: [NSView] = []
        shown.removeAll(keepingCapacity: true)
        for (draw, placement) in pending {
            guard let slot = draw.view, let backing = slot.ensureBacking() as? MacNativeViewBacking else { continue }
            backing.apply(placement, to: host, inbox: state.inbox)
            next[draw.viewId] = backing
            shown.append(placement)
            order.append(backing.clip)
        }
        mounted = next
        if host.subviews != order { host.subviews = order }
        if let window = view.window, watched !== window {
            watched = window
            observation = window.observe(\.firstResponder, options: [.new]) { [weak self] _, _ in
                guard Thread.isMainThread else { return }
                MainActor.assumeIsolated { self?.responderChanged() }
            }
        }
    }

    private func responderChanged() {
        guard !applyingFocus else { return }
        guard let responder = watched?.firstResponder else { lastResponder = nil; return }
        guard let active = shown.last(where: { $0.hitEnabled && mounted[$0.viewId]?.contains(responder) == true }) else {
            lastResponder = nil
            return
        }
        if active.viewId != lastResponder {
            // A user click wins over an entry queued during layout.
            request &+= 1
            lastResponder = active.viewId
            inbox?.push(.clickedIn(view: active.viewId))
        }
    }

    private func schedule(_ command: NativeResponderCommand, in view: NSView, displaced: Bool) {
        request &+= 1
        let serial = request
        DispatchQueue.main.async { [weak self, weak view] in
            guard let self, request == serial else { return }
            applyingFocus = true
            defer { applyingFocus = false }
            let window = view?.window
            switch command {
            case let .enter(id, dir, seq):
                if window != nil, mounted[id]?.enter(dir) == true {
                    lastResponder = id
                    inbox?.push(.entered(view: id, seq: seq))
                } else {
                    if let view, window?.firstResponder is NativeTabStop || displaced {
                        window?.makeFirstResponder(view)
                    }
                    lastResponder = nil
                    inbox?.push(.refused(view: id, seq: seq))
                }
            case .reclaim(let id):
                if let window, let view,
                   (displaced && (window.firstResponder == nil || window.firstResponder === window)) ||
                   window.firstResponder is NativeTabStop || mounted.values.contains(where: {
                       (id == nil || $0.slot?.id == id) && $0.contains(window.firstResponder)
                   }) {
                    window.makeFirstResponder(view)
                }
                lastResponder = nil
            }
        }
    }

    func detach() {
        request &+= 1
        observation?.invalidate()
        observation = nil
        watched = nil
        for previous in mounted.values { previous.detach(host, inbox: inbox) }
        mounted.removeAll()
        shown.removeAll()
        inbox = nil
        host.removeFromSuperview()
    }
}
#endif
