// Per-collection system font registration, rune-text/src/fonts/system_fonts/loaded_files.rs.
import Foundation

/// Native font collections already contain their system faces. Keep only the
/// face IDs, aliases and successful registrations here. The mapped file bytes
/// belong to the bounded shared file cache and may be evicted independently.
final class LoadedSystemFonts: @unchecked Sendable {
    static let shared = LoadedSystemFonts()
    private let lock = NSLock()
    private var paths = [String: [Int: FontLookup<String>]]()
    private var orderedNames = [String]()
    private var seenNames = Set<String>()
    private var bytes = 0
    private let lease = TextMemory.fonts.track(0)

    var count: Int { lock.withLock { paths.count } }
    var heapBytes: Int { lock.withLock { bytes } }
    var familyNames: [String] { lock.withLock { orderedNames } }

    func contains(_ file: FontFileReference) -> Bool {
        lock.withLock { paths[file.path]?[file.face] != nil }
    }

    /// Disk access, where needed, happens outside the registration lock.
    func load(_ file: FontFileReference, name: String) -> String? {
        if let known = lock.withLock({ paths[file.path]?[file.face] }) { return known.value }
        return register(file, name: name, data: SystemFontFiles.shared.load(file.path))
    }

    /// A preloaded result never reopens the source file on the drawing thread.
    func adopt(_ answer: SystemFontAnswer) -> String? {
        register(answer.file, name: answer.name, data: answer.data)
    }

    private func register(_ file: FontFileReference, name: String, data: Data?) -> String? {
        lock.withLock {
            if let known = paths[file.path]?[file.face] { return known.value }
            // Avoid guessing family names from the filename. Native names can
            // be localized, so retain a usable native alias as our first choice.
            let face = data.flatMap { InstalledFontFace($0, index: file.face) }
            let actual = face.flatMap { name.isEmpty ? $0.family : name }
            if paths[file.path] == nil {
                bytes += file.path.utf8.count + MemoryLayout<(String, [Int: FontLookup<String>])>.stride
            }
            bytes += MemoryLayout<(Int, FontLookup<String>)>.stride + (actual?.utf8.count ?? 0)
            paths[file.path, default: [:]][file.face] = FontLookup(actual)
            if let actual, seenNames.insert(actual.lowercased()).inserted {
                orderedNames.append(actual)
                bytes += MemoryLayout<String>.stride * 2 + actual.utf8.count
            }
            lease.set(Int64(bytes))
            return actual
        }
    }
}

extension TextSystem {
    internal var loadedSystemFontFiles: LoadedSystemFonts { asyncSystemFonts.loadedFiles }
    internal var privateSystemFontBytes: Int { isIsolated ? loadedSystemFontFiles.heapBytes : 0 }
}
