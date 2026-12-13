// Portable layout policy for X11 child windows and Wayland subsurfaces.
enum LinuxNativeViewBackend: Equatable { case x11, wayland }

struct LinuxNativeAttachment: Equatable {
    enum Transition: Equatable { case create, reuse, reparent, replace }
    private(set) var backend: LinuxNativeViewBackend?
    private(set) var parent: UInt?
    var mapped = false
    var children = false

    mutating func attach(_ next: LinuxNativeViewBackend, to host: UInt) -> Transition {
        if parent == host && backend == next { return .reuse }
        let transition: Transition
        if backend == nil { transition = .create }
        else if backend == .x11 && next == .x11 { transition = .reparent }
        else { transition = .replace }
        if transition != .reparent { children = false }
        mapped = false
        backend = next
        parent = host
        return transition
    }

    mutating func detach(from host: UInt) -> Bool {
        guard parent == host else { return false }
        self = Self()
        return true
    }
}

struct X11NativeViewShape: OptionSet, Sendable {
    let rawValue: UInt8
    static let bounding = Self(rawValue: 1)
    static let input = Self(rawValue: 2)

    init(rawValue: UInt8) { self.rawValue = rawValue }
    init(major: Int32, minor: Int32) {
        if major > 1 || major == 1 && minor >= 1 { self = [.bounding, .input] }
        else if major == 1 { self = .bounding }
        else { self = [] }
    }
}

struct LinuxNativeViewPlan: Equatable {
    typealias Rect = NativePhysicalRect
    var clip, inner: Rect
    var clipShape, containerShape: [Rect]?
    let hitEnabled: Bool

    /// Physical clip window and clip-local child. A missing SHAPE extension
    /// permits square corners, but cannot safely expose a covered child.
    static func x11(_ draw: NativeViewDraw, shape: X11NativeViewShape) -> Self? {
        let full = Rect(draw.rect)
        let clip = draw.clip.map(Rect.init) ?? full
        let inner = Rect(full.x - clip.x, full.y - clip.y, full.width, full.height)
        guard !clip.isEmpty, !inner.isEmpty,
              !draw.inert || shape.contains(.input) else { return nil }
        let exposed = subtract(draw.occluders, from: clip)
        if let exposed, exposed.isEmpty || !shape.contains(.bounding) { return nil }
        let mask = shape.contains(.bounding)
            ? bands(width: full.width, height: full.height, radius: draw.radius) : nil
        return Self(clip: clip, inner: inner, clipShape: exposed,
                    containerShape: mask, hitEnabled: !draw.inert)
    }

    /// Core Wayland cannot clip or punch holes in a foreign buffer.
    /// More than half a physical pixel of clipping hides the role until
    /// the slot becomes fully visible again.
    static func wayland(_ draw: NativeViewDraw, scale: Float) -> Self? {
        let r = draw.rect
        guard finite(r), r.z > 0, r.w > 0 else { return nil }
        if let c = draw.clip {
            guard finite(c), c.x <= r.x + 0.5, c.y <= r.y + 0.5,
                  c.x + c.z >= r.x + r.z - 0.5, c.y + c.w >= r.y + r.w - 0.5 else { return nil }
        }
        for item in draw.occluders {
            guard item.rect.count >= 4 else { continue }
            let c = SIMD4(item.rect[0], item.rect[1], item.rect[2], item.rect[3])
            if finite(c) && c.z > 0 && c.w > 0 && c.x + c.z > r.x && c.y + c.w > r.y &&
                c.x < r.x + r.z && c.y < r.y + r.w { return nil }
        }
        let p = draw.points(scale).rect
        func px(_ value: Double) -> Int32 {
            let f = Float(value)
            return f.isFinite ? Int32(max(-1_000_000, min(1_000_000, f)).rounded()) : 0
        }
        let bounds = Rect(px(p.x), px(p.y), px(p.z), px(p.w))
        guard !bounds.isEmpty else { return nil }
        return Self(clip: bounds, inner: Rect(0, 0, bounds.width, bounds.height), hitEnabled: !draw.inert)
    }

    private static func finite(_ v: SIMD4<Float>) -> Bool {
        v.x.isFinite && v.y.isFinite && v.z.isFinite && v.w.isFinite
    }

    /// Merge rows with equal insets into bands. The X11 wire format uses
    /// UInt16 extents, so extra rows beyond that extent are never needed.
    static func bands(width: Int32, height: Int32, radius: Float) -> [Rect]? {
        let w = min(65_535, width), h = min(65_535, height)
        guard w > 0, h > 0, radius.isFinite, radius > 0 else { return nil }
        let r = Double(min(radius, Float(min(w, h)) / 2))
        let rows = min(Int32(r.rounded(.up)), h / 2)
        guard rows > 0 else { return nil }
        var result = [Rect]()
        func inset(_ row: Int32) -> Int32 {
            let dy = r - (Double(row) + 0.5)
            guard dy > 0 else { return 0 }
            return min(w / 2, Int32(r - max(0, r * r - dy * dy).squareRoot()))
        }
        func append(_ y: Int32, _ inset: Int32, _ height: Int32) {
            let width = w - 2 * inset
            guard height > 0, width > 0 else { return }
            if let last = result.last, last.x == inset, last.width == width,
               last.y + last.height == y {
                result[result.count - 1] = Rect(inset, last.y, width, height + last.height)
            } else {
                result.append(Rect(inset, y, width, height))
            }
        }
        for i in 0..<rows { append(i, inset(i), 1) }
        append(rows, 0, h - 2 * rows)
        for i in 0..<rows { append(h - rows + i, inset(rows - i - 1), 1) }
        return result.isEmpty ? nil : result
    }

    /// nil means no holes. An empty array means nothing can safely be shown.
    static func subtract(_ occluders: [Occluder], from clip: Rect) -> [Rect]? {
        var visible: [Rect]?
        for item in occluders {
            guard item.rect.count >= 4 else { continue }
            let hole = Rect(SIMD4(item.rect[0], item.rect[1], item.rect[2], item.rect[3]))
            guard !hole.isEmpty else { continue }
            let x = hole.x - clip.x, y = hole.y - clip.y
            guard x < clip.width, y < clip.height, x + hole.width > 0, y + hole.height > 0 else { continue }
            var remainder = [Rect]()
            for v in visible ?? [Rect(0, 0, clip.width, clip.height)] {
                let x0 = max(x, v.x), y0 = max(y, v.y)
                let x1 = min(x + hole.width, v.x + v.width), y1 = min(y + hole.height, v.y + v.height)
                if x0 >= x1 || y0 >= y1 {
                    remainder.append(v)
                } else {
                    if y0 > v.y { remainder.append(Rect(v.x, v.y, v.width, y0 - v.y)) }
                    if y1 < v.y + v.height { remainder.append(Rect(v.x, y1, v.width, v.y + v.height - y1)) }
                    if x0 > v.x { remainder.append(Rect(v.x, y0, x0 - v.x, y1 - y0)) }
                    if x1 < v.x + v.width { remainder.append(Rect(x1, y0, v.x + v.width - x1, y1 - y0)) }
                }
                guard remainder.count <= 1_024 else { return [] }
            }
            guard !remainder.isEmpty else { return [] }
            visible = remainder
        }
        return visible
    }
}
