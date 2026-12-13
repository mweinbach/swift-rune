#if DEBUG && !os(WASI)
import Foundation

/// Count file admission on the calling thread. Body counts are path-specific
/// so unrelated image decoders may continue to run during a coalescing test.
final class ImageDecodeCounters: @unchecked Sendable {
    static let shared = ImageDecodeCounters()
    private static let key = "Rune.Image.FileOperations"
    private let lock = NSLock()
    private var bodies: UInt64 = 0
    private var watched: [Data: UInt64] = [:]

    static func fileOperation() {
        let local = Thread.current.threadDictionary
        local[key] = (local[key] as? UInt64 ?? 0) &+ 1
    }

    static func takeFileOperations() -> UInt64 {
        let local = Thread.current.threadDictionary
        let value = local[key] as? UInt64 ?? 0
        local.removeObject(forKey: key)
        return value
    }

    func decodingBody(_ path: String) {
        lock.withLock {
            bodies &+= 1
            if !watched.isEmpty {
                let key = Data(path.utf8)
                if let count = watched[key] { watched[key] = count &+ 1 }
            }
        }
    }

    func bodyCount(_ path: String? = nil) -> UInt64 {
        lock.withLock {
            guard let path else { return bodies }
            let key = Data(path.utf8)
            if watched[key] == nil { watched[key] = 0 }
            return watched[key] ?? 0
        }
    }

    func stopWatching(_ path: String) {
        _ = lock.withLock { watched.removeValue(forKey: Data(path.utf8)) }
    }
}

@discardableResult
func takeFSOpsOnCurrentThread() -> UInt64 { ImageDecodeCounters.takeFileOperations() }
func ktx2BodyDecodes() -> UInt64 { ImageDecodeCounters.shared.bodyCount() }
func ktx2BodyDecodes(forPath path: String) -> UInt64 { ImageDecodeCounters.shared.bodyCount(path) }
#endif
