#if os(macOS) && canImport(AVKit)
import AppKit
import Foundation
@preconcurrency import AVFoundation
@preconcurrency import AVKit
import QuartzCore

/// A separate layer of the same AVPlayer lets AVKit move the picture into
/// its system window while Rune continues to consume the item video output.
@MainActor
final class ApplePictureInPicture: NSObject, AVPictureInPictureControllerDelegate {
    private let slot: ApplePiP.Slot
    let player: AVPlayer
    private let output: AVPlayerItemVideoOutput
    private let layer: AVPlayerLayer
    private let controller: AVPictureInPictureController
    private let notify: @MainActor (ApplePictureInPicture, ApplePiP.Effect) -> Void
    private var host: NSView?
    private var possibleObservation: NSKeyValueObservation?
    private var transportObservation: NSKeyValueObservation?
    private var detached = false
    private var attached = false

    static var supported: Bool { AVPictureInPictureController.isPictureInPictureSupported() }

    init?(slot: ApplePiP.Slot, player: AVPlayer, output: AVPlayerItemVideoOutput,
          size: (UInt32, UInt32)?, notify: @escaping @MainActor (ApplePictureInPicture, ApplePiP.Effect) -> Void) {
        guard Self.supported else { return nil }
        let layer = AVPlayerLayer(player: player)
        let dimensions = ApplePiP.layerBounds(size)
        layer.bounds = CGRect(x: 0, y: 0, width: dimensions.x, height: dimensions.y)
        self.layer = layer
        self.player = player
        self.output = output
        self.notify = notify
        self.slot = slot
        let source = AVPictureInPictureController.ContentSource(playerLayer: layer)
        controller = AVPictureInPictureController(contentSource: source)
        super.init()
    }

    /// AVKit needs a source window for its stop-and-restore path. The layer
    /// occupies a clipped, transparent view outside the client rectangle.
    private static func hostContentView() -> NSView? {
        guard let app = NSApp else { return nil }
        func content(_ window: NSWindow?, visible: Bool = true) -> NSView? {
            guard let window, !(window is NSPanel), !visible || window.isVisible else { return nil }
            return window.contentView
        }
        if let view = content(app.keyWindow) ?? content(app.mainWindow) { return view }
        for list in [app.orderedWindows, app.windows] {
            for window in list {
                if let view = content(window) { return view }
            }
        }
        for window in app.windows {
            if let view = content(window, visible: false) { return view }
        }
        return nil
    }

    private func ensureHost() {
        guard !detached else { return }
        if host?.window == nil, let view = Self.hostContentView() {
            let anchor = host ?? NSView(frame: CGRect(x: -1, y: -1, width: 1, height: 1))
            anchor.wantsLayer = true
            anchor.alphaValue = 0
            anchor.removeFromSuperview()
            view.addSubview(anchor, positioned: .below, relativeTo: nil)
            anchor.layer?.masksToBounds = true
            host = anchor
        }
        // Never steal a live layer back from AVKit or its floating panel.
        if !controller.isPictureInPictureActive, layer.superlayer == nil { host?.layer?.addSublayer(layer) }
    }

    func refresh(size: (UInt32, UInt32)?, notifyViews: Bool) {
        guard !detached else { return }
        let dimensions = ApplePiP.layerBounds(size)
        let bounds = CGRect(x: 0, y: 0, width: dimensions.x, height: dimensions.y)
        if !controller.isPictureInPictureActive && layer.bounds != bounds { layer.bounds = bounds }
        ensureHost()
        if !attached {
            attached = true
            output.suppressesPlayerRendering = false
            controller.delegate = self
            // Keep observation tokens separate and invalidate them before
            // detaching. The initial values are read below, outside KVO.
            possibleObservation = controller.observe(\.isPictureInPicturePossible, options: [.new]) { [weak self] _, _ in
                DispatchQueue.main.async { [weak self] in
                    guard let self, !detached else { return }
                    send(.possibleChanged(controller.isPictureInPicturePossible))
                }
            }
            transportObservation = player.observe(\.timeControlStatus, options: [.new]) { [weak self] _, _ in
                DispatchQueue.main.async { [weak self] in
                    guard let self, !detached, slot.phase.isActive else { return }
                    notify(self, .syncPlayback)
                }
            }
            send(.attached(possible: controller.isPictureInPicturePossible), notifyViews: notifyViews)
        } else {
            send(.possibleChanged(controller.isPictureInPicturePossible), notifyViews: notifyViews)
        }
    }

    func request(_ start: Bool) {
        ensureHost()
        send(start ? .requestStart : .requestStop)
    }

    private func send(_ event: ApplePiP.Event, notifyViews: Bool = true) {
        guard !detached else { return }
        for effect in slot.step(event) {
            if detached { return }
            switch effect {
            case .startController:
                ensureHost()
                controller.startPictureInPicture()
            case .stopController:
                stop()
            case .recycleController:
                if controller.isPictureInPictureActive {
                    notify(self, .syncPlayback)
                    if case .stopping(_, false) = slot.phase { notify(self, .recycleController) }
                } else {
                    send(.didStop(possible: controller.isPictureInPicturePossible))
                }
            case .wakeViews where !notifyViews:
                break
            default:
                notify(self, effect)
            }
        }
    }

    private func stop() {
        let epoch = slot.stopEpoch
        controller.stopPictureInPicture()
        guard case .stopping(_, false) = slot.phase, slot.armStopFallback(epoch: epoch) else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
            guard let self, !detached, slot.stopEpoch == epoch else { return }
            send(.stopTimedOut)
        }
    }

    func detach() {
        guard !detached else { return }
        detached = true
        possibleObservation?.invalidate()
        transportObservation?.invalidate()
        possibleObservation = nil
        transportObservation = nil
        controller.delegate = nil
        if controller.isPictureInPictureActive { controller.stopPictureInPicture() }
        layer.player = nil
        layer.removeFromSuperlayer()
        host?.removeFromSuperview()
        host = nil
        output.suppressesPlayerRendering = true
        if attached { _ = slot.step(.detached) }
    }

    // AVKit may synchronously enter a delegate from a start or stop call.
    // Queue delivery so no Rune transport edit runs inside the framework call.
    nonisolated func pictureInPictureControllerDidStartPictureInPicture(_ controller: AVPictureInPictureController) {
        DispatchQueue.main.async { [weak self] in self?.send(.didStart) }
    }

    nonisolated func pictureInPictureControllerWillStopPictureInPicture(_ controller: AVPictureInPictureController) {
        DispatchQueue.main.async { [weak self] in self?.send(.willStop) }
    }

    nonisolated func pictureInPictureControllerDidStopPictureInPicture(_ controller: AVPictureInPictureController) {
        DispatchQueue.main.async { [weak self] in
            guard let self, !detached else { return }
            send(.didStop(possible: self.controller.isPictureInPicturePossible))
            ensureHost()
        }
    }

    nonisolated func pictureInPictureController(_ controller: AVPictureInPictureController,
                                                 failedToStartPictureInPictureWithError error: any Error) {
        DispatchQueue.main.async { [weak self] in
            guard let self, !detached else { return }
            send(.failedToStart(possible: self.controller.isPictureInPicturePossible))
        }
    }

    nonisolated func pictureInPictureController(
        _ controller: AVPictureInPictureController,
        restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping @Sendable (Bool) -> Void
    ) {
        DispatchQueue.main.async { [weak self] in
            self?.send(.restoreUI)
            completionHandler(true)
        }
    }
}
#endif
