import Rune
import RuneI18n

/// Appearance inputs that can vary between windows using the same theme.
public struct KitEnv: Hashable, Sendable {
    public var dark: Bool
    public var srgbBlend: Bool
    public var increasedContrast: Bool
    public var accent: Color
    public var textScale: Float
    public var hourCycle: HourCycle

    public init(dark: Bool, srgbBlend: Bool = true, increasedContrast: Bool = false,
                accent: Color? = nil, textScale: Float = 1, hourCycle: HourCycle = .h24) {
        self.dark = dark
        self.srgbBlend = srgbBlend
        self.increasedContrast = increasedContrast
        self.accent = accent ?? SystemAccent.default.accent(dark: dark)
        self.textScale = Self.validScale(textScale)
        self.hourCycle = hourCycle
    }
    public static func of<S>(_ cx: Cx<S>) -> Self {
        .init(dark: cx.systemDark, srgbBlend: JsonTheme.blendsSrgb(),
              increasedContrast: cx.systemIncreasedContrast(), accent: cx.accent(),
              textScale: cx.systemTextScale(), hourCycle: cx.systemHourCycle())
    }
    private static func validScale(_ value: Float) -> Float { value.isFinite && value > 0 ? value : 1 }
    public func srgbBlend(_ on: Bool) -> Self { var e = self; e.srgbBlend = on; return e }
    public func increasedContrast(_ on: Bool) -> Self { var e = self; e.increasedContrast = on; return e }
    public func accent(_ value: Color) -> Self { var e = self; e.accent = value; return e }
    public func hourCycle(_ cycle: HourCycle) -> Self { var e = self; e.hourCycle = cycle; return e }
    public func textScale(_ scale: Float) -> Self { var e = self; e.textScale = Self.validScale(scale); return e }
}

/// A theme has stable identity, so changing one subtree's theme invalidates only its own
/// memoized views. Four recently used window environments share the copy-on-write kit.
public final class KitTheme: Identifiable {
    fileprivate final class Source {
        let build: (KitEnv) -> Kit
        var recent: [(KitEnv, Kit)] = []
        init(_ build: @escaping (KitEnv) -> Kit) { self.build = build }
        func kit(_ env: KitEnv) -> Kit {
            if let index = recent.firstIndex(where: { $0.0 == env }) {
                if index > 0 { recent.insert(recent.remove(at: index), at: 0) }
                return recent[0].1
            }
            // The factory can itself resolve another theme or environment.
            let built = JsonTheme.withBlend(env.srgbBlend) { build(env) }
            recent.removeAll { $0.0 == env }
            if recent.count == 4 { recent.removeLast() }
            recent.insert((env, built), at: 0)
            return built
        }
    }

    fileprivate let source: Provided<Source>
    public var id: UInt64 { source.id }

    public init(_ build: @escaping (KitEnv) -> Kit) {
        source = Provided(Source { environment in
            let kit = build(environment)
            return kit.metrics.hourCycle == nil ? kit.withHourCycle(environment.hourCycle) : kit
        })
    }

    private init(fixed kit: Kit) { source = Provided(Source { _ in kit }) }

    /// A fixed kit stays identical in every environment, including the clock setting.
    public static func fixed(_ kit: Kit) -> KitTheme { KitTheme(fixed: kit) }
    public static func neutral() -> KitTheme {
        KitTheme { env in
            let kit = Kit.neutral(dark: env.dark)
            return env.increasedContrast ? kit.increasedContrast() : kit
        }
    }
    public func withTextScale(_ scale: Float) -> KitTheme {
        KitTheme { env in self.kit(env).withTextScale(scale) }
    }
    public func kit(_ environment: KitEnv) -> Kit { source.value.kit(environment) }
}

public protocol KitCx {
    func kit() -> Kit
    mutating func withKit<R>(_ theme: KitTheme, _ build: (inout Self) throws -> R) rethrows -> R
}

extension Cx: KitCx {
    public func kit() -> Kit {
        let env = KitEnv.of(self)
        if let binding = provided(KitTheme.Source.self) { return binding.value.kit(env) }
        return runeExecutionLocal(forKey: "rune.kit.neutralTheme", create: KitTheme.neutral).kit(env)
    }

    public mutating func withKit<R>(_ theme: KitTheme, _ build: (inout Self) throws -> R) rethrows -> R {
        try provide(theme.source, build)
    }
}
