// SPDX-License-Identifier: MIT
import Foundation

/// A display backed by an OS monitor or a synthetic identifier selected by
/// the application. `RuneDisplayId` stays available to existing Swift apps.
public typealias DisplayId = RuneDisplayId

extension NativeDisplayId: Comparable {
    /// Numeric Wayland global names coexist with the Swift connector-name
    /// syntax for hosts that expose only a label such as `"DP-1"`.
    public static func wayland(_ global: UInt32) -> Self {
        .wayland(String(global))
    }

    public var raw: UInt64? {
        switch self {
        case .macOS(let id), .x11Crtc(let id), .x11Output(let id): UInt64(id)
        case .windows(let monitor): UInt64(bitPattern: Int64(monitor))
        case .wayland(let name): UInt32(name).map(UInt64.init)
        case .other(let id): id
        }
    }

    public var virtualId: Int64? {
        if case .windows(let monitor) = self { return Int64(monitor) }
        return raw.flatMap(Int64.init(exactly:))
    }

    private var order: Int {
        switch self {
        case .macOS: 0
        case .windows: 1
        case .x11Crtc: 2
        case .x11Output: 3
        case .wayland: 4
        case .other: 5
        }
    }

    public static func < (lhs: Self, rhs: Self) -> Bool {
        if lhs.order != rhs.order { return lhs.order < rhs.order }
        if case let .windows(a) = lhs, case let .windows(b) = rhs { return a < b }
        if case let .wayland(a) = lhs, case let .wayland(b) = rhs {
            // Keep the order total for connector names and noncanonical
            // numeric spellings too, e.g. "01" and "1".
            switch (UInt32(a), UInt32(b)) {
            case let (.some(x), .some(y)) where x != y: return x < y
            case (.some, nil): return true
            case (nil, .some): return false
            default: return a < b
            }
        }
        return (lhs.raw ?? 0) < (rhs.raw ?? 0)
    }
}

extension RuneDisplayId: Comparable {
    public var nativeId: NativeDisplayId? { native }
    public var virtualId: Int64? { native?.virtualId ?? syntheticId.flatMap(Int64.init(exactly:)) }

    public static func < (lhs: Self, rhs: Self) -> Bool {
        switch (lhs.syntheticId, rhs.syntheticId) {
        case let (.some(a), .some(b)): return a < b
        case (nil, .some): return true
        case (.some, nil): return false
        case (nil, nil):
            switch (lhs.native, rhs.native) {
            case let (.some(a), .some(b)): return a < b
            case (nil, .some): return true
            default: return false
            }
        }
    }
}

extension DisplayInfo {
    internal func matches(_ target: NativeDisplayId) -> Bool {
        nativeId == target || alternateNativeIds.contains(target)
    }

    internal func matches(_ target: RuneDisplayId) -> Bool {
        if let target = target.native { return matches(target) }
        return id == target
    }
}
