#if os(macOS)
import Foundation
import Darwin

/// The symbol table is optional. No dictionary is consulted until the first
/// multi-scalar complex-script run, and an unavailable iterator leaves the
/// run intact. Line breaking remains the responsibility of the text shaper.
enum MacWordSegmenter {
    private struct API: Sendable {
        typealias Open = @convention(c) (Int32, UnsafePointer<CChar>, UnsafePointer<UInt16>, Int32, UnsafeMutablePointer<Int32>) -> OpaquePointer?
        typealias SetText = @convention(c) (OpaquePointer, UnsafePointer<UInt16>, Int32, UnsafeMutablePointer<Int32>) -> Void
        typealias Next = @convention(c) (OpaquePointer) -> Int32
        typealias Close = @convention(c) (OpaquePointer) -> Void

        let open: Open
        let setText: SetText
        let next: Next
        let close: Close

        static func load() -> Self? {
            guard let handle = dlopen("/usr/lib/libicucore.A.dylib", RTLD_LAZY | RTLD_LOCAL) else { return nil }
            guard let open = dlsym(handle, "ubrk_open"), let set = dlsym(handle, "ubrk_setText"),
                  let next = dlsym(handle, "ubrk_next"), let close = dlsym(handle, "ubrk_close") else {
                dlclose(handle)
                return nil
            }
            // Keep the handle open while threads may retain iterators.
            return Self(open: unsafeBitCast(open, to: Open.self),
                        setText: unsafeBitCast(set, to: SetText.self),
                        next: unsafeBitCast(next, to: Next.self),
                        close: unsafeBitCast(close, to: Close.self))
        }
    }

    private static let api = API.load()
    private static let key = "Rune.Text.MacWordSegmenter"

    private final class Iterators {
        var entries = [DictionaryLanguage: OpaquePointer]()
        // Each cached iterator is detached from borrowed scratch storage
        // before the next call can grow or discard the arrays.
        let empty: UnsafeMutablePointer<UInt16>

        init() {
            empty = .allocate(capacity: 1)
            empty.initialize(to: 0)
        }

        deinit {
            for iterator in entries.values { api?.close(iterator) }
            empty.deinitialize(count: 1)
            empty.deallocate()
        }

        func acquire(_ language: DictionaryLanguage, api: API) -> OpaquePointer? {
            if let iterator = entries[language] { return iterator }
            var status: Int32 = 0
            guard let iterator = language.locale.withCString({ api.open(1, $0, empty, 0, &status) }) else { return nil }
            guard status <= 0 else {
                api.close(iterator)
                return nil
            }
            entries[language] = iterator
            return iterator
        }
    }

    static func wordBounds(_ text: String, _ language: DictionaryLanguage) -> [Int]? {
        guard let api else { return nil }
        let local = Thread.current.threadDictionary
        let cache: Iterators
        if let existing = local[key] as? Iterators {
            cache = existing
        } else {
            cache = Iterators()
            local[key] = cache
        }
        guard let iterator = cache.acquire(language, api: api) else { return nil }
        return DictionaryScratch.withOffsets(text) { pointer, units, ends in
            var status: Int32 = 0
            defer {
                status = 0
                api.setText(iterator, cache.empty, 0, &status)
                if status > 0 {
                    api.close(iterator)
                    cache.entries[language] = nil
                }
            }
            api.setText(iterator, pointer, units, &status)
            guard status <= 0 else { return -1 }
            var count: Int32 = 0, last: Int32 = 0
            while true {
                let next = api.next(iterator)
                if next == -1 { return count }
                guard next > last, next <= units, count < units else { return -1 }
                ends[Int(count)] = next
                count += 1
                last = next
            }
        }
    }
}
#endif
