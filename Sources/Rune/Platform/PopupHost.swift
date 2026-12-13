import Foundation
import RuneMotion

struct PopupConfiguration {
    var rect: MotionRect
    var scale: Float
    var serial: UInt32
}

/// Each backend owns a native surface and a separate Rune runtime. A configuration
/// can be reported to the host only after its first successful buffer submission.
@MainActor
protocol PopupNativeSurface: AnyObject {
    var runtimeObject: AnyObject { get }
    var configuration: PopupConfiguration { get }
    var grabAttached: Bool { get }
    var hasKeyboardFocus: Bool { get }
    var needsFrame: Bool { get }
    var needsRetry: Bool { get }
    func show() throws
    func reposition(_ placement: PopupPlacement, token: UInt32) throws -> PopupConfiguration?
    func updateEnvironment(dark: Bool?, srgbBlend: Bool?)
    func requestFrame()
    func render() throws
    func setVirtualFocus(_ focused: Bool)
    func restoreOwnerFocus()
    func close()
}

extension PopupNativeSurface {
    var hasKeyboardFocus: Bool { false }
    var needsFrame: Bool { false }
    var needsRetry: Bool { false }
    func setVirtualFocus(_ focused: Bool) {}
    func restoreOwnerFocus() {}
}

@MainActor
protocol PopupSurfaceFactory {
    func make<State>(host: PopupHost, id: PopupId, spec: PopupSpec, grab: PopupSerial?,
                     content: AppSpec<State>) throws -> any PopupNativeSurface
}

/// Own one host for the lifetime of a parent window. A thrown fallback reason lets the
/// caller keep using an in-window popover when a native surface is unavailable.
@MainActor
public final class PopupHost {
    public nonisolated static let maxDepth = 16
    public nonisolated static let maxPopups = 32
    public nonisolated static let maxNotifications = 256
    public private(set) var parent: WindowHandle
    public var onDismiss: ((PopupId, PopupDismissReason) -> Void)?

    @MainActor private final class Entry {
        let id: PopupId
        let depth: Int
        let surface: any PopupNativeSurface
        var state: PopupState
        var spec: PopupSpec
        init(id: PopupId, depth: Int, spec: PopupSpec, surface: any PopupNativeSurface, grab: PopupSerial?) {
            self.id = id
            self.depth = depth
            self.spec = spec
            self.surface = surface
            state = PopupState(id: id, parent: spec.parent, scale: surface.configuration.scale,
                               grab: surface.grabAttached ? grab : nil, placement: spec.placement,
                               returnFocusOnDismiss: spec.returnFocusOnDismiss)
        }
    }

    private let factory: (any PopupSurfaceFactory)?
    private var entries: [Entry] = []
    private var nextId: UInt64 = 1
    private var nextToken: UInt32 = 1
    private var notifications: [PopupNotification] = []
    private var serials = PopupSerialTracker()
    private var lastWireInput: PopupSerial?
    #if os(Linux)
    private var observedSeatRemoval: UInt64?
    #endif
    private var pendingParentFocus = false
    private var closing = false
    private var systemDark: Bool?
    private var srgbBlend: Bool?
    private var windowScale: Float = 1
    private var waker: Waker?
    let actions = PopupActionQueue()
    public private(set) var frameRetryState: PopupFrameRetry = .idle
    #if os(macOS)
    private var monitor: MacPopupMonitor?
    #endif

    private var isBound = true
    public var parentWindow: WindowHandle? { isBound ? parent : nil }

    /// An unbound host can be prepared before the parent window becomes available.
    public convenience init() {
        self.init(parent: WindowHandle(key: ""))
        isBound = false
    }

    public init(parent: WindowHandle) {
        self.parent = parent
        factory = nil
    }

    init(parent: WindowHandle, factory: any PopupSurfaceFactory) {
        self.parent = parent
        self.factory = factory
    }

    public func bindWindow(_ parent: WindowHandle) {
        guard !isBound || self.parent !== parent || closing else { return }
        closeParent(reason: .hostShutdown)
        self.parent = parent
        isBound = true
        closing = false
        syncWaker()
    }

    public func setWaker(_ waker: Waker?) {
        self.waker = waker
        syncWaker()
    }

    public func clearWaker() { setWaker(nil) }

    private func syncWaker() {
        var target = waker
        #if os(Windows) || os(Linux)
        if target == nil { target = DesktopPopupRegistry.attachment(parent)?.wake }
        #endif
        actions.wake.setCallback { [weak target] in target?.wake() }
    }

    public var isNativeSupported: Bool {
        guard isBound && !closing else { return false }
        if factory != nil { return true }
        #if os(macOS)
        return parent.windowNumber != nil
        #elseif os(Linux)
        return DesktopPopupRegistry.attachment(parent)?.popupGroup != nil
        #elseif os(Windows)
        return DesktopPopupRegistry.attachment(parent) != nil
        #else
        return false
        #endif
    }

    public var scaleFactor: Float { windowScale }
    public func setScaleFactor(_ scale: Float) {
        let next = scale.isFinite && scale > 0 ? scale : 1
        guard next != windowScale else { return }
        windowScale = next
        refreshGeometry()
    }

    public func setSystemDark(_ dark: Bool) {
        systemDark = dark
        for item in entries { item.surface.updateEnvironment(dark: dark, srgbBlend: nil) }
    }

    public func setSrgbBlend(_ enabled: Bool) {
        srgbBlend = enabled
        for item in entries { item.surface.updateEnvironment(dark: nil, srgbBlend: enabled) }
    }

    @discardableResult
    public func recordInputSerial(seat: UInt32, serial: UInt32, kind: PopupInputKind) -> PopupSerial {
        syncSeatRemoval()
        return serials.record(seat: seat, serial: serial, kind: kind)
    }

    private func syncSeatRemoval() {
        #if os(Linux)
        guard let removal = DesktopPopupRegistry.attachment(parent)?.seatRemoval,
              observedSeatRemoval != removal.epoch else { return }
        observedSeatRemoval = removal.epoch
        serials.invalidateSeat(removal.seat)
        #endif
    }

    public var latestSerial: PopupSerial? {
        syncSeatRemoval()
        #if os(macOS)
        if let wire = MacPopupMonitor.currentInput(parent: parent), lastWireInput != wire {
            lastWireInput = wire
            recordInputSerial(seat: wire.seat, serial: wire.serial, kind: wire.kind)
        }
        #elseif os(Windows) || os(Linux)
        if let wire = DesktopPopupRegistry.attachment(parent)?.latestInput, lastWireInput != wire {
            lastWireInput = wire
            recordInputSerial(seat: wire.seat, serial: wire.serial, kind: wire.kind)
        }
        #endif
        return serials.latest
    }

    public var serialGeneration: UInt64 { syncSeatRemoval(); return serials.generation }
    public func invalidateSerials() { serials.invalidate() }

    private func entry(_ id: PopupId) -> Entry? { entries.first { $0.id == id } }
    func surface(_ id: PopupId) -> (any PopupNativeSurface)? { entry(id)?.surface }
    var keyboardTarget: (any PopupNativeSurface)? { entries.last(where: { $0.state.holdsKeyboardFocus })?.surface }
    public func state(_ id: PopupId) -> PopupState? { entry(id)?.state }

    public func handle(_ id: PopupId) -> PopupHandle? {
        guard let state = state(id) else { return nil }
        return PopupHandle(id: id, parent: state.parent, grabAttached: state.grabAttached, scaleFactor: state.scaleFactor)
    }

    public func configuredRect(_ id: PopupId) -> MotionRect? { state(id)?.rect }
    /// Translate each committed ancestor origin exactly once, in parent-local points.
    public func rootRelativeRect(_ id: PopupId) -> MotionRect? {
        guard let leaf = state(id), var rect = leaf.rect else { return nil }
        var ancestor = leaf.parent
        for _ in 0...Self.maxDepth {
            guard let parent = ancestor else { return rect }
            guard let owner = state(parent), let relative = owner.rect else { return nil }
            rect = rect.translated(Vec2(relative.x, relative.y))
            ancestor = owner.parent
        }
        return nil
    }

    public func handleParentPointerPress(at point: Vec2) {
        for item in entries.reversed() {
            guard let r = rootRelativeRect(item.id),
                  point.x >= r.left && point.x < r.right && point.y >= r.top && point.y < r.bottom else { continue }
            dismissDescendants(of: item.id, reason: .outsideClick)
            return
        }
        outsideClick()
    }

    public func handleOutsideClick() { outsideClick() }

    @discardableResult
    public func handleEscape() -> Bool { escape() }

    public func handleParentFocusChanged(_ focused: Bool) {
        if focused { pendingParentFocus = false }
        else if !ownsKeyboardFocus { parentDeactivated() }
    }

    public func handleParentClosed() {
        invalidateSerials()
        pendingParentFocus = false
        dismissAll(reason: .parentClosed)
    }

    public var liveIds: [PopupId] { entries.map(\.id) }
    public var hasLivePopups: Bool { !entries.isEmpty }
    public func children(of parent: PopupId?) -> [PopupId] { entries.filter { $0.spec.parent == parent }.map(\.id) }
    public var ownsKeyboardFocus: Bool { entries.contains { $0.state.holdsKeyboardFocus || $0.state.grabAttached } }

    public func takeParentFocusRestore() -> Bool {
        defer { pendingParentFocus = false }
        return pendingParentFocus
    }

    private func notify(_ note: PopupNotification) {
        if notifications.count >= Self.maxNotifications {
            if let i = notifications.firstIndex(where: \.evictable) { notifications.remove(at: i) }
            else if note.evictable { return }
            else { notifications.removeFirst() }
        }
        notifications.append(note)
    }

    public func takeNotifications() -> [PopupNotification] {
        defer { notifications.removeAll(keepingCapacity: true) }
        return notifications
    }

    public func pollEvents() -> [PopupNotification] {
        #if os(Linux)
        DesktopPopupRegistry.attachment(parent)?.pumpPopups()
        #endif
        return takeNotifications()
    }

    /// Present retained content with its own native rendering, keyboard and pointer input.
    @discardableResult
    public func open<State>(_ spec: PopupSpec, content: AppSpec<State>) throws -> PopupId {
        try openContent(spec) { _ in content }
    }

    func openContent<State>(_ spec: PopupSpec, make: (PopupActionSender) -> AppSpec<State>) throws -> PopupId {
        guard spec.placement.isValid else { throw PopupFallbackReason.invalidPlacement }
        guard isBound && !closing else { throw PopupFallbackReason.parentWindowUnavailable }
        guard entries.count < Self.maxPopups else { throw PopupFallbackReason.popupLimitExceeded }
        let owner = spec.parent.flatMap(entry)
        if spec.parent != nil && owner?.state.isMapped != true { throw PopupFallbackReason.parentPopupNotMapped }
        let depth = (owner?.depth ?? 0) + 1
        guard depth <= Self.maxDepth else { throw PopupFallbackReason.nestingLimitExceeded }
        if spec.grab != .none {
            if spec.triggerSerial == nil { _ = latestSerial } else { syncSeatRemoval() }
        }
        let grab = try serials.resolve(spec, parentGrabbed: owner?.state.grabAttached ?? true,
                                       topmost: entries.last(where: { $0.state.grabAttached })?.id)
        let id = PopupId(raw: nextId)
        nextId = max(1, nextId &+ 1)
        syncWaker()
        var content = make(PopupActionSender(popupId: id, queue: actions))
        if let systemDark { content.dark = systemDark }
        if let srgbBlend { content.srgbBlend = srgbBlend }
        let surface: any PopupNativeSurface
        do {
            if let factory {
                surface = try factory.make(host: self, id: id, spec: spec, grab: grab, content: content)
            } else {
                #if os(macOS)
                surface = try MacPopupSurface(host: self, id: id, spec: spec, grab: grab, content: content)
                #elseif os(Windows) || os(Linux)
                guard let attachment = DesktopPopupRegistry.attachment(parent) else {
                    throw PopupFallbackReason.parentWindowUnavailable
                }
                surface = try attachment.make(host: self, id: id, spec: spec, grab: grab, content: content)
                #else
                throw PopupFallbackReason.unsupportedPlatform
                #endif
            }
        } catch let reason as PopupFallbackReason {
            if reason == .staleSerial, let grab { reject(grab) }
            throw reason
        } catch {
            throw PopupFallbackReason.surfaceFailed
        }
        guard !closing, owner?.state.isMapped != false else {
            surface.close()
            throw PopupFallbackReason.parentPopupNotMapped
        }
        let item = Entry(id: id, depth: depth, spec: spec, surface: surface, grab: grab)
        entries.append(item)
        actions.configure(id, surface.configuration)
        do {
            try surface.show()
            // X11 grants grabs only after the first map.
            if spec.grab == .requireGrab && !surface.grabAttached {
                if let grab { reject(grab) }
                throw PopupFallbackReason.staleSerial
            }
            item.state.grabAttached = surface.grabAttached
        } catch {
            entries.removeAll { $0 === item }
            actions.configure(id, nil)
            surface.close()
            if let reason = error as? PopupFallbackReason { throw reason }
            throw PopupFallbackReason.surfaceFailed
        }
        guard entry(id) === item else { throw PopupFallbackReason.surfaceFailed }
        presented(id, configuration: surface.configuration)
        if surface.hasKeyboardFocus { keyboardFocusChanged(id, focused: true) }
        if factory == nil {
            #if os(macOS)
            if monitor == nil { monitor = MacPopupMonitor(host: self) }
            #elseif os(Windows) || os(Linux)
            DesktopPopupRegistry.attachment(parent)?.observe(self)
            #endif
        }
        return id
    }

    private func reject(_ serial: PopupSerial) {
        serials.reject(serial)
        notify(.serialInvalidated(serial))
    }

    func presented(_ id: PopupId, configuration: PopupConfiguration, token: UInt32? = nil) {
        guard let item = entry(id) else { return }
        actions.configure(id, configuration)
        if let token { item.state.acknowledge(token: token) }
        item.state.configure(rect: configuration.rect, scale: configuration.scale, serial: configuration.serial)
        if let note = item.state.commit(serial: configuration.serial) { notify(note) }
        frameRetryState = .idle
    }

    @discardableResult
    public func reposition(_ id: PopupId, placement: PopupPlacement) throws -> UInt32 {
        guard placement.isValid else { throw PopupFallbackReason.invalidPlacement }
        guard let item = entry(id), item.state.isMapped else { throw PopupFallbackReason.parentPopupNotMapped }
        let token = nextToken
        nextToken = max(1, nextToken &+ 1)
        item.state.requestReposition(token: token, placement: placement)
        do {
            if let configuration = try item.surface.reposition(placement, token: token) {
                presented(id, configuration: configuration, token: token)
            }
            item.spec.placement = placement
            return token
        } catch {
            item.state.rejectReposition()
            if error as? PopupFallbackReason == .repositionUnsupported { notify(.repositionUnsupported(id: id)) }
            throw error
        }
    }

    func refreshGeometry() {
        for item in entries where item.state.isMapped {
            do {
                if let config = try item.surface.reposition(item.spec.placement, token: 0) {
                    presented(item.id, configuration: config)
                }
            } catch PopupFallbackReason.repositionUnsupported {
                // A v1/v2 Wayland compositor still owns and moves its existing popup.
            } catch {
                failed(item.id, reason: error as? PopupFallbackReason ?? .surfaceFailed)
            }
        }
    }

    @discardableResult
    public func requestRedraw(_ id: PopupId) -> Bool {
        guard let surface = surface(id) else { return false }
        frameRetryState = .idle
        surface.requestFrame()
        return true
    }

    public func renderPopup(_ id: PopupId) throws {
        guard let item = entry(id), item.state.isMapped else { throw PopupFallbackReason.parentPopupNotMapped }
        do { try item.surface.render() }
        catch {
            failed(id, reason: error as? PopupFallbackReason ?? .surfaceFailed)
            throw error
        }
    }

    public var hasPendingFrames: Bool { entries.contains { $0.surface.needsFrame } }
    public var hasRetryableFrames: Bool { entries.contains { $0.surface.needsRetry } }
    public func nextRetryDeadline(at now: Double) -> Double? {
        frameRetryState.deadline(at: now, retryable: hasRetryableFrames)
    }

    @discardableResult
    public func scheduleRetryWake(_ tx: inout Tx) -> Double? {
        let deadline = nextRetryDeadline(at: tx.clock)
        if let deadline { tx.wakeAt(deadline) }
        return deadline
    }

    func failed(_ id: PopupId, reason: PopupFallbackReason) {
        guard entry(id) != nil else { return }
        notify(.fallbackRequired(id: id, reason: reason))
        dismiss(id, reason: .surfaceFailed)
    }

    func keyboardFocusChanged(_ id: PopupId, focused: Bool) {
        guard let item = entry(id), item.state.holdsKeyboardFocus != focused else { return }
        if focused {
            pendingParentFocus = false
            for other in entries where other !== item && other.state.holdsKeyboardFocus {
                other.state.holdsKeyboardFocus = false
                other.surface.setVirtualFocus(false)
                notify(.keyboardFocusChanged(id: other.id, focused: false))
            }
        }
        item.state.holdsKeyboardFocus = focused
        item.surface.setVirtualFocus(focused)
        notify(.keyboardFocusChanged(id: id, focused: focused))
    }

    func pointerButton(_ id: PopupId, seat: UInt32, serial: UInt32, pressed: Bool, point: Vec2) {
        guard entry(id) != nil else { return }
        notify(.pointerButtonOnPopup(id: id, seat: seat, serial: serial, pressed: pressed, point: point))
        if pressed {
            recordInputSerial(seat: seat, serial: serial, kind: .pointer)
            if entry(id)?.spec.passive == false { keyboardFocusChanged(id, focused: true) }
            outsideClick(inside: id)
        }
        frameRetryState = .idle
    }

    func outsideClick(inside: PopupId? = nil) {
        var branch: Set<PopupId> = []
        if let inside {
            for item in entries where item.spec.parent == inside || item.spec.parent.map(branch.contains) == true {
                branch.insert(item.id)
            }
        }
        for item in entries.reversed() where item.spec.dismissOnOutsideClick && (inside == nil || branch.contains(item.id)) {
            dismiss(item.id, reason: .outsideClick)
        }
        if inside == nil { clearFocus() }
    }

    @discardableResult
    func escape() -> Bool {
        guard let top = entries.last(where: { !$0.spec.passive && $0.spec.dismissOnEscape }) else { return false }
        dismiss(top.id, reason: .escape)
        return true
    }

    func parentDeactivated() {
        invalidateSerials()
        for item in entries.reversed() where item.spec.dismissOnParentDeactivate {
            dismiss(item.id, reason: .parentDeactivated)
        }
        clearFocus()
    }

    private func clearFocus() {
        for item in entries where item.state.holdsKeyboardFocus {
            keyboardFocusChanged(item.id, focused: false)
        }
    }

    public func dismiss(_ id: PopupId, reason: PopupDismissReason = .programmatic) {
        guard let entry = entry(id), entry.state.isOpen else { return }
        var ids: Set<PopupId> = [id]
        for item in entries {
            if let parent = item.spec.parent, ids.contains(parent) { ids.insert(item.id) }
        }
        let subtree = entries.filter { ids.contains($0.id) }
        let restore = entry.spec.returnFocusOnDismiss && reason.shouldRestoreParentFocus &&
            subtree.contains { $0.state.holdsKeyboardFocus || $0.state.grabAttached || $0.surface.hasKeyboardFocus }
        // Remove every closing node before calling native code or app callbacks. A dismissal
        // handler is free to open another popup or dismiss the same branch again.
        entries.removeAll { ids.contains($0.id) }
        if entries.isEmpty {
            frameRetryState = .idle
            #if os(macOS)
            monitor?.stop()
            monitor = nil
            #elseif os(Windows) || os(Linux)
            DesktopPopupRegistry.attachment(parent)?.forget(self)
            #endif
        }
        for item in subtree {
            let children = subtree.filter { $0.spec.parent == item.id }.count
            item.state.beginDismiss(item.id == id ? reason : .parentPopupDismissed, children: children)
        }
        var dismissed: [(PopupId, PopupDismissReason)] = []
        for item in subtree.reversed() {
            actions.configure(item.id, nil)
            item.surface.close()
            guard let why = item.state.destroyed() else { continue }
            if why == .grabRejected, let trigger = item.state.triggerSerial { reject(trigger) }
            notify(.dismissed(id: item.id, reason: why))
            dismissed.append((item.id, why))
            if let owner = subtree.first(where: { $0.id == item.spec.parent }) { owner.state.childDismissed() }
        }
        if restore {
            if let owner = entry.spec.parent, self.entry(owner) != nil {
                entry.surface.restoreOwnerFocus()
                keyboardFocusChanged(owner, focused: true)
            } else if !ownsKeyboardFocus {
                entry.surface.restoreOwnerFocus()
                pendingParentFocus = true
                notify(.restoreParentFocus)
            }
        }
        waker?.wake()
        for (id, reason) in dismissed { onDismiss?(id, reason) }
    }

    public func dismissDescendants(of ancestor: PopupId, reason: PopupDismissReason = .programmatic) {
        for id in children(of: ancestor).reversed() { dismiss(id, reason: reason) }
    }

    public func dismissAll(reason: PopupDismissReason = .programmatic) {
        for id in children(of: nil).reversed() { dismiss(id, reason: reason) }
    }

    func closeParent(reason: PopupDismissReason) {
        closing = true
        dismissAll(reason: reason)
        invalidateSerials()
        lastWireInput = nil
        pendingParentFocus = false
    }

    isolated deinit {
        #if os(macOS)
        monitor?.stop()
        #endif
        for item in entries.reversed() { actions.configure(item.id, nil); item.surface.close() }
    }
}
