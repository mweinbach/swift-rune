import Foundation
import Rune

/// Centered / padded workspace page frame (`rune_kit::shell::split::page::Page`), also supporting
/// `SplitView`-matched toolbar/chrome framing (`init(key:content:)`, `.title`, `.flatMain`,
/// `.toolbarInPanel`).
public struct Page<State> {
    private var keyId: String
    private var maxW: Float?
    private var pad: Float = 24.0
    private var gapVal: Float = 20.0
    private var scrollable: Bool = true
    private var headerEl: El<State>?
    private var childrenEls: [El<State>] = []
    private var shellToolbar: Toolbar<State>?
    private var titlebarInsetValue: Float = 0
    private var pastLightsOffset: Float = 8.0
    private var edgeOffset: Float = 12.0
    private var frameInsetOverride: Float? = nil
    private var flatMainValue: Bool = false
    private var toolbarInPanelValue: Bool = false
    private var usesShellFrame: Bool = false

    public init(key: String = "page") {
        self.keyId = key
    }

    public init(key: String = "page", content: El<State>) {
        self.keyId = key
        self.childrenEls = [content]
        self.usesShellFrame = true
    }

    public func maxWidth(_ value: Float) -> Self { var c = self; c.maxW = max(1, value); return c }
    public func padding(_ value: Float) -> Self { var c = self; c.pad = max(0, value); return c }
    public func gap(_ value: Float) -> Self { var c = self; c.gapVal = max(0, value); return c }
    public func scrollable(_ enabled: Bool) -> Self { var c = self; c.scrollable = enabled; return c }
    public func header(_ element: El<State>?) -> Self { var c = self; c.headerEl = element; return c }
    public func child(_ element: El<State>) -> Self { var c = self; c.childrenEls.append(element); return c }
    public func children(_ elements: [El<State>]) -> Self { var c = self; c.childrenEls.append(contentsOf: elements); return c }

    public func title(_ value: String) -> Self {
        var c = self
        c.usesShellFrame = true
        c.shellToolbar = (c.shellToolbar ?? Toolbar<State>(key: "\(keyId)-toolbar")).title(value)
        return c
    }

    public func center(_ element: El<State>) -> Self {
        var c = self
        c.usesShellFrame = true
        c.shellToolbar = (c.shellToolbar ?? Toolbar<State>(key: "\(keyId)-toolbar")).center(element)
        return c
    }

    public func leading(_ element: El<State>) -> Self {
        var c = self
        c.usesShellFrame = true
        c.shellToolbar = (c.shellToolbar ?? Toolbar<State>(key: "\(keyId)-toolbar")).leading(element)
        return c
    }

    public func trailing(_ element: El<State>) -> Self {
        var c = self
        c.usesShellFrame = true
        c.shellToolbar = (c.shellToolbar ?? Toolbar<State>(key: "\(keyId)-toolbar")).trailing(element)
        return c
    }

    public func toolbar(_ bar: Toolbar<State>) -> Self {
        var c = self
        c.usesShellFrame = true
        c.shellToolbar = bar
        return c
    }

    public func titlebarInset(_ points: Float) -> Self {
        var c = self
        c.usesShellFrame = true
        c.titlebarInsetValue = max(0, points)
        return c
    }

    public func pastLights(_ pastLights: Float, edge: Float) -> Self {
        var c = self
        c.usesShellFrame = true
        c.pastLightsOffset = max(0, pastLights)
        c.edgeOffset = max(0, edge)
        return c
    }

    /// The window background showing around the content pane (default 8 points, or 0 points
    /// when `flatMain` is enabled, matching `SplitView.frameInset`).
    public func frameInset(_ points: Float) -> Self {
        var c = self
        c.usesShellFrame = true
        c.frameInsetOverride = max(0, points)
        return c
    }

    /// Draws the content pane flat instead of as a rounded card, matching `SplitView.flatMain` (`#1898`).
    public func flatMain(_ on: Bool = true) -> Self {
        var c = self
        c.usesShellFrame = true
        c.flatMainValue = on
        return c
    }

    public func toolbarInPanel(_ inside: Bool = true) -> Self {
        var c = self
        c.usesShellFrame = true
        c.toolbarInPanelValue = inside
        return c
    }

    public func build(_ k: Kit) -> El<State> {
        if usesShellFrame {
            let frame = frameInsetOverride ?? (flatMainValue ? 0.0 : SplitView<State>.defaultFrameInset)
            let clearX = titlebarInsetValue > 0 ? titlebarInsetValue + pastLightsOffset : edgeOffset
            let tbPad = toolbarInPanelValue ? max(0, clearX - frame) : clearX
            let bar = (shellToolbar ?? Toolbar<State>(key: "\(keyId)-toolbar"))
                .inset(leading: max(0, tbPad - 12))
                .build(k)
            let bodyContent: El<State> = childrenEls.count == 1
                ? childrenEls[0]
                : col().key("\(keyId)-content").sizeFull().children(childrenEls)

            var panel: El<State> = col()
                .key("\(keyId)-main-pane")
                .role(.main)
                .sizeFull()
                .bg(k.c.bgBase)
            if flatMainValue {
                if !toolbarInPanelValue {
                    panel = panel.borderSides(top: 1.0, color: k.c.borderMuted)
                }
            } else {
                panel = panel
                    .rounded(k.radius.lg)
                    .border(1.0, k.c.borderMuted)
                    .clipRounded(k.radius.lg)
            }

            if toolbarInPanelValue {
                panel = panel
                    .child(bar)
                    .child(el().key("\(keyId)-body").grow(1).minH(0).wFull().child(bodyContent))
                var outer: El<State> = col()
                    .key(keyId)
                    .sizeFull()
                    .bg(k.c.bgDeep)
                if frame > 0 {
                    outer = outer.child(el().key("\(keyId)-titlebar-strip").wFull().h(frame).windowDrag())
                }
                return outer.child(el().grow(1).minH(0).wFull().px(frame).pb(frame).child(panel))
            } else {
                panel = panel.child(bodyContent)
                return col()
                    .key(keyId)
                    .sizeFull()
                    .bg(k.c.bgDeep)
                    .child(bar)
                    .child(el().grow(1).minH(0).wFull().px(frame).pb(frame).child(panel))
            }
        }

        var inner: El<State> = col()
            .key("\(keyId)-inner")
            .wFull()
            .gap(gapVal)
            .p(pad)
        if let maxW {
            inner = inner.maxW(maxW)
        }
        if let headerEl {
            inner = inner.child(headerEl)
        }
        inner = inner.children(childrenEls)

        var outer: El<State> = col()
            .key(keyId)
            .sizeFull()
            .itemsCenter()
            .bg(k.c.page)
        if scrollable {
            outer = outer.scroll()
        }
        return outer.child(inner)
    }
}
