import Foundation
import Rune
import RuneKit

// MARK: - Sidebar Reorder (`stories/sidebar.rs`)

private let reorderRowHeight: Float = 24.0
private let reorderRowGap: Float = 2.0
private let reorderCancelX: Float = 80.0

public struct GalleryReorderDemo: Sendable, Equatable {
    public var items: [String]
    public var selected: Int
    public var landing: ReorderLanding
    public var cancelX: Bool
    public var reorder: Reorder<String>
    public var lastDrop: (Int, Int)?

    public init() {
        self.items = ["Home", "Desktop", "Documents", "Downloads", "Projects"]
        self.selected = 0
        self.landing = .halfRow
        self.cancelX = true
        self.reorder = Self.buildReorder(landing: .halfRow, cancelX: true)
        self.lastDrop = nil
    }

    public mutating func rebuild() {
        self.reorder = Self.buildReorder(landing: landing, cancelX: cancelX)
    }

    private static func buildReorder(landing: ReorderLanding, cancelX: Bool) -> Reorder<String> {
        let r = Reorder<String>().gap(reorderRowGap).landing(landing)
        return cancelX ? r.cancelOutsideX(reorderCancelX) : r
    }

    public static func == (lhs: GalleryReorderDemo, rhs: GalleryReorderDemo) -> Bool {
        lhs.items == rhs.items
            && lhs.selected == rhs.selected
            && lhs.landing == rhs.landing
            && lhs.cancelX == rhs.cancelX
            && lhs.reorder == rhs.reorder
            && lhs.lastDrop?.0 == rhs.lastDrop?.0
            && lhs.lastDrop?.1 == rhs.lastDrop?.1
    }
}

public func sidebarReorder(_ s: GalleryState, _ k: Kit, _: inout [El<GalleryState>]) -> El<GalleryState> {
    let c = k.c
    let demo = s.reorder
    let landingIdx = demo.landing == .halfRow ? 0 : 1
    let controls: El<GalleryState> = row()
        .key("reorder-controls")
        .gap(12.0)
        .itemsCenter()
        .child(
            SegmentedControl<GalleryState>(labels: ["HalfRow", "Nearest"], selected: landingIdx)
                .onPick { state, i, _ in
                    state.reorder.landing = (i == 0) ? .halfRow : .nearest
                    state.reorder.rebuild()
                }
                .build(k)
                .key("landing-mode")
        )
        .child(
            Switch<GalleryState>(checked: demo.cancelX)
                .label("Cancel outside ±80 pt")
                .onToggle { state in
                    state.reorder.cancelX.toggle()
                    state.reorder.rebuild()
                }
                .build(k)
                .key("cancel-x-toggle")
        )

    let count = demo.items.count
    var sb = Sidebar<GalleryState>().label("Places").inset(6.0).rowGap(reorderRowGap)
    for (i, name) in demo.items.enumerated() {
        sb = sb.child(
            SidebarRow<GalleryState>(key: name, title: name)
                .height(reorderRowHeight)
                .selected(demo.selected == i)
                .onClick { state, _ in state.reorder.selected = i }
                .reorderTx(
                    \GalleryState.reorder.reorder,
                    state: demo.reorder,
                    id: name,
                    index: i,
                    count: count
                ) { state, from, to, tx in
                    let moved = state.reorder.items.remove(at: from)
                    state.reorder.items.insert(moved, at: to)
                    state.reorder.selected = to
                    state.reorder.lastDrop = (from, to)
                    tx.announce("Moved \(moved) to position \(to + 1)", .polite)
                }
                .build(k)
        )
    }

    let statusText: String
    if let from = demo.reorder.dragging() {
        let dy = demo.reorder.offset() ?? 0.0
        let pitch = demo.reorder.pitch() ?? 0.0
        let shift = demo.reorder.shift(from)
        if let to = demo.reorder.target() {
            statusText = String(format: "Dragging #%d -> #%d  dy=%.0f pt  pitch=%.0f pt  shift=%.0f pt", from, to, dy, pitch, shift)
        } else {
            statusText = String(format: "Dragging #%d -> Cancelled (outside ±%.0f pt)  dy=%.0f pt", from, reorderCancelX, dy)
        }
    } else if let (from, to) = demo.lastDrop {
        statusText = "Last drop: (\(from), \(to))"
    } else {
        statusText = "Drag rows vertically; pull sideways past ±80 pt to cancel"
    }

    return col()
        .key("sidebar-reorder-story")
        .gap(12.0)
        .child(controls)
        .child(
            col()
                .key("places-frame")
                .w(240.0)
                .h(168.0)
                .py(6.0)
                .bg(c.layer01)
                .border(1.0, c.borderWeak)
                .rounded(k.radius.md)
                .child(sb.build(k))
        )
        .child(text(statusText).key("reorder-status").font(k.ty.small).color(c.textMuted))
}

// MARK: - SplitView Flat Main (`stories/split_view.rs`)

public func splitViewFlatMain(_ s: GalleryState, _ k: Kit, _: inout [El<GalleryState>]) -> El<GalleryState> {
    let c = k.c
    let flat = !s.is("split-card")
    let localized = !s.is("split-english")
    let picked = s.picked("split-file", "split.rs")
    let files = ["split.rs", "pane.rs", "toolbar.rs", "sidebar.rs"]
    let rows = files.map { name in
        SidebarRow<GalleryState>(key: name, title: name)
            .selected(picked == name)
            .onClick { state, _ in state.pick["split-file"] = name }
            .build(k)
    }
    let sidebar = Sidebar<GalleryState>()
        .label("Explorer")
        .section(SidebarSection<GalleryState>(key: "shell-section", title: "shell").children(rows).build(k))
        .build(k)
    var toggle = SidebarToggle<GalleryState>()
    if localized {
        toggle = toggle.labels("Afficher le panneau", "Masquer le panneau")
    }
    let mainPane: El<GalleryState> = col()
        .key("split-main-body")
        .wFull()
        .hFull()
        .p(16.0)
        .gap(12.0)
        .child(text(picked).font(k.ty.bodyMedium).color(c.textBase))
        .child(
            text("Toggle flat_main to compare hairline pane dividers with the rounded card, and hover the sidebar toggle to inspect its localized tooltip.")
                .font(k.ty.small)
                .color(c.textMuted)
                .wrapText()
        )
        .child(
            row()
                .gap(16.0)
                .itemsCenter()
                .child(
                    Switch<GalleryState>(checked: flat)
                        .label("Flat main pane")
                        .onToggle { $0.flip("split-card") }
                        .build(k)
                        .key("toggle-flat")
                )
                .child(
                    Switch<GalleryState>(checked: localized)
                        .label("Custom toggle labels")
                        .onToggle { $0.flip("split-english") }
                        .build(k)
                        .key("toggle-labels")
                )
        )
    let inspectorPane: El<GalleryState> = col()
        .key("split-inspector-body")
        .wFull()
        .p(14.0)
        .gap(8.0)
        .child(text("Inspector").font(k.ty.uiMedium).color(c.textBase))
        .child(text(flat ? "Mode: flat_main(true)" : "Mode: rounded card").font(k.ty.small).color(c.textMuted))
        .child(
            text(localized ? "Toggle: Afficher / Masquer" : "Toggle: Show / Hide sidebar")
                .font(k.ty.small)
                .color(c.textMuted)
        )
    let toolbar = Toolbar<GalleryState>().title("Workspace").trailing(
        IconButton<GalleryState>(key: "inspector-toggle", svg: KitIcons.inspector)
            .variant(.ghostMuted)
            .expanded(s.splitInspector.isOpen)
            .label(s.splitInspector.isOpen ? "Hide inspector" : "Show inspector")
            .onPress { $0.splitInspector.toggle() }
            .build(k)
    )
    let shell = SplitView<GalleryState>(content: { _ in mainPane })
        .sidebar(\.splitSidebar, current: s.splitSidebar, build: { _ in sidebar })
        .inspector(\.splitInspector, current: s.splitInspector, build: { _ in inspectorPane })
        .toolbar(toolbar)
        .sidebarToggle(toggle)
        .flatMain(flat)
        .build(s, kit: k)
    return col()
        .key("split-frame")
        .w(672.0)
        .h(340.0)
        .border(1.0, c.borderWeak)
        .clipSoft(0.0)
        .child(shell)
}

// MARK: - Table Stories (`stories/table.rs`)

private let tableEvents: [String] = [
    "connected to worker pool on loopback:8443",
    "indexed 1,024 rows in 1.8 ms (virtual_rows mounted 14)",
    "cache miss for asset bundle — streaming response from origin server",
    "rebuilt layout tree after viewport resize",
    "flushed batch checkpoint to local journal",
    "received keep-alive frame with zero dropped samples",
]

private func tableRowID(_ i: Int) -> String { "log-\(i)" }

public func tableOptions(_ s: GalleryState, _ k: Kit, _ layer: inout [El<GalleryState>]) -> El<GalleryState> {
    let c = k.c
    let stickBottom = !s.is("table-no-stick")
    let cursorOutline = s.is("table-cursor-outline")
    let accent = c.textAccent
    let warn = c.warning.fg
    let ok = c.success.fg

    let tableEl = TableView<GalleryState>(
        \.table,
        len: { $0.tableRows },
        rowID: { _, i in tableRowID(i) }
    )
    .name("Live event log")
    .column(TableCol("seq", "#").width(52.0).align(.end).resizable(false))
    .column(TableCol("level", "Level").width(64.0).resizable(false))
    .column(TableCol("event", "Event").flex(1.0).min(180.0))
    .cell { _, i, colID in
        switch colID {
        case "seq":
            return .text(String(format: "%03d", i + 1)).mono().muted()
        case "level":
            switch i % 5 {
            case 2: return .text("WARN").mono().color(warn)
            case 4: return .text("OK").mono().color(ok)
            default: return .text("INFO").mono().muted()
            }
        default:
            return .text("#\(i + 1) \(tableEvents[i % tableEvents.count])")
        }
    }
    .row { state, i, r in
        let id = tableRowID(i)
        let selected = state.table.isSelected(id)
        var rowEl = r.onSecondaryClick { st, p, _ in
            if !st.table.isSelected(id) {
                st.table.select(id)
            }
            st.tableMenu = ("options", id, p)
        }
        if !cursorOutline && selected {
            rowEl = rowEl.child(
                el()
                    .key("accent")
                    .pin(top: 0.0, bottom: 0.0, left: 0.0)
                    .w(2.0)
                    .bg(accent)
                    .a11yHidden()
            )
        }
        return rowEl
    }
    .stickBottom(stickBottom)
    .cursorOutline(cursorOutline)
    .zebra(true)
    .build(s, kit: k)
    .grow(1.0)
    .minH(0.0)

    let activeMenu = s.tableMenu.flatMap { $0.which == "options" ? $0 : nil }
    let target = activeMenu?.id ?? ""
    let tableWithMenu = contextMenu("table-row-menu", trigger: tableEl, at: activeMenu?.press)
        .item(MenuItem<GalleryState>("Copy \(target)").onSelectTx { state, tx in
            tx.copyText(target)
            state.pick["table-last"] = "Copied \(target)"
            state.tableMenu = nil
        })
        .item(MenuItem<GalleryState>("Select only this row").onSelect { state in
            state.table.select(target)
            state.pick["table-last"] = "Selected \(target)"
            state.tableMenu = nil
        })
        .separator()
        .item(MenuItem<GalleryState>("Clear selection").onSelect { state in
            state.table.clearSelection()
            state.pick["table-last"] = "Cleared selection"
            state.tableMenu = nil
        })
        .onClose { $0.tableMenu = nil }
        .build(kit: k, layer: &layer)

    let status: String
    if let msg = s.pick["table-last"] {
        status = "\(s.tableRows) rows · \(s.table.selectedCount) selected · \(msg)"
    } else {
        status = "\(s.tableRows) rows · \(s.table.selectedCount) selected · right-click any row"
    }

    return col()
        .key("table-options")
        .w(640.0)
        .gap(10.0)
        .child(
            row()
                .key("table-controls")
                .gap(14.0)
                .itemsCenter()
                .child(Button<GalleryState>("Append row").onPress { $0.tableRows += 1 }.build(k).key("append-row"))
                .child(Switch<GalleryState>(checked: stickBottom).label("Stick bottom").onToggle { $0.flip("table-no-stick") }.build(k).key("toggle-stick-bottom"))
                .child(Switch<GalleryState>(checked: cursorOutline).label("Cursor outline").onToggle { $0.flip("table-cursor-outline") }.build(k).key("toggle-cursor-outline"))
        )
        .child(
            col()
                .key("table-frame")
                .wFull()
                .h(240.0)
                .rounded(k.radius.md)
                .bg(c.bgBase)
                .border(1.0, c.borderWeak)
                .clipRounded(k.radius.md)
                .child(tableWithMenu.grow(1).minH(0))
        )
        .child(text(status).font(k.ty.small).color(c.textMuted))
}

private func wideTableColumns() -> [TableCol] {
    [
        TableCol("id", "ID").width(64.0).align(.end).sortable(),
        TableCol("status", "Status").width(84.0).sortable(),
        TableCol("region", "Region").width(96.0).sortable(),
        TableCol("latency", "Latency").width(96.0).min(72.0).max(180.0).align(.end).sortable(),
        TableCol("bytes", "Bytes").width(104.0).min(72.0).max(180.0).align(.end).sortable(),
        TableCol("service", "Service").flex(1.0).min(150.0).sortable(),
        TableCol("endpoint", "Endpoint").flex(1.5).min(220.0),
        TableCol("trace", "Trace ID").flex(1.0).min(160.0),
    ]
}

private func wideTableFitWidth(_ col: String) -> Float {
    switch col {
    case "id": return 76.0
    case "status": return 92.0
    case "region": return 112.0
    case "latency": return 108.0
    case "bytes": return 116.0
    case "service": return 176.0
    case "endpoint": return 260.0
    default: return 188.0
    }
}

public func tableWide(_ s: GalleryState, _ k: Kit, _ layer: inout [El<GalleryState>]) -> El<GalleryState> {
    let c = k.c
    let scrollWide = !s.is("wide-no-scroll")
    let cols = wideTableColumns()
    let regionShown = !s.table.isColumnHidden("region")
    let ok = c.success.fg
    let warn = c.warning.fg

    var t = TableView<GalleryState>(
        \.table,
        len: { _ in 40 },
        rowID: { _, i in "req-\(i)" }
    )
    .name("Wide query results")
    .scrollWide(scrollWide)
    .zebra(true)
    for colSpec in cols {
        t = t.column(colSpec)
    }
    let tableEl = t
        .cell { _, i, colID in
            switch colID {
            case "id": return .text(String(format: "%04d", i + 1001)).mono().muted()
            case "status": return i % 6 == 4 ? .text("429 RATE").mono().color(warn) : .text("200 OK").mono().color(ok)
            case "region": return .text(["us-east-1", "eu-west-1", "ap-south-1"][i % 3]).mono()
            case "latency": return .text(String(format: "%.1f ms", 4.2 + Float(i % 19) * 3.7)).mono()
            case "bytes": return .text("\(512 + (i * 389) % 16_384) B").mono()
            case "service": return .text(["gateway-edge", "query-planner", "index-shard", "auth-token"][i % 4])
            case "endpoint": return .text("/v2/projects/\(10 + (i % 8))/queries/run?limit=100")
            default: return .text(String(format: "tr_%08x%08x", UInt64(i) &* 2_654_435_761, UInt64(i + 97))).mono().muted()
            }
        }
        .onHeaderSecondaryPress { state, colID, press, _ in
            state.tableMenu = ("wide", colID, press)
        }
        .onColumnFit { state, colID, _ in
            let w = wideTableFitWidth(colID)
            state.table.setColumnWidth(colID, w)
            state.pick["wide-last"] = String(format: "Fitted %@ to %.0f pt", colID, w)
        }
        .build(s, kit: k)
        .grow(1.0)
        .minH(0.0)

    let activeMenu = s.tableMenu.flatMap { $0.which == "wide" ? $0 : nil }
    let targetID = activeMenu?.id ?? ""
    let targetTitle = cols.first(where: { $0.id == targetID })?.title ?? targetID
    var menu = contextMenu("table-header-menu", trigger: tableEl, at: activeMenu?.press)
        .item(MenuItem<GalleryState>("Fit \(targetTitle) to content").onSelect { state in
            let w = wideTableFitWidth(targetID)
            state.table.setColumnWidth(targetID, w)
            state.pick["wide-last"] = String(format: "Fitted %@ to %.0f pt", targetID, w)
            state.tableMenu = nil
        })
        .item(MenuItem<GalleryState>("Reset \(targetTitle) width").onSelect { state in
            state.table.resetColumnWidth(targetID)
            state.pick["wide-last"] = "Reset \(targetID) width"
            state.tableMenu = nil
        })
        .item(MenuItem<GalleryState>("Hide \(targetTitle)").onSelect { state in
            state.table.hideColumn(targetID)
            state.pick["wide-last"] = "Hid \(targetID)"
            state.tableMenu = nil
        })
        .separator()
    for colSpec in cols {
        let cid = colSpec.id
        let title = colSpec.title
        let hidden = s.table.isColumnHidden(cid)
        menu = menu.item(MenuItem<GalleryState>(hidden ? "Show \(title)" : "Hide \(title)").onSelect { state in
            let nowHidden = !state.table.isColumnHidden(cid)
            state.table.setColumnHidden(cid, nowHidden)
            state.pick["wide-last"] = "\(nowHidden ? "Hid" : "Showed") \(cid)"
            state.tableMenu = nil
        })
    }
    let tableWithMenu = menu.onClose { $0.tableMenu = nil }.build(kit: k, layer: &layer)

    let visible = cols.filter { !s.table.isColumnHidden($0.id) }.count
    let hiddenCount = cols.count - visible
    let status: String
    if let msg = s.pick["wide-last"] {
        status = "\(visible)/\(cols.count) columns visible (\(hiddenCount) hidden) · \(msg)"
    } else {
        status = "\(visible)/\(cols.count) columns visible (\(hiddenCount) hidden) · right-click any header or double-click a column edge"
    }

    return col()
        .key("table-wide")
        .w(640.0)
        .gap(10.0)
        .child(
            row()
                .key("wide-controls")
                .gap(14.0)
                .itemsCenter()
                .child(Switch<GalleryState>(checked: scrollWide).label("Scroll wide").onToggle { $0.flip("wide-no-scroll") }.build(k).key("toggle-scroll-wide"))
                .child(Switch<GalleryState>(checked: regionShown).label("Show Region").onToggle { state in
                    let hide = !state.table.isColumnHidden("region")
                    state.table.setColumnHidden("region", hide)
                }.build(k).key("toggle-region"))
                .child(Button<GalleryState>("Reset columns").onPress { state in
                    for colSpec in wideTableColumns() {
                        state.table.showColumn(colSpec.id)
                        state.table.resetColumnWidth(colSpec.id)
                    }
                    state.pick["wide-last"] = "Reset all columns"
                }.build(k).key("reset-columns"))
        )
        .child(
            col()
                .key("wide-frame")
                .wFull()
                .h(240.0)
                .rounded(k.radius.md)
                .bg(c.bgBase)
                .border(1.0, c.borderWeak)
                .clipRounded(k.radius.md)
                .child(tableWithMenu.grow(1).minH(0))
        )
        .child(text(status).font(k.ty.small).color(c.textMuted))
}

public func tableOverscan(_ s: GalleryState, _ k: Kit, _: inout [El<GalleryState>]) -> El<GalleryState> {
    let c = k.c
    let mode = s.picked("table-overscan", "tight")
    let ok = c.success.fg
    let warn = c.warning.fg

    var t = TableView<GalleryState>(
        \.table,
        len: { _ in 10_000 },
        rowID: { _, i in "sig-\(i)" }
    )
    .name("Telemetry signals (10,000 rows)")
    .column(TableCol("id", "Signal").width(92.0).resizable(false))
    .column(TableCol("value", "Value").width(96.0).align(.end))
    .column(TableCol("state", "State").width(76.0).resizable(false))
    .column(TableCol("bus", "Bus").flex(1.0).min(160.0))
    .cell { _, i, colID in
        switch colID {
        case "id": return .text(String(format: "sig-%05d", i)).mono().muted()
        case "value": return .text(String(format: "%.3f", sin(Double(i) * 0.731) * 100.0)).mono()
        case "state":
            switch i % 4 {
            case 2: return .text("FAULT").mono().color(warn)
            case 1: return .text("RUN").mono().color(ok)
            case 0: return .text("IDLE").mono().muted()
            default: return .text("HOLD").mono().muted()
            }
        default:
            return .text(String(format: "can%d.node_%02d.ch_%d", i % 4, (i / 4) % 32, i % 8)).mono()
        }
    }
    .zebra(true)
    if mode == "tight" {
        t = t.virtualOverscan(0.5, 0.25)
    } else if mode == "zero" {
        t = t.virtualOverscan(0.0, 0.0)
    }
    let tableEl = t.build(s, kit: k).grow(1.0).minH(0.0)

    func presetBtn(_ id: String, _ label: String) -> El<GalleryState> {
        Button<GalleryState>(label)
            .variant(mode == id ? .contrast : .neutral)
            .onPress { $0.pick["table-overscan"] = id }
            .build(k)
            .key("overscan-\(id)")
    }

    let summary: String
    switch mode {
    case "tight": summary = "10,000 rows · virtual_overscan(0.5, 0.25) · ~2 viewports mounted, more frequent window moves"
    case "zero": summary = "10,000 rows · virtual_overscan(0.0, 0.0) · viewport rows only, commits at every row edge"
    default: summary = "10,000 rows · default (2.0, 1.75) · ~5 viewports mounted, fewer window moves while scrolling"
    }

    return col()
        .key("table-overscan")
        .w(640.0)
        .gap(10.0)
        .child(
            row()
                .key("overscan-controls")
                .gap(8.0)
                .itemsCenter()
                .child(presetBtn("default", "Default (2.0 / 1.75)"))
                .child(presetBtn("tight", "Tight (0.5 / 0.25)"))
                .child(presetBtn("zero", "Viewport (0.0 / 0.0)"))
        )
        .child(
            col()
                .key("overscan-frame")
                .wFull()
                .h(260.0)
                .rounded(k.radius.md)
                .bg(c.bgBase)
                .border(1.0, c.borderWeak)
                .clipRounded(k.radius.md)
                .child(tableEl)
        )
        .child(text(summary).font(k.ty.small).color(c.textMuted))
}

public func tableVirtualColumns(_ s: GalleryState, _ k: Kit, _: inout [El<GalleryState>]) -> El<GalleryState> {
    let c = k.c
    let virtualCols = !s.is("vc-off")
    let frozen = Int(s.picked("table-frozen", "2")) ?? 2

    var t = TableView<GalleryState>(
        \.table,
        len: { _ in 10_000 },
        rowID: { _, i in "row-\(i)" }
    )
    .name("Wide sheet (10,000 rows × 200 columns)")
    .scrollWide(true)
    .virtualColumns(virtualCols)
    .frozenColumns(frozen)
    .virtualOverscan(0.5, 0.25)
    .zebra(true)
    .onReorder { state, from, to, _ in
        state.pick["vc-last"] = "Moved column \(from) -> \(to)"
    }
    .column(TableCol("id", "Row").width(76.0).align(.end))
    .column(TableCol("label", "Series").width(116.0))
    for colIdx in 2..<200 {
        t = t.column(TableCol("m\(colIdx)", "Metric \(colIdx)").width(96.0).align(.end))
    }
    let tableEl = t
        .cell { _, i, colID in
            switch colID {
            case "id": return .text(String(format: "%05d", i + 1)).mono().muted()
            case "label": return .text(String(format: "series_%03d", i % 256)).mono()
            default:
                let n = colID.hasPrefix("m") ? (Int(colID.dropFirst()) ?? 0) : 0
                return .text(String(format: "%.2f", Float((i * 31 + n * 17) % 10_000) / 100.0)).mono()
            }
        }
        .build(s, kit: k)
        .grow(1.0)
        .minH(0.0)

    func freezeBtn(_ count: Int, _ label: String) -> El<GalleryState> {
        Button<GalleryState>(label)
            .variant(frozen == count ? .contrast : .neutral)
            .onPress { $0.pick["table-frozen"] = "\(count)" }
            .build(k)
            .key("freeze-\(count)")
    }

    let summary: String
    if let msg = s.pick["vc-last"] {
        summary = "10,000 rows × 200 columns · virtual_columns(\(virtualCols)) · frozen_columns(\(frozen)) · \(msg)"
    } else {
        summary = "10,000 rows × 200 columns · virtual_columns(\(virtualCols)) · frozen_columns(\(frozen)) · scroll sideways or drag headers"
    }

    return col()
        .key("table-virtual-columns")
        .w(680.0)
        .gap(10.0)
        .child(
            row()
                .key("vc-controls")
                .gap(10.0)
                .itemsCenter()
                .child(Switch<GalleryState>(checked: virtualCols).label("Virtual columns").onToggle { $0.flip("vc-off") }.build(k).key("toggle-virtual-columns"))
                .child(freezeBtn(0, "0 frozen"))
                .child(freezeBtn(1, "1 frozen"))
                .child(freezeBtn(2, "2 frozen"))
        )
        .child(
            col()
                .key("vc-frame")
                .wFull()
                .h(260.0)
                .rounded(k.radius.md)
                .bg(c.bgBase)
                .border(1.0, c.borderWeak)
                .clipRounded(k.radius.md)
                .child(tableEl)
        )
        .child(text(summary).font(k.ty.small).color(c.textMuted))
}
