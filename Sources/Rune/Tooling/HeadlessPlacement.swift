import Foundation

/// Defer placement until the window's current size is known. A place request
/// from an input or poll supersedes those drained earlier in the same frame.
struct HeadlessPlacement {
    var pending: PlaceRequest?
    private(set) var record: [String: Any]?

    @discardableResult
    mutating func apply<State>(
        _ runtime: Runtime<State>, desktop: VirtualDesktop, latest: PlaceRequest?, at time: Double
    ) -> Vec2? {
        guard let request = latest ?? pending else { return nil }
        pending = nil
        let (display, frame) = desktop.place(request: request, size: (runtime.viewport.x, runtime.viewport.y))
        let origin = Vec2(frame[0], frame[1])
        _ = runtime.setWindowOrigin(origin)
        record = ["display": display, "frame": frame, "t": time]
        RuneStandardIO.output("rune-placed {\"display\":\(display),\"frame\":[\(frame.map { "\($0)" }.joined(separator: ","))],\"t\":\(time)}\n")
        return origin
    }
}
