import Foundation
import RuneI18n

public typealias HourCycle = RuneI18n.HourCycle

private final class HourCycleSettings: @unchecked Sendable {
    static let shared = HourCycleSettings()
    let lock = NSLock()
    var generation: UInt64 = 0
    var cached: HourCycle?
}

/// Invalidate the process snapshot, including reads by other windows.
internal func notifyHourCycleSettingChange() {
    let settings = HourCycleSettings.shared
    settings.lock.withLock {
        settings.generation &+= 1
        settings.cached = nil
    }
}

internal func hourCycleSettingGeneration() -> UInt64 {
    let settings = HourCycleSettings.shared
    return settings.lock.withLock { settings.generation }
}

#if os(Windows)
import WinSDK
#endif

/// Return the system's clock convention, including the native user's
/// explicit preference. In a view, Cx.systemHourCycle() also observes
/// per-window overrides and invalidates dependent memos.
public func systemHourCycle() -> HourCycle {
    PlatformHourCycle.current()
}

internal enum PlatformHourCycle {
    static func publish(_ cycle: HourCycle) {
        let settings = HourCycleSettings.shared
        settings.lock.withLock { settings.cached = cycle }
    }

    static var snapshot: HourCycle? {
        #if os(Android)
        HourCycle.androidHourCycle
        #else
        let settings = HourCycleSettings.shared
        return settings.lock.withLock { settings.cached }
        #endif
    }

    static func cached() -> HourCycle { snapshot ?? current() }

    static func current() -> HourCycle {
        let cycle = read()
        publish(cycle)
        return cycle
    }

    private static func read() -> HourCycle {
        #if os(macOS) || os(iOS)
        let template = DateFormatter.dateFormat(fromTemplate: "j", options: 0, locale: .autoupdatingCurrent)
        return template.flatMap(HourCycle.fromAppleFormatTemplate) ?? .h24
        #elseif os(Windows)
        for flag: UInt32 in [0x1003, 0x79] { // LOCALE_STIMEFORMAT, LOCALE_SSHORTTIME
            let count = GetLocaleInfoEx(nil, flag, nil, 0)
            guard count > 0 else { continue }
            var buffer = [WCHAR](repeating: 0, count: Int(count))
            let written = GetLocaleInfoEx(nil, flag, &buffer, count)
            guard written > 0 else { continue }
            let pattern = String(decoding: buffer.prefix(Int(written) - 1), as: UTF16.self)
            if let cycle = HourCycle.fromWindowsTimeFormat(pattern) { return cycle }
        }
        return .h24
        #elseif os(Android)
        return HourCycle.androidHourCycle ?? .h24
        #elseif os(WASI) && RUNE_BROWSER_TEXT
        return HourCycle.browserPreference() ?? snapshot ?? .h24
        #elseif os(WASI)
        return snapshot ?? .h24
        #else
        #if os(Linux)
        if let cycle = LinuxSystemSettings.current.hourCycle { return cycle }
        #endif
        let env = ProcessInfo.processInfo.environment
        return HourCycle.fromPOSIXEnv { env[$0] } ?? .h24
        #endif
    }
}

extension Cx {
    /// The preferred 12- or 24-hour clock, independent of the view locale.
    public func systemHourCycle() -> HourCycle {
        envState.systemHourCycle ?? PlatformHourCycle.cached()
    }

    public func uses24HourTime() -> Bool { systemHourCycle().is24Hour }
}

extension Runtime {
    public func systemHourCycle() -> HourCycle {
        cxSettings.systemHourCycle ?? PlatformHourCycle.cached()
    }

    /// Override this window's clock convention, including future OS updates.
    public func setSystemHourCycle(_ cycle: HourCycle) {
        cxSettings.systemHourCycleOverride = true
        guard cxSettings.systemHourCycle != cycle else { return }
        cxSettings.systemHourCycle = cycle
        hourCycleChanged()
    }

    private func hourCycleChanged() {
        // The memo environment already tracks changes to language settings.
        cxSettings.languagesGen &+= 1
        markNeedsCommit()
    }

    @discardableResult
    internal func syncOSHourCycle(_ cycle: HourCycle) -> Bool {
        guard !cxSettings.systemHourCycleOverride else { return false }
        let same = (cxSettings.systemHourCycle ?? PlatformHourCycle.snapshot) == cycle
        cxSettings.systemHourCycle = cycle
        guard !same else { return false }
        hourCycleChanged()
        return true
    }

    @discardableResult
    internal func syncOSHourCycle() -> Bool {
        guard !cxSettings.systemHourCycleOverride else { return false }
        return syncOSHourCycle(PlatformHourCycle.current())
    }

    /// A second window may already have published the new global snapshot.
    /// Compare live events against this window's last observed value only.
    @discardableResult
    internal func syncOSHourCycleEvent(_ cycle: HourCycle) -> Bool {
        guard !cxSettings.systemHourCycleOverride, cxSettings.systemHourCycle != cycle else { return false }
        cxSettings.systemHourCycle = cycle
        hourCycleChanged()
        return true
    }

    @discardableResult
    internal func receiveWebHourCycle(_ cycle: HourCycle) -> Bool {
        let changed = syncOSHourCycleEvent(cycle)
        #if os(WASI)
        PlatformHourCycle.publish(cycle)
        #endif
        return changed
    }

    @discardableResult
    internal func syncWindowsHourCycleIfChanged() -> Bool {
        let generation = hourCycleSettingGeneration()
        guard cxSettings.hourCycleSettingGeneration != generation else { return false }
        cxSettings.hourCycleSettingGeneration = generation
        return syncOSHourCycle()
    }
}
