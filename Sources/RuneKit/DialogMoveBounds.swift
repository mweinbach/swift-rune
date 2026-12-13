import Rune

/// Valid translations away from the centered, untransformed panel rect.
/// Oversized panels may pan horizontally to reach both edges. A tall panel
/// stays pinned to its top edge so the title and close button remain usable.
struct DialogMoveBounds: Equatable {
    var horizontal: ClosedRange<Float>
    var vertical: ClosedRange<Float>

    func clamp(_ point: Vec2) -> Vec2 {
        Vec2((point.x.isFinite ? point.x : 0).clamped(to: horizontal),
             (point.y.isFinite ? point.y : 0).clamped(to: vertical))
    }

    init?(layer: [Float]?, panel: [Float]?, margin: Float) {
        guard let layer, let panel, layer.count == 4, panel.count == 4,
              layer.allSatisfy(\.isFinite), panel.allSatisfy(\.isFinite) else { return nil }
        let margin = margin.isFinite ? max(0, margin) : 16
        let width = max(0, layer[2]), height = max(0, layer[3])
        let panelWidth = max(0, panel[2]), panelHeight = max(0, panel[3])
        let left = layer[0] + margin - panel[0]
        let right = layer[0] + width - margin - (panel[0] + panelWidth)
        let top = layer[1] + margin - panel[1]
        let bottom = layer[1] + height - margin - (panel[1] + panelHeight)
        horizontal = 0...0
        if left.isFinite, right.isFinite, left <= right {
            horizontal = left...right
        } else if panelWidth > width {
            let minPan = layer[0] + width - (panel[0] + panelWidth)
            let maxPan = layer[0] - panel[0]
            if minPan.isFinite, maxPan.isFinite, minPan <= maxPan {
                horizontal = minPan...maxPan
            }
        }
        if top.isFinite, bottom.isFinite, top <= bottom {
            vertical = top...bottom
        } else {
            let pin = max(0, layer[1] - panel[1])
            vertical = pin.isFinite ? pin...pin : 0...0
        }
    }

    /// A resize callback can accept a different size than the one requested.
    /// Intersect that accepted size with the layer's available inner space.
    init?(layer: [Float]?, size: Vec2, margin: Float) {
        guard let layer, layer.count == 4, size.x.isFinite, size.y.isFinite else { return nil }
        let margin = margin.isFinite ? max(0, margin) : 16
        let width = max(0, layer[2]), height = max(0, layer[3])
        let w = min(max(0, size.x), max(0, width - 2 * margin))
        let h = min(max(0, size.y), max(0, height - 2 * margin))
        self.init(layer: layer, panel: [layer[0] + (width - w) / 2, layer[1] + (height - h) / 2, w, h],
                  margin: margin)
    }
}
