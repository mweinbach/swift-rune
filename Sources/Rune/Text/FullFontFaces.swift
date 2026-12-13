// Runtime font arrival and per-window registration from rune-text/src/fonts/full_faces.rs.
import Foundation
#if os(Windows) || os(Linux)
import Synchronization
#endif

/// Accept the caller's Data directly for raw SFNT/TTC. For WOFF2 the
/// compressed bytes have no owner here once the reconstruction returns.
func decodeOwnedFace(_ bytes: consuming Data, maxBytes: Int = MAX_WOFF2_DECOMPRESSED_BYTES) -> Data? {
    decodeIfWOFF2(bytes, maxBytes: maxBytes)
}

/// The process registry keeps normalized OpenType data by value. Swift Data
/// shares its immutable backing. Equality checks the complete blob, including
/// all bytes of TTC and variable fonts, even when content hashes collide.
final class FullFaceRegistry: @unchecked Sendable {
    static let shared = FullFaceRegistry()

    struct Entry: Sendable {
        let data: Data
        let families: [String]
        let selection: LocalFontSelection
        let additive: Bool
        let privateUse: Bool
    }

    private let lock = NSLock()
    private var ordered = [Entry]()
    private var addresses = [Data: Int]()
    private let lease = TextMemory.fonts.track(0)
    private var payload = 0

    /// Called under the registry lock, once for each unique face.
    private func append(_ entry: Entry) {
        addresses[entry.data] = ordered.count
        ordered.append(entry)
        payload += TextMemory.stringsBytes(entry.families) + entry.selection.heapBytes
        let tables = TextLayoutLease.mapBytes(addresses) + TextMemory.arrayBytes(ordered)
        lease.set(Int64(tables + payload))
    }

    #if os(Windows) || os(Linux)
    private let published = Atomic(0)
    var count: Int { published.load(ordering: .acquiring) }
    #else
    var count: Int { lock.withLock { ordered.count } }
    #endif
    var data: [Data] { lock.withLock { ordered.map(\.data) } }

    func since(_ index: Int) -> ArraySlice<Entry> {
        lock.withLock { ordered.dropFirst(max(0, index)) }
    }

    /// Parsing happens outside the registry lock. Re-check inside the lock
    /// so simultaneous submissions never double-invalidate a window.
    func add(_ raw: consuming Data, additive: Bool = false, privateUse: Bool = false, maxBytes: Int = MAX_WOFF2_DECOMPRESSED_BYTES)
        -> (families: [String], added: Bool) {
        guard let data = decodeOwnedFace(consume raw, maxBytes: maxBytes) else { return ([], false) }
        if let existing = lock.withLock({ addresses[data].map { ordered[$0].families } }) {
            return (existing, false)
        }
        var selection = LocalFontSelection()
        let families = selection.add(data)
        guard !families.isEmpty else { return ([], false) }
        return lock.withLock {
            if let index = addresses[data] { return (ordered[index].families, false) }
            append(Entry(data: data, families: families, selection: selection, additive: additive, privateUse: privateUse))
            #if os(Windows) || os(Linux)
            published.store(ordered.count, ordering: .releasing)
            #endif
            return (families, true)
        }
    }

    /// Stage normalized faces one at a time. A reader can see either the
    /// original list or the complete input batch, never a prefix of it.
    func arrive(
        _ files: consuming [Data],
        maxBytes: Int = MAX_WOFF2_DECOMPRESSED_BYTES,
        onNew: (Data) -> Void = { _ in }
    ) -> (families: [String], added: Int) {
        var remaining = consume files
        var staged = [Entry](), stagedIndex = [Data: Int](), names = [String]()
        func remember(_ families: [String]) {
            for name in families where !names.contains(name) { names.append(name) }
        }
        for i in remaining.indices {
            var raw = Data()
            swap(&raw, &remaining[i])
            guard let data = decodeOwnedFace(consume raw, maxBytes: maxBytes) else { continue }
            if let duplicate = stagedIndex[data] {
                remember(staged[duplicate].families)
                continue
            }
            if let known = lock.withLock({ addresses[data].map { ordered[$0].families } }) {
                remember(known)
                continue
            }
            var selection = LocalFontSelection()
            let families = selection.add(data)
            guard !families.isEmpty else { continue }
            remember(families)
            stagedIndex[data] = staged.count
            staged.append(Entry(data: data, families: families, selection: selection, additive: false, privateUse: false))
        }
        guard !staged.isEmpty else { return (names, 0) }
        let inserted = lock.withLock {
            let start = ordered.count
            for entry in staged where addresses[entry.data] == nil {
                append(entry)
            }
            #if os(Windows) || os(Linux)
            if start != ordered.count { published.store(ordered.count, ordering: .releasing) }
            #endif
            return ordered[start...]
        }
        for entry in inserted { onNew(entry.data) }
        return (names, inserted.count)
    }
}

@discardableResult
public func addFontChecked(_ bytes: Data) -> (families: [String], added: Bool) {
    commitFont(bytes, additive: false)
}

@discardableResult
func commitFont(_ raw: consuming Data, additive: Bool, privateUse: Bool = false) -> (families: [String], added: Bool) {
    guard let bytes = decodeOwnedFace(consume raw) else { return ([], false) }
    let result = FullFaceRegistry.shared.add(bytes, additive: additive, privateUse: privateUse)
    if result.added {
        FamilyAliasesRegistry.recordFontData(bytes)
        FontFamiliesRegistry.bumpEpoch()
    }
    return result
}

@discardableResult
public func addStaticFontChecked(_ bytes: Data) -> (families: [String], added: Bool) {
    addFontChecked(bytes)
}

@discardableResult
public func addStaticFont(_ bytes: Data) -> [String] { addStaticFontChecked(bytes).families }

@discardableResult
public func addFont(_ bytes: [UInt8]) -> [String] { addFontChecked(Data(bytes)).families }

/// Install one runtime-supplied font immediately. Duplicate content returns
/// its original family names without invalidating text or measurements.
@discardableResult
public func arriveOne(_ bytes: consuming Data) -> (families: [String], added: Bool) {
    commitFont(consume bytes, additive: false)
}

@discardableResult
public func arriveFonts(_ files: consuming [Data]) -> [String] {
    let result = FullFaceRegistry.shared.arrive(consume files) { data in
        FamilyAliasesRegistry.recordFontData(data)
    }
    if result.added != 0 { FontFamiliesRegistry.bumpEpoch() }
    return result.families
}
