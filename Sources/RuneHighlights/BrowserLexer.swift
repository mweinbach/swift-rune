// rune-highlights/src/web_state.rs and wasm_host.rs
#if os(WASI) && RUNE_BROWSER_ASSETS
import CRuneDesktopText

// A browser reactor and the loader attached to its memory run on one thread.
nonisolated(unsafe) private var generation: UInt64 = 0
nonisolated(unsafe) private var readyWaker: (@Sendable () -> Void)?

@_cdecl("rune_web_highlights_ready")
public func runeWebHighlightsReady() {
    generation &+= 1
    readyWaker?()
}
#endif

/// Set the URL of the browser code lexer. A changed URL clears a failed
/// request. Native applications already have all lexers locally.
public func setWebHighlightsURL(_ url: String) {
    #if os(WASI) && RUNE_BROWSER_ASSETS
    var bytes = Array(url.utf8)
    guard let length = Int32(exactly: bytes.count) else { return }
    _ = bytes.withUnsafeMutableBufferPointer {
        rune_browser_highlights(0, 21, 0, 0, 0, $0.baseAddress, length)
    }
    #endif
}

/// Changes once for each successfully loaded browser module. Cache users
/// can use this to replace universal highlights with a dedicated grammar.
public func webReadyGeneration() -> UInt64 {
    #if os(WASI) && RUNE_BROWSER_ASSETS
    generation
    #else
    0
    #endif
}

public func setWebWaker(_ callback: @escaping @Sendable () -> Void) {
    #if os(WASI) && RUNE_BROWSER_ASSETS
    readyWaker = callback
    #endif
}

#if os(WASI) && RUNE_BROWSER_ASSETS
/// Browser guest operations exchange only ranges that are actually read
/// or written. A live session has one local mirror and one isolated guest.
final class WasmHighlightsModule: @unchecked Sendable {
    private let instance: Int32
    var mem: [UInt8]
    private var staged: Range<Int>?
    private var dirty = false

    private enum Op: Int32 {
        case stage, initialize, applyEdits, run, lineCount, lineLength, lineByteLength
        case lineText, lineFlags, lineTokens, tokenCount, changes, stats, highlight, stream
        case create, release, memorySize, grow, push, pull
    }

    init?() {
        let id = rune_browser_highlights(0, Op.create.rawValue, 0, 0, 0, nil, 0)
        guard id > 0 else { return nil }
        instance = id
        mem = []
        do { try synchronizeSize() }
        catch { return nil }
    }

    deinit {
        _ = rune_browser_highlights(instance, Op.release.rawValue, 0, 0, 0, nil, 0)
    }

    @discardableResult
    private func call(_ op: Op, _ a: Int32 = 0, _ b: Int32 = 0, _ c: Int32 = 0) throws -> Int32 {
        let result = rune_browser_highlights(instance, op.rawValue, a, b, c, nil, 0)
        guard result != .min else { throw WasmTrap.trap }
        return result
    }

    private func synchronizeSize() throws {
        let bytes = Int(try call(.memorySize))
        guard bytes >= wasmPageSize, bytes.isMultiple(of: wasmPageSize) else { throw WasmTrap.trap }
        if mem.count < bytes {
            guard grow(Int32((bytes - mem.count) / wasmPageSize)) >= 0 else { throw WasmTrap.trap }
        }
    }

    private func transfer(_ op: Op, _ range: Range<Int>) throws {
        guard range.lowerBound >= 0, range.upperBound <= mem.count else { throw WasmTrap.trap }
        if range.isEmpty { return }
        let result = mem.withUnsafeMutableBufferPointer { storage in
            rune_browser_highlights(instance, op.rawValue, Int32(range.lowerBound), 0, 0,
                                    storage.baseAddress?.advanced(by: range.lowerBound), Int32(range.count))
        }
        guard result == 0 else { throw WasmTrap.trap }
    }

    private func pullIfDirty() throws {
        guard dirty else { return }
        if let staged {
            try transfer(.pull, 0..<staged.lowerBound)
            try transfer(.pull, staged.upperBound..<mem.count)
        } else {
            try transfer(.pull, 0..<mem.count)
            dirty = false
        }
    }

    func liveStage(_ length: Int32) throws -> Int32 {
        let pointer = try call(.stage, length)
        try synchronizeSize()
        let start = Int(pointer), count = Int(length)
        guard start >= 0, count >= 0, start <= mem.count - count else { throw WasmTrap.trap }
        staged = start..<(start + count)
        dirty = true
        return pointer
    }

    func liveInitDoc(_ ptr: Int32, _ length: Int32, _ language: Int32) throws {
        guard let region = staged, region.lowerBound == Int(ptr), region.count == Int(length) else {
            throw WasmTrap.trap
        }
        try transfer(.push, region)
        staged = nil
        try call(.initialize, ptr, length, language)
        try synchronizeSize()
        dirty = true
    }

    func liveApplyEdits(_ ptr: Int32, _ count: Int32) throws {
        guard let region = staged, region.lowerBound == Int(ptr) else { throw WasmTrap.trap }
        try transfer(.push, region)
        staged = nil
        try call(.applyEdits, ptr, count)
        try synchronizeSize()
        dirty = true
    }

    func liveRun(_ lines: Int32, _ end: Int32, _ bytes: Int32) throws -> Int32 {
        let result = try call(.run, lines, end, bytes)
        try synchronizeSize()
        dirty = true
        return result
    }

    func liveLineCount() throws -> Int32 { try call(.lineCount) }
    func liveLineLen(_ line: Int32) throws -> Int32 { try call(.lineLength, line) }
    func liveLineByteLen(_ line: Int32) throws -> Int32 { try call(.lineByteLength, line) }
    func liveLineFlags(_ line: Int32) throws -> Int32 { try call(.lineFlags, line) }
    func liveLineTokCount(_ line: Int32) throws -> Int32 { try call(.tokenCount, line) }
    func liveStats(_ index: Int32) throws -> Int32 { try call(.stats, index) }

    func liveLineTextPtr(_ line: Int32) throws -> Int32 {
        try pullIfDirty()
        return try call(.lineText, line)
    }

    func liveLineTokPtr(_ line: Int32) throws -> Int32 {
        try pullIfDirty()
        return try call(.lineTokens, line)
    }

    func liveChangesPtr() throws -> Int32 {
        try pullIfDirty()
        return try call(.changes)
    }

    func highlight() throws { try oneShot(.highlight, 0) }
    func highlightStream(_ reset: Int32) throws { try oneShot(.stream, reset) }

    private func oneShot(_ op: Op, _ reset: Int32) throws {
        guard mem.count > wasmInputOffset, let length = Int(exactly: readU32LE(mem, 2)),
              length < mem.count - wasmInputOffset else { throw WasmTrap.trap }
        let pages = (mem.count - Int(try call(.memorySize))) / wasmPageSize
        if pages > 0 { try call(.grow, Int32(pages)) }
        try transfer(.push, 0..<6)
        try transfer(.push, wasmInputOffset..<(wasmInputOffset + length + 1))
        try call(op, reset)
        try synchronizeSize()
        try transfer(.pull, 6..<14)
        guard let start = Int(exactly: readU32LE(mem, 6)), let size = Int(exactly: readU32LE(mem, 10)),
              start <= mem.count - size else { throw WasmTrap.trap }
        try transfer(.pull, start..<(start + size))
        dirty = true
    }
}
#endif
