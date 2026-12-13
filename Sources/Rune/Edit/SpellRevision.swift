import Foundation

/// Cache dependency for misspelling runs. A result arriving on another
/// thread must invalidate both the painted underlines and reader output.
private final class SpellRevisions: @unchecked Sendable {
    static let shared = SpellRevisions()
    private let lock = NSLock()
    private var value: UInt64 = 0
    private var nextOverride: UInt64 = 0
    #if os(WASI)
    private var learned: UInt64 = 0
    #endif

    func mark() { lock.withLock { value &+= 1 } }
    func current() -> UInt64 { lock.withLock { value } }
    func allocateOverride() -> UInt64 {
        lock.withLock {
            nextOverride &+= 1
            return nextOverride
        }
    }

    #if os(WASI)
    func noteLearned() { lock.withLock { learned &+= 1 } }
    func learnedCount() -> UInt64 { lock.withLock { learned } }
    #else
    private let key = "dev.rune.spell.threadLearnCount"
    func noteLearned() { Thread.current.threadDictionary[key] = learnedCount() &+ 1 }
    func learnedCount() -> UInt64 { Thread.current.threadDictionary[key] as? UInt64 ?? 0 }
    #endif
}

extension Spell {
    private struct Override: Sendable {
        let id: UInt64
        let lookup: @Sendable (String) -> [Range<Int>]
    }
    @TaskLocal private static var testOverride: Override?

    public static func revision() -> UInt64 {
        SpellRevisions.shared.current() ^ ((testOverride?.id ?? 0) &* 0x9e37_79b9_7f4a_7c15)
    }

    public static func threadLearnCount() -> UInt64 { SpellRevisions.shared.learnedCount() }
    internal static func noteChange() { SpellRevisions.shared.mark() }
    internal static func noteLearned() { SpellRevisions.shared.noteLearned() }
    internal static var hasTestOverride: Bool { testOverride != nil }
    internal static func testRanges(_ text: String) -> [Range<Int>]? { testOverride?.lookup(text) }

    /// Scope a deterministic checker to one scene. Dictionary additions still
    /// advance revisions, without touching real dictionaries during the scope.
    public static func withTestMisspelled<Result>(
        _ lookup: @escaping @Sendable (String) -> [Range<Int>],
        perform body: () throws -> Result
    ) rethrows -> Result {
        let value = Override(id: SpellRevisions.shared.allocateOverride(), lookup: lookup)
        return try $testOverride.withValue(value, operation: body)
    }
}
