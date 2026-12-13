// The macOS shell's side of `window/chrome.rs::sync_chrome`: place the traffic lights for the
// window's chrome and titlebar as the view set them, then tell the runtime what the window's
// controls take of the titlebar (`set_titlebar_inset`, `set_chrome_insets`, `set_full_screen_top_inset`).

import Foundation
import RuneMotion

// MARK: - macOS Full-Screen Transition & Revealed Menu-Bar Inset (`window/chrome/full_screen.rs`, #2203, #2808)

/// Full-screen transition phase of a macOS window (`window/chrome/full_screen.rs::State`).
public enum MacOSFullScreenState: Equatable, Sendable {
    case windowed
    case entering
    case fullScreen
    case exiting

    public static func fromOS(winitFullScreen: Bool, styleMaskFullScreen: Bool) -> Self {
        if styleMaskFullScreen {
            return .fullScreen
        } else if winitFullScreen {
            return .entering
        } else {
            return .windowed
        }
    }

    public var isFullScreen: Bool {
        self == .entering || self == .fullScreen
    }
}

/// Events driving `MacOSFullScreenState` (`window/chrome/full_screen.rs::Event`).
public enum MacOSFullScreenEvent: Equatable, Sendable {
    case willEnter
    case didEnter
    case willExit
    case didExit
    case sync(winitFullScreen: Bool, styleMaskFullScreen: Bool)
}

/// Side effects requested by a full-screen transition (`window/chrome/full_screen.rs::Effect`).
public enum MacOSFullScreenEffect: Equatable, Sendable {
    case redraw
}

/// Advances the macOS full-screen transition state machine (`#2203`).
@discardableResult
public func stepMacOSFullScreen(
    _ state: inout MacOSFullScreenState,
    _ event: MacOSFullScreenEvent
) -> [MacOSFullScreenEffect] {
    let next: MacOSFullScreenState
    switch (state, event) {
    case (.windowed, .willEnter), (.exiting, .willEnter):
        next = .entering
    case (.entering, .willEnter), (.fullScreen, .willEnter):
        return []

    case (.windowed, .didEnter), (.entering, .didEnter), (.exiting, .didEnter):
        next = .fullScreen
    case (.fullScreen, .didEnter):
        return []

    case (.fullScreen, .willExit), (.entering, .willExit):
        next = .exiting
    case (.windowed, .willExit), (.exiting, .willExit):
        return []

    case (.entering, .didExit), (.fullScreen, .didExit), (.exiting, .didExit):
        next = .windowed
    case (.windowed, .didExit):
        return []

    case (.windowed, .sync(_, true)):
        next = .fullScreen
    case (.windowed, .sync(_, false)):
        return []

    case (.entering, .sync(false, false)),
         (.fullScreen, .sync(false, false)),
         (.exiting, .sync(false, false)):
        next = .windowed
    case (.entering, .sync), (.fullScreen, .sync), (.exiting, .sync):
        return []
    }
    state = next
    return [.redraw]
}

/// Pure helpers for macOS full-screen state, titlebar inset guard, revealed top inset, and double-click action.
public enum MacOSChromeLogic {
    /// Adopted panels never enter full screen (`window_is_full_screen`).
    public static func windowIsFullScreen(state: MacOSFullScreenState, isPanel: Bool) -> Bool {
        !isPanel && state.isFullScreen
    }

    /// Target full-screen state for `toggleFullScreen`, reversing mid-transition (`toggle_target`).
    public static func toggleTarget(state: MacOSFullScreenState, isPanel: Bool) -> Bool? {
        isPanel ? nil : !state.isFullScreen
    }

    /// Whether `titlebarInset` may measure the traffic-light zoom button (`can_read_titlebar_inset`).
    public static func canReadTitlebarInset(
        state: MacOSFullScreenState,
        styleMaskFullScreen: Bool,
        fullSizeContentView: Bool,
        buttonVisible: Bool,
        buttonInWindow: Bool
    ) -> Bool {
        !state.isFullScreen
            && !styleMaskFullScreen
            && fullSizeContentView
            && buttonVisible
            && buttonInWindow
    }

    /// Snapshot of AppKit full-screen geometry for computing the revealed menu bar + titlebar inset (`#2808`).
    public struct TopInsetSample: Equatable, Sendable {
        public var windowFrame: [Double]
        public var contentLayoutRect: [Double]
        public var hasDetachedTitlebarWindow: Bool
        public var detachedTitlebarRect: [Double]?
        public var menuBarHeight: Double

        public init(
            windowFrame: [Double],
            contentLayoutRect: [Double],
            hasDetachedTitlebarWindow: Bool = false,
            detachedTitlebarRect: [Double]? = nil,
            menuBarHeight: Double = 0.0
        ) {
            self.windowFrame = windowFrame
            self.contentLayoutRect = contentLayoutRect
            self.hasDetachedTitlebarWindow = hasDetachedTitlebarWindow
            self.detachedTitlebarRect = detachedTitlebarRect
            self.menuBarHeight = menuBarHeight
        }
    }

    /// Computes revealed macOS full-screen menu bar + titlebar height in window points (`revealed_top_inset`, `#2808`).
    public static func revealedTopInset(
        state: MacOSFullScreenState,
        styleMaskFullScreen: Bool,
        sample: TopInsetSample
    ) -> Float {
        guard state == .fullScreen, styleMaskFullScreen, sample.windowFrame.count >= 4 else {
            return 0.0
        }
        let wx = sample.windowFrame[0]
        let wy = sample.windowFrame[1]
        let ww = sample.windowFrame[2]
        let wh = sample.windowFrame[3]
        guard wx.isFinite, wy.isFinite, ww.isFinite, wh.isFinite, ww > 0, wh > 0 else {
            return 0.0
        }
        let winTop = wy + wh
        let winRight = wx + ww
        let maxInset = wh * 0.5

        if sample.hasDetachedTitlebarWindow {
            guard let tb = sample.detachedTitlebarRect, tb.count >= 4 else {
                return 0.0
            }
            let (tx, ty, tw, th) = (tb[0], tb[1], tb[2], tb[3])
            guard tx.isFinite, ty.isFinite, tw.isFinite, th.isFinite, tw > 0, th > 0 else {
                return 0.0
            }
            if tx + tw <= wx || tx >= winRight {
                return 0.0
            }
            let menuBar = sample.menuBarHeight.isFinite ? max(0.0, sample.menuBarHeight) : 0.0
            let maxTopGap = max(menuBar + 24.0, 64.0)
            let tbTop = ty + th
            if tbTop < winTop - maxTopGap {
                return 0.0
            }
            let overlap = winTop - ty
            guard overlap.isFinite, overlap > 0, overlap < maxInset else {
                return 0.0
            }
            return Float(overlap)
        }

        guard sample.contentLayoutRect.count >= 4 else { return 0.0 }
        let cy = sample.contentLayoutRect[1]
        let ch = sample.contentLayoutRect[3]
        guard cy.isFinite, ch.isFinite, ch > 0 else {
            return 0.0
        }
        let inset = wh - (cy + ch)
        guard inset.isFinite, inset > 0, inset < maxInset else {
            return 0.0
        }
        return Float(inset)
    }

    /// Resolved macOS titlebar double-click action (`DoubleClickAction`).
    public enum DoubleClickAction: Equatable, Sendable {
        case minimize
        case zoom
        case none
    }

    /// Maps `AppleActionOnDoubleClick`; adopted panels always return `.none`.
    public static func doubleClickAction(setting: String?, isPanel: Bool) -> DoubleClickAction {
        if isPanel { return .none }
        switch setting {
        case "Minimize": return .minimize
        case "None": return .none
        default: return .zoom
        }
    }
}

/// AppKit reports geometry while entering and leaving full screen too. Those intermediate
/// rectangles belong to the animation and must not reveal the menu or change the layout.
struct MacFullScreenTracking {
    private(set) var state: MacOSFullScreenState
    private let panel: Bool
    private var changed = false

    init(styleMaskFullScreen: Bool, isPanel: Bool) {
        panel = isPanel
        state = styleMaskFullScreen && !isPanel ? .fullScreen : .windowed
    }

    mutating func observe(_ event: MacOSFullScreenEvent) -> Bool {
        guard !panel else { return false }
        let effects = stepMacOSFullScreen(&state, event)
        // A host sync runs as part of a redraw. Only notifications need to wake it.
        if case .sync = event { return false }
        guard effects.contains(.redraw) else { return false }
        changed = true
        return true
    }

    mutating func geometryChanged() -> Bool {
        guard state == .fullScreen else { return false }
        changed = true
        return true
    }

    mutating func takeChanged() -> Bool {
        defer { changed = false }
        return changed
    }
}

#if os(macOS)
import AppKit

extension Runtime {
    /// `window/chrome.rs::sync_chrome`: the frame chrome and band height follow the view's
    /// `Cx::set_titlebar` / `Cx::titlebar_height` (`titlebar_set()`) over `App::titlebar`.
    /// Shells call it on creation, resize, scale change, full screen, uncovering and
    /// `takeTitlebarChanged()`; an unchanged result does not re-run the view.
    @MainActor
    public func syncWindowChrome(
        window: NSWindow,
        chrome: Chrome,
        titlebar: Titlebar?,
        fullScreenState: MacOSFullScreenState? = nil
    ) {
        let state = fullScreenState ?? MacOSFullScreenState.fromOS(
            winitFullScreen: window.styleMask.contains(.fullScreen),
            styleMaskFullScreen: window.styleMask.contains(.fullScreen)
        )
        let isPanel = window is NSPanel
        let insets = RuneMacWindowConfig.syncChrome(
            window: window,
            chrome: chrome,
            titlebar: titlebar,
            titlebarSet: viewTitlebarOverride
        )
        let topInset = RuneMacWindowConfig.fullScreenTopInset(window: window, state: state)
        setTitlebarInset(RuneTrafficLights.titlebarInset(window, fullScreenState: state))
        setChromeInsets(insets.withTop(topInset))
        setFullScreenState(MacOSChromeLogic.windowIsFullScreen(state: state, isPanel: isPanel))
        setMaximizedState(RuneMacWindowConfig.isMaximized(window))
    }

    /// `syncWindowChrome(window:chrome:titlebar:)` for a type-erased `NSWindow`.
    @MainActor
    internal func syncWindowChrome(windowObject: AnyObject, chrome: Chrome, titlebar: Titlebar?) {
        guard let window = windowObject as? NSWindow else { return }
        syncWindowChrome(window: window, chrome: chrome, titlebar: titlebar,
                         fullScreenState: sync2921.hostedFullScreenState)
    }
}

/// Watches the window events after which upstream re-syncs its chrome outside a resize:
/// will/did enter or leave full screen (`#2203`, `#2808`), and uncovering (`window/sight.rs`).
@MainActor
final class WindowChromeWatch {
    private var tokens: [NSObjectProtocol] = []
    private let watch: FullScreenWatch
    var fullScreenState: MacOSFullScreenState { watch.state }

    init(window: NSWindow, onChange: @escaping @MainActor (MacOSFullScreenState) -> Void) {
        watch = FullScreenWatch(window: window, onStateChange: onChange)
        tokens.append(NotificationCenter.default.addObserver(
            forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: .main
        ) { [weak self, weak window] _ in
            MainActor.assumeIsolated {
                guard let self, let window, !WindowCoverWatch.occluded(window) else { return }
                let maskFS = window.styleMask.contains(.fullScreen)
                self.watch.sync(winitFullScreen: maskFS, styleMaskFullScreen: maskFS)
                onChange(self.fullScreenState)
            }
        })
    }

    convenience init(window: NSWindow, onChange: @escaping @MainActor () -> Void) {
        self.init(window: window) { _ in onChange() }
    }

    isolated deinit {
        for token in tokens {
            NotificationCenter.default.removeObserver(token)
        }
    }
}
#endif
