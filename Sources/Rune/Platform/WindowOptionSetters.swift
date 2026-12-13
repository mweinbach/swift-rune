/// Portable window attributes can be set before or after attaching native settings.
/// A setter changes just that property and retains all previous overrides.
public extension WindowOptions {
    private func setting<Value>(_ key: WritableKeyPath<Self, Value>, _ value: Value) -> Self {
        var copy = self
        copy[keyPath: key] = value
        return copy
    }

    func transparent(_ value: Bool) -> Self { setting(\.transparent, value) }
    func borderless(_ value: Bool) -> Self { setting(\.borderless, value) }
    func clickThrough(_ value: Bool) -> Self { setting(\.clickThrough, value) }
    func alwaysOnTop(_ value: Bool) -> Self { setting(\.alwaysOnTop, value) }
    func visible(_ value: Bool) -> Self { setting(\.visible, value) }
    func resizable(_ value: Bool) -> Self { setting(\.resizable, value) }
    func position(_ value: (Int32, Int32)) -> Self { setting(\.position, value) }
    func physicalSize(_ value: (UInt32, UInt32)) -> Self { setting(\.physicalSize, value) }
    func minSize(_ value: Vec2) -> Self { setting(\.minSize, value) }
    func maxSize(_ value: Vec2) -> Self { setting(\.maxSize, value) }
    func minSize(_ value: (Float, Float)) -> Self { minSize(Vec2(value.0, value.1)) }
    func maxSize(_ value: (Float, Float)) -> Self { maxSize(Vec2(value.0, value.1)) }
}

public extension ConfiguredWindowOptions {
    private func editing(_ edit: (WindowOptions) -> WindowOptions) -> Self {
        var copy = self
        copy.options = edit(options)
        return copy
    }

    func transparent(_ value: Bool) -> Self { editing { $0.transparent(value) } }
    func borderless(_ value: Bool) -> Self { editing { $0.borderless(value) } }
    func clickThrough(_ value: Bool) -> Self { editing { $0.clickThrough(value) } }
    func alwaysOnTop(_ value: Bool) -> Self { editing { $0.alwaysOnTop(value) } }
    func visible(_ value: Bool) -> Self { editing { $0.visible(value) } }
    func resizable(_ value: Bool) -> Self { editing { $0.resizable(value) } }
    func position(_ value: (Int32, Int32)) -> Self { editing { $0.position(value) } }
    func physicalSize(_ value: (UInt32, UInt32)) -> Self { editing { $0.physicalSize(value) } }
    func minSize(_ value: Vec2) -> Self { editing { $0.minSize(value) } }
    func maxSize(_ value: Vec2) -> Self { editing { $0.maxSize(value) } }
    func minSize(_ value: (Float, Float)) -> Self { editing { $0.minSize(value) } }
    func maxSize(_ value: (Float, Float)) -> Self { editing { $0.maxSize(value) } }

    func inspectDenyInput(_ deny: Bool = true) -> Self { editing { $0.inspectDenyInput(deny) } }
    func isInspectInputDenied() -> Bool { options.isInspectInputDenied() }

    func macos(_ native: MacWindowOptions) -> Self { macos { _ in native } }
    func windows(_ native: WindowsWindowOptions) -> Self { windows { _ in native } }
}

extension MacWindowOptions {
    public func showTitle(_ show: Bool) -> Self {
        var copy = self
        copy.showTitle = show
        return copy
    }

    internal func hidesNativeTitle(fullSizeContent: Bool) -> Bool {
        hidesTitle || (fullSizeContent && !showTitle)
    }

    /// Standalone windows accept the click which brings the app forward by default.
    internal var effectiveAcceptsFirstMouse: Bool { acceptsFirstMouse ?? true }
}
