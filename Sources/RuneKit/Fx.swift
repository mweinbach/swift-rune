import Foundation
import Rune

/// Supply a custom decorator that can operate on any app's elements.
/// The concrete state type, descendants and event handlers are preserved.
public protocol FxModifier {
    func apply<State>(_ element: El<State>) -> El<State>
}

private protocol FxNode {
    func applying(_ modifier: any FxModifier) -> Self
    func effect(_ id: UInt64) -> Self
    func effectBleed(_ bleed: Float) -> Self
    func effectData(_ data: SIMD4<Float>) -> Self
    func effectBackdrop(_ on: Bool) -> Self
    func effectAppliesOpacity(_ on: Bool) -> Self
    func effectFallback(_ fill: Color) -> Self
    func effectFallbackBorder(_ width: Float, _ color: Color) -> Self
    func shader(_ shader: ElementShader) -> Self
}

extension El: FxNode {
    fileprivate func applying(_ modifier: any FxModifier) -> Self { modifier.apply(self) }
}

/// The state-independent surface of an element passed to a GPU decorator.
/// A named effect can be installed once and used in differently typed windows.
public struct FxElement {
    fileprivate let node: any FxNode

    public func applying(_ modifier: some FxModifier) -> Self { Self(node: node.applying(modifier)) }
    public func effect(_ mark: UInt32) -> Self { Self(node: node.effect(UInt64(mark))) }
    public func effectBleed(_ bleed: Float) -> Self { Self(node: node.effectBleed(bleed)) }
    public func effectData(_ data: SIMD4<Float>) -> Self { Self(node: node.effectData(data)) }
    public func effectBackdrop(_ on: Bool = true) -> Self { Self(node: node.effectBackdrop(on)) }
    public func effectAppliesOpacity(_ on: Bool = true) -> Self { Self(node: node.effectAppliesOpacity(on)) }
    public func effectFallback(_ fill: Color) -> Self { Self(node: node.effectFallback(fill)) }
    public func effectFallbackBorder(_ width: Float, _ color: Color) -> Self {
        Self(node: node.effectFallbackBorder(width, color))
    }
    public func shader(_ shader: ElementShader) -> Self { Self(node: node.shader(shader)) }
}

public typealias FxFn = (FxElement) -> FxElement
public typealias SharedFx = @Sendable (FxElement) -> FxElement

/// A composable GPU effect. Named entries are resolved each time the view
/// builds, so hot-loaded plugins can replace or remove effects at runtime.
public struct Fx: CustomDebugStringConvertible {
    private enum Kind {
        case identity
        case function(FxFn)
        case closure(FxFn)
        case named(KitSourceKey)
    }
    private let kind: Kind
    private init(_ kind: Kind) { self.kind = kind }

    public init() { self.init(.identity) }
    public init(_ decorate: @escaping FxFn) { self.init(.closure(decorate)) }
    public static func identity() -> Self { Self() }
    public static func fromFn(_ function: @escaping FxFn) -> Self { Self(.function(function)) }
    public static func named(_ name: String) -> Self { Self(.named(KitSourceKey(name))) }
    public static func slot(_ mark: UInt32) -> Self { Self { $0.effect(mark) } }

    public var isIdentity: Bool {
        if case .identity = kind { return true }
        return false
    }

    public var debugDescription: String {
        switch kind {
        case .identity: "Fx.identity"
        case .function: "Fx.fromFn"
        case .closure: "Fx(closure)"
        case .named(let key): "Fx.named(\(String(reflecting: key.source)))"
        }
    }

    public func apply(_ element: FxElement) -> FxElement {
        switch kind {
        case .identity: element
        case .function(let f), .closure(let f): f(element)
        case .named(let key): FxRegistry.shared.lookup(key)?(element) ?? element
        }
    }

    public func apply<State>(_ element: El<State>) -> El<State> {
        guard !isIdentity else { return element }
        return apply(FxElement(node: element)).node as? El<State> ?? element
    }

    public func then(_ next: Self) -> Self {
        if isIdentity { return next }
        if next.isIdentity { return self }
        return Self { next.apply(apply($0)) }
    }

    public static func generation() -> UInt64 { FxRegistry.shared.generation }

    public static func install(_ name: String, _ effect: @escaping SharedFx) {
        FxRegistry.shared.set(KitSourceKey(name), to: effect)
    }

    public static func installFn(_ name: String, _ effect: @escaping SharedFx) { install(name, effect) }

    @discardableResult
    public static func uninstall(_ name: String) -> Bool {
        FxRegistry.shared.set(KitSourceKey(name), to: nil)
    }

    public static func isInstalled(_ name: String) -> Bool {
        FxRegistry.shared.lookup(KitSourceKey(name)) != nil
    }

    public static func apply<State>(_ name: String, _ element: El<State>) -> El<State> {
        named(name).apply(element)
    }
}

/// A window's independent cursor into named effect updates. Multiple changes
/// between polls coalesce into one positive result from changed().
public final class FxClient: @unchecked Sendable {
    private let lock = NSLock()
    private var seen: UInt64 = 0
    private var waker: Waker?

    public init() {
        seen = FxRegistry.shared.subscribe(self)
    }

    public func setWaker(_ waker: Waker) {
        let previous = lock.withLock {
            let previous = self.waker
            self.waker = waker
            return previous
        }
        withExtendedLifetime(previous) {}
    }

    public func changed() -> Bool {
        lock.withLock {
            let now = FxRegistry.shared.generation
            defer { seen = now }
            return now != seen
        }
    }

    fileprivate func wake() {
        let target = lock.withLock { waker }
        target?.wake()
    }
}

private final class FxRegistry: @unchecked Sendable {
    private struct Subscription { weak var client: FxClient? }
    static let shared = FxRegistry()
    private let lock = NSLock()
    private var revision: UInt64 = 0
    private var entries: [KitSourceKey: SharedFx] = [:]
    private var clients: [Subscription] = []

    var generation: UInt64 { lock.withLock { revision } }

    func subscribe(_ client: FxClient) -> UInt64 {
        lock.withLock {
            clients.removeAll { $0.client == nil }
            clients.append(Subscription(client: client))
            return revision
        }
    }

    func lookup(_ key: KitSourceKey) -> SharedFx? {
        lock.withLock { entries[key] }
    }

    /// Release captures and invoke clients outside the registry lock. Either
    /// path can synchronously install another effect or poll the generation.
    @discardableResult
    func set(_ key: KitSourceKey, to effect: SharedFx?) -> Bool {
        let (previous, targets): (SharedFx?, [FxClient]) = lock.withLock {
            let previous = entries[key]
            guard previous != nil || effect != nil else { return (nil, []) }
            entries[key] = effect
            revision &+= 1
            return (previous, clients.compactMap(\.client))
        }
        for client in targets { client.wake() }
        return previous != nil
    }
}
