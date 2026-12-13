// rune/src/el/visuals/lottie.rs

/// Fit a controlled animation inside the canvas. Revision changes invalidate
/// paint without rebuilding the view. Use a11yHidden() for decoration.
public func lottie<State>(_ control: LottieControl) -> El<State> {
    lottieFit(control, .contain)
}

public func lottieFit<State>(_ control: LottieControl, _ fit: VectorFit) -> El<State> {
    var result: El<State> = canvasWithLive(control.rev) { size, _, spare in
        var shape = spare
        control.sampleIntoIn(size, fit: fit, &shape)
        return shape
    }
    if let name = control.animation.name { result = result.label(name) }
    return result
}

public func lottieStatic<State>(_ animation: LottieAnimation, _ timeSecs: Double, _ fit: VectorFit) -> El<State> {
    var result: El<State> = canvasWith { size, _ in animation.sampleShapeIn(size, timeSecs, fit: fit) }
    if let name = animation.name { result = result.label(name) }
    return result
}
