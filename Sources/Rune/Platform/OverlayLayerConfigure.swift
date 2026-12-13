// SPDX-License-Identifier: MIT

/// A layer surface has no drawable until the compositor answers its initial
/// configure. GTK handles the protocol acknowledgement and its paint signal
/// is the first point at which that allocation can safely be used.
enum OverlayLayerConfigure: Equatable {
    case idle
    case configuring(LayerShellSurfaceScale)

    enum Event {
        case start(LayerShellSurfaceScale)
        case scale(LayerShellSurfaceScale)
        case configured(width: UInt32, height: UInt32, scale: LayerShellSurfaceScale?)
        case closed
        case outputGone
        case cancel
    }

    enum Effect: Equatable {
        case attach(width: UInt32, height: UInt32, scale: LayerShellSurfaceScale)
        case failClosed
        case outputGone
        case dropLayer
    }

    var pending: Bool { self != .idle }

    @discardableResult
    mutating func step(_ event: Event) -> Effect? {
        if case let .start(scale) = event {
            let replace = pending
            self = .configuring(scale.normalized)
            return replace ? .dropLayer : nil
        }
        guard case let .configuring(initial) = self else { return nil }
        self = .idle
        switch event {
        case .start: return nil
        case let .scale(scale):
            self = .configuring(scale.normalized)
            return nil
        case let .configured(width, height, scale):
            return .attach(width: width, height: height, scale: (scale ?? initial).normalized)
        case .closed: return .failClosed
        case .outputGone: return .outputGone
        case .cancel: return .dropLayer
        }
    }
}

/// A requested connector or global must still be present when mapping. In
/// particular a monitor removed between setup and show must never result in
/// the panel being placed on the primary monitor.
enum WaylandOverlayOutput: Equatable {
    case any
    case output(Int)
    case gone

    static func resolve(_ target: DisplayTarget, connected: [DisplayInfo],
                        underPointer: Int? = nil) -> Self {
        switch target {
        case .id(let id):
            return connected.firstIndex { $0.matches(id) }.map(Self.output) ?? .gone
        case .native(let id):
            guard case .wayland = id else { return .any }
            return connected.firstIndex { $0.matches(id) }.map(Self.output) ?? .gone
        case .underPointer:
            guard let index = underPointer, connected.indices.contains(index) else { return .any }
            return .output(index)
        default:
            return .any
        }
    }
}
