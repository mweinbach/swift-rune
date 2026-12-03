import Foundation
import Testing
@testable import RuneKit
@testable import Rune

/// Ports `crates/rune-kit/src/chart/tests.rs` and the `charts` scene of
/// `crates/rune-kit/tests/a11y/data.rs` (+ golden `tests/a11y/golden/charts.json`) from upstream
/// anomalyco/rune commit 34f4a980b (LineChart and BarChart).
@MainActor
@Suite("Sync3355 Kit Chart (upstream 34f4a980b)")
struct Sync3355KitChartTests {

    // MARK: - chart/tests.rs: pure helpers

    @Test("scale_rounds_out_and_takes_in_zero")
    func scaleRoundsOutAndTakesInZero() {
        var s = ChartScale([3.0, 17.0, 42.0], range: nil)
        #expect(s.lo == 0.0 && s.hi == 60.0)
        #expect(s.ticks == [0.0, 20.0, 40.0, 60.0])
        s = ChartScale([-7.0, 12.0], range: nil)
        #expect(s.lo == -10.0 && s.hi == 15.0)
        #expect(s.ticks == [-10.0, -5.0, 0.0, 5.0, 10.0, 15.0])
        #expect(s.frac(0.0) == 0.4)
    }

    @Test("scale_survives_flat_empty_and_non_finite_data")
    func scaleSurvivesFlatEmptyAndNonFiniteData() {
        var s = ChartScale([Float](), range: nil)
        #expect(s.lo == 0.0 && s.hi == 1.0)
        s = ChartScale([Float.nan, Float.infinity], range: nil)
        #expect(s.lo == 0.0 && s.hi == 1.0)
        s = ChartScale([5.0], range: (10.0, 0.0))
        #expect(s.lo == 0.0 && s.hi == 10.0)
        #expect(s.frac(20.0) == 1.0)
    }

    @Test("plain_trims_zeros")
    func plainTrimsZeros() {
        #expect(chartPlain(20.0) == "20")
        #expect(chartPlain(1.5) == "1.5")
        #expect(chartPlain(-0.001) == "0")
        #expect(chartPlain(Float.nan) == "–")
    }

    @Test("runs_split_at_gaps")
    func runsSplitAtGaps() {
        let v: [Float] = [1.0, 2.0, .nan, 3.0, .nan, .nan, 4.0, 5.0]
        let got = chartRuns(v).map { run in run.map { [Float($0.0), $0.1] } }
        #expect(got == [[[0, 1.0], [1, 2.0]], [[3, 3.0]], [[6, 4.0], [7, 5.0]]])
    }

    @Test("label_stride_keeps_labels_apart")
    func labelStrideKeepsLabelsApart() {
        #expect(chartLabelStride(5, 12) == 1)
        #expect(chartLabelStride(30, 12) == 3)
        #expect(chartLabelStride(0, 12) == 1)
    }

    // MARK: - chart/tests.rs: runtime

    struct Harness {
        var hover: Int?
        var barHover: Int?
    }

    private nonisolated static func view(_ s: Harness) -> El<Harness> {
        let k = Kit.neutral(dark: true)
        let line = LineChart<Harness>("line")
            .labels(["a", "b", "c", "d"])
            .series("one", [1.0, 4.0, 2.0, 3.0])
            .series("two", [2.0, .nan, 1.0, 5.0])
            .hovered(s.hover)
            .onHover { s, i in s.hover = i }
        let bars = BarChart<Harness>("bars")
            .bars([("x", Float(3.0)), ("y", Float(7.0))])
            .horizontal()
            .hovered(s.barHover)
            .onHover { s, i in s.barHover = i }
        return col()
            .p(20.0)
            .gap(20.0)
            .child(line.build(k))
            .child(bars.build(k))
            .child(BarChart<Harness>("up").bar("p", -2.0).bar("q", 5.0).build(k))
    }

    private func rectOf(_ rt: Runtime<Harness>, _ key: String) throws -> [Float] {
        try #require(rt.elements().first { !$0.exiting && $0.key == key }, "missing \(key)").rect
    }

    @Test("bands_split_the_plot_and_hover_follows_the_pointer")
    func bandsSplitThePlotAndHoverFollowsThePointer() throws {
        let rt = Runtime(state: Harness(), viewport: Vec2(420, 600), pixelScale: 1.0, systemDark: true) { s, _ in
            Self.view(s)
        }
        _ = rt.frame(at: 0.0)
        rt.settleAll()
        let plot = try rectOf(rt, "line-plot")
        let b0 = try rectOf(rt, "line-band-0")
        let b3 = try rectOf(rt, "line-band-3")
        #expect(abs(b0[2] - plot[2] / 4.0) < 0.5, "a quarter of the plot each: \(b0) in \(plot)")
        #expect(abs(b3[0] + b3[2] - (plot[0] + plot[2])) < 0.5, "the last band ends with the plot")

        // 0 to 6 in steps of 2: the top label centres on the plot's top, the last on its bottom.
        func mid(_ r: [Float]) -> Float { r[1] + r[3] / 2.0 }
        #expect(abs(mid(try rectOf(rt, "y-0")) - plot[1]) < 0.5)
        #expect(abs(mid(try rectOf(rt, "y-3")) - (plot[1] + plot[3])) < 0.5)

        var t = 0.0
        func step() {
            t += 1.0 / 60.0
            _ = rt.frame(at: t)
        }
        let y = plot[1] + plot[3] / 2.0
        rt.pointerMove(to: Vec2(b3[0] + b3[2] / 2.0, y), at: t + 1.0 / 60.0)
        step()
        #expect(rt.state.hover == 3)
        rt.pointerMove(to: Vec2(b0[0] + b0[2] / 2.0, y), at: t + 1.0 / 60.0)
        step()
        #expect(rt.state.hover == 0)
        rt.pointerMove(to: Vec2(plot[0] + plot[2] / 2.0, 590.0), at: t + 1.0 / 60.0)
        step()
        #expect(rt.state.hover == nil, "leaving the plot clears the hover")

        let r = try rectOf(rt, "bars-band-1")
        rt.pointerMove(to: Vec2(r[0] + r[2] / 2.0, r[1] + r[3] / 2.0), at: t + 1.0 / 60.0)
        step()
        #expect(rt.state.barHover == 1)
    }

    private nonisolated static func gaps(_: Harness) -> El<Harness> {
        let k = Kit.neutral(dark: true)
        let pct: (Float) -> String = { String(format: "%.0f%%", Double($0)) }
        return col()
            .child(
                LineChart<Harness>("line")
                    .labels(["a", "b"])
                    .series("cpu", [1.0, .nan])
                    .format(pct)
                    .hovered(1)
                    .onHover { _, _ in }
                    .build(k)
            )
            .child(
                BarChart<Harness>("bars")
                    .bar("x", .nan)
                    .format(pct)
                    .hovered(0)
                    .onHover { _, _ in }
                    .build(k)
            )
    }

    @Test("gaps_read_as_a_dash_whatever_the_format")
    func gapsReadAsADashWhateverTheFormat() {
        #expect(chartShow({ String(format: "%.0f%%", Double($0)) }, .nan) == "–")
        let rt = Runtime(state: Harness(), viewport: Vec2(420, 600), pixelScale: 1.0, systemDark: true) { s, _ in
            Self.gaps(s)
        }
        _ = rt.frame(at: 0.0)
        rt.settleAll()
        let tree = rt.accessibilityJSON(pretty: false)
        #expect(!tree.contains("NaN") && !tree.contains("nan%"), "no format sees a gap: \(tree)")
        #expect(tree.contains("\"cpu –\""), "the hovered readout dashes the gap: \(tree)")
        #expect(tree.contains("\"x: –\"") && tree.contains("\"–\""), "so do a bar's item and readout: \(tree)")
    }

    private nonisolated static func staticView(_: Harness) -> El<Harness> {
        let k = Kit.neutral(dark: true)
        return col()
            .child(
                LineChart<Harness>("sline")
                    .label("   ")
                    .labels(["Mon", "Tue"])
                    .series("CPU", [10.0, 25.0])
                    .hovered(1)
                    .build(k)
            )
            .child(
                BarChart<Harness>("sbar")
                    .label("")
                    .bar("Rust", 42.0)
                    .hovered(0)
                    .build(k)
            )
    }

    @Test("static_hovered_shows_readout_and_blank_label_is_unnamed")
    func staticHoveredShowsReadoutAndBlankLabelIsUnnamed() throws {
        let rt = Runtime(state: Harness(), viewport: Vec2(420, 500), pixelScale: 1.0, systemDark: true) { s, _ in
            Self.staticView(s)
        }
        _ = rt.frame(at: 0.0)
        rt.settleAll()
        let els = rt.elements()
        let sline = try #require(els.first { $0.key == "sline" }, "missing sline")
        let sbar = try #require(els.first { $0.key == "sbar" }, "missing sbar")
        #expect(sline.label == nil, "blank chart label must leave group unnamed")
        #expect(sbar.label == nil, "empty bar chart label must leave group unnamed")
        let tree = rt.accessibilityJSON(pretty: false)
        #expect(tree.contains("\"CPU 25\""), "static hovered line chart should render readout: \(tree)")
        #expect(tree.contains("\"42\""), "static hovered bar chart should render readout: \(tree)")
    }

    // MARK: - tests/a11y/data.rs: charts_read_each_band_as_a_list_item_with_its_values

    struct App {}

    private nonisolated static func charts(_: App) -> El<App> {
        let k = Kit.neutral(dark: false)
        return col()
            .w(400.0)
            .gap(16.0)
            .child(
                LineChart<App>("usage")
                    .label("Usage")
                    .labels(["Mon", "Tue", "Wed"])
                    .series("CPU", [12.0, .nan, 41.0])
                    .series("Memory", [40.0, 42.0, 45.0])
                    .format { String(format: "%.0f%%", Double($0)) }
                    .build(k)
            )
            .child(BarChart<App>("files").label("Files").bar("Rust", 412.0).bar("Docs", .nan).build(k))
            .child(BarChart<App>("langs").label("Languages").bar("Rust", 3.0).bar("Lua", 1.0).horizontal().build(k))
    }

    /// `tests/a11y/golden/charts.json` at upstream 34f4a980b, embedded verbatim.
    static let chartsGolden = #"""
    {
      "children": [
        {
          "children": [
            {
              "children": [
                {
                  "name": "CPU",
                  "role": "label"
                },
                {
                  "name": "Memory",
                  "role": "label"
                }
              ],
              "key": "readout",
              "role": "group"
            },
            {
              "children": [
                {
                  "children": [
                    {
                      "children": [
                        {
                          "key": "usage-band-0",
                          "name": "Mon: CPU 12%, Memory 40%",
                          "position": 1,
                          "role": "list-item"
                        },
                        {
                          "key": "usage-band-1",
                          "name": "Tue: CPU –, Memory 42%",
                          "position": 2,
                          "role": "list-item"
                        },
                        {
                          "key": "usage-band-2",
                          "name": "Wed: CPU 41%, Memory 45%",
                          "position": 3,
                          "role": "list-item"
                        }
                      ],
                      "key": "bands",
                      "role": "list",
                      "setSize": 3
                    }
                  ],
                  "key": "usage-plot",
                  "role": "group"
                }
              ],
              "key": "frame",
              "role": "group"
            }
          ],
          "key": "usage",
          "name": "Usage",
          "role": "group"
        },
        {
          "children": [
            {
              "children": [
                {
                  "children": [
                    {
                      "children": [
                        {
                          "key": "files-band-0",
                          "name": "Rust: 412",
                          "position": 1,
                          "role": "list-item"
                        },
                        {
                          "key": "files-band-1",
                          "name": "Docs: –",
                          "position": 2,
                          "role": "list-item"
                        }
                      ],
                      "key": "bands",
                      "role": "list",
                      "setSize": 2
                    }
                  ],
                  "key": "files-plot",
                  "role": "group"
                }
              ],
              "key": "frame",
              "role": "group"
            }
          ],
          "key": "files",
          "name": "Files",
          "role": "group"
        },
        {
          "children": [
            {
              "children": [
                {
                  "children": [
                    {
                      "key": "langs-band-0",
                      "name": "Rust: 3",
                      "position": 1,
                      "role": "list-item"
                    },
                    {
                      "key": "langs-band-1",
                      "name": "Lua: 1",
                      "position": 2,
                      "role": "list-item"
                    }
                  ],
                  "key": "bands",
                  "role": "list",
                  "setSize": 2
                }
              ],
              "key": "langs-plot",
              "role": "group"
            }
          ],
          "key": "langs",
          "name": "Languages",
          "role": "group"
        },
        {
          "role": "status",
          "states": [
            "live-polite"
          ]
        }
      ],
      "role": "window"
    }
    """#

    private nonisolated static func node(_ v: [String: Any], _ key: String) -> [String: Any]? {
        if v["key"] as? String == key { return v }
        for c in (v["children"] as? [[String: Any]]) ?? [] {
            if let hit = node(c, key) { return hit }
        }
        return nil
    }

    private nonisolated static func withRole(_ v: [String: Any], _ role: String) -> [[String: Any]] {
        var out: [[String: Any]] = []
        if v["role"] as? String == role { out.append(v) }
        for c in (v["children"] as? [[String: Any]]) ?? [] { out += withRole(c, role) }
        return out
    }

    private nonisolated static func said(_ v: [String: Any]?) -> (String, String) {
        ((v?["role"] as? String) ?? "", (v?["name"] as? String) ?? "")
    }

    /// `support.rs::no_echo`: no label child repeats its parent's name.
    private nonisolated static func echoes(_ v: [String: Any]) -> [String] {
        let name = (v["name"] as? String) ?? ""
        var out: [String] = []
        for c in (v["children"] as? [[String: Any]]) ?? [] {
            if !name.isEmpty, c["role"] as? String == "label", c["name"] as? String == name {
                out.append("\((v["role"] as? String) ?? "") \(name) reads its label twice")
            }
            out += echoes(c)
        }
        return out
    }

    /// `support.rs::strip`: semantics only, without bounds, scroll offsets, selections or shortcuts.
    private nonisolated static func strip(_ v: Any) -> Any {
        guard var o = v as? [String: Any] else { return v }
        for k in ["bounds", "scroll", "selection", "shortcut"] { o.removeValue(forKey: k) }
        if let c = o["children"] as? [Any] { o["children"] = c.map(strip) }
        return o
    }

    /// Maps swift-rune's `AccessibilityDump` onto the upstream `a11y::dump` schema the golden was
    /// written in. These are core dump-format deltas, not chart behaviour:
    /// - roles dump as raw `ElementRole` values (`listitem`, `text`) where upstream writes
    ///   `list-item` and `label`; the implicit root is `group`/`root` where upstream writes `window`;
    /// - unkeyed nodes dump their runtime path (`/0/@usage/...`) as `key`; upstream omits `key`;
    /// - `AccessibilityRoleRules.orderedSet` treats `.group` as an ordered set, so a list item's
    ///   `setSize` propagates onto every enclosing group; upstream writes it on the list and items only.
    private nonisolated static func upstreamShape(_ v: Any, isRoot: Bool = true) -> Any {
        guard var o = v as? [String: Any] else { return v }
        if let key = o["key"] as? String, key.hasPrefix("/") || (isRoot && key == "root") {
            o.removeValue(forKey: "key")
        }
        switch o["role"] as? String {
        case "listitem"?: o["role"] = "list-item"
        case "text"?: o["role"] = "label"
        case "group"? where isRoot: o["role"] = "window"
        default: break
        }
        if let role = o["role"] as? String, role != "list" && role != "list-item" {
            o.removeValue(forKey: "setSize")
        }
        if o["role"] as? String == "list-item", o["position"] != nil {
            o.removeValue(forKey: "setSize")
        }
        if let c = o["children"] as? [Any] { o["children"] = c.map { upstreamShape($0, isRoot: false) } }
        return o
    }

    @Test("charts_read_each_band_as_a_list_item_with_its_values (tests/a11y/data.rs + golden charts.json)")
    func chartsReadEachBandAsAListItemWithItsValues() throws {
        let rt = Runtime(state: App(), viewport: Vec2(720, 720), pixelScale: 1.0, systemDark: false) { s, _ in
            Self.charts(s)
        }
        _ = rt.frame(at: 0.0)
        rt.settleAll()
        _ = rt.frame(at: 1.0 / 60.0)
        _ = rt.frame(at: 1.0 / 60.0)
        let json = rt.accessibilityJSON(pretty: false)
        let raw = try JSONSerialization.jsonObject(with: Data(json.utf8))
        let tree = try #require(Self.upstreamShape(Self.strip(raw)) as? [String: Any])

        func items(_ key: String) throws -> [String] {
            let chart = try #require(Self.node(tree, key), "no node keyed \(key) in \(json)")
            #expect(Self.said(chart).0 == "group")
            let list = try #require(Self.node(chart, "bands"))
            #expect(Self.said(list).0 == "list")
            return Self.withRole(list, "list-item").map {
                "\(Self.said($0).0)|\(Self.said($0).1)|\(($0["position"] as? Int) ?? 0)"
            }
        }
        func li(_ name: String, _ at: Int) -> String { "list-item|\(name)|\(at)" }
        #expect(Self.said(Self.node(tree, "usage")).1 == "Usage")
        #expect(
            try items("usage") == [li("Mon: CPU 12%, Memory 40%", 1), li("Tue: CPU –, Memory 42%", 2), li("Wed: CPU 41%, Memory 45%", 3)],
            "a gap reads as a dash, not through the app's format"
        )
        #expect(try items("files") == [li("Rust: 412", 1), li("Docs: –", 2)])
        #expect(try items("langs") == [li("Rust: 3", 1), li("Lua: 1", 2)])
        #expect(Self.echoes(tree).isEmpty, "\(Self.echoes(tree))")

        // golden("charts", &tree)
        var want = try #require(try JSONSerialization.jsonObject(with: Data(Self.chartsGolden.utf8)) as? [String: Any])
        // Upstream's runtime always appends its polite announcement region (`role: status`) to the
        // window; swift-rune's headless snapshot has no such node, so compare without it.
        want["children"] = ((want["children"] as? [[String: Any]]) ?? []).filter { $0["role"] as? String != "status" }
        let freshPretty = String(
            data: try JSONSerialization.data(withJSONObject: tree, options: [.prettyPrinted, .sortedKeys]),
            encoding: .utf8
        ) ?? ""
        #expect(
            NSDictionary(dictionary: tree).isEqual(to: want),
            "accessibility golden differs: charts\nfresh:\n\(freshPretty)"
        )
    }
}
