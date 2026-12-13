import Foundation
import RuneMotion

/// Process-local identity of a platform view slot, independent of the element
/// path currently displaying it. A placement snapshot never owns the slot.
public struct NativeViewId: Sendable, Hashable, RawRepresentable {
    public let rawValue: UInt64
    public init(rawValue: UInt64) { self.rawValue = rawValue }
    public func get() -> UInt64 { rawValue }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var nextValue: UInt64 = 1

    fileprivate static func next() -> NativeViewId {
        lock.withLock {
            let current = nextValue
            nextValue &+= 1
            if nextValue == 0 { nextValue = 1 }
            return NativeViewId(rawValue: current)
        }
    }
}

@MainActor
protocol NativeViewBacking: AnyObject {
    var handle: UnsafeMutableRawPointer? { get }
    var inWindow: Bool { get }
    var hasSubviews: Bool { get }
}

/// Owns a container for application-supplied native children. Keep this object
/// in application state so the embedded view survives element remounts.
/// Linux creates the container on first placement in a live window. Check
/// `isBacked` before borrowing it, and reacquire handles after changing windows.
/// Unsupported platforms still lay out the element and report its placement.
public final class NativeView: Hashable, @unchecked Sendable {
    public let id: NativeViewId = .next()
    private let lock = NSLock()
    private weak var events: NativeFocusInbox?
    private var occupied = false
    private var declaredOccupied = false
    private var canEnterViaTab = true
    private var attached = false
    private var backed = false
    @MainActor internal var backing: (any NativeViewBacking)?

    #if os(WASI) && RUNE_BROWSER_TEXT
    internal private(set) var webHandle: UInt32 = 0

    deinit {
        if webHandle != 0 { _ = Self.webOperation(.release, id) }
    }
    #endif

    public init() {
        #if os(WASI) && RUNE_BROWSER_TEXT
        webHandle = Self.webOperation(.create, id)
        #elseif os(macOS) || os(iOS) || os(Windows)
        if Thread.isMainThread { MainActor.assumeIsolated { _ = ensureBacking() } }
        #endif
    }

    public static var isSupported: Bool {
        #if os(macOS) || os(iOS) || os(Windows) || os(Linux) || (os(WASI) && RUNE_BROWSER_TEXT)
        true
        #else
        false
        #endif
    }

    public static func == (lhs: NativeView, rhs: NativeView) -> Bool { lhs === rhs }
    public func hash(into hasher: inout Hasher) { hasher.combine(id) }

    /// Whether the application may currently install native subviews.
    #if os(WASI) && RUNE_BROWSER_TEXT
    public var isBacked: Bool { webHandle != 0 }
    public var inWindow: Bool { Self.webOperation(.status, id) & 1 != 0 }
    public var hasSubviews: Bool { isOccupied || Self.webOperation(.status, id) & 2 != 0 }
    #else
    public var isBacked: Bool { lock.withLock { backed } }
    public var inWindow: Bool { lock.withLock { attached } }
    public var hasSubviews: Bool { lock.withLock { declaredOccupied || occupied } }
    #endif

    /// Declare content rendered directly into the container. Clearing this
    /// flag leaves any detected children in `hasSubviews`. On Wayland,
    /// declare occupancy explicitly because child buffers cannot be queried.
    /// A Wayland subsurface cannot take programmatic Tab focus.
    public func setOccupied(_ occupied: Bool) { lock.withLock { declaredOccupied = occupied } }
    public var isOccupied: Bool { lock.withLock { declaredOccupied } }
    internal var takesTabFocus: Bool { lock.withLock { canEnterViaTab } && hasSubviews }

    #if os(Linux)
    @MainActor func updateLinuxPlacement(backed: Bool, wayland: Bool, children: Bool) {
        lock.withLock {
            self.backed = backed
            attached = backed
            occupied = children
            canEnterViaTab = !wayland
        }
    }
    #endif

    /// The borrowed container handle (NSView, UIView, HWND, XID encoded
    /// as a pointer value, or Wayland wl_surface), on the main
    /// thread. The caller must keep this slot alive while using the handle.
    @MainActor public func windowHandle() -> UnsafeMutableRawPointer? {
        #if os(WASI) && RUNE_BROWSER_TEXT
        // A web raw-window handle identifies an element and cannot be dereferenced.
        UnsafeMutableRawPointer(bitPattern: UInt(webHandle))
        #else
        ensureBacking()?.handle
        #endif
    }

    /// Return keyboard traversal to Rune after a hosted child consumes its
    /// last forward or first backward Tab stop.
    public func tabbedOut(backward: Bool = false) {
        sendFocus(.tabbedOut(view: id, dir: NativeFocusDirection(backward: backward)))
    }

    @MainActor @discardableResult
    internal func ensureBacking() -> (any NativeViewBacking)? {
        if backing == nil {
            #if os(macOS)
            backing = MacNativeViewBacking(self)
            #elseif os(iOS)
            backing = IOSNativeViewBacking(self)
            #elseif os(Windows)
            backing = WindowsNativeViewBacking(self)
            #endif
        }
        if let backing {
            let ready = backing.handle != nil
            lock.withLock { backed = ready }
            updatePlacement(attached: backing.inWindow, occupied: backing.hasSubviews)
        }
        return backing
    }

    internal func updatePlacement(attached: Bool, occupied: Bool) {
        lock.withLock {
            self.attached = attached
            self.occupied = occupied
        }
    }

    internal func bind(_ inbox: NativeFocusInbox?) { lock.withLock { events = inbox } }
    internal func unbind(_ inbox: NativeFocusInbox) {
        lock.withLock { if events === inbox { events = nil } }
    }

    internal func sendFocus(_ event: NativeFocusEvent) {
        let inbox = lock.withLock { events }
        inbox?.push(event)
    }
}

private final class WeakNativeView: @unchecked Sendable {
    weak var value: NativeView?
    init(_ value: NativeView) { self.value = value }
}

struct NativeViewStamp: Equatable, Sendable {
    var id: NodeId
    var viewId: NativeViewId
    var rect: SIMD4<Float>
    var clip: SIMD4<Float>?
    var radius: Float
    var continuous: Bool
    var opacity: Float
    var inert: Bool
    var ignoresInvertColors: Bool
    var occluders: [Occluder]
}

/// Visible placement of a hosted view in device pixels. Both rectangles use
/// x, y, width and height. The clip is absent when the whole view is visible.
public struct NativeViewDraw: Equatable, Sendable {
    public var id: NodeId
    public let viewId: NativeViewId
    public var rect: SIMD4<Float>
    public var clip: SIMD4<Float>?
    public var radius: Float
    public var continuous: Bool
    public var opacity: Float
    public var inert: Bool
    public var ignoresInvertColors: Bool
    /// Surfaces above this slot in paint order, in device pixels.
    public var occluders: [Occluder]
    private let slot: WeakNativeView

    internal init(id: NodeId, view: NativeView, rect: SIMD4<Float>, clip: SIMD4<Float>? = nil,
                  radius: Float = 0, continuous: Bool = false, opacity: Float = 1, inert: Bool = false,
                  ignoresInvertColors: Bool = true, occluders: [Occluder] = []) {
        self.id = id
        viewId = view.id
        self.rect = rect
        self.clip = clip
        self.radius = radius
        self.continuous = continuous
        self.opacity = opacity
        self.inert = inert
        self.ignoresInvertColors = ignoresInvertColors
        self.occluders = occluders
        slot = WeakNativeView(view)
    }

    public static func == (lhs: Self, rhs: Self) -> Bool { lhs.stamp() == rhs.stamp() }

    public func points(_ scale: Float) -> (rect: SIMD4<Double>, clip: SIMD4<Double>?, radius: Double) {
        let s = Double(scale.isFinite ? max(1e-3, scale) : 1e-3)
        return (SIMD4<Double>(rect) / s, clip.map { SIMD4<Double>($0) / s }, Double(radius) / s)
    }

    internal var view: NativeView? { slot.value }
    internal func stamp() -> NativeViewStamp {
        NativeViewStamp(id: id, viewId: viewId, rect: rect, clip: clip, radius: radius, continuous: continuous,
                        opacity: opacity, inert: inert, ignoresInvertColors: ignoresInvertColors, occluders: occluders)
    }

    /// Preserve each winner's paint order when one slot appears more than once.
    static func lastIndices(_ draws: [Self]) -> [Int] {
        guard draws.count > 1 else { return Array(draws.indices) }
        var seen = Set<NativeViewId>()
        return draws.indices.reversed().filter { seen.insert(draws[$0].viewId).inserted }.reversed()
    }
}

struct NativeViewAppliedState: Equatable {
    var viewId: NativeViewId
    var clipFrame: SIMD4<Double>
    var innerFrame: SIMD4<Double>
    var radius: Double
    var continuous: Bool
    var alpha: Double
    var hitEnabled: Bool
    var ignoresInvertColors: Bool
    var mask: NativeViewMask

    init(_ draw: NativeViewDraw, scale: Float) {
        let p = draw.points(scale)
        viewId = draw.viewId
        let clip = p.clip ?? p.rect
        clipFrame = SIMD4(clip.x, clip.y, max(0, clip.z), max(0, clip.w))
        innerFrame = SIMD4(p.rect.x - clip.x, p.rect.y - clip.y, max(0, p.rect.z), max(0, p.rect.w))
        radius = p.radius
        continuous = draw.continuous
        alpha = Double(min(1, max(0, draw.opacity)))
        ignoresInvertColors = draw.ignoresInvertColors
        mask = NativeViewMask(frame: clipFrame, occluders: draw.occluders, scale: scale)
        hitEnabled = !draw.inert && mask.plan != .fullyOccluded
    }
}

extension El {
    /// Place a native child view above Rune's rendered content. The element
    /// retains its own fill, border, clipping, opacity and accessibility role.
    public func nativeView(_ view: NativeView) -> Self {
        var copy = self
        copy.ensureCold().nativeView = view
        if copy.role == .group { copy = copy.explicitGroupRole() }
        return copy
    }
}
