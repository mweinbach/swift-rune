import Foundation

// =============================================================================
// Wayland Data Transfer, Presentation Feedback & Output Resolution
// (`platform/wayland/{pipe,pipe_write,drag_source/*,drop/*,primary_selection/*,
//   presentation/machine,output}.rs`)
// =============================================================================

// MARK: - Bounded Cancellable Pipe Reader & Writer (`pipe.rs`, `pipe_write.rs`)

/// Pure cross-platform bounded pipe-read loop for Wayland data transfers.
public enum WaylandPipeRead {
    /// Result of a bounded Wayland transfer pipe read.
    public enum ReadOutcome: Sendable, Equatable {
        case bytes([UInt8])
        case tooLarge
        case timedOut
        case error
    }

    public enum Poll: Sendable, Equatable {
        case readable
        case cancelled
        case timedOut
        case interrupted
        case error
    }

    public enum Read: Sendable, Equatable {
        case bytes(Int)
        case eof
        case wouldBlock
        case interrupted
        case error
    }

    /// Converts a non-zero remaining duration (seconds) into a positive millisecond timeout for
    /// `poll(2)`, rounding sub-millisecond remainders up to 1 ms and clamping to `Int32.max`.
    public static func timeoutMs(remainingSeconds: Double) -> Int32 {
        if !remainingSeconds.isFinite || remainingSeconds <= 0 {
            return 1
        }
        let nanos = remainingSeconds * 1_000_000_000.0
        let wholeMillis = floor(nanos / 1_000_000.0)
        let hasRemainder = (nanos - wholeMillis * 1_000_000.0) >= 1.0
        let rounded = wholeMillis + (hasRemainder ? 1.0 : 0.0)
        return Int32(min(max(rounded, 1.0), Double(Int32.max)))
    }

    /// Reads up to `maxBytes` from `driver` within `timeout` seconds. Returns `nil` when cancelled,
    /// `.tooLarge` as soon as the peer sends byte `maxBytes + 1`, and `.timedOut` when `timeout`
    /// elapses before EOF.
    public static func readBounded<D: WaylandPipeReadDriver>(
        driver: inout D,
        maxBytes: Int,
        timeout: Double
    ) -> ReadOutcome? {
        let deadline = driver.now() + timeout
        var out: [UInt8] = []
        var chunk = [UInt8](repeating: 0, count: 4096)
        while true {
            if driver.cancelled() { return nil }
            let remaining = deadline - driver.now()
            if remaining <= 0 { return .timedOut }
            switch driver.poll(timeoutMs: timeoutMs(remainingSeconds: remaining)) {
            case .cancelled:
                return nil
            case .interrupted:
                continue
            case .timedOut:
                if driver.now() >= deadline { return .timedOut }
                continue
            case .error:
                return .error
            case .readable:
                var innerLoop = true
                while innerLoop {
                    if driver.cancelled() { return nil }
                    let cap = min((maxBytes - out.count) + 1, chunk.count)
                    switch driver.read(into: &chunk, maxCount: cap) {
                    case .bytes(0), .eof:
                        return .bytes(out)
                    case .bytes(let n):
                        if out.count + n > maxBytes {
                            return .tooLarge
                        }
                        out.append(contentsOf: chunk[0..<n])
                    case .wouldBlock:
                        innerLoop = false
                    case .interrupted:
                        continue
                    case .error:
                        return .error
                    }
                }
            }
        }
    }
}

public protocol WaylandPipeReadDriver {
    mutating func now() -> Double
    func cancelled() -> Bool
    mutating func poll(timeoutMs: Int32) -> WaylandPipeRead.Poll
    mutating func read(into buffer: inout [UInt8], maxCount: Int) -> WaylandPipeRead.Read
}

/// Pure cross-platform bounded non-blocking pipe writer for Wayland data-transfer sources.
public enum WaylandPipeWrite {
    /// Default total write deadline (5 s) before giving up on a stalled drag-target reader.
    public static let pipeWriteTimeout: TimeInterval = 5.0

    /// Hard upper bound on a single drag-out pipe transfer (32 MiB).
    public static let maxPipeWriteBytes: Int = 32 * 1024 * 1024

    public enum Poll: Sendable, Equatable {
        case writable
        case peerClosed
        case cancelled
        case timedOut
        case interrupted
        case error
    }

    public enum Write: Sendable, Equatable {
        case bytes(Int)
        case wouldBlock
        case interrupted
        case brokenPipe
        case error
    }

    public enum WriteOutcome: Sendable, Equatable {
        case complete
        case peerClosed
        case cancelled
        case timedOut
        case tooLarge
        case error
    }

    /// Writes `payload` completely through `driver` within `maxBytes` and `timeout` seconds.
    public static func writeBounded<D: WaylandPipeWriteDriver>(
        driver: inout D,
        payload: [UInt8],
        maxBytes: Int = maxPipeWriteBytes,
        timeout: Double = pipeWriteTimeout
    ) -> WriteOutcome {
        if payload.count > maxBytes { return .tooLarge }
        if payload.isEmpty { return .complete }
        let deadline = driver.now() + timeout
        var offset = 0
        while offset < payload.count {
            if driver.cancelled() { return .cancelled }
            let now = driver.now()
            if now >= deadline { return .timedOut }
            let remaining = deadline - now
            let ms = Int32(min(max(floor(remaining * 1000.0), 1.0), Double(Int32.max)))
            switch driver.pollWritable(timeoutMs: ms) {
            case .writable:
                switch driver.write(payload[offset...]) {
                case .bytes(0):
                    return .error
                case .bytes(let n):
                    offset += n
                case .wouldBlock, .interrupted:
                    break
                case .brokenPipe:
                    return .peerClosed
                case .error:
                    return .error
                }
            case .peerClosed:
                return .peerClosed
            case .cancelled:
                return .cancelled
            case .timedOut:
                return .timedOut
            case .interrupted:
                break
            case .error:
                return .error
            }
        }
        return .complete
    }
}

public protocol WaylandPipeWriteDriver {
    mutating func now() -> Double
    func cancelled() -> Bool
    mutating func pollWritable(timeoutMs: Int32) -> WaylandPipeWrite.Poll
    mutating func write(_ slice: ArraySlice<UInt8>) -> WaylandPipeWrite.Write
}

// MARK: - Wayland Drag Source (`drag_source/{icon,mime,machine}.rs`)

/// Pure drag-icon layout, premultiplied ARGB8888 conversion, and `wl_surface` v5+ placement math.
public enum WaylandDragIcon {
    public static let maxIconDim: UInt32 = 4096
    public static let maxIconBytes: Int = 64 * 1024 * 1024

    public enum AttachPlacement: Sendable, Equatable {
        /// `wl_surface` v1..=4: pass `(dx, dy)` directly to `wl_surface.attach(buf, dx, dy)`.
        case attachOffset(dx: Int32, dy: Int32)
        /// `wl_surface` v5+: pass `(0, 0)` to `attach` and `(dx, dy)` to `wl_surface.offset`.
        case surfaceOffset(dx: Int32, dy: Int32)
    }

    public static func attachPlacement(offset: (Int32, Int32), surfaceVersion: UInt32) -> AttachPlacement {
        if surfaceVersion >= 5 {
            return .surfaceOffset(dx: offset.0, dy: offset.1)
        } else {
            return .attachOffset(dx: offset.0, dy: offset.1)
        }
    }

    /// Integer `buffer_scale` supported by `width x height` at `windowScale`.
    public static func integerBufferScale(width: UInt32, height: UInt32, windowScale: Float) -> Int32 {
        guard windowScale.isFinite, windowScale >= 1.5 else { return 1 }
        let rounded = windowScale.rounded()
        guard abs(windowScale - rounded) <= 0.01 else { return 1 }
        let s = UInt32(min(max(rounded, 1.0), 8.0))
        if s > 1 && width % s == 0 && height % s == 0 {
            return Int32(s)
        }
        return 1
    }

    /// Converts straight RGBA8 pixels to native-endian premultiplied Wayland `ARGB8888`.
    public static func rgbaToPremultipliedARGB8888(_ rgba: [UInt8]) -> [UInt8] {
        var out: [UInt8] = []
        out.reserveCapacity(rgba.count)
        let count = (rgba.count / 4) * 4
        var i = 0
        while i < count {
            let a = UInt16(rgba[i + 3])
            let r = UInt32((UInt16(rgba[i]) * a + 127) / 255)
            let g = UInt32((UInt16(rgba[i + 1]) * a + 127) / 255)
            let b = UInt32((UInt16(rgba[i + 2]) * a + 127) / 255)
            var word = (UInt32(rgba[i + 3]) << 24) | (r << 16) | (g << 8) | b
            withUnsafeBytes(of: &word) { bytes in
                out.append(contentsOf: bytes)
            }
            i += 4
        }
        return out
    }
}

/// Offered MIME assembly and RFC 2483 `text/uri-list` encoding for Wayland drag sources.
public enum WaylandDragMime {
    public static let mimeUriList = "text/uri-list"
    public static let mimePng = "image/png"
    public static let mimeTextUtf8 = "text/plain;charset=utf-8"
    public static let mimeTextPlain = "text/plain"

    public static let dndActionNone: UInt32 = 0
    public static let dndActionCopy: UInt32 = 1
    public static let dndActionMove: UInt32 = 2
    public static let dndActionAsk: UInt32 = 4

    public struct OfferedMime: Sendable, Equatable {
        public var mime: String
        public var bytes: [UInt8]

        public init(mime: String, bytes: [UInt8]) {
            self.mime = mime
            self.bytes = bytes
        }
    }

    /// Maps offered operations to the Wayland action bitmask (`copy`, `move`, and `ask`); Wayland's
    /// `wl_data_device` protocol has no Link action (`dnd_action_mask`, `99f808675`).
    public static func dndActionMask(_ operations: DragOperation) -> UInt32 {
        var mask = dndActionMask(offersCopy: operations.contains(.copy), offersMove: operations.contains(.move))
        if operations.contains(.ask) { mask |= dndActionAsk }
        return mask
    }

    /// Maps `DragItem` Copy/Move flags to the Wayland `wl_data_device_manager::dnd_action` mask.
    public static func dndActionMask(offersCopy: Bool, offersMove: Bool) -> UInt32 {
        var mask = dndActionNone
        if offersCopy { mask |= dndActionCopy }
        if offersMove { mask |= dndActionMove }
        return mask
    }

    /// Encodes local absolute paths as an RFC 2483 `text/uri-list` payload (`file://...\r\n`).
    public static func encodeUriList(_ paths: [String]) -> [UInt8] {
        let hex: [UInt8] = Array("0123456789ABCDEF".utf8)
        let prefix: [UInt8] = Array("file://".utf8)
        let crlf: [UInt8] = [0x0D, 0x0A]
        var out: [UInt8] = []
        for path in paths {
            let raw = Array(path.utf8)
            guard !raw.isEmpty, raw[0] == UInt8(ascii: "/"), !raw.contains(0) else {
                continue
            }
            out.append(contentsOf: prefix)
            for b in raw {
                let isUnreserved =
                    (b >= UInt8(ascii: "0") && b <= UInt8(ascii: "9"))
                    || (b >= UInt8(ascii: "A") && b <= UInt8(ascii: "Z"))
                    || (b >= UInt8(ascii: "a") && b <= UInt8(ascii: "z"))
                    || b == UInt8(ascii: "-") || b == UInt8(ascii: ".")
                    || b == UInt8(ascii: "_") || b == UInt8(ascii: "~")
                    || b == UInt8(ascii: "/")
                if isUnreserved {
                    out.append(b)
                } else {
                    out.append(UInt8(ascii: "%"))
                    out.append(hex[Int(b >> 4)])
                    out.append(hex[Int(b & 0x0F)])
                }
            }
            out.append(contentsOf: crlf)
        }
        return out
    }

    /// Assembles the ordered, deduplicated list of offered MIME entries for a Wayland drag source.
    public static func assembleOffers(
        custom: [(String, [UInt8])] = [],
        paths: [String] = [],
        png: [UInt8]? = nil,
        plainText: String? = nil
    ) -> [OfferedMime] {
        var offers: [OfferedMime] = []
        for (mime, bytes) in custom {
            if let idx = offers.firstIndex(where: { $0.mime == mime }) {
                offers[idx].bytes = bytes
            } else {
                offers.append(OfferedMime(mime: mime, bytes: bytes))
            }
        }
        func has(_ mime: String) -> Bool {
            offers.contains(where: { $0.mime == mime })
        }

        if !paths.isEmpty && !has(mimeUriList) {
            let uriList = encodeUriList(paths)
            if !uriList.isEmpty {
                offers.append(OfferedMime(mime: mimeUriList, bytes: uriList))
            }
        }
        if let png, !png.isEmpty, !has(mimePng) {
            offers.append(OfferedMime(mime: mimePng, bytes: png))
        }

        let effectiveText: String? = plainText ?? (!paths.isEmpty ? paths.joined(separator: "\n") : nil)
        if let text = effectiveText {
            let bytes = Array(text.utf8)
            if !has(mimeTextUtf8) {
                offers.append(OfferedMime(mime: mimeTextUtf8, bytes: bytes))
            }
            if !has(mimeTextPlain) {
                offers.append(OfferedMime(mime: mimeTextPlain, bytes: bytes))
            }
        }
        return offers
    }
}

/// Explicit cross-platform state machine for a Wayland `wl_data_source` drag-out session.
public enum WaylandDragSourceMachine {
    public static let maxConcurrentWriters: Int = 8

    public typealias DragId = UInt64
    public typealias FdId = UInt64

    /// Wayland `wl_data_device_manager::dnd_action` chosen by the compositor for this source.
    public enum SourceAction: Sendable, Equatable {
        case none
        case copy
        case move
        /// `dnd_action::ask` (`99f808675`): compliant v3 compositors resolve it to Copy/Move via a
        /// post-drop `wl_data_source.action` before `dnd_finished`.
        case ask

        public static func fromWaylandMask(_ mask: UInt32) -> SourceAction {
            if (mask & WaylandDragMime.dndActionMove) != 0 {
                return .move
            } else if (mask & WaylandDragMime.dndActionCopy) != 0 {
                return .copy
            } else if (mask & WaylandDragMime.dndActionAsk) != 0 {
                return .ask
            } else {
                return .none
            }
        }

        /// Resolves final `DragOutcome` on `dnd_finished`, including Hyprland fallback when
        /// `wl_data_source.action` was never emitted.
        public func finishedOutcome(offeredActions: UInt32) -> DragOutcome {
            switch self {
            case .copy: return .copied
            case .move: return .moved
            case .none, .ask:
                if (offeredActions & WaylandDragMime.dndActionCopy) != 0 {
                    return .copied
                } else if (offeredActions & WaylandDragMime.dndActionMove) != 0 {
                    return .moved
                } else {
                    return .cancelled
                }
            }
        }
    }

    public struct DragSession: Sendable, Equatable {
        public var dragId: DragId
        public var seat: UInt32
        public var originSurface: WaylandSurfaceId
        public var version: UInt32
        public var withinApp: Bool
        public var offers: [WaylandDragMime.OfferedMime]
        public var offeredActions: UInt32
        public var acceptedMime: String?
        public var selectedAction: SourceAction
        public var sentAny: Bool
        public var activeWriters: Int

        public init(
            dragId: DragId,
            seat: UInt32,
            originSurface: WaylandSurfaceId,
            version: UInt32,
            withinApp: Bool,
            offers: [WaylandDragMime.OfferedMime],
            offeredActions: UInt32,
            acceptedMime: String? = nil,
            selectedAction: SourceAction = .none,
            sentAny: Bool = false,
            activeWriters: Int = 0
        ) {
            self.dragId = dragId
            self.seat = seat
            self.originSurface = originSurface
            self.version = version
            self.withinApp = withinApp
            self.offers = offers
            self.offeredActions = offeredActions
            self.acceptedMime = acceptedMime
            self.selectedAction = selectedAction
            self.sentAny = sentAny
            self.activeWriters = activeWriters
        }
    }

    public enum State: Sendable, Equatable {
        case idle
        case active(DragSession)
        case dropped(DragSession)

        public var activeSeatWithinApp: (UInt32, Bool)? {
            switch self {
            case .idle: return nil
            case .active(let s), .dropped(let s): return (s.seat, s.withinApp)
            }
        }

        public var activeDragId: DragId? {
            switch self {
            case .idle: return nil
            case .active(let s), .dropped(let s): return s.dragId
            }
        }
    }

    public enum Event: Sendable, Equatable {
        case start(
            dragId: DragId,
            seat: UInt32,
            originSurface: WaylandSurfaceId,
            serial: UInt32,
            version: UInt32,
            withinApp: Bool,
            offers: [WaylandDragMime.OfferedMime],
            actionsMask: UInt32,
            withIcon: Bool
        )
        case target(dragId: DragId, mime: String?)
        case action(dragId: DragId, mask: UInt32)
        case send(dragId: DragId, mime: String, fdId: FdId)
        case writerFinished(dragId: DragId)
        case dropPerformed(dragId: DragId)
        case finished(dragId: DragId)
        case cancelled(dragId: DragId)
        case windowClosed(surface: WaylandSurfaceId)
        case displayLost
        case shutdown
    }

    public enum Effect: Sendable, Equatable {
        case startDrag(
            dragId: DragId,
            seat: UInt32,
            originSurface: WaylandSurfaceId,
            serial: UInt32,
            mimes: [String],
            actionsMask: UInt32?,
            withIcon: Bool
        )
        case writePipe(dragId: DragId, fdId: FdId, payload: [UInt8])
        case closeFd(fdId: FdId)
        case cancelWriters(dragId: DragId)
        case destroySource(dragId: DragId)
        case complete(dragId: DragId, outcome: DragOutcome)
        case flush
    }

    private static func takeSession(_ state: inout State) -> DragSession? {
        let prev = state
        state = .idle
        switch prev {
        case .active(let s), .dropped(let s): return s
        case .idle: return nil
        }
    }

    private static func pushTeardown(
        _ out: inout [Effect],
        dragId: DragId,
        outcome: DragOutcome,
        flush: Bool
    ) {
        out.append(.cancelWriters(dragId: dragId))
        out.append(.destroySource(dragId: dragId))
        out.append(.complete(dragId: dragId, outcome: outcome))
        if flush { out.append(.flush) }
    }

    /// Advances `state` by `event` and returns ordered effects.
    public static func step(state: inout State, event: Event) -> [Effect] {
        var out: [Effect] = []
        switch event {
        case let .start(dragId, seat, originSurface, serial, version, withinApp, offers, actionsMask, withIcon):
            if let prev = takeSession(&state) {
                pushTeardown(&out, dragId: prev.dragId, outcome: .cancelled, flush: true)
            }
            if offers.isEmpty {
                out.append(.complete(dragId: dragId, outcome: .cancelled))
                return out
            }
            let mimes = offers.map(\.mime)
            let wireActionsMask: UInt32? = version >= 3 ? actionsMask : nil
            state = .active(DragSession(
                dragId: dragId,
                seat: seat,
                originSurface: originSurface,
                version: version,
                withinApp: withinApp,
                offers: offers,
                offeredActions: actionsMask
            ))
            out.append(.startDrag(
                dragId: dragId,
                seat: seat,
                originSurface: originSurface,
                serial: serial,
                mimes: mimes,
                actionsMask: wireActionsMask,
                withIcon: withIcon
            ))
            out.append(.flush)

        case let .target(dragId, mime):
            mutateSession(&state, dragId: dragId) { $0.acceptedMime = mime }

        case let .action(dragId, mask):
            mutateSession(&state, dragId: dragId) { s in
                if s.version >= 3 {
                    s.selectedAction = SourceAction.fromWaylandMask(mask)
                }
            }

        case let .send(dragId, mime, fdId):
            var matchedPayload: [UInt8]?
            var capExceeded = false
            var foundSession = false
            mutateSession(&state, dragId: dragId) { s in
                foundSession = true
                if s.activeWriters >= maxConcurrentWriters {
                    capExceeded = true
                    return
                }
                if let offer = s.offers.first(where: { $0.mime == mime }) {
                    s.sentAny = true
                    s.activeWriters += 1
                    matchedPayload = offer.bytes
                }
            }
            if !foundSession || capExceeded {
                out.append(.closeFd(fdId: fdId))
                return out
            }
            if let payload = matchedPayload {
                out.append(.writePipe(dragId: dragId, fdId: fdId, payload: payload))
            } else {
                out.append(.closeFd(fdId: fdId))
            }

        case let .writerFinished(dragId):
            mutateSession(&state, dragId: dragId) { s in
                if s.activeWriters > 0 { s.activeWriters -= 1 }
            }

        case let .dropPerformed(dragId):
            if case .active(let s) = state, s.dragId == dragId, s.version >= 3 {
                state = .dropped(s)
            }

        case let .finished(dragId):
            if state.activeDragId == dragId, let s = takeSession(&state) {
                let outcome: DragOutcome = s.version >= 3
                    ? s.selectedAction.finishedOutcome(offeredActions: s.offeredActions)
                    : .copied
                pushTeardown(&out, dragId: s.dragId, outcome: outcome, flush: true)
            }

        case let .cancelled(dragId):
            if state.activeDragId == dragId, let s = takeSession(&state) {
                let outcome: DragOutcome = (s.version < 3 && s.sentAny) ? .copied : .cancelled
                pushTeardown(&out, dragId: s.dragId, outcome: outcome, flush: true)
            }

        case let .windowClosed(surface):
            let matchesOrigin: Bool
            switch state {
            case .active(let s), .dropped(let s): matchesOrigin = s.originSurface == surface
            case .idle: matchesOrigin = false
            }
            if matchesOrigin, let s = takeSession(&state) {
                pushTeardown(&out, dragId: s.dragId, outcome: .cancelled, flush: true)
            }

        case .displayLost:
            if let s = takeSession(&state) {
                pushTeardown(&out, dragId: s.dragId, outcome: .cancelled, flush: false)
            }

        case .shutdown:
            if let s = takeSession(&state) {
                pushTeardown(&out, dragId: s.dragId, outcome: .cancelled, flush: true)
            }
        }
        return out
    }

    private static func mutateSession(
        _ state: inout State,
        dragId: DragId,
        _ body: (inout DragSession) -> Void
    ) {
        switch state {
        case .active(var s) where s.dragId == dragId:
            body(&s)
            state = .active(s)
        case .dropped(var s) where s.dragId == dragId:
            body(&s)
            state = .dropped(s)
        default:
            break
        }
    }
}

// MARK: - Wayland File Drop (`drop/{uri,binding,machine}.rs`)

/// RFC 2483 `text/uri-list` decoder for local `file://` paths.
public enum WaylandUriList {
    public static func parse(_ bytes: [UInt8]) -> [String] {
        var slice = ArraySlice(bytes)
        while slice.last == 0 {
            slice = slice.dropLast()
        }
        var paths: [String] = []
        for rawLine in slice.split(separator: UInt8(ascii: "\n"), omittingEmptySubsequences: false) {
            let line = rawLine.last == UInt8(ascii: "\r") ? rawLine.dropLast() : rawLine
            if line.isEmpty || line.first == UInt8(ascii: "#") || line.allSatisfy(isAsciiWhitespace) {
                continue
            }
            if let path = parseFileUri(line) {
                paths.append(path)
            }
        }
        return paths
    }

    private static func isAsciiWhitespace(_ b: UInt8) -> Bool {
        b == 0x20 || b == 0x09 || b == 0x0A || b == 0x0C || b == 0x0D
    }

    private static func asciiEqualIgnoreCase(_ lhs: ArraySlice<UInt8>, _ rhs: [UInt8]) -> Bool {
        guard lhs.count == rhs.count else { return false }
        for (a, b) in zip(lhs, rhs) {
            let la = (a >= 65 && a <= 90) ? a + 32 : a
            let lb = (b >= 65 && b <= 90) ? b + 32 : b
            if la != lb { return false }
        }
        return true
    }

    private static func parseFileUri(_ line: ArraySlice<UInt8>) -> String? {
        guard line.count >= 8 else { return nil }
        let schemeEnd = line.index(line.startIndex, offsetBy: 7)
        guard asciiEqualIgnoreCase(line[line.startIndex..<schemeEnd], Array("file://".utf8)) else {
            return nil
        }
        let afterScheme = line[schemeEnd...]
        guard let slashIdx = afterScheme.firstIndex(of: UInt8(ascii: "/")) else { return nil }
        let host = afterScheme[..<slashIdx]
        if !host.isEmpty && !asciiEqualIgnoreCase(host, Array("localhost".utf8)) {
            return nil
        }
        let pathPart = afterScheme[slashIdx...]
        let pathEnd = pathPart.firstIndex(where: { $0 == UInt8(ascii: "?") || $0 == UInt8(ascii: "#") })
            ?? pathPart.endIndex
        guard let decoded = percentDecode(pathPart[..<pathEnd]) else { return nil }
        guard !decoded.isEmpty, decoded[0] == UInt8(ascii: "/"), !decoded.contains(0) else {
            return nil
        }
        return String(bytes: decoded, encoding: .utf8)
    }

    private static func hexVal(_ b: UInt8) -> UInt8? {
        switch b {
        case UInt8(ascii: "0")...UInt8(ascii: "9"): return b - UInt8(ascii: "0")
        case UInt8(ascii: "a")...UInt8(ascii: "f"): return b - UInt8(ascii: "a") + 10
        case UInt8(ascii: "A")...UInt8(ascii: "F"): return b - UInt8(ascii: "A") + 10
        default: return nil
        }
    }

    private static func percentDecode(_ input: ArraySlice<UInt8>) -> [UInt8]? {
        var out: [UInt8] = []
        out.reserveCapacity(input.count)
        var i = input.startIndex
        while i < input.endIndex {
            if input[i] == UInt8(ascii: "%") {
                let i1 = input.index(after: i)
                guard i1 < input.endIndex else { return nil }
                let i2 = input.index(after: i1)
                guard i2 < input.endIndex else { return nil }
                guard let hi = hexVal(input[i1]), let lo = hexVal(input[i2]) else { return nil }
                out.append((hi << 4) | lo)
                i = input.index(after: i2)
            } else {
                out.append(input[i])
                i = input.index(after: i)
            }
        }
        return out
    }
}

/// Lazy Wayland `wl_data_device` binding state machine for one window (`drop/binding.rs`).
public enum WaylandDropBinding {
    /// Grace period (500 ms) before tearing down a window's Wayland drop binding after unmount.
    public static let teardownGrace: TimeInterval = 0.500

    public struct SyncKey: Sendable, Equatable, Hashable {
        public var commit: UInt64
        public var modal: Int?
        public var activeDrag: Bool

        public init(commit: UInt64, modal: Int? = nil, activeDrag: Bool = false) {
            self.commit = commit
            self.modal = modal
            self.activeDrag = activeDrag
        }
    }

    public enum State: Sendable, Equatable {
        case unbound(lastSync: SyncKey?)
        case pendingBind(lastSync: SyncKey?)
        case readyUnbound(lastSync: SyncKey?)
        case bound(lastSync: SyncKey?)
        case tearingDown(lastSync: SyncKey?, attempt: AttemptToken, due: Double)
        case unavailable

        public static let initial: State = .unbound(lastSync: nil)

        public func needsSync(_ key: SyncKey) -> Bool {
            switch self {
            case .unavailable:
                return false
            case .unbound(let last),
                 .pendingBind(let last),
                 .readyUnbound(let last),
                 .bound(let last),
                 .tearingDown(let last, _, _):
                return last != key
            }
        }

        public var deadline: Double? {
            if case .tearingDown(_, _, let due) = self { return due }
            return nil
        }

        public var graceAttempt: AttemptToken? {
            if case .tearingDown(_, let attempt, _) = self { return attempt }
            return nil
        }
    }

    public enum Event: Sendable, Equatable {
        case windowReady
        case treeSynced(key: SyncKey, hasTargets: Bool, now: Double)
        case bindFailed
        case graceDue(attempt: AttemptToken, now: Double)
        case windowClosed
        case displayLost
    }

    public enum Effect: Sendable, Equatable {
        case bind
        case leaveRuntimeDrag
        case wakeAt(Double)
        case unbind
    }

    public static func step(seq: inout Seq, state: inout State, event: Event) -> Effects<Effect> {
        switch (state, event) {
        case (.unavailable, _):
            return .none
        case (.unbound(let lastSync), .windowReady):
            state = .readyUnbound(lastSync: lastSync)
            return .none
        case (.pendingBind(let lastSync), .windowReady):
            state = .bound(lastSync: lastSync)
            return .one(.bind)
        case (_, .windowReady):
            return .none

        case (.unbound(let lastSync), .treeSynced(let key, let hasTargets, _)),
             (.pendingBind(let lastSync), .treeSynced(let key, let hasTargets, _)):
            if lastSync == key { return .none }
            state = hasTargets ? .pendingBind(lastSync: key) : .unbound(lastSync: key)
            return .none

        case (.readyUnbound(let lastSync), .treeSynced(let key, let hasTargets, _)):
            if lastSync == key { return .none }
            if hasTargets {
                state = .bound(lastSync: key)
                return .one(.bind)
            } else {
                state = .readyUnbound(lastSync: key)
                return .none
            }

        case (.bound(let lastSync), .treeSynced(let key, let hasTargets, let now)):
            if lastSync == key { return .none }
            if hasTargets {
                state = .bound(lastSync: key)
                return .none
            } else {
                let attempt = seq.nextAttempt()
                let due = now + teardownGrace
                state = .tearingDown(lastSync: key, attempt: attempt, due: due)
                return .two(.leaveRuntimeDrag, .wakeAt(due))
            }

        case (.tearingDown(let lastSync, let attempt, let due), .treeSynced(let key, let hasTargets, _)):
            if lastSync == key { return .none }
            if hasTargets {
                state = .bound(lastSync: key)
            } else {
                state = .tearingDown(lastSync: key, attempt: attempt, due: due)
            }
            return .none

        case (.bound, .bindFailed):
            state = .unavailable
            return .none
        case (_, .bindFailed):
            return .none

        case (.tearingDown(let lastSync, let armed, let due), .graceDue(let attempt, let now))
            where attempt == armed && now >= due:
            state = .readyUnbound(lastSync: lastSync)
            return .one(.unbind)
        case (_, .graceDue):
            return .none

        case (.bound, .windowClosed):
            state = .unbound(lastSync: nil)
            return .two(.leaveRuntimeDrag, .unbind)
        case (.tearingDown, .windowClosed):
            state = .unbound(lastSync: nil)
            return .one(.unbind)
        case (_, .windowClosed):
            state = .unbound(lastSync: nil)
            return .none

        case (.bound, .displayLost):
            state = .unavailable
            return .two(.leaveRuntimeDrag, .unbind)
        case (.tearingDown, .displayLost):
            state = .unavailable
            return .one(.unbind)
        case (_, .displayLost):
            state = .unavailable
            return .none
        }
    }
}

/// Pure Wayland `wl_data_device` / `wl_data_offer` file-drop state machine (`drop/machine.rs`).
public enum WaylandDropMachine {
    public static let uriListMime = "text/uri-list"
    public static let maxUriListBytes: Int = 1024 * 1024
    public static let enterReadTimeout: TimeInterval = 0.500
    public static let dropReadTimeout: TimeInterval = 2.000
    public static let maxPendingOffers: Int = 16

    public typealias OfferId = UInt32
    public typealias WindowToken = UInt64

    public enum ReadPhase: Sendable, Equatable {
        case enter
        case drop

        public var timeout: TimeInterval {
            switch self {
            case .enter: return enterReadTimeout
            case .drop: return dropReadTimeout
            }
        }
    }

    /// Selected DnD action reported by `wl_data_offer.action` (v3+).
    public enum SelectedAction: Sendable, Equatable {
        case none
        case copy
        case move
        case ask

        public static func fromWaylandMask(_ bits: UInt32) -> SelectedAction {
            switch bits {
            case WaylandDragMime.dndActionCopy: return .copy
            case WaylandDragMime.dndActionMove: return .move
            case WaylandDragMime.dndActionAsk: return .ask
            default: return .none
            }
        }

        public var isFinalAction: Bool {
            self == .copy || self == .move
        }

        /// Only `copy` may call `wl_data_offer.finish` on our copy-only drop target.
        public var allowsCopyFinish: Bool {
            self == .copy
        }
    }

    /// Logical file-drop step delivered to the host window.
    public enum FileStep: Sendable, Equatable {
        case enter(paths: [String], x: Float, y: Float)
        case move(x: Float, y: Float)
        case drop(paths: [String], x: Float, y: Float)
        case leave
    }

    public struct OfferInfo: Sendable, Equatable {
        public var id: OfferId
        public var version: UInt32
        public var hasUriList: Bool
        public var selectedAction: SelectedAction

        public init(
            id: OfferId,
            version: UInt32,
            hasUriList: Bool = false,
            selectedAction: SelectedAction = .none
        ) {
            self.id = id
            self.version = version
            self.hasUriList = hasUriList
            self.selectedAction = selectedAction
        }
    }

    /// Bounded queue of unclaimed `wl_data_offer` objects capped at `maxPendingOffers`.
    public struct OfferSet: Sendable, Equatable {
        private var pending: [OfferInfo] = []

        public init() {}

        public mutating func insert(id: OfferId, version: UInt32) -> OfferId? {
            let evicted: OfferId? = pending.count >= maxPendingOffers ? pending.removeFirst().id : nil
            pending.append(OfferInfo(id: id, version: version))
            return evicted
        }

        public mutating func addMime(id: OfferId, mime: String) {
            guard mime == uriListMime, let idx = pending.firstIndex(where: { $0.id == id }) else {
                return
            }
            pending[idx].hasUriList = true
        }

        public mutating func setAction(id: OfferId, action: SelectedAction) {
            guard let idx = pending.firstIndex(where: { $0.id == id }) else { return }
            pending[idx].selectedAction = action
        }

        public mutating func take(id: OfferId) -> OfferInfo? {
            guard let idx = pending.firstIndex(where: { $0.id == id }) else { return nil }
            return pending.remove(at: idx)
        }

        public mutating func drainIds() -> [OfferId] {
            let ids = pending.map(\.id)
            pending.removeAll()
            return ids
        }
    }

    public enum State: Sendable, Equatable {
        case idle
        case rejected(offer: OfferId)
        case fetching(
            offer: OfferId,
            serial: UInt32,
            version: UInt32,
            selectedAction: SelectedAction,
            surface: WaylandSurfaceId,
            token: WindowToken,
            x: Float,
            y: Float,
            attempt: AttemptToken
        )
        case deferred(
            offer: OfferId,
            serial: UInt32,
            version: UInt32,
            selectedAction: SelectedAction,
            surface: WaylandSurfaceId,
            token: WindowToken,
            x: Float,
            y: Float
        )
        case hovering(
            offer: OfferId,
            serial: UInt32,
            version: UInt32,
            selectedAction: SelectedAction,
            surface: WaylandSurfaceId,
            token: WindowToken,
            x: Float,
            y: Float,
            paths: [String]
        )
        case dropping(
            offer: OfferId,
            version: UInt32,
            selectedAction: SelectedAction,
            surface: WaylandSurfaceId,
            token: WindowToken,
            x: Float,
            y: Float,
            attempt: AttemptToken,
            fallbackAvailable: Bool
        )
    }

    public enum Event: Sendable, Equatable {
        case enter(
            serial: UInt32,
            surface: WaylandSurfaceId,
            target: WindowToken?,
            x: Float,
            y: Float,
            offer: OfferInfo?
        )
        case motion(x: Float, y: Float)
        case leave
        case drop
        case offerAction(offer: OfferId, action: SelectedAction)
        case readComplete(attempt: AttemptToken, outcome: WaylandPipeRead.ReadOutcome)
        case unregisterWindow(surface: WaylandSurfaceId, token: WindowToken)
        case gone
    }

    public enum Effect: Sendable, Equatable {
        case acceptOffer(offer: OfferId, serial: UInt32, mime: String?)
        case setActions(offer: OfferId, copy: Bool)
        case startRead(offer: OfferId, attempt: AttemptToken, phase: ReadPhase)
        case cancelRead(AttemptToken)
        case finishOffer(OfferId)
        case destroyOffer(OfferId)
        case flush
        case enqueueStep(surface: WaylandSurfaceId, token: WindowToken, step: FileStep)
    }

    private static func canDeliverDrop(version: UInt32, action: SelectedAction) -> Bool {
        version < 3 || action.allowsCopyFinish
    }

    private static func shouldFinish(version: UInt32, action: SelectedAction) -> Bool {
        version >= 3 && action.allowsCopyFinish
    }

    private static func rejectOffer(
        _ effects: inout Effects<Effect>,
        offer: OfferId,
        serial: UInt32,
        version: UInt32
    ) {
        effects.push(.acceptOffer(offer: offer, serial: serial, mime: nil))
        if version >= 3 {
            effects.push(.setActions(offer: offer, copy: false))
        }
        effects.push(.flush)
    }

    private static func tearDownActive(
        _ effects: inout Effects<Effect>,
        old: State,
        emitLeave: Bool
    ) {
        switch old {
        case .idle:
            break
        case .rejected(let offer), .deferred(let offer, _, _, _, _, _, _, _):
            effects.push(.destroyOffer(offer))
            effects.push(.flush)
        case .fetching(let offer, _, _, _, _, _, _, _, let attempt),
             .dropping(let offer, _, _, _, _, _, _, let attempt, _):
            effects.push(.cancelRead(attempt))
            effects.push(.destroyOffer(offer))
            effects.push(.flush)
        case .hovering(let offer, _, _, _, let surface, let token, _, _, _):
            if emitLeave {
                effects.push(.enqueueStep(surface: surface, token: token, step: .leave))
            }
            effects.push(.destroyOffer(offer))
            effects.push(.flush)
        }
    }

    public static func step(seq: inout Seq, state: inout State, event: Event) -> Effects<Effect> {
        switch event {
        case let .enter(serial, surface, target, x, y, offer):
            var effects = Effects<Effect>.none
            let old = state
            state = .idle
            tearDownActive(&effects, old: old, emitLeave: true)
            guard let info = offer else { return effects }
            guard let token = target, info.hasUriList else {
                rejectOffer(&effects, offer: info.id, serial: serial, version: info.version)
                state = .rejected(offer: info.id)
                return effects
            }
            let attempt = seq.nextAttempt()
            effects.push(.acceptOffer(offer: info.id, serial: serial, mime: uriListMime))
            if info.version >= 3 {
                effects.push(.setActions(offer: info.id, copy: true))
            }
            effects.push(.startRead(offer: info.id, attempt: attempt, phase: .enter))
            effects.push(.flush)
            state = .fetching(
                offer: info.id,
                serial: serial,
                version: info.version,
                selectedAction: info.selectedAction,
                surface: surface,
                token: token,
                x: x,
                y: y,
                attempt: attempt
            )
            return effects

        case let .motion(x, y):
            switch state {
            case let .fetching(offer, serial, version, action, surface, token, _, _, attempt):
                state = .fetching(
                    offer: offer, serial: serial, version: version, selectedAction: action,
                    surface: surface, token: token, x: x, y: y, attempt: attempt
                )
                return .none
            case let .deferred(offer, serial, version, action, surface, token, _, _):
                state = .deferred(
                    offer: offer, serial: serial, version: version, selectedAction: action,
                    surface: surface, token: token, x: x, y: y
                )
                return .none
            case let .hovering(offer, serial, version, action, surface, token, _, _, paths):
                state = .hovering(
                    offer: offer, serial: serial, version: version, selectedAction: action,
                    surface: surface, token: token, x: x, y: y, paths: paths
                )
                return .one(.enqueueStep(surface: surface, token: token, step: .move(x: x, y: y)))
            case .idle, .rejected, .dropping:
                return .none
            }

        case .leave:
            switch state {
            case .idle, .dropping:
                return .none
            default:
                var effects = Effects<Effect>.none
                let old = state
                state = .idle
                tearDownActive(&effects, old: old, emitLeave: true)
                return effects
            }

        case .drop:
            let old = state
            state = .idle
            switch old {
            case .idle:
                return .none
            case .rejected(let offer):
                return .two(.destroyOffer(offer), .flush)
            case let .hovering(offer, _, version, action, surface, token, x, y, paths):
                var effects = Effects<Effect>.none
                if canDeliverDrop(version: version, action: action) {
                    effects.push(.enqueueStep(surface: surface, token: token, step: .drop(paths: paths, x: x, y: y)))
                    if shouldFinish(version: version, action: action) {
                        effects.push(.finishOffer(offer))
                    }
                } else {
                    effects.push(.enqueueStep(surface: surface, token: token, step: .leave))
                }
                effects.push(.destroyOffer(offer))
                effects.push(.flush)
                return effects
            case let .fetching(offer, _, version, action, surface, token, x, y, attempt):
                if !canDeliverDrop(version: version, action: action) {
                    var effects = Effects<Effect>.two(.cancelRead(attempt), .destroyOffer(offer))
                    effects.push(.flush)
                    return effects
                }
                state = .dropping(
                    offer: offer, version: version, selectedAction: action,
                    surface: surface, token: token, x: x, y: y,
                    attempt: attempt, fallbackAvailable: true
                )
                return .none
            case let .deferred(offer, _, version, action, surface, token, x, y):
                if !canDeliverDrop(version: version, action: action) {
                    return .two(.destroyOffer(offer), .flush)
                }
                let attempt = seq.nextAttempt()
                state = .dropping(
                    offer: offer, version: version, selectedAction: action,
                    surface: surface, token: token, x: x, y: y,
                    attempt: attempt, fallbackAvailable: false
                )
                return .two(.startRead(offer: offer, attempt: attempt, phase: .drop), .flush)
            case .dropping:
                state = old
                return .none
            }

        case let .offerAction(offer, action):
            switch state {
            case let .fetching(id, serial, version, _, surface, token, x, y, attempt) where id == offer:
                state = .fetching(offer: id, serial: serial, version: version, selectedAction: action, surface: surface, token: token, x: x, y: y, attempt: attempt)
            case let .deferred(id, serial, version, _, surface, token, x, y) where id == offer:
                state = .deferred(offer: id, serial: serial, version: version, selectedAction: action, surface: surface, token: token, x: x, y: y)
            case let .hovering(id, serial, version, _, surface, token, x, y, paths) where id == offer:
                state = .hovering(offer: id, serial: serial, version: version, selectedAction: action, surface: surface, token: token, x: x, y: y, paths: paths)
            case let .dropping(id, version, _, surface, token, x, y, attempt, fb) where id == offer:
                state = .dropping(offer: id, version: version, selectedAction: action, surface: surface, token: token, x: x, y: y, attempt: attempt, fallbackAvailable: fb)
            default:
                break
            }
            return .none

        case let .readComplete(attempt, outcome):
            let old = state
            state = .idle
            switch old {
            case let .fetching(offer, serial, version, action, surface, token, x, y, active)
                where active == attempt:
                switch outcome {
                case .bytes(let bytes) where !bytes.isEmpty:
                    let paths = WaylandUriList.parse(bytes)
                    if !paths.isEmpty {
                        state = .hovering(
                            offer: offer, serial: serial, version: version, selectedAction: action,
                            surface: surface, token: token, x: x, y: y, paths: paths
                        )
                        return .one(.enqueueStep(surface: surface, token: token, step: .enter(paths: paths, x: x, y: y)))
                    } else {
                        var effects = Effects<Effect>.none
                        rejectOffer(&effects, offer: offer, serial: serial, version: version)
                        state = .rejected(offer: offer)
                        return effects
                    }
                case .tooLarge:
                    var effects = Effects<Effect>.none
                    rejectOffer(&effects, offer: offer, serial: serial, version: version)
                    state = .rejected(offer: offer)
                    return effects
                case .bytes, .timedOut, .error:
                    state = .deferred(
                        offer: offer, serial: serial, version: version, selectedAction: action,
                        surface: surface, token: token, x: x, y: y
                    )
                    return .none
                }

            case let .dropping(offer, version, action, surface, token, x, y, active, fallbackAvailable)
                where active == attempt:
                switch outcome {
                case .bytes(let bytes) where !bytes.isEmpty:
                    let paths = WaylandUriList.parse(bytes)
                    var effects = Effects<Effect>.none
                    if !paths.isEmpty && canDeliverDrop(version: version, action: action) {
                        effects.push(.enqueueStep(surface: surface, token: token, step: .drop(paths: paths, x: x, y: y)))
                        if shouldFinish(version: version, action: action) {
                            effects.push(.finishOffer(offer))
                        }
                    }
                    effects.push(.destroyOffer(offer))
                    effects.push(.flush)
                    return effects
                case .bytes where fallbackAvailable && canDeliverDrop(version: version, action: action),
                     .timedOut where fallbackAvailable && canDeliverDrop(version: version, action: action),
                     .error where fallbackAvailable && canDeliverDrop(version: version, action: action):
                    let nextAttempt = seq.nextAttempt()
                    state = .dropping(
                        offer: offer, version: version, selectedAction: action,
                        surface: surface, token: token, x: x, y: y,
                        attempt: nextAttempt, fallbackAvailable: false
                    )
                    return .two(.startRead(offer: offer, attempt: nextAttempt, phase: .drop), .flush)
                case .bytes, .timedOut, .error, .tooLarge:
                    return .two(.destroyOffer(offer), .flush)
                }

            default:
                state = old
                return .none
            }

        case let .unregisterWindow(surface, token):
            let old = state
            state = .idle
            switch old {
            case let .fetching(offer, serial, version, _, s, t, _, _, attempt) where s == surface && t == token:
                var effects = Effects<Effect>.one(.cancelRead(attempt))
                rejectOffer(&effects, offer: offer, serial: serial, version: version)
                state = .rejected(offer: offer)
                return effects
            case let .deferred(offer, serial, version, _, s, t, _, _) where s == surface && t == token,
                 let .hovering(offer, serial, version, _, s, t, _, _, _) where s == surface && t == token:
                var effects = Effects<Effect>.none
                rejectOffer(&effects, offer: offer, serial: serial, version: version)
                state = .rejected(offer: offer)
                return effects
            case let .dropping(offer, _, _, s, t, _, _, attempt, _) where s == surface && t == token:
                var effects = Effects<Effect>.two(.cancelRead(attempt), .destroyOffer(offer))
                effects.push(.flush)
                return effects
            default:
                state = old
                return .none
            }

        case .gone:
            var effects = Effects<Effect>.none
            let old = state
            state = .idle
            tearDownActive(&effects, old: old, emitLeave: false)
            return effects
        }
    }

    /// Registered Wayland window surfaces and their pending `FileStep` queues, keyed by
    /// `wl_surface` object ID and guarded by a monotonic `WindowToken`.
    public struct WindowMap: Sendable, Equatable {
        private struct Entry: Sendable, Equatable {
            var token: WindowToken
            var steps: [FileStep]
        }

        private var nextToken: UInt64 = 0
        private var windows: [WaylandSurfaceId: Entry] = [:]

        public init() {}

        public mutating func register(surface: WaylandSurfaceId) -> WindowToken {
            nextToken = max(nextToken &+ 1, 1)
            let token = nextToken
            windows[surface] = Entry(token: token, steps: [])
            return token
        }

        @discardableResult
        public mutating func unregister(surface: WaylandSurfaceId, token: WindowToken) -> Bool {
            if windows[surface]?.token == token {
                windows.removeValue(forKey: surface)
                return true
            }
            return false
        }

        public func token(for surface: WaylandSurfaceId) -> WindowToken? {
            windows[surface]?.token
        }

        @discardableResult
        public mutating func push(surface: WaylandSurfaceId, token: WindowToken, step: FileStep) -> Bool {
            guard var entry = windows[surface], entry.token == token else { return false }
            if case .move(let x, let y) = step,
               case .move = entry.steps.last {
                entry.steps[entry.steps.count - 1] = .move(x: x, y: y)
                windows[surface] = entry
                return true
            }
            entry.steps.append(step)
            windows[surface] = entry
            return true
        }

        public mutating func take(surface: WaylandSurfaceId) -> [FileStep] {
            guard var entry = windows[surface] else { return [] }
            let out = entry.steps
            entry.steps.removeAll()
            windows[surface] = entry
            return out
        }

        public var isEmpty: Bool { windows.isEmpty }
    }
}

// MARK: - Wayland Primary Selection (`primary_selection/machine.rs`)

/// Pure state machine, RFC 2045 MIME priority matching, and text decoding for Wayland
/// `zwp_primary_selection_unstable_v1`.
public enum WaylandPrimarySelection {
    public static let offeredMimes: [String] = ["text/plain;charset=utf-8", "text/plain", "UTF8_STRING"]
    public static let maxPrimaryBytes: Int = 4 * 1024 * 1024
    public static let primaryReadTimeout: TimeInterval = 2.000
    public static let maxPendingOffers: Int = 16
    public static let maxConcurrentWriters: Int = 8
    private static let maxRetiredSources: Int = 8
    /// Maximum distinct MIME entries kept per primary-selection offer (`MAX_OFFER_MIMES`).
    public static let maxOfferMimes: Int = 64

    public typealias SeatId = UInt32
    public typealias OfferId = UInt32
    public typealias SourceId = UInt64
    public typealias WriteFdId = UInt64

    public enum Availability: Sendable, Equatable {
        case available
        case unavailable
        case dead
    }

    public enum TextEncoding: Sendable, Equatable {
        case utf8
        case latin1
    }

    /// RFC 2045 case-insensitive ASCII preference order:
    /// `text/plain;charset=utf-8` (0) > `UTF8_STRING` (1) > `text/plain` (2) > `TEXT` (3) > `STRING` (4).
    public static func mimePriority(_ mime: String) -> (UInt8, TextEncoding)? {
        let trimmed = trimAscii(mime)
        let lower = trimmed.lowercased()
        if lower == "utf8_string" { return (1, .utf8) }
        if lower == "text/plain" { return (2, .utf8) }
        if lower == "text" { return (3, .utf8) }
        if lower == "string" { return (4, .latin1) }

        if let semi = trimmed.firstIndex(of: ";") {
            let media = trimAscii(String(trimmed[..<semi])).lowercased()
            if media == "text/plain" {
                let params = trimmed[trimmed.index(after: semi)...]
                for param in params.split(separator: ";") {
                    if let eq = param.firstIndex(of: "=") {
                        let k = trimAscii(String(param[..<eq])).lowercased()
                        if k == "charset" {
                            var v = trimAscii(String(param[param.index(after: eq)...]))
                            if v.hasPrefix("\"") && v.hasSuffix("\"") && v.count >= 2 {
                                v = String(v.dropFirst().dropLast())
                            }
                            if v.lowercased() == "utf-8" {
                                return (0, .utf8)
                            }
                        }
                    }
                }
            }
        }
        return nil
    }

    /// Picks the highest-priority text MIME, returning the exact advertised string and encoding.
    public static func selectBestMime(_ mimes: [String]) -> (String, TextEncoding)? {
        var best: (UInt8, String, TextEncoding)?
        for mime in mimes {
            if let (prio, enc) = mimePriority(mime) {
                if best == nil || prio < best!.0 {
                    best = (prio, mime, enc)
                    if prio == 0 { break }
                }
            }
        }
        return best.map { ($0.1, $0.2) }
    }

    public static func isOfferedMime(_ mime: String) -> Bool {
        guard let (prio, enc) = mimePriority(mime) else { return false }
        return enc == .utf8 && prio <= 2
    }

    /// Decodes raw bytes according to `encoding`, returning `nil` if empty.
    public static func decodeText(_ bytes: [UInt8], encoding: TextEncoding) -> String? {
        guard !bytes.isEmpty else { return nil }
        let text: String
        switch encoding {
        case .utf8:
            text = String(decoding: bytes, as: UTF8.self)
        case .latin1:
            text = String(bytes.map { Character(UnicodeScalar($0)) })
        }
        return text.isEmpty ? nil : text
    }

    private static func trimAscii(_ s: String) -> String {
        let isWs: (Character) -> Bool = { ch in
            guard let ascii = ch.asciiValue else { return false }
            return ascii == 0x20 || ascii == 0x09 || ascii == 0x0A || ascii == 0x0C || ascii == 0x0D
        }
        var start = s.startIndex
        var end = s.endIndex
        while start < end && isWs(s[start]) { start = s.index(after: start) }
        while end > start {
            let prev = s.index(before: end)
            if isWs(s[prev]) { end = prev } else { break }
        }
        return String(s[start..<end])
    }

    private struct OfferEntry: Sendable, Equatable {
        var id: OfferId
        var mimes: [String] = []

        mutating func pushMime(_ mime: String) {
            if mimes.contains(mime) { return }
            if mimes.count < maxOfferMimes {
                mimes.append(mime)
                return
            }
            // Full: cap at `maxOfferMimes`, allowing a recognized text MIME to replace a non-text
            // entry or the worst-priority text entry only when strictly higher priority (`5a3d1d898`).
            guard let (priority, _) = mimePriority(mime) else { return }
            if let nonTextIdx = mimes.firstIndex(where: { mimePriority($0) == nil }) {
                mimes[nonTextIdx] = mime
                return
            }
            var worstIdx: Int?
            var worstPriority = -1
            for (idx, existing) in mimes.enumerated() {
                if let (p, _) = mimePriority(existing), Int(p) > worstPriority {
                    worstPriority = Int(p)
                    worstIdx = idx
                }
            }
            if let idx = worstIdx, Int(priority) < worstPriority {
                mimes[idx] = mime
            }
        }
    }

    private struct SeatState: Sendable, Equatable {
        var pendingOffers: [OfferEntry] = []
        var selection: OfferEntry?
        var selectionOrder: UInt64 = 0
    }

    /// What our owned source holds (`primary_selection/machine.rs::Content`, `e3e98b7d7`).
    private enum Content: Sendable, Equatable {
        /// Its text, handed over when claimed or since provided.
        case ready(text: String, bytes: [UInt8])
        /// Nothing yet: the text is built only when a peer (or a middle click of our own) asks
        /// for it. `fds` are the peers' `send` pipes waiting for it, `read` is our own paste
        /// target, and `asked` tracks whether `.wantText` was emitted for them.
        case lazy(fds: [WriteFdId], read: String?, asked: Bool)
    }

    private struct OwnedSource: Sendable, Equatable {
        var id: SourceId
        var seat: SeatId
        var content: Content
    }

    private struct RetiredSource: Sendable, Equatable {
        var id: SourceId
        var seat: SeatId
        /// `nil` for a source retired before its text was built: the selection it stood for is
        /// gone, so its late `send`s are closed.
        var bytes: [UInt8]?
    }

    private struct ActiveRead: Sendable, Equatable {
        var attempt: AttemptToken
        var target: String
        var encoding: TextEncoding
    }

    /// Result of claiming the primary selection without its text (`wire/lazy.rs::ClaimDispatch`, `e3e98b7d7`).
    public enum ClaimDispatch: Sendable, Equatable {
        /// Our source; its text is asked for (`takeWanted`) when a peer wants it.
        case claimed(SourceId)
        /// Handled without a source (no input serial yet, or the display is gone).
        case skipped
        /// No `zwp_primary_selection_v1` here: the caller writes the text through its fallback.
        case fallback
    }

    public enum Event: Sendable, Equatable {
        case seatAdded(seat: SeatId)
        case seatRemoved(seat: SeatId)
        case dataOffer(seat: SeatId, offerId: OfferId)
        case offerMime(offerId: OfferId, mimeType: String)
        case selection(seat: SeatId, offerId: OfferId?)
        /// Take ownership immediately with eager text (backwards-compatible shorthand for
        /// `requestClaim` + `provide`).
        case requestWrite(text: String, serial: (SeatId, UInt32)?)
        /// Take ownership without the text, which a peer's `send` (or our own read) asks for later
        /// (`Effect.wantText`) and `provide` hands over (`e3e98b7d7`).
        case requestClaim(serial: (SeatId, UInt32)?)
        /// The text `wantText` asked for; `nil` when there was none to give (`e3e98b7d7`).
        case provide(sourceId: SourceId, text: String?)
        case sourceSend(sourceId: SourceId, mimeType: String, fdId: WriteFdId)
        case writerFinished
        case sourceCancelled(sourceId: SourceId)
        case requestRead(target: String, preferredSeat: SeatId?)
        case readFinished(attempt: AttemptToken, outcome: WaylandPipeRead.ReadOutcome)
        case displayLost
        case shutdown

        public static func == (lhs: Event, rhs: Event) -> Bool {
            switch (lhs, rhs) {
            case (.seatAdded(let a), .seatAdded(let b)): return a == b
            case (.seatRemoved(let a), .seatRemoved(let b)): return a == b
            case (.dataOffer(let s1, let o1), .dataOffer(let s2, let o2)): return s1 == s2 && o1 == o2
            case (.offerMime(let o1, let m1), .offerMime(let o2, let m2)): return o1 == o2 && m1 == m2
            case (.selection(let s1, let o1), .selection(let s2, let o2)): return s1 == s2 && o1 == o2
            case (.requestWrite(let t1, let s1), .requestWrite(let t2, let s2)):
                return t1 == t2 && s1?.0 == s2?.0 && s1?.1 == s2?.1
            case (.requestClaim(let s1), .requestClaim(let s2)):
                return s1?.0 == s2?.0 && s1?.1 == s2?.1
            case (.provide(let id1, let t1), .provide(let id2, let t2)):
                return id1 == id2 && t1 == t2
            case (.sourceSend(let a1, let b1, let c1), .sourceSend(let a2, let b2, let c2)):
                return a1 == a2 && b1 == b2 && c1 == c2
            case (.writerFinished, .writerFinished): return true
            case (.sourceCancelled(let a), .sourceCancelled(let b)): return a == b
            case (.requestRead(let t1, let s1), .requestRead(let t2, let s2)): return t1 == t2 && s1 == s2
            case (.readFinished(let a1, let o1), .readFinished(let a2, let o2)): return a1 == a2 && o1 == o2
            case (.displayLost, .displayLost): return true
            case (.shutdown, .shutdown): return true
            default: return false
            }
        }
    }

    public enum Effect: Sendable, Equatable {
        case getDevice(seat: SeatId)
        case destroyDevice(seat: SeatId)
        case destroyOffer(offerId: OfferId)
        case setSelection(seat: SeatId, sourceId: SourceId, serial: UInt32)
        case destroySource(sourceId: SourceId)
        case selectionLost
        case spawnWriter(fdId: WriteFdId, bytes: [UInt8])
        case closeFd(fdId: WriteFdId)
        case startRead(attempt: AttemptToken, offerId: OfferId, mime: String)
        case cancelRead(attempt: AttemptToken)
        case deliverText(attempt: AttemptToken?, target: String, text: String)
        /// Build the lazy source's text and `provide` it (`e3e98b7d7`).
        case wantText(sourceId: SourceId)
    }

    private static func closeFds(_ fds: [WriteFdId], into effects: inout [Effect]) {
        for fdId in fds {
            effects.append(.closeFd(fdId: fdId))
        }
    }

    private static func wantText(
        sourceId: SourceId,
        asked: inout Bool,
        into effects: inout [Effect]
    ) {
        if !asked {
            asked = true
            effects.append(.wantText(sourceId: sourceId))
        }
    }

    public struct State: Sendable {
        public private(set) var availability: Availability
        private var seats: [SeatId: SeatState] = [:]
        private var nextSelectionOrder: UInt64 = 0
        private var nextSourceId: SourceId = 1
        private var activeSource: OwnedSource?
        private var retiredSources: [RetiredSource] = []
        private var readSeq = Seq()
        private var activeRead: ActiveRead?
        public private(set) var activeWriters: Int = 0

        public init(availability: Availability = .available) {
            self.availability = availability
        }

        public var needsWakeOnRead: Bool {
            availability == .available && (activeSource != nil || !retiredSources.isEmpty)
        }

        public var activeSourceId: SourceId? { activeSource?.id }

        /// True while a middle click of our own waits for the active lazy source's text (`e3e98b7d7`).
        public var hasParkedRead: Bool {
            if case .lazy(_, read: .some, _) = activeSource?.content {
                return true
            }
            return false
        }

        /// Returns the MIME list currently kept for `seat`'s active selection offer.
        public func selectionMimes(forSeat seat: SeatId) -> [String] {
            seats[seat]?.selection?.mimes ?? []
        }

        private mutating func allocSourceId() -> SourceId {
            let id = nextSourceId
            nextSourceId = max(nextSourceId &+ 1, 1)
            return id
        }

        private func pickSelectionOffer(preferredSeat: SeatId?) -> (OfferId, String, TextEncoding)? {
            if let seat = preferredSeat,
               let info = seats[seat],
               let offer = info.selection,
               let (mime, enc) = selectBestMime(offer.mimes) {
                return (offer.id, mime, enc)
            }
            var best: (UInt64, OfferId, String, TextEncoding)?
            for info in seats.values {
                if let offer = info.selection,
                   let (mime, enc) = selectBestMime(offer.mimes),
                   best == nil || info.selectionOrder > best!.0 {
                    best = (info.selectionOrder, offer.id, mime, enc)
                }
            }
            return best.map { ($0.1, $0.2, $0.3) }
        }

        private func retiredBytes(_ sourceId: SourceId) -> [UInt8]? {
            retiredSources.first(where: { $0.id == sourceId })?.bytes
        }

        /// Retires the active source (if any) for a new claim, closing a lazy one's waiting pipes.
        private mutating func retireActive(into effects: inout [Effect]) {
            guard let prev = activeSource else { return }
            activeSource = nil
            if retiredSources.count >= maxRetiredSources {
                let evicted = retiredSources.removeFirst()
                effects.append(.destroySource(sourceId: evicted.id))
            }
            let bytes: [UInt8]?
            switch prev.content {
            case .ready(_, let readyBytes):
                bytes = readyBytes
            case .lazy(let fds, _, _):
                WaylandPrimarySelection.closeFds(fds, into: &effects)
                bytes = nil
            }
            retiredSources.append(RetiredSource(id: prev.id, seat: prev.seat, bytes: bytes))
        }

        fileprivate mutating func apply(_ event: Event) -> [Effect] {
            var effects: [Effect] = []
            switch event {
            case .seatAdded(let seat):
                guard availability == .available, seats[seat] == nil else { return effects }
                seats[seat] = SeatState()
                effects.append(.getDevice(seat: seat))

            case .seatRemoved(let seat):
                if let info = seats.removeValue(forKey: seat) {
                    for offer in info.pendingOffers {
                        effects.append(.destroyOffer(offerId: offer.id))
                    }
                    if let offer = info.selection {
                        effects.append(.destroyOffer(offerId: offer.id))
                    }
                    effects.append(.destroyDevice(seat: seat))
                }
                if let owned = activeSource, owned.seat == seat {
                    activeSource = nil
                    if case .lazy(let fds, _, _) = owned.content {
                        WaylandPrimarySelection.closeFds(fds, into: &effects)
                    }
                    effects.append(.destroySource(sourceId: owned.id))
                    effects.append(.selectionLost)
                }
                var kept: [RetiredSource] = []
                for retired in retiredSources {
                    if retired.seat == seat {
                        effects.append(.destroySource(sourceId: retired.id))
                    } else {
                        kept.append(retired)
                    }
                }
                retiredSources = kept

            case .dataOffer(let seat, let offerId):
                guard availability == .available, var info = seats[seat] else {
                    effects.append(.destroyOffer(offerId: offerId))
                    return effects
                }
                if info.pendingOffers.count >= maxPendingOffers {
                    let evicted = info.pendingOffers.removeFirst()
                    effects.append(.destroyOffer(offerId: evicted.id))
                }
                info.pendingOffers.append(OfferEntry(id: offerId))
                seats[seat] = info

            case .offerMime(let offerId, let mimeType):
                guard availability == .available else { return effects }
                for seat in seats.keys {
                    var info = seats[seat]!
                    if let idx = info.pendingOffers.firstIndex(where: { $0.id == offerId }) {
                        info.pendingOffers[idx].pushMime(mimeType)
                        seats[seat] = info
                        return effects
                    }
                    if var sel = info.selection, sel.id == offerId {
                        sel.pushMime(mimeType)
                        info.selection = sel
                        seats[seat] = info
                        return effects
                    }
                }

            case .selection(let seat, let offerId):
                guard availability == .available, var info = seats[seat] else {
                    if let id = offerId { effects.append(.destroyOffer(offerId: id)) }
                    return effects
                }
                if let prev = info.selection {
                    info.selection = nil
                    if prev.id != offerId {
                        effects.append(.destroyOffer(offerId: prev.id))
                    }
                }
                if let id = offerId {
                    let entry: OfferEntry
                    if let pos = info.pendingOffers.firstIndex(where: { $0.id == id }) {
                        entry = info.pendingOffers.remove(at: pos)
                    } else {
                        entry = OfferEntry(id: id)
                    }
                    nextSelectionOrder &+= 1
                    info.selection = entry
                    info.selectionOrder = nextSelectionOrder
                }
                seats[seat] = info

            case .requestWrite(let text, let serial):
                guard availability == .available, !text.isEmpty,
                      let (seat, serialVal) = serial,
                      seats[seat] != nil,
                      text.utf8.count <= maxPrimaryBytes
                else {
                    return effects
                }
                let sourceId = allocSourceId()
                retireActive(into: &effects)
                activeSource = OwnedSource(
                    id: sourceId,
                    seat: seat,
                    content: .ready(text: text, bytes: Array(text.utf8))
                )
                effects.append(.setSelection(seat: seat, sourceId: sourceId, serial: serialVal))

            case .requestClaim(let serial):
                guard availability == .available,
                      let (seat, serialVal) = serial,
                      seats[seat] != nil
                else {
                    return effects
                }
                let sourceId = allocSourceId()
                retireActive(into: &effects)
                activeSource = OwnedSource(
                    id: sourceId,
                    seat: seat,
                    content: .lazy(fds: [], read: nil, asked: false)
                )
                effects.append(.setSelection(seat: seat, sourceId: sourceId, serial: serialVal))

            case .provide(let sourceId, let providedText):
                guard var owned = activeSource, owned.id == sourceId,
                      case .lazy(let fds, let readTarget, _) = owned.content
                else {
                    return effects
                }
                guard let text = providedText, !text.isEmpty, text.utf8.count <= maxPrimaryBytes else {
                    // Nothing to give: waiting peers hear EOF, and a later request asks again.
                    WaylandPrimarySelection.closeFds(fds, into: &effects)
                    owned.content = .lazy(fds: [], read: nil, asked: false)
                    activeSource = owned
                    return effects
                }
                let bytes = Array(text.utf8)
                owned.content = .ready(text: text, bytes: bytes)
                activeSource = owned
                for fdId in fds {
                    if activeWriters >= maxConcurrentWriters {
                        effects.append(.closeFd(fdId: fdId))
                    } else {
                        activeWriters += 1
                        effects.append(.spawnWriter(fdId: fdId, bytes: bytes))
                    }
                }
                if let target = readTarget {
                    effects.append(.deliverText(attempt: nil, target: target, text: text))
                }

            case .sourceSend(let sourceId, let mimeType, let fdId):
                guard availability == .available,
                      isOfferedMime(mimeType),
                      activeWriters < maxConcurrentWriters
                else {
                    effects.append(.closeFd(fdId: fdId))
                    return effects
                }
                if var owned = activeSource, owned.id == sourceId {
                    switch owned.content {
                    case .ready(_, let bytes):
                        activeWriters += 1
                        effects.append(.spawnWriter(fdId: fdId, bytes: bytes))
                    case .lazy(let fds, _, _) where fds.count >= maxConcurrentWriters:
                        effects.append(.closeFd(fdId: fdId))
                    case .lazy(var fds, let readTarget, var asked):
                        fds.append(fdId)
                        WaylandPrimarySelection.wantText(sourceId: sourceId, asked: &asked, into: &effects)
                        owned.content = .lazy(fds: fds, read: readTarget, asked: asked)
                        activeSource = owned
                    }
                    return effects
                }
                guard let bytes = retiredBytes(sourceId) else {
                    effects.append(.closeFd(fdId: fdId))
                    return effects
                }
                activeWriters += 1
                effects.append(.spawnWriter(fdId: fdId, bytes: bytes))

            case .writerFinished:
                if activeWriters > 0 { activeWriters -= 1 }

            case .sourceCancelled(let sourceId):
                if let active = activeSource, active.id == sourceId {
                    activeSource = nil
                    if case .lazy(let fds, _, _) = active.content {
                        WaylandPrimarySelection.closeFds(fds, into: &effects)
                    }
                    effects.append(.destroySource(sourceId: sourceId))
                    effects.append(.selectionLost)
                    return effects
                }
                if let pos = retiredSources.firstIndex(where: { $0.id == sourceId }) {
                    retiredSources.remove(at: pos)
                    effects.append(.destroySource(sourceId: sourceId))
                }

            case .requestRead(let target, let preferredSeat):
                guard availability == .available else { return effects }
                if let prev = activeRead {
                    activeRead = nil
                    effects.append(.cancelRead(attempt: prev.attempt))
                }
                if var owned = activeSource {
                    switch owned.content {
                    case .ready(let text, _):
                        effects.append(.deliverText(attempt: nil, target: target, text: text))
                    case .lazy(let fds, _, var asked):
                        WaylandPrimarySelection.wantText(sourceId: owned.id, asked: &asked, into: &effects)
                        owned.content = .lazy(fds: fds, read: target, asked: asked)
                        activeSource = owned
                    }
                    return effects
                }
                guard let (offerId, mime, encoding) = pickSelectionOffer(preferredSeat: preferredSeat) else {
                    return effects
                }
                let attempt = readSeq.nextAttempt()
                activeRead = ActiveRead(attempt: attempt, target: target, encoding: encoding)
                effects.append(.startRead(attempt: attempt, offerId: offerId, mime: mime))

            case .readFinished(let attempt, let outcome):
                guard let active = activeRead, active.attempt == attempt else { return effects }
                activeRead = nil
                if case .bytes(let bytes) = outcome,
                   let text = decodeText(bytes, encoding: active.encoding) {
                    effects.append(.deliverText(attempt: attempt, target: active.target, text: text))
                }

            case .displayLost, .shutdown:
                availability = .dead
                if let active = activeRead {
                    activeRead = nil
                    effects.append(.cancelRead(attempt: active.attempt))
                }
                let seatIds = seats.keys.sorted()
                for seat in seatIds {
                    if let info = seats.removeValue(forKey: seat) {
                        for offer in info.pendingOffers {
                            effects.append(.destroyOffer(offerId: offer.id))
                        }
                        if let offer = info.selection {
                            effects.append(.destroyOffer(offerId: offer.id))
                        }
                        effects.append(.destroyDevice(seat: seat))
                    }
                }
                if let owned = activeSource {
                    activeSource = nil
                    if case .lazy(let fds, _, _) = owned.content {
                        WaylandPrimarySelection.closeFds(fds, into: &effects)
                    }
                    effects.append(.destroySource(sourceId: owned.id))
                }
                for retired in retiredSources {
                    effects.append(.destroySource(sourceId: retired.id))
                }
                retiredSources.removeAll()
            }
            return effects
        }
    }

    /// Stateful lazy primary-selection wire coordinator mirroring `primary_selection/wire/lazy.rs`
    /// (`try_claim`, `provide`, `take_wanted`, `has_parked_read`, `e3e98b7d7`).
    public struct LazyWireController: Sendable {
        public private(set) var machine: State
        public private(set) var selectionLost: Bool = false
        private var wantedSourceId: SourceId?

        public init(availability: Availability = .available) {
            self.machine = State(availability: availability)
        }

        public var hasParkedRead: Bool { machine.hasParkedRead }
        public var needsWakeOnRead: Bool { machine.needsWakeOnRead }

        /// Takes primary selection without building its text yet; returns `.claimed(sourceId)`,
        /// `.skipped` (dead display or no valid serial), or `.fallback` when unavailable.
        public mutating func tryClaim(
            serial: (SeatId, UInt32)?
        ) -> (dispatch: ClaimDispatch, effects: [Effect]) {
            if machine.availability == .unavailable {
                return (.fallback, [])
            }
            if machine.availability == .dead {
                return (.skipped, [])
            }
            let effects = WaylandPrimarySelection.step(state: &machine, event: .requestClaim(serial: serial))
            observe(effects)
            for effect in effects {
                if case .setSelection(_, let sourceId, _) = effect {
                    selectionLost = false
                    return (.claimed(sourceId), effects)
                }
            }
            return (.skipped, effects)
        }

        /// Feeds any wire event (`seatAdded`, `sourceSend`, `requestRead`, `sourceCancelled`, etc.)
        /// and records any emitted `.wantText(sourceId:)` for `takeWanted()`.
        @discardableResult
        public mutating func step(_ event: Event) -> [Effect] {
            let effects = WaylandPrimarySelection.step(state: &machine, event: event)
            observe(effects)
            return effects
        }

        /// Hands the text `takeWanted()` asked for to all waiting peers and any parked self-read.
        @discardableResult
        public mutating func provide(sourceId: SourceId, text: String?) -> [Effect] {
            let effects = WaylandPrimarySelection.step(
                state: &machine,
                event: .provide(sourceId: sourceId, text: text)
            )
            observe(effects)
            return effects
        }

        /// Returns and clears the lazy source ID whose text a peer or self-read asked for.
        public mutating func takeWanted() -> SourceId? {
            let id = wantedSourceId
            wantedSourceId = nil
            return id
        }

        private mutating func observe(_ effects: [Effect]) {
            for effect in effects {
                switch effect {
                case .wantText(let sourceId):
                    wantedSourceId = sourceId
                case .selectionLost:
                    selectionLost = true
                default:
                    break
                }
            }
        }
    }

    public static func step(state: inout State, event: Event) -> [Effect] {
        state.apply(event)
    }
}

// MARK: - Wayland Presentation Feedback (`presentation/machine.rs`)

/// Pure `wp_presentation` clock-conversion math and bounded in-flight feedback tracking.
public enum WaylandPresentation {
    public static let maxClockSkewSeconds: Double = 60.0
    public static let maxPending: Int = 64
    private static let nanosPerSec: UInt64 = 1_000_000_000

    /// Converts a Wayland `wp_presentation_feedback.presented` `(tvSecHi, tvSecLo, tvNsec)`
    /// timestamp in the compositor's `clock_id` domain onto a monotonic `Double` seconds
    /// timestamp using a paired `(now, clockNowSec, clockNowNsec)` reading.
    /// Rejects invalid nanosecond fields (`>= 1_000_000_000`) and deltas exceeding 60s.
    public static func timespecToInstant(
        now: Double,
        clockNowSec: Int64,
        clockNowNsec: Int64,
        tvSecHi: UInt32,
        tvSecLo: UInt32,
        tvNsec: UInt32
    ) -> Double? {
        guard UInt64(tvNsec) < nanosPerSec,
              clockNowNsec >= 0,
              UInt64(clockNowNsec) < nanosPerSec
        else {
            return nil
        }
        let tvSec = (UInt64(tvSecHi) << 32) | UInt64(tvSecLo)
        let secDelta = Double(tvSec) - Double(clockNowSec)
        // Quick overflow guard before exact integer arithmetic for nearby values.
        if abs(secDelta) > maxClockSkewSeconds + 2.0 {
            return nil
        }
        let intSecDelta = Int64(bitPattern: tvSec &- UInt64(bitPattern: clockNowSec))
        let nsecDelta = Int64(tvNsec) - clockNowNsec
        let (secNs, mulOverflow) = intSecDelta.multipliedReportingOverflow(by: Int64(nanosPerSec))
        guard !mulOverflow else { return nil }
        let (totalNs, addOverflow) = secNs.addingReportingOverflow(nsecDelta)
        guard !addOverflow else { return nil }
        let maxSkewNs: Int64 = 60 * Int64(nanosPerSec)
        if totalNs > maxSkewNs || totalNs < -maxSkewNs {
            return nil
        }
        let result = now + Double(totalNs) / Double(nanosPerSec)
        return result >= 0 ? result : nil
    }

    /// Bounded per-surface feedback tracker for `wp_presentation`.
    public struct SurfacePresentationState: Sendable, Equatable {
        private var nextSeq: UInt64 = 0
        private var inFlight: [UInt64] = []
        private var completed: [(UInt64, Double?)] = []

        public init() {}

        public static func == (lhs: SurfacePresentationState, rhs: SurfacePresentationState) -> Bool {
            lhs.nextSeq == rhs.nextSeq
                && lhs.inFlight == rhs.inFlight
                && lhs.completed.count == rhs.completed.count
                && zip(lhs.completed, rhs.completed).allSatisfy { $0.0 == $1.0 && $0.1 == $1.1 }
        }

        public mutating func requestFeedback(hasClockId: Bool) -> UInt64? {
            guard hasClockId else { return nil }
            nextSeq = max(nextSeq &+ 1, 1)
            let seq = nextSeq
            if inFlight.count >= maxPending {
                inFlight.removeFirst()
            }
            inFlight.append(seq)
            return seq
        }

        public mutating func onPresented(seq: UInt64, at: Double?) {
            guard let pos = inFlight.firstIndex(of: seq) else { return }
            inFlight.remove(at: pos)
            if completed.count >= maxPending {
                completed.removeFirst()
            }
            completed.append((seq, at))
        }

        public mutating func onDiscarded(seq: UInt64) {
            onPresented(seq: seq, at: nil)
        }

        public mutating func drain() -> [(UInt64, Double?)] {
            let out = completed
            completed.removeAll()
            return out
        }

        public var needsWake: Bool { !inFlight.isEmpty }
        public var inFlightCount: Int { inFlight.count }

        public mutating func reset() {
            inFlight.removeAll()
            completed.removeAll()
        }
    }
}

// MARK: - Wayland Output Geometry & Fractional Scale (`output.rs`)

/// Wayland output geometry and fractional scale resolution via `wl_output` and `zxdg_output_v1`.
public enum WaylandOutput {
    public enum Transform: Sendable, Equatable, Hashable {
        case normal
        case rotate90
        case rotate180
        case rotate270
        case flipped
        case flipped90
        case flipped180
        case flipped270

        public var swapsAxes: Bool {
            switch self {
            case .rotate90, .rotate270, .flipped90, .flipped270: return true
            case .normal, .rotate180, .flipped, .flipped180: return false
            }
        }
    }

    public struct RawOutput: Sendable, Equatable {
        public var mode: (Int32, Int32)?
        public var transform: Transform
        public var geometryPosition: (Int32, Int32)?
        public var integerScale: Int32?
        public var logicalPosition: (Int32, Int32)?
        public var logicalSize: (Int32, Int32)?

        public init(
            mode: (Int32, Int32)? = nil,
            transform: Transform = .normal,
            geometryPosition: (Int32, Int32)? = nil,
            integerScale: Int32? = nil,
            logicalPosition: (Int32, Int32)? = nil,
            logicalSize: (Int32, Int32)? = nil
        ) {
            self.mode = mode
            self.transform = transform
            self.geometryPosition = geometryPosition
            self.integerScale = integerScale
            self.logicalPosition = logicalPosition
            self.logicalSize = logicalSize
        }

        public static func == (lhs: RawOutput, rhs: RawOutput) -> Bool {
            lhs.mode?.0 == rhs.mode?.0 && lhs.mode?.1 == rhs.mode?.1
                && lhs.transform == rhs.transform
                && lhs.geometryPosition?.0 == rhs.geometryPosition?.0
                && lhs.geometryPosition?.1 == rhs.geometryPosition?.1
                && lhs.integerScale == rhs.integerScale
                && lhs.logicalPosition?.0 == rhs.logicalPosition?.0
                && lhs.logicalPosition?.1 == rhs.logicalPosition?.1
                && lhs.logicalSize?.0 == rhs.logicalSize?.0
                && lhs.logicalSize?.1 == rhs.logicalSize?.1
        }
    }

    public struct ResolvedOutput: Sendable, Equatable {
        public var position: (Int32, Int32)
        public var size: (UInt32, UInt32)
        public var scale: Double

        public init(position: (Int32, Int32), size: (UInt32, UInt32), scale: Double) {
            self.position = position
            self.size = size
            self.scale = scale
        }

        public static func == (lhs: ResolvedOutput, rhs: ResolvedOutput) -> Bool {
            lhs.position.0 == rhs.position.0 && lhs.position.1 == rhs.position.1
                && lhs.size.0 == rhs.size.0 && lhs.size.1 == rhs.size.1
                && lhs.scale == rhs.scale
        }
    }

    /// Resolves `Display` position, transformed physical size, and effective scale from queried
    /// Wayland output metadata, falling back when individual fields are absent.
    public static func resolve(raw: RawOutput?, fallback: ResolvedOutput) -> ResolvedOutput {
        guard let raw else { return fallback }
        let fallbackScale = (fallback.scale > 0 && fallback.scale.isFinite) ? fallback.scale : 1.0
        let integerScale: Double
        if let s = raw.integerScale, s > 0 {
            integerScale = Double(s)
        } else {
            integerScale = fallbackScale
        }

        let size: (UInt32, UInt32)
        if let (w, h) = raw.mode, w > 0, h > 0 {
            let (uw, uh) = (UInt32(w), UInt32(h))
            size = raw.transform.swapsAxes ? (uh, uw) : (uw, uh)
        } else {
            size = fallback.size
        }

        let position = raw.logicalPosition ?? raw.geometryPosition ?? fallback.position

        let scale: Double
        if let (lw, lh) = raw.logicalSize, lw > 0, lh > 0, size.0 > 0, size.1 > 0 {
            let (ulw, ulh) = (UInt32(lw), UInt32(lh))
            let maxPhysical = max(size.0, size.1)
            let minPhysical = min(size.0, size.1)
            let maxLogical = max(ulw, ulh)
            let minLogical = min(ulw, ulh)
            // Physical layout mode (e.g. Mutter without scale-monitor-framebuffer):
            if maxPhysical == maxLogical && minPhysical == minLogical && integerScale > 1.0 {
                scale = integerScale
            } else {
                scale = Double(maxPhysical) / Double(maxLogical)
            }
        } else {
            scale = integerScale
        }

        return ResolvedOutput(position: position, size: size, scale: scale)
    }

    /// Pure protocol state tracker for long-lived `wl_output` and `zxdg_output_v1` watches.
    public struct OutputTracker: Sendable, Equatable {
        private struct TrackedRaw: Sendable, Equatable {
            var version: UInt32
            var staged: RawOutput = RawOutput()
            var committed: RawOutput?
            var wlDone: Bool
            var xdgSeen: Bool

            mutating func tryCommit() {
                if wlDone && xdgSeen {
                    committed = staged
                }
            }
        }

        private var hasXdgManager: Bool
        private var entries: [UInt32: TrackedRaw] = [:]

        public init(hasXdgManager: Bool = false) {
            self.hasXdgManager = hasXdgManager
        }

        public mutating func setHasXdgManager(_ has: Bool) {
            hasXdgManager = has
            if !has {
                for key in entries.keys {
                    entries[key]?.xdgSeen = true
                    entries[key]?.tryCommit()
                }
            }
        }

        public mutating func addOutput(name: UInt32, version: UInt32) {
            entries[name] = TrackedRaw(
                version: version,
                wlDone: version < 2,
                xdgSeen: !hasXdgManager
            )
        }

        @discardableResult
        public mutating func removeOutput(name: UInt32) -> Bool {
            entries.removeValue(forKey: name) != nil
        }

        public mutating func onGeometry(name: UInt32, pos: (Int32, Int32), transform: Transform) {
            guard var entry = entries[name] else { return }
            entry.staged.geometryPosition = pos
            entry.staged.transform = transform
            if entry.version < 2 { entry.tryCommit() }
            entries[name] = entry
        }

        public mutating func onMode(name: UInt32, width: Int32, height: Int32) {
            guard var entry = entries[name] else { return }
            entry.staged.mode = (width, height)
            if entry.version < 2 { entry.tryCommit() }
            entries[name] = entry
        }

        public mutating func onScale(name: UInt32, factor: Int32) {
            entries[name]?.staged.integerScale = factor
        }

        public mutating func onWlDone(name: UInt32) {
            guard var entry = entries[name] else { return }
            entry.wlDone = true
            entry.tryCommit()
            entries[name] = entry
        }

        public mutating func onXdgPosition(name: UInt32, pos: (Int32, Int32)) {
            guard var entry = entries[name] else { return }
            entry.staged.logicalPosition = pos
            entry.xdgSeen = true
            entries[name] = entry
        }

        public mutating func onXdgSize(name: UInt32, size: (Int32, Int32)) {
            guard var entry = entries[name] else { return }
            entry.staged.logicalSize = size
            entry.xdgSeen = true
            entries[name] = entry
        }

        public mutating func onXdgDone(name: UInt32) {
            guard var entry = entries[name] else { return }
            entry.xdgSeen = true
            entry.tryCommit()
            entries[name] = entry
        }

        public mutating func finishInitialRoundtrip() {
            for key in entries.keys {
                if entries[key]?.wlDone == true {
                    entries[key]?.xdgSeen = true
                    entries[key]?.tryCommit()
                }
            }
        }

        public func committed(name: UInt32) -> RawOutput? {
            entries[name]?.committed
        }
    }
}
