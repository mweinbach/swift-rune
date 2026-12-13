// rune-highlights/src/web_state.rs and wasm_host.rs
#if os(WASI) && RUNE_BROWSER_ASSETS
import CRuneDesktopText

// A browser reactor and the loader attached to its memory run on one thread.
nonisolated(unsafe) private var generation: UInt64 = 0
nonisolated(unsafe) private var moduleGeneration: UInt64 = 0
nonisolated(unsafe) private var currentURL: String?
nonisolated(unsafe) private let worker = HighlightsWorker()
nonisolated(unsafe) private var readyWaker: (@Sendable () -> Void)?

@_cdecl("rune_web_highlights_ready")
public func runeWebHighlightsReady() {
    worker.reset()
    moduleGeneration &+= 1
    publishHighlights()
}

private func publishHighlights() {
    generation &+= 1
    readyWaker?()
}

private func postHighlights(_ id: UInt32, _ bytes: [UInt8]) -> Bool {
    var packet = bytes
    return packet.withUnsafeMutableBufferPointer {
        rune_browser_highlights(0, 23, Int32(bitPattern: id), 0, 0,
                                $0.baseAddress, Int32($0.count)) == 1
    }
}

@_cdecl("rune_web_highlights_reply")
public func runeWebHighlightsReply(_ id: UInt32, _ count: Int32) {
    guard count >= HighlightsWorkerWire.headerSize,
          count <= HighlightsWorkerWire.maxReply + HighlightsWorkerWire.headerSize else {
        if worker.interrupted(id) { publishHighlights() }
        return
    }
    var bytes = [UInt8](repeating: 0, count: Int(count))
    let copied = bytes.withUnsafeMutableBufferPointer {
        rune_browser_highlights(0, 24, Int32(bitPattern: id), 0, 0, $0.baseAddress, count)
    }
    guard copied == count else {
        if worker.interrupted(id) { publishHighlights() }
        return
    }
    if worker.receive(id, bytes: bytes, send: postHighlights) { publishHighlights() }
}

func browserHighlights(_ language: Language, _ source: String) -> HighlightsWorker.Result {
    switch rune_browser_highlights(0, 22, 0, 0, 0, nil, 0) {
    case -1: return .pending
    case -2: return .settled(AutoScanner.highlight(source))
    case 1 where readyWaker != nil:
        return worker.request(language, source, send: postHighlights)
    default: return .synchronous
    }
}
#endif

/// Set the URL of the browser code lexer. A changed URL clears a failed
/// request. Native applications already have all lexers locally.
public func setWebHighlightsURL(_ url: String) {
    #if os(WASI) && RUNE_BROWSER_ASSETS
    var bytes = Array(url.utf8)
    guard let length = Int32(exactly: bytes.count) else { return }
    if currentURL?.utf8.elementsEqual(url.utf8) != true {
        currentURL = url
        worker.reset()
        moduleGeneration &+= 1
    }
    _ = bytes.withUnsafeMutableBufferPointer {
        rune_browser_highlights(0, 21, 0, 0, 0, $0.baseAddress, length)
    }
    #endif
}

/// Changes when the browser lexer or an off-thread result becomes available.
/// Views can use this to replace provisional universal highlights.
public func webReadyGeneration() -> UInt64 {
    #if os(WASI) && RUNE_BROWSER_ASSETS
    generation
    #else
    0
    #endif
}

/// Long-lived editor sessions should be invalidated by a module change, not
/// by each unrelated one-shot response.
package func webModuleGeneration() -> UInt64 {
    #if os(WASI) && RUNE_BROWSER_ASSETS
    moduleGeneration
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
/// or written. The live arena stays in the isolated guest.
final class WasmHighlightsModule: @unchecked Sendable {
    private let instance: Int32
    private(set) var memorySize: Int = 0
    var memoryCapacity: Int { memorySize }
    private var staged: Range<Int>?

    private enum Op: Int32 {
        case stage, initialize, applyEdits, run, lineCount, lineLength, lineByteLength
        case lineText, lineFlags, lineTokens, tokenCount, changes, stats, highlight, stream
        case create, release, memorySize, grow, push, pull
    }

    init?() {
        let id = rune_browser_highlights(0, Op.create.rawValue, 0, 0, 0, nil, 0)
        guard id > 0 else { return nil }
        instance = id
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
        memorySize = bytes
    }

    func grow(_ pages: Int32) -> Int32 {
        guard pages >= 0, let old = try? call(.grow, pages), old >= 0 else { return -1 }
        do { try synchronizeSize() } catch { return -1 }
        return old
    }

    func read(at start: Int, count: Int) throws -> ArraySlice<UInt8> {
        guard start >= 0, count >= 0, start <= memorySize - count else { throw WasmTrap.trap }
        guard count > 0 else { return [] }
        var bytes = [UInt8](repeating: 0, count: count)
        let result = bytes.withUnsafeMutableBufferPointer {
            rune_browser_highlights(instance, Op.pull.rawValue, Int32(start), 0, 0, $0.baseAddress, Int32(count))
        }
        guard result == 0 else { throw WasmTrap.trap }
        return bytes[...]
    }

    func write(at start: Int, count: Int, _ populate: (UnsafeMutableRawBufferPointer) -> Void) throws {
        guard start >= 0, count >= 0, start <= memorySize - count else { throw WasmTrap.trap }
        guard count > 0 else { return }
        var bytes = [UInt8](repeating: 0, count: count)
        let result = bytes.withUnsafeMutableBufferPointer { buffer in
            populate(UnsafeMutableRawBufferPointer(buffer))
            return rune_browser_highlights(instance, Op.push.rawValue, Int32(start), 0, 0,
                                           buffer.baseAddress, Int32(count))
        }
        guard result == 0 else { throw WasmTrap.trap }
    }

    func liveStage(_ length: Int32) throws -> Int32 {
        let pointer = try call(.stage, length)
        try synchronizeSize()
        let start = Int(pointer), count = Int(length)
        guard start >= 0, count >= 0, start <= memorySize - count else { throw WasmTrap.trap }
        staged = start..<(start + count)
        return pointer
    }

    func liveInitDoc(_ ptr: Int32, _ length: Int32, _ language: Int32) throws {
        guard let region = staged, region.lowerBound == Int(ptr), region.count == Int(length) else {
            throw WasmTrap.trap
        }
        staged = nil
        try call(.initialize, ptr, length, language)
        try synchronizeSize()
    }

    func liveApplyEdits(_ ptr: Int32, _ count: Int32) throws {
        guard let region = staged, region.lowerBound == Int(ptr) else { throw WasmTrap.trap }
        staged = nil
        try call(.applyEdits, ptr, count)
        try synchronizeSize()
    }

    func liveRun(_ lines: Int32, _ end: Int32, _ bytes: Int32) throws -> Int32 {
        let result = try call(.run, lines, end, bytes)
        try synchronizeSize()
        return result
    }

    func liveLineCount() throws -> Int32 { try call(.lineCount) }
    func liveLineLen(_ line: Int32) throws -> Int32 { try call(.lineLength, line) }
    func liveLineByteLen(_ line: Int32) throws -> Int32 { try call(.lineByteLength, line) }
    func liveLineFlags(_ line: Int32) throws -> Int32 { try call(.lineFlags, line) }
    func liveLineTokCount(_ line: Int32) throws -> Int32 { try call(.tokenCount, line) }
    func liveStats(_ index: Int32) throws -> Int32 { try call(.stats, index) }

    func liveLineTextPtr(_ line: Int32) throws -> Int32 {
        return try call(.lineText, line)
    }

    func liveLineTokPtr(_ line: Int32) throws -> Int32 {
        return try call(.lineTokens, line)
    }

    func liveChangesPtr() throws -> Int32 {
        return try call(.changes)
    }

    func highlight() throws { try oneShot(.highlight, 0) }
    func highlightStream(_ reset: Int32) throws { try oneShot(.stream, reset) }

    private func oneShot(_ op: Op, _ reset: Int32) throws {
        try call(op, reset)
        try synchronizeSize()
    }
}
#endif
