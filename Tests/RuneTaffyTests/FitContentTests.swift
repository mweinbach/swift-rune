import Testing
@testable import RuneTaffy

@Suite("CSS fit-content flex rows")
struct FitContentTests {
    private struct NodeSpec: Sendable {
        var key: UInt64
        var style: TaffyStyle
        /// `(hash, fullW, minW, lineH)` for a wrapping leaf.
        var leaf: (UInt64, Float, Float, Float)? = nil
        var children: [NodeSpec] = []
    }

    private static func syncTree(
        _ spec: NodeSpec,
        store: inout LayoutStore,
        slots: inout [(UInt64, SlotId, (Float, Float, Float)?)]
    ) -> (SlotId, Bool) {
        let me = slots.count
        let dims: (Float, Float, Float)? = spec.leaf.map { ($0.1, $0.2, $0.3) }
        slots.append((spec.key, SlotId(0), dims))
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
        let measure: UInt64? = spec.leaf?.0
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
    ) -> (LayoutStore, [(UInt64, SlotId)]) {
        var store = LayoutStore()
        store.beginCommit()
        var slots: [(UInt64, SlotId, (Float, Float, Float)?)] = []
        var (rootSlot, _) = syncTree(root, store: &store, slots: &slots)
        store.endCommit(root: &rootSlot) { me, s in
            slots[Int(me)].1 = s
        }
        let leafTable: [(Float, Float, Float)?] = slots.map(\.2)
        let avail = Size<AvailableSpace>(width: .definite(room.0), height: .definite(room.1))
        store.computeLayout(root: rootSlot, availableSpace: avail) { inputs, ctx, _ in
            guard let i = ctx, let (fullW, minW, lh) = leafTable[i] else {
                return LayoutOutput.fromOuterSize(.zero)
            }
            let limit: Float? = inputs.knownDimensions.width ?? {
                switch inputs.availableSpace.width {
                case .definite(let w): return max(w, 0)
                case .minContent: return minW
                case .maxContent: return nil
                }
            }()
            let (w, lines): (Float, Float)
            if let l = limit, fullW > l {
                let used = max(l, minW)
                w = used
                lines = max((fullW / used).rounded(.up), 1)
            } else {
                w = fullW
                lines = 1
            }
            return LayoutOutput.fromOuterSize(Size(
                width: inputs.knownDimensions.width ?? w,
                height: inputs.knownDimensions.height ?? (lines * lh)
            ))
        }
        return (store, slots.map { ($0.0, $0.1) })
    }

    private static func boxOf(_ store: LayoutStore, _ slots: [(UInt64, SlotId)], key: UInt64) -> BoxLayout {
        let slot = slots.first { $0.0 == key }!.1
        return store.boxLayout(slot)
    }

    private static func wrappingRow(
        key: UInt64,
        dir: FlexDirection,
        wrap: FlexWrap,
        fullW: Float,
        minW: Float
    ) -> NodeSpec {
        NodeSpec(
            key: key,
            style: TaffyStyle(
                display: .flex,
                position: .relative,
                flexDirection: dir,
                flexWrap: wrap,
                flexShrink: 0
            ),
            children: [
                NodeSpec(
                    key: key + 1,
                    style: TaffyStyle(flexShrink: 1),
                    leaf: (key + 1, fullW, minW, 16)
                ),
                NodeSpec(
                    key: key + 2,
                    style: TaffyStyle(
                        size: Size(width: length(40), height: length(16)),
                        flexShrink: 0
                    )
                ),
            ]
        )
    }

    @Test func nonStretchedFlexRowInColumnClampsToFitContent() {
        let alignCases: [(AlignItems, AlignSelf?, Float)] = [
            (.flexStart, nil, 0),
            (.center, nil, 0),
            (.flexEnd, nil, 0),
            (.stretch, .flexStart, 0),
        ]
        let rowModes: [(FlexDirection, FlexWrap)] = [
            (.row, .noWrap),
            (.rowReverse, .noWrap),
            (.row, .wrap),
        ]
        for (alignItems, alignSelf, expectX) in alignCases {
            for (dir, wrap) in rowModes {
                var item = Self.wrappingRow(key: 10, dir: dir, wrap: wrap, fullW: 600, minW: 60)
                item.style.alignSelf = alignSelf
                let root = NodeSpec(
                    key: 1,
                    style: TaffyStyle(
                        display: .flex,
                        size: Size(width: length(240), height: auto()),
                        flexDirection: .column,
                        alignItems: alignItems
                    ),
                    children: [item]
                )
                let (store, slots) = Self.runLayout(root, room: (400, 400))
                let r = Self.boxOf(store, slots, key: 10)
                let leaf = Self.boxOf(store, slots, key: 11)
                #expect(abs(r.w - 240) < 0.01, "\(alignItems)/\(dir)/\(wrap): row \(r) should clamp to 240")
                #expect(abs(r.x - expectX) < 0.01, "\(alignItems): row x \(r)")
                if wrap == .wrap {
                    // In a wrapping row, the 40 pt sibling wraps to a second flex line so the leaf gets 240 pt.
                    #expect(abs(leaf.w - 240) < 0.01, "wrapping row leaf \(leaf) should clamp to 240")
                    #expect(abs(leaf.h - 48) < 0.01, "wrapping row leaf \(leaf) should wrap to 3 lines (48 pt)")
                    #expect(abs(r.h - 64) < 0.01, "wrapping row \(r) should enclose both lines (48 + 16)")
                } else {
                    #expect(abs(leaf.w - 200) < 0.01, "shrinkable leaf \(leaf) should shrink to 200")
                    #expect(abs(leaf.h - 48) < 0.01, "wrapped leaf \(leaf) should grow to 3 lines (48 pt)")
                    #expect(abs(r.h - 48) < 0.01, "row \(r) should enclose wrapped height")
                }
            }
        }
    }

    @Test func fitContentRowRespectsMinContentShortContentAndExplicitWidth() {
        // Unbroken min-content (260 + 40 = 300) > container (240) clamps to min-content (300), not 240 or 640.
        let longWord = NodeSpec(
            key: 1,
            style: TaffyStyle(
                display: .flex,
                size: Size(width: length(240), height: auto()),
                flexDirection: .column,
                alignItems: .flexStart
            ),
            children: [Self.wrappingRow(key: 10, dir: .row, wrap: .noWrap, fullW: 600, minW: 260)]
        )
        let (lwStore, lwSlots) = Self.runLayout(longWord, room: (800, 400))
        let rLong = Self.boxOf(lwStore, lwSlots, key: 10)
        #expect(abs(rLong.w - 300) < 0.01, "min-content floor should keep row at 300, got \(rLong)")

        // Short content (80 + 40 = 120) < container (240) stays at its compact max-content width (120).
        let short = NodeSpec(
            key: 1,
            style: TaffyStyle(
                display: .flex,
                size: Size(width: length(240), height: auto()),
                flexDirection: .column,
                alignItems: .flexStart
            ),
            children: [Self.wrappingRow(key: 10, dir: .row, wrap: .noWrap, fullW: 80, minW: 40)]
        )
        let (shStore, shSlots) = Self.runLayout(short, room: (800, 400))
        let rShort = Self.boxOf(shStore, shSlots, key: 10)
        #expect(abs(rShort.w - 120) < 0.01, "short row should stay compact at 120, got \(rShort)")

        // Explicit width (320) is never clamped to the 240 container.
        var explicitRow = Self.wrappingRow(key: 10, dir: .row, wrap: .noWrap, fullW: 600, minW: 60)
        explicitRow.style.size.width = length(320)
        let explicit = NodeSpec(
            key: 1,
            style: TaffyStyle(
                display: .flex,
                size: Size(width: length(240), height: auto()),
                flexDirection: .column,
                alignItems: .flexStart
            ),
            children: [explicitRow]
        )
        let (exStore, exSlots) = Self.runLayout(explicit, room: (800, 400))
        let rExplicit = Self.boxOf(exStore, exSlots, key: 10)
        #expect(abs(rExplicit.w - 320) < 0.01, "explicit width must not clamp, got \(rExplicit)")

        // Root flex row with explicit `width: .fitContent` also clamps under definite available width.
        var fitRoot = Self.wrappingRow(key: 10, dir: .row, wrap: .noWrap, fullW: 600, minW: 60)
        fitRoot.style.size.width = fitContent()
        let (fitStore, fitSlots) = Self.runLayout(fitRoot, room: (240, 400))
        let rFit = Self.boxOf(fitStore, fitSlots, key: 10)
        #expect(abs(rFit.w - 240) < 0.01, "fit-content root row should clamp to 240, got \(rFit)")
        #expect(abs(rFit.h - 48) < 0.01, "fit-content root row should enclose wrapped height 48, got \(rFit)")

        // Mirrored case: height: auto column in a fixed-height row keeps its content height (CSS block sizing).
        let mirrored = NodeSpec(
            key: 1,
            style: TaffyStyle(
                display: .flex,
                size: Size(width: length(240), height: length(60)),
                flexDirection: .row,
                alignItems: .flexStart
            ),
            children: [
                NodeSpec(
                    key: 10,
                    style: TaffyStyle(display: .flex, flexDirection: .column),
                    children: [
                        NodeSpec(
                            key: 11,
                            style: TaffyStyle(
                                size: Size(width: length(40), height: length(120)),
                                minSize: Size(width: auto(), height: length(0)),
                                flexShrink: 1
                            )
                        ),
                    ]
                ),
            ]
        )
        let (mStore, mSlots) = Self.runLayout(mirrored, room: (800, 400))
        let c = Self.boxOf(mStore, mSlots, key: 10)
        #expect(abs(c.h - 120) < 0.01, "auto-height column in fixed-height row keeps content height 120, got \(c)")
    }
}
