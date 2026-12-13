import Foundation

/// The receiver copies the finished bands directly into its paged storage.
/// Native font engines already supply paths with variation axes resolved.
struct ExtractedOutline {
    let bbox: SIMD4<Float>
    let upem: Float
}

final class OutlineExtractionScratch {
    private var commands: [OutlinePathCommand] = []
    private var texels: [SIMD4<UInt32>] = []
    private var borrowed = false

    #if os(WASI)
    // A WASI reactor runs synchronously on a single thread.
    nonisolated(unsafe) private static var local: OutlineExtractionScratch?
    #else
    private static let key = "Rune.Text.OutlineExtraction"
    private static var local: OutlineExtractionScratch? {
        get { Thread.current.threadDictionary[key] as? OutlineExtractionScratch }
        set { Thread.current.threadDictionary[key] = newValue }
    }
    #endif

    static func borrow<R>(
        _ body: (inout [OutlinePathCommand], inout [SIMD4<UInt32>]) throws -> R
    ) rethrows -> R {
        let buffers: OutlineExtractionScratch
        if let kept = local {
            // A nested call must not overwrite a source still being packed.
            buffers = kept.borrowed ? OutlineExtractionScratch() : kept
        } else {
            buffers = OutlineExtractionScratch()
            local = buffers
        }
        buffers.borrowed = true
        defer { buffers.borrowed = false }
        buffers.commands.removeAll(keepingCapacity: true)
        buffers.texels.removeAll(keepingCapacity: true)
        return try body(&buffers.commands, &buffers.texels)
    }

    static func trim(idleRest: Bool) {
        guard let kept = local, !kept.borrowed else { return }
        if idleRest {
            local = nil
            return
        }
        if kept.commands.capacity > 512 {
            kept.commands = []
            kept.commands.reserveCapacity(256)
        }
        if kept.texels.capacity > 1024 {
            kept.texels = []
            kept.texels.reserveCapacity(512)
        }
    }
}
