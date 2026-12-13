import Foundation
import RuneMotion

/// Options for observing how much of an element is visible through its ancestors.
public struct IntersectionSpec: Sendable, Equatable {
    /// An ancestor key, key path or full path. Defaults to the window.
    public let root: String?
    /// Expansion in points, ordered top, right, bottom, left.
    public let rootMargin: [Float]
    /// Sorted, distinct visible area ratios in 0...1.
    public let thresholds: [Float]

    public init(root: String? = nil, rootMargin: [Float] = [0, 0, 0, 0], thresholds: [Float] = [0]) {
        self.root = root
        self.rootMargin = (0..<4).map { i in
            rootMargin.indices.contains(i) && rootMargin[i].isFinite && rootMargin[i] != 0 ? rootMargin[i] : 0
        }
        let sorted = Set(thresholds.filter(\.isFinite).map { $0 <= 0 ? Float.zero : min(1, $0) }).sorted()
        self.thresholds = sorted.isEmpty ? [0] : sorted
    }

    public func root(_ selector: String) -> Self {
        Self(root: selector, rootMargin: rootMargin, thresholds: thresholds)
    }
    public func rootMargin(_ sides: [Float]) -> Self {
        Self(root: root, rootMargin: sides, thresholds: thresholds)
    }
    public func rootMarginAll(_ points: Float) -> Self { rootMargin(Array(repeating: points, count: 4)) }
    public func threshold(_ value: Float) -> Self { thresholds([value]) }
    public func thresholds(_ values: [Float]) -> Self {
        Self(root: root, rootMargin: rootMargin, thresholds: values)
    }
}

/// Geometry at a threshold crossing. All rectangles use [x, y, width, height] in window points.
public struct IntersectionEntry: Sendable, Equatable {
    public let isIntersecting: Bool
    public let intersectionRatio: Float
    public let intersectionRect: [Float]
    public let targetRect: [Float]
    public let rootRect: [Float]

    internal func bucket(_ thresholds: [Float]) -> Int {
        isIntersecting ? thresholds.prefix { $0 <= intersectionRatio }.count : 0
    }
}

internal final class IntersectionObserver<State> {
    let spec: IntersectionSpec
    let handler: (inout State, IntersectionEntry, inout Tx) -> Void
    init(_ spec: IntersectionSpec, _ handler: @escaping (inout State, IntersectionEntry, inout Tx) -> Void) {
        self.spec = spec
        self.handler = handler
    }
}

enum VisibleGeometry {
    /// Half the area that could fit inside both the viewport and its enclosing clip.
    static func onScreen(_ rect: [Float], view: (Float, Float), clip: MotionRect? = nil) -> Bool {
        guard rect.count == 4, rect[2] > 0, rect[3] > 0, view.0 > 0, view.1 > 0 else { return false }
        let bounds = clip ?? .fromXYWH(0, 0, view.0, view.1)
        let w = min(rect[0] + rect[2], view.0, bounds.right) - max(rect[0], 0, bounds.left)
        let h = min(rect[1] + rect[3], view.1, bounds.bottom) - max(rect[1], 0, bounds.top)
        guard w > 0 && h > 0 else { return false }
        let need = 0.5 * min(rect[2], view.0, bounds.width) * min(rect[3], view.1, bounds.height)
        return w * h >= need
    }

    static func intersection(target: MotionRect, root: MotionRect?, clip: MotionRect?,
                             margin: [Float], opaque: Bool) -> IntersectionEntry {
        func empty(_ bounds: MotionRect = .zero) -> IntersectionEntry {
            IntersectionEntry(isIntersecting: false, intersectionRatio: 0, intersectionRect: [0, 0, 0, 0],
                              targetRect: target.xywh, rootRect: bounds.xywh)
        }
        guard let root, root.width > 0, root.height > 0 else { return empty() }
        let bounds = MotionRect(left: root.left - margin[3], top: root.top - margin[0],
                                right: root.right + margin[1], bottom: root.bottom + margin[2])
        guard bounds.width > 0, bounds.height > 0 else { return empty() }
        guard opaque, target.left.isFinite, target.top.isFinite, target.right.isFinite, target.bottom.isFinite,
              target.right >= target.left, target.bottom >= target.top else { return empty(bounds) }
        if let clip, clip.left.isNaN || clip.top.isNaN || clip.right.isNaN || clip.bottom.isNaN {
            return empty(bounds)
        }
        let clipped = clip.map { intersectRects(bounds, $0) } ?? bounds
        guard clipped.width > 0, clipped.height > 0 else { return empty(bounds) }
        let x = max(target.left, clipped.left), y = max(target.top, clipped.top)
        let w = min(target.right, clipped.right) - x, h = min(target.bottom, clipped.bottom) - y
        // An empty axis is a point, including when it lies exactly on the clip edge.
        guard (target.width == 0 ? w >= 0 : w > 0),
              (target.height == 0 ? h >= 0 : h > 0) else { return empty(bounds) }
        let area = Double(target.width) * Double(target.height)
        let ratio: Float = area == 0 ? 1 : min(1, Float((Double(w) * Double(h)) / area))
        return IntersectionEntry(isIntersecting: true, intersectionRatio: ratio,
                                 intersectionRect: [x, y, w, h], targetRect: target.xywh, rootRect: bounds.xywh)
    }
}

extension Runtime {
    /// Clip only by ancestors strictly between a target and its named root.
    /// The root's own clip must allow a positive margin to prefetch offscreen content.
    internal func intersectionRoot(_ selector: String, parent: Int?, offset: Vec2) -> (MotionRect?, MotionRect?) {
        var cursor = parent
        var clip: MotionRect?
        while let index = cursor {
            let node = flatNodes[index]
            let drawn = drawnRectByPath[node.path]?.translated(offset)
            if selectsElementSelector(selector, path: node.path, key: node.key) { return (drawn, clip) }
            if let drawn, node.el.layout.clipOverflow || !node.el.layout.scrollAxes.isEmpty
                || node.el.clipRadius != nil || node.el.clipCorners != nil || node.el.clipFade != nil {
                clip = node.el.childClipAxes.intersect(clip, drawn)
            }
            cursor = node.parentIndex
        }
        return (nil, nil)
    }
}

extension El {
    /// Reports when half the element, or half of what its clipped viewport can show, becomes visible or leaves.
    public func onVisible(_ handler: @escaping (inout State, Bool, inout Tx) -> Void,
                          file: StaticString = #fileID, line: UInt = #line, column: UInt = #column) -> Self {
        var copy = self
        copy.handlers.registerSite(.visible, file, line, column)
        copy.handlers.onVisible = handler
        return copy
    }

    /// Reports crossings of the configured area thresholds in either direction.
    /// Zero-sized lines and points report a ratio of one while inside the root.
    public func onIntersection(_ spec: IntersectionSpec = .init(),
                               _ handler: @escaping (inout State, IntersectionEntry, inout Tx) -> Void,
                               file: StaticString = #fileID, line: UInt = #line, column: UInt = #column) -> Self {
        var copy = self
        copy.handlers.registerSite(.intersection, file, line, column)
        copy.handlers.onIntersection = IntersectionObserver(spec, handler)
        return copy
    }

    public func onIntersectionAny(_ spec: IntersectionSpec = .init(),
                                  _ handler: @escaping (IntersectionEntry, inout Tx) -> Void) -> Self {
        onIntersection(spec) { _, entry, tx in handler(entry, &tx) }
    }
}
