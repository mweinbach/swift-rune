/// Geometry shared by UIKit keyboard notifications and the layout guide
/// used when a view is attached to a window with an existing keyboard.
public enum IOSKeyboardGeometry {
    public struct KeyboardNotification: Sendable, Equatable {
        public let beginInset: Float
        public let endInset: Float
        public let duration: Float
        public let curve: KeyboardCurve
    }

    public static func sanitizeAnimationDuration(_ seconds: Double) -> Float {
        let value = Float(seconds)
        return value.isFinite && value > 0 ? min(5, value) : 0
    }

    public static func notification(view: SIMD4<Float>, begin: SIMD4<Float>?, end: SIMD4<Float>?,
                                    duration: Double?, rawCurve: Int?, hiding: Bool) -> KeyboardNotification {
        KeyboardNotification(
            beginInset: begin.map { keyboardInset(view: view, keyboard: $0) } ?? 0,
            endInset: hiding ? 0 : (end.map { keyboardInset(view: view, keyboard: $0) } ?? 0),
            duration: sanitizeAnimationDuration(duration ?? 0), curve: .fromUIKitRaw(rawCurve ?? 7))
    }

    /// Both rectangles are in the view's coordinates, as (x, y, width, height).
    /// A floating keyboard excludes the area below its top only when it
    /// intersects the actual window, including horizontally in split view.
    public static func keyboardInset(view: SIMD4<Float>, keyboard: SIMD4<Float>) -> Float {
        for i in 0..<4 where !view[i].isFinite || !keyboard[i].isFinite { return 0 }
        guard view.z > 0, view.w > 0, keyboard.z > 0, keyboard.w > 0 else { return 0 }
        let bottom = view.y + view.w
        let top = max(view.y, keyboard.y)
        guard min(view.x + view.z, keyboard.x + keyboard.z) > max(view.x, keyboard.x),
              min(bottom, keyboard.y + keyboard.w) > top else { return 0 }
        return IOSInsets.sanitizeKeyboardInset(min(bottom - top, view.w))
    }

    public static func objcTypeIsCGRect(_ type: String) -> Bool {
        switch type {
        case "{CGRect={CGPoint=dd}{CGSize=dd}}", "{CGRect={CGPoint=ff}{CGSize=ff}}",
             "{?={?=dd}{?=dd}}", "{?={?=ff}{?=ff}}": return true
        default: return false
        }
    }

    /// UIKit parks an inactive layout guide in the bottom safe area.
    static func guideInset(view: SIMD4<Float>, guide: SIMD4<Float>, bottomSafeArea: Float) -> Float {
        let overlap = keyboardInset(view: view, keyboard: guide)
        return overlap > IOSInsets.sanitizeInset(bottomSafeArea) ? overlap : 0
    }
}
