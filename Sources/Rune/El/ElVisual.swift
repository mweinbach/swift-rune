// el/visual.rs and el/visuals/slot.rs
import RuneMotion

/// The common fill, uniform radius and opacity stay inline. Less common
/// box paint shares one pointer, independent of the larger ElColdData.
struct ElVisual {
    var fill: Color = .transparent
    private var radius: Float = 0
    var opacity: Float = 1

    private final class Box {
        var border: Color = .transparent
        var width: Float = 0
        var hover: Color?
        var press: Color?
        var corners: Corners = .all(0)

        func copy() -> Box {
            let other = Box()
            other.border = border
            other.width = width
            other.hover = hover
            other.press = press
            other.corners = corners
            return other
        }
    }

    private var box: Box?
    var boxIdentity: ObjectIdentifier? { box.map(ObjectIdentifier.init) }

    private mutating func writable() -> Box {
        if box == nil {
            box = Box()
        } else if !isKnownUniquelyReferenced(&box) {
            box = box?.copy()
        }
        return box!
    }

    var corners: Corners {
        get { radius.isNaN ? box!.corners : .all(radius) }
        set {
            let first = newValue.topLeft
            if !first.isNaN && first.bitPattern == newValue.topRight.bitPattern &&
                first.bitPattern == newValue.bottomRight.bitPattern && first.bitPattern == newValue.bottomLeft.bitPattern {
                radius = first
            } else {
                // Preserve every authored bit, including negative continuous
                // corners, signed zero and a non-finite input.
                radius = .nan
                writable().corners = newValue
            }
        }
    }

    var borderWidth: Float {
        get { box?.width ?? 0 }
        set {
            if borderWidth.bitPattern != newValue.bitPattern { writable().width = newValue }
        }
    }
    var borderColor: Color {
        get { box?.border ?? .transparent }
        set {
            if borderColor != newValue { writable().border = newValue }
        }
    }
    var hover: Color? {
        get { box?.hover }
        set {
            if hover != newValue { writable().hover = newValue }
        }
    }
    var press: Color? {
        get { box?.press }
        set {
            if press != newValue { writable().press = newValue }
        }
    }
}
