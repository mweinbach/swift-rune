// Native launcher preparation and cached reveals (window/host/stepping.rs).
// Use wall-clock time for retries even if an inspector pauses the app clock.
import Foundation

@MainActor
final class LauncherReveal {
    typealias DrawSize = SIMD2<Int>
    static let timeout = "launcher first frame was not ready within two seconds"

    private(set) var first = WindowFirstFrame()
    private(set) var preparedSize: DrawSize?
    private var pending: (@MainActor () -> Void)?
    private var failed = false
    private let redraw: @MainActor () -> Void
    private let report: @MainActor (String?) -> Void
    private let schedule: @MainActor (Double?) -> Void

    init(redraw: @escaping @MainActor () -> Void, report: @escaping @MainActor (String?) -> Void,
         schedule: @escaping @MainActor (Double?) -> Void) {
        self.redraw = redraw
        self.report = report
        self.schedule = schedule
    }

    var preparing: Bool { first.deadline != nil }
    var waitsForGPU: Bool { !first.ready }

    func prepare(at now: Double) {
        guard !first.ready, !preparing else { return }
        first.prepare(now: now)
        schedule(first.deadline?.0)
    }

    func resized(to size: DrawSize) {
        guard size != preparedSize else { return }
        first.missed()
        preparedSize = nil
    }

    /// A newer show may supersede an older activation request without
    /// restarting the two-second preparation budget.
    func reveal(visible: Bool, stale: Bool, size: DrawSize, at now: Double,
                order: @escaping @MainActor () -> Void) {
        let dirty = stale || preparedSize != size
        if first.requestReveal(stale: dirty, visible: visible, now: now) {
            pending = nil
            order()
            if visible && dirty { redraw() }
        } else {
            pending = order
            schedule(first.deadline?.0)
        }
    }

    func hide() {
        first.hide()
        pending = nil
        schedule(first.deadline?.0)
    }

    func due(at now: Double) {
        guard let (retry, until) = first.deadline else { return }
        if now < retry {
            schedule(retry)
        } else if now >= until {
            schedule(nil)
            if first.expire() {
                orderPending()
                redraw()
            } else if !first.notified {
                failed = true
                report(Self.timeout)
            }
        } else {
            let next = min(now + 0.016, until)
            first.retryAt(next)
            schedule(next)
            redraw()
        }
    }

    /// A fit-height request may have invalidated a drawable after acquisition.
    /// Keep the existing retry budget while the resized surface is prepared.
    func submitted(size: DrawSize, expected: DrawSize, stale: Bool, ready: () -> Void) {
        first.gpuDone()
        guard size == expected, size.x > 0, size.y > 0, !first.revealing || !stale else {
            preparedSize = nil
            first.missed()
            return
        }
        preparedSize = size
        let show = first.complete()
        first.notify()
        schedule(nil)
        if failed {
            failed = false
            report(nil)
        }
        ready()
        if show { orderPending() }
    }

    private func orderPending() {
        let order = pending
        pending = nil
        order?()
    }
}

#if os(macOS)
import AppKit
import QuartzCore

/// One timer per hidden launcher's preparation spell. A missed drawable
/// retries at most once every 16ms, including during menu tracking.
@MainActor
final class MacLauncher {
    static let forceGPUWait = ProcessInfo.processInfo.environment["RUNE_FIRST_FRAME_WAITS"] != nil
    private let redraw: @MainActor () -> Void
    private let report: @MainActor (String?) -> Void
    private var timer: Timer?
    private lazy var driver = LauncherReveal(redraw: { [weak self] in
        // A request may arrive while the view is draining its current frame.
        DispatchQueue.main.async { [weak self] in self?.redraw() }
    }, report: report) { [weak self] in
        self?.schedule($0)
    }

    init(redraw: @escaping @MainActor () -> Void, report: @escaping @MainActor (String?) -> Void) {
        self.redraw = redraw
        self.report = report
    }

    private func schedule(_ deadline: Double?) {
        guard deadline != nil || timer != nil else { return }
        timer?.invalidate()
        timer = nil
        guard let deadline else { return }
        let timer = Timer(timeInterval: max(0, deadline - CACurrentMediaTime()), repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.timer = nil
                self.driver.due(at: CACurrentMediaTime())
            }
        }
        self.timer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    var preparing: Bool { driver.preparing }
    var waitsForGPU: Bool { driver.waitsForGPU }

    func prepare() { driver.prepare(at: CACurrentMediaTime()) }
    func hide() { driver.hide() }
    func resized(in view: NSView, to extent: WindowDrawableExtent) {
        if view.window?.isVisible == false { driver.resized(to: extent.launchSize) }
    }
    func reveal(in view: NSView, extent: WindowDrawableExtent, stale: Bool, order: @escaping @MainActor () -> Void) {
        driver.reveal(visible: view.window?.isVisible == true, stale: stale, size: extent.launchSize,
                      at: CACurrentMediaTime(), order: order)
    }

    func submitted(extent: WindowDrawableExtent, width: Int, height: Int, stale: Bool, ready: () -> Void) {
        driver.submitted(size: .init(width, height), expected: extent.launchSize, stale: stale, ready: ready)
    }
}
#endif
