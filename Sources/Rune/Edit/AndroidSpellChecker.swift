import Foundation
#if os(Android) && canImport(CRuneAndroid)
import CRuneAndroid
#endif

/// Offsets from TextServicesManager count UTF-16 code units, not UTF-8 bytes.
public struct RawAndroidSpan: Equatable, Sendable {
    public var offsetUTF16: Int32
    public var lengthUTF16: Int32
    public var suggestions: [String]

    public init(offsetUTF16: Int32, lengthUTF16: Int32, suggestions: [String] = []) {
        self.offsetUTF16 = offsetUTF16
        self.lengthUTF16 = lengthUTF16
        self.suggestions = suggestions
    }
}

/// Process service for asynchronous Android sentence checks. Callers never
/// wait for a Binder reply. Newly checked strings replace their own results,
/// even if another field has issued a request more recently.
public final class AndroidSpellChecker: DictionarySpellCheckBackend, @unchecked Sendable {
    public typealias Dispatch = @Sendable (UInt64, String, Int) -> Bool
    public static let shared = AndroidSpellChecker(dispatcher: platformDispatch)
    private let session: SpellSentenceSession
    public var installedLanguages: [String] { [] }
    public init(dispatcher: Dispatch? = nil) { session = .init(dispatcher: dispatcher) }
    public func setDispatcher(_ dispatcher: Dispatch?) { session.setDispatcher(dispatcher) }
    public func invalidate() { session.invalidate() }
    public func selectLanguages(_ tags: [String]) { invalidate() }
    public func misspelledUTF8Ranges(in text: String) -> [Range<Int>] { session.misspelledUTF8Ranges(in: text) }
    public func suggestions(for word: String) -> [String] { session.suggestions(for: word) }
    public func learnWord(_ word: String) { session.learnWord(word) }
    public func ignoreWord(_ word: String) { learnWord(word) }
    @discardableResult public func deliver(_ id: UInt64, spans: [RawAndroidSpan]) -> Bool {
        session.deliver(id, spans: spans)
    }
    var pendingCount: Int { session.pendingCount }
    func request(_ text: String, wake: SpellArrival) -> [Range<Int>] { session.request(text, wake: wake) }

    // The integer packet carries (offset, length, count, suggestion lengths...)
    // for each row. Suggestions are joined as UTF-16, with no sentinel value.
    static func unpack(_ header: [Int32], text: [UInt16]) -> [RawAndroidSpan]? {
        var i = 0, next = 0
        var spans: [RawAndroidSpan] = []
        while i < header.count {
            guard spans.count < 512, header.count - i >= 3 else { return nil }
            let count = Int(header[i + 2])
            guard (0...5).contains(count), count <= header.count - i - 3 else { return nil }
            var span = RawAndroidSpan(offsetUTF16: header[i], lengthUTF16: header[i + 1])
            i += 3
            for _ in 0..<count {
                let length = Int(header[i])
                guard length >= 0, length <= text.count - next else { return nil }
                span.suggestions.append(String(decoding: text[next..<(next + length)], as: UTF16.self))
                i += 1
                next += length
            }
            spans.append(span)
        }
        return next == text.count ? spans : nil
    }

    private static func platformDispatch(_ id: UInt64, _ text: String, _ limit: Int) -> Bool {
        #if os(Android) && canImport(CRuneAndroid)
        let bytes = Array(text.utf8)
        guard let count = Int32(exactly: bytes.count) else { return false }
        return bytes.withUnsafeBufferPointer {
            rune_android_spell_check(id, $0.baseAddress, count, Int32(limit)) { id, fields, count, chars, units in
                if id == 0 { AndroidSpellChecker.shared.invalidate(); return }
                guard (0...4096).contains(count), units >= 0 else { AndroidSpellChecker.shared.session.cancel(id); return }
                let header = Array(UnsafeBufferPointer(start: fields, count: Int(count)))
                let text = Array(UnsafeBufferPointer(start: chars, count: Int(units)))
                if let spans = AndroidSpellChecker.unpack(header, text: text) {
                    AndroidSpellChecker.shared.deliver(id, spans: spans)
                }
            } != 0
        }
        #else
        return false
        #endif
    }
}
