import Foundation
import RuneMotion

extension InCanvas {
    enum Command: Sendable {
        case handle(WindowHandleRequest)
        case extended(WindowHandleExtendedRequest)
        case place(PlaceRequest)
        case drag
        case userClose
    }

    /// Handle calls can arrive on a worker, including before the browser has
    /// mounted its canvas. Drain one FIFO on the event loop, outside the lock.
    final class Inbox: @unchecked Sendable {
        private let lock = NSLock()
        private var pending: [(Int, Command)] = []
        private let waker: Waker

        init(_ waker: Waker) { self.waker = waker }

        func send(_ id: Int, _ command: Command) {
            lock.withLock { pending.append((id, command)) }
            waker.wake()
        }

        func take() -> [(Int, Command)] {
            lock.withLock {
                let batch = pending
                pending = []
                return batch
            }
        }
    }

    final class Geometry: @unchecked Sendable {
        private let lock = NSLock()
        private var placement: WindowPlacement?
        private var size: (Float, Float)?

        func update(_ rect: MotionRect?, metrics: FrameMetrics, canvas: Vec2, scale: Float) {
            lock.withLock {
                placement = rect.map { metrics.placement($0, canvas: canvas, scale: scale) }
                size = rect.map { ($0.width, $0.height) }
            }
        }

        func attach(to handle: WindowHandle, id: Int, inbox: Inbox) {
            handle.bind(slot: id, dispatch: { [weak inbox] id, event in
                inbox?.send(id, .handle(event))
            }, placementProvider: { [weak self] in self?.lock.withLock { self?.placement } })
            handle.attachOuterSizeProvider { [weak self] in self?.lock.withLock { self?.size } }
            handle.bindExtended(scaleProvider: { [weak self] in self?.lock.withLock { self?.placement?.scale } }) {
                [weak inbox] event in inbox?.send(id, .extended(event))
            }
        }
    }

    struct Changes {
        var commands: [Command] = []
        var updated = false
        var quit = false
        var focus: (order: UInt64, key: String)?
        var opened: [AnyWindowSpec] = []
        var overlay: OverlayChange?

        mutating func take<State>(_ request: AppDrainedRequests<State>?) {
            guard let request, !request.isEmpty else { return }
            updated = true
            quit = request.quit || request.relaunch
            if let point = request.position {
                commands.append(.handle(.setPosition(x: Int32(clamping: Int(exactly: point.x.rounded()) ?? 0),
                                                     y: Int32(clamping: Int(exactly: point.y.rounded()) ?? 0))))
            }
            if let point = request.logicalPosition {
                commands.append(.extended(.setLogicalPosition(x: point.0, y: point.1)))
            }
            if let place = request.place { commands.append(.place(place)) }
            switch request.window {
            case .open: commands.append(.handle(.open))
            case .show: commands.append(.handle(.show))
            case .hide: commands.append(.handle(.hide))
            case .close: commands.append(.handle(.close))
            case .none:
                if request.activation == .focus || request.activation == .activate {
                    commands.append(.handle(.focus))
                } else if request.activation == .minimize { commands.append(.handle(.hide)) }
            }
        }
    }

    struct OverlayChange {
        var rect: MotionRect
        var visible: Bool
        var closed: Bool
        var keys: OverlayKeyRequest?
        var acceptsFocus: Bool
        var changed: Bool
        var band: ZBand
        var reposition: Bool
    }

    /// A slot is identified independently of its z-order. Its child runtime
    /// is created lazily on first show and remains alive across secondary hides.
    @MainActor final class Slot {
        let key: String?
        let handle: WindowHandle?
        let geometry = Geometry()
        var metrics: FrameMetrics
        var outer: MotionRect
        var band: ZBand
        var minimum: Vec2 = defaultMinContent
        var maximum: Vec2?
        var aspect: Vec2?
        var anchor: ResizeAnchor = .topLeft
        var transparent = false
        var shadow = false
        var clickThrough = false
        var visible = false
        var openInactive = false
        var keepRunning = false
        var startVisible = false
        var acceptsFocus = true
        var heldKeys = false
        var child: (any InCanvasChild)?
        var pendingStart: (@MainActor (Float, Bool, Bool, Waker) -> any InCanvasChild)?
        var pendingRequests: (() -> Changes)?
        var onReady: ((WindowHandle) -> Void)?
        var didCreate: (() -> Void)?
        var setSharedVisible: ((Bool) -> Void)?
        var endShared: ((String?) -> Void)?
        var clientFrame: RenderFrame?
        var presented = false

        init(key: String?, handle: WindowHandle?, metrics: FrameMetrics, outer: MotionRect, band: ZBand) {
            self.key = key
            self.handle = handle
            self.metrics = metrics
            self.outer = outer
            self.band = band
        }

        var content: MotionRect { metrics.content(in: outer) }
        var isOverlay: Bool { key == nil }

        func sync(canvas: Vec2, scale: Float) {
            child?.setContent(content, scale: scale)
            geometry.update(visible && child != nil ? outer : nil, metrics: metrics, canvas: canvas, scale: scale)
        }

        func setVisible(_ value: Bool) {
            visible = value
            handle?.updateVisibility(value)
            setSharedVisible?(value)
            if !value {
                presented = false
                clientFrame = nil
                handle?.setReady(false)
            }
            child?.visibility(value)
        }

        func close(_ reason: String? = nil) {
            child?.stop()
            child = nil
            pendingStart = nil
            pendingRequests = nil
            clientFrame = nil
            visible = false
            presented = false
            handle?.unbind()
            handle?.markClosed(reason)
            endShared?(reason)
            endShared = nil
        }
    }

    @MainActor static func initialFrame<State>(_ spec: AppWindowSpec<State>, canvas: Vec2, scale: Float, cascade: inout Int,
                                    handle: WindowHandle) -> Slot {
        let options = spec.options
        let metrics = FrameMetrics(titled: !options.borderless, resizable: options.resizable && !options.borderless)
        let minimum = options.minSize ?? spec.appSpec.minSize ?? defaultMinContent
        let aspect = options.aspectRatio.map { Vec2($0.0, $0.1) }
        let size: Vec2
        if let saved = spec.initialPlacement, saved.contentSize.0 > 0, saved.contentSize.1 > 0 {
            let value = saved.logicalContentSize()
            size = Vec2(value.0, value.1)
        } else if let px = options.physicalSize {
            size = Vec2(Float(px.0) / scale, Float(px.1) / scale)
        } else { size = spec.appSpec.size }
        let outer = metrics.outerSize(for: clampContentSize(size, minimum: minimum, maximum: options.maxSize, aspect: aspect))
        let origin: Vec2
        if let saved = spec.initialPlacement {
            let point = saved.logicalPosition()
            origin = clampOrigin(Vec2(Float(point.0), Float(point.1)), size: outer, canvas: canvas, titled: metrics.titled)
        } else if let point = spec.logicalPositionValue {
            origin = Vec2(finite(Float(point.0)), finite(Float(point.1)))
        } else if let point = options.position {
            origin = Vec2(Float(point.0) / scale, Float(point.1) / scale)
        } else if spec.isCentered {
            origin = centerOrigin(outer, canvas: canvas)
        } else {
            origin = cascadeOrigin(outer, canvas: canvas, index: cascade, titled: metrics.titled)
            cascade &+= 1
        }
        let slot = Slot(key: spec.key, handle: handle, metrics: metrics,
                        outer: .fromXYWH(origin.x, origin.y, outer.x, outer.y),
                        band: options.alwaysOnTop ? .alwaysOnTopWindow : .normalWindow)
        slot.minimum = minimum
        slot.maximum = options.maxSize
        slot.aspect = aspect
        slot.anchor = spec.resizeAnchorValue
        slot.transparent = options.transparent
        slot.shadow = options.hasShadow && (!options.borderless || !options.transparent)
        slot.clickThrough = options.clickThrough
        slot.openInactive = spec.openInactive
        slot.keepRunning = spec.keepRunning
        slot.startVisible = options.visible
        slot.onReady = spec.onReady
        return slot
    }
}

internal protocol InCanvasHostable {
    @MainActor var canvasIsland: PendingWebIsland? { get }
    @MainActor func pendingIsland(_ control: IslandControl) -> PendingWebIsland
    func rejectCanvasWindow(_ reason: String)
    @MainActor func canvasWindow(canvas: Vec2, scale: Float, cascade: inout Int, wake: Waker) -> InCanvas.Slot
}

extension TypedHostedWindowEntry: InCanvasHostable {
    @MainActor var canvasIsland: PendingWebIsland? {
        spec.browserConfig.canvasId.map { pendingIsland(IslandControl(canvasId: $0)) }
    }

    func rejectCanvasWindow(_ reason: String) {
        spec.appShared?.setWindowError(reason)
        spec.appShared?.closeHost()
    }

    @MainActor func canvasWindow(canvas: Vec2, scale: Float, cascade: inout Int, wake: Waker) -> InCanvas.Slot {
        let slot = InCanvas.initialFrame(spec, canvas: canvas, scale: scale, cascade: &cascade, handle: handle)
        slot.keepRunning = slot.keepRunning || secondary
        let shared = spec.appShared
        shared?.connect(wake)
        shared?.setVisible(false)
        slot.setSharedVisible = { shared?.setVisible($0) }
        slot.endShared = { reason in
            if let reason { shared?.setWindowError(reason) }
            shared?.closeHost()
        }
        slot.pendingRequests = {
            var changes = InCanvas.Changes()
            changes.take(shared?.takeUnstartedWindowRequests())
            return changes
        }
        slot.didCreate = { [spec, handle] in spec.onCreated?(handle) }
        slot.pendingStart = { [self] scale, dark, reducedMotion, waker in
            HeadlessRunner.registerFonts(spec.appSpec.fonts)
            let runtime = createRuntime(pixelScale: scale, systemDark: dark, reducedMotion: reducedMotion,
                                        waker: waker, browserSetup: spec.appSpec.setup,
                                        browserStateSetup: spec.appSpec.setupState)
            runtime.attachSystemChromeHandle(handle)
            var config = WebAppConfig()
            config.transparent = spec.options.transparent
            let host = WebAppHost(runtime: runtime, compositor: spec.compositor, config: config,
                                  requestedSize: spec.appSpec.size, followsSystemAppearance: spec.appSpec.dark == nil,
                                  forceReducedMotion: reducedMotion, mediaKeys: spec.mediaKeys,
                                  onGpuFallback: spec.onGpuFallback, onFrameDrawn: spec.onFrameDrawn,
                                  reports: FrameReports.forSpec(spec))
            return InCanvasClient(host: host, shared: shared, closeRequest: spec.onCloseRequest)
        }
        return slot
    }
}
