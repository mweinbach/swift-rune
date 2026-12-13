@_spi(RuneRuntime) import RuneI18n

/// Allocate a native tracked token only for translators actually observed
/// by a region, selector, read scope or an explicit token subscription.
final class RuneLocaleObserver: LocaleReadObserver {
    static let installed: Void = LocaleReadTracking.install { revision, explicit in
        guard explicit || TrackedRecorder.isRecording else { return nil }
        return RuneLocaleObserver(revision)
    }

    let token: TrackedToken

    private init(_ revision: UInt64) {
        token = TrackedIDGenerator.allocate()
        if revision != 0 { publish(revision) }
    }

    deinit { TrackedIDGenerator.remove(token.id) }

    func record(_ version: UInt64) {
        TrackedRecorder.record(id: token.id, version: version)
    }

    func publish(_ revision: UInt64) {
        TrackedIDGenerator.setVersion(revision, for: token.id)
    }
}

extension I18n {
    /// The framework signal backing localeToken(), for APIs accepting a
    /// TrackedToken. Obtaining either token does not subscribe the caller.
    public func trackedLocaleToken() -> TrackedToken {
        _ = RuneLocaleObserver.installed
        guard let signal = localeTokenObserver() as? RuneLocaleObserver else {
            preconditionFailure("Rune's locale observer is unavailable")
        }
        return signal.token
    }
}
