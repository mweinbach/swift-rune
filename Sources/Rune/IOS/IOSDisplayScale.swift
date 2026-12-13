/// Resolves backing scale in scene order. A detached view may have a preset
/// content scale even though UIKit has not supplied its display traits yet.
public struct IOSDisplayScaleInputs: Equatable, Sendable {
    public var windowSceneScreen: Float?
    public var windowScreen: Float?
    public var traitDisplay: Float?
    public var currentContent: Float?

    public init(windowSceneScreen: Float? = nil, windowScreen: Float? = nil,
                traitDisplay: Float? = nil, currentContent: Float? = nil) {
        self.windowSceneScreen = windowSceneScreen
        self.windowScreen = windowScreen
        self.traitDisplay = traitDisplay
        self.currentContent = currentContent
    }

    public func resolved() -> Float {
        for case let display? in [windowSceneScreen, windowScreen, traitDisplay, currentContent]
            where display.isFinite && display > 0 {
            return IOSInsets.sanitizeScale(display)
        }
        return 1
    }

    public static func scaleDiffers(current: Float, target: Float) -> Bool {
        !current.isFinite || current <= 0 || abs(current - target) > 0.0001
    }

    public static func shouldNotifyScaleChange(viewOrLayerUpdated: Bool,
                                                previousTraitScale: Float?,
                                                attachedSurfaceScale: Float?,
                                                resolved: Float) -> Bool {
        if viewOrLayerUpdated { return true }
        if let previousTraitScale, previousTraitScale.isFinite, previousTraitScale > 0,
           scaleDiffers(current: IOSInsets.sanitizeScale(previousTraitScale), target: resolved) {
            return true
        }
        return attachedSurfaceScale.map { scaleDiffers(current: $0, target: resolved) } ?? false
    }
}

extension IOSHostSurface {
    var attachedScale: Float? {
        if case .attached(_, let scale) = self { return scale }
        return nil
    }
}
