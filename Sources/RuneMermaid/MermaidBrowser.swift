// rune-mermaid/src/web_state.rs and wasm_host.rs
import Foundation
import Rune
#if os(WASI) && RUNE_BROWSER_ASSETS
import CRuneDesktopText
#endif

/// Choose the browser parser URL before first use, or replace a failed URL.
/// Native apps parse diagrams in process and ignore this setting.
public func setWebMermaidURL(_ url: String) {
    #if os(WASI) && RUNE_BROWSER_ASSETS
    MermaidBrowser.setURL(url)
    #endif
}

/// Changes when browser parsing becomes available or a queued diagram makes progress.
public func webReadyGeneration() -> UInt64 {
    #if os(WASI) && RUNE_BROWSER_ASSETS
    MermaidBrowser.generation
    #else
    0
    #endif
}

/// Scene cache identity changes with the loaded guest, never with an unrelated reply.
func webModuleGeneration() -> UInt64 {
    #if os(WASI) && RUNE_BROWSER_ASSETS
    MermaidBrowser.moduleGeneration
    #else
    0
    #endif
}

/// Ask a host to redraw when a pending diagram's module finishes loading.
public func setWebWaker(_ callback: @escaping @Sendable () -> Void) {
    #if os(WASI) && RUNE_BROWSER_ASSETS
    MermaidBrowser.waker = callback
    #endif
}

/// Session-local load state. The browser owns the corresponding compiled
/// module and accepts only a response to the most recent fetch.
struct MermaidModuleMachine {
    enum State: Equatable { case unloaded, loading(UInt64), ready, failed }
    enum Event { case request, loaded(UInt64), failed(UInt64), setURL(String) }
    enum Effect: Equatable { case startFetch(UInt64, String), notifyStateChanged }

    private(set) var state = State.unloaded
    private(set) var url = "mermaid.wasm"
    private var attempt: UInt64 = 0

    private mutating func fetch() -> Effect {
        attempt = max(1, attempt &+ 1)
        state = .loading(attempt)
        return .startFetch(attempt, url)
    }

    mutating func step(_ event: Event) -> Effect? {
        switch event {
        case .request:
            return state == .unloaded ? fetch() : nil
        case let .loaded(token):
            guard state == .loading(token) else { return nil }
            state = .ready
            return .notifyStateChanged
        case let .failed(token):
            guard state == .loading(token) else { return nil }
            state = .failed
            return .notifyStateChanged
        case let .setURL(raw):
            let next = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !next.isEmpty, !next.utf8.elementsEqual(url.utf8) else { return nil }
            url = next
            switch state {
            case .unloaded: return nil
            case .loading: return fetch()
            case .ready, .failed:
                state = .unloaded
                return .notifyStateChanged
            }
        }
    }
}

/// Guest-to-host measurements use the app's font, fallbacks, variations and
/// features. Only the basic metrics and inline monospace ranges cross over.
struct MermaidMeasureRequest {
    let text: String
    let font: TextStyle
    let width: Float?
    let spans: [RichSpan]

    init?(_ bytes: [UInt8], textLength: Int, spanCount: Int, baseFont: TextStyle) {
        guard (0...MermaidWire.maxString).contains(textLength), (0...MermaidWire.maxNodes).contains(spanCount),
              bytes.count == 24 + textLength + 12 * spanCount else { return nil }
        func word(_ i: Int) -> UInt32 {
            bytes.withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: i, as: UInt32.self)) }
        }
        func float(_ i: Int) -> Float { Float(bitPattern: word(i)) }
        let size = float(0), weight = float(4), line = float(8), width = float(20)
        let bounded = word(16) != 0
        guard size.isFinite, size > 0, weight.isFinite, weight >= 0, line.isFinite,
              !bounded || width.isFinite,
              let text = String(validating: bytes[24..<(24 + textLength)], as: UTF8.self) else { return nil }
        var font = baseFont
        font.size = size
        font.weight = weight
        font.lineHeight = line > 0 ? line : nil
        font.italic = word(12) != 0
        self.text = text
        self.font = font
        self.width = bounded ? width : nil
        var spans: [RichSpan] = []
        for index in 0..<spanCount {
            let at = 24 + textLength + 12 * index
            let size = float(at + 8)
            guard let start = Int(exactly: word(at)), let end = Int(exactly: word(at + 4)),
                  start <= end, end <= textLength, size.isFinite, size > 0,
                  MermaidWire.isBoundary(start, in: text), MermaidWire.isBoundary(end, in: text) else { continue }
            spans.append(RichSpan(start..<end).mono().size(size))
        }
        self.spans = spans
    }

    func packedSize() -> UInt64 {
        let size = MermaidTextMeasurer.measure(text, spans: spans, font: font, maxWidth: width)
        return UInt64(size.x.bitPattern) | (UInt64(size.y.bitPattern) << 32)
    }

    func packedLines(capacity: Int) -> (total: Int, bytes: [UInt8]) {
        let lines = TextMeasure.measureLines(text, style: font, maxWidth: width)
        let total = min(lines.count, MermaidWire.maxNodes)
        let written = min(total, max(0, capacity))
        var result: [UInt8] = []
        result.reserveCapacity(written * 12)
        for (range, baseline) in lines.prefix(written) {
            withUnsafeBytes(of: UInt32(range.lowerBound).littleEndian) { result.append(contentsOf: $0) }
            withUnsafeBytes(of: UInt32(range.upperBound).littleEndian) { result.append(contentsOf: $0) }
            withUnsafeBytes(of: baseline.bitPattern.littleEndian) { result.append(contentsOf: $0) }
        }
        return (total, result)
    }
}

#if os(WASI) && RUNE_BROWSER_ASSETS
@_cdecl("rune_web_mermaid_ready")
public func runeWebMermaidReady(_ attempt: UInt64, _ success: Int32) {
    MermaidBrowser.finished(attempt: attempt, success: success != 0)
}

@_cdecl("rune_web_mermaid_reply")
public func runeWebMermaidReply(_ requestID: UInt32, _ count: Int32) {
    MermaidBrowser.received(requestID, count: Int(count))
}

@_cdecl("rune_web_mermaid_measure")
public func runeWebMermaidMeasure(_ lines: Int32, _ textLength: Int32, _ count: Int32) -> UInt64 {
    MermaidBrowser.measure(lines: lines != 0, textLength: Int(textLength), count: Int(count))
}

enum MermaidBrowser {
    // Browser reactor callbacks run on the same thread as the requesting view.
    nonisolated(unsafe) private static var machine = MermaidModuleMachine()
    nonisolated(unsafe) private static var activeFont: TextStyle?
    nonisolated(unsafe) private(set) static var generation: UInt64 = 0
    nonisolated(unsafe) private(set) static var moduleGeneration: UInt64 = 0
    nonisolated(unsafe) private static let bridge = MermaidWorkerBridge()
    private static var transport: Int32 {
        rune_browser_mermaid(Operation.transport.rawValue, 0, nil, 0, nil, 0, nil, 0)
    }
    static var usesWorker: Bool { isReady && transport == 2 }
    static var usesPackets: Bool { isReady && transport > 0 }
    nonisolated(unsafe) static var waker: (@Sendable () -> Void)?
    static var isReady: Bool { machine.state == .ready }
    static var isFailed: Bool { machine.state == .failed }

    private enum Operation: Int32 {
        case fetch = 0, invalidate, supported, scene, svg, output, measurement, writeLines, transport, exchange, post
    }

    static func setURL(_ url: String) {
        if let effect = machine.step(.setURL(url)) {
            if effect == .notifyStateChanged {
                _ = rune_browser_mermaid(Operation.invalidate.rawValue, 0, nil, 0, nil, 0, nil, 0)
            }
            apply(effect)
        }
    }

    static func finished(attempt: UInt64, success: Bool) {
        if let effect = machine.step(success ? .loaded(attempt) : .failed(attempt)) { apply(effect) }
    }

    private static func apply(_ effect: MermaidModuleMachine.Effect) {
        switch effect {
        case let .startFetch(attempt, url):
            if start(.fetch, source: url, argument: attempt) < 0 { finished(attempt: attempt, success: false) }
        case .notifyStateChanged:
            bridge.clear()
            moduleGeneration &+= 1
            publish()
        }
    }

    private static func publish() {
        generation &+= 1
        waker?()
    }

    private static func send(_ op: Operation, id: UInt32, packet: [UInt8]) -> Int {
        packet.withUnsafeBufferPointer {
            Int(rune_browser_mermaid(op.rawValue, UInt64(id), $0.baseAddress, Int32($0.count), nil, 0, nil, 0))
        }
    }

    private static func post(_ id: UInt32, _ packet: [UInt8]) -> Bool {
        send(.post, id: id, packet: packet) == 1
    }

    private static func output(count: Int) throws -> [UInt8] {
        guard count >= MermaidWorkerWire.headerSize,
              count <= MermaidWorkerWire.maxOutput + MermaidWorkerWire.headerSize
        else { throw MermaidError.internalError }
        var bytes = [UInt8](repeating: 0, count: count)
        guard copy(.output, bytes: &bytes) else { throw MermaidError.internalError }
        return bytes
    }

    private static func exchange(_ id: UInt32, _ packet: [UInt8]) throws -> [UInt8] {
        try output(count: send(.exchange, id: id, packet: packet))
    }

    static func received(_ id: UInt32, count: Int) {
        guard let response = try? output(count: count) else {
            // The JS host owns timeouts, suspension and worker replacement.
            // Release every interrupted job and re-probe its transport on redraw.
            if bridge.interrupted(id) { publish() }
            return
        }
        if bridge.receive(id, bytes: response, post: post) { publish() }
    }

    static func forget(_ id: FenceId) {
        bridge.forget(.fence(runtime: currentRuntimeId(), id: id))
        guard usesPackets, let payload = try? MermaidWorkerWire.forget(id) else { return }
        if usesWorker { _ = try? bridge.auxiliary(payload, post: post) }
        _ = try? bridge.exchange(payload, using: exchange)
    }

    private static func start(_ op: Operation, source: String, argument: UInt64, style: [UInt8] = []) -> Int {
        var text = op == .fetch ? source : MermaidParser.guestSource(source)
        guard text.utf8.count <= Int32.max else { return -1 }
        return text.withUTF8 { sourceBytes in
            style.withUnsafeBufferPointer { styleBytes in
                Int(rune_browser_mermaid(op.rawValue, argument,
                                         sourceBytes.baseAddress, Int32(sourceBytes.count),
                                         styleBytes.baseAddress, Int32(styleBytes.count), nil, 0))
            }
        }
    }

    private static func copy(_ op: Operation, bytes: inout [UInt8]) -> Bool {
        bytes.withUnsafeMutableBufferPointer {
            Int(rune_browser_mermaid(op.rawValue, 0, nil, 0, nil, 0, $0.baseAddress, Int32($0.count))) == $0.count
        }
    }

    static func measure(lines: Bool, textLength: Int, count: Int) -> UInt64 {
        guard let font = activeFont, (0...MermaidWire.maxString).contains(textLength),
              (0...MermaidWire.maxNodes).contains(count) else { return 0 }
        let spans = lines ? 0 : count
        var input = [UInt8](repeating: 0, count: 24 + textLength + 12 * spans)
        guard copy(.measurement, bytes: &input),
              let request = MermaidMeasureRequest(input, textLength: textLength, spanCount: spans, baseFont: font)
        else { return 0 }
        guard lines else { return request.packedSize() }
        var result = request.packedLines(capacity: count)
        if !result.bytes.isEmpty && !copy(.writeLines, bytes: &result.bytes) { return 0 }
        return UInt64(result.total)
    }

    private static func ensureReady() -> Bool {
        if let effect = machine.step(.request) { apply(effect) }
        return isReady
    }

    static func supported(_ source: String, maxItems: Int) -> Bool {
        guard source.utf8.count <= MermaidWire.maxSource, ensureReady() else { return false }
        if usesPackets {
            guard let payload = try? MermaidWorkerWire.supported(MermaidParser.guestSource(source), maxItems: maxItems),
                  case let .supported(ok)? = try? bridge.exchange(payload, using: exchange) else { return false }
            return ok
        }
        return start(.supported, source: source, argument: UInt64(clamping: maxItems)) > 0
    }

    private static func render(
        _ op: Operation, source: String, style: MermaidTheme, flag: Bool,
        hover: (MermaidHover, Color)? = nil, previous: SteadyMemory? = nil,
        fence: FenceId? = nil, reset: Bool = false
    ) throws -> [UInt8] {
        guard source.utf8.count <= MermaidWire.maxSource, activeFont == nil else { throw MermaidError.internalError }
        guard ensureReady() else { throw MermaidError.moduleUnavailable }
        let options = try MermaidWire.encodeStyleRequest(
            style, hover: hover, previous: usesPackets && fence != nil ? nil : previous)
        if usesPackets {
            let request = MermaidWorkerWire.Render(
                source: MermaidParser.guestSource(source), options: options, font: style.font, svg: op == .svg,
                flag: flag, epoch: TextMeasure.currentFontEpoch, fence: fence, reset: reset)
            do {
                if op == .scene, usesWorker {
                    let key: MermaidWorkerBridge.Key
                    if let fence {
                        key = .fence(runtime: currentRuntimeId(), id: fence)
                    } else {
                        let lookup = MermaidScenes.Lookup(
                            src: source, style: style, hover: hover, growing: flag, fontEpoch: 0)
                        key = .scene(runtime: currentRuntimeId(), hash: lookup.hash)
                    }
                    switch try bridge.request(request, key: key, post: post) {
                    case .completed(let result): return result
                    case .pending: throw MermaidError.moduleUnavailable
                    case .synchronous: break
                    }
                }
                return try bridge.run(request, using: exchange)
            } catch MermaidWorkerWire.WorkerFailure.measureLoop {
                throw MermaidError.layoutLimitExceeded(diagram: String(source.prefix { !$0.isWhitespace }))
            }
        }
        activeFont = style.font
        defer { activeFont = nil }
        let count = start(op, source: source, argument: flag ? 1 : 0, style: options)
        guard count > 0, count <= MermaidWire.maxWire else { throw MermaidError.internalError }
        var bytes = [UInt8](repeating: 0, count: count)
        guard copy(.output, bytes: &bytes) else { throw MermaidError.internalError }
        return bytes
    }

    static func scene(
        _ source: String, style: MermaidTheme, hover: (MermaidHover, Color)?, previous: SteadyMemory??,
        fence: FenceId? = nil, reset: Bool = false
    ) -> MermaidScenes.Built {
        let prior = previous ?? nil
        if let error = MermaidParser.headerError(source) { return .init(result: .failure(error), memory: prior) }
        do {
            let bytes = try render(.scene, source: source, style: style, flag: previous != nil,
                                   hover: hover, previous: prior, fence: fence, reset: reset)
            let decoded = try MermaidWire.decodeSceneResult(bytes, font: style.font)
            let held = prior?.size ?? .zero
            let shared = decoded.result.map { scene in
                var scene = scene
                if previous != nil { scene.size = Vec2(max(scene.size.x, held.x), max(scene.size.y, held.y)) }
                return MermaidScenes.Shared(scene, source: source)
            }
            guard previous != nil else { return .init(result: shared, memory: nil) }
            var next = decoded.steady ?? SteadyMemory()
            next.size = (try? shared.get().scene.size) ?? held
            return .init(result: shared, memory: next)
        } catch {
            return .init(result: .failure(error as? MermaidError ?? .internalError), memory: nil)
        }
    }

    static func svg(_ source: String, style: MermaidTheme, framed: Bool) -> Result<String, MermaidError> {
        if let error = MermaidParser.headerError(source) { return .failure(error) }
        do {
            let bytes = try render(.svg, source: source, style: style, flag: framed)
            return try MermaidWire.decodeSVGResult(bytes)
        } catch {
            return .failure(error as? MermaidError ?? .internalError)
        }
    }
}
#endif
