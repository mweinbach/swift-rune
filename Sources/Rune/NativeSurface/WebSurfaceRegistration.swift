#if os(WASI)
import Foundation

/// Keeps a JavaScript surface registration live. Replacing an id invalidates
/// the old JS handle even if the old Swift token is released later.
public final class WebSurfaceHandle: Sendable {
    public let id: String
    fileprivate let token: UInt32

    fileprivate init(id: String, token: UInt32) {
        self.id = id
        self.token = token
    }

    public func unregister() { WebExternalSurfaces.shared.unregister(token) }
    deinit { unregister() }
}

/// Retain the returned handle while JavaScript can call
/// globalThis.rune.surface(id).push(frame) or clear(). The optional
/// transform configures color, orientation-independent flips and ownership.
public func registerSurface(
    _ id: String, _ surface: NativeSurface, orient: Orient = .up,
    transform: @escaping @Sendable (WebExternalImage) -> WebExternalImage = { $0 }
) throws -> WebSurfaceHandle {
    guard !id.isEmpty else { throw NativeSurfaceError.importFailed("web surface id must not be empty") }
    guard orient.isValid else { throw FrameError.invalidOrient }
    return WebExternalSurfaces.shared.register(id, surface, orient, transform)
}

final class WebExternalSurfaces: @unchecked Sendable {
    static let shared = WebExternalSurfaces()

    struct Command: Encodable {
        let action: String
        let token: UInt32
        var id: String?
        var close: Bool?
    }
    private final class Entry {
        let surface: NativeSurface
        let orient: Orient
        let transform: @Sendable (WebExternalImage) -> WebExternalImage
        var next: UInt64 = 1

        init(_ surface: NativeSurface, _ orient: Orient,
             _ transform: @escaping @Sendable (WebExternalImage) -> WebExternalImage) {
            self.surface = surface
            self.orient = orient
            self.transform = transform
        }
    }

    private let lock = NSLock()
    private var nextToken: UInt32 = 0
    private var epoch: UInt64 = 0
    private var entries: [UInt32: Entry] = [:]
    private var commands: [Command] = []

    func register(_ id: String, _ surface: NativeSurface, _ orient: Orient,
                  _ transform: @escaping @Sendable (WebExternalImage) -> WebExternalImage) -> WebSurfaceHandle {
        lock.withLock {
            repeat { nextToken &+= 1 } while nextToken == 0 || entries[nextToken] != nil
            entries[nextToken] = Entry(surface, orient, transform)
            commands.append(.init(action: "install", token: nextToken, id: id))
            return WebSurfaceHandle(id: id, token: nextToken)
        }
    }

    func unregister(_ token: UInt32) {
        let old = lock.withLock { () -> Entry? in
            guard let old = entries.removeValue(forKey: token) else { return nil }
            commands.append(.init(action: "remove", token: token))
            return old
        }
        withExtendedLifetime(old) {}
    }

    private func unbind(_ id: UInt32, close: Bool, epoch registered: UInt64) {
        lock.withLock {
            if registered == epoch { commands.append(.init(action: "release", token: id, close: close)) }
        }
    }

    func drain() -> [Command] {
        lock.withLock {
            defer { commands = [] }
            return commands
        }
    }

    func reset() {
        let prior = lock.withLock {
            epoch &+= 1
            commands = []
            defer { entries = [:] }
            return entries
        }
        withExtendedLifetime(prior) {}
    }

    func push(token: UInt32, id: UInt32, kind: WebExternalImageKind, size: SIMD2<UInt32>) throws -> Int32 {
        let request = lock.withLock { () -> (Entry, UInt64, UInt64)? in
            guard let entry = entries[token] else { return nil }
            let frame = entry.next
            entry.next = max(1, frame &+ 1)
            return (entry, frame, epoch)
        }
        guard let (entry, frame, registered) = request else { return 0 }
        let input = try WebExternalImage(id: id, size: size, kind: kind) { [weak self] id, close in
            self?.unbind(id, close: close, epoch: registered)
        }
        let image = entry.transform(input)
        try entry.surface.pushWebExternalOriented(image, frameId: frame, orient: entry.orient)
        entry.surface.setLastError(nil)
        return input.isCloseOnDrop ? 3 : 1
    }

    func clear(_ token: UInt32) -> Bool {
        guard let surface = lock.withLock({ entries[token]?.surface }) else { return false }
        surface.clear()
        surface.setLastError(nil)
        return true
    }

    /// Ignore a late failure from a superseded JavaScript object.
    func report(id: UInt32, error: Int32, size: SIMD2<UInt32>) {
        let surfaces = lock.withLock { entries.values.map(\.surface) }
        for surface in surfaces {
            guard let frame = surface.currentFrame(), case .webExternal(let image) = frame.source,
                  image.externalID == id else { continue }
            image.observeSize(size)
            switch error {
            case 0: surface.setLastError(nil)
            case 1: surface.setLastError("web external image dimensions changed before import")
            case 2: surface.setLastError("web external image is closed or unavailable")
            default: surface.setLastError("web external image import failed")
            }
        }
    }
}

struct WebCanvasSurface: Encodable {
    let externalID: UInt32
    let videoElementID: UInt32
    let plan: WebExternalCpuDrawPlan
    let flipY: Bool
    let invert: Bool

    init?(_ draw: SurfaceDraw) {
        guard let snapshot = draw.surface.renderSnapshot() else { return nil }
        let frame = snapshot.frame
        switch frame.source {
        case .webExternal(let image):
            externalID = image.externalID
            videoElementID = 0
            flipY = image.flipY
        case .webVideo(let video):
            externalID = 0
            videoElementID = video.elementID
            flipY = false
        default:
            return nil
        }
        guard let plan = planCpuDraw(
            frameSize: [frame.size.0, frame.size.1], drawRect: draw.rect, drawClip: draw.clip,
            fit: draw.fit, place: draw.surface.place, opacity: abs(draw.opacity),
            filter: draw.surface.imageFilter, orient: frame.orient, mirrored: snapshot.mirrored
        ) else { return nil }
        self.plan = plan
        invert = draw.invertColors()
    }
}

@MainActor
private func writeSurfaceCommands<T: Encodable>(_ commands: [T]) -> Int {
    guard !commands.isEmpty else { return 0 }
    do {
        let data = try JSONEncoder().encode(commands)
        guard let bytes = RuneWebReactor.reserve(data.count) else { return -1 }
        data.copyBytes(to: bytes.assumingMemoryBound(to: UInt8.self), count: data.count)
        return data.count
    } catch { return RuneWebReactor.report(error) }
}

@MainActor @_cdecl("rune_web_surface_next")
func runeWebSurfaceNext() -> Int {
    writeSurfaceCommands(WebExternalSurfaces.shared.drain())
}

@MainActor @_cdecl("rune_web_surface_push")
func runeWebSurfacePush(_ token: UInt32, _ id: UInt32, _ raw: UInt32, _ w: UInt32, _ h: UInt32) -> Int32 {
    guard let kind = WebExternalImageKind(rawValue: raw) else { return 0 }
    do {
        let result = try WebExternalSurfaces.shared.push(token: token, id: id, kind: kind, size: [w, h])
        if result != 0 { RuneWebReactor.session?.waker.wake() }
        return result
    } catch { return Int32(clamping: RuneWebReactor.report(error)) }
}

@MainActor @_cdecl("rune_web_surface_clear")
func runeWebSurfaceClear(_ token: UInt32) -> Int32 {
    guard WebExternalSurfaces.shared.clear(token) else { return 0 }
    RuneWebReactor.session?.waker.wake()
    return 1
}

@MainActor @_cdecl("rune_web_surface_canvas")
func runeWebSurfaceCanvas() -> Int {
    writeSurfaceCommands(RuneWebReactor.session?.cpuCanvas?.browserSurfaces ?? [])
}

@MainActor @_cdecl("rune_web_surface_error")
func runeWebSurfaceError(_ id: UInt32, _ code: Int32, _ w: UInt32, _ h: UInt32) {
    WebExternalSurfaces.shared.report(id: id, error: code, size: [w, h])
}
#endif
