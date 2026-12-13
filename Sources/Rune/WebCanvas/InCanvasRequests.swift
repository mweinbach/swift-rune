import RuneMotion

extension InCanvasManager {
    private func frame(_ request: WindowFrameRequest, for id: Int, _ slot: InCanvas.Slot) {
        var rect = slot.outer
        if let size = request.size {
            let dim = InCanvas.clampContentSize(Vec2(size.0, size.1), minimum: slot.minimum,
                                                maximum: slot.maximum, aspect: slot.aspect)
            rect = slot.metrics.anchored(rect, content: dim, anchor: slot.anchor)
        }
        if request.center {
            let p = InCanvas.centerOrigin(rect.size, canvas: size)
            rect = .fromXYWH(p.x, p.y, rect.width, rect.height)
        } else if let p = request.origin {
            rect = .fromXYWH(p.0, p.1 - slot.metrics.titleHeight, rect.width, rect.height)
        }
        setFrame(rect, for: id)
        if request.notifies { slot.child?.landed() }
        if let edge = request.resizeDrag { beginInteraction(id, region: .resize(edge)) }
    }

    private func place(_ request: PlaceRequest, for id: Int, _ slot: InCanvas.Slot) {
        let client = request.size ?? slot.content.size
        let p = request.position ?? Vec2(slot.outer.x, slot.outer.y)
        let rect = request.placement.map { placement in
            OverlayGeometry.localRectWithPointer(at: .init(size: client), placement: placement, area: size,
                                                  pointer: lastPointer.map { ($0.x, $0.y) })
        } ?? [p.x, p.y, client.x, client.y]
        let content = InCanvas.clampContentSize(Vec2(rect[2], rect[3]), minimum: slot.minimum,
                                               maximum: slot.maximum, aspect: slot.aspect)
        let dim = slot.metrics.outerSize(for: content)
        setFrame(.fromXYWH(rect[0], rect[1], dim.x, dim.y), for: id)
    }

    func apply(_ command: InCanvas.Command, to id: Int, result: inout DrainResult) {
        guard let slot = slots[id], !slot.isOverlay else { return }
        let outer = slot.outer
        switch command {
        case .handle(.open): show(id, focus: true)
        case .handle(.show): show(id, focus: false)
        case .handle(.hide), .handle(.minimize): hide(id)
        case .handle(.close), .userClose:
            let requested: Bool
            if case .userClose = command { requested = true } else { requested = false }
            if close(id, requested: requested) { result.removed.append(id) }
        case .handle(.focus), .extended(.activate):
            if slot.visible { raise(id); setFocus(id) }
        case .handle(.setPosition(let x, let y)):
            setFrame(.fromXYWH(Float(x) / scale, Float(y) / scale, outer.width, outer.height), for: id)
        case .extended(.setLogicalPosition(let x, let y)):
            setFrame(.fromXYWH(Float(x), Float(y), outer.width, outer.height), for: id)
        case .handle(.setAlwaysOnTop(let top)):
            slot.band = top ? .alwaysOnTopWindow : .normalWindow
            raise(id)
        case .handle(.resize(let w, let h, _)):
            frame(.init(size: (w, h)), for: id, slot)
        case .handle(.setFrame(let request)):
            frame(request, for: id, slot)
        case .handle(.setOuterFrame(let x, let y, let w, let h)):
            let content = InCanvas.clampContentSize(Vec2(w, h - slot.metrics.titleHeight), minimum: slot.minimum,
                                                    maximum: slot.maximum, aspect: slot.aspect)
            let dim = slot.metrics.outerSize(for: content)
            setFrame(.fromXYWH(Float(x), Float(y), dim.x, dim.y), for: id)
        case .handle(.center): frame(.init(center: true), for: id, slot)
        case .handle(.zoom), .extended(.setFullScreen(true)):
            frame(.init(size: (size.x, size.y - slot.metrics.titleHeight), center: true), for: id, slot)
        case .handle(.setClickThrough(let value)): slot.clickThrough = value
        case .handle(.setTransparent(let value)):
            slot.transparent = value
            dirty = true
        case .handle(.setTitle(let value)): slot.child?.title(value)
        case .extended(.setResizeAnchor(let anchor)): slot.anchor = anchor
        case .extended(.setSizeLimits(let limits)):
            slot.minimum = Vec2(limits.min.0, limits.min.1)
            slot.maximum = limits.max.map { Vec2($0.0, $0.1) }
        case .extended(.setAspectRatio(let width, let height)): slot.aspect = Vec2(width, height)
        case .extended(.clearAspectRatio): slot.aspect = nil
        case .extended(.setColorScheme(let scheme)): slot.child?.colorScheme(scheme)
        case .extended(.setSystemChrome(let chrome)): slot.child?.systemChrome(chrome)
        case .extended(.placeDisplay(_, let placement)): place(.init(placement: placement), for: id, slot)
        case .place(let request): place(request, for: id, slot)
        case .drag: beginInteraction(id, region: .titleBar)
        case .handle(.setTaskbar), .handle(.flash), .handle(.requestAttention), .handle(.opacity), .handle(.bindOpacity),
             .extended(.setExcludeFromCapture), .extended(.setWindowBackdrop), .extended(.setFullScreen(false)):
            break
        }
    }
}
