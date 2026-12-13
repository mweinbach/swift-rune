import Testing
@testable import RuneTaffy

@Suite("Aspect ratio min/max clamping")
struct AspectRatioTests {
    private struct NodeSpec: Sendable {
        var key: UInt64
        var style: TaffyStyle
        var measured: Bool = false
        var children: [NodeSpec] = []
    }

    @Test func explicitNormalStretchesWrappedLines() {
        var container = Self.runeStyle(.row)
        container.size = Size(width: length(100), height: length(100))
        container.flexWrap = .wrap
        var item = Self.runeStyle(.row)
        item.size = Size(width: length(40), height: length(20))
        let children = (UInt64(2)...4).map { NodeSpec(key: $0, style: item) }
        func secondLine(_ value: AlignContent) -> Float {
            container.alignContent = value
            let row = NodeSpec(key: 1, style: container, children: children)
            let (store, slots, _) = Self.runLayout(row, room: (100, 100))
            return Self.boxOf(store, slots, key: 4).y
        }
        #expect(secondLine(.normal) == 50)
        #expect(secondLine(.stretch) == 50)
        #expect(secondLine(.flexStart) == 20)
        #expect(secondLine(.end) == 80)
    }

    private static func runeStyle(_ dir: FlexDirection) -> TaffyStyle {
        TaffyStyle(
            display: .flex,
            position: .relative,
            boxSizing: .borderBox,
            flexDirection: dir,
            flexShrink: 0
        )
    }

    private static func syncTree(
        _ spec: NodeSpec,
        store: inout LayoutStore,
        slots: inout [(UInt64, SlotId)]
    ) -> (SlotId, Bool) {
        let me = slots.count
        slots.append((spec.key, SlotId(0)))
        let mark = store.beginChildren()
        var dirty = false
        var kids: [SlotId] = []
        kids.reserveCapacity(spec.children.count)
        for child in spec.children {
            let (slot, cd) = syncTree(child, store: &store, slots: &slots)
            dirty = dirty || cd
            kids.append(slot)
        }
        for k in kids {
            store.pushChild(k)
        }
        let measure: UInt64? = spec.measured ? spec.key : nil
        let (slot, nodeDirty) = store.syncNode(
            key: spec.key,
            nodeIndex: UInt32(me),
            style: spec.style,
            measure: measure,
            forceMeasureDirty: false,
            childMark: mark,
            childrenDirty: dirty
        )
        slots[me].1 = slot
        return (slot, nodeDirty)
    }

    private static func runLayout(
        _ root: NodeSpec,
        room: (Float, Float)
    ) -> (LayoutStore, [(UInt64, SlotId)], Int) {
        final class MeasureCounter: @unchecked Sendable {
            var count = 0
        }
        var store = LayoutStore()
        store.beginCommit()
        var slots: [(UInt64, SlotId)] = []
        var (rootSlot, _) = syncTree(root, store: &store, slots: &slots)
        store.endCommit(root: &rootSlot) { me, s in
            slots[Int(me)].1 = s
        }
        let avail = Size<AvailableSpace>(width: .definite(room.0), height: .definite(room.1))
        let counter = MeasureCounter()
        store.computeLayout(root: rootSlot, availableSpace: avail) { inputs, ctx, _ in
            if ctx != nil {
                counter.count += 1
            }
            return LayoutOutput.fromOuterSize(Size(
                width: inputs.knownDimensions.width ?? 0,
                height: inputs.knownDimensions.height ?? 0
            ))
        }
        return (store, slots, counter.count)
    }

    private static func boxOf(_ store: LayoutStore, _ slots: [(UInt64, SlotId)], key: UInt64) -> BoxLayout {
        let slot = slots.first { $0.0 == key }!.1
        return store.boxLayout(slot)
    }

    private static func expectSize(_ b: BoxLayout, _ w: Float, _ h: Float, _ label: String) {
        #expect(abs(b.w - w) < 0.01 && abs(b.h - h) < 0.01, "\(label): got \(b), want \(w)x\(h)")
    }

    @Test func flexColumnAndRowAspectRatioClampingMatchesChromium() {
        // Column: w=100%, max_w=64, aspect_ratio=1.0 -> wrap 400x64, child 64x64.
        var rootStyle = Self.runeStyle(.column)
        rootStyle.size = Size(width: length(500), height: length(600))
        var wrapStyle = Self.runeStyle(.column)
        wrapStyle.size = Size(width: length(400), height: auto())
        var childStyle = Self.runeStyle(.row)
        childStyle.size = Size(width: percent(1), height: auto())
        childStyle.maxSize = Size(width: length(64), height: auto())
        childStyle.aspectRatio = 1.0
        var sibStyle = Self.runeStyle(.row)
        sibStyle.size = Size(width: length(40), height: length(20))

        let colTree = NodeSpec(
            key: 1,
            style: rootStyle,
            children: [
                NodeSpec(key: 2, style: wrapStyle, children: [NodeSpec(key: 3, style: childStyle)]),
                NodeSpec(key: 4, style: sibStyle),
            ]
        )
        let (store, slots, _) = Self.runLayout(colTree, room: (500, 600))
        Self.expectSize(Self.boxOf(store, slots, key: 2), 400, 64, "col wrap")
        Self.expectSize(Self.boxOf(store, slots, key: 3), 64, 64, "col child")
        #expect(abs(Self.boxOf(store, slots, key: 4).y - 64) < 0.01)

        // Row: h=100%, max_h=64, aspect_ratio=2.0 -> wrap 128x400, child 128x64.
        var rowRootStyle = Self.runeStyle(.row)
        rowRootStyle.size = Size(width: length(500), height: length(600))
        var rowWrapStyle = Self.runeStyle(.row)
        rowWrapStyle.size = Size(width: auto(), height: length(400))
        var rowChildStyle = Self.runeStyle(.row)
        rowChildStyle.size = Size(width: auto(), height: percent(1))
        rowChildStyle.maxSize = Size(width: auto(), height: length(64))
        rowChildStyle.aspectRatio = 2.0

        let rowTree = NodeSpec(
            key: 1,
            style: rowRootStyle,
            children: [
                NodeSpec(key: 2, style: rowWrapStyle, children: [NodeSpec(key: 3, style: rowChildStyle)]),
            ]
        )
        let (rStore, rSlots, _) = Self.runLayout(rowTree, room: (500, 600))
        Self.expectSize(Self.boxOf(rStore, rSlots, key: 2), 128, 400, "row wrap")
        Self.expectSize(Self.boxOf(rStore, rSlots, key: 3), 128, 64, "row child")
    }

    @Test func contentBoxPaddingBorderAndFlexBasisMatchChromium() {
        // ContentBox: width 100%, max-width 64, padding 10, border 4, aspect-ratio 2 -> 92x60.
        var cbRootStyle = Self.runeStyle(.column)
        cbRootStyle.size = Size(width: length(400), height: auto())
        var cbChildStyle = Self.runeStyle(.row)
        cbChildStyle.boxSizing = .contentBox
        cbChildStyle.size = Size(width: percent(1), height: auto())
        cbChildStyle.maxSize = Size(width: length(64), height: auto())
        cbChildStyle.padding = Rect(all: .length(10))
        cbChildStyle.border = Rect(all: .length(4))
        cbChildStyle.aspectRatio = 2.0

        let cb = NodeSpec(key: 1, style: cbRootStyle, children: [NodeSpec(key: 2, style: cbChildStyle)])
        let (store, slots, _) = Self.runLayout(cb, room: (500, 600))
        Self.expectSize(Self.boxOf(store, slots, key: 1), 400, 60, "cb wrap")
        Self.expectSize(Self.boxOf(store, slots, key: 2), 92, 60, "cb child")

        // Row ContentBox: height 100%, max-height 64, padding 10, aspect-ratio 2 -> 148x84.
        var rowCbRootStyle = Self.runeStyle(.row)
        rowCbRootStyle.size = Size(width: auto(), height: length(400))
        var rowCbChildStyle = Self.runeStyle(.row)
        rowCbChildStyle.boxSizing = .contentBox
        rowCbChildStyle.size = Size(width: auto(), height: percent(1))
        rowCbChildStyle.maxSize = Size(width: auto(), height: length(64))
        rowCbChildStyle.padding = Rect(all: .length(10))
        rowCbChildStyle.aspectRatio = 2.0

        let rowCb = NodeSpec(key: 1, style: rowCbRootStyle, children: [NodeSpec(key: 2, style: rowCbChildStyle)])
        let (rcStore, rcSlots, _) = Self.runLayout(rowCb, room: (500, 600))
        Self.expectSize(Self.boxOf(rcStore, rcSlots, key: 1), 148, 400, "row cb wrap")
        Self.expectSize(Self.boxOf(rcStore, rcSlots, key: 2), 148, 84, "row cb child")

        // Flex-basis 0 with max-height 40 and min-height auto -> automatic min clamped by max-height = 40.
        var fbChildStyle = Self.runeStyle(.row)
        fbChildStyle.size = Size(width: percent(1), height: auto())
        fbChildStyle.maxSize = Size(width: length(64), height: length(40))
        fbChildStyle.flexBasis = length(0)
        fbChildStyle.aspectRatio = 1.0

        let fbMax = NodeSpec(key: 1, style: cbRootStyle, children: [NodeSpec(key: 2, style: fbChildStyle)])
        let (fbStore, fbSlots, _) = Self.runLayout(fbMax, room: (500, 600))
        Self.expectSize(Self.boxOf(fbStore, fbSlots, key: 1), 400, 40, "fb=0 max_h=40 wrap")
        Self.expectSize(Self.boxOf(fbStore, fbSlots, key: 2), 64, 40, "fb=0 max_h=40 child")

        // Overflow.clip keeps automatic min-height (64), while Overflow.hidden disables it (0).
        for (ov, expectH): (Overflow, Float) in [(.clip, 64), (.hidden, 0)] {
            var ovChild = Self.runeStyle(.row)
            ovChild.size = Size(width: percent(1), height: auto())
            ovChild.maxSize = Size(width: length(64), height: auto())
            ovChild.flexBasis = length(0)
            ovChild.overflow = Point(x: .visible, y: ov)
            ovChild.aspectRatio = 1.0

            let t = NodeSpec(key: 1, style: cbRootStyle, children: [NodeSpec(key: 2, style: ovChild)])
            let (ovStore, ovSlots, _) = Self.runLayout(t, room: (500, 600))
            Self.expectSize(Self.boxOf(ovStore, ovSlots, key: 2), 64, expectH, "overflow auto-min \(ov)")
        }
    }

    @Test func computeLeafLayoutInherentSizeClampsBeforeAspectRatio() {
        let baseInputs = LayoutInput(
            runMode: .performLayout,
            sizingMode: .inherentSize,
            axis: .both,
            knownDimensions: .none,
            knownDimensionsAreDefinite: .true,
            parentSize: Size(width: 400, height: nil),
            availableSpace: Size(width: .definite(400), height: .maxContent),
            verticalMarginsAreCollapsible: .false
        )

        // BorderBox: w=100%, max_w=64, aspect_ratio=1.0 -> 64x64.
        let style = CompactStyle(
            size: Size(width: percent(1), height: auto()),
            maxSize: Size(width: length(64), height: auto()),
            aspectRatio: 1.0
        )
        let out1 = computeLeafLayout(baseInputs, style: style) { _, _ in .zero }
        #expect(out1.size == Size(width: 64, height: 64))

        // ContentBox with padding=10, aspect_ratio=2.0 -> 84x52.
        let cb = CompactStyle(
            boxSizing: .contentBox,
            size: Size(width: percent(1), height: auto()),
            maxSize: Size(width: length(64), height: auto()),
            aspectRatio: 2.0,
            padding: Rect(all: .length(10))
        )
        let out2 = computeLeafLayout(baseInputs, style: cb) { _, _ in .zero }
        #expect(out2.size == Size(width: 84, height: 52))

        // Both sizes definite: w=120, h=40, aspect_ratio=1.0 -> 120x40 (ratio ignored).
        let both = CompactStyle(
            size: Size(width: length(120), height: length(40)),
            aspectRatio: 1.0
        )
        let out3 = computeLeafLayout(baseInputs, style: both) { _, _ in .zero }
        #expect(out3.size == Size(width: 120, height: 40))
    }

    @Test func noExtraLayoutPassesOrMeasureCallsWithoutAspectRatio() {
        // Build a 40-row nested flex tree with NO aspect_ratio and verify exact measure-call parity
        // with BaselineLayoutStore (0 extra passes, 0 extra measure calls).
        var rows: [NodeSpec] = []
        for i in 0..<UInt64(40) {
            var rowStyle = Self.runeStyle(.row)
            rowStyle.size = Size(width: percent(1), height: auto())
            rowStyle.gap = Size(width: .length(8), height: .length(0))
            rowStyle.alignItems = .center

            var iconStyle = Self.runeStyle(.row)
            iconStyle.size = Size(width: length(24), height: length(24))

            var textStyle = Self.runeStyle(.row)
            textStyle.flexGrow = 1
            textStyle.flexShrink = 1
            textStyle.minSize = Size(width: length(0), height: auto())

            rows.append(NodeSpec(
                key: 100 + i * 3,
                style: rowStyle,
                children: [
                    NodeSpec(key: 100 + i * 3 + 1, style: iconStyle),
                    NodeSpec(key: 100 + i * 3 + 2, style: textStyle, measured: true),
                ]
            ))
        }
        var rootStyle = Self.runeStyle(.column)
        rootStyle.size = Size(width: length(400), height: length(600))
        let tree = NodeSpec(key: 1, style: rootStyle, children: rows)

        let avail = Size<AvailableSpace>(width: .definite(400), height: .definite(600))
        let (_, _, compactMeasures) = Self.runLayout(tree, room: (400, 600))

        final class MeasureCounter: @unchecked Sendable {
            var count = 0
        }
        var base = BaselineLayoutStore()
        base.beginCommit()
        func syncBase(_ spec: NodeSpec, store: inout BaselineLayoutStore, id: inout UInt32) -> (SlotId, Bool) {
            let me = id
            id += 1
            let mark = store.beginChildren()
            var kids: [SlotId] = []
            var dirty = false
            for c in spec.children {
                let (s, d) = syncBase(c, store: &store, id: &id)
                dirty = dirty || d
                kids.append(s)
            }
            for k in kids {
                store.pushChild(k)
            }
            return store.syncNode(
                key: spec.key,
                nodeIndex: me,
                style: spec.style,
                measure: spec.measured ? spec.key : nil,
                forceMeasureDirty: false,
                childMark: mark,
                childrenDirty: dirty
            )
        }
        var nextId: UInt32 = 0
        var (baseRoot, _) = syncBase(tree, store: &base, id: &nextId)
        base.endCommit(root: &baseRoot) { _, _ in }
        let baseCounter = MeasureCounter()
        base.computeLayout(root: baseRoot, availableSpace: avail) { inputs, ctx, _ in
            if ctx != nil {
                baseCounter.count += 1
            }
            return LayoutOutput.fromOuterSize(Size(
                width: inputs.knownDimensions.width ?? 0,
                height: inputs.knownDimensions.height ?? 0
            ))
        }
        #expect(compactMeasures == baseCounter.count, "non-aspect-ratio tree must add 0 measure calls")

        // For an aspect-ratio leaf inside an auto-height column, measure count is bounded (at most
        // what a definite-both-axes item needs: 1 final layout call, 0 extra passes).
        var colRootStyle = Self.runeStyle(.column)
        colRootStyle.size = Size(width: length(400), height: auto())
        var arChildStyle = Self.runeStyle(.row)
        arChildStyle.size = Size(width: percent(1), height: auto())
        arChildStyle.maxSize = Size(width: length(64), height: auto())
        arChildStyle.aspectRatio = 1.0
        let arTree = NodeSpec(key: 1, style: colRootStyle, children: [NodeSpec(key: 2, style: arChildStyle, measured: true)])
        let (arStore, arSlots, arMeasures) = Self.runLayout(arTree, room: (500, 600))
        Self.expectSize(Self.boxOf(arStore, arSlots, key: 1), 400, 64, "ar wrap")
        Self.expectSize(Self.boxOf(arStore, arSlots, key: 2), 64, 64, "ar child")
        #expect(arMeasures >= 1 && arMeasures <= 2, "bounded leaf measures for aspect-ratio child, got \(arMeasures)")

        // Verify wrapping row with AlignContent.flexStart matches Chromium.
        var wrapRowStyle = Self.runeStyle(.row)
        wrapRowStyle.size = Size(width: length(200), height: length(400))
        wrapRowStyle.flexWrap = .wrap
        wrapRowStyle.alignContent = .flexStart

        var wrapItemStyle = Self.runeStyle(.row)
        wrapItemStyle.size = Size(width: auto(), height: percent(1))
        wrapItemStyle.maxSize = Size(width: auto(), height: length(64))
        wrapItemStyle.aspectRatio = 2.0

        let wrapRow = NodeSpec(
            key: 1,
            style: wrapRowStyle,
            children: [
                NodeSpec(key: 2, style: wrapItemStyle),
                NodeSpec(key: 3, style: wrapItemStyle),
            ]
        )
        let (wStore, wSlots, _) = Self.runLayout(wrapRow, room: (500, 600))
        let a = Self.boxOf(wStore, wSlots, key: 2)
        let b = Self.boxOf(wStore, wSlots, key: 3)
        Self.expectSize(a, 128, 64, "wrap a")
        Self.expectSize(b, 128, 64, "wrap b")
        #expect(abs(b.y - 64) < 0.01)
    }

    @Test func gridChildAspectRatioClampingAndPercentLimits() {
        // Fixed-width grid item: w=200, max_w=64, aspect_ratio=2 -> 64x32.
        var gridStyle = Self.runeStyle(.row)
        gridStyle.display = .grid
        gridStyle.size = Size(width: length(400), height: auto())
        gridStyle.gridTemplateColumns = [.length(400)]
        gridStyle.gridTemplateRows = [.auto]

        var fixedItem = Self.runeStyle(.row)
        fixedItem.size = Size(width: length(200), height: auto())
        fixedItem.maxSize = Size(width: length(64), height: auto())
        fixedItem.aspectRatio = 2.0

        let fixedGrid = NodeSpec(key: 1, style: gridStyle, children: [NodeSpec(key: 2, style: fixedItem)])
        let (gStore1, gSlots1, _) = Self.runLayout(fixedGrid, room: (400, 400))
        Self.expectSize(Self.boxOf(gStore1, gSlots1, key: 1), 400, 32, "fixed grid root")
        Self.expectSize(Self.boxOf(gStore1, gSlots1, key: 2), 64, 32, "fixed grid child")

        // Percentage-width grid item with length max_w: w=100%, max_w=64, aspect_ratio=2 -> 64x32.
        var pctItem = Self.runeStyle(.row)
        pctItem.size = Size(width: percent(1), height: auto())
        pctItem.maxSize = Size(width: length(64), height: auto())
        pctItem.aspectRatio = 2.0

        let pctGrid = NodeSpec(key: 1, style: gridStyle, children: [NodeSpec(key: 2, style: pctItem)])
        let (gStore2, gSlots2, _) = Self.runLayout(pctGrid, room: (400, 400))
        Self.expectSize(Self.boxOf(gStore2, gSlots2, key: 1), 400, 32, "pct grid root")
        Self.expectSize(Self.boxOf(gStore2, gSlots2, key: 2), 64, 32, "pct grid child")

        // Both axes definite in grid: aspect_ratio is ignored.
        var bothItem = Self.runeStyle(.row)
        bothItem.size = Size(width: length(120), height: length(40))
        bothItem.aspectRatio = 1.0
        let bothGrid = NodeSpec(key: 1, style: gridStyle, children: [NodeSpec(key: 2, style: bothItem)])
        let (gStore3, gSlots3, _) = Self.runLayout(bothGrid, room: (400, 400))
        Self.expectSize(Self.boxOf(gStore3, gSlots3, key: 2), 120, 40, "both definite grid child")

        // Wrapper traits expose overridden size/aspectRatio.
        let ov = gridChildAspectOverride(fixedItem)
        #expect(ov != nil && ov?.aspectRatio == nil && ov?.size.height == .length(32))
        let wrapped = GridChildStyle(style: fixedItem, aspect: ov)
        #expect(wrapped.size.height == .length(32) && wrapped.aspectRatio == nil)
    }

    @Test func inflexibleMainAxisAspectRatioPreClampsAndPreservesStretch() {
        // Row with alignItems: flexStart -> inflexible child w=200, max_w=64, h=auto, aspect_ratio=2 -> 64x32.
        var startRow = Self.runeStyle(.row)
        startRow.size = Size(width: length(400), height: length(100))
        startRow.alignItems = .flexStart
        var child = Self.runeStyle(.row)
        child.size = Size(width: length(200), height: auto())
        child.maxSize = Size(width: length(64), height: auto())
        child.aspectRatio = 2.0

        let treeStart = NodeSpec(key: 1, style: startRow, children: [NodeSpec(key: 2, style: child)])
        let (sStore, sSlots, _) = Self.runLayout(treeStart, room: (400, 100))
        Self.expectSize(Self.boxOf(sStore, sSlots, key: 2), 64, 32, "flexStart clamped main -> cross")

        // Row with alignItems: stretch -> cross dimension stays auto and stretches to 100.
        var stretchRow = startRow
        stretchRow.alignItems = .stretch
        let treeStretch = NodeSpec(key: 1, style: stretchRow, children: [NodeSpec(key: 2, style: child)])
        let (stStore, stSlots, _) = Self.runLayout(treeStretch, room: (400, 100))
        Self.expectSize(Self.boxOf(stStore, stSlots, key: 2), 64, 100, "stretch preserves cross stretch")
    }
}
