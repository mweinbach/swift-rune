// crates/rune/src/{runtime/system_settings,window/handle/appearance}.rs
internal final class SystemChromeSignal {
    let reads = ViewReadDependency()
    var value = SystemChrome()
    var applied = SystemChrome()
    weak var handle: WindowHandle?
}

extension Cx {
    /// The current screen preferences. Reading this value inside a memo or
    /// region invalidates only the scopes that depend on it.
    public func systemChrome() -> SystemChrome {
        guard let signal = envState.systemChrome else { return SystemChrome() }
        signal.reads.record()
        return signal.value
    }
}

extension App {
    public func systemChrome(_ chrome: SystemChrome) -> Self {
        var copy = self
        copy.systemChromeValue = chrome
        return copy
    }
}

extension AppSpec {
    public func systemChrome(_ chrome: SystemChrome) -> Self {
        var copy = self
        copy.systemChrome = chrome
        return copy
    }
}

extension AppWindowSpec {
    public func systemChrome(_ chrome: SystemChrome) -> Self {
        var copy = self
        copy.systemChrome = chrome
        copy.appSpec.systemChrome = chrome
        return copy
    }
}

extension SharedWindowSpec {
    public func systemChrome(_ chrome: SystemChrome) -> Self {
        var copy = self
        copy.systemChrome = chrome
        return copy
    }
}

extension Tx {
    /// The last request made during this turn wins.
    public mutating func setSystemChrome(_ chrome: SystemChrome) {
        runtimeActions["systemChrome"] = chrome
    }

    internal var systemChromeRequest: SystemChrome? {
        runtimeActions["systemChrome"] as? SystemChrome
    }
}

extension Runtime {
    public func systemChrome() -> SystemChrome { systemChromeSignal.value }

    internal func seedSystemChrome(_ chrome: SystemChrome) {
        systemChromeSignal.value = chrome
        systemChromeSignal.applied = chrome
        systemChromeSignal.handle?.seedSystemChrome(chrome)
    }

    internal func attachSystemChromeHandle(_ handle: WindowHandle) {
        systemChromeSignal.handle = handle
        handle.seedSystemChrome(systemChrome())
    }

    @discardableResult
    public func setSystemChrome(_ chrome: SystemChrome) -> Bool {
        guard chrome != systemChromeSignal.value else { return false }
        systemChromeSignal.value = chrome
        systemChromeSignal.handle?.setSystemChromeState(chrome)
        _ = systemChromeSignal.reads.changed(in: memo)
        markNeedsCommit()
        return true
    }

    /// Keep the immediate WindowHandle projection and acknowledge the
    /// coalesced change at the same boundary as a native controller.
    func publishHeadlessSystemChrome(to handle: WindowHandle?) {
        if let chrome = takeSystemChromeChange() { handle?.setSystemChromeState(chrome) }
    }

    /// Coalesce pending requests, including a switch back to the last
    /// configuration the native controller has already applied.
    internal func takeSystemChromeChange() -> SystemChrome? {
        let current = systemChromeSignal.value
        guard current != systemChromeSignal.applied else { return nil }
        systemChromeSignal.applied = current
        return current
    }
}
