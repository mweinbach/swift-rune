#if os(macOS) || os(Windows) || os(Linux)
import Foundation

/// Keep the native bridge's temporary input and result buffers per thread.
/// A single unusually long pasted passage should not permanently grow them.
final class DictionaryScratch {
    private var input = [UInt16]()
    private var output = [Int32]()
    private var borrowed = false
    private static let key = "Rune.Text.DictionaryScratch"

    static func withOffsets(
        _ text: String,
        _ run: (UnsafePointer<UInt16>, Int32, UnsafeMutablePointer<Int32>) -> Int32
    ) -> [Int]? {
        if text.isEmpty { return [] }
        let local = Thread.current.threadDictionary
        let scratch: DictionaryScratch
        if let existing = local[key] as? DictionaryScratch {
            scratch = existing.borrowed ? DictionaryScratch() : existing
        } else {
            scratch = DictionaryScratch()
            local[key] = scratch
        }
        return scratch.collect(text, run)
    }

    private func collect(
        _ text: String,
        _ run: (UnsafePointer<UInt16>, Int32, UnsafeMutablePointer<Int32>) -> Int32
    ) -> [Int]? {
        borrowed = true
        defer {
            // Do not retain text in the lengths of these arrays after use.
            input.removeAll(keepingCapacity: input.capacity <= 4096)
            output.removeAll(keepingCapacity: output.capacity <= 1024)
            borrowed = false
        }
        input.append(contentsOf: text.utf16)
        guard let size = Int32(exactly: input.count) else { return nil }
        output.append(contentsOf: repeatElement(0, count: input.count))
        let count = input.withUnsafeBufferPointer { source in
            output.withUnsafeMutableBufferPointer { destination in
                run(source.baseAddress!, size, destination.baseAddress!)
            }
        }
        guard count >= 0, count <= size else { return nil }
        return TextSegmenter.utf16ToUTF8Offsets(text, units: output.prefix(Int(count)).map(Int.init))
    }
}
#endif
