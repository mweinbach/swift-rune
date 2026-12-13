// Resolved node layers, media and box paint from snapshot/{node,layers}.rs.
import Foundation
import RuneMotion

internal struct SnapshotNode {
    var owner: Int
    var key: String?
    var shape: RoundedBox
    var scale: Vec2
    var strokeScale: Float
    var ink: SnapshotInk
    var textColor: Color
    var clip: RoundedBox?
    var context: FramePaintRecorder.Context
}

extension Runtime {
    @inline(never)
    internal func snapshotOpenNode(
        _ recorder: FramePaintRecorder, el: borrowing El<State>, node: borrowing FlatNode, pose: Presented,
        exiting: Bool, rect: MotionRect, scale: Vec2, devRect: SIMD4<Float>, devRadii: SIMD4<Float>,
        rotation: Float, turn: Turn?, ownTurn: Bool, opacity: Float, localAlpha: Float, isolate: Bool,
        visible: Bool, flatFocusWithin: Bool, hover: Float, textColor: Color,
        softClip: Bool, continuous: Bool, blur: Float, hasShadows: Bool
    ) -> SnapshotNode {
        let parent = recorder.context(pose.parent)
        let brightness = paintBrightness(nid: pose.id, el: el, parent: parent.brightness,
                                        flatFocusWithin: flatFocusWithin, hoverFrac: { hover })
        let matrix = InheritedColorMatrix.resolve(el.colorMatrix, parent: parent.matrix,
                                                  smartInvert: invertColors() ? el._cold?.ignoresInvertColors : nil)
        let ink = SnapshotInk(opacity: localAlpha, brightness: brightness, srgb: srgbBlend, matrix: matrix)
        var context = FramePaintRecorder.Context(parent: pose.parent, brightness: brightness, matrix: matrix)
        let inv = 1 / max(pixelScale, 0.0001)
        let corners = SIMD4(abs(devRadii.x), abs(devRadii.y), abs(devRadii.z), abs(devRadii.w)) * inv
        let shape = RoundedBox(rect: devRect * inv, radii: corners)
        let key = node.key
        if ownTurn {
            let pivot = Vec2(rect.x + rect.width * el.origin.x, rect.y + rect.height * el.origin.y)
            if let turn = el.resolvedTurn(rotate: rotation,
                                          rotateX: presentedRotateX(el, path: node.path, presented: pose),
                                          rotateY: presentedRotateY(el, path: node.path, presented: pose),
                                          pivot: pivot, pixelsPerPoint: 1) {
                if turn.isAffine {
                    let transform = PaintCommand.pushTransform([turn.a, turn.b, turn.c, turn.d, turn.tx, turn.ty])
                    recorder.push(transform)
                    context.replay.append(transform)
                } else if visible {
                    recorder.warn("perspective_transform", key)
                }
            }
        }
        var clip: RoundedBox?
        if el.layout.clipOverflow || el.clipRadius != nil || el.clipCorners != nil || el.clipFade != nil {
            var scoped = shape
            if el.childClipAxes != .both {
                let window = MotionRect.fromXYWH(0, 0, viewport.x, viewport.y)
                let bounds = turn?.inverseBounds(window) ?? window
                if el.childClipAxes == .x {
                    scoped.rect.y = bounds.top
                    scoped.rect.w = bounds.height
                } else {
                    scoped.rect.x = bounds.left
                    scoped.rect.z = bounds.width
                }
                scoped.radii = .zero
            } else if let custom = el.clipCorners {
                scoped = RoundedBox(rect: shape.rect, radii: SIMD4(custom.topLeft, custom.topRight,
                    custom.bottomRight, custom.bottomLeft) * scale.x)
            } else if let radius = el.clipRadius, el.corners.maxMagnitude <= 0.001 {
                scoped = RoundedBox(rect: shape.rect, radii: SIMD4(repeating: radius * scale.x))
            }
            if scoped.radii != .zero {
                let rounded = PaintCommand.pushClip(scoped)
                recorder.push(rounded)
                context.replay.append(rounded)
            } else {
                clip = scoped
            }
        }
        if visible {
            // The scroll viewport owns its ramp, even when only its
            // children draw pixels in the faded area.
            if softClip || node.ownScrollFade != nil || el.clipFade.map({ $0 != .zero }) == true {
                recorder.warn("soft_clip", key)
            }
            if continuous && corners != .zero { recorder.warn("continuous_corners", key) }
            if el.backdropBlur > 0 { recorder.warn("backdrop_blur", key) }
            if el.runtimeExtra(RenderExtrasKey.effectSpec) != nil { recorder.warn("effect", key) }
            if el._cold?.cutoutCircles?.isEmpty == false { recorder.warn("cutout", key) }
            if el.mask != nil { recorder.warn("mask_linear", key) }
            if !reducedMotion, el.motionBlur != nil || el.liveBindings.contains(where: {
                $0.target == .motionBlur || $0.target == .motionBlurAffine
            }) { recorder.warn("motion_blur", key) }
            if blur > 0 { recorder.warn("layer_blur", key) }
            if el.isDissolve { recorder.warn("dissolve", key) }
            if el.blendMode != .normal { recorder.warn("blend_mode", key) }
            if el.elementShader != nil { recorder.warn("shader", key) }
            if el.attachedSystemMaterial != nil, opacity * el.elPaintAlpha > 0.001 {
                recorder.warn("system_material", key)
                if shape.rect.z > 0 && shape.rect.w > 0 { recorder.materialFallbacks.insert(pose.id.rawValue) }
            }
            if hasShadows { recorder.warn("shadow", key) }
            if el.slant != 0 { recorder.warn("slant", key) }
            if isolate && opacity < 0.9999 { recorder.push(.pushOpacityGroup(max(0, opacity))) }
        }
        let owner = recorder.owner(node.path, exiting: exiting)
        let strokeScale = node.screenScale.strokeScale(scale)
        return SnapshotNode(owner: owner, key: key, shape: shape, scale: scale,
                            strokeScale: strokeScale, ink: ink, textColor: textColor, clip: clip, context: context)
    }

    @inline(never)
    internal func snapshotBox(
        _ recorder: FramePaintRecorder, el: borrowing El<State>, node: borrowing FlatNode,
        box: SnapshotNode, interaction: InteractionPaint.Box, fill: Color, border: Color,
        exiting: Bool, focused: Bool, forceFocusRings: Bool, defaultRing: Outline,
        hasShapes: Bool
    ) {
        let shape = box.shape
        let key = box.key
        let area = shape.rect.z > 0 && shape.rect.w > 0
        if area {
            let gradient = el.gradient != nil || el.runtimeExtra(RenderExtrasKey.linearGradient) != nil
                || el.runtimeExtra(RenderExtrasKey.radialGradient) != nil
            if gradient && interaction.gradientKeep > 0.0005 { recorder.warn("gradient", key) }
            if el.surfacePayload != nil { recorder.warn("surface", key) }
            if el._cold?.nativeView != nil { recorder.warn("native_surface", key) }
            let paint = interaction.overlay.map { blendColorOver(bottom: fill, top: $0, srgb: srgbBlend) } ?? fill
            recorder.fill(owner: box.owner, key: key, role: "surface", shape: shape, color: box.ink(paint))
            if el.runtimeExtra(RenderExtrasKey.borderGradient) != nil { recorder.warn("border_gradient", key) }
            let color = box.ink(border)
            if color.a > 0.0005 {
                let factor = box.strokeScale / max(0.0001, pixelScale)
                func width(_ value: Float) -> Float { value > 0 ? snapBorderWidthPx(value, scale: pixelScale) * factor : 0 }
                let widths: SIMD4<Float>
                if let sides = el.borderSides {
                    widths = SIMD4(width(sides.top), width(sides.right), width(sides.bottom), width(sides.left))
                } else { widths = SIMD4(repeating: width(el.borderWidth)) }
                if widths != .zero {
                    let dash = el.dashedBorder.map { Vec2($0.dash * box.strokeScale, $0.gap * box.strokeScale) }
                    recorder.append(.border(PaintBorder(elementIndex: box.owner, shape: shape, widths: widths,
                                                        color: color, dash: dash)))
                }
            }
        }
        let ring: Outline? = !exiting && !node.effectiveInert && !el.noFocusRing && !hasActiveTextLinks(el)
            ? nodeFocusRing(el, at: node.index, path: node.path, focused: focused, forced: forceFocusRings,
                            fallback: defaultRing) : nil
        if let outline = ring ?? el.elOutline, outline.width > 0 && outline.color.a > 0 {
            var outlineBox = shape
            if ring != nil, let radius = el._cold?.focusRingRadius {
                outlineBox = RoundedBox(rect: shape.rect, radii: SIMD4(repeating: radius * box.strokeScale))
            }
            recorder.append(.outline(PaintOutline(elementIndex: box.owner, shape: outlineBox,
                width: outline.width * box.strokeScale, offset: outline.offset * box.strokeScale,
                color: box.ink(outline.color))))
        }
        if hasShapes { recorder.warn("shape", key) }
        if el.terminalGridPayload != nil { recorder.warn("grid", key) }
        if el._cold?.positionedTextPayload != nil { recorder.warn("positioned_text", key) }
    }

    @inline(never)
    internal func snapshotMedia(
        _ recorder: FramePaintRecorder, el: borrowing El<State>, node: borrowing FlatNode,
        box: SnapshotNode, devRect: SIMD4<Float>, exactEdges: SIMD4<Float>, snapWeight: Float
    ) {
        if let (icon, _) = el.iconPayload {
            let depth = recorder.depth
            let color = box.textColor
            let isColor = textSystem.iconKind(icon) == .color && !el.isIconOneColor
            let tint = box.ink.media(isColor ? nil : color, recorder: recorder, key: box.key)
            let opacity = min(1, max(0, color.a * box.ink.opacity))
            if isColor && opacity < 0.9999 { recorder.push(.pushOpacityGroup(opacity)) }
            let exactSide = max(0, min(exactEdges.z - exactEdges.x, exactEdges.w - exactEdges.y))
            let side = exactSide + (min(devRect.z, devRect.w) - exactSide) * snapWeight
            let x = devRect.x + (devRect.z - side) * 0.5
            let y = devRect.y + (devRect.w - side) * 0.5
            let rect = SIMD4(x, y, side, side) / pixelScale
            if node.mirroredInRtl { recorder.push(.pushTransform([-1, 0, 0, 1, 2 * rect.x + rect.z, 0])) }
            // GPU geometry mirrors the icon before rotating. The snapshot's
            // outer transform mirrors after rotation, reversing its sign.
            let turn = scene.get(node.nodeId, Props.ICON_TURN) ?? el.iconRotation
            let rotation = node.mirroredInRtl && turn != 0 ? -turn : turn
            recorder.icon(icon, owner: box.owner, rect: rect, tint: tint, rotation: rotation)
            recorder.pop(to: depth)
        }
        let image: (width: UInt32, height: UInt32, rgba: [UInt8])
        if let atlas = el.imagePayload {
            image = (UInt32(clamping: atlas.width), UInt32(clamping: atlas.height), atlas.texels)
        } else if let pixel = el.pixelsPayload, let source = pixel.toRGBA() {
            image = source
        } else { return }
        var rect = devRect
        var crop = SIMD4<Float>(0, 0, 1, 1)
        if el._cold?.pixelsWrap != nil {
            recorder.warn("pixels_wrap", box.key)
        } else {
            let exact = SIMD2(max(0, exactEdges.z - exactEdges.x), max(0, exactEdges.w - exactEdges.y))
            let fit = ImagePlacement.fitInExact(el.pixelsFitMode, place: el.surfacePlace, rect: devRect,
                exactSize: exact, size: (image.width, image.height), snapWeight: snapWeight)
            guard fit.uvWindow.z > fit.uvWindow.x, fit.uvWindow.w > fit.uvWindow.y else { return }
            rect = fit.rect
            crop = fit.uvWindow
        }
        guard rect.z > 0 && rect.w > 0 else { return }
        let tint = box.ink.media(el._cold?.pixelsTint, recorder: recorder, key: box.key)
        let depth = recorder.depth
        if tint == nil && box.ink.opacity < 0.9999 { recorder.push(.pushOpacityGroup(box.ink.opacity)) }
        recorder.append(.image(PaintImage(elementIndex: box.owner, rect: rect / pixelScale,
                                          sizePx: SIMD2(image.width, image.height), rgba8: image.rgba, crop: crop, tint: tint)))
        recorder.pop(to: depth)
    }
}
