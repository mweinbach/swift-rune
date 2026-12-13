// Immutable font sources shared by siblings, from rune-text/src/system/shared_fonts.rs.
import Foundation

/// A shared set is immutable. Each TextSystem keeps a copy-on-write selection
/// for independent script fallbacks, runtime arrivals and name aliases.
final class SharedFontSet: Sendable {
    let bytes: [Data]
    let selection: LocalFontSelection
    let aliases: FamilyAliases

    // All windows retain the same immutable tables. The lease follows this
    // set, including while the registration cache is its only remaining owner.
    private let lease = TextMemory.fonts.track(0)
    var fontsGaugeBytes: Int { Int(lease.bytes) }

    static let bundled: SharedFontSet = {
        let sources = DefaultFonts.bundledFontNames.compactMap { name -> Data? in
            guard let url = DefaultFonts.fontURL(named: name) else { return nil }
            return try? Data(contentsOf: url, options: .mappedIfSafe)
        }
        return SharedFontSet(sources)
    }()

    init(_ files: [Data]) {
        var normalized = [Data](), selection = LocalFontSelection(), aliases = FamilyAliases()
        for file in files {
            guard let data = decodeIfWOFF2(file) else { continue }
            normalized.append(data)
            // Swift also accepts name-only fixtures in a scoped alias map.
            // Only usable native faces enter the selection.
            if selection.add(data).isEmpty { aliases.recordFontData(data) }
        }
        aliases.merge(selection.aliases)
        self.bytes = normalized
        self.selection = selection
        self.aliases = aliases
        lease.set(Int64(TextMemory.arrayBytes(normalized) + selection.heapBytes + aliases.heapBytes))
    }
}

final class CustomFontCache: @unchecked Sendable {
    static let shared = CustomFontCache()
    static let maxCustomFontSets = 8

    private final class Slot {
        private let lock = NSLock()
        private var result: SharedFontSet?
        func value(_ build: () -> SharedFontSet) -> SharedFontSet {
            lock.withLock {
                if let result { return result }
                let created = build()
                result = created
                return created
            }
        }
    }

    private let lock = NSLock()
    private var slots: [(sources: [Data], slot: Slot)] = []
    var count: Int { lock.withLock { slots.count } }

    /// Reserve the slot under the index lock and initialize outside it.
    /// Concurrent requests for the same ordered files share one build.
    func getOrInit(_ sources: [Data], build: () -> SharedFontSet) -> SharedFontSet? {
        guard !sources.isEmpty,
              sources.allSatisfy({ $0.count <= MAX_WOFF2_DECOMPRESSED_BYTES }) else { return nil }
        let slot: Slot? = lock.withLock {
            if let match = slots.first(where: { $0.sources == sources }) { return match.slot }
            guard slots.count < Self.maxCustomFontSets else { return nil }
            let created = Slot()
            slots.append((sources, created))
            return created
        }
        return slot?.value(build)
    }

    func load(_ sources: [Data]) -> SharedFontSet {
        getOrInit(sources) { SharedFontSet(sources) } ?? SharedFontSet(sources)
    }
}
