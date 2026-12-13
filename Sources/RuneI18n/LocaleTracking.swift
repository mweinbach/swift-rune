import Foundation

/// Rune installs this bridge on the first tracked scope. A standalone
/// catalog doesn't need the UI framework or a global per-translation cache.
@_spi(RuneRuntime)
public protocol LocaleReadObserver: AnyObject, Sendable {
    func record(_ version: UInt64)
    func publish(_ revision: UInt64)
}

@_spi(RuneRuntime)
public enum LocaleReadTracking {
    public typealias Factory = @Sendable (UInt64, Bool) -> (any LocaleReadObserver)?
    private final class Registration: @unchecked Sendable {
        let lock = NSLock()
        var factory: Factory?
    }
    private static let registration = Registration()

    public static func install(_ factory: @escaping Factory) {
        registration.lock.withLock { registration.factory = factory }
    }

    static func make(_ revision: UInt64, force: Bool) -> (any LocaleReadObserver)? {
        let factory = registration.lock.withLock { registration.factory }
        return factory?(revision, force)
    }
}

/// A detached identity. Holding a token does not extend a translator's life.
public struct I18nLocaleToken: Hashable, Sendable {
    fileprivate final class Reference: @unchecked Sendable {
        weak var cell: LocaleCell?
    }
    fileprivate let reference: Reference

    public var id: ObjectIdentifier { ObjectIdentifier(reference) }
    public var version: UInt64 { reference.cell?.snapshot().revision ?? .max }
    public func record() { _ = reference.cell?.read() }

    public static func == (lhs: Self, rhs: Self) -> Bool { lhs.reference === rhs.reference }
    public func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

struct LocaleSnapshot: Sendable {
    let index: Int
    let locale: LocaleInfo
    var revision: UInt64
}

/// Publish the locale, its formatter identity and the tracked revision as
/// a single operation. Readers record the version they actually observed,
/// even when another thread changes the language before a lookup completes.
final class LocaleCell: @unchecked Sendable {
    private let lock = NSLock()
    private var value: LocaleSnapshot
    private var observer: (any LocaleReadObserver)?
    private var identity: I18nLocaleToken?
    private var formats: [String: LocaleFormats] = [:]

    init(_ index: Int, _ locale: LocaleInfo, revision: UInt64 = 0) {
        value = LocaleSnapshot(index: index, locale: locale, revision: revision)
    }

    func token() -> I18nLocaleToken {
        lock.withLock {
            if let identity { return identity }
            let ref = I18nLocaleToken.Reference()
            ref.cell = self
            let token = I18nLocaleToken(reference: ref)
            identity = token
            return token
        }
    }

    func snapshot() -> LocaleSnapshot { lock.withLock { value } }

    func read() -> LocaleSnapshot {
        let (current, reader) = lock.withLock {
            if observer == nil { observer = LocaleReadTracking.make(value.revision, force: false) }
            return (value, observer)
        }
        reader?.record(current.revision)
        return current
    }

    func trackedTokenObserver() -> (any LocaleReadObserver)? {
        lock.withLock {
            if observer == nil { observer = LocaleReadTracking.make(value.revision, force: true) }
            return observer
        }
    }

    func set(_ index: Int, _ locale: LocaleInfo) -> Bool {
        lock.withLock {
            guard value.index != index || value.locale.tag != locale.tag else { return false }
            value = LocaleSnapshot(index: index, locale: locale, revision: value.revision &+ 1)
            observer?.publish(value.revision)
            return true
        }
    }

    func invalidate() {
        lock.withLock {
            value.revision &+= 1
            observer?.publish(value.revision)
        }
    }

    func formatter(for locale: LocaleInfo) -> LocaleFormats {
        let tag = locale.tag
        if let value = lock.withLock({ formats[tag] }) { return value }
        let next = LocaleFormats(tag)
        return lock.withLock {
            if let existing = formats[tag] { return existing }
            formats[tag] = next
            return next
        }
    }
}

/// Explicit switch for a shared app-wide locale. Unlike ordinary value
/// mutations, these operations publish to every reader of this locale cell.
public struct LocaleController: Sendable {
    fileprivate let translator: I18n

    @discardableResult
    public func setLocale(_ index: Int) -> Bool {
        let locales = translator.locales
        guard locales.indices.contains(index) else { return false }
        return translator.localeCell.set(index, locales[index])
    }

    @discardableResult
    public func setLocale(_ tag: String) -> Bool {
        guard let (index, locale) = translator.target(tag) else { return false }
        return translator.localeCell.set(index, locale)
    }

    public func invalidate() { translator.localeCell.invalidate() }
}

extension I18n {
    /// Hold this controller to publish language changes across threads.
    /// A subsequent ordinary mutation of a translator copy detaches it.
    public var localeController: LocaleController { LocaleController(translator: self) }

    /// Returns the active catalog index and records a dependency.
    public func locale() -> Int { localeIndex }

    /// Query from event handlers and logging without subscribing a view.
    public func localeUntracked() -> Int { localeCell.snapshot().index }

    public func localeToken() -> I18nLocaleToken { localeCell.token() }

    /// Catalog contents are immutable or explicitly shared deferred tables.
    /// This copy has an independent current locale and revision signal.
    public func detached() -> Self {
        var copy = self
        let value = localeCell.snapshot()
        copy.localeCell = LocaleCell(value.index, value.locale, revision: value.revision)
        return copy
    }

    @_spi(RuneRuntime)
    public func localeTokenObserver() -> (any LocaleReadObserver)? { localeCell.trackedTokenObserver() }
}
