import Rune

func reservedBlameHeight(_ rows: Int) -> Float {
    rows <= 0 ? 0 : 0.5 + Float(rows) * 11.5 + Float(rows - 1)
}

func requiredStagesHeight(_ rows: Int) -> Float {
    // Header and footer, vertical padding, time axis, seven rows, and blame slots.
    let waterfall: Float = 10.5 + 1 + 7 * 10 + 6
    return 52.5 + 1.5 + waterfall + (rows > 0 ? 1 + reservedBlameHeight(rows) : 0) + 1
}

public extension PerfPanel {
    /// Render the effective layout. Density changes caused by a short or narrow
    /// viewport leave the saved dock preference untouched.
    func view<State>(_ cx: Cx<State>, onAction: @escaping (inout State, PerfAction, inout Tx) -> Void) -> El<State> {
        guard let view = context(cx, onAction: onAction) else {
            return el().key("perf-panel-hidden").size(0, 0)
        }
        switch view.layout {
        case .bottomTape: return view.bottomTape()
        case .rightTape: return view.rightTape()
        case .bottomFull: return view.bottomFull()
        case .rightFull: return view.rightFull()
        }
    }
}

extension PanelView {
    func bottomFull() -> Element {
        let width = max(240, viewport.x - 16)
        let height = bottomFullHeight(availableHeight)
        let inner = max(80, height - 60.5)
        let histogram = min(104, max(72, inner - 1.5))
        let spark = min(54, max(36, inner - 51.5))
        let reserve = bottomDockWidth + 2
        let stages = width >= 540, memory = width >= 720
        let frameWidth: Float, stageWidth: Float, memoryWidth: Float
        if memory {
            let available = max(240, width - 1)
            stageWidth = min(420, max(220, (available * 0.32).rounded(.down)))
            memoryWidth = min(360, max(210, (available * 0.28).rounded(.down)))
            frameWidth = max(200, available - stageWidth - memoryWidth)
        } else if stages {
            let available = max(200, width - 0.5)
            stageWidth = min(max(210, available - 160), min(320, max(264, (available * 0.48).rounded(.down))))
            memoryWidth = 0
            frameWidth = max(160, available - stageWidth)
        } else {
            (stageWidth, memoryWidth, frameWidth) = (0, 0, width)
        }
        let frame = frameSection("bf", width: frameWidth, plot: histogram, reserve: stages ? 0 : reserve)
        let first = col().key("bf-c1").grow().shrink().minW(0).hFull().child(frame)
        var deck = row().key("perf-bottom-full").wFull().hFull().itemsStretch().child(first)
        if stages {
            let metrics = stageSection("bf", width: stageWidth, bodyHeight: inner, reserve: memory ? 0 : reserve,
                                       maxSpans: 1)
            let second = col().key("bf-c2").w(stageWidth).shrink(0).hFull().child(metrics)
            deck = deck.child(vRule("bf-div-1")).child(second)
        }
        if memory {
            let metrics = memorySection("bf", width: memoryWidth, height: spark, reserve: reserve)
            let third = col().key("bf-c3").w(memoryWidth).shrink(0).hFull().child(metrics)
            deck = deck.child(vRule("bf-div-2")).child(third)
        }
        return card("perf-bottom-card").wFull().h(height).child(deck).child(bottomControls(top: 5.5))
    }

    func rightFull() -> Element {
        let width = rightFullWidth(viewport.x)
        let inner = max(198, viewport.y - 10)
        let reserve = max(0, rightFullDockWidth - 1)
        // Allocate a stable number of blame slots by viewport. Changing which
        // spans are currently hot must not shift the waterfall or the next column.
        let one = requiredStagesHeight(1), three = requiredStagesHeight(3)
        let stages = inner >= 124.5 + one
        let memory = stages && inner >= 132 + 1 + one + 144
        let showThree = memory ? inner >= 132 + 1 + three + 144 + 60 : inner >= 124.5 + three
        let maxSpans = showThree ? 3 : 1
        let stageHeight = requiredStagesHeight(maxSpans)
        let frameLimit = min(180, max(124, inner - stageHeight - 0.5))
        let frameHeight: Float = memory ? 132 : (stages ? min(frameLimit, max(124, (inner * 0.42).rounded(.down))) : inner)
        let histogram = min(104, max(52, frameHeight - 60.5))
        let availableStages = memory ? stageHeight : max(stageHeight, inner - frameHeight - 0.5)
        let spark = min(96, max(40, inner - frameHeight - stageHeight - 107))
        let frame = frameSection("rf", width: width, plot: histogram, reserve: reserve)
        var first = col().key("rf-s1").wFull().shrink(0).child(frame)
        first = stages ? first.h(frameHeight) : first.grow().minH(0)
        var stack = col().key("perf-right-full").wFull().hFull().child(first)
        if stages {
            let metrics = stageSection("rf", width: width, bodyHeight: max(103, availableStages - 52.5),
                                       reserve: 0, maxSpans: maxSpans)
            var second = col().key("rf-s2").wFull().shrink(0).child(metrics)
            second = memory ? second.h(stageHeight) : second.grow().minH(0)
            stack = stack.child(hRule("rf-div-1")).child(second)
        }
        if memory {
            let metrics = memorySection("rf", width: width, height: spark, reserve: 0)
            let third = col().key("rf-s3").wFull().grow().minH(144).child(metrics)
            stack = stack.child(hRule("rf-div-2")).child(third)
        }
        return card("perf-right-card").w(width).hFull().child(stack).child(rightControls())
    }
}
