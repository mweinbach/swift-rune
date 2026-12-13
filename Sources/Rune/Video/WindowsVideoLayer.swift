#if os(Windows) && canImport(CRuneMedia)
import CRuneWin32
import Foundation

/// Shared by every placement of one video, including placements in different windows.
internal final class WindowsVideoPublication: @unchecked Sendable {
    private let lock = NSLock()
    private var placements: [ObjectIdentifier: WindowsVideoPlacement] = [:]

    fileprivate func add(_ placement: WindowsVideoPlacement) {
        lock.withLock { placements[ObjectIdentifier(placement)] = placement }
    }

    fileprivate func remove(_ placement: WindowsVideoPlacement) {
        _ = lock.withLock { placements.removeValue(forKey: ObjectIdentifier(placement)) }
    }

    var wantsPictures: Bool {
        let current = lock.withLock { placements }
        return current.values.contains { $0.wantsPictures }
    }

    var isPresenting: Bool {
        let current = lock.withLock { placements }
        return !current.isEmpty && current.values.allSatisfy(\.isPresenting)
    }

    func requestRedraw() {
        let current = lock.withLock { placements }
        for placement in current.values { placement.wake.post() }
    }

    /// A blocked placement needs the ordinary compositor's wake. The other windows can
    /// continue presenting their own copies on the decoder queue.
    func present(_ frame: NativeSurfaceVideoFrame) -> Bool {
        let current = lock.withLock { placements }
        var all = !current.isEmpty
        for placement in current.values {
            if !placement.present(frame) { all = false }
        }
        return all
    }
}

private final class WindowsVideoPlacement: @unchecked Sendable {
    private static let nextLayerIdLock = NSLock()
    private nonisolated(unsafe) static var nextLayerIdValue: UInt64 = 1

    private static func allocateLayerId() -> UInt64 {
        nextLayerIdLock.withLock {
            let id = nextLayerIdValue
            nextLayerIdValue &+= 1
            return id
        }
    }

    /// Monotonic identity so a new layer reusing a closed surface handle value gets a fresh visual (`#1567`).
    let layerId: UInt64
    let publication: WindowsVideoPublication
    let wake: Win32Wake
    private let lock = NSLock()
    private var layer: OpaquePointer?
    private var failed = false
    // `wanted` carries the window's request to the decoder, `layer` its primed
    // swap chain back to the window. Only an attached visual can replace UI wakes.
    private var lastDevice: UInt = 0
    private var last: WindowsVideoLayerGeometry.Place?
    private var lastDestination: WindowsVideoLayerGeometry?
    private var wasIsolated = false
    private var phase = WindowsVideoPromotion.drawn
    private weak var surface: NativeSurface?
    private static let logging = ProcessInfo.processInfo.environment["RUNE_VIDEO_LOG"].map { $0 != "0" } ?? false
    private var wanted: (geometry: WindowsVideoLayerGeometry, host: OpaquePointer)?
    private var attached = false

    init(publication: WindowsVideoPublication, wake: Win32Wake) {
        self.layerId = Self.allocateLayerId()
        self.publication = publication
        self.wake = wake
        publication.add(self)
    }

    var wantsPictures: Bool {
        lock.withLock { wanted != nil && !failed }
    }

    var isPresenting: Bool {
        // A frame arriving during decoder setup can continue through the UI.
        guard lock.try() else { return false }
        defer { lock.unlock() }
        return attached && !failed
    }

    func present(_ frame: NativeSurfaceVideoFrame) -> Bool {
        lock.withLock {
            guard !failed, let (desired, host) = wanted,
                  desired.sourceWidth == frame.size.0, desired.sourceHeight == frame.size.1,
                  desired.format == frame.format, desired.color == frame.color, frame.orient == .up,
                  case .decoded(let picture) = frame.source, let texture = picture.texture else { return false }
            if let layer {
                if rune_win_video_present(layer, texture, 0) == 0 { failed = true }
                return attached && !failed
            }
            let space = WindowsVideoState.layerInputSpace(matrix: frame.color.matrix, format: frame.format)
            layer = rune_win_video_prepare(host, texture, 0, desired.sourceWidth, desired.sourceHeight,
                                           desired.x, desired.y, desired.width, desired.height,
                                           desired.clip.x, desired.clip.y, desired.clip.z, desired.clip.w,
                                           space.fullRange ? 1 : 0, space.uses709 ? 1 : 0)
            failed = layer == nil
            return false // ask the UI thread to attach the primed swap chain
        }
    }

    var needsFrame: Bool {
        guard phase.wantsPictures else { return false }
        return phase.needsFrame(showing: isPresenting && surface?.videoSnapshot()?.state == .playing)
    }

    struct Result {
        var covered = false
        var again = false
        var wantsAlpha = false
    }

    /// Run on the window thread. A busy decoder can keep an already committed,
    /// unchanged visual on screen without blocking the UI on its next present.
    func prepare(surface: NativeSurface, place: WindowsVideoLayerGeometry.Place?,
                 destination: WindowsVideoLayerGeometry?, device: UInt, isolated: Bool,
                 ready: Bool, host: () -> OpaquePointer?) -> Result {
        self.surface = surface
        let still = place != nil && place == last && device == lastDevice && destination == lastDestination
        let blocked = isolated || wasIsolated
        last = place
        lastDestination = destination
        lastDevice = device
        wasIsolated = isolated
        let stable = destination != nil && still && !blocked
        if stable && ready {
            if !lock.try() {
                if case .layered = phase { return Result(covered: true, wantsAlpha: true) }
                return Result(again: true, wantsAlpha: true)
            }
        } else {
            lock.lock()
        }
        var showFailure = false
        defer {
            lock.unlock()
            if showFailure {
                Diagnostic.emit(.surface, .degraded, .surfaceFeatureFallback,
                                message: "Could not attach a video layer. Drawing the clip in the window.")
            }
        }
        if !still { failed = false }
        let previous = phase
        let eligible = ready && !failed && !blocked && destination != nil
        let size = SIMD2(destination?.width ?? 0, destination?.height ?? 0)
        let at = SIMD2(destination?.x ?? 0, destination?.y ?? 0)
        let showing = layer != nil && wanted?.geometry == destination && !failed
        let effect = phase.step(still: still, ready: eligible, showing: showing, size: size, at: at)
        defer {
            if Self.logging, previous != phase {
                let line = "rune video layer \(layerId): \(previous) -> \(phase), still \(still), isolated \(blocked), refused \(failed), ready \(eligible), showing \(showing)\n"
                FileHandle.standardError.write(Data(line.utf8))
            }
        }
        switch effect {
        case .ask(nil):
            // Keep a former layer attached until the non-punched replacement
            // frame has actually presented over it.
            return Result(wantsAlpha: stable && !failed)
        case .ask(.some):
            if wanted == nil {
                guard let destination, let native = host() else {
                    failed = true
                    phase = .drawn
                    return Result()
                }
                wanted = (destination, native)
            }
            return Result(again: true, wantsAlpha: true)
        case .show:
            guard let layer, let wanted, rune_win_video_attach(wanted.host, layer) != 0 else {
                showFailure = true
                failed = true
                phase = .drawn
                return Result()
            }
            attached = true
            return Result(covered: true, wantsAlpha: true)
        case .punch:
            return Result(covered: true, wantsAlpha: true)
        }
    }

    private func retire() {
        if let layer { rune_win_video_hide(wanted?.host, layer) }
        layer = nil
        wanted = nil
        attached = false
    }

    func didPresent() {
        if !phase.wantsPictures { lock.withLock { retire() } }
    }

    func close() {
        publication.remove(self)
        lock.withLock { retire() }
    }
}

internal final class WindowsVideoLayers {
    struct Prepared {
        let ui: RenderFrame
        let punched: Set<UInt>
        fileprivate let kept: Set<UInt>
        fileprivate let again: Bool
        fileprivate let wantsAlpha: Bool
    }

    private static let enabled = ProcessInfo.processInfo.environment["RUNE_VIDEO_LAYER"] != "0"
    private let window: OpaquePointer
    private let hwnd: UnsafeMutableRawPointer?
    private let wake: Win32Wake
    private var native: OpaquePointer?
    private var triedOpening = false
    private var entries: [UInt: WindowsVideoPlacement] = [:]
    private var alpha = WindowsVideoLayerAlpha()
    private var switchRequested: Bool?
    private var epoch: UInt64 = 0
    private var mode: Int32 = 0

    init(window: OpaquePointer, hwnd: UnsafeMutableRawPointer?, wake: Win32Wake) {
        self.window = window
        self.hwnd = hwnd
        self.wake = wake
    }
    deinit { clear() }

    private func host() -> OpaquePointer? {
        if !triedOpening {
            triedOpening = true
            native = mode == 3 ? rune_win_video_underlay(rune_win_video_tree(window)) : rune_win_video_window(hwnd)
        }
        return native
    }

    func clear() {
        for placement in entries.values { placement.close() }
        entries.removeAll()
        if let native { rune_win_video_window_free(native) }
        native = nil
        triedOpening = false
        alpha.release()
    }

    var needsFrame: Bool {
        alpha.needsFrame || switchRequested != nil || entries.values.contains { $0.needsFrame }
    }

    var opaqueDeadline: Double? { alpha.opaqueDeadline }

    func beginTurn(at wall: Double) {
        alpha.opaqueDue(at: wall)
    }

    /// Run before the frame-slot acquire. That call rebuilds the chain with
    /// the GL context current, so the old DComp tree can then be discarded.
    func beforeAcquire() {
        guard let request = alpha.takeAlpha() else { return }
        if rune_win_video_alpha(window, request ? 1 : 0) != 0 {
            clear()
            switchRequested = request
        } else {
            alpha.failed(premultiplied: request)
        }
    }

    func acquired(mode: Int32, epoch: UInt64) {
        if self.mode != mode || self.epoch != epoch {
            clear()
            self.mode = mode
            self.epoch = epoch
        }
        alpha.holdPremultiplied(mode == 3 && rune_win_video_alpha_held(window) != 0)
        if let request = switchRequested {
            if (mode == 3) != request { alpha.failed(premultiplied: request) }
            switchRequested = nil
        }
    }

    /// A premultiplied DComp target places video below its UI. Keep Rune's
    /// existing upper visual for WGL and HWND chains, limited to unobstructed
    /// opaque rectangles. Only this window's draw is altered in either case.
    func prepare(_ frame: RenderFrame, allowPromotion: Bool) -> Prepared {
        var omitted: Set<UInt> = []
        var punched: Set<UInt> = []
        var kept: Set<UInt> = []
        var again = false
        var wantsAlpha = false
        if Self.enabled {
            let isolated = WindowsVideoLayerGeometry.isolatedSurfaces(frame)
            let duplicates = WindowsVideoLayerGeometry.duplicatedSurfaces(frame.surfaces)
            let underlay = mode >= 2
            for i in frame.surfaces.indices {
                let draw = frame.surfaces[i]
                let key = draw.surface.key
                guard draw.surface.videoAttachment != nil, kept.insert(key).inserted else { continue }
                let shot = draw.surface.renderSnapshot()
                let place = shot.map { WindowsVideoLayerGeometry.Place(draw, picture: $0.frame) }
                var destination: WindowsVideoLayerGeometry?
                var device: UInt = 0
                if allowPromotion, mode != 1, let shot, !shot.mirrored, !draw.surface.isObserved,
                   draw.surface.imageFilter == .linear, draw.surface.videoSnapshot()?.state == .playing,
                   shot.frame.orient == .up, case .decoded(let picture) = shot.frame.source,
                   !duplicates.contains(key) {
                    device = rune_win_video_device_id(picture.texture)
                    if device != 0 {
                        destination = underlay
                            ? WindowsVideoLayerGeometry.underlay(frame, index: i, picture: shot.frame)
                            : WindowsVideoLayerGeometry.destination(frame, index: i, picture: shot.frame)
                    }
                }
                let placement = entries[key] ??
                    WindowsVideoPlacement(publication: draw.surface.registerWindowsVideoLayers(), wake: wake)
                entries[key] = placement
                let result = placement.prepare(surface: draw.surface, place: place, destination: destination,
                                               device: device, isolated: isolated[i],
                                               ready: mode == 3 || mode == 0, host: host)
                if result.covered {
                    if underlay { punched.insert(key) } else { omitted.insert(key) }
                }
                again = again || result.again
                wantsAlpha = wantsAlpha || underlay && result.wantsAlpha
            }
        }
        var ui = frame
        if !omitted.isEmpty { ui.surfaces.removeAll { omitted.contains($0.surface.key) } }
        return Prepared(ui: ui, punched: punched, kept: kept, again: again, wantsAlpha: wantsAlpha)
    }

    func didPresent(_ prepared: Prepared, at wall: Double) -> Bool {
        for (key, placement) in entries {
            if prepared.kept.contains(key) {
                placement.didPresent()
            } else {
                placement.close()
                entries.removeValue(forKey: key)
            }
        }
        let again = alpha.finishFrame(wanted: prepared.wantsAlpha, premultiplied: mode == 3,
                                      fixedAlpha: rune_win_video_alpha_held(window) != 0,
                                      handed: mode >= 2 ? wall : nil)
        return prepared.again || again
    }
}
#endif
