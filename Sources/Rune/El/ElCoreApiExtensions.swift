import Foundation
import RuneMotion

// =============================================================================
// Wave 1A Core El Constructors, Modifiers & Cold-Data Accessors
// =============================================================================

// MARK: - Free Element Constructors (`crates/rune/src/el.rs`)

/// A horizontal rule painted at half the thickness of its 1-point layout box (`rune::hairline`).
public func hairline<State>(_ color: Color) -> El<State> {
    El<State>(direction: .row).h(1.0).bg(color).hairline()
}

/// Selectable page overlay (`rune::positioned_text`). Explicitly styled
/// entries retain Swift's glyph drawing behavior.
public func positionedText<State>(_ text: PositionedText) -> El<State> {
    var node = El<State>(direction: .row)
    node.role = .text
    node.ensureCold().positionedTextPayload = text
    if text.page != nil { return node.selectable() }
    return node.cursor(.text)
}

/// Vector canvas built lazily from laid-out `(size, scale)` (`rune::canvas_with`).
public func canvasWith<State>(_ build: @escaping (Vec2, Float) -> Shape) -> El<State> {
    var node = El<State>(direction: .row).shapeWith(build)
    node.role = .image
    return node
}

// MARK: - El Cold-Data Internal/Public Accessors & Core Modifiers

extension El {
    // MARK: Identity & Key Inspection

    /// Returns this element's authored key, if set (`El::key_ref`).
    public func keyRef() -> String? {
        keyId
    }

    /// Constrains an anchored popup's flip/clamping within `boundaryKey` (`El::anchored_in`).
    public func anchoredIn(_ boundaryKey: String) -> Self {
        var copy = self
        if var existing = copy.anchor {
            existing.boundaryKey = boundaryKey
            copy.anchor = existing
        }
        return copy
    }

    // MARK: Virtual Lists & Items

    /// Lazily materialized variable-height virtual item source (`El::virtual_items`).
    public func virtualItems(_ source: AnyVirtualItems<State>) -> Self {
        if source.window != nil {
            precondition(children.isEmpty && virtualEstimate == nil && virtualRowsSource == nil,
                         "virtualItems builds its own children and cannot be combined with virtual rows")
        }
        var copy = self
        copy.ensureCold().virtualItemsSource = source
        return copy
    }

    /// Typed convenience overload for `virtualItems(_:)` (`El::virtual_items`).
    public func virtualItems<Source: VirtualItems>(_ source: Source) -> Self where Source.State == State {
        virtualItems(AnyVirtualItems(source))
    }

    /// Configures virtual-list overscan and preload edge margins in viewports (`El::virtual_overscan`).
    public func virtualOverscan(_ overscan: Float, _ edge: Float = 0) -> Self {
        guard let clamped = VirtualListState.clampVirtualOverscan(overscan, edge) else { return self }
        var copy = self
        copy.ensureCold().virtualOverscan = clamped
        return copy
    }

    /// Marks this virtual-rows container as append-only so existing keys stay stable (`El::virtual_rows_append_only`).
    public func virtualRowsAppendOnly(_ enabled: Bool = true) -> Self {
        var copy = self
        copy.ensureCold().virtualRowsAppendOnly = enabled
        return copy
    }

    /// Identifies the selected virtual row key even while unrealized (`El::virtual_selected_row`).
    public func virtualSelectedRow(_ key: String?) -> Self {
        var copy = self
        copy.ensureCold().virtualSelectedRow = .some(key)
        return copy
    }

    // MARK: Visuals, Pixel Snap, Icons, Cutouts & Effects

    /// Halve the thin axis around its midpoint at paint time (`El::hairline`).
    public func hairline(_ enabled: Bool = true) -> Self {
        var copy = self
        copy.ensureCold().isHairline = enabled
        return copy
    }

    /// Set a circular alpha cutout, replacing any holes previously added with
    /// the centre and radius APIs. The centre is relative to the element.
    public func cutoutCircle(_ center: Vec2, inner: Float, outer: Float) -> Self {
        var copy = self
        let start = max(0, inner)
        copy.ensureCold().cutoutCircles = [(center: center, inner: start, outer: max(start, outer))]
        return copy
    }

    /// Append finite holes. Their alpha masks intersect, while hit testing
    /// continues to use the original bounds of the element.
    public func cutoutCircles(_ circles: [(center: Vec2, inner: Float, outer: Float)]) -> Self {
        var copy = self
        for (center, inner, outer) in circles where center.x.isFinite && center.y.isFinite && inner.isFinite && outer.isFinite {
            let start = max(0, inner)
            let cold = copy.ensureCold()
            if cold.cutoutCircles == nil { cold.cutoutCircles = [] }
            cold.cutoutCircles?.append((center: center, inner: start, outer: max(start, outer)))
        }
        return copy
    }

    /// Multiplies an icon's stroke widths by `scale` (`El::icon_stroke_scale`).
    public func iconStrokeScale(_ scale: Float) -> Self {
        guard scale.isFinite, scale > 0 else { return self }
        var copy = self
        copy.ensureCold().iconStrokeScale = scale
        return copy
    }

    /// Declares whether a custom GPU effect shader folds the element's opacity itself (`El::effect_applies_opacity`).
    public func effectAppliesOpacity(_ on: Bool = true) -> Self {
        var copy = self
        if copy.runtimeExtra(RenderExtrasKey.effectSpec) == nil {
            copy.runtimeExtras[RenderExtrasKey.effectSpec] = RenderEffectSpec()
        }
        copy.ensureCold().effectAppliesOpacity = on
        return copy
    }

    /// Attaches a lazy `(size, scale) -> Shape` builder to this element (`El::shape_with`).
    public func shapeWith(_ build: @escaping (Vec2, Float) -> Shape) -> Self {
        var copy = self
        copy.ensureCold().shapeBuilder = ShapeBuilder { size, scale, _ in build(size, scale) }
        return copy
    }

    /// Native system material with per-element `MaterialParams` overrides (`El::system_material_with`).
    public func systemMaterialWith(
        _ material: SystemMaterial,
        _ params: MaterialParams,
        blending: MaterialBlendingMode = .behindWindow
    ) -> Self {
        var copy = systemMaterial(material, blending: blending)
        copy.ensureCold().systemMaterialParams = params
        return copy
    }

    // MARK: Images, Pixels & Web Images

    /// Tints this element's `pixels` image as an alpha mask in `color` (`El::pixels_tint`).
    public func pixelsTint(_ color: Color) -> Self {
        var copy = self
        copy.ensureCold().pixelsTint = color
        return copy
    }

    /// Sampling filter (`.linear` or `.nearest`) for scaled pixel/surface/web images (`El::image_filter`).
    public func imageFilter(_ filter: ImageFilter) -> Self {
        var copy = self
        copy.ensureCold().imageFilter = filter
        return copy
    }

    /// Places `pixels` at `rect` (`[x, y, w, h]`) and fills the rest via `wrap` (`El::pixels_wrap`).
    public func pixelsWrap(_ pixels: Pixels, rect: [Float], _ wrap: PixelsWrap) -> Self {
        var copy = self
        copy.pixelsPayload = pixels
        copy.pixelsFitMode = nil
        copy.ensureCold().pixelsWrap = (rect.count == 4 ? rect : [0, 0, 0, 0], wrap)
        copy.ensureCold().webImageUrl = nil
        return copy
    }

    /// Tiles `pixels` across the element at `tile` (`[w, h]`) points per repeat (`El::pixels_tile`).
    public func pixelsTile(_ pixels: Pixels, tile: [Float]) -> Self {
        let w = tile.count >= 1 ? tile[0] : 0
        let h = tile.count >= 2 ? tile[1] : 0
        return pixelsWrap(pixels, rect: [0, 0, w, h], .repeat)
    }

    /// Displays a browser-hosted DOM image URL on WebAssembly targets (`El::web_image`).
    public func webImage(_ url: String, fit: SurfaceFit? = nil) -> Self {
        var copy = self
        copy.role = .image
        copy.pixelsPayload = nil
        copy.pixelsFitMode = fit
        copy.ensureCold().pixelsWrap = nil
        copy.ensureCold().webImageUrl = url
        return copy
    }

    /// Opts this image element in to a context menu (Copy Image, Save Image As, Copy Address) (`El::image_menu`).
    public func imageMenu(_ menu: ImageMenu) -> Self {
        var copy = self
        copy.ensureCold().imageMenu = menu
        return copy
    }

    // MARK: Text, Spans, Line Fills, Inline Boxes & Pills

    /// Adds a full-width background/accent bar spanning a byte range of lines (`El::line_fill`).
    public func lineFill(_ fill: LineFill) -> Self {
        lineFills([fill])
    }

    /// Adds multiple `LineFill` bands (`El::line_fills`).
    public func lineFills(_ fills: [LineFill]) -> Self {
        guard !isSecure, fills.contains(where: { $0.isVisible }) else { return self }
        var copy = self
        var list = copy._cold?.lineFills ?? []
        list.append(contentsOf: fills.lazy.filter { $0.isVisible })
        copy.ensureCold().lineFills = list
        return copy
    }

    /// Visual outsets participate in text culling independently from glyph effects.
    internal var lineFillOutsetPt: Float {
        _cold?.lineFills?.reduce(0) { max($0, $1.outsetX, $1.outsetY) } ?? 0
    }

    internal var textPaintBleedPt: Float {
        var bleed = max(lineFillOutsetPt, textEffectBleedPt)
        if let boxes = _cold?.spanBoxes {
            for (_, box) in boxes where box.isPainted {
                bleed = max(bleed, box.padLeft, box.padRight, box.padTop, box.padBottom)
            }
        }
        return bleed
    }

    /// Draws an inline styled background/border box around UTF-8 byte range `range` (`El::span_box`).
    public func spanBox(_ range: Range<Int>, _ style: SpanBox) -> Self {
        spanBoxes([(range, style)])
    }

    /// Batch overload for `spanBox` (`El::span_boxes`).
    public func spanBoxes(_ items: [(Range<Int>, SpanBox)]) -> Self {
        let valid = items.filter { $0.0.lowerBound < $0.0.upperBound }
        guard !valid.isEmpty else { return self }
        var copy = self
        var list = copy._cold?.spanBoxes ?? []
        list.append(contentsOf: valid.map { (range: $0.0, style: $0.1) })
        copy.ensureCold().spanBoxes = list
        return copy
    }

    /// Adds an overline decoration across UTF-8 byte range `range` (`El::overline`).
    public func overline(_ range: Range<Int>, _ color: Color? = nil) -> Self {
        overlines([(range, color)])
    }

    /// Batch overload for `overline` (`El::overlines`).
    public func overlines(_ items: [(Range<Int>, Color?)]) -> Self {
        textDecorations(items.map { range, color in
            let line = TextDecoration.overline(range)
            return color.map { line.color($0) } ?? line
        })
    }

    /// Two strokes through the specified UTF-8 range. Omit the color to use the text ink.
    public func doubleStrike(_ range: Range<Int>, _ color: Color? = nil) -> Self {
        doubleStrikes([(range, color)])
    }

    public func doubleStrikes(_ items: [(Range<Int>, Color?)]) -> Self {
        textDecorations(items.map { range, color in
            let line = TextDecoration.strikethrough(range).double()
            return color.map { line.color($0) } ?? line
        })
    }

    /// A pair of underlines under the same UTF-8 range, in the ink color by default.
    public func doubleUnderline(_ range: Range<Int>, _ color: Color? = nil) -> Self {
        doubleUnderlines([(range, color)])
    }

    public func doubleUnderlines(_ items: [(Range<Int>, Color?)]) -> Self {
        textDecorations(items.map { range, color in
            let line = TextDecoration.underline(range).double()
            return color.map { line.color($0) } ?? line
        })
    }

    /// Embeds a child `El` inline at UTF-8 byte `at` using `slot` dimensions (`El::inline`).
    public func inline(at byteOffset: Int, slot: InlineBox, child: El<State>) -> Self {
        guard !hasEditAccess, slot.width.isFinite, slot.height.isFinite else { return self }
        var copy = self
        var list = copy._cold?.inlineBoxes ?? []
        if plainText != nil || richSpans != nil || liveText != nil {
            // A live string may already differ from the authored placeholder
            // when inline(at:) runs. Anchors always use the placeholder.
            let source = _cold?.liveTextLayout?.placeholder ?? authoredTextForNoWrap
            guard InlineIconLayout.isUTF8Boundary(byteOffset, in: source) else { return self }
            var indices = inlineChildIndices
            let sized = child.size(slot.width, slot.height)
            if indices.count == copy.children.count && indices.count == list.count {
                // Keep accessibility and focus order in text order, including repeated offsets.
                let i = list.firstIndex { $0.offset > byteOffset } ?? list.count
                copy.children.insert(sized, at: i)
                list.insert((byteOffset, slot, sized), at: i)
                indices.append(indices.count)
            } else {
                indices.append(copy.children.count)
                copy.children.append(sized)
                list.append((byteOffset, slot, sized))
            }
            copy.ensureCold().runtimeExtras["inlineAnchors"] = indices
        } else {
            // Non-text containers can carry unmounted descriptors through handler lifting.
            list.append((offset: max(0, byteOffset), slot: slot, child: child))
        }
        copy.ensureCold().inlineBoxes = list
        return copy
    }

    internal var inlineChildIndices: [Int] {
        _cold?.runtimeExtras["inlineAnchors"] as? [Int] ?? []
    }

    /// Renders a pill chip backed by a raster `Pixels` thumbnail (`El::pill_with_image`).
    public func pillWithImage(_ byteRange: Range<Int>, _ style: PillStyle, _ image: Pixels) -> Self {
        let chip = PillChip(byteRange, style: style, pillPixels: image)
        return pills([chip])
    }

    /// Replaces UTF-8 byte range `range` visually with an `InlineImage` while keeping copied text intact (`El::inline_image`).
    public func inlineImage(_ range: Range<Int>, _ image: InlineImage) -> Self {
        let chip = PillChip(range, style: .default, inlineImage: image, label: image.label)
        return pills([chip])
    }

    /// Provides a raster `Pixels` lookup by pill id for inline pills inside a text field (`El::pill_image`).
    public func pillImage(_ lookup: @escaping (String) -> Pixels?) -> Self {
        var copy = self
        copy.ensureCold().pillImageLookup = lookup
        return copy
    }

    /// Provides an `InlineImage` lookup by pill id for inline pills inside a text field (`El::pill_inline_image`).
    public func pillInlineImage(_ lookup: @escaping (String) -> InlineImage?) -> Self {
        var copy = self
        copy.ensureCold().pillInlineImageLookup = lookup
        return copy
    }

    /// Customizes the plain-text string copied for a pill by pill id (`El::pill_copy_text`).
    public func pillCopyText(_ lookup: @escaping (String) -> String?) -> Self {
        var copy = self
        copy.ensureCold().pillCopyTextLookup = lookup
        return copy
    }

    /// Replaces the text content of a text element reused as a template, clearing stale byte-offset
    /// metadata (isolates, inline boxes, inline anchors, pills, highlights, links, rings, line fills,
    /// span boxes, overlines, and rich spans) (`El::set_content`, `2d480018f`).
    public func setContent(_ content: String) -> Self { setContent(TextStr.native(content)) }

    public func setContent(_ content: SharedText) -> Self { setContent(.fromShared(content)) }

    @_disfavoredOverload
    public func setContent(_ content: TextStr) -> Self {
        guard !hasEditAccess, textContent != nil || richSpans != nil else { return self }
        var copy = self
        copy.textContent = content
        return copy.clearingAuthoredTextRanges(redacting: false)
    }

    /// Strip byte-indexed annotations before layout. Secure display keeps
    /// ordinary rich runs as its text source, and only a revealed label may
    /// retain a strike or highlight. Never modify the authored memo tree.
    internal func clearingAuthoredTextRanges(redacting: Bool, revealedInput: Bool = false) -> Self {
        var copy = self
        let revealedLabel = redacting && !hasEditLens && isRevealed
        if redacting {
            copy.isSecure = true
            copy.dropLineWidgetChildren()
            if copy.hasAuthoredHandlers {
                copy.handlers.onLink = nil
                copy.handlers.onLinkSecondary = nil
            }
            if !textLinks.isEmpty, !hasEditLens, role == .text { copy.focusable = false }
            copy.runtimeExtras[Self.selectableExtraKey] = false
            copy.liveText = nil
        }
        var style = textStyle
        if redacting {
            style.textIndent = 0
            style.hangingIndent = .none
        }
        style.paragraphBlocks = []
        style.noWrapRanges = []
        style.spanStyles = redacting && revealedInput && hasEditLens
            ? style.spanStyles.compactMap { $0.forTextInput() }
            : []
        style.inlineBoxSpacers = []
        style.spanBoxSpacers = []
        style.lineLayouts = []
        copy.textStyle = style
        if let cold = copy._cold {
            let cleared = cold.clone()
            if !redacting { cleared.richSpans = nil }
            cleared.advanceInRun = nil
            if !revealedLabel { cleared.textHighlights = nil }
            cleared.textLinks = nil
            cleared.spanBoxes = nil
            cleared.lineFills = nil
            cleared.isolates = nil
            if cleared.inlineBoxes != nil {
                for index in inlineChildIndices.reversed() where copy.children.indices.contains(index) {
                    copy.children.remove(at: index)
                    if let trailing = cleared.trailingLastLine, trailing.childIndex > index {
                        cleared.trailingLastLine = TrailingLastLineSpec(gap: trailing.gap, childIndex: trailing.childIndex - 1)
                    }
                }
                cleared.runtimeExtras.removeValue(forKey: EditDisplayTransformKey.replacements)
                cleared.inlineBoxes = nil
            }
            if redacting {
                cleared.textIndent = 0
                cleared.liveTextLayout = nil
                if !hasEditLens { cleared.textCaseValue = nil }
                if let trailing = cleared.trailingLastLine, copy.children.indices.contains(trailing.childIndex) {
                    copy.children.remove(at: trailing.childIndex)
                }
                cleared.trailingLastLine = nil
            }
            cleared.spanRings = nil
            cleared.textDecorations = []
            cleared.runtimeExtras.removeValue(forKey: "pillChips")
            cleared.runtimeExtras.removeValue(forKey: "unmarkedPillText")
            cleared.runtimeExtras.removeValue(forKey: "inlineIcons")
            cleared.runtimeExtras.removeValue(forKey: "inlineAnchors")
            cleared.runtimeExtras.removeValue(forKey: "richSpanDefs")
            cleared.runtimeExtras.removeValue(forKey: "compactColorSpans")
            cleared.runtimeExtras.removeValue(forKey: "paragraphSpanProof")
            cleared.runtimeExtras.removeValue(forKey: "richSpansShared")
            cleared.runtimeExtras.removeValue(forKey: "textHelpRanges")
            cleared.runtimeExtras.removeValue(forKey: "resolvedPillInputPills")
            cleared.runtimeExtras.removeValue(forKey: "resolvedPillInputRanges")
            cleared.runtimeExtras.removeValue(forKey: "resolvedPillInputText")
            if !revealedLabel { cleared.runtimeExtras.removeValue(forKey: ShellElExtrasKey.strikes) }
            cleared.runtimeExtras.removeValue(forKey: El.uncopiedExtraKey)
            copy._cold = cleared
            copy.clearRangeProjection()
        }
        return copy
    }

    /// Indents the first line of wrapped text by `points` (`El::text_indent`).
    public func textIndent(_ points: Float) -> Self {
        var copy = self
        copy.setTextIndent(points)
        return copy
    }

    /// Mutating twin of `textIndent(_:)` (`El::set_text_indent`).
    @discardableResult
    public mutating func setTextIndent(_ points: Float) -> Self {
        textStyle.textIndent = points.isFinite ? points : 0
        ensureCold().textIndent = textStyle.textIndent
        return self
    }

    /// Vertically aligns text lines within a taller box (`El::align_y`).
    public func alignY(_ align: Align) -> Self {
        var copy = self
        copy.setAlignY(align)
        return copy
    }

    /// Mutating twin of `alignY(_:)` (`El::set_align_y`).
    @discardableResult
    public mutating func setAlignY(_ align: Align) -> Self {
        ensureCold().textAlignY = align
        return self
    }

    /// Keeps text on a single unwrapped line without shrinking (`El::nowrap`).
    public func nowrap() -> Self {
        var copy = self
        copy.setNowrap()
        return copy
    }

    /// Mutating twin of `nowrap()` (`El::set_nowrap`).
    @discardableResult
    public mutating func setNowrap() -> Self {
        textStyle.wrap = .noWrap
        return self
    }

    /// Sets multi-line or single-line elision mode to middle (`El::elide_middle`).
    public func elideMiddle() -> Self {
        elideMiddleWith(.default)
    }

    /// Change only the overflow cut, preserving wrapping and any line limit.
    public func elideMiddleWith(_ options: MiddleTruncate) -> Self {
        if hasEditLens { return self }
        var copy = self
        copy.textStyle.elide = .middle
        copy.textStyle.middleTruncate = options
        return copy
    }

    /// Sets multi-line or single-line elision mode to head (`El::elide_head`).
    public func elideHead() -> Self {
        if hasEditLens { return self }
        var copy = self
        copy.textStyle.elide = .head
        copy.textStyle.middleTruncate = nil
        return copy
    }

    /// Adds paint-only marks to existing labels, including styled runs.
    /// The closure receives UTF-8 source text. Neither protected content
    /// nor live, input or memoized subtrees are exposed to the closure.
    public func highlightTexts(_ makeHighlights: (String) -> [TextHighlight]) -> Self {
        func walk(_ node: inout El<State>) {
            guard !node.isSecure, node._cold?.memoInspection == nil else { return }
            if !node.hasEditLens, node.liveText == nil,
               let text = node.plainText ?? node._cold?.positionedTextPayload?.page?.text
                    ?? node.richSpans?.map(\.text).joined() {
                let bytes = text.utf8
                let count = bytes.count
                func boundary(_ offset: Int) -> Bool {
                    guard offset >= 0, offset <= count else { return false }
                    return offset == count || bytes[bytes.index(bytes.startIndex, offsetBy: offset)] & 0xC0 != 0x80
                }
                let extra = makeHighlights(text).filter { mark in
                    let range = mark.byteRange
                    return (mark.isCaret || !range.isEmpty) &&
                        boundary(range.lowerBound) && boundary(range.upperBound)
                }
                if !extra.isEmpty {
                    var all = node.textHighlights ?? []
                    all.append(contentsOf: extra)
                    node.textHighlights = all
                }
            }
            for i in node.children.indices { walk(&node.children[i]) }
        }
        var copy = self
        walk(&copy)
        return copy
    }

    /// Enables or disables drag text selection within this subtree (`El::selection_enabled`).
    public func selectionEnabled(_ on: Bool) -> Self {
        var copy = self
        copy.ensureCold().selectionEnabled = on
        return copy
    }

    /// Overrides the cursor shown over links inside this text element (`El::link_cursor`).
    public func linkCursor(_ cursor: Cursor) -> Self {
        var copy = self
        copy.ensureCold().linkCursor = cursor
        return copy
    }

    /// Controls whether secondary-clicking a link opens the built-in link context menu (`El::link_menu`).
    public func linkMenu(_ enabled: Bool) -> Self {
        var copy = self
        copy.ensureCold().linkMenuEnabled = enabled
        return copy
    }

    // MARK: Hover, Press, Scroll Anchor & Ride Bottom

    /// Background fill applied while hovered (`El::hover_fill`).
    public func hoverFill(_ color: Color) -> Self {
        var copy = self
        copy.ensureCold().hoverFill = color
        return copy
    }

    /// Background fill applied while pressed (`El::press_fill`).
    public func pressFill(_ color: Color) -> Self {
        var copy = self
        copy.ensureCold().pressFill = color
        return copy
    }

    /// Border color applied while hovered (`El::hover_border`).
    public func hoverBorder(_ color: Color) -> Self {
        var copy = self
        copy.ensureCold().hoverBorder = color
        return copy
    }

    /// Border color applied while pressed (`El::press_border`).
    public func pressBorder(_ color: Color) -> Self {
        var copy = self
        copy.ensureCold().pressBorder = color
        return copy
    }

    /// Re-checks hover when this element's bounds move under a stationary pointer (`El::hover_tracks_bounds`).
    public func hoverTracksBounds(_ enabled: Bool = true) -> Self {
        var copy = self
        copy.ensureCold().hoverTracksBounds = enabled
        return copy
    }

    /// Opts this hover group in to pointer-only hover tracking (excluding keyboard focus) (`El::hover_group_pointer`).
    public func hoverGroupPointer(_ enabled: Bool = true) -> Self {
        var copy = hoverGroup()
        copy.ensureCold().hoverGroupPointer = enabled
        return copy
    }

    /// Opts this element out of automatic scroll-anchor pinning (`El::no_scroll_anchor`).
    public func noScrollAnchor(_ enabled: Bool = true) -> Self {
        var copy = self
        copy.setNoScrollAnchor(enabled)
        return copy
    }

    /// Keeps this element riding the bottom of a growing container down to `minTop` (`El::ride_bottom`).
    public func rideBottom(_ minTop: Float) -> Self {
        var copy = self
        copy.ensureCold().rideBottomMinTop = minTop.isFinite ? minTop : 0
        return copy.frameMotion(.instant)
    }

    // MARK: Motion & Live Bindings

    /// Binds this element's rotation (radians) to a `Live<Float>` or `Binding<Float>` (`El::live_rotation`).
    public func liveRotation(_ binding: Binding<Float>) -> Self {
        var copy = bindLive(.rotation, binding)
        copy.ensureCold().liveRotationBinding = binding
        return copy
    }

    /// Convenience overload accepting a bare `Live<Float>` (`El::live_rotation`).
    public func liveRotation(_ live: Live<Float>) -> Self {
        liveRotation(Binding(live: live))
    }

    /// Binds this element's accessibility range value to a `Live<Float>` or `Binding<Float>` (`El::live_range_value`).
    public func liveRangeValue(_ binding: Binding<Float>) -> Self {
        var copy = self
        copy.ensureCold().liveRangeValueBinding = binding
        return copy
    }

    /// Convenience overload accepting a bare `Live<Float>` (`El::live_range_value`).
    public func liveRangeValue(_ live: Live<Float>) -> Self {
        liveRangeValue(Binding(live: live))
    }

    /// Visual translation offset applied while pressed (`El::press_offset`).
    public func pressOffset(_ x: Float, _ y: Float) -> Self {
        var copy = self
        let value = x.isFinite && y.isFinite && (x != 0 || y != 0) ? Vec2(x, y) : nil
        if value != nil || copy._cold != nil { copy.ensureCold().pressOffset = value }
        return copy
    }

    /// Caps the number of cycles played by `looping(...)` (`El::loop_times`).
    public func loopTimes(_ times: UInt32) -> Self {
        var copy = self
        copy.ensureCold().loopTimesCount = times
        return copy
    }

    /// Curve used when this element's frame rect changes (`El::frame_motion`).
    public func frameMotion(_ anim: Anim<Float>) -> Self {
        var copy = self
        copy.ensureCold().frameMotionAnim = anim
        return copy
    }

    /// Curve overload for `frameMotion` accepting a `Spring`.
    public func frameMotion(_ spring: Spring, delay: Float = 0) -> Self {
        frameMotion(Anim<Float>(curve: .spring(spring), delay: delay))
    }

    /// Enter/exit curves for `transition(...)` (`El::transition_motion`).
    public func transitionMotion(_ enter: Anim<Float>, _ exit: Anim<Float>) -> Self {
        var copy = self
        copy.ensureCold().transitionMotionAnims = (enter, exit)
        return copy
    }

    /// Spring overload for `transitionMotion`.
    public func transitionMotion(_ enter: Spring, _ exit: Spring) -> Self {
        transitionMotion(Anim<Float>(curve: .spring(enter)), Anim<Float>(curve: .spring(exit)))
    }

    /// Curve used for matched-geometry flights (`El::matched_motion`).
    public func matchedMotion(_ anim: Anim<Float>) -> Self {
        var copy = self
        copy.ensureCold().matchedMotionAnim = anim
        return copy
    }

    /// Spring overload for `matchedMotion`.
    public func matchedMotion(_ spring: Spring, delay: Float = 0) -> Self {
        matchedMotion(Anim<Float>(curve: .spring(spring), delay: delay))
    }

    /// Token-default hover motion (does not override an explicit `.hoverMotion(...)`) (`El::token_hover_motion`).
    public func tokenHoverMotion(_ enter: Anim<Float>, _ exit: Anim<Float>) -> Self {
        var copy = self
        if copy._cold?.hoverMotion == nil || copy._cold?.hoverMotionIsDefault == true {
            copy.ensureCold().hoverMotion = (enter, exit)
            copy.ensureCold().hoverMotionIsDefault = true
        }
        return copy
    }

    /// Returns the configured `(enter, exit)` hover motion curves, if any (`El::hover_motion_curves`).
    public func hoverMotionCurves() -> (enter: Anim<Float>, exit: Anim<Float>)? {
        _cold?.hoverMotion
    }

    /// Curves used for press down/up transitions (`El::press_motion`).
    public func pressMotion(_ down: Anim<Float>, _ up: Anim<Float>) -> Self {
        var copy = self
        copy.ensureCold().pressMotionAnims = (down, up)
        copy.ensureCold().pressMotionIsDefault = false
        return copy
    }

    /// Spring overload for `pressMotion`.
    public func pressMotion(_ down: Spring, _ up: Spring) -> Self {
        pressMotion(Anim<Float>(curve: .spring(down)), Anim<Float>(curve: .spring(up)))
    }

    /// Token-default press motion (`El::token_press_motion`).
    public func tokenPressMotion(_ down: Anim<Float>, _ up: Anim<Float>) -> Self {
        var copy = self
        if copy._cold?.pressMotionAnims == nil || copy._cold?.pressMotionIsDefault == true {
            copy.ensureCold().pressMotionAnims = (down, up)
            copy.ensureCold().pressMotionIsDefault = true
        }
        return copy
    }

    /// Returns the configured `(down, up)` press motion curves, if any (`El::press_motion_curves`).
    public func pressMotionCurves() -> (down: Anim<Float>, up: Anim<Float>)? {
        _cold?.pressMotionAnims
    }

    /// Associates a hover-group descendant with keyboard focus within `key` (`El::group_focus_within`).
    public func groupFocusWithin(_ key: String) -> Self {
        var copy = self
        copy.ensureCold().groupFocusKey = key
        return copy
    }

    /// Curves used for group opacity/color transitions (`El::group_motion`).
    public func groupMotion(_ enter: Anim<Float>, _ exit: Anim<Float>) -> Self {
        var copy = self
        copy.ensureCold().groupMotionAnims = (enter, exit)
        return copy
    }

    /// Spring overload for `groupMotion`.
    public func groupMotion(_ enter: Spring, _ exit: Spring) -> Self {
        groupMotion(Anim<Float>(curve: .spring(enter)), Anim<Float>(curve: .spring(exit)))
    }

    /// Skips entrance animation when mounting inside an instant commit (`El::enter_in_instant`).
    public func enterInInstant(_ enabled: Bool = true) -> Self {
        var copy = self
        copy.ensureCold().enterInInstant = enabled
        return copy
    }

    /// Runs a matched-geometry flight in place without cross-fading (`El::matched_in_place`).
    public func matchedInPlace(_ enabled: Bool = true) -> Self {
        var copy = self
        copy.ensureCold().matchedInPlace = enabled
        return copy
    }

    // MARK: Focus, Touch, Tooltip, Modal, Input & Window Behavior

    /// Enables 2D arrow-key directional focus navigation inside this container (`El::directional_focus`).
    public func directionalFocus(_ enabled: Bool = true) -> Self {
        var copy = self
        copy.ensureCold().directionalFocus = enabled
        return copy
    }

    /// Draws this element's focus ring whenever the element keyed `key` has keyboard focus (`El::focus_ring_for`).
    public func focusRingFor(_ key: String, width: Float, offset: Float, color: Color) -> Self {
        var copy = self
        let focus = copy.ensureCold()
        focus.focusWithinRing = nil
        focus.focusRingColor = nil
        focus.noFocusRing = false
        focus.focusWithinKeyboard = false
        focus.focusRingFor = (key, max(0, width), offset, color)
        return copy
    }

    /// Positional overload for `focusRingFor`.
    public func focusRingFor(_ key: String, _ width: Float, _ offset: Float, _ color: Color) -> Self {
        focusRingFor(key, width: width, offset: offset, color: color)
    }

    /// Explicit corner radius for the keyboard focus ring (`El::focus_ring_radius`).
    public func focusRingRadius(_ radius: Float) -> Self {
        var copy = self
        copy.ensureCold().focusRingRadius = radius.isFinite ? max(0, radius) : 0
        return copy
    }

    /// Restricts focus acquisition on this element to keyboard navigation only (`El::keyboard_focus_only`).
    public func keyboardFocusOnly(_ enabled: Bool = true) -> Self {
        var copy = self
        copy.ensureCold().keyboardFocusOnly = enabled ? true : nil
        return copy
    }

    /// Allow this focusable element to receive focus on a pointer press under
    /// Cx.keyboardFocusOnly(). Calling this on a passive element does not turn
    /// it into a focus target. The last explicit focus policy wins.
    public func focusOnPress(_ enabled: Bool = true) -> Self {
        var copy = self
        copy.ensureCold().keyboardFocusOnly = enabled ? false : nil
        return copy
    }

    /// Border color applied while keyboard-focused (`El::focus_border`).
    public func focusBorder(_ color: Color) -> Self {
        var copy = self
        copy.ensureCold().focusBorderColor = color
        return copy
    }

    /// Activates this control on Return/Enter in addition to Space (`El::press_on_return`).
    public func pressOnReturn(_ enabled: Bool = true) -> Self {
        var copy = self
        copy.ensureCold().pressOnReturn = enabled
        return copy
    }

    /// Allows hover to pass through this overlay to elements underneath (`El::hover_passes_below`).
    public func hoverPassesBelow(_ enabled: Bool = true) -> Self {
        var copy = self
        copy.ensureCold().hoverPassesBelow = enabled
        return copy
    }

    /// Dismisses an open modal when scrolling outside (`El::wheel_dismiss_below`).
    public func wheelDismissBelow(_ enabled: Bool = true) -> Self {
        var copy = self
        copy.ensureCold().wheelDismissBelow = enabled
        return copy
    }

    /// Constrains touch drag capture to horizontal (`true`) or vertical (`false`) (`El::touch_drag_axis`).
    public func touchDragAxis(horizontal: Bool) -> Self {
        var copy = self
        copy.ensureCold().touchDragHorizontal = horizontal
        return copy
    }

    /// Positional overload for `touchDragAxis` (`El::touch_drag_axis`).
    public func touchDragAxis(_ horizontal: Bool) -> Self {
        touchDragAxis(horizontal: horizontal)
    }

    /// Enables or disables keyboard caret browsing inside selectable text (`El::caret_browsing`).
    public func caretBrowsing(_ on: Bool = true) -> Self {
        guard on || _cold?.caretBrowsing == true else { return self }
        var copy = self
        copy.ensureCold().caretBrowsing = on
        return copy
    }

    /// Controls whether wheel events outside a modal dismiss it (`El::modal_wheel_outside`).
    public func modalWheelOutside(_ enabled: Bool = true) -> Self {
        var copy = self
        copy.ensureCold().modalWheelOutside = enabled
        return copy
    }

    /// Reposts a secondary click that dismissed a modal to the element underneath (`El::modal_secondary_repost`).
    public func modalSecondaryRepost(_ repost: Bool = true) -> Self {
        var copy = self
        copy.ensureCold().modalSecondaryRepost = repost
        return copy
    }

    /// Isolate the background and trap focus until the modal's own controls close it.
    /// Escape and outside clicks do not dismiss a trap-only modal.
    public func modalTrap(_ enabled: Bool = true) -> Self {
        var copy = self
        if enabled {
            copy.isModal = true
            copy.modalClickOutside = false
            copy.ensureCold().modalWheelOutside = false
            copy.ensureCold().modalSecondaryRepost = false
            copy.ensureCold().runtimeExtras[ModalScopeExtras.host] = nil
            if copy.handlers.modalDismiss != nil { copy.handlers.modalDismiss = nil }
        } else if copy._cold?.modalTrap == true && copy.handlers.modalDismiss == nil {
            copy.isModal = false
        }
        copy.ensureCold().modalTrap = enabled
        return copy
    }

    /// Hover delay in seconds before this element's tooltip opens (`El::help_delay`).
    public func helpDelay(_ seconds: Double) -> Self {
        var copy = self
        copy.ensureCold().helpDelaySeconds = seconds.isFinite ? max(0, seconds) : 0
        return copy
    }

    /// Rich keycap chips (with optional icon glyphs) displayed in the tooltip footer (`El::help_keys`).
    public func helpKeys(_ keys: [HelpKey]) -> Self {
        guard var help = a11yHelp, !help.isEmpty else { return self }
        var chips = _cold?.helpKeyChips ?? []
        let previous = help.lazy.filter { $0 == runeHelpKeySeparator }.count
        // Raw help labels can include encoded keycaps of their own.
        if chips.count < previous {
            chips.append(contentsOf: repeatElement(.text(""), count: previous - chips.count))
        }
        for key in keys {
            let label = key.label.filter { $0 != runeHelpKeySeparator && $0 != runeHelpRowSeparator }
            guard key.icon != nil || !label.isEmpty else { continue }
            help.append(runeHelpKeySeparator)
            help += label
            chips.append(key.label(label))
        }
        var copy = self
        copy.a11yHelp = help
        copy.ensureCold().helpKeyChips = chips
        return copy
    }

    /// Controls whether focusing a text field scrolls its caret into view (`El::reveal_caret_on_focus`).
    public func revealCaretOnFocus(_ on: Bool) -> Self {
        var copy = self
        copy.ensureCold().revealCaretOnFocus = on
        return copy
    }

    /// Controls whether Home/End keys move to visual line ends (`El::line_home_end`).
    public func lineHomeEnd(_ on: Bool = true) -> Self {
        var copy = self
        copy.ensureCold().lineHomeEnd = on
        return copy
    }

    /// Virtual keyboard input mode hint for mobile/web text inputs (`El::input_mode`).
    public func inputMode(_ mode: InputMode) -> Self {
        var copy = self
        let cold = copy.ensureCold()
        cold.inputMode = mode
        if copy.hasEditLens {
            copy.handlers.fieldSubstitutionSource = cold.substitutionsForField(secure: isSecure)
        }
        return copy
    }

    /// Choose a virtual Return key label. A plain search field defaults to Search.
    public func enterKeyHint(_ hint: EnterKeyHint) -> Self {
        var copy = self
        copy.ensureCold().enterKeyHint = hint
        return copy
    }

    /// Browser/OS autofill semantic hint for text inputs (`El::autofill`).
    public func autofill(_ hint: Autofill) -> Self {
        var copy = self
        copy.ensureCold().autofill = hint
        return copy
    }

    /// Marks this element as an interactive client-side window resize handle for `edge` (`El::window_resize`).
    public func windowResize(_ edge: ResizeEdge) -> Self {
        var copy = self
        if copy.isWindowDrag { copy.runtimeExtras.removeValue(forKey: "windowDrag") }
        copy.noWindowDrag = false
        copy.ensureCold().windowResizeEdge = edge
        return copy
    }

    /// Sets macOS Option-as-Alt behavior per modifier side (`El::ime_option_as_alt_mode`).
    public func imeOptionAsAltMode(_ mode: OptionAsAlt) -> Self {
        var copy = self
        if mode != .none || copy._cold != nil { copy.ensureCold().optionAsAltMode = mode }
        return copy
    }

    /// Attaches arbitrary typed user metadata inspected via `Picked` / `ElementInfo` (`El::data`).
    public func data<T: Sendable>(_ value: T) -> Self {
        var copy = self
        copy.ensureCold().userData = value
        return copy
    }

    /// Retrieves typed metadata attached via `El.data(_:)`.
    public func userData<T: Sendable>(as type: T.Type = T.self) -> T? {
        _cold?.userData as? T
    }

    // MARK: Drop Negotiation & Feedback (`crates/rune/src/el/drop.rs`)

    /// Decides whether this drop zone accepts an incoming OS drag (`El::accepts_drag`).
    public func acceptsDrag(_ predicate: @escaping (State, DropInfo) -> Bool) -> Self {
        var copy = self
        if copy.handlers.drop == nil { copy.handlers.drop = DropSpec() }
        copy.handlers.drop?.acceptsDrag = predicate
        return copy
    }

    /// Stateless convenience overload for `acceptsDrag` (`El::accepts_drag`).
    public func acceptsDrag(_ predicate: @escaping (DropInfo) -> Bool) -> Self {
        acceptsDrag { _, info in predicate(info) }
    }

    /// Negotiates the OS drag cursor operation and badge description (`El::drop_feedback`).
    public func dropFeedback(_ handler: @escaping (State, DropInfo) -> DropFeedback) -> Self {
        var copy = self
        if copy.handlers.drop == nil { copy.handlers.drop = DropSpec() }
        copy.handlers.drop?.dropFeedback = handler
        return copy
    }

    /// Stateless convenience overload for `dropFeedback` (`El::drop_feedback`).
    public func dropFeedback(_ handler: @escaping (DropInfo) -> DropFeedback) -> Self {
        dropFeedback { _, info in handler(info) }
    }

    /// Notifies when an accepted drag enters (`true`) or leaves (`false`) this subtree (`El::on_drop_hover_within`).
    public func onDropHoverWithin(_ handler: @escaping (inout State, Bool, inout Tx) -> Void) -> Self {
        var copy = self
        if copy.handlers.drop == nil { copy.handlers.drop = DropSpec() }
        copy.handlers.drop?.onDropHoverWithin = handler
        return copy
    }

    /// Called while an accepted drag moves anywhere within this subtree (`El::on_drop_move_within`).
    public func onDropMoveWithin(_ handler: @escaping (inout State, PointerEvent, inout Tx) -> Void) -> Self {
        var copy = self
        if copy.handlers.drop == nil { copy.handlers.drop = DropSpec() }
        copy.handlers.drop?.onDropMoveWithin = handler
        return copy
    }

    // MARK: ARIA / Accessibility (`crates/rune/src/el/a11y.rs`)

    /// Localized human-readable role description (ARIA `aria-roledescription`, `El::role_description`).
    public func roleDescription(_ text: String) -> Self {
        var copy = self
        copy.ensureCold().a11yRoleDescriptionStorage = .owned(text)
        return copy
    }

    /// Zero-copy `roleDescription` from a compile-time `StaticString` (`El::role_description_static`).
    public func roleDescriptionStatic(_ text: StaticString) -> Self {
        var copy = self
        copy.ensureCold().a11yRoleDescriptionStorage = .staticString(text)
        return copy
    }

    /// Marks the element `aria-disabled="true"` while keeping it focusable (`El::aria_disabled`).
    public func ariaDisabled(_ disabled: Bool = true) -> Self {
        var copy = self
        copy.ensureCold().a11yAriaDisabled = disabled
        return copy
    }

    /// ARIA `aria-multiselectable` (`El::multiselectable`).
    public func multiselectable(_ on: Bool = true) -> Self {
        var copy = self
        copy.ensureCold().a11yMultiselectable = on
        return copy
    }

    /// ARIA `aria-required` (`El::required`).
    public func required(_ on: Bool = true) -> Self {
        var copy = self
        copy.ensureCold().a11yRequired = on
        return copy
    }

    /// ARIA `aria-haspopup` (`El::has_popup`).
    public func hasPopup(_ kind: HasPopup) -> Self {
        var copy = self
        copy.ensureCold().a11yHasPopup = kind
        return copy
    }

    /// ARIA `aria-orientation` (`El::orientation`).
    public func orientation(_ orientation: Orientation) -> Self {
        var copy = self
        copy.ensureCold().a11yOrientation = orientation
        return copy
    }

    /// ARIA `aria-autocomplete` (`El::auto_complete`).
    public func autoComplete(_ mode: AutoComplete) -> Self {
        var copy = self
        copy.ensureCold().a11yAutoComplete = mode
        return copy
    }

    /// ARIA `aria-current` (`El::current`).
    public func current(_ current: Current) -> Self {
        var copy = self
        copy.ensureCold().a11yCurrent = current
        return copy
    }

    /// ARIA `aria-controls` referencing target element key (`El::controls`).
    public func controls(_ key: String) -> Self {
        var copy = self
        copy.ensureCold().a11yControls = key
        return copy
    }

    /// ARIA `aria-owns` referencing owned element key (`El::owns`).
    public func owns(_ key: String) -> Self {
        var copy = self
        copy.ensureCold().a11yOwns = key
        return copy
    }

    /// Ordered list starting index (`El::list_start`).
    public func listStart(_ start: UInt64) -> Self {
        var copy = self
        copy.ensureCold().a11yListStart = start
        return copy
    }

    /// ARIA `aria-rowcount` (`El::row_count`).
    public func rowCount(_ count: Int) -> Self {
        var copy = self
        copy.ensureCold().a11yRowCount = Int(UInt32(clamping: count))
        return copy
    }

    /// ARIA `aria-colcount` (`El::column_count`).
    public func columnCount(_ count: Int) -> Self {
        var copy = self
        copy.ensureCold().a11yColumnCount = Int(UInt32(clamping: count))
        return copy
    }

    /// ARIA `aria-rowindex` (`El::row_index`).
    public func rowIndex(_ index: Int) -> Self {
        var copy = self
        copy.ensureCold().a11yRowIndex = Int(UInt32(clamping: index))
        return copy
    }

    /// ARIA `aria-colindex` (`El::column_index`).
    public func columnIndex(_ index: Int) -> Self {
        var copy = self
        copy.ensureCold().a11yColumnIndex = Int(UInt32(clamping: index))
        return copy
    }

    /// Registers a named custom accessibility action (`El::on_a11y_action`).
    public func onA11yAction(
        _ name: String,
        label: String? = nil,
        _ handler: @escaping (inout State, inout Tx) -> Void
    ) -> Self {
        let label = label ?? name
        guard AccessibilityCustomAction.accepts(name: name, label: label) else { return self }
        var copy = self
        AccessibilityCustomAction.register((name, label, handler), in: &copy.handlers.onA11yActions)
        return copy
    }

    /// Convenience alias for `onA11yAction` (`El::a11y_action`).
    public func a11yAction(
        _ name: String,
        label: String? = nil,
        _ handler: @escaping (inout State, inout Tx) -> Void
    ) -> Self {
        onA11yAction(name, label: label, handler)
    }

    // MARK: Event Handlers (`crates/rune/src/el/handlers.rs`, `focus.rs`, `input.rs`, `pills.rs`)

    /// Called when this element loses keyboard focus (`El::on_focus_lost`).
    public func onFocusLost(_ handler: @escaping (inout State, inout Tx) -> Void) -> Self {
        var copy = self
        copy.handlers.onFocusLost = handler
        return copy
    }

    /// Called when this element gains (`true`) or loses (`false`) focus (`El::on_focus_change`).
    public func onFocusChange(_ handler: @escaping (inout State, Bool, inout Tx) -> Void) -> Self {
        var copy = self
        copy.handlers.onFocusChange = handler
        return copy
    }

    /// Stateless variant of `onFocusChange` (`El::on_focus_change_any`).
    public func onFocusChangeAny(_ handler: @escaping (Bool, inout Tx) -> Void) -> Self {
        onFocusChange { _, focused, tx in handler(focused, &tx) }
    }

    /// Called when focus enters (`true`) or leaves (`false`) this subtree (`El::on_focus_within_change`).
    public func onFocusWithinChange(_ handler: @escaping (inout State, Bool, inout Tx) -> Void) -> Self {
        var copy = self
        copy.handlers.onFocusWithinChange = handler
        return copy
    }

    /// Stateless variant of `onFocusWithinChange` (`El::on_focus_within_change_any`).
    public func onFocusWithinChangeAny(_ handler: @escaping (Bool, inout Tx) -> Void) -> Self {
        onFocusWithinChange { _, within, tx in handler(within, &tx) }
    }

    /// Capturing key preview handler run before descendant key handlers (`El::on_key_preview`).
    public func onKeyPreview(_ handler: @escaping (inout State, KeyEvent, inout Tx) -> Bool) -> Self {
        var copy = self
        copy.handlers.onKeyPreview = handler
        return copy
    }

    /// Stateless key handler (`El::on_key_any`).
    public func onKeyAny(_ handler: @escaping (KeyEvent, inout Tx) -> Bool) -> Self {
        onKey { _, event, tx in handler(event, &tx) }
    }

    /// Stateless layout notification (`El::on_layout_any`).
    public func onLayoutAny(_ handler: @escaping ([Float], inout Tx) -> Void,
                            file: StaticString = #fileID, line: UInt = #line, column: UInt = #column) -> Self {
        onLayoutTx({ _, rect, tx in handler(rect, &tx) }, file: file, line: line, column: column)
    }

    /// Retains the one-argument function type for existing method references.
    @_disfavoredOverload
    public func onLayoutAny(_ handler: @escaping ([Float], inout Tx) -> Void) -> Self {
        onLayoutAny(handler, file: #fileID, line: #line, column: #column)
    }

    /// Report every change in the laid-out bounds, including sub-point widths
    /// that can cross a line break. Use onLayoutAny for ordinary layout observers.
    public func onLayoutAnyExact(_ handler: @escaping ([Float], inout Tx) -> Void,
                                 file: StaticString = #fileID, line: UInt = #line, column: UInt = #column) -> Self {
        var copy = onLayoutAny(handler, file: file, line: line, column: column)
        copy.handlers.onLayoutExact = true
        return copy
    }

    /// Stateless visibility notification (`El::on_visible_any`).
    public func onVisibleAny(_ handler: @escaping (Bool, inout Tx) -> Void,
                             file: StaticString = #fileID, line: UInt = #line, column: UInt = #column) -> Self {
        onVisible({ _, visible, tx in handler(visible, &tx) }, file: file, line: line, column: column)
    }

    /// Retains the one-argument function type for existing method references.
    @_disfavoredOverload
    public func onVisibleAny(_ handler: @escaping (Bool, inout Tx) -> Void) -> Self {
        onVisibleAny(handler, file: #fileID, line: #line, column: #column)
    }

    /// Stateless press handler receiving only `Tx` (`El::on_press_tx_any`).
    public func onPressTxAny(_ handler: @escaping (inout Tx) -> Void) -> Self {
        onClick { _, tx in handler(&tx) }
    }

    /// Passively observes any mouse button going down anywhere in the window without consuming
    /// the press, taking hits, or changing focus or hover (`El::on_any_press`).
    public func onAnyPress(_ handler: @escaping (inout State, PointerButton, PointerEvent, inout Tx) -> Void) -> Self {
        var copy = self
        copy.handlers.onAnyPress = handler
        return copy
    }

    /// Stateless wheel handler (`El::on_wheel_any`).
    public func onWheelAny(_ handler: @escaping (WheelEvent, inout Tx) -> Bool,
                           file: StaticString = #fileID, line: UInt = #line, column: UInt = #column) -> Self {
        onWheel({ _, event, tx in handler(event, &tx) }, file: file, line: line, column: column)
    }

    /// Retains the one-argument function type for existing method references.
    @_disfavoredOverload
    public func onWheelAny(_ handler: @escaping (WheelEvent, inout Tx) -> Bool) -> Self {
        onWheelAny(handler, file: #fileID, line: #line, column: #column)
    }

    /// Stateless pinch-magnify handler (`El::on_magnify_any`).
    public func onMagnifyAny(_ handler: @escaping (MagnifyEvent, inout Tx) -> Bool) -> Self {
        onMagnify { _, event, tx in handler(event, &tx) }
    }

    /// Edge-swipe drag handler triggered within `width` points of `edge` (`El::on_edge_drag`).
    /// Multiple edges may be registered independently on the same element.
    public func onEdgeDrag(
        _ edge: SwipeEdge,
        width: Float,
        _ handler: @escaping (inout State, inout Drag, inout Tx) -> Void
    ) -> Self {
        var copy = self
        let clampedWidth: Float = width.isFinite ? max(0, width) : 0
        copy.handlers.edgeDrags[edge] = (width: clampedWidth, handler: handler)
        return copy
    }

    /// Called once when this keyed element mounts (`El::on_mount`).
    public func onMount(_ handler: @escaping (inout State, inout Tx) -> Void) -> Self {
        var copy = self
        copy.handlers.onMount = handler
        return copy
    }

    /// Accessibility direct-value setter (e.g. VoiceOver slider adjustment, `El::on_set_value`).
    public func onSetValue(_ handler: @escaping (inout State, Double, inout Tx) -> Void) -> Self {
        var copy = self
        copy.handlers.onSetValue = handler
        return copy
    }

    /// Intercepts Copy (`cut == false`) and Cut (`cut == true`) on this focused `textInput` field
    /// (`El::on_input_copy`). Return `ClipboardContent` to override the clipboard write, or `nil`
    /// to fall back to the default plain/rich copy.
    public func onInputCopy(_ handler: @escaping (inout State, Bool, inout Tx) -> ClipboardContent?) -> Self {
        var copy = self
        copy.handlers.onInputCopy = handler
        return copy
    }

    /// Called when a `textInput` field's caret or selection changes (`El::on_input_selection`).
    public func onInputSelection(_ handler: @escaping (inout State, inout Tx) -> Void) -> Self {
        var copy = self
        copy.handlers.onInputSelection = handler
        return copy
    }

    /// Called when a user primary-clicks an inline pill chip (`El::on_pill_press`).
    public func onPillPress(_ handler: @escaping (inout State, String, PointerPress, inout Tx) -> Bool) -> Self {
        var copy = self
        copy.handlers.onPillPress = handler
        return copy
    }

    /// Called when the pointer enters or leaves a link inside this text element, with the link id
    /// and its laid-out rect `[x, y, w, h]` (`El::on_link_hover`).
    public func onLinkHover(_ handler: @escaping (inout State, String?, [Float]?, inout Tx) -> Void) -> Self {
        var copy = self
        guard !copy.isSecure else { return copy }
        guard copy.hasEditLens || copy.plainText != nil || copy.richSpans != nil || copy.liveText != nil || copy.role == .text else {
            return copy
        }
        copy.handlers.onLinkHover = handler
        return copy
    }

    /// Reports a focused inline link's ID and first line in window points
    /// (left, top, width, height). Leaving the label reports two nil values.
    /// Switching links within a label reports only the newly focused link.
    public func onLinkFocus(_ handler: @escaping (inout State, String?, [Float]?, inout Tx) -> Void) -> Self {
        guard !hasEditLens, !isSecure,
              plainText != nil || richSpans != nil || liveText != nil || role == .text
                || _cold?.positionedTextPayload != nil else { return self }
        var copy = self
        copy.handlers.onLinkFocus = handler
        return copy
    }

    /// Customizes a `textInput` field's built-in context menu before it opens (`El::field_menu`).
    /// `build` returns the customized `PopupMenu`; `onPick` runs when a non-built-in item is selected.
    public func fieldMenu(
        _ build: @escaping (inout State, FieldMenuContext, PopupMenu) -> PopupMenu,
        onPick: @escaping (inout State, String, FieldMenuContext, inout Tx) -> Void
    ) -> Self {
        var copy = self
        copy.handlers.onFieldMenu = (build: build, onPick: onPick)
        return copy
    }

    /// Requests declarative pointer lock on this element for relative mouse-look; receives
    /// coalesced relative deltas `(dx, dy)` in logical points (`El::pointer_lock`).
    public func pointerLock(_ handler: @escaping (inout State, Vec2, inout Tx) -> Void) -> Self {
        var copy = self
        copy.handlers.pointerLockHandler = handler
        return copy
    }

    /// Runs `handler` during flattening once this element's resolved tree path is known,
    /// merging any handlers and overlay children added to `PathBind`. Multiple calls chain in order
    /// (`El::bind_path`).
    public func bindPath(_ handler: @escaping (String, inout PathBind<State>) -> Void) -> Self {
        var copy = self
        if let prev = copy.handlers.onPathBind {
            copy.handlers.onPathBind = { path, bind in
                prev(path, &bind)
                handler(path, &bind)
            }
        } else {
            copy.handlers.onPathBind = handler
        }
        return copy
    }
}
