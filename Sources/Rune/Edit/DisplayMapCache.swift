import Foundation

/// The canonical transform arrays and their derived map travel together when
/// TextEdit is copied. Only the derived offsets are mutable, behind the lock.
/// A composition has its own instance so replacing it leaves the plain map warm.
/// This object never stores model or composition text.
internal final class DisplayMapCache: @unchecked Sendable {
    let concealed: [Range<Int>]
    let replacements: [TextReplacement]
    private let lock = NSLock()
    private var cached: DisplayMap?
    private var selection: Range<Int>?

    init(concealed: [Range<Int>] = [], replacements: [TextReplacement] = []) {
        self.concealed = concealed
        self.replacements = replacements
    }

    /// A copied editor can move its selection or change the raw text length
    /// independently. A miss must never return another copy's coordinates.
    func map(length: Int, selection: Range<Int>? = nil, build: () -> DisplayMap) -> DisplayMap {
        lock.lock()
        defer { lock.unlock() }
        if let cached, cached.modelLen == length, self.selection == selection {
            return cached
        }
        let result = build()
        self.selection = selection
        cached = result
        return result
    }
}
