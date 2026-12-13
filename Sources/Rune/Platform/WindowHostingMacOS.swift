import Foundation
import RuneMotion
import RuneRef

#if os(macOS)
import AppKit
@preconcurrency import ObjectiveC
import QuartzCore

// MARK: - Traffic Lights & #836 RTL Layout (platform/macos/traffic_lights.rs)

extension RuneTrafficLights {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var spots: [ObjectIdentifier: (CGFloat, CGFloat)] = [:]
    @MainActor private static var placing = false

    /// RAII token removing the tracked spot when a window closes.
    public final class Spot {
        private let id: ObjectIdentifier

        public init(window: NSWindow) {
            self.id = ObjectIdentifier(window)
        }

        deinit {
            RuneTrafficLights.removeSpot(forId: id)
        }
    }

    private static func setSpot(_ spot: (CGFloat, CGFloat), for window: NSWindow) {
        lock.lock()
        spots[ObjectIdentifier(window)] = spot
        lock.unlock()
    }

    private static func spot(for window: NSWindow) -> (CGFloat, CGFloat)? {
        lock.lock()
        defer { lock.unlock() }
        return spots[ObjectIdentifier(window)]
    }

    private static func removeSpot(forId id: ObjectIdentifier) {
        lock.lock()
        spots.removeValue(forKey: id)
        lock.unlock()
    }

    /// Hides or shows the window's standard traffic-light buttons (`Titlebar::controls`, `#1834`).
    /// When hiding, drops any stored placement spot so the `-layout` hook stops repositioning them.
    @MainActor
    public static func setHidden(_ hidden: Bool, on window: NSWindow) {
        if hidden {
            removeSpot(forId: ObjectIdentifier(window))
        } else if window.styleMask.contains(.fullScreen) {
            return
        }
        for button: NSWindow.ButtonType in [.closeButton, .miniaturizeButton, .zoomButton] {
            window.standardWindowButton(button)?.isHidden = hidden
        }
    }

    @MainActor
    public static func place(_ window: NSWindow, at origin: (Float, Float)) {
        let spot = (CGFloat(origin.0), CGFloat(origin.1))
        setSpot(spot, for: window)
        placeIn(window, spot: spot)
    }

    @MainActor
    public static func placeIn(_ window: NSWindow, spot: (CGFloat, CGFloat)) {
        if window.styleMask.contains(.fullScreen) {
            return
        }
        guard let close = window.standardWindowButton(.closeButton),
              let mini = window.standardWindowButton(.miniaturizeButton),
              let zoom = window.standardWindowButton(.zoomButton),
              let parent = close.superview,
              let container = parent.superview else {
            return
        }
        hold(parent)
        hold(container)
        if placing {
            return
        }
        placing = true
        defer { placing = false }

        let rtl = RuneLabels.shared.isRTL
        let pitch = abs(mini.frame.origin.x - close.frame.origin.x)
        var frame = container.frame
        frame.size.height = close.frame.size.height + 2.0 * spot.1
        frame.origin.y = window.frame.size.height - frame.size.height
        let width = parent.frame.size.width
        container.frame = frame

        let buttons = [close, mini, zoom]
        let origins = computeOrigins(
            x: spot.0,
            y: spot.1,
            pitch: pitch,
            buttonWidths: buttons.map(\.frame.size.width),
            parentWidth: width,
            rtl: rtl
        )
        for (button, pt) in zip(buttons, origins) {
            button.setFrameOrigin(pt)
        }
    }

    /// True when traffic lights sit on the right half of `window` (RTL app).
    @MainActor
    public static func trafficLightsRight(_ window: NSWindow) -> Bool {
        guard let close = window.standardWindowButton(.closeButton) else {
            return false
        }
        let rectInWindow = close.convert(close.bounds, to: nil)
        return rectInWindow.origin.x > window.frame.size.width * 0.5
    }

    /// How far in from their edge the traffic lights reach (`mac::titlebar_inset`, `#2203`, `#2808`).
    @MainActor
    public static func titlebarInset(_ window: NSWindow, fullScreenState: MacOSFullScreenState? = nil) -> Float {
        let mask = window.styleMask
        guard let zoom = window.standardWindowButton(.zoomButton) else {
            return 0.0
        }
        let state = fullScreenState ?? MacOSFullScreenState.fromOS(
            winitFullScreen: mask.contains(.fullScreen),
            styleMaskFullScreen: mask.contains(.fullScreen)
        )
        let buttonInWindow = (zoom.window === window)
        guard MacOSChromeLogic.canReadTitlebarInset(
            state: state,
            styleMaskFullScreen: mask.contains(.fullScreen),
            fullSizeContentView: mask.contains(.fullSizeContentView),
            buttonVisible: !zoom.isHiddenOrHasHiddenAncestor,
            buttonInWindow: buttonInWindow
        ) else {
            return 0.0
        }
        let rect = zoom.convert(zoom.bounds, to: nil)
        let rtl = trafficLightsRight(window)
        return computeTitlebarInset(
            windowWidth: window.frame.size.width,
            zoomFrameInWindow: rect,
            fullScreen: mask.contains(.fullScreen),
            fullSizeContent: mask.contains(.fullSizeContentView),
            zoomHidden: zoom.isHiddenOrHasHiddenAncestor,
            rtl: rtl
        )
    }

    /// How far down AppKit moves the window from presses on the content view when not drag-region scoped.
    @MainActor
    public static func nativeTitlebarBand(_ window: NSWindow) -> Float {
        let mask = window.styleMask
        guard mask.contains([.titled, .fullSizeContentView]), !mask.contains(.fullScreen) else {
            return 0.0
        }
        if let content = window.contentView, RuneDragRegions.isScoped(content) {
            return 0.0
        }
        let contentLayout = window.contentLayoutRect
        return Float(max(0.0, window.frame.size.height - contentLayout.size.height))
    }

    @MainActor private static var heldLayouts: Set<ObjectIdentifier> = []

    @MainActor
    private static func afterLayout(_ view: NSView) {
        guard !placing, lock.withLock({ !spots.isEmpty }),
              let window = view.window, let spot = spot(for: window) else { return }
        placeIn(window, spot: spot)
    }

    /// AppKit may observe a titlebar container before the first layout or add
    /// KVO later. Keep KVO's dynamic subclass in place and hook the concrete
    /// class beneath it once. Other windows retain their native layout.
    @MainActor
    static func hold(_ view: NSView) {
        var candidate: AnyClass? = object_getClass(view)
        while let cls = candidate, NSStringFromClass(cls).hasPrefix("NSKVONotifying_") {
            candidate = class_getSuperclass(cls)
        }
        guard let cls = candidate, !heldLayouts.contains(ObjectIdentifier(cls)) else { return }
        let selector = #selector(NSView.layout)
        guard let method = class_getInstanceMethod(cls, selector) else { return }
        typealias Layout = @convention(c) (AnyObject, Selector) -> Void
        if let parent: AnyClass = class_getSuperclass(cls),
           class_getInstanceMethod(parent, selector) == method {
            // Inherited implementation. Resolve it from this class's parent
            // on each call, including any hook subsequently added to the base.
            guard let types = method_getTypeEncoding(method) else { return }
            let block: @convention(block) (NSView) -> Void = { sender in
                guard let inherited = class_getInstanceMethod(parent, selector) else { return }
                let layout = unsafeBitCast(method_getImplementation(inherited), to: Layout.self)
                layout(sender, selector)
                afterLayout(sender)
            }
            let replacement = imp_implementationWithBlock(block)
            guard class_addMethod(cls, selector, replacement, types) else {
                imp_removeBlock(replacement)
                return
            }
        } else {
            // An override may itself call super. Chaining the displaced IMP
            // avoids redispatching to the most-derived implementation.
            let original = LayoutImplementation(method_getImplementation(method))
            let block: @convention(block) (NSView) -> Void = { sender in
                let layout = unsafeBitCast(original.imp, to: Layout.self)
                layout(sender, selector)
                afterLayout(sender)
            }
            let predecessor: IMP? = method_setImplementation(method, imp_implementationWithBlock(block))
            if let predecessor { original.imp = predecessor }
        }
        heldLayouts.insert(ObjectIdentifier(cls))
    }

    @MainActor
    private final class LayoutImplementation {
        var imp: IMP
        init(_ imp: IMP) { self.imp = imp }
    }
}

// MARK: - Per-Instance Drag Region Subclass (window/mac.rs)

/// Scopes `mouseDownCanMoveWindow` to `NO` on a single content view instance
/// without mutating shared classes (`window/mac.rs::scope_drag_regions`).
public enum RuneDragRegions {
    private static let cannotMoveWindowIMP: @convention(c) (AnyObject, Selector) -> ObjCBool = { _, _ in
        ObjCBool(false)
    }

    public static func isScoped(_ object: AnyObject) -> Bool {
        var cls: AnyClass? = object_getClass(object)
        while let current = cls {
            if NSStringFromClass(current).hasPrefix("RuneDragRegions_") { return true }
            cls = class_getSuperclass(current)
        }
        return false
    }

    public static func scopeDragRegions(on object: AnyObject) {
        guard let base = object_getClass(object) else { return }
        let baseName = NSStringFromClass(base)
        if isScoped(object) || baseName.hasPrefix("NSKVONotifying_") {
            return
        }
        let subName = "RuneDragRegions_\(baseName)"
        let subClass: AnyClass?
        if let existing = objc_lookUpClass(subName) {
            subClass = existing
        } else if let pair = objc_allocateClassPair(base, subName, 0) {
            let sel = sel_registerName("mouseDownCanMoveWindow")
            let types: UnsafePointer<CChar>? = class_getInstanceMethod(base, sel).flatMap { method_getTypeEncoding($0) }
            let imp = unsafeBitCast(cannotMoveWindowIMP, to: IMP.self)
            if let types {
                class_addMethod(pair, sel, imp, types)
            } else {
                class_addMethod(pair, sel, imp, "B@:")
            }
            objc_registerClassPair(pair)
            subClass = pair
        } else {
            subClass = objc_lookUpClass(subName)
        }
        if let subClass {
            object_setClass(object, subClass)
        }
    }

    @MainActor
    public static func ownWindowDragging(window: NSWindow, chrome: Chrome) {
        guard let contentView = window.contentView else { return }
        let isPanel = window is NSPanel
        let borderless = !window.styleMask.contains(.titled)
        guard Chrome.usesDragRegions(chrome: chrome, borderless: borderless, isPanel: isPanel) else {
            return
        }
        scopeDragRegions(on: contentView)
    }
}

// MARK: - Window Shape, Corners & Shadow Resampling (platform/macos/window_shape.rs)

/// Applies rounded content corners and shadow resampling to transparent borderless windows.
public enum RuneWindowShape {
    @MainActor
    public static func applyCorners(
        to window: NSWindow,
        options: MacWindowOptions,
        transparent: Bool,
        borderless: Bool
    ) {
        guard transparent, borderless, let radius = options.cornerRadius,
              let view = window.contentView,
              let layer = view.layer else {
            return
        }
        layer.cornerRadius = CGFloat(radius)
        layer.cornerCurve = options.isCornerCurveCircular ? .circular : .continuous
        layer.masksToBounds = true
    }
}

// MARK: - Window Configuration, FullScreenWatch & Keyable Panel (platform/macos.rs, window/mac.rs)

/// Watches `NSWindow` full-screen will/did enter/exit notifications (`#2203`, `#2808`) and triggers a chrome sync/redraw.
@MainActor
public final class FullScreenWatch {
    private weak var window: NSWindow?
    private weak var detachedWindow: NSWindow?
    private weak var detachedContainer: NSView?
    private var tokens: [NSObjectProtocol] = []
    private var detachedTokens: [NSObjectProtocol] = []
    private var contentLayout: NSKeyValueObservation?
    private var tracking: MacFullScreenTracking
    private var needsLayoutSync = false
    private let onTransition: @MainActor () -> Void
    private let onStateChange: (@MainActor (MacOSFullScreenState) -> Void)?

    public var state: MacOSFullScreenState { tracking.state }
    public var isFullScreen: Bool { state.isFullScreen }

    public init(
        window: NSWindow,
        onTransition: @escaping @MainActor () -> Void = {},
        onStateChange: (@MainActor (MacOSFullScreenState) -> Void)? = nil
    ) {
        self.window = window
        self.onTransition = onTransition
        self.onStateChange = onStateChange
        tracking = MacFullScreenTracking(
            styleMaskFullScreen: window.styleMask.contains(.fullScreen), isPanel: window is NSPanel)
        guard !(window is NSPanel) else { return }
        let center = NotificationCenter.default
        let pairs: [(Notification.Name, MacOSFullScreenEvent)] = [
            (NSWindow.willEnterFullScreenNotification, .willEnter),
            (NSWindow.didEnterFullScreenNotification, .didEnter),
            (NSWindow.willExitFullScreenNotification, .willExit),
            (NSWindow.didExitFullScreenNotification, .didExit),
        ]
        for (name, event) in pairs {
            tokens.append(center.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.transition(event) }
            })
        }
        contentLayout = window.observe(\.contentLayoutRect, options: []) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.geometryChanged() }
        }
        syncTitlebarObservers()
    }

    private func transition(_ event: MacOSFullScreenEvent) {
        let shouldRedraw = tracking.observe(event)
        syncTitlebarObservers()
        guard shouldRedraw else { return }
        needsLayoutSync = false
        redraw()
    }

    public func sync(winitFullScreen: Bool, styleMaskFullScreen: Bool) {
        transition(.sync(winitFullScreen: winitFullScreen, styleMaskFullScreen: styleMaskFullScreen))
    }

    private func redraw() {
        window?.contentView?.needsDisplay = true
        onStateChange?(state)
        onTransition()
    }

    private func geometryChanged() {
        // Avoid mutating AppKit while it is delivering KVO and coalesce the detached
        // window and its container moving in a single menu-bar animation step.
        guard tracking.geometryChanged(), !needsLayoutSync else { return }
        needsLayoutSync = true
        DispatchQueue.main.async { [weak self] in
            guard let self, self.needsLayoutSync else { return }
            self.needsLayoutSync = false
            guard self.state == .fullScreen, self.window != nil else { return }
            self.syncTitlebarObservers()
            self.redraw()
        }
    }

    static func detachedTitlebar(of window: NSWindow) -> (NSWindow, NSView?)? {
        guard let close = window.standardWindowButton(.closeButton),
              let titlebar = close.window, titlebar !== window else { return nil }
        let parent = close.superview
        let container = parent?.superview
        return (titlebar, container?.window === titlebar ? container : parent)
    }

    private func syncTitlebarObservers() {
        guard state == .fullScreen, let window, let (detached, container) = Self.detachedTitlebar(of: window) else {
            clearTitlebarObservers()
            return
        }
        guard detachedWindow !== detached || detachedContainer !== container || detachedTokens.isEmpty else { return }
        clearTitlebarObservers()
        detachedWindow = detached
        detachedContainer = container
        observeGeometry(NSWindow.didMoveNotification, object: detached)
        observeGeometry(NSWindow.didResizeNotification, object: detached)
        observeGeometry(NSWindow.didChangeOcclusionStateNotification, object: detached)
        if let container { observeGeometry(NSView.frameDidChangeNotification, object: container) }
    }

    private func observeGeometry(_ name: Notification.Name, object: NSObject) {
        detachedTokens.append(NotificationCenter.default.addObserver(
            forName: name, object: object, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.geometryChanged() }
        })
    }

    private func clearTitlebarObservers() {
        for token in detachedTokens { NotificationCenter.default.removeObserver(token) }
        detachedTokens.removeAll(keepingCapacity: true)
        detachedWindow = nil
        detachedContainer = nil
    }

    isolated deinit {
        contentLayout?.invalidate()
        clearTitlebarObservers()
        for token in tokens { NotificationCenter.default.removeObserver(token) }
    }

    public func takeChanged() -> Bool { tracking.takeChanged() }
}

/// Non-activating `NSPanel` subclass that still accepts key focus when clicked or requested (`OverlayPanel`).
public final class RuneKeyablePanel: NSPanel {
    public var allowsKeyFocus: Bool = true
    /// Borderless retained popups have no close button, but Tx.closeWindow
    /// still reaches them through the standard AppKit close selector.
    var popupClose: (() -> Void)?

    override public func performClose(_ sender: Any?) {
        if let popupClose { popupClose() }
        else { super.performClose(sender) }
    }

    override public var canBecomeKey: Bool {
        allowsKeyFocus
    }

    override public var canBecomeMain: Bool {
        false
    }
}

/// macOS native window construction and chrome synchronization (`platform/macos.rs`, `window/chrome.rs`).
public enum RuneMacWindowConfig {
    @MainActor
    static func setOuterFrame(_ position: (Double, Double), size: (Float, Float), on window: NSWindow) {
        let primary = NSScreen.screens.first?.frame.height ?? window.screen?.frame.height ?? 0
        let rect = WindowFrame.topDownToAppKitRect(primaryHeight: Double(primary), position: position, size: size)
        window.setFrame(NSRect(x: rect[0], y: rect[1], width: rect[2], height: rect[3]), display: true)
    }

    @MainActor
    @discardableResult
    static func zoom(_ window: NSWindow, beforeZoom: () -> Void = {}) -> Bool {
        guard window.isVisible, !window.isMiniaturized else { return false }
        let mask = window.styleMask
        let button = window.standardWindowButton(.zoomButton)
        switch WindowFrame.macOSZoomAction(
            isPanel: window is NSPanel, titled: mask.contains(.titled), resizable: mask.contains(.resizable),
            fullScreen: mask.contains(.fullScreen), zoomButtonVisible: button?.isHidden == false,
            zoomButtonEnabled: button?.isEnabled ?? true
        ) {
        case .performZoom:
            beforeZoom()
            window.performZoom(nil)
        case .zoom:
            beforeZoom()
            window.zoom(nil)
        case .ignore: return false
        }
        return true
    }

    @MainActor
    static func minimize(_ window: NSWindow?, launcher: Bool) {
        guard let window, window.isVisible, !window.isMiniaturized,
              NativeWindowMinimize.permits(
                macOS: true, panel: window is NSPanel || launcher, clickThrough: window.ignoresMouseEvents,
                borderless: !window.styleMask.contains(.titled), resizable: window.styleMask.contains(.resizable),
                hasButton: window.styleMask.contains(.miniaturizable) &&
                    window.standardWindowButton(.miniaturizeButton)?.isEnabled == true
              ) else { return }
        window.miniaturize(nil)
    }

    /// A panel last ordered on a different Space can otherwise remain
    /// invisible when the user moves between full-screen applications.
    @MainActor
    static func rejoinSpaces(_ window: NSWindow?) {
        guard let panel = window as? NSPanel else { return }
        let behavior = panel.collectionBehavior.rawValue
        switch MacCollectionBehavior.rejoinSpacesAction(
            behavior: behavior, visible: panel.isVisible, onActiveSpace: panel.isOnActiveSpace
        ) {
        case .none: break
        case .orderOut: panel.orderOut(nil)
        case let .resetAllSpaces(orderOut):
            if orderOut { panel.orderOut(nil) }
            panel.collectionBehavior = []
            panel.collectionBehavior = NSWindow.CollectionBehavior(rawValue: MacCollectionBehavior.sanitize(behavior))
        }
    }

    @MainActor
    public static func configureWindow(_ window: NSWindow, options: MacWindowOptions) {
        if options.hasTabbingConfig { MacWindowTabbing.apply(options, to: window) }
        if let shadow = options.shadow {
            window.hasShadow = shadow
        }
        if let level = options.level {
            window.level = NSWindow.Level(rawValue: level)
        }
        if window is NSPanel {
            window.collectionBehavior = NSWindow.CollectionBehavior(rawValue: options.panelCollectionBehavior)
        } else if let bits = options.windowCollectionBehavior {
            window.collectionBehavior = NSWindow.CollectionBehavior(rawValue: bits)
        }
        if let exclude = options.excludeFromCapture {
            window.sharingType = exclude ? .none : .readOnly
        }
        if let repFile = options.representedFile {
            MacOSDocumentBridge.setRepresentedFile(repFile, on: window)
            if options.titleFromFile == true, let derived = representedFileTitle(repFile) {
                window.title = derived
            }
        }
        if let edited = options.documentEdited {
            MacOSDocumentBridge.setDocumentEdited(edited, on: window)
        }
        MacOSMetalLayerSurface.applyWindowColorSpace(
            window: window,
            colorSpace: options.colorSpace,
            wideColor: false
        )
    }

    @MainActor
    public static func frameChrome(
        chrome: Chrome,
        titlebar: Titlebar?,
        titlebarSet: TitlebarSet = TitlebarSet()
    ) -> Chrome {
        guard let titlebar else { return chrome }
        return titlebarSet.over(titlebar).macChrome(chrome)
    }

    @MainActor
    public static func syncChrome(
        window: NSWindow,
        chrome: Chrome,
        titlebar: Titlebar?,
        titlebarSet: TitlebarSet = TitlebarSet()
    ) -> ChromeInsets {
        let effective = frameChrome(chrome: chrome, titlebar: titlebar, titlebarSet: titlebarSet)
        if let titlebar {
            RuneTrafficLights.setHidden(!titlebarSet.over(titlebar).hasControls, on: window)
        }
        if let spot = effective.trafficLights {
            RuneTrafficLights.place(window, at: spot)
        }
        let leading = RuneTrafficLights.titlebarInset(window)
        let lightsRight = RuneTrafficLights.trafficLightsRight(window)
        let left: Float = lightsRight ? 0.0 : leading
        let right: Float = lightsRight ? leading : 0.0
        let bandHeight = titlebar.map { titlebarSet.over($0).height } ?? 0.0
        return ChromeInsets(leading: left, trailing: right, height: bandHeight)
    }

    @MainActor
    @discardableResult
    public static func titlebarDoubleClick(_ window: NSWindow) -> Bool {
        let setting = UserDefaults.standard.string(forKey: "AppleActionOnDoubleClick")
        switch MacOSChromeLogic.doubleClickAction(setting: setting, isPanel: window is NSPanel) {
        case .minimize:
            window.miniaturize(nil)
            return false
        case .none:
            return false
        case .zoom:
            window.zoom(nil)
            return true
        }
    }

    /// Whether `window` is zoomed (maximized). Borderless / non-resizable windows cannot zoom natively (`window/chrome/mac.rs`).
    @MainActor
    public static func isMaximized(_ window: NSWindow) -> Bool {
        let mask = window.styleMask
        guard !(window is NSPanel), mask.contains([.titled, .resizable]) else { return false }
        return window.isZoomed
    }

    /// Computes revealed macOS full-screen menu bar + titlebar inset in window points (`#2808`).
    @MainActor
    public static func fullScreenTopInset(
        window: NSWindow,
        state: MacOSFullScreenState
    ) -> Float {
        let maskFS = window.styleMask.contains(.fullScreen)
        guard state == .fullScreen, maskFS, !(window is NSPanel) else { return 0.0 }
        let wf = window.frame
        let cl = window.contentLayoutRect
        let detached = FullScreenWatch.detachedTitlebar(of: window)
        let hasDetached = detached != nil
        var detachedRect: [Double]?
        if let (titlebar, container) = detached, titlebar.isVisible, titlebar.alphaValue > 0 {
            let frame: NSRect?
            if let container {
                if container.isHiddenOrHasHiddenAncestor || container.alphaValue <= 0 {
                    frame = nil
                } else {
                    frame = titlebar.convertToScreen(container.convert(container.bounds, to: nil))
                }
            } else {
                frame = titlebar.frame
            }
            if let frame {
                detachedRect = [Double(frame.origin.x), Double(frame.origin.y), Double(frame.width), Double(frame.height)]
            }
        }
        let menuBarH = Double(NSApplication.shared.mainMenu?.menuBarHeight ?? 0)
        return MacOSChromeLogic.revealedTopInset(
            state: state,
            styleMaskFullScreen: maskFS,
            sample: MacOSChromeLogic.TopInsetSample(
                windowFrame: [Double(wf.origin.x), Double(wf.origin.y), Double(wf.size.width), Double(wf.size.height)],
                contentLayoutRect: [Double(cl.origin.x), Double(cl.origin.y), Double(cl.size.width), Double(cl.size.height)],
                hasDetachedTitlebarWindow: hasDetached,
                detachedTitlebarRect: detachedRect,
                menuBarHeight: menuBarH
            )
        )
    }

    /// Applies runtime min/max logical content size limits using `planSizeLimitOps` (`#2876`).
    @MainActor
    public static func applySizeLimits(_ limits: WindowSizeLimits, to window: NSWindow) {
        let curMin = (Float(window.contentMinSize.width), Float(window.contentMinSize.height))
        let curMaxSz = window.contentMaxSize
        let unboundedThreshold: CGFloat = 1e6
        let curMax: (Float, Float)? =
            (curMaxSz.width.isFinite && curMaxSz.height.isFinite
             && curMaxSz.width < unboundedThreshold && curMaxSz.height < unboundedThreshold
             && curMaxSz.width > 0 && curMaxSz.height > 0)
            ? (Float(curMaxSz.width), Float(curMaxSz.height))
            : nil
        let ops = planSizeLimitOps(prev: (curMin, curMax), next: limits.asTuple)
        for op in ops {
            switch op {
            case .min(let w, let h):
                window.contentMinSize = NSSize(width: CGFloat(w), height: CGFloat(h))
            case .max(let maybeMax):
                if let (w, h) = maybeMax {
                    window.contentMaxSize = NSSize(width: CGFloat(w), height: CGFloat(h))
                } else {
                    window.contentMaxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
                }
            }
        }
    }

    /// Applies sanitized `MacCollectionBehavior` bits (`#2827`).
    @MainActor
    public static func applyCollectionBehavior(_ bits: UInt, to window: NSWindow) {
        let sanitized = MacCollectionBehavior.sanitize(bits)
        window.collectionBehavior = NSWindow.CollectionBehavior(rawValue: sanitized)
    }

    /// Applies a `WindowHandleExtendedRequest` to a live macOS `NSWindow`.
    @MainActor
    public static func applyExtendedRequest(
        _ req: WindowHandleExtendedRequest,
        to window: NSWindow,
        aspectRatio: MacOSAspectRatio? = nil,
        onResizeAnchorChanged: ((ResizeAnchor) -> Void)? = nil,
        onBackdropChanged: ((WindowBackdrop) -> Void)? = nil
    ) {
        switch req {
        case .activate:
            if window.isMiniaturized { window.deminiaturize(nil) }
            NSApplication.shared.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
        case .setLogicalPosition(let x, let y):
            let scale = MacOSWindowOrigin.backingScale(of: window)
            MacOSWindowOrigin.setPosition(of: window, x: CGFloat(x) * scale, y: CGFloat(y) * scale)
        case .setExcludeFromCapture(let on):
            window.sharingType = on ? .none : .readOnly
        case .setSystemChrome: break // Forwarded to the runtime by bindExtended.
        case .setColorScheme(let scheme):
            MacOSAppearanceBridge.applyWindow(scheme, to: window)
        case .setWindowBackdrop(let backdrop):
            let applied = MacOSBackdropBridge.apply(backdrop, to: window)
            onBackdropChanged?(applied)
        case .setResizeAnchor(let anchor):
            onResizeAnchorChanged?(anchor)
        case .setSizeLimits(let limits):
            applySizeLimits(limits, to: window)
        case .setAspectRatio(let w, let h):
            if let aspectRatio {
                aspectRatio.set((w, h))
            } else {
                MacOSAspectRatio.apply((w, h), to: window)
            }
        case .clearAspectRatio:
            if let aspectRatio {
                aspectRatio.set(nil as (Float, Float)?)
            } else {
                MacOSAspectRatio.apply(nil as (Float, Float)?, to: window)
            }
        case .setFullScreen(let on):
            let currentlyFS = window.styleMask.contains(.fullScreen)
            if on != currentlyFS && !(window is NSPanel) {
                window.toggleFullScreen(nil)
            }
        case .placeDisplay(let target, let placement):
            let screens = NSScreen.screens
            let screen: NSScreen? = {
                switch target {
                case .primary:
                    return screens.first
                case .index(let idx):
                    return screens.indices.contains(idx) ? screens[idx] : screens.first
                case .named(let name):
                    return screens.first { $0.localizedName == name } ?? screens.first
                case .underPointer:
                    let mouse = NSEvent.mouseLocation
                    return screens.first { MacWindowGeometry.contains($0.frame, point: mouse) } ?? window.screen ?? screens.first
                case .id(let runeId):
                    if case .macOS(let cgId) = runeId.native {
                        return DesktopDisplays.screen(for: cgId) ?? screens.first
                    }
                    return screens.first
                case .native(let nativeId):
                    if case .macOS(let cgId) = nativeId {
                        return DesktopDisplays.screen(for: cgId) ?? screens.first
                    }
                    return screens.first
                }
            }()
            if let screen {
                let area = Vec2(Float(screen.visibleFrame.width), Float(screen.visibleFrame.height))
                let mouse = NSEvent.mouseLocation
                // A one-shot window request only samples the selected monitor, including
                // a FollowPointer request. Continuous tracking is an overlay feature.
                let pointer = MacWindowGeometry.contains(screen.frame, point: mouse)
                    ? (Float(mouse.x - screen.visibleFrame.minX), Float(screen.visibleFrame.maxY - mouse.y)) : nil
                let local = OverlayGeometry.localRectWithPointer(
                    at: OverlayGeometry.Placement(size: Vec2(Float(window.frame.width), Float(window.frame.height))),
                    placement: placement,
                    area: area, pointer: pointer
                )
                let cocoa = OverlayGeometry.appKitFrame(
                    localRect: local,
                    screenOrigin: (Double(screen.visibleFrame.origin.x), Double(screen.visibleFrame.origin.y)),
                    screenSize: (Double(screen.visibleFrame.width), Double(screen.visibleFrame.height))
                )
                window.setFrame(
                    NSRect(x: cocoa.x, y: cocoa.y, width: cocoa.width, height: cocoa.height),
                    display: true
                )
            }
        }
    }

    /// Binds live `display()`, `scale()`, `hideNow()`, and Wave 1B extended requests onto `handle`.
    @MainActor
    public static func bindExtended(
        handle: WindowHandle,
        to window: NSWindow,
        aspectRatio: MacOSAspectRatio? = nil,
        onHideNow: (@MainActor () -> Void)? = nil,
        onResizeAnchorChanged: (@MainActor (ResizeAnchor) -> Void)? = nil,
        onSizeLimitsChanged: (@MainActor (WindowSizeLimits) -> Void)? = nil,
        onBackdropChanged: (@MainActor (WindowBackdrop) -> Void)? = nil,
        onSystemChromeChanged: (@MainActor (SystemChrome) -> Void)? = nil,
        onColorSchemeChanged: (@MainActor (ColorScheme) -> ColorScheme)? = nil
    ) {
        let displayProvider: @Sendable () -> DisplayInfo? = { [weak window] in
            if Thread.isMainThread {
                return MainActor.assumeIsolated { window.flatMap { DesktopDisplays.display(for: $0) } }
            }
            return DispatchQueue.main.sync {
                MainActor.assumeIsolated { window.flatMap { DesktopDisplays.display(for: $0) } }
            }
        }
        let scaleProvider: @Sendable () -> Double? = { [weak window] in
            if Thread.isMainThread {
                return MainActor.assumeIsolated { window.map { Double($0.backingScaleFactor) } }
            }
            return DispatchQueue.main.sync {
                MainActor.assumeIsolated { window.map { Double($0.backingScaleFactor) } }
            }
        }
        let hideNowHandler: @Sendable () -> Void = { [weak window] in
            let work: @MainActor () -> Void = {
                window?.orderOut(nil)
                onHideNow?()
            }
            if Thread.isMainThread {
                MainActor.assumeIsolated { work() }
            } else {
                DispatchQueue.main.async { work() }
            }
        }
        MacOSRestorableState.register(handle: handle, window: window)
        WindowHandleExtensionStore.shared.setTabbingWindow(window, for: handle)
        handle.attachOuterSizeProvider { [weak window] in
            guard Thread.isMainThread else { return nil }
            return MainActor.assumeIsolated {
                guard let size = window?.frame.size else { return nil }
                return (Float(size.width), Float(size.height))
            }
        }
        handle.bindPointerPositioner(to: window)
        WindowHandleExtensionStore.shared.bind(
            handle: handle,
            displayProvider: displayProvider,
            scaleProvider: scaleProvider,
            hideNowHandler: hideNowHandler,
            place: { [weak window] request in
                guard let target = request.nativeTarget, let placement = request.placement else { return }
                Task { @MainActor in
                    if let window { Self.applyExtendedRequest(.placeDisplay(target, placement), to: window) }
                }
            }
        ) { [weak window] req in
            Task { @MainActor in
                guard let window else { return }
                if case .setSystemChrome(let chrome) = req {
                    onSystemChromeChanged?(chrome)
                    return
                }
                if case .setColorScheme(let scheme) = req, let onColorSchemeChanged {
                    MacOSAppearanceBridge.applyWindow(onColorSchemeChanged(scheme), to: window)
                    return
                }
                if case .setSizeLimits(let limits) = req, let onSizeLimitsChanged {
                    onSizeLimitsChanged(limits)
                    return
                }
                Self.applyExtendedRequest(
                    req,
                    to: window,
                    aspectRatio: aspectRatio,
                    onResizeAnchorChanged: onResizeAnchorChanged,
                    onBackdropChanged: onBackdropChanged
                )
            }
        }
    }

    @MainActor
    public static func placement(of window: NSWindow) -> WindowPlacement {
        let frame = window.frame
        let contentRect = window.contentRect(forFrameRect: frame)
        let scale = Double(MacOSWindowOrigin.backingScale(of: window))
        let display = window.screen.flatMap { screen -> ((Int32, Int32), (UInt32, UInt32))? in
            guard let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return nil }
            let displayID = CGDirectDisplayID(id.uint32Value)
            let bounds = CGDisplayBounds(displayID)
            let scale = screen.backingScaleFactor
            return ((Int32((bounds.minX * scale).rounded()), Int32((bounds.minY * scale).rounded())),
                    (UInt32((CGFloat(CGDisplayPixelsWide(displayID)) * scale).rounded()),
                     UInt32((CGFloat(CGDisplayPixelsHigh(displayID)) * scale).rounded())))
        }
        let workArea = window.screen.map { DesktopDisplays.workArea(for: $0) }
        return WindowPlacement(
            position: MacOSWindowOrigin.physicalTopLeft(of: frame, scale: scale),
            contentPosition: MacOSWindowOrigin.physicalTopLeft(of: contentRect, scale: scale),
            contentSize: (
                UInt32(max(0, (contentRect.size.width * scale).rounded())),
                UInt32(max(0, (contentRect.size.height * scale).rounded()))
            ),
            scale: scale,
            maximized: isMaximized(window),
            minimized: window.isMiniaturized,
            fullScreen: !(window is NSPanel) && window.styleMask.contains(.fullScreen),
            restore: nil,
            display: display,
            workArea: workArea
        )
    }

    @MainActor
    static func placementProvider(for window: NSWindow) -> () -> WindowPlacement? {
        let read: @MainActor @Sendable () -> WindowPlacement? = { [weak window] in window.map(placement(of:)) }
        return {
            if Thread.isMainThread { return MainActor.assumeIsolated { read() } }
            return DispatchQueue.main.sync { read() }
        }
    }

    @MainActor
    private static func configureContentSize(of window: NSWindow, options: WindowOptions, minSize: (Float, Float), maxSize: (Float, Float)?) {
        window.contentMinSize = NSSize(width: CGFloat(minSize.0), height: CGFloat(minSize.1))
        if let maxSize {
            window.contentMaxSize = NSSize(width: CGFloat(maxSize.0), height: CGFloat(maxSize.1))
        }
        let current = window.contentRect(forFrameRect: window.frame).size
        let requested: Vec2
        if let pixels = options.physicalSize {
            let scale = Float(MacOSWindowOrigin.backingScale(of: window))
            requested = Vec2(Float(pixels.0) / scale, Float(pixels.1) / scale)
        } else {
            requested = Vec2(Float(current.width), Float(current.height))
        }
        // AppKit applies size limits only during interactive resizing. Apply them at creation too.
        let size = WindowFrame.clampSize((requested.x, requested.y), min: minSize, max: maxSize)
        let points = NSSize(width: CGFloat(size.0), height: CGFloat(size.1))
        if current != points { window.setContentSize(points) }
    }

    @MainActor
    public static func makeWindow(
        title: String,
        size: Vec2,
        minSize: Vec2?,
        chrome: Chrome,
        titlebar: Titlebar?,
        options: WindowOptions,
        macos: MacWindowOptions,
        openAs: OpenAs,
        placement: AppWindowPlacementConfig = AppWindowPlacementConfig(),
        restorationFullScreen: Bool? = nil
    ) -> NSWindow {
        let initial = placement.visibleMacOSBounds(options: options, fallback: size,
                                                   fullScreen: restorationFullScreen ?? openAs.fullScreens)
        var options = options
        var size = size
        switch initial.size {
        case .physical(let width, let height): options.physicalSize = (width, height)
        case .logical(let width, let height) where width.isFinite && height.isFinite && width > 0 && height > 0:
            size = Vec2(width, height)
        default: break
        }
        let effectiveChrome = frameChrome(chrome: chrome, titlebar: titlebar)
        let borderless = options.borderless || chrome.borderless
        var style: NSWindow.StyleMask = borderless ? [.borderless] : [.titled]
        if !borderless {
            if options.closable { style.insert(.closable) }
            if options.minimizable { style.insert(.miniaturizable) }
            if options.resizable { style.insert(.resizable) }
            if effectiveChrome.fullSizeContent || macos.fullSizeContentView { style.insert(.fullSizeContentView) }
        }
        let rect = NSRect(x: 0, y: 0, width: CGFloat(size.x), height: CGFloat(size.y))
        let window: NSWindow
        if macos.nonactivatingPanel {
            style.insert(.nonactivatingPanel)
            let panel = RuneKeyablePanel(
                contentRect: rect,
                styleMask: style,
                backing: .buffered,
                defer: false
            )
            panel.isFloatingPanel = true
            panel.becomesKeyOnlyIfNeeded = false
            panel.hidesOnDeactivate = false
            window = panel
        } else {
            window = NSWindow(
                contentRect: rect,
                styleMask: style,
                backing: .buffered,
                defer: false
            )
        }
        window.title = title
        window.isReleasedWhenClosed = false
        window.hasShadow = options.hasShadow
        window.isMovableByWindowBackground = macos.movableByWindowBackground
        if options.transparent {
            window.isOpaque = false
            window.backgroundColor = .clear
        }
        if !borderless {
            window.titlebarAppearsTransparent = effectiveChrome.fullSizeContent || macos.titlebarAppearsTransparent
            if macos.hidesNativeTitle(fullSizeContent: effectiveChrome.fullSizeContent) {
                window.titleVisibility = .hidden
            }
        }
        if options.alwaysOnTop || macos.floatingLevel {
            window.level = .floating
        }
        if options.clickThrough {
            window.ignoresMouseEvents = true
        }
        let appMinTuple = minSize.map { ($0.x, $0.y) }
        let (minLim, maxLim) = options.sizeLimits(appMin: appMinTuple)
        configureContentSize(of: window, options: options, minSize: minLim, maxSize: maxLim)
        switch initial.position {
        case .physical(let x, let y):
            MacOSWindowOrigin.setPosition(of: window, x: CGFloat(x), y: CGFloat(y))
        case .logical(let x, let y):
            window.setFrameTopLeftPoint(NSPoint(x: x, y: CGDisplayBounds(CGMainDisplayID()).height - y))
        case nil: break
        }
        configureWindow(window, options: macos)
        if openAs.maximizes && !window.isZoomed {
            window.zoom(nil)
        }
        if openAs.fullScreens && !window.styleMask.contains(.fullScreen) {
            window.toggleFullScreen(nil)
        }
        return window
    }
}

// MARK: - Multi-Window AppKit Host (window.rs, window/any_host.rs, window/spec.rs)

@MainActor
private final class HostedWindowSlot: NSObject, NSWindowDelegate {
    let taskbar = MacTaskbar()
    var userAttention: WindowUserAttention? { (runtime as? any WindowEffectSource)?.windowEffects.userAttention }
    var overlays: [AnyObject] = []
    let slotIndex: Int
    let entry: NativeHostedWindowEntry
    let runtime: AnyObject
    var renderer: MetalRenderer?
    let window: NSWindow
    let view: RuneHostedMetalView
    let waker: Waker
    private var pressure: MemoryPressureWatch.Subscription?
    lazy var rest = AppleWindowRest(activeTrim: { [weak self] in
        guard let self, !isTornDown else { return }
        let delivery = entry.trimForWindowRest(.trimUnused, runtimeObj: runtime, at: view.nowSeconds())
        defer { view.flushRest(delivery) }
        guard let renderer else { view.cpuWindow?.trimUnused(); return }
        renderer.trimUnused()
        entry.publishGpuSnapshots(renderer, runtimeObj: runtime)
    }) { [weak self] all in
        guard let self, !isTornDown else { return }
        let delivery = entry.trimForWindowRest(all ? .giveBackAll : .giveBackUnused, runtimeObj: runtime, at: view.nowSeconds())
        view.giveBackRenderer(all: all)
        view.flushRest(delivery)
    }
    var fullScreenWatch: FullScreenWatch?
    var trafficLightSpot: RuneTrafficLights.Spot?
    var shortcutGuard: ShortcutGuard?
    var shortcutBridge: MacOSHostShortcutBridge?
    private(set) var reopenHiddenAt: UInt64?
    var isHiddenOrClosed = false {
        didSet {
            if isHiddenOrClosed && !oldValue {
                userAttention?.apply(nil, to: window)
                reopenHiddenAt = DesktopReopen.stamp()
            }
        }
    }
    var isTornDown = false
    weak var host: RuneMultiWindowHost?

    init(
        slotIndex: Int,
        entry: NativeHostedWindowEntry,
        runtime: AnyObject,
        renderer: MetalRenderer?,
        window: NSWindow,
        view: RuneHostedMetalView,
        waker: Waker
    ) {
        self.slotIndex = slotIndex
        self.entry = entry
        self.runtime = runtime
        self.renderer = renderer
        self.window = window
        self.view = view
        self.waker = waker
        super.init()
        entry.setNetworkWatch(true, runtimeObj: runtime)
        pressure = MemoryPressureWatch.Subscription(waker: Waker { [weak self] in
            DispatchQueue.main.async { [weak self] in self?.handlePressure() }
        })
    }

    private func handlePressure() {
        guard !isTornDown, !view.terminalGpuFailure, pressure?.takeWarning() == true else { return }
        let all = isHiddenOrClosed || !window.isVisible || window.isMiniaturized || !view.canDrawForPressure
        let delivery = entry.memoryWarning(all: all, runtimeObj: runtime, at: view.nowSeconds())
        view.giveBackRenderer(all: all)
        view.flushRest(delivery)
    }

    func windowDidBecomeKey(_ notification: Notification) {
        Spell.refreshUserReplacements()
        // `WindowEvent::Focused`: reduced motion, the contrast theme and Increase Contrast are
        // read again (`window/events.rs`).
        view.rereadSystemAccessibilitySettings()
        view.observeWindowInput(.focused(true))
        view.setDisplayFocused(true)
        entry.setFocused(runtimeObj: runtime, focused: true)
        view.takeMenuFocus()
        view.requestRender()
    }

    func windowDidResignKey(_ notification: Notification) {
        // `WindowEvent::Focused(false)` re-reads them too.
        view.rereadSystemAccessibilitySettings()
        view.observeWindowInput(.focused(false))
        view.setDisplayFocused(false)
        entry.setFocused(runtimeObj: runtime, focused: false)
        view.requestRender()
    }

    func windowDidChangeOcclusionState(_ notification: Notification) {
        view.observeWindowInput(.occluded(WindowCoverWatch.occluded(window)))
        // Covered or uncovered, minimising included (`WindowEvent::Occluded`): the view's driver
        // steps its sight and routes wakes through `covered_step` while it can't draw (#995).
        if WindowCoverWatch.occluded(window) {
            view.coverChanged(occluded: true)
            stepRest(.unseen)
        } else {
            // Uncovered: re-sync the chrome as `window/sight.rs` does, then draw what changed.
            entry.syncWindowChrome(runtimeObj: runtime, window: window)
            if view.coverChanged(occluded: false) != .redraw {
                view.requestRender()
            }
        }
    }

    func windowDidMiniaturize(_ notification: Notification) {
        stepRest(.unseen)
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        view.observeWindowInput(.closeRequested)
        return MacOSWindowLifecycle.shouldClose(sender, user: true)
    }

    func windowWillClose(_ notification: Notification) {
        guard !entry.secondary else { return }
        host?.primaryWillClose(slot: slotIndex)
        entry.handle.markClosed()
        entry.closeAppQueue(reason: nil)
        entry.fireOnWindowReleased()
        // `close.rs` `frame_capture_cancel(WindowClosed)` (`a06ef8f49`, `ed5a47449`).
        entry.cancelCaptures(runtimeObj: runtime, error: .windowClosed)
        RuneStartup.started { try view.finishTrace() }
        view.stopTimer()
        view.cancelPreparedText()
        view.cancelActiveModals()
        rest.cancel()
        view.windowScript = nil
        view.inspection?.finish()
        isTornDown = true
        entry.setNetworkWatch(false, runtimeObj: runtime)
        pressure = nil
        shortcutGuard?.close()
        shortcutGuard = nil
        shortcutBridge?.clear()
        shortcutBridge = nil
        userAttention?.apply(nil, to: window)
        taskbar.close()
        RuneNativeMenuHost.shared.clear(ifOwnedBy: runtime)
        entry.detachNativeMenu(runtime)
        entry.publishWindowVisibility(false)
        entry.handle.unbind()
        entry.handle.unbindExtended()
        host?.handlePrimaryClosed(slot: slotIndex)
    }

    func stepRest(_ event: WindowRestMachine.Event) {
        rest.step(event)
    }
}

@MainActor
private final class RuneHostedMetalView: NSView, @MainActor NSTextInputClient, MacWindowInputView {
    weak var inspector: MacOSInspectionHost?
    var inspection: InspectionWindow?
    var windowScript: MacWindowScript?
    private let entry: NativeHostedWindowEntry
    private let runtime: AnyObject
    private var renderer: MetalRenderer?
    fileprivate private(set) var cpuWindow: MacCPUWindow?
    private var contentLayer: CALayer { layer ?? metalLayer }
    private var gpuLoss: WindowGpuLoss
    private let gpuRecovery = MetalWindowRecovery()
    private var graphics = HiddenWindowGraphics()
    private var drainingFailedGpu = false
    var terminalGpuFailure: Bool { gpuLoss.failed || gpuRecovery.failed }
    private let nativeTrace: NativeWindowTrace?
    private let tracedRuntime: (any NativeTraceRuntime)?
    private lazy var metalLayer = CAMetalLayer()
    private let dotCycleLayers = DotCycleLayers()
    private let nativeViewHost = MacNativeViews()
    private var launchDrawables = MacOSLaunchDrawables()
    private var drawableUsage = MetalDrawableUsage()
    private var hiddenDrawableState: HiddenDrawableState = .full
    private let hiddenRefresh = HiddenFrameRefresh()
    private var configuredDrawable: (UInt32, UInt32)?
    private var targetExtent: WindowDrawableExtent {
        WindowDrawableExtent(view: self, renderer: renderer, current: configuredDrawable)
    }
    fileprivate lazy var launcherReveal: MacLauncher? = {
        guard entry.macosWindow.launcher else { return nil }
        return MacLauncher(redraw: { [weak self] in self?.requestRender() }) { [weak self] reason in
            guard let self, !self.terminalGpuFailure else { return }
            self.entry.reportLauncherFailure(reason)
        }
    }()

    fileprivate func orderWindow(_ order: @escaping @MainActor () -> Void) {
        guard let launcherReveal else {
            RuneMacWindowConfig.rejoinSpaces(window)
            if window?.isVisible == false { displayLinkDriver.showShadow(in: window) }
            order()
            return
        }
        guard !terminalGpuFailure else { return }
        hiddenRefresh.reset()
        applyWindowFrameRequest(at: nowSeconds())
        if window?.isVisible == false { entry.handle.updateVisibility(false) }
        let stale = (runtime as? any HiddenFrameSource)?.launcherFrameStale == true
        launcherReveal.reveal(in: self, extent: targetExtent, stale: stale) { [weak self] in
            guard let self, !self.terminalGpuFailure, self.slot?.isTornDown == false else { return }
            self.entry.coveredRuntime(runtimeObj: self.runtime).setLiveVisible(true, at: self.nowSeconds())
            self.slot?.isHiddenOrClosed = false
            self.entry.publishWindowVisibility(true)
            RuneMacWindowConfig.rejoinSpaces(self.window)
            self.displayLinkDriver.showShadow(in: self.window)
            order()
        }
    }

    private func syncNativeMenus() {
        if window?.isKeyWindow == true {
            entry.syncNativeMenus(
                runtimeObj: runtime,
                appliedRevision: &appliedMenuRevision,
                nowProvider: { [weak self] in self?.nowSeconds() ?? 0.0 },
                onDispatched: { [weak self] in self?.requestRender() }
            )
        }
    }

    private func submittedFrame(width: Int, height: Int) {
        if !didSignalReady, RuneDefaultMacMenus.submittedFirstFrame(in: window) { syncNativeMenus() }
        func ready() {
            guard !didSignalReady else { return }
            didSignalReady = true
            ReadySignal.ready()
            entry.handle.setReady(true)
            runOnReadyOnce()
        }
        guard let launcherReveal else { ready(); return }
        let stale = (runtime as? any HiddenFrameSource)?.launcherFrameStale == true
        launcherReveal.submitted(extent: targetExtent, width: width, height: height, stale: stale, ready: ready)
    }
    private var settledFrame: DesktopRestingFrame?
    private var surfaceRevisions = PresentedSurfaceRevisions()
    private let startTime = CACurrentMediaTime()
    private let timeScale: Double
    private var systemAppearanceWatch: MacSystemAppearanceWatch?
    private var systemSettingsWatch: MacOSSystemObserver?
    private var lastFrameTime: Double = 0
    private lazy var displayLinkDriver: MacOSDisplayLinkDriver = {
        let driver = MacOSDisplayLinkDriver { [weak self] in self?.requestRender() }
        if let traceLog = self.nativeTrace?.presents { driver.presentationLog = traceLog }
        driver.deadlineWoke = { [weak self] in self?.surfaceMeter.noteDeadlineWake() }
        return driver
    }()
    private var textIdleObserver: AppleTextIdleObserver?
    private var materialHost: RuneMaterialHost?
    private var windowBackground = MacWindowBackground.Sync()
    private var trackingAreaRef: NSTrackingArea?
    private var didSignalReady = false
    private var markedFirstIME = false
    private var didRunOnReady = false
    private var zoomPressGuard = MacOSZoomPressGuard()
    private let popupPresenter = MacOSPopupMenuPresenter()
    private let fileDialogPresenter = MacOSFileDialogPresenter()
    private let dragOutCoordinator = MacOSDragOutCoordinator()
    private let nativeDropDestination = MacOSDropDestination()
    private var launchSetup = MacOSWindowSetup()
    private var installedAccessibility: MacOSAccessibilityHost?

    /// A direct AX query can arrive before order-in. Publish the adapter
    /// before registering it since an active reader can call us synchronously.
    private var accessibilityHost: MacOSAccessibilityHost {
        if let installedAccessibility { return installedAccessibility }
        let accessibilityHost = MacOSAccessibilityHost()
        installedAccessibility = accessibilityHost
        accessibilityHost.onReaderDeadlineChanged = { [weak self] in self?.requestRender() }
        accessibilityHost.onActivate = { [weak self] in
            guard let self else { return }
            let readerRuntime = self.entry.coveredRuntime(runtimeObj: self.runtime)
            readerRuntime.setAccessibilityActive(true)
            if readerRuntime.commitCount == 0 || !self.coverDriver.canDraw {
                self.coverDriver.step(readerRuntime, at: self.nowSeconds())
            }
            self.syncAccessibilityTree()
        }
        accessibilityHost.onDeactivate = { [weak self] in
            guard let self else { return }
            self.a11yFollowUp = false
            self.entry.coveredRuntime(runtimeObj: self.runtime).setAccessibilityActive(false)
            self.requestRender()
        }
        if systemSettingsWatch != nil { watchWorkspace(in: accessibilityHost) }
        accessibilityHost.registerApplicationAccessibility()
        return accessibilityHost
    }

    fileprivate func finishWindowSetup(presented: Bool) {
        let work = launchSetup.advance(presented: presented)
        // Commit before menus, IME and ready handlers, even during
        // applicationDidFinishLaunching when isFinishedLaunching is true.
        if work.flush { CATransaction.flush() }
        if work.install {
            _ = accessibilityHost
            registerForDraggedTypes(MacOSDropReader.draggedTypes)
        }
    }
    private let inputContextHost = MacOSInputContextHost()
    override var inputContext: NSTextInputContext? {
        inputContextHost.expose(textInputBridge) { super.inputContext }
    }

    private lazy var textInputBridge = MacOSTextInputBridge { [weak self] imeEvent in
        guard let self, !self.interceptWindowInput(MacWindowEvent.ime(imeEvent)) else { return }
        var dispatched = false
        self.arrived(.keyPress, nil, immediate: imeEvent.dispatchesImmediately) {
            if let target = self.windowInputTarget {
                dispatched = target.dispatchImeEvent(imeEvent, recordReleaseGuard: self.textInputBridge.isTrackingKeyEvent,
                                                     at: self.nowSeconds(), hostArrival: false, replacement: nil)
            } else {
                dispatched = self.entry.dispatchImeEvent(runtimeObj: self.runtime, event: imeEvent, at: self.nowSeconds())
            }
        }
        if dispatched {
            self.requestRender()
        }
    }

    var windowInputTarget: (any MacWindowInputTarget)? { runtime as? any MacWindowInputTarget }

    func windowInputTime() -> Double { nowSeconds() }

    func synchronizeWindowInput(shell: Bool) -> Bool {
        let focused = window?.isKeyWindow ?? false
        entry.syncPointerGrab(runtimeObj: runtime, grab: &pointerGrab, focused: focused)
        windowCursor.sync(runtime, focused: focused, on: self)
        return shell && entry.applyMacShellRequests(runtimeObj: runtime, window: window)
    }

    private let windowPlacementDelivery = WindowPlacementDelivery()

    private let windowCursor = MacWindowCursor()
    private var pointerGrab = WindowPointerGrab()
    /// The accessibility tree must go out again although no commit changed it (#980).
    private var a11yFollowUp = false
    /// The launch's `--reduced-motion`: the system's setting can't turn it off.
    private var forceReducedMotion = false
    fileprivate let windowFrameDriver = MacOSWindowFrameDriver()
    fileprivate let windowEffects = MacWindowEffects()
    private var effectsMoving: Bool { (runtime as? any WindowEffectSource)?.windowEffects.hasWork == true }

    func requestWindowEffect(_ request: WindowHandleRequest) {
        guard let source = runtime as? any WindowEffectSource, let window else { return }
        let now = nowSeconds()
        source.receiveWindowEffect(request, at: now, painting: window.isVisible && !window.isMiniaturized)
        windowEffects.step(runtime, window: window, layer: contentLayer, handle: entry.handle,
                           at: now, canDraw: coverDriver.canDraw)
        if window.isVisible { requestRender() }
    }

    func applyBackdropFromHandle(_ backdrop: WindowBackdrop) {
        guard let window else { return }
        windowEffects.backdropChanged(backdrop, runtime: runtime, window: window, layer: contentLayer)
        requestRender()
    }
    private var resizeAnchor: ResizeAnchor
    private var originWatch: MacOSWindowOriginWatch?
    private var screenDisplayObserver: MacScreenDisplayObserver?
    private var appliedMenuRevision: UInt64 = 0
    private var isWindowResting = true
    private let fnKeyMonitor = FnKeyMonitor()
    private let mediaKeyMonitor = MacMediaKeyMonitor()
    /// Whether the shown window can draw, and what covering it runs (`window/sight.rs`, #995).
    private var coverDriver = CoveredWindowDriver()
    fileprivate var canDrawForPressure: Bool { coverDriver.canDraw }
    private let surfaceMeter: SurfaceMeter
    private let loopActivity: AppleSurfaceLoopObserver
    weak var slot: HostedWindowSlot?

    init(
        frame: NSRect,
        entry: NativeHostedWindowEntry,
        runtime: AnyObject,
        renderer: MetalRenderer?,
        timeScale: Double,
        respectSystemAppearance: Bool,
        nativeTrace: NativeWindowTrace?
    ) {
        self.entry = entry
        self.runtime = runtime
        self.nativeTrace = nativeTrace
        self.resizeAnchor = entry.options.resizeAnchor
        self.tracedRuntime = nativeTrace == nil ? nil : runtime as? any NativeTraceRuntime
        self.surfaceMeter = SurfaceMeter(name: entry.key)
        self.loopActivity = AppleSurfaceLoopObserver(meter: surfaceMeter)
        entry.handle.attachSurfaceMeter(surfaceMeter)
        entry.attachSurfaceMeter(surfaceMeter, runtimeObj: runtime)
        self.renderer = renderer
        self.gpuLoss = entry.makeGpuLossHost(renderer, runtimeObj: runtime)
        self.timeScale = timeScale
        super.init(frame: frame)
        if respectSystemAppearance {
            systemAppearanceWatch = MacSystemAppearanceWatch { [weak self] dark in
                guard let self else { return }
                self.entry.setSystemDark(runtimeObj: self.runtime, dark: dark)
                self.requestRender()
            }
        }
        let rates = entry.displayFrameRates
        displayLinkDriver.setFrameRates(ambient: rates.ambient, unfocused: rates.unfocused, focused: false)
        self.wantsLayer = true
        if let renderer {
            metalLayer.device = renderer.device
            let srgb = entry.surfaceSrgbBlend(runtimeObj: runtime)
            metalLayer.pixelFormat = srgb ? .bgra8Unorm : .bgra8Unorm_srgb
            metalLayer.framebufferOnly = true
            metalLayer.contentsScale = NSScreen.main?.backingScaleFactor ?? 2.0
            self.layer = metalLayer
            MacOSMetalLayerSurface.pinContents(metalLayer, colorSpace: entry.macosWindow.colorSpace,
                wideColor: entry.wideColorSurface, wideColorBlend: srgb ? .srgb : .linear,
                wideColorDepth: entry.surfaceWideColorDepth(runtimeObj: runtime), anchor: resizeAnchor)
            let mode = entry.surfacePresentMode
            MacOSMetalLayerSurface.configurePresent(metalLayer, vsync: mode.vsync, frameLatency: mode.frameLatency)
            launchDrawables.cap(metalLayer)
        } else {
            let cpu = MacCPUWindow.install(in: self, colorSpace: entry.macosWindow.colorSpace, anchor: resizeAnchor)
            cpuWindow = cpu
            entry.prepareCPU(cpu, runtimeObj: runtime)
        }
        if AppKitAccessibilityActivation.assistiveClientActive { _ = accessibilityHost }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var acceptsFirstResponder: Bool { true }
    override var isFlipped: Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let old = trackingAreaRef {
            removeTrackingArea(old)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingAreaRef = area
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        displayLinkDriver.redrawShadow()
        syncGeometryAndRender()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        displayLinkDriver.redrawShadow()
        syncGeometryAndRender()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        systemAppearanceWatch?.refresh()
    }

    func stopTimer() {
        displayLinkDriver.stop()
        if renderer != nil { RuneMaterialHost.syncWindowFrame(moving: false, live: inLiveResize, host: materialHost, layer: metalLayer) }
        if let w = window {
            windowFrameDriver.landFrame(window: w)
        }
    }

    func finishTrace() throws {
        entry.collectPendingInteractions(runtimeObj: runtime)
        try nativeTrace?.finish()
    }

    fileprivate func flushRest(_ delivery: WindowRestDelivery) {
        guard let slot, !slot.isTornDown else { return }
        delivery.flush(
            shell: {
                guard !entry.applyMacShellRequests(runtimeObj: runtime, window: window) else { return }
                applyWindowFrameRequest(at: nowSeconds())
                pumpPlatformActions()
            },
            publish: {
                let live = !slot.isTornDown && !slot.isHiddenOrClosed
                entry.publishWindowVisibility(live && window?.isVisible == true,
                                              minimized: live && window?.isMiniaturized == true)
            },
            ended: { slot.isTornDown || QuitLifecycle.isQuitting || QuitCleanupRegistry.shared.hasPendingQuit },
            frameRequested: { coverDriver.canDraw && displayLinkDriver.isRunning },
            schedule: { scheduleRestWake() }
        )
    }

    private func scheduleRestWake() {
        if window?.isVisible == true || window?.isMiniaturized == true {
            sleepUntilRuntimeWake()
            return
        }
        let deadline = entry.wakeDeadline(runtimeObj: runtime, covered: true)
        guard inspection?.clock.mode != .virtual else { return }
        slot?.rest.scheduleHiddenWake(until: deadline, now: nowSeconds(), timeScale: timeScale) { [weak self] in
            guard let self, slot?.isTornDown == false, window?.isVisible != true,
                  let source = runtime as? any HiddenFrameSource else { return }
            let clock = nowSeconds()
            _ = source.drainHiddenProducer(at: clock, launcher: entry.macosWindow.launcher)
            flushRest(WindowRestDelivery(effect: .giveBackAll, ranHook: true, wake: (source, clock)))
        }
    }

    private func sleepUntilRuntimeWake(afterPacedFrame: Bool = false) {
        guard let window, window.isVisible || window.isMiniaturized, slot?.isTornDown != true else { stopTimer(); return }
        if windowFrameDriver.isMoving {
            if renderer != nil { RuneMaterialHost.syncWindowFrame(moving: false, live: inLiveResize, host: materialHost, layer: metalLayer) }
        }
        windowFrameDriver.landFrame(window: window)
        let deadline = inspection?.clock.mode == .virtual ? nil : entry.wakeDeadline(runtimeObj: runtime, covered: !coverDriver.canDraw)
        displayLinkDriver.sleep(until: deadline, now: nowSeconds(), timeScale: timeScale, afterPacedFrame: afterPacedFrame)
    }

    override func viewWillStartLiveResize() {
        super.viewWillStartLiveResize()
        displayLinkDriver.cancelPreparedFrame()
        windowFrameDriver.userStartedResizing(window: window)
        materialHost?.setLiveResizing(true, mode: MaterialMode.launchMode)
        if renderer != nil { RuneMaterialHost.syncWindowFrame(moving: false, live: true, host: materialHost, layer: metalLayer) }
    }

    override func viewDidEndLiveResize() {
        super.viewDidEndLiveResize()
        // AppKit may lower NSWindow.inLiveResize after notifying the view.
        windowCursor.flush(runtime, on: self)
        DispatchQueue.main.async { [weak self] in
            if let self { self.windowCursor.flush(self.runtime, on: self) }
        }
        materialHost?.setLiveResizing(false, mode: MaterialMode.launchMode)
        if renderer != nil { RuneMaterialHost.syncWindowFrame(moving: windowFrameDriver.isMoving, live: false, host: materialHost, layer: metalLayer) }
    }

    fileprivate func nowSeconds() -> Double {
        let wall = CACurrentMediaTime()
        let elapsed = (wall - startTime) * timeScale
        return inspection?.nativeTime(elapsed, at: wall, scale: timeScale) ?? elapsed
    }

    private var geometryAnnounced = false

    fileprivate func announceCreatedGeometry() {
        guard let window else { return }
        geometryAnnounced = true
        windowPlacementDelivery.resetGeometry()
        entry.syncWindowChrome(runtimeObj: runtime, window: window)
        reportPlacementAndGeometryIfChanged()
    }

    private func reportPlacementAndGeometryIfChanged() {
        guard geometryAnnounced, let window else { return }
        entry.reportWindowPlacement(runtimeObj: runtime, window: window, delivery: windowPlacementDelivery)
    }

    func syncGeometryAndRender() {
        (runtime as? any ImmediateInputRuntime)?.releaseInputHold()
        reportPlacementAndGeometryIfChanged()
        let target = targetExtent
        launcherReveal?.resized(in: self, to: target)
        guard !target.occluded else { return }
        configuredDrawable = target.pixels
        let scale = CGFloat(target.scale)
        let size = target.layerSize
        if let cpuWindow {
            if contentLayer.contentsScale != scale || size.width != CGFloat(cpuWindow.frames.target.width)
                || size.height != CGFloat(cpuWindow.frames.target.height) {
                cpuWindow.frames.forget()
                surfaceMeter.configured()
            }
            contentLayer.contentsScale = scale
            cpuWindow.frames.setScale(Double(scale))
        } else {
            if metalLayer.contentsScale != scale || metalLayer.drawableSize != size {
                displayLinkDriver.cancelPreparedFrame()
                displayLinkDriver.redrawShadow()
                hiddenDrawableState.step(.configured)
                displayLinkDriver.surfaceConfigured()
                if size.width > 0 && size.height > 0 { surfaceMeter.configured() }
            }
            metalLayer.contentsScale = scale
            metalLayer.drawableSize = size
        }
        let newVP = target.logical
        if windowFrameDriver.isMoving || windowFrameDriver.takeJumpIfMatching(viewport: newVP) {
            entry.stepViewport(runtimeObj: runtime, viewport: newVP, pixelScale: Float(scale))
        } else {
            entry.applyViewport(runtimeObj: runtime, viewport: newVP, pixelScale: Float(scale))
        }
        // Resized / ScaleFactorChanged re-sync the chrome (`window/events.rs`).
        if let w = window {
            entry.syncWindowChrome(runtimeObj: runtime, window: w)
        }
        requestRender()
    }

    /// The window's accessibility adapter watches the workspace's display options and reads
    /// reduced motion, the contrast theme and Increase Contrast again when they change (#980).
    func watchSystemDisplayOptions(forceReducedMotion: Bool) {
        self.forceReducedMotion = forceReducedMotion
        systemSettingsWatch = MacOSSystemObserver(watchWorkspace: false) { [weak self] in
            self?.rereadSystemAccessibilitySettings()
            self?.requestRender()
        }
        rereadSystemAccessibilitySettings()
        if let installedAccessibility { watchWorkspace(in: installedAccessibility) }
    }

    private func watchWorkspace(in accessibilityHost: MacOSAccessibilityHost) {
        accessibilityHost.watchDisplayOptions { [weak self] in
            guard let self else { return }
            self.rereadSystemAccessibilitySettings()
            self.requestRender()
        }
    }

    /// Reduced motion (kept on under the launch's `--reduced-motion`), the contrast theme and
    /// Increase Contrast, read again from the system.
    func rereadSystemAccessibilitySettings() {
        entry.readSystemAccessibilitySettings(runtimeObj: runtime, forceReducedMotion: forceReducedMotion)
    }

    func setDisplayFocused(_ focused: Bool) {
        (runtime as? any ImmediateInputRuntime)?.releaseInputHold()
        displayLinkDriver.setWindowFocused(focused)
        if let renderer, renderer.onWindowFocus(focused) {
            entry.publishGpuSnapshots(renderer, runtimeObj: runtime)
        }
        if focused { displayLinkDriver.markUrgent() }
    }

    func takeMenuFocus() {
        // A window without its own items leaves the current application menu in place.
        RuneStandardMenuRouter.setActiveKeyDispatcher { [weak self] in
            { [weak self] event in self?.dispatchMenuEvent(event) ?? false }
        }
        appliedMenuRevision = 0
    }

    private func finishColdTrim(framed: Bool) {
        guard slot?.isTornDown == false, !graphics.released, !terminalGpuFailure,
              let runtime = runtime as? any WindowColdTrimTarget else { return }
        runtime.finishWindowColdTrim(framed: framed) {
            guard let renderer else { cpuWindow?.trimUnused(); return }
            renderer.trimSpareToWarm()
            entry.publishGpuSnapshots(renderer, runtimeObj: self.runtime)
        }
    }

    fileprivate func serviceAppWake() {
        let log = LiveFrameLog.current
        let began = log == nil ? 0 : RuneExecutionContext.uptimeNanoseconds
        defer { log?.wake(start: began) }
        if handleGpuLoss() { return }
        guard entry.hasCompositor, let renderer, let slot else { renderTick(origin: .app); return }
        guard !slot.isTornDown else { return }
        let t = nowSeconds()
        entry.prepareOffscreenInput(runtimeObj: runtime, at: t)
        let requests = entry.applyMacAppUpdates(runtimeObj: runtime, window: window, at: t, shortcuts: slot.shortcutGuard) { request in
            slot.host?.handleRequest(slotIndex: slot.slotIndex, request: request)
        }
        guard !slot.isTornDown else { return }
        var closing = false
        let update = entry.offscreenWake(
            runtimeObj: runtime, renderer: renderer,
            invalidate: {
                settledFrame = nil
                renderer.invalidateDamage()
            },
            shell: {
                closing = entry.applyMacShellRequests(runtimeObj: runtime, window: window)
                if !closing { applyWindowFrameRequest(at: t) }
            }
        )
        guard !closing, !slot.isTornDown else { return }
        defer { finishColdTrim(framed: false) }
        if update == nil, requests.quiet, !entry.windowHasFrameWork(runtimeObj: runtime), !entry.compositorAnimating {
            if entry.applyMacShellRequests(runtimeObj: runtime, window: window) { return }
            applyWindowFrameRequest(at: t)
            pumpPlatformActions()
            sleepUntilRuntimeWake()
            return
        }
        if update?.redraw != false || entry.windowHasFrameWork(runtimeObj: runtime)
            || entry.compositorAnimating || effectsMoving {
            requestRender()
        } else {
            sleepUntilRuntimeWake()
        }
    }

    @_disfavoredOverload
    func requestRender() { requestRender(file: #fileID, line: #line) }

    func requestRender(file: StaticString = #fileID, line: UInt = #line) {
        LiveFrameLog.current?.asked(file: file, line: line)
        renderTick(origin: .redraw)
    }

    private func stopTerminalInput(_ reason: String) {
        displayLinkDriver.stop()
        launcherReveal?.hide()
        entry.stopTerminalInput(runtimeObj: runtime, reason: reason)
        entry.syncPointerGrab(runtimeObj: runtime, grab: &pointerGrab, focused: false)
        textInputBridge.sync(imeText: nil, caretScreenRect: .zero, cancelExisting: true, in: self)
        inputContextHost.sync(false, in: self, bridge: textInputBridge)
        windowCursor.reset(in: self)
    }

    private func dropFailedRenderer() {
        if gpuLoss.failed { stopTerminalInput(gpuLoss.reason ?? "The window's GPU is unavailable") }
        settledFrame = nil
        hiddenRefresh.reset()
        stopTimer()
        guard let renderer else { cpuWindow?.close(); return }
        entry.clearLostGpu(renderer, runtimeObj: runtime)
    }

    private func handleGpuLoss() -> Bool {
        if drainingFailedGpu { return true }
        if gpuLoss.policy == .recover && !gpuRecovery.failed {
            guard let current = renderer, current.gpuTracker.isLost else { return false }
            guard !gpuLoss.terminal.hasLiveTexture else { return true }
            drainingFailedGpu = true
            defer { drainingFailedGpu = false }
            return gpuRecovery.suspend(
                current, window: window, key: entry.key,
                release: {
                    gpuLoss.disconnect()
                    dropFailedRenderer()
                    displayLinkDriver.surfaceConfigured()
                },
                install: { fresh in
                    renderer = fresh
                    LiveMetalSurfaces.attach(fresh, to: self)
                    metalLayer.device = fresh.device
                    slot?.renderer = fresh
                    gpuLoss = entry.makeGpuLossHost(fresh, runtimeObj: runtime)
                    entry.restoreRecoveredGpu(runtimeObj: runtime)
                    surfaceMeter.configured()
                },
                retry: { [weak self] in self?.requestRender() },
                failed: { reason in
                    stopTerminalInput(reason)
                    slot?.isHiddenOrClosed = true
                    entry.noteGpuFailure(reason, initial: false)
                    window?.orderOut(nil)
                }
            )
        }
        guard gpuRecovery.failed || gpuLoss.pollLoss() else { return false }
        drainingFailedGpu = true
        defer { drainingFailedGpu = false }
        if gpuLoss.enterTeardown() { dropFailedRenderer() }
        if let slot, !slot.isTornDown {
            _ = entry.applyMacAppUpdates(runtimeObj: runtime, window: window, at: nowSeconds(), shortcuts: slot.shortcutGuard) { request in
                if LatchedWakeAction.classify(request) != .drop {
                    slot.host?.handleRequest(slotIndex: slot.slotIndex, request: request)
                }
            }
            _ = (runtime as? any HiddenFrameSource)?.pollHidden()
            _ = entry.applyMacShellRequests(runtimeObj: runtime, window: window)
        }
        return true
    }

    private func renderTick(origin: DesktopFrameWake) {
        graphics.beginFrame()
        defer { if graphics.endFrame() { releaseClosedGraphics() } }
        if handleGpuLoss() { return }
        renderer?.releaseTimerIfUnobserved(entry.observesFrameGPU)
        windowCursor.flush(runtime, on: self)
        guard bounds.width > 0 && bounds.height > 0, slot?.isTornDown != true else { return }
        guard nativeTrace?.reachedLimit != true else { return }
        if let window, window.isVisible, coverDriver.canDraw {
            if displayLinkDriver.nativelyOccluded(window) {
                coverChanged(occluded: true)
            } else {
                restoreHiddenDrawable()
            }
        }
        let paced = window?.isVisible == true && coverDriver.canDraw && !inLiveResize
        let fromDisplayTick = origin == .redraw && paced && displayLinkDriver.canCompareTick
        let opportunity = displayLinkDriver.beginFrame(in: self, paced: paced && cpuWindow == nil)
        guard let targetTimestamp = opportunity.target else { return }
        var feedbackReady = false
        defer {
            entry.flushWindowHaptics(runtimeObj: runtime, play: feedbackReady && coverDriver.canDraw && window?.isVisible == true)
            finishColdTrim(framed: true)
        }
        defer { displayLinkDriver.endFrame() }
        let wall = targetTimestamp ?? CACurrentMediaTime()
        let elapsed = max(lastFrameTime, (wall - startTime) * timeScale)
        let t = inspection?.nativeTime(elapsed, at: wall, scale: timeScale, frame: coverDriver.canDraw) ?? elapsed
        windowInputTarget?.flushMacEdr(window, at: t)
        let dt = Float(max(0, t - lastFrameTime))
        lastFrameTime = t
        applyWindowFrameRequest(at: t)
        let movingFrame = windowFrameDriver.isMoving
        if movingFrame {
            if renderer != nil { RuneMaterialHost.syncWindowFrame(moving: true, live: inLiveResize, host: materialHost, layer: metalLayer) }
        }
        var finishingAfterPreparation = false
        func finishWindowMotion() {
            if movingFrame && !windowFrameDriver.isMoving {
                if renderer != nil { RuneMaterialHost.syncWindowFrame(moving: false, live: inLiveResize, host: materialHost, layer: metalLayer) }
            }
        }
        defer { if !finishingAfterPreparation { finishWindowMotion() } }
        if let w = window {
            let scale = Float(MacOSWindowOrigin.backingScale(of: w))
            _ = windowFrameDriver.step(window: w, now: t, scale: scale, resting: isWindowResting) { [weak self] vp, sc in
                guard let self else { return }
                self.entry.stepViewport(runtimeObj: self.runtime, viewport: vp, pixelScale: sc)
            }
        }
        isWindowResting = !(inLiveResize || windowFrameDriver.isMoving || effectsMoving)
        entry.setWindowResting(runtimeObj: runtime, resting: isWindowResting)
        let quietSource = runtime as? any SettledWindowSource
        // A shader compiler wake can change pixels without changing
        // instance bytes or the set of published model values.
        if origin == .app || !canHoldInputFrame || !isWindowResting {
            (runtime as? any ImmediateInputRuntime)?.releaseInputHold()
        }
        if renderer?.takeAsyncPipelineRefresh() == true {
            settledFrame = nil
            (runtime as? any ImmediateInputRuntime)?.releaseInputHold()
        }
        let appWake = QuietAppWake(
            producerOnly: origin == .app && !entry.hasCompositor,
            rested: settledFrame != nil && paced && isWindowResting && !displayLinkDriver.slotBusy,
            clean: origin == .app && quietSource?.quietAppEligible == true)
        let wasShown = window?.isVisible == true || window?.isMiniaturized == true
        var requests = (pollOnly: true, quiet: false, changed: false)
        if let slot {
            requests = entry.applyMacAppUpdates(runtimeObj: runtime, window: window, at: t, shortcuts: slot.shortcutGuard) { request in
                slot.host?.handleRequest(slotIndex: slot.slotIndex, request: request)
            }
            if slot.isTornDown { return }
        }
        if canHoldInputFrame, let delay = (runtime as? any ImmediateInputRuntime)?.inputHoldRemaining(at: RuneExecutionContext.hostUptime) {
            let now = nowSeconds()
            displayLinkDriver.sleep(until: now + delay * timeScale, now: now, timeScale: timeScale)
            return
        }
        let quietTick = fromDisplayTick && targetTimestamp != nil && isWindowResting &&
            !entry.hasCompositor && requests.pollOnly && quietSource?.quietTickEligible == true &&
            nativeTrace == nil && inspection == nil && settledFrame?.comparable == true &&
            materialHost?.requiresSync(mode: .launchMode) != true
        let wake = appWake.admit(displayLinkDriver.isDeadlineTick ? .timer : (quietTick ? .displayTick : origin),
                                  pollOnly: requests.pollOnly, pending: false,
                                  clean: appWake.armed && quietSource?.quietAppEligible == true,
                                  urgent: opportunity == .urgentNow)
        syncNativeMenus()
        let hiddenSource = runtime as? any HiddenFrameSource
        var producer: (work: WakeWork, polled: Bool)?
        if origin == .app, !displayLinkDriver.isDeadlineTick, opportunity != .urgentNow, didSignalReady,
           inspection == nil, nativeTrace == nil, !displayLinkDriver.presumesShown,
           materialHost?.requiresSync(mode: .launchMode) != true, launcherReveal?.preparing != true {
            let facts = WakeFacts(window: window != nil, launcher: entry.macosWindow.launcher,
                                  visible: window?.isVisible == true || window?.isMiniaturized == true,
                                  wasShown: wasShown, changed: requests.changed ||
                                    hiddenSource?.launcherFrameStale == true || hiddenSource?.hiddenFrameUrgent == true,
                                  quiet: requests.quiet, covered: !coverDriver.canDraw)
            producer = WakeWork.forProducer(facts, source: hiddenSource, at: t) { false }
            if producer?.work == .nothing {
                if entry.applyMacShellRequests(runtimeObj: runtime, window: window) { return }
                applyWindowFrameRequest(at: t)
                pumpPlatformActions()
                sleepUntilRuntimeWake()
                return
            }
        }
        let hiddenLauncher = entry.macosWindow.launcher && window?.isVisible == false && window?.isMiniaturized == false
        if !hiddenRefresh.admit(hidden: hiddenLauncher,
                                urgent: !didSignalReady || hiddenSource?.hiddenFrameUrgent == true || launcherReveal?.preparing == true,
                                wake: { [weak self] in self?.requestRender() }) {
            if producer?.polled != true { _ = hiddenSource?.pollHidden() }
            if entry.applyMacShellRequests(runtimeObj: runtime, window: window) { return }
            applyWindowFrameRequest(at: t)
            pumpPlatformActions()
            stopTimer()
            return
        }
        if producer?.work == .coveredFrame || (!coverDriver.canDraw && !hiddenLauncher) {
            surfaceMeter.setPacing(.idle)
            surfaceMeter.skipped()
            coveredTick(at: t)
            return
        }
        if graphics.released {
            guard window?.isVisible == true else { coveredTick(at: t); return }
            guard reopenGraphics() else { return }
        }
        var closedDuringPoll = false
        if quietSource?.pollWindowWake(
            at: t, wake: wake, blocked: !paced || inspection != nil || nativeTrace != nil ||
                displayLinkDriver.presumesShown || materialHost?.requiresSync(mode: .launchMode) == true,
            resting: settledFrame != nil && isWindowResting && !displayLinkDriver.slotBusy && opportunity != .urgentNow,
            compositorAnimating: { entry.compositorAnimating },
            flushShell: {
                closedDuringPoll = entry.applyMacShellRequests(runtimeObj: runtime, window: window)
                return !closedDuringPoll && window?.isVisible == true && coverDriver.canDraw
            }
        ) == false {
            if closedDuringPoll || entry.applyMacShellRequests(runtimeObj: runtime, window: window) { return }
            applyWindowFrameRequest(at: t)
            pumpPlatformActions()
            sleepUntilRuntimeWake()
            return
        }
        let commitsBefore = entry.viewCommitCount(runtimeObj: runtime)
        let materialMode = MaterialMode.launchMode
        let nativeMaterials = window?.isOpaque == false && materialMode != .fallback
        let started = CACurrentMediaTime()
        if let tracedRuntime { nativeTrace?.begin(tracedRuntime, now: started, refreshHz: displayLinkDriver.refreshHz) }
        guard let renderer else {
            guard let cpuWindow else { return }
            let timing = entry.beginRedraw(runtimeObj: runtime)
            timing?.latchInput()
            let result = entry.drawCPU(
                cpuWindow, runtimeObj: runtime, in: self, nativeViews: nativeViewHost,
                materialHost: { RuneMaterialHost.forCPU(&self.materialHost, active: $0, in: self) },
                at: t, started: started, force: !didSignalReady || windowFrameDriver.isMoving || launcherReveal?.preparing == true || inspection != nil || nativeTrace != nil ||
                    entry.hasPendingFrameCaptures(runtimeObj: runtime), timing: timing
            ) {
                windowBackground.update(window, runtime: runtime, transparent: entry.options.transparent,
                                        colorSpace: entry.macosWindow.colorSpace, wideColor: entry.wideColorSurface)
                if entry.takeTitlebarChanged(runtimeObj: runtime), let w = window {
                    entry.syncWindowChrome(runtimeObj: runtime, window: w)
                    DispatchQueue.main.async { [weak self] in self?.requestRender() }
                }
                if entry.applyMacShellRequests(runtimeObj: runtime, window: window) { return true }
                applyWindowFrameRequest(at: t)
                return false
            }
            let frozen = inspection?.clock.mode == .virtual
            func needsNextCPUFrame() -> Bool {
                !frozen && (entry.windowHasFrameWork(runtimeObj: runtime) || nativeTrace?.keepsDrawing == true ||
                    (timeScale > 0 && (entry.isAnimating(runtimeObj: runtime) || windowFrameDriver.isMoving || effectsMoving)))
            }
            surfaceMeter.redraw(paced: inLiveResize || displayLinkDriver.isDeadlineTick)
            var retry = false
            let accessibilityOutcome: FrameOutcome
            switch result {
            case .closed: return
            case .blocked:
                accessibilityOutcome = .skipped
                surfaceMeter.skipped()
                retry = true
            case .unchanged:
                accessibilityOutcome = .unchanged
                feedbackReady = !hiddenLauncher
                surfaceMeter.skipped()
            case .submitted(let submitted):
                accessibilityOutcome = .drawn
                finishWindowSetup(presented: true)
                feedbackReady = !hiddenLauncher
                hiddenRefresh.submitted(hidden: hiddenLauncher)
                if let tracedRuntime {
                    nativeTrace?.submitted(tracedRuntime, at: submitted, started: started, target: nil, sequence: nil,
                                           continuous: needsNextCPUFrame(), hz: 1 / MacCPUWindow.frameInterval(in: self))
                }
                if !hiddenLauncher {
                    _ = surfaceMeter.presented()
                    slot?.stepRest(.drew(now: ProcessInfo.processInfo.systemUptime, lowMemory: MemoryPressureWatch.shared.lowMemory))
                }
                windowScript?.drewFrame()
                if !hiddenLauncher { LaunchMarks.framePresented() }
                inspector?.presented(inspection)
                if textIdleObserver == nil { textIdleObserver = entry.makeTextIdleObserver(runtimeObj: runtime) }
                submittedFrame(width: cpuWindow.frames.target.width, height: cpuWindow.frames.target.height)
                if nativeTrace?.reachedLimit == true {
                    stopTimer()
                    DispatchQueue.main.async {
                        RuneStartup.started { try self.nativeTrace?.finish() }
                        NSApplication.shared.terminate(nil)
                    }
                    return
                }
            }
            slot?.host?.drainOpenedWindows()
            pumpPlatformActions()
            syncPlatformBridges(treeCommitted: entry.viewCommitCount(runtimeObj: runtime) != commitsBefore, outcome: accessibilityOutcome)
            let pacing = MacCPUPacing.next(hidden: hiddenLauncher, idle: !retry && !needsNextCPUFrame(),
                                           traceFrames: nativeTrace?.keepsDrawing == true)
            if pacing == .backoff {
                displayLinkDriver.sleep(until: MacCPUWindow.frameInterval(in: self), now: 0, timeScale: 1)
                surfaceMeter.setPacing(.unpaced)
            } else {
                if hiddenLauncher && window?.isVisible != true { stopTimer() } else { sleepUntilRuntimeWake() }
                surfaceMeter.setPacing(.idle)
            }
            entry.surfaceStatsReceiver?(surfaceMeter.currentStats())
            return
        }
        renderer.matchWindowLayers(wide: entry.wideColorSurface)
        let dotRuntime = runtime as? any NativeDotCycleRuntime
        dotRuntime?.nativeDotCycles = inspection == nil && nativeTrace == nil && !entry.compositorDrawsOwnContent
            && materialMode != .unsynced
        let timing = entry.beginRedraw(runtimeObj: runtime)
        timing?.latchInput()
        let shapeRuntime = runtime as? any QuietShapeRuntime
        let holdShapes = (displayLinkDriver.isDeadlineTick || quietTick) && settledFrame?.comparable == true &&
            shapeRuntime?.canHoldPassiveShapes == true
        var renderFrame = FrameStageEmitter.withStage(.runtime) {
            let gate = LoopGate(hidden: window?.isVisible != true, liveResize: inLiveResize,
                                tracing: nativeTrace != nil || inspection != nil, frameMoving: windowFrameDriver.isMoving,
                                compositorAnimating: entry.compositorAnimating,
                                nativeBlocking: displayLinkDriver.presumesShown ||
                                    materialHost?.requiresSync(mode: materialMode) == true)
            func build() -> RenderFrame {
                entry.renderFrame(runtimeObj: runtime, renderer: renderer, at: t, nativeMaterials: nativeMaterials,
                                  gate: gate, refreshHz: displayLinkDriver.refreshHz, hasAlpha: !metalLayer.isOpaque)
            }
            if holdShapes, let shapeRuntime { return shapeRuntime.holdPassiveShapes(build) }
            return build()
        }
        dotRuntime?.nativeDotCycles = false
        windowBackground.update(window, runtime: runtime, transparent: entry.options.transparent,
                                colorSpace: entry.macosWindow.colorSpace, wideColor: entry.wideColorSurface,
                                nativeMaterials: nativeMaterials && !renderFrame.materials.isEmpty)
        var dotDraws = dotRuntime?.hostDotCycles ?? []
        if !metalLayer.isOpaque { renderFrame.clearColor = .zero }
        let blendReady = displayLinkDriver.applyBlend(
            metalLayer, srgbBlend: renderFrame.srgbBlend, wideColor: entry.wideColorSurface, meter: surfaceMeter,
            depth: entry.surfaceWideColorDepth(runtimeObj: runtime))
        // A new `Cx::set_titlebar` / `Cx::titlebar_height` moves the traffic lights and the band
        // (`window/lifecycle.rs` `take_titlebar_changed`); changed insets re-run the view next.
        if entry.takeTitlebarChanged(runtimeObj: runtime), let w = window {
            entry.syncWindowChrome(runtimeObj: runtime, window: w)
            DispatchQueue.main.async { [weak self] in self?.requestRender() }
        }
        if entry.applyMacShellRequests(runtimeObj: runtime, window: window) { return }
        applyWindowFrameRequest(at: t)
        func needsFrame() -> Bool {
            entry.windowHasFrameWork(runtimeObj: runtime) || nativeTrace?.keepsDrawing == true ||
                (timeScale > 0 && (entry.isAnimating(runtimeObj: runtime) || entry.compositorAnimating || windowFrameDriver.isMoving || effectsMoving))
        }
        let frozen = inspection?.clock.mode == .virtual
        let needsNext = !frozen && needsFrame()
        let wakeAt = needsNext || frozen ? nil : entry.wakeDeadline(runtimeObj: runtime, covered: false)
        let timerWantsFrame = paced && timeScale > 0 && WindowPacingConstants.timerWantsFrame(
            wakeDue: wakeAt,
            nextFrame: t + timeScale / displayLinkDriver.refreshHz,
            timeScale: timeScale
        )
        let isAnimating = needsNext || timerWantsFrame
        _ = AppIconRegistry.settle(isLaunching: false)
        let materialsResting = materialHost?.canRest(draws: renderFrame.materials, scale: metalLayer.contentsScale,
                                                     mode: materialMode)
            ?? (!nativeMaterials || renderFrame.materials.isEmpty)
        let canRest = nativeViewHost.matches(runtime as? any NativeViewWindowSource, in: self, scale: Float(metalLayer.contentsScale))
            && dotCycleLayers.matches(dotDraws, in: metalLayer, color: .init(colorSpace: entry.macosWindow.colorSpace, wideColor: entry.wideColorSurface)) && inspection?.redraw != true
            && !isAnimating && paced && materialsResting && nativeTrace == nil
            && !entry.compositorAnimating
            && !entry.hasPendingFrameCaptures(runtimeObj: runtime) && !entry.hasRetainedHostDraw(runtimeObj: runtime)
        let surfaceIdentity = PresentedSurface(
            swap: surfaceMeter.totalsSnapshot().configures, hasAlpha: !metalLayer.isOpaque,
            corners: Float(metalLayer.cornerRadius), format: UInt64(metalLayer.pixelFormat.rawValue),
            alphaMode: metalLayer.isOpaque ? .opaque : .premultiplied)
        var restingFrame = canRest ? quietSource?.snapshotForRest(renderFrame, surface: surfaceIdentity, composed: entry.hasCompositor) : nil
        surfaceMeter.redraw(paced: targetTimestamp != nil || displayLinkDriver.isDeadlineTick)
        let quietStepped = wake != .redraw && !displayLinkDriver.presumesShown &&
            settledFrame != nil && surfaceIdentity.swap != 0 &&
            nativeTrace == nil && inspection == nil && !entry.hasRetainedHostDraw(runtimeObj: runtime)
        if blendReady, quietStepped, let restingFrame, restingFrame.unchanged(since: settledFrame),
           quietSource?.canReuseWindowFrame(renderFrame, wake: wake) == true {
            restingFrame.restoreUnchangedUpload(since: settledFrame)
            feedbackReady = !hiddenLauncher
            timing?.unchanged(presentsAt: targetTimestamp)
            timing?.end()
            slot?.host?.drainOpenedWindows()
            pumpPlatformActions(frame: renderFrame)
            syncPlatformBridges(treeCommitted: entry.viewCommitCount(runtimeObj: runtime) != commitsBefore, outcome: .unchanged)
            if wake == .displayTick { displayLinkDriver.unclaimPacing() }
            sleepUntilRuntimeWake(afterPacedFrame: wake == .displayTick)
            surfaceMeter.setPacing(displayLinkDriver.pacing)
            return
        }
        settledFrame = nil
        if holdShapes, let promoted = shapeRuntime?.promotePassiveShapes(renderer) {
            renderFrame = promoted
            if !metalLayer.isOpaque { renderFrame.clearColor = .zero }
            if canRest { restingFrame = quietSource?.snapshotForRest(renderFrame, surface: surfaceIdentity, composed: entry.hasCompositor) }
        }
        var committed = entry.viewCommitCount(runtimeObj: runtime) != commitsBefore
        var liveLatch = PostAcquireLive()
        let preAcquireStep = max(0, CACurrentMediaTime() - started)
        finishingAfterPreparation = true
        timing?.suspend()
        displayLinkDriver.finishPreparation(onCancel: {
            self.entry.abortRetainedHostDraw(runtimeObj: self.runtime)
            timing?.skipped(.surface)
            timing?.end()
            finishWindowMotion()
        }) { [self] in
            timing?.resume()
            defer { entry.abortRetainedHostDraw(runtimeObj: runtime) }
            defer { timing?.end() }
            defer { finishWindowMotion() }
            guard slot?.isTornDown != true, !paced || (window?.isVisible == true && coverDriver.canDraw) else {
                timing?.skipped(.covered)
                return
            }
            guard bounds.width > 0, bounds.height > 0,
                  metalLayer.drawableSize.width > 0, metalLayer.drawableSize.height > 0 else {
                _ = surfaceMeter.skipped()
                timing?.skipped(.covered)
                return
            }
            var transactional = false
            let inheritedTransaction = RuneMaterialHost.prepareForDrawable(
                host: &materialHost, draws: renderFrame.materials, in: self, layer: metalLayer,
                scale: metalLayer.contentsScale, mode: materialMode,
                limit: quietSource?.maxNativeMaterials ?? MAX_NATIVE_MATERIALS,
                moving: movingFrame, launch: launchSetup.awaitsPresentation || displayLinkDriver.presumesShown)
            defer {
                RuneMaterialHost.finishDrawable(host: materialHost, layer: metalLayer,
                                                mode: materialMode, inherited: inheritedTransaction)
            }
            let (acquisition, missed, acquiredAt) = displayLinkDriver.acquirePreparedDrawable(
                from: metalLayer, target: targetTimestamp, urgent: opportunity == .urgentNow,
                wideColor: entry.wideColorSurface, blendReady: blendReady, meter: surfaceMeter,
                depth: { entry.surfaceWideColorDepth(runtimeObj: runtime) },
                usage: &drawableUsage, loss: gpuLoss, frame: { renderFrame },
                demand: { entry.drawableReadDemand(runtimeObj: runtime) }, refresh: {
                    guard quietStepped else { return false }
                    liveLatch.acquired()
                    if let refreshed = liveLatch.latch(quietStepped: true, refresh: {
                        dotRuntime?.nativeDotCycles = materialMode != .unsynced && !entry.compositorDrawsOwnContent
                        defer { dotRuntime?.nativeDotCycles = false }
                        return shapeRuntime?.latchPostAcquireLive(renderer)
                    }) {
                        renderFrame = refreshed
                        if !metalLayer.isOpaque { renderFrame.clearColor = .zero }
                        dotDraws = dotRuntime?.hostDotCycles ?? []
                        committed = entry.viewCommitCount(runtimeObj: runtime) != commitsBefore
                        restingFrame = nil
                        return true
                    }
                    return false
                }, discardLostRenderer: { dropFailedRenderer() })
            let acquiredDrawable = acquisition?.drawable
            defer {
                if acquiredDrawable != nil, gpuLoss.textureReleased() { dropFailedRenderer() }
            }
            let encodeStart = CACurrentMediaTime()
            let updateTiming = WindowDrawTiming(postAcquire: acquiredAt, syncAt: encodeStart,
                                                quietStep: preAcquireStep)
            surfaceRevisions.capture(renderFrame.surfaces)
            let updateMs = updateTiming.updateMs
            let submitted = acquiredDrawable.flatMap { drawable in
                return RuneMaterialHost.present(host: &materialHost, draws: renderFrame.materials, in: self, layer: metalLayer,
                                         scale: metalLayer.contentsScale, mode: materialMode) { synced in
                    nativeViewHost.present(runtime as? any NativeViewWindowSource, in: self, layer: metalLayer,
                                           synchronized: synced) { withViews in
                        dotCycleLayers.present(dotDraws, in: metalLayer, at: t, synchronized: withViews,
                                               color: .init(colorSpace: entry.macosWindow.colorSpace, wideColor: entry.wideColorSurface)) { synchronized in
                            transactional = synchronized
                            return entry.present(renderFrame, drawable: drawable, renderer: renderer, runtimeObj: runtime,
                                          dt: dt, started: updateTiming.started, updateMs: updateMs, synchronized: synchronized,
                                          committed: committed,
                                          target: targetTimestamp, refreshHz: displayLinkDriver.refreshHz, timing: timing,
                                          presentationLog: displayLinkDriver.presentationLogForSubmission,
                                          waitForGPU: launcherReveal?.waitsForGPU == true ||
                                              (!didSignalReady && MacLauncher.forceGPUWait))
                        }
                    }
                }
            }
            if let submitted {
                finishWindowSetup(presented: true)
                feedbackReady = !hiddenLauncher
                hiddenRefresh.submitted(hidden: hiddenLauncher)
                gpuRecovery.presented()
                let newerSurface = surfaceRevisions.advanced(renderFrame.surfaces)
                if newerSurface { requestRender() }
                settledFrame = newerSurface || self.renderer?.asyncPipelinesPending == true ? nil
                    : restingFrame?.submitted(quietSource, compositorAnimating: entry.compositorAnimating)
                if settledFrame != nil && !entry.wheelGestureActive(runtimeObj: runtime) {
                    renderer.trimUnusedSurfaces()
                }
                let sequence = displayLinkDriver.presentationLog.acquired()
                if let tracedRuntime {
                    nativeTrace?.submitted(tracedRuntime, at: submitted, started: started, target: targetTimestamp,
                                           sequence: sequence, continuous: isAnimating)
                }
                surfaceMeter.presented()
                windowScript?.drewFrame()
                if !hiddenLauncher { LaunchMarks.framePresented() }
                inspector?.presented(inspection)
                displayLinkDriver.submitted(at: submitted, sequence: sequence, target: targetTimestamp,
                                            cpuWork: updateMs / 1000 + max(0, submitted - encodeStart),
                                            transactional: transactional)
                drawableUsage.presented()
                launchDrawables.submitted(to: metalLayer, visible: window?.isVisible == true, idle: !isAnimating, at: submitted)
                if textIdleObserver == nil { textIdleObserver = entry.makeTextIdleObserver(runtimeObj: runtime) }
                slot?.stepRest(.drew(now: ProcessInfo.processInfo.systemUptime, lowMemory: MemoryPressureWatch.shared.lowMemory))
                submittedFrame(width: renderFrame.width, height: renderFrame.height)
                if nativeTrace?.reachedLimit == true {
                    stopTimer()
                    DispatchQueue.main.async {
                        RuneStartup.started { try self.finishTrace() }
                        NSApplication.shared.terminate(nil)
                    }
                    return
                }
            } else {
                acquisition?.lease.release()
                settledFrame = nil
                if let missed {
                    recordSurfaceMiss(missed, meter: surfaceMeter, skipOccludedFailure: true,
                                      timeout: displayLinkDriver.slotBusy ? .slotBusy : .nextDrawableNil)
                    timing?.missed(missed.surfaceMissed)
                }
            }
            slot?.host?.drainOpenedWindows()
            pumpPlatformActions(frame: renderFrame)
            syncPlatformBridges(treeCommitted: entry.viewCommitCount(runtimeObj: runtime) != commitsBefore,
                                outcome: submitted != nil ? .drawn : .skipped)


            if hiddenLauncher && window?.isVisible != true && submitted != nil {
                stopTimer()
            } else if !frozen && (isAnimating || submitted == nil || needsFrame()) {
                displayLinkDriver.start(in: self)
            } else {
                sleepUntilRuntimeWake(afterPacedFrame: paced && coverDriver.canDraw && submitted != nil)
            }
            surfaceMeter.setPacing(displayLinkDriver.pacing)
            entry.surfaceStatsReceiver?(surfaceMeter.currentStats())
        }
    }

    func didHideWindowNow() {
        displayLinkDriver.hideShadow()
        windowEffects.didHide(window)
        windowCursor.reset(in: self)
        launcherReveal?.hide()
        if entry.macosWindow.launcher { entry.coveredRuntime(runtimeObj: runtime).setLiveVisible(false, at: nowSeconds()) }
        hiddenRefresh.reset()
        displayLinkDriver.coverAnswered(visible: false)
        if entry.releasesGpuWhenClosed && !entry.macosWindow.launcher {
            releaseClosedGraphics()
        } else {
            if !entry.macosWindow.launcher && !ImageResidency.gpuBudgetActive() {
                entry.dropImages(runtimeObj: runtime)
            }
            shrinkHiddenDrawable()
        }
    }

    private func releaseClosedGraphics() {
        guard slot?.isTornDown != true, !gpuLoss.failed, graphics.hide() else { return }
        settledFrame = nil
        entry.fireOnWindowReleased()
        gpuLoss.disconnect()
        cpuWindow?.giveBack(all: true)
        entry.releaseHiddenGpu(renderer, runtimeObj: runtime)
        if renderer != nil {
            MacOSMetalLayerSurface.shrinkForHide(layer: metalLayer, state: &hiddenDrawableState)
            LiveMetalSurfaces.attach(nil, to: self)
            slot?.renderer = nil
            renderer = nil
            metalLayer.device = nil
        }
    }

    private func reopenGraphics() -> Bool {
        guard graphics.released else { return true }
        if let cpuWindow {
            entry.prepareCPU(cpuWindow, runtimeObj: runtime)
            graphics.show()
            entry.fireOnCreated()
            announceCreatedGeometry()
            return true
        }
        return !gpuRecovery.reopen(window: window, key: entry.key, externalGpu: entry.externalGpu, install: { fresh in
            renderer = fresh
            LiveMetalSurfaces.attach(fresh, to: self)
            metalLayer.device = fresh.device
            slot?.renderer = fresh
            gpuLoss = entry.makeGpuLossHost(fresh, runtimeObj: runtime)
            entry.restoreRecoveredGpu(runtimeObj: runtime)
            graphics.show()
            restoreHiddenDrawable()
            entry.fireOnCreated()
            announceCreatedGeometry()
        }, retry: { [weak self] in self?.requestRender() }, failed: { reason in
            stopTerminalInput(reason)
            slot?.isHiddenOrClosed = true
            entry.noteGpuFailure(reason, initial: false)
            window?.orderOut(nil)
        })
    }

    private func shrinkHiddenDrawable() {
        settledFrame = nil
        guard HiddenDrawableState.shouldShrinkWindow(launcher: entry.macosWindow.launcher,
                                                    releaseGpu: false) else { return }
        if let cpuWindow { cpuWindow.frames.forget(); return }
        MacOSMetalLayerSurface.shrinkForHide(layer: metalLayer, state: &hiddenDrawableState)
    }

    private func restoreHiddenDrawable() {
        guard !graphics.released, cpuWindow == nil, hiddenDrawableState == .shrunk else { return }
        let target = targetExtent
        guard !target.occluded else { return }
        let size = target.layerSize
        if MacOSMetalLayerSurface.restoreOnWake(layer: metalLayer, state: &hiddenDrawableState, size: size) {
            configuredDrawable = target.pixels
            displayLinkDriver.surfaceConfigured()
            surfaceMeter.configured()
        }
    }

    /// The window was covered, uncovered, minimised or restored (`Host::set_cover`). Returns what
    /// the driver asks of the host; the slot rests a covered window (`rest_step(Unseen)`).
    @discardableResult
    func coverChanged(occluded: Bool) -> CoveredWindowDriver.Outcome {
        (runtime as? any ImmediateInputRuntime)?.releaseInputHold()
        displayLinkDriver.coverAnswered(visible: window?.isVisible == true)
        settledFrame = nil
        if !occluded { restoreHiddenDrawable() }
        if occluded, let window {
            windowEffects.occlude(runtime, window: window, layer: contentLayer, handle: entry.handle, at: nowSeconds())
        }
        let launchRedraw = !occluded && displayLinkDriver.launchUncovered()
        let outcome = coverDriver.setOccluded(occluded, runtime: entry.coveredRuntime(runtimeObj: runtime), at: nowSeconds())
        switch outcome {
        case .rest:
            surfaceMeter.setPacing(.idle)
            shrinkHiddenDrawable()
            sleepUntilRuntimeWake()
        case .redraw:
            requestRender()
        case .none:
            if launchRedraw { requestRender() }
        }
        return outcome
    }

    /// A wake, due timer or redraw for a shown window that can't draw (`covered_step`): `poll`,
    /// due timers and queued input run, and while an assistive client reads the window what
    /// changed builds at once for it (`Runtime::covered_wake`); nothing draws or moves.
    private func coveredTick(at t: Double) {
        stopTimer()
        let committed = coverDriver.step(entry.coveredRuntime(runtimeObj: runtime), at: t)
        // `on_ready` starts an app's live work, so it can't wait on a drawable: the first frame
        // skipped for being off screen runs it; the window isn't ready until it draws
        // (`FirstFrame::skipped`).
        runOnReadyOnce()
        // What the step asked of the shell goes out now (`self.shell(event_loop)`).
        if entry.applyMacShellRequests(runtimeObj: runtime, window: window) { return }
        slot?.host?.drainOpenedWindows()
        pumpPlatformActions()
        applyWindowFrameRequest(at: t)
        syncPlatformBridges(treeCommitted: committed)
        sleepUntilRuntimeWake()
    }

    /// `App::on_ready`, once per window: at its first drawn frame or first covered one.
    private func runOnReadyOnce() {
        guard !didRunOnReady else { return }
        finishWindowSetup(presented: false)
        didRunOnReady = true
        entry.fireOnReady()
    }

    func cancelPreparedText() {
        windowCursor.reset(in: self)
        textIdleObserver = nil
        entry.cancelPreparedText(runtimeObj: runtime)
    }

    func updateResizeAnchor(_ anchor: ResizeAnchor) {
        resizeAnchor = anchor
        (runtime as? any WindowFrameRuntime)?.setFitResizeAnchor(anchor)
        if let cpuWindow { cpuWindow.frames.setAnchor(anchor); return }
        MacOSMetalLayerSurface.pinContents(metalLayer, colorSpace: entry.macosWindow.colorSpace,
            wideColor: entry.wideColorSurface,
            wideColorBlend: entry.surfaceSrgbBlend(runtimeObj: runtime) ? .srgb : .linear,
            wideColorDepth: entry.surfaceWideColorDepth(runtimeObj: runtime), anchor: anchor)
    }

    func updateWindowLimits(_ limits: WindowSizeLimits) {
        if let window { windowFrameDriver.setLimits(limits, window: window) }
    }

    func setOuterFrame(_ position: (Double, Double), size: (Float, Float)) {
        guard let window else { return }
        (runtime as? any WindowFrameRuntime)?.cancelFirstFitCentering()
        _ = entry.takeWindowFrameRequest(runtimeObj: runtime)
        windowFrameDriver.supersedeFrameMove(window: window)
        RuneMacWindowConfig.setOuterFrame(position, size: size, on: window)
        reportPlacementAndGeometryIfChanged()
        requestRender()
    }

    func zoomWindow() {
        guard let window, RuneMacWindowConfig.zoom(window, beforeZoom: {
            windowFrameDriver.supersedeFrameMove(window: window)
        }) else { return }
        entry.syncWindowChrome(runtimeObj: runtime, window: window)
        reportPlacementAndGeometryIfChanged()
        requestRender()
    }

    func requestWindowFrame(_ request: WindowFrameRequest) {
        entry.queueWindowHandleFrame(request, runtimeObj: runtime)
        if window?.isVisible == true && window?.isMiniaturized == false && coverDriver.canDraw {
            requestRender()
        } else {
            applyWindowFrameRequest(at: nowSeconds())
        }
    }

    /// A transaction or WindowHandle frame request goes to the window (`window/stepping.rs`).
    private func applyWindowFrameRequest(at t: Double) {
        guard let w = window else { return }
        windowEffects.step(runtime, window: w, layer: contentLayer, handle: entry.handle,
                           at: t, canDraw: coverDriver.canDraw)
        windowFrameDriver.syncOptions(window: w, from: runtime, anchor: updateResizeAnchor)
        guard let frameReq = entry.takeWindowFrameRequest(runtimeObj: runtime), frameReq.hasFrameChange else { return }
        let scale = Float(MacOSWindowOrigin.backingScale(of: w))
        let (minSize, maxSize) = windowFrameDriver.limits?.asTuple ?? entry.options.sizeLimits(appMin: entry.hostMinSize)
        windowFrameDriver.applyRequest(
            frameReq,
            window: w,
            now: t,
            minSize: minSize,
            maxSize: maxSize,
            scale: scale,
            painting: w.isVisible && !w.isMiniaturized && coverDriver.canDraw,
            anchor: resizeAnchor
        ) { [weak self] vp, sc in
            guard let self else { return }
            self.entry.stepViewport(runtimeObj: self.runtime, viewport: vp, pixelScale: sc)
        }
    }

    private func syncPlatformBridges(treeCommitted: Bool, outcome: FrameOutcome? = nil) {
        let focused = window?.isKeyWindow ?? true
        let imeAllowed = entry.hasImeTarget(runtimeObj: runtime) && !entry.hasSecureFocus(runtimeObj: runtime) && focused
        let cancelIme = entry.consumeImeReset(runtimeObj: runtime)
        let caretRect = MacOSHostViewHelper.caretScreenRect(
            caret: entry.focusedCaretRect(runtimeObj: runtime),
            in: self
        )
        textInputBridge.sync(
            imeText: imeAllowed ? entry.focusedImeSnapshot(runtimeObj: runtime) : nil,
            caretScreenRect: caretRect,
            cancelExisting: cancelIme,
            in: self
        )
        inputContextHost.sync(imeAllowed, in: self, bridge: textInputBridge, caretRect: caretRect)
        if didSignalReady && !markedFirstIME {
            markedFirstIME = true
            LaunchMarks.mark("frame.first.ime")
        }

        entry.syncPointerGrab(runtimeObj: runtime, grab: &pointerGrab, focused: focused)
        windowCursor.sync(runtime, focused: focused, on: self, includeHelp: true)
        if installedAccessibility?.isActivated == true {
            syncAccessibilityTree(force: treeCommitted || a11yFollowUp, outcome: outcome)
        }
    }

    private lazy var accessibilityCallbacks = MacOSAccessibilityCallbacks(onSelectText: { [weak self] id, range in
            MacOSHostViewHelper.dispatchAccessibilityRequest { [weak self] in
                guard let self else { return }
                if self.entry.selectAccessibilityText(runtimeObj: self.runtime, id: id, range: range, at: self.nowSeconds()) { self.requestRender() }
            }
        }, onSetValue: { [weak self] id, value in
            MacOSHostViewHelper.dispatchAccessibilitySetValue(id, value: value) { id, value in
                guard let self else { return }
                if self.entry.performAccessibilitySetValue(
                    runtimeObj: self.runtime,
                    id: id,
                    value: value,
                    at: self.nowSeconds()
                ) {
                    self.requestRender()
                }
            }
        }, onAction: { [weak self] id, action in
            MacOSHostViewHelper.dispatchAccessibilityAction(id, action: action) { id, action in
                guard let self else { return }
                if self.entry.performAccessibilityAction(
                    runtimeObj: self.runtime,
                    id: id,
                    action: action,
                    at: self.nowSeconds()
                ) {
                    self.requestRender()
                }
            }
        })

    private func syncAccessibilityTree(force: Bool = true, outcome: FrameOutcome? = nil) {
        let owed = a11yFollowUp
        a11yFollowUp = false
        let held = entry.synchronizeAccessibility(
            runtimeObj: runtime, host: accessibilityHost, view: self, force: force, callbacks: accessibilityCallbacks,
            outcome: outcome, windowMoving: windowFrameDriver.isMoving, owed: owed)
        if held { scheduleAccessibilityFollowUp() }
    }

    /// Recent announcer words held on activation: the runtime stays dirty and the tree
    /// goes out again on the next frame (`a11y_update`'s `self.dirty = true`).
    private func scheduleAccessibilityFollowUp() {
        a11yFollowUp = true
        entry.markAccessibilityDirty(runtimeObj: runtime)
        DispatchQueue.main.async { [weak self] in self?.requestRender() }
    }

    private func localPoint(for event: NSEvent) -> Vec2 {
        let p = convert(event.locationInWindow, from: nil)
        return entry.inputPoint(runtimeObj: runtime, fromWindow: Vec2(Float(p.x), Float(p.y)))
    }

    private var canHoldInputFrame: Bool {
        didSignalReady && window?.isVisible == true && coverDriver.canDraw && !inLiveResize &&
            !windowFrameDriver.isMoving && !displayLinkDriver.slotBusy && inspection == nil && timeScale > 0
    }

    private func finishInputEdge(_ edge: NativeInputEdge) {
        guard let input = runtime as? any ImmediateInputRuntime else { return }
        guard input.dispatchImmediate(edge, at: nowSeconds(), compositing: entry.compositorAnimating,
                                      canHold: canHoldInputFrame)
        else { return }
        settledFrame = nil
        if input.takeUrgentFrame() { displayLinkDriver.markUrgent() }
        if window?.isVisible == true { syncPlatformBridges(treeCommitted: true) }
        if !synchronizeWindowInput(shell: true) { pumpPlatformActions() }
    }

    private func mods(for event: NSEvent) -> Mods {
        MacOSKeyMapper.mods(for: event)
    }

    /// Dispatches `body` as the platform input `event` of `kind` (else AppKit's current event
    /// when it is that kind), inside the scope holding when it arrived (`input::time::arrived`).
    private func arrived(_ kind: HostInputKind, _ event: NSEvent?, immediate: Bool = true, _ body: () -> Void) {
        if immediate { (runtime as? any ImmediateInputRuntime)?.beginNativeInput() }
        defer {
            if immediate, let edge = NativeInputEdge(kind, event: event) {
                finishInputEdge(edge)
            }
        }
        displayLinkDriver.cancelPreparedFrame()
        displayLinkDriver.input(event)
        let timestamp = MacOSInputEvents.timestamp(kind, event)
        let repeated = event?.type == .keyDown && event?.isARepeat == true
        entry.observeInput(runtimeObj: runtime, kind: kind, timestamp: timestamp, repeated: repeated)
        entry.hostInput(runtimeObj: runtime, kind: kind, eventTimestamp: timestamp, body)
    }

    // MARK: Cross-window in-app drag

    /// All other live windows, including hidden slots with stale hover state.
    var crossWindowPeers: (() -> [RuneHostedMetalView])?

    private func dragDestination(slot: Int, at position: NSPoint) -> AppDragDestination? {
        guard let window, let endpoint = runtime as? any AppDragEndpoint else { return nil }
        return .cocoa(
            slot: slot, runtime: endpoint, window: window, position: position, now: nowSeconds(),
            prepare: { [weak self] in self?.displayLinkDriver.cancelPreparedFrame() },
            redraw: { [weak self] in self?.requestRender() }
        )
    }

    /// Select one topmost destination even when the pointer is still inside
    /// this window's physical bounds. Return true when the source is covered.
    private func routeCrossWindowAppDrag(_ event: NSEvent, point: Vec2, release: Bool) -> Bool {
        guard let window, (runtime as? any AppDragEndpoint)?.ownsActiveAppDrag == true else { return false }
        let position = window.convertPoint(toScreen: event.locationInWindow)
        guard let source = dragDestination(slot: 0, at: position) else { return false }
        let peers = (crossWindowPeers?() ?? []).enumerated().compactMap { offset, view in
            view.dragDestination(slot: offset + 1, at: position)
        }
        return !CrossWindowAppDragRouting.route(
            source: source, point: point, release: release, top: AppDragDestination.cocoaTopWindow(at: position),
            peers: peers, focus: AppDragFocusOrder()
        ).sourceHandlesEvent
    }

    private func movePointer(_ event: NSEvent) {
        let point = localPoint(for: event)
        let active = (runtime as? any AppDragEndpoint)?.ownsActiveAppDrag == true
        if active, routeCrossWindowAppDrag(event, point: point, release: false) { return }
        arrived(.pointer, event) {
            let t = nowSeconds()
            if entry.wantsRawPointerMotion(runtimeObj: runtime) {
                entry.pointerMotion(runtimeObj: runtime, dx: Float(event.deltaX), dy: Float(event.deltaY), at: t)
            }
            guard let mapped = mappedInputPoint(event) else {
                _ = windowInputTarget?.observePointerLeave(at: t)
                return
            }
            entry.pointerMove(runtimeObj: runtime, to: mapped, mods: mods(for: event), at: t)
        }
        if !active { _ = routeCrossWindowAppDrag(event, point: point, release: false) }
        requestRender()
    }

    override func mouseEntered(with event: NSEvent) {
        windowCursor.reassert(on: self)
        if !interceptWindowInput(event) { super.mouseEntered(with: event) }
    }

    var activatingMouseEvent: Int?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        let accepts = entry.macosWindow.effectiveAcceptsFirstMouse
        activatingMouseEvent = accepts ? event?.eventNumber : nil
        return accepts
    }

    override func otherMouseDown(with event: NSEvent) {
        textInputBridge.finishMarkedText(on: event, in: self)
        if interceptWindowInput(event) { return }
        let button = PointerButton.fromAppKit(buttonNumber: event.buttonNumber)
        withMouseActivation(event) {
            arrived(.pointer, event) { dispatchMacButton(event, at: mappedInputPoint(event), button: button, pressed: true) }
        }
        requestRender()
    }

    override func otherMouseUp(with event: NSEvent) {
        if interceptWindowInput(event) { return }
        let button = PointerButton.fromAppKit(buttonNumber: event.buttonNumber)
        arrived(.pointer, event) {
            dispatchMacButton(event, at: mappedInputPoint(event), button: button, pressed: false)
        }
        requestRender()
    }

    override func rightMouseDragged(with event: NSEvent) {
        mouseMoved(with: event)
    }

    override func otherMouseDragged(with event: NSEvent) {
        mouseMoved(with: event)
    }

    override func magnify(with event: NSEvent) {
        if interceptWindowInput(event) { return }
        guard case .pinchGesture(let delta, let phase, _) = MacWindowEvent.map(event, in: self) else { return }
        guard let p = mappedInputPoint(event) else { return }
        arrived(.magnify, event) {
            _ = windowInputTarget?.magnify(MagnifyEvent(delta: Float(delta), x: p.x, y: p.y, phase: phase),
                                            at: p, now: nowSeconds())
        }
        requestRender()
    }

    override func rotate(with event: NSEvent) {
        if interceptWindowInput(event) { return }
        guard case .rotationGesture(let delta, let phase, _) = MacWindowEvent.map(event, in: self) else { return }
        guard let p = mappedInputPoint(event) else { return }
        arrived(.rotate, event) {
            _ = windowInputTarget?.rotate(RotateEvent(degrees: delta, x: p.x, y: p.y, phase: phase),
                                           at: p, now: nowSeconds())
        }
        requestRender()
    }

    override func smartMagnify(with event: NSEvent) {
        if interceptWindowInput(event) { return }
        arrived(.smartMagnify, event) {
            guard let p = mappedInputPoint(event) else { return }
            _ = windowInputTarget?.smartMagnify(at: p, now: nowSeconds())
        }
        requestRender()
    }

    override func mouseMoved(with event: NSEvent) {
        windowCursor.reassert(on: self)
        if interceptWindowInput(event) { return }
        movePointer(event)
    }

    override func mouseExited(with event: NSEvent) {
        if interceptWindowInput(event) { return }
        arrived(.pointer, event) {
            let t = nowSeconds()
            if (runtime as? any AppDragEndpoint)?.clearCrossWindowAppDragHover(at: t) != true {
                if windowInputTarget?.hasPointerMap() == true { _ = windowInputTarget?.observePointerLeave(at: t) }
                else { entry.pointerExit(runtimeObj: runtime, at: t) }
            }
        }
        requestRender()
    }

    override func mouseDragged(with event: NSEvent) {
        if interceptWindowInput(event) { return }
        movePointer(event)
    }

    override func mouseDown(with event: NSEvent) {
        textInputBridge.finishMarkedText(on: event, in: self)
        if interceptWindowInput(event) { return }
        if zoomPressGuard.shouldDropPress(eventTimestamp: event.timestamp) {
            return
        }
        let pt = mappedInputPoint(event)
        if let pt, entry.copyTitlebarDragHits(runtimeObj: runtime, point: pt), let win = window {
            if event.clickCount >= 2 {
                if RuneMacWindowConfig.titlebarDoubleClick(win) {
                    zoomPressGuard.markZoomCompleted(at: ProcessInfo.processInfo.systemUptime)
                }
                return
            }
            win.performDrag(with: event)
            return
        }
        displayLinkDriver.markUrgent()
        withMouseActivation(event) {
            arrived(.pointer, event) { dispatchMacButton(event, at: pt, button: .primary, pressed: true) }
        }
        handleWindowDrag(event)
        requestRender()
    }

    override func mouseUp(with event: NSEvent) {
        if interceptWindowInput(event) { return }
        let point = localPoint(for: event)
        if !routeCrossWindowAppDrag(event, point: point, release: true) {
            arrived(.pointer, event) { dispatchMacButton(event, at: mappedInputPoint(event), button: .primary, pressed: false) }
        }
        requestRender()
    }

    override func rightMouseDown(with event: NSEvent) {
        textInputBridge.finishMarkedText(on: event, in: self)
        if interceptWindowInput(event) { return }
        withMouseActivation(event) {
            arrived(.pointer, event) { dispatchMacButton(event, at: mappedInputPoint(event), button: .secondary, pressed: true) }
        }
        requestRender()
    }

    override func rightMouseUp(with event: NSEvent) {
        if interceptWindowInput(event) { return }
        arrived(.pointer, event) { dispatchMacButton(event, at: mappedInputPoint(event), button: .secondary, pressed: false) }
        requestRender()
    }

    override func scrollWheel(with event: NSEvent) {
        if interceptWindowInput(event) { return }
        let wev = WheelDistance.appKitEvent(event)
        if let point = mappedInputPoint(event) {
            arrived(.wheel, event) { entry.wheel(runtimeObj: runtime, event: wev, at: point, now: nowSeconds()) }
        } else {
            guard wev.phase != .changed else { return }
            arrived(.wheel, event) {
                _ = windowInputTarget?.unmappedWheel(wev.phase, cancelled: wev.cancelled, now: nowSeconds())
            }
        }
        requestRender()
    }

    override func quickLook(with event: NSEvent) {
        if interceptWindowInput(event) { return }
        MacLookup.present(in: self, runtime: runtime, event: event)
    }

    private func dispatchMenuKey(_ key: KeyEvent, event: NSEvent? = nil) -> Bool {
        var handled = false
        arrived(.keyPress, event) {
            handled = entry.keyDownWithClipboardSync(runtimeObj: runtime, event: key,
                raw: event.map { MacWindowEvent.rawKey($0) }, editingCommands: KeyCommands(),
                isRepeat: event?.isARepeat == true, at: nowSeconds())
        }
        requestRender()
        return handled
    }

    private func dispatchMenuEvent(_ event: NSEvent) -> Bool {
        if interceptWindowInput(event) { return true }
        let optionAsAlt = entry.imeOptionAsAltMode(runtimeObj: runtime).matches(event.modifierFlags)
        guard let key = MacOSKeyMapper.makeKeyEvent(from: event, optionAsAlt: optionAsAlt) else {
            return false
        }
        return dispatchMenuKey(key, event: event)
    }

    private func routeStandardAction(_ selector: String) {
        RuneStandardMenuRouter.performStandardAction(
            selector: selector, window: window,
            dispatchKeyEvent: { [weak self] event in self?.dispatchMenuKey(event) ?? false },
            dispatchNativeEvent: { [weak self] event in self?.dispatchMenuEvent(event) ?? false }
        )
    }

    @objc func undo(_ sender: Any?) { routeStandardAction("undo:") }
    @objc func redo(_ sender: Any?) { routeStandardAction("redo:") }
    @objc func cut(_ sender: Any?) { routeStandardAction("cut:") }
    @objc func copy(_ sender: Any?) { routeStandardAction("copy:") }
    @objc func paste(_ sender: Any?) { routeStandardAction("paste:") }
    override func selectAll(_ sender: Any?) { routeStandardAction("selectAll:") }
    @objc func performMiniaturize(_ sender: Any?) { routeStandardAction("performMiniaturize:") }
    @objc func performClose(_ sender: Any?) { routeStandardAction("performClose:") }

    override func keyDown(with event: NSEvent) {
        if interceptWindowInput(event) { return }
        if dragOutCoordinator.consumeEscape(event) { return }
        syncKeyModifierState(event)
        let focused = window?.isKeyWindow ?? true
        let imeAllowed = entry.hasImeTarget(runtimeObj: runtime) && !entry.hasSecureFocus(runtimeObj: runtime) && focused
        inputContextHost.sync(imeAllowed, in: self, bridge: textInputBridge)
        let optionAsAlt = imeAllowed && entry.imeOptionAsAltMode(runtimeObj: runtime).matches(event.modifierFlags)
        if imeAllowed {
            var imeResult: MacOSKeyInterceptResult = .forwardKeyDown
            arrived(.keyPress, event, immediate: false) { imeResult = textInputBridge.processKeyDown(event, in: self, optionAsAlt: optionAsAlt) }
            if imeResult == .handledByIME {
                let followUp = textInputBridge.editingCommands
                if !followUp.cmds.isEmpty {
                    arrived(.keyPress, event) {
                        _ = windowInputTarget?.dispatchEditCommands(followUp, at: nowSeconds())
                    }
                }
                requestRender()
                return
            }
        }
        let commands = imeAllowed ? textInputBridge.editingCommands : KeyCommands()
        guard let kev = MacOSKeyMapper.makeKeyEvent(from: event, optionAsAlt: optionAsAlt) else {
            arrived(.keyPress, event) { _ = dispatchWindowPhysical(event, editingCommands: commands) }
            requestRender()
            return
        }
        var handled = false
        arrived(.keyPress, event) {
            handled = entry.keyDownWithClipboardSync(runtimeObj: runtime, event: kev, raw: MacWindowEvent.rawKey(event), editingCommands: commands,
                                                    isRepeat: event.isARepeat, at: nowSeconds())
        }
        if !handled, MacLookup.isLookupChord(kev, isRepeat: event.isARepeat) {
            MacLookup.present(in: self, runtime: runtime)
        }
        requestRender()
    }

    override func keyUp(with event: NSEvent) {
        if interceptWindowInput(event) { return }
        if dragOutCoordinator.consumeEscape(event) { return }
        syncKeyModifierState(event)
        let imeAllowed = entry.hasImeTarget(runtimeObj: runtime) && !entry.hasSecureFocus(runtimeObj: runtime)
        if imeAllowed && textInputBridge.suppressesKeyUp { return }
        let optionAsAlt = imeAllowed && entry.imeOptionAsAltMode(runtimeObj: runtime).matches(event.modifierFlags)
        guard let key = MacOSKeyMapper.makeKeyEvent(from: event, optionAsAlt: optionAsAlt) else {
            if dispatchWindowPhysical(event) == true { requestRender() }
            else { super.keyUp(with: event) }
            return
        }
        arrived(.keyRelease, event) {
            _ = dispatchWindowPhysical(event, fallback: key) ?? entry.keyUp(runtimeObj: runtime, event: key, at: nowSeconds())
        }
        requestRender()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        LiveMetalSurfaces.attach(renderer, to: self)
        if entry.macosWindow.launcher && window?.isVisible == false {
            entry.coveredRuntime(runtimeObj: runtime).setLiveVisible(false, at: nowSeconds())
        }
        if window == nil { nativeViewHost.detach() }
        if let window, entry.wideColorSurface {
            MacOSMetalLayerSurface.applyWindowColorSpace(window: window,
                colorSpace: entry.macosWindow.colorSpace, wideColor: true)
        }
        originWatch = MacOSWindowOriginWatch(window: window) { [weak self] origin in
            guard let self else { return }
            entry.updateWindowOrigin(runtimeObj: runtime, origin: origin)
            reportPlacementAndGeometryIfChanged()
            if installedAccessibility?.isActivated == true { syncAccessibilityTree(force: false) }
        }
        screenDisplayObserver = nil
        if let window {
            windowInputTarget?.seedMacEdr(window)
            screenDisplayObserver = MacScreenDisplayObserver(window: window) { [weak self] in
                guard let self else { return }
                self.windowInputTarget?.noteMacEdrChange(self.window)
            }
            contentLayer.isOpaque = window.isOpaque
            _ = fnKeyMonitor.start(on: window)
            mediaKeyMonitor.start(on: window, enabled: { [weak self] in self.map { $0.entry.mediaKeysEnabled(runtimeObj: $0.runtime) } ?? false }) { [weak self] key, mods in
                guard let self else { return }
                (self.runtime as? any ImmediateInputRuntime)?.beginNativeInput()
                if self.entry.dispatchMediaKey(runtimeObj: self.runtime, key: key, mods: mods, at: self.nowSeconds()) {
                    self.finishInputEdge(.keyboard)
                    self.requestRender()
                }
            }
        } else {
            textIdleObserver = nil
            stopTimer()
            mediaKeyMonitor.stop()
            fnKeyMonitor.stop()
        }
    }

    override func flagsChanged(with event: NSEvent) {
        if interceptWindowInput(event) { return }
        arrived(.keyRelease, event) { dispatchFlagsChanged(event) }
        requestRender()
    }

    /// Caps Lock for `Tx.keyModifierState()` on every AppKit key / modifier-flags event
    /// (`39ebfbf6f`, winit `event_mods` `CAPS_LOCK`).
    private func syncKeyModifierState(_ event: NSEvent) {
        entry.setKeyModifierState(runtimeObj: runtime, state: HostKeyModifierState.appKit(modifierFlags: event.modifierFlags.rawValue))
    }

    private func dispatchFlagsChanged(_ event: NSEvent) {
        syncKeyModifierState(event)
        let now = nowSeconds()
        let current = mods(for: event)
        entry.dispatchModifiers(runtimeObj: runtime, mods: current, at: now)
        _ = dispatchWindowModifier(.modifiers(current), at: now)
        let fnTransitions = fnKeyMonitor.take()
        for pressed in fnTransitions {
            if !dispatchWindowModifier(.key(key: .fn, mods: current, pressed: pressed, repeat: false), at: now) {
                _ = entry.keyDown(runtimeObj: runtime, event: KeyEvent(key: .modifier(.fn, pressed: pressed), mods: current), at: now)
            }
        }
        if event.keyCode == FnKeyMonitor.keyCodeFn && !fnTransitions.isEmpty { return }
        if let input = MacWindowEvent.rawKey(event).physicalInput, dispatchWindowModifier(input, at: now) { return }
        if let mapped = MacOSKeyMapper.modifierKeyEvent(keyCode: event.keyCode, flags: event.modifierFlags) {
            _ = entry.keyDown(runtimeObj: runtime, event: mapped.event, at: now)
        }
    }

    // MARK: - NSTextInputClient

    func insertText(_ string: Any, replacementRange: NSRange) {
        textInputBridge.insertText(string, replacementRange: replacementRange)
    }

    func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        textInputBridge.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange)
    }

    func unmarkText() {
        textInputBridge.unmarkText()
    }

    func selectedRange() -> NSRange {
        textInputBridge.selectedRange()
    }

    func markedRange() -> NSRange {
        textInputBridge.markedRange()
    }

    func hasMarkedText() -> Bool {
        textInputBridge.hasMarkedText()
    }

    func attributedSubstring(forProposedRange range: NSRange, actualRange: NSRangePointer?) -> NSAttributedString? {
        textInputBridge.attributedSubstring(forProposedRange: range, actualRange: actualRange)
    }

    func validAttributesForMarkedText() -> [NSAttributedString.Key] {
        textInputBridge.validAttributesForMarkedText()
    }

    func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect {
        textInputBridge.firstRect(forCharacterRange: range, actualRange: actualRange)
    }

    func characterIndex(for point: NSPoint) -> Int {
        textInputBridge.characterIndex(for: point)
    }

    override func doCommand(by selector: Selector) {
        textInputBridge.doCommand(by: selector)
    }

    // MARK: - NSAccessibility

    nonisolated override func isAccessibilityElement() -> Bool {
        false
    }

    nonisolated override func accessibilityChildren() -> [Any]? {
        guard Thread.isMainThread else { return MacOSHostViewHelper.superclassAccessibilityChildren(of: self) }
        return MainActor.assumeIsolated {
            MacOSUnsafeSendableBox(accessibilityHost.accessibilityChildren())
        }.value
    }

    nonisolated override var accessibilityFocusedUIElement: Any? {
        guard Thread.isMainThread else { return super.accessibilityFocusedUIElement }
        return MainActor.assumeIsolated {
            MacOSUnsafeSendableBox(accessibilityHost.accessibilityFocusedUIElement())
        }.value
    }

    nonisolated override func accessibilityHitTest(_ point: NSPoint) -> Any? {
        guard Thread.isMainThread else { return super.accessibilityHitTest(point) }
        return MainActor.assumeIsolated {
            MacOSUnsafeSendableBox(accessibilityHost.accessibilityHitTest(point, in: self))
        }.value ?? super.accessibilityHitTest(point)
    }

    func cancelActiveModals() {
        popupPresenter.cancel()
        fileDialogPresenter.cancel()
        entry.cancelPopups(runtimeObj: runtime)
        entry.cancelFileDialogs(runtimeObj: runtime, at: nowSeconds())
    }

    func giveBackRenderer(all: Bool) {
        guard let renderer else { cpuWindow?.giveBack(all: all); return }
        renderer.giveBackForWindowRest(all: all)
        entry.publishGpuSnapshots(renderer, runtimeObj: runtime)
    }

    private func pumpPlatformActions(frame: RenderFrame? = nil) {
        if let dragStart = entry.takeDragOut(runtimeObj: runtime) {
            let snapshot = renderer?.dragSnapshot(dragStart, frame: frame, scale: Float(metalLayer.contentsScale))
            dragOutCoordinator.start(dragStart, in: self, snapshot: snapshot) { [weak self] outcome in
                guard let self else { return }
                self.entry.queueDragEnd(runtimeObj: self.runtime, path: dragStart.path, outcome: outcome)
                self.requestRender()
            }
        }
        if inspection == nil && !popupPresenter.isPresenting {
            while let taken = entry.takePopup(runtimeObj: runtime) {
                switch taken {
                case .failure:
                    continue
                case .success(let show):
                    popupPresenter.present(show, in: self) { [weak self] picked in
                        guard let self else { return }
                        self.entry.resolvePopup(runtimeObj: self.runtime, picked: picked)
                        self.requestRender()
                    }
                    break
                }
                break
            }
        }
        (runtime as? any AppKitFullScreenRuntime)?.applyAppKitFullScreen(window)
        if inspection == nil { (runtime as? any DesktopLinkRuntime)?.flushDesktopLinksAndPaths() }
        if inspection == nil { (runtime as? any AppKitShareRuntime)?.pumpShare(in: self) }
        if inspection == nil && !fileDialogPresenter.isPresenting, let pending = entry.takeHostedFileDialog(runtimeObj: runtime) {
            fileDialogPresenter.presentHosted(pending, in: self.window) { [weak self] result in
                guard let self else { return }
                self.entry.answerHostedFileDialog(runtimeObj: self.runtime, pending: pending, result: result)
                self.requestRender()
            }
        }
    }

    // MARK: - NSDraggingDestination (File Drop)

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        let operation = nativeDropDestination.hover(sender, target: runtime, at: localPoint(forDragging: sender), now: nowSeconds(), entering: true)
        requestRender()
        return operation
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        let operation = nativeDropDestination.hover(sender, target: runtime, at: localPoint(forDragging: sender), now: nowSeconds(), entering: false)
        requestRender()
        return operation
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        nativeDropDestination.leave(runtime, now: nowSeconds())
        requestRender()
    }

    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
        nativeDropDestination.ready
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        nativeDropDestination.drop(sender, target: runtime, at: localPoint(forDragging: sender),
                                   now: { [weak self] in self?.nowSeconds() ?? 0 },
                                   changed: { [weak self] in self?.requestRender() })
    }

    private func localPoint(forDragging sender: NSDraggingInfo) -> Vec2 {
        let p = convert(sender.draggingLocation, from: nil)
        return entry.inputPoint(runtimeObj: runtime, fromWindow: Vec2(Float(p.x), Float(p.y)))
    }
}

/// Multi-window AppKit event loop coordinator (`crates/rune/src/window.rs`).
@MainActor
public final class RuneMultiWindowHost: NSObject, NSApplicationDelegate, RuneDockJumpReceiver {
    private var inspector: MacOSInspectionHost?
    private let devState: WindowDevState?
    private var slots: [HostedWindowSlot] = []
    private let lifecycle: MacOSWindowLifecycle
    private weak var attachedPrimary: (any SharedWindowSource)?
    private var drainingOpens = false
    private var stopped = false
    private let displayRun: DesktopDisplayRun
    private var restoredStateKeys: Set<TextUTF8Key> = []
    private let runOptions: RunOptions
    private let parsed: ToolingArgs

    private init(runOptions: RunOptions, parsed: ToolingArgs, initialDisplays: [DisplayInfo]?) {
        self.devState = WindowDevState()
        self.lifecycle = MacOSWindowLifecycle()
        self.displayRun = DesktopDisplayRun(initial: initialDisplays)
        self.runOptions = runOptions
        self.parsed = parsed
        super.init()
    }

    /// Use the existing single-window delegate and lifecycle for scenes
    /// that request a shared peer during init or setup. Dynamic peers still
    /// get the full native window, rendering and inspection machinery.
    init(attachedTo primary: any SharedWindowSource, lifecycle: MacOSWindowLifecycle,
         inspector: MacOSInspectionHost?, options: RunOptions, parsed: ToolingArgs,
         primaryDisplayClose: (() -> Void)? = nil) {
        self.devState = nil
        self.lifecycle = lifecycle
        self.attachedPrimary = primary
        self.inspector = inspector
        self.displayRun = DesktopDisplayRun()
        self.runOptions = options
        self.parsed = parsed
        super.init()
        displayRun.add(nil, onClose: primaryDisplayClose)
    }

    func finishAttachedWindows() {
        guard !stopped else { return }
        stopped = true
        for slot in slots where !slot.isTornDown {
            slot.entry.fireOnWindowReleased()
            RuneStartup.started { try slot.view.finishTrace() }
            slot.view.stopTimer()
            slot.view.cancelPreparedText()
            slot.view.cancelActiveModals()
            slot.view.inspection?.finish()
            slot.rest.cancel()
            slot.taskbar.close()
            slot.shortcutGuard?.close()
            slot.shortcutBridge?.clear()
            slot.entry.detachNativeMenu(slot.runtime)
            slot.entry.handle.markClosed()
            slot.entry.handle.unbind()
            slot.entry.handle.unbindExtended()
        }
        finishDisplay()
    }

    private func finishDisplay() {
        // Display-close hooks may release everything a global observer
        // captures. AppKit can also terminate without unwinding run().
        DesktopPointerHub.shared.shutdown()
        displayRun.finish()
    }

    public static func run(
        _ windows: [AnyWindowSpec],
        options: RunOptions = RunOptions(),
        parsed: ToolingArgs = ToolingArgs(),
        initialDisplays: [DisplayInfo]? = nil
    ) throws {
        try run(windows, options: options, parsed: parsed, initialDisplays: initialDisplays,
                launch: DesktopLaunchConfig(options: options))
    }

    static func run(_ windows: [AnyWindowSpec], options: RunOptions, parsed: ToolingArgs,
                    initialDisplays: [DisplayInfo]?, launch: DesktopLaunchConfig) throws {
        var options = options
        options.accessory = launch.accessory
        ReadySignal.runStarts()
        RelaunchController.waitForPrevious()
        WarmGpuCoordinator.shared.reopenPrewarm()
        defer { RuneStartup.shutdownWindowGPU() }
        defer { Clipboard.shutdownNative() }
        let activation = launch.activation(inspectBackground: parsed.inspectBackground && parsed.inspectSocket != nil)
        let startup = try MacOSLaunch(config: launch, activation: activation)
        defer { startup.finish() }
        DesktopPointerHub.shared.begin()
        defer { DesktopPointerHub.shared.shutdown() }
        if launch.prewarm, let first = windows.first?.nativeHostEntry {
            MacCPUWindow.prewarmIfNeeded(mode: first.cpuFirstMode, policy: first.cpuLossPolicy, externalGPU: first.externalGpu)
        }

        let app = try startup.application()
        let inspector = try MacOSInspectionHost.start(parsed, accessory: options.accessory)
        defer { inspector?.shutdown() }
        ServiceInbox.shared.prepare(windows.flatMap(\.serviceMessages), glue: MacOSServices.shared)
        defer { ServiceInbox.shared.shutdown(glue: MacOSServices.shared) }
        app.setActivationPolicy(activation.activationPolicy)
        RuneDefaultMacMenus.prepareLaunch(app, activation: activation, standard: true)
        defer { RuneDefaultMacMenus.cancelLaunch() }

        let host = RuneMultiWindowHost(runOptions: options, parsed: parsed, initialDisplays: initialDisplays)
        defer {
            for slot in host.slots { slot.entry.fireOnWindowReleased() }
            host.finishDisplay()
        }
        host.inspector = inspector
        defer { host.lifecycle.shutdown() }
        app.delegate = host
        AppIconRegistry.observeLaunch()
        JumpListStore.installDockMenuIfReady()
        MacOSQuitHook.install()
        defer {
            for slot in host.slots {
                slot.taskbar.close()
                slot.entry.detachNativeMenu(slot.runtime)
            }
            RuneNativeMenuHost.shared.clear()
        }

        let traceKey = parsed.windowName ?? windows.first?.key
        let entries = windows.map { ($0.key, $0.requireNativeHostEntry()) }
        var launchError: Error?
        // First windows open in `applicationDidFinishLaunching:` by default so AppKit finishes
        // Launch Services / Dock handoff first (`657ec3e90`); `RUNE_WINDOW_BEFORE_LAUNCH` opts
        // back into opening them before `NSApplication.run()`.
        let beforeFinishLaunching = MacOSLaunchPolicy.shouldInitBeforeFinishLaunchingCurrentProcess(
            accessory: options.accessory
        )
        let openFirstWindows: @MainActor () -> Void = { [weak host] in
            guard let host else { return }
            do {
                // A first draw can reenter the host. Reserve all static
                // keys before admitting windows requested by setup hooks.
                host.drainingOpens = true
                for ((key, entry), bindings) in zip(entries, WindowLaunchBindings.prepare(windows)) {
                    try host.openEntry(entry, traced: traceKey.map { TextUTF8Key.equalBytes(key, $0) } == true, launchInactive: activation.inactive,
                                       prepared: bindings)
                }
                host.drainingOpens = false
                host.drainOpenedWindows()
                host.displayRun.drain()
                if entries.contains(where: { $0.1.hasDevState }) {
                    host.devState?.start { [weak host] in
                        DispatchQueue.main.async { [weak host] in host?.drainDevState() }
                    }
                }
                ServiceInbox.shared.settle(glue: MacOSServices.shared)
            } catch {
                launchError = error
                app.stop(nil)
                return
            }
            // `RUNE_OPEN_INACTIVE` (a tool's launch): the app doesn't take activation at launch
            // either; the activation policy stays the app's own (#962).
            if !activation.inactive && inspector?.backgroundLocked != true {
                app.activate(ignoringOtherApps: true)
            }
        }
        if beforeFinishLaunching {
            openFirstWindows()
            if let launchError { throw launchError }
        } else {
            MacOSLaunchShowGate.shared.schedule(beforeFinishLaunching: false, openFirstWindows)
        }
        if NSRunningApplication.current.isFinishedLaunching { RuneDefaultMacMenus.finishLaunch() }
        withExtendedLifetime(host) {
            if launchError == nil {
                app.run()
            }
        }
        if let launchError { throw launchError }
        for slot in host.slots { try slot.view.finishTrace() }
        InteractionOutbox.flush()
        host.devState?.finish(host.devStateEntries)
        QuitLifecycle.finishOrderlyExit()
    }

    private func devStateEntries() -> WindowDevState.Entries {
        slots.compactMap { slot in
            guard !slot.isTornDown, let bytes = slot.entry.saveDevState(runtimeObj: slot.runtime) else { return nil }
            return (key: slot.entry.key, payload: bytes)
        }
    }

    private func drainDevState() {
        if devState?.drain(devStateEntries) == true {
            let app = NSApplication.shared
            app.stop(nil)
            if let event = NSEvent.otherEvent(
                with: .applicationDefined, location: .zero, modifierFlags: [], timestamp: 0,
                windowNumber: 0, context: nil, subtype: 0, data1: 0, data2: 0
            ) { app.postEvent(event, atStart: false) }
        }
    }

    public func applicationDidFinishLaunching(_ notification: Notification) {
        _ = AppIconRegistry.finishLaunch()
        MacOSLaunchShowGate.shared.fire()
        RuneDefaultMacMenus.finishLaunch()
    }

    private func openEntry(_ specEntry: NativeHostedWindowEntry, traced: Bool = false, dynamic: Bool = false,
                           launchInactive: Bool = false, prepared: WindowLaunchBindings? = nil) throws {
        // Never duplicate an already-open non-torn-down key.
        if slots.contains(where: { !$0.isTornDown && TextUTF8Key.equalBytes($0.entry.key, specEntry.key) }) {
            return
        }
        let windowScript = try WindowScriptPlayback.open(parsed, key: specEntry.key)
        specEntry.allowsAsyncSystemFallbacks = parsed.allowsAsyncSystemFallbacks
        let slotIndex = slots.count
        let app = NSApplication.shared
        if let scheme = specEntry.takeStartupColorScheme() {
            setAppColorSchemeState(scheme)
            MacOSAppearanceBridge.applyApp(scheme, to: app)
        }
        let sysDark = MacOSAppearanceBridge.systemDark(app)
        let waker = Waker()
        let scale = Float(NSScreen.main?.backingScaleFactor ?? 2.0)
        let reducedMotion = parsed.reducedMotion || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let bindings = prepared ?? WindowLaunchBindings(specEntry)
        if !dynamic { specEntry.initialDevSnapshot = devState?.take(specEntry.key) }
        var installed = false
        defer { if !installed { specEntry.markMenusRunning(false) } }
        let rt = specEntry.createRuntime(
            pixelScale: scale,
            systemDark: sysDark,
            reducedMotion: reducedMotion,
            waker: waker
        )
        var inherited = parsed
        if dynamic {
            inherited.sceneName = nil
            inherited.viewportOverride = nil
            inherited.stageSize = nil
        }
        if !traced {
            inherited.tracePath = nil
            inherited.frameCount = nil
        }
        let own = specEntry.resolvedWindowArgs(inheriting: inherited)
        try specEntry.applyWindowTooling(runtimeObj: rt, args: own)
        specEntry.listenForServices(runtimeObj: rt)
        let initialVP = specEntry.runtimeViewport(runtimeObj: rt)
        let window = RuneMacWindowConfig.makeWindow(
            title: specEntry.title,
            size: initialVP,
            minSize: specEntry.hostMinSize.map { Vec2($0.0, $0.1) },
            chrome: specEntry.chrome,
            titlebar: specEntry.titlebar,
            options: specEntry.options,
            macos: specEntry.macosWindow,
            openAs: specEntry.openAs,
            placement: specEntry.initialPlacementConfig
        )
        let aspectRatioWatch = MacOSAspectRatio(window: window)
        if let ratio = sanitizeAspectRatio(specEntry.options.aspectRatio) { aspectRatioWatch.set(ratio) }
        let appearance = rt as? any RuntimeAppearance
        appearance?.windowAppearance.override = own.darkOverride.map { $0 ? .dark : .light }
        let scheme = appearance?.windowAppearance.override ?? appearance?.windowAppearance.window ?? .system
        if scheme != .system { MacOSAppearanceBridge.applyWindow(scheme, to: window) }
        // `App.withGpu` / `AppWindowSpec.withGpu` (`e698c68d8`): render on the app's device.
        let renderer: MetalRenderer?
        do {
            renderer = try MacCPUWindow.renderer(mode: specEntry.cpuFirstMode, policy: specEntry.cpuLossPolicy,
                                                 externalGPU: specEntry.externalGpu,
                                                 screen: window.screen)
        } catch {
            window.orderOut(nil)
            let latched = specEntry.noteGpuFailure(error.localizedDescription, initial: true)
            specEntry.finishCreation(error: error.localizedDescription, dynamic: dynamic, runtimeObj: rt, gpuLossFailed: latched)
            throw error
        }
        let respectSysDark = own.darkOverride == nil && specEntry.darkOverride == nil
        let contentRect = window.contentRect(forFrameRect: window.frame)
        let viewport = Vec2(Float(contentRect.width), Float(contentRect.height))
        if initialVP != viewport || scale != Float(MacOSWindowOrigin.backingScale(of: window)) {
            specEntry.stepViewport(runtimeObj: rt, viewport: viewport, pixelScale: Float(MacOSWindowOrigin.backingScale(of: window)))
        }
        let nativeTrace: NativeWindowTrace?
        do {
            nativeTrace = try NativeWindowTrace(args: own, recordsDrawables: renderer != nil)
        } catch {
            window.orderOut(nil)
            specEntry.finishCreation(error: error.localizedDescription, dynamic: dynamic, runtimeObj: rt, gpuLossFailed: false)
            throw error
        }
        specEntry.finishCreation(error: nil, dynamic: dynamic, runtimeObj: rt, gpuLossFailed: false)
        let view = RuneHostedMetalView(
            frame: NSRect(origin: .zero, size: contentRect.size),
            entry: specEntry,
            runtime: rt,
            renderer: renderer,
            timeScale: parsed.timeScale,
            respectSystemAppearance: respectSysDark,
            nativeTrace: nativeTrace
        )
        view.windowFrameDriver.aspectRatio = aspectRatioWatch
        let slot = HostedWindowSlot(
            slotIndex: slotIndex,
            entry: specEntry,
            runtime: rt,
            renderer: renderer,
            window: window,
            view: view,
            waker: waker
        )
        slot.overlays = specEntry.createAttachedOverlays()
        slot.host = self
        view.slot = slot
        if let windowScript {
            view.windowScript = MacWindowScript(windowScript) { [weak view, weak rt, weak specEntry] script in
                guard let view, let rt, let specEntry, !view.terminalGpuFailure else { return }
                if specEntry.replayWindowScript(script, runtimeObj: rt) { view.requestRender() }
            }
        }
        if let inspector {
            view.inspector = inspector
            view.inspection = specEntry.attachInspection(inspector, runtimeObj: rt, window: window) { [weak view] in
                view?.requestRender()
            }
        }
        view.crossWindowPeers = { [weak self, weak view] in
            guard let self, let view else { return [] }
            return slots.compactMap { other in
                guard other.view !== view, !other.isTornDown else { return nil }
                return other.view
            }
        }
        view.watchSystemDisplayOptions(forceReducedMotion: parsed.reducedMotion)
        window.delegate = slot
        RuneMaterialHost.install(view, in: window)

        RuneWindowShape.applyCorners(
            to: window,
            options: specEntry.macosWindow,
            transparent: specEntry.options.transparent,
            borderless: specEntry.options.borderless || specEntry.chrome.borderless
        )
        RuneDragRegions.ownWindowDragging(window: window, chrome: specEntry.chrome)
        slot.trafficLightSpot = RuneTrafficLights.Spot(window: window)
        let skipHostShortcutBridge = specEntry.hasAppGlobalShortcuts
        slot.shortcutGuard = bindings.take(waker: waker)
        if !skipHostShortcutBridge {
            let shortcutBridge = MacOSHostShortcutBridge()
            shortcutBridge.sync(registry: specEntry.shortcutRegistry(runtimeObj: rt))
            slot.shortcutBridge = shortcutBridge
        }
        // `window/chrome.rs::sync_chrome`: place the traffic lights, then tell the runtime what
        // the window's controls take of the titlebar (`set_titlebar_inset`, `set_chrome_insets`).
        specEntry.syncWindowChrome(runtimeObj: rt, window: window)
        slot.fullScreenWatch = FullScreenWatch(window: window, onStateChange: {
            [weak window, weak specEntry, weak view, weak rt] state in
            guard let window, let specEntry, let rt else { return }
            (rt as? any AppKitFullScreenRuntime)?.setHostedFullScreenState(state)
            specEntry.syncWindowChrome(runtimeObj: rt, window: window)
            view?.requestRender()
        })

        if window.windowNumber > 0 {
            specEntry.handle.setWindowNumber(UInt32(window.windowNumber))
        }
        let appWakeGate = WakeGate()
        waker.setCallback(appWakeGate.makeCallback { [weak view, appWakeGate] in
            DispatchQueue.main.async {
                appWakeGate.clear()
                view?.serviceAppWake()
            }
            return true
        })

        slots.append(slot)
        specEntry.registerLifecycle(
            lifecycle, displayRun: displayRun, runtimeObj: rt, window: window, accessory: runOptions.accessory,
            hide: { [weak self] in self?.handleRequest(slotIndex: slotIndex, request: .hide) },
            cancel: { [weak view] in view?.cancelActiveModals() },
            activate: { [weak self] in self?.handleRequest(slotIndex: slotIndex, request: .focus) },
            redraw: { [weak view] in view?.requestRender() },
            now: { [weak view] in view?.nowSeconds() ?? 0 }
        )
        if dynamic { displayRun.drain() }
        installed = true
        specEntry.handle.bind(
            slot: slotIndex,
            dispatch: { [weak self] idx, request in
                Task { @MainActor in
                    self?.handleRequest(slotIndex: idx, request: request)
                }
            },
            placementProvider: RuneMacWindowConfig.placementProvider(for: window),
            clickThroughApplier: { [weak window, weak view] on in
                let apply: @MainActor @Sendable () -> Result<Void, Error> = {
                    guard let window, let view else {
                        return .failure(MultiWindowError.emptyOrDuplicateKey("closed"))
                    }
                    view.windowEffects.setClickThrough(on, window: window)
                    return .success(())
                }
                if Thread.isMainThread { return MainActor.assumeIsolated { apply() } }
                return DispatchQueue.main.sync { apply() }
            }
        )
        view.windowEffects.bindConcealment(specEntry.handle, window: window)
        RuneMacWindowConfig.bindExtended(
            handle: specEntry.handle,
            to: window,
            aspectRatio: aspectRatioWatch,
            onHideNow: { [weak slot] in
                slot?.isHiddenOrClosed = true
                slot?.view.didHideWindowNow()
                slot?.entry.publishWindowVisibility(false)
                slot?.stepRest(.unseen)
            },
            onResizeAnchorChanged: { [weak slot] anchor in slot?.view.updateResizeAnchor(anchor) },
            onSizeLimitsChanged: { [weak slot] limits in slot?.view.updateWindowLimits(limits) },
            onBackdropChanged: { [weak view] value in view?.applyBackdropFromHandle(value) },
            onSystemChromeChanged: { [weak appearance] chrome in _ = appearance?.setSystemChrome(chrome) },
            onColorSchemeChanged: { [weak appearance] scheme in
                appearance?.setColorScheme(scheme)
                return appearance?.windowAppearance.override ?? scheme
            }
        )

        // `App.keepAwake` / `Tx.setKeepAwake` per window (`38695c064`).
        specEntry.attachKeepAwake(runtimeObj: rt, window: window)
        specEntry.publishWindowVisibility(specEntry.options.visible && !specEntry.macosWindow.launcher)
        specEntry.fireOnCreated()
        view.announceCreatedGeometry()

        if specEntry.options.visible,
           specEntry.initialPlacementConfig.visibleMacOSBounds(
               options: specEntry.options, fallback: initialVP, fullScreen: specEntry.openAs.fullScreens
           ).position == nil,
           !specEntry.openAs.maximizes, !specEntry.openAs.fullScreens {
            window.center()
        }
        // Launch-time restorable state (`MacWindowOptions.restorableState`, `067559462`): applied
        // once per window key on initial creation so recreations after hide/release never snap
        // back to a stale Space; explicit bounds are re-applied after the restore.
        if let restorable = specEntry.macosWindow.restorableState,
           !restoredStateKeys.contains(TextUTF8Key(specEntry.key)),
           MacOSRestorableStatePlan.defersInitialShow(
               nonactivatingPanel: specEntry.macosWindow.nonactivatingPanel,
               hasRestorableState: specEntry.macosWindow.hasRestorableState
           ) {
            restoredStateKeys.insert(TextUTF8Key(specEntry.key))
            MacOSRestorableState.restore(window: window, bytes: restorable)
        }

        view.launcherReveal?.prepare()
        if specEntry.options.visible {
            // `Host::new` reads `RUNE_OPEN_INACTIVE` for every window, those opened later too:
            // a tool's launch never takes the user's keyboard (#962).
            let inactive = launchInactive || OpenInactiveLaunch.openInactive(app: specEntry.inactive)
            let nonactivating = specEntry.macosWindow.nonactivatingPanel
            view.orderWindow { [weak window, weak view] in
                guard let window, let view else { return }
                if inactive || nonactivating || view.inspection?.backgroundLocked == true {
                    window.orderFrontRegardless()
                } else {
                    window.makeKeyAndOrderFront(nil)
                    window.makeFirstResponder(view)
                }
            }
        }
        if window.windowNumber > 0 {
            specEntry.handle.setWindowNumber(UInt32(window.windowNumber))
        }
        view.syncGeometryAndRender()
        view.finishWindowSetup(presented: false)
    }

    func drainOpenedWindows() {
        guard !stopped, !drainingOpens else { return }
        drainingOpens = true
        defer { drainingOpens = false }
        var opened = RuneMultiWindow.takeOpened()
        if let attachedPrimary { opened.append(contentsOf: attachedPrimary.takeNativeSharedWindows()) }
        for slot in slots where !slot.isTornDown {
            if let source = slot.runtime as? any SharedWindowSource {
                opened.append(contentsOf: source.takeNativeSharedWindows())
            }
        }
        for spec in RuneMultiWindow.flatten(opened) {
            guard !MacOSWindowLifecycle.suppressReopen else {
                spec.reject("application is quitting")
                continue
            }
            let taken = (attachedPrimary != nil && spec.key == "main") ||
                slots.contains { !$0.isTornDown && TextUTF8Key.equalBytes($0.entry.key, spec.key) }
            guard spec.admitOpen(keyTaken: taken) else { continue }
            do { try openEntry(spec.requireNativeHostEntry(), dynamic: true) }
            catch { spec.reject(error.localizedDescription) }
        }
    }

    fileprivate func handleRequest(slotIndex: Int, request: WindowHandleRequest) {
        guard slotIndex < slots.count else { return }
        let slot = slots[slotIndex]
        guard !slot.isTornDown else { return }
        let win = slot.window
        switch request {
        case .minimize:
            RuneMacWindowConfig.minimize(win, launcher: slot.entry.macosWindow.launcher)
        case .focus:
            guard slot.view.inspection?.backgroundLocked != true else { return }
            slot.view.orderWindow { [weak slot, weak win] in
                guard let slot, let win else { return }
                if win.isMiniaturized { win.deminiaturize(nil) }
                if slot.entry.macosWindow.nonactivatingPanel {
                    win.orderFrontRegardless()
                    win.makeKey()
                } else {
                    win.makeKeyAndOrderFront(nil)
                    NSApplication.shared.activate(ignoringOtherApps: true)
                }
            }
        case .open, .show:
            slot.view.orderWindow { [weak slot, weak win] in
                guard let slot, let win else { return }
                slot.isHiddenOrClosed = false
                slot.entry.publishWindowVisibility(true)
                if win.isMiniaturized { win.deminiaturize(nil) }
                if request == .open && !slot.entry.macosWindow.nonactivatingPanel && slot.view.inspection?.backgroundLocked != true {
                    win.makeKeyAndOrderFront(nil)
                } else {
                    win.orderFrontRegardless()
                }
                if !slot.entry.macosWindow.launcher { slot.view.requestRender() }
            }
        case .hide:
            slot.isHiddenOrClosed = true
            slot.entry.publishWindowVisibility(false)
            win.orderOut(nil)
            slot.view.didHideWindowNow()
            slot.stepRest(.unseen)
        case .close:
            MacOSWindowLifecycle.close(win)
        case .setPosition(let x, let y):
            (slot.runtime as? any WindowFrameRuntime)?.cancelFirstFitCentering()
            MacOSWindowOrigin.setPosition(of: win, x: CGFloat(x), y: CGFloat(y))
        case .setAlwaysOnTop(let on):
            win.level = on ? .floating : .normal
        case .resize(let w, let h, let animate):
            slot.view.requestWindowFrame(WindowFrameRequest(size: (w, h), animate: animate))
        case .setFrame(let request):
            slot.view.requestWindowFrame(request)
        case let .setOuterFrame(x, y, width, height):
            slot.view.setOuterFrame((x, y), size: (width, height))
        case .zoom:
            slot.view.zoomWindow()
        case .center:
            slot.view.requestWindowFrame(WindowFrameRequest(center: true))
        case .setTitle(let title):
            slot.entry.setWindowTitle(title, runtimeObj: slot.runtime)
            win.title = title
        case .setTaskbar(let state):
            slot.taskbar.set(state)
        case .flash(let on):
            slot.userAttention?.apply(on ? .informational : nil, to: win)
        case .requestAttention(let attention):
            slot.userAttention?.apply(attention, to: win)
        case .setClickThrough(let on):
            slot.view.windowEffects.setClickThrough(on, window: win)
        case .opacity, .bindOpacity, .setTransparent:
            slot.view.requestWindowEffect(request)
        }
    }

    private func closesGroup(_ index: Int) -> Bool {
        guard attachedPrimary == nil, !slots[index].entry.keepRunning, !runOptions.accessory else { return false }
        return !slots.contains {
            $0.slotIndex != index && !$0.isTornDown && !$0.entry.secondary && !SharedStateRegistry.isShared($0.entry.handle)
        }
    }

    func primaryWillClose(slot index: Int) {
        if closesGroup(index) { lifecycle.closingLastPrimary(slots[index].window) }
    }

    func handlePrimaryClosed(slot slotIndex: Int) {
        if closesGroup(slotIndex) {
            MacOSWindowLifecycle.requestQuit()
        } else {
            lifecycle.remove(slots[slotIndex].window)
        }
    }

    public func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        !runOptions.accessory && !slots.contains { $0.entry.keepRunning && !$0.isTornDown }
    }

    func openDockArgument(_ argument: String) {
        let target = slots.first { !$0.isTornDown && $0.entry.receivesOpenUrls }
        guard let target else { return }
        target.entry.runOpenUrlHook(runtimeObj: target.runtime, url: argument)
        target.view.requestRender()
    }

    public func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        MacOSWindowLifecycle.applicationShouldTerminate()
    }

    public func applicationWillTerminate(_ notification: Notification) {
        devState?.finish(devStateEntries)
        lifecycle.willTerminate()
        for slot in slots {
            slot.entry.fireOnWindowReleased()
            RuneStartup.started { try slot.view.finishTrace() }
            slot.view.stopTimer()
            slot.view.cancelPreparedText()
            slot.rest.cancel()
        }
        finishDisplay()
        InteractionOutbox.flush()
        QuitLifecycle.runQuitHooksIfOwed()
        ReadySignal.clear()
        if let fastHook = QuitLifecycle.activeFastExitHook() {
            QuitLifecycle.endFast(fastHook)
        }
        // NSApplication.terminate can exit before run() unwinds.
        Clipboard.shutdownNative()
        RuneStartup.shutdownWindowGPU(terminating: true)
    }

    /// Also used by the app delegate for peers opened by a single-window app.
    func reopenSessions() -> [NativeReopen.Session] {
        slots.filter { !$0.isTornDown }.map { slot in
            NativeReopen.Session(
                candidate: { [weak slot] in
                    guard let slot, !slot.isTornDown, !slot.view.terminalGpuFailure else { return nil }
                    let window = slot.window
                    let minimized = window.isMiniaturized && !slot.isHiddenOrClosed
                    let shown = window.isVisible || (NSApp.isHidden && slot.entry.handle.isVisible)
                    return DesktopReopenCandidate(
                        reopenable: !slot.entry.macosWindow.nonactivatingPanel,
                        visible: !slot.isHiddenOrClosed && !minimized && shown,
                        minimized: minimized, hiddenAt: slot.reopenHiddenAt,
                        main: !slot.entry.secondary && !SharedStateRegistry.isShared(slot.entry.handle)
                    )
                },
                notify: { [weak slot] visible in
                    guard let slot else { return false }
                    let handled = slot.entry.runReopenHook(runtimeObj: slot.runtime, hasVisibleWindows: visible)
                    if handled { slot.view.requestRender() }
                    return handled
                },
                applyPending: { [weak slot] in
                    guard let slot else { return }
                    slot.entry.applyMacAppUpdates(runtimeObj: slot.runtime, window: slot.window,
                                                  at: slot.view.nowSeconds(), shortcuts: slot.shortcutGuard) {
                        slot.host?.handleRequest(slotIndex: slot.slotIndex, request: $0)
                    }
                    if !slot.isTornDown {
                        _ = slot.entry.applyMacShellRequests(runtimeObj: slot.runtime, window: slot.window)
                    }
                },
                reopen: { [weak slot] in
                    guard let slot else { return }
                    slot.host?.handleRequest(slotIndex: slot.slotIndex, request: .open)
                }
            )
        }
    }

    public func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        guard !MacOSWindowLifecycle.suppressReopen else { return false }
        return DesktopReopen.appKitHandles(sent: NativeReopen.send(reopenSessions()), appKitSeesVisible: flag)
    }
}

extension MacOSApp {
    /// Launches a multi-window application using `RuneMultiWindowHost`.
    @MainActor
    public static func runWindows(
        _ windows: [AnyWindowSpec],
        options: RunOptions = RunOptions(),
        arguments: [String]? = nil
    ) throws {
        try RuneMultiWindow.runWindows(windows, options: options, arguments: arguments)
    }
}
#endif
